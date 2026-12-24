/*
 * Copyright 2026 Julien Bombled
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Security;
using System.Text.Json;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;

namespace WinForge.GUI.ViewModels;

/// <summary>
/// Scheduled deployments: update of a schedule, and what a new one cannot install.
/// </summary>
public partial class SettingsViewModel
{
    internal const int MaxNamedOutOfReach = 8;

    private int _scheduleWarningRequest;
    private string? _scheduleWarningProfile;

    /// <summary>
    /// What a schedule of the chosen profile cannot install; null when there is nothing to say.
    /// </summary>
    [ObservableProperty]
    private string? _scheduleWarning;

    /// <summary>
    /// Whether a command is running on a schedule: no second one starts meanwhile.
    /// </summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(UpdateScheduledDeploymentCommand))]
    [NotifyCanExecuteChangedFor(nameof(RunScheduledDeploymentNowCommand))]
    [NotifyCanExecuteChangedFor(nameof(RemoveScheduledDeploymentCommand))]
    private bool _isScheduleActionRunning;

    /// <summary>The last computation of the warning, for the tests.</summary>
    internal Task ScheduleWarningTask { get; private set; } = Task.CompletedTask;

    private bool CanActOnSchedule => !IsScheduleActionRunning && SelectedScheduledDeployment is not null;

    private bool CanUpdateSchedule => !IsScheduleActionRunning && SelectedScheduledDeployment is { CanUpdate: true };

    private async Task RefreshScheduleWarningAsync(string? profileName)
    {
        int request = ++_scheduleWarningRequest;

        // Cleared only for another profile, so that a reload does not announce the same text again
        if (profileName != _scheduleWarningProfile)
        {
            ScheduleWarning = null;
            _scheduleWarningProfile = profileName;
        }

        if (string.IsNullOrEmpty(profileName))
        {
            return;
        }

        try
        {
            DeploymentProfileModel profile = await _powerShellBridge.GetResolvedProfileAsync(profileName);
            List<ApplicationModel> catalogue = await _powerShellBridge.GetAllApplicationsAsync();
            string? missing = await RemovedApplications.DescribeMissingAsync(
                profile.Applications.Select(application => application.AppId),
                catalogue,
                _powerShellBridge.RepositoryRoot,
                _logger);
            string? outOfReach = await DescribeOutOfReachAsync(profileName, profile, catalogue);

            // An answer for a profile no longer chosen is of no use
            if (request == _scheduleWarningRequest)
            {
                string?[] warnings =
                [
                    outOfReach,
                    missing is null
                        ? null
                        : Resources.Resources.RemovedApp_Notice_Schedule + Environment.NewLine + missing
                ];
                string warning = string.Join(Environment.NewLine, warnings.Where(text => text != null));
                ScheduleWarning = warning.Length == 0 ? null : warning;
            }
        }
        catch (Exception ex) when (IsReadFailure(ex))
        {
            LogScheduleWarningFailure(profileName, ex);
            if (request == _scheduleWarningRequest)
            {
                ScheduleWarning = null;
            }
        }
    }

    // An unreadable list leaves the other warnings of the form
    private async Task<string?> DescribeOutOfReachAsync(
        string profileName,
        DeploymentProfileModel profile,
        IReadOnlyList<ApplicationModel> catalogue)
    {
        try
        {
            IReadOnlySet<string> listed = await ScheduleCoverage.ReadListedAsync(_powerShellBridge.RepositoryRoot);
            OneAccountSources oneAccount =
                await ScheduleCoverage.ReadOneAccountAsync(_powerShellBridge.RepositoryRoot);
            return DescribeOutOfReach(
                ScheduleCoverage.NamesOutOfReach(profile.Applications, catalogue, listed, oneAccount));
        }
        catch (Exception ex) when (IsReadFailure(ex))
        {
            LogScheduleWarningFailure(profileName, ex);
            return null;
        }
    }

    private void LogScheduleWarningFailure(string profileName, Exception ex) =>
        _logger.LogWarning($"Could not tell what a schedule of '{profileName}' cannot install: {ex.Message}");

    // A file or data that cannot be read: profile, catalogue or list, and what is in them
    private static bool IsFileOrDataFailure(Exception ex) =>
        ex is IOException or UnauthorizedAccessException or SecurityException
            or ArgumentException or NotSupportedException
            or InvalidOperationException or JsonException;

    // The list of the applications out of reach may also lack a key
    private static bool IsReadFailure(Exception ex) =>
        IsFileOrDataFailure(ex) || ex is KeyNotFoundException;

    // A command may also not start, not end in time or be cancelled
    private static bool IsEngineCallFailure(Exception ex) =>
        IsFileOrDataFailure(ex) || ex is Win32Exception or TimeoutException or OperationCanceledException;

    private static string? DescribeOutOfReach(IReadOnlyList<string> names)
    {
        if (names.Count == 0)
        {
            return null;
        }

        if (names.Count == 1)
        {
            return string.Format(CultureInfo.CurrentCulture, Resources.Resources.ScheduledDeployment_Warning_Single, names[0]);
        }

        string list = string.Join(", ", names.Take(MaxNamedOutOfReach));
        if (names.Count > MaxNamedOutOfReach)
        {
            list = string.Format(
                CultureInfo.CurrentCulture,
                Resources.Resources.ScheduledDeployment_Warning_More,
                list,
                names.Count - MaxNamedOutOfReach);
        }

        return string.Format(CultureInfo.CurrentCulture, Resources.Resources.ScheduledDeployment_Warning_Multiple, names.Count, list);
    }

    /// <summary>
    /// Makes the selected schedule go on with this version of WinForge.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanUpdateSchedule))]
    private async Task UpdateScheduledDeploymentAsync()
    {
        if (IsScheduleActionRunning || SelectedScheduledDeployment is not { CanUpdate: true } selected)
        {
            return;
        }

        IsScheduleActionRunning = true;
        try
        {
            bool confirmed = await _dialogService.ShowConfirmAsync(
                Resources.Resources.ScheduledDeployment_ConfirmUpdateTitle,
                Resources.Resources.ScheduledDeployment_ConfirmUpdate,
                Resources.Resources.ScheduledDeployment_Update,
                Resources.Resources.Common_Cancel);

            if (!confirmed)
            {
                return;
            }

            StatusMessage = null;
            string shownId = selected.Id;

            try
            {
                ScheduleUpdateResult result = await _scheduledDeploymentService.UpdateScheduledDeploymentAsync(selected.Id);
                if (string.IsNullOrEmpty(result.Id))
                {
                    StatusMessage = Resources.Resources.ScheduledDeployment_UpdateError;
                }
                else
                {
                    shownId = result.Id;
                    if (string.IsNullOrEmpty(result.Warning))
                    {
                        ShowSuccess(Resources.Resources.ScheduledDeployment_Updated);
                    }
                    else
                    {
                        StatusMessage = result.Warning;
                        IsStatusWarning = true;
                    }
                }
            }
            catch (Exception ex) when (IsEngineCallFailure(ex))
            {
                StatusMessage = $"{Resources.Resources.ScheduledDeployment_UpdateError}: {ex.Message}";
            }

            // A refusal may come from a change the list does not show yet
            await LoadScheduledDeploymentsAsync();
            SelectSchedule(shownId);
        }
        finally
        {
            IsScheduleActionRunning = false;
        }
    }

    private void SelectSchedule(string id) =>
        SelectedScheduledDeployment = ScheduledDeployments.FirstOrDefault(schedule => schedule.Id == id);
}
