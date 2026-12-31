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

using System.Diagnostics;
using System.Globalization;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Resume;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    /// <summary>
    /// Uninstalls a single application.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanRunOnOneApplication))]
    private async Task UninstallAppAsync(ApplicationModel? app)
    {
        if (app == null || IsBusy || RefuseWhileScanning()) return;

        bool confirmed = await ConfirmUninstallAsync([app]);
        if (!confirmed || IsBusy || RefuseWhileScanning())
        {
            return;
        }

        SingleOperation = RunningOperation.Uninstall;
        long startTimestamp = Stopwatch.GetTimestamp();
        bool hadUpdate = InstalledState.IsUpdatable(app);
        Action<int> discountRemoved = CountBeforeUpdate(hadUpdate ? [app] : []);
        bool wasPresent = InstalledState.IsStillInstalled(app);
        bool cancelled = false;
        AppUninstallResult? result = null;
        try
        {
            result = await _uninstallCoordinator.UninstallAsync([app]);
            InstalledCount = Math.Max(0, InstalledCount - result.UninstalledCount);
            discountRemoved(hadUpdate && IsUpdateGone(app) ? 1 : 0);
            RefreshSelectionActionState();
        }
        catch (OperationCanceledException)
        {
            cancelled = true;
            throw;
        }
        catch (Exception ex)
        {
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = Resources.Resources.Status_Failed;
            app.ErrorMessage = ex.Message;
            ErrorMessage = string.Format(
                CultureInfo.CurrentCulture,
                Resources.Resources.Apps_Error_UninstallSingleFailed,
                app.Name,
                ex.Message);
        }
        finally
        {
            KeepFailedRemovalsInstalled(wasPresent ? [app] : []);
            RecordUninstall([app], result, cancelled, startTimestamp);
            SingleOperation = RunningOperation.None;
        }

        // One application has no summary: a dialog keeps the command readable.
        if (result?.Notices is { Count: > 0 } notices)
        {
            await _dialogService.ShowInfoAsync(app.Name, string.Join(Environment.NewLine, notices));
        }
    }

    /// <summary>
    /// Whether the UninstallSelected command can execute.
    /// </summary>
    private bool CanUninstallSelected => SelectedCount > 0 && !IsBusy;

    /// <summary>
    /// Uninstalls all selected applications.
    /// Uses parallel execution with coordinator-controlled concurrency.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanUninstallSelected))]
    private async Task UninstallSelectedAsync()
    {
        List<ApplicationModel> selectedApps = _allApplications
            .Where(a => a.IsSelected && InstalledState.IsStillInstalled(a))
            .ToList();

        if (selectedApps.Count == 0 || RefuseWhileScanning()) return;

        bool confirmed = await ConfirmUninstallAsync(selectedApps);
        if (!confirmed || IsBusy || RefuseWhileScanning())
        {
            return;
        }

        _lastOperationType = "uninstall";
        await RunUninstallBatchAsync(selectedApps, CancellationToken.None);
    }

    private async Task RunUninstallBatchAsync(
        List<ApplicationModel> selectedApps,
        CancellationToken externalCancellation)
    {
        IsUninstalling = true;
        IsPaused = false;
        _pauseGate.Resume();
        _batchCancellationTokenSource = CancellationTokenSource.CreateLinkedTokenSource(externalCancellation);

        ResetBatchProgress(selectedApps.Count);
        SuccessCount = 0;
        FailedCount = 0;
        SkippedCount = 0;
        EstimatedTimeRemaining = Resources.Resources.Progress_Calculating;

        _progressEstimator.Start(selectedApps.Count);

        long startTimestamp = Stopwatch.GetTimestamp();
        List<ApplicationModel> appsWithUpdates = selectedApps
            .Where(InstalledState.IsUpdatable)
            .ToList();
        Action<int> discountRemoved = CountBeforeUpdate(appsWithUpdates);
        List<ApplicationModel> presentApps = selectedApps.Where(InstalledState.IsStillInstalled).ToList();
        bool cancelled = false;
        AppUninstallResult? result = null;
        try
        {
            result = await _uninstallCoordinator.UninstallAsync(
                selectedApps,
                new Progress<AppOperationProgress>(ApplyUninstallProgress),
                _batchCancellationTokenSource.Token);

            CompleteUninstallProgress(new AppOperationProgress(result.Total, result.Total, Current: null));
            InstalledCount = Math.Max(0, InstalledCount - result.UninstalledCount);
            discountRemoved(appsWithUpdates.Count(IsUpdateGone));
            SuccessCount = result.UninstalledCount;
            FailedCount = result.FailedCount;
            SkippedCount = result.SkippedCount;

            if (result.WasCancelled)
            {
                LastDeploymentResult = DeploymentResult.Cancelled;
            }
            else if (FailedCount == 0 && result.StillPresentCount == 0)
            {
                LastDeploymentResult = DeploymentResult.Success;
            }
            else if (SuccessCount > 0 || FailedCount == 0)
            {
                LastDeploymentResult = DeploymentResult.PartialSuccess;
            }
            else
            {
                LastDeploymentResult = DeploymentResult.Failed;
            }

            SetBatchFailures(selectedApps, retried => RunUninstallBatchAsync(retried, CancellationToken.None));
            IsSummaryDialogOpen = true;
            if (result.Notices is { Count: > 0 } notices)
            {
                BatchNotice = string.Join(Environment.NewLine, notices);
                _toastService?.ShowWarning(BatchNotice);
            }

            _lastOperationType = string.Empty;
        }
        catch (OperationCanceledException)
        {
            cancelled = true;
            throw;
        }
        finally
        {
            IsUninstalling = false;
            IsPaused = false;
            _batchCancellationTokenSource?.Dispose();
            _batchCancellationTokenSource = null;
            KeepFailedRemovalsInstalled(presentApps);
            RecordUninstall(selectedApps, result, cancelled, startTimestamp);
            RefreshSelectionActionState();
            ApplyFilter();
        }
    }

    private static void KeepFailedRemovalsInstalled(IEnumerable<ApplicationModel> presentApps)
    {
        foreach (ApplicationModel app in presentApps.Where(app => app.Status == ApplicationStatus.Failed))
        {
            app.IsPresentAfterFailedUninstall = true;
        }
    }

    private static bool IsUpdateGone(ApplicationModel app) =>
        !InstalledState.IsInstalled(app.Status) && !InstalledState.IsUpdatable(app);

    /// <summary>Writes the history entry of an uninstall, also when it ended on an error.</summary>
    private void RecordUninstall(
        IReadOnlyList<ApplicationModel> apps,
        AppUninstallResult? result,
        bool cancelled,
        long startTimestamp)
    {
        int succeeded = result?.UninstalledCount ?? apps.Count(app => app.Status == ApplicationStatus.Uninstalled);
        // Without a result and without a cancellation, what was not removed has failed.
        int failed = result?.FailedCount ?? (cancelled
            ? apps.Count(app => app.Status == ApplicationStatus.Failed)
            : apps.Count - succeeded);
        _deploymentStateService.RecordBatch(new BatchSummary(
            BatchOperationKind.Uninstall,
            apps.Count,
            succeeded,
            failed,
            result?.SkippedCount ?? Math.Max(0, apps.Count - succeeded - failed),
            result?.WasCancelled ?? cancelled,
            Stopwatch.GetElapsedTime(startTimestamp),
            result?.StillPresentCount ?? 0));
    }

    private void ApplyUninstallProgress(AppOperationProgress progress)
    {
        if (ShouldIgnoreBatchProgress(progress))
        {
            return;
        }

        ApplyBatchProgressCore(progress, updateDeploymentState: false);
    }

    private Task<bool> ConfirmUninstallAsync(IReadOnlyList<ApplicationModel> apps)
    {
        bool isSingle = apps.Count == 1;
        List<ApplicationModel> requiredPrerequisites = apps
            .Where(app => app.IsRequiredPrerequisite)
            .ToList();

        string confirmTitle;
        string confirmMessage;

        if (requiredPrerequisites.Count > 0)
        {
            bool hasSingleRequiredPrerequisite = requiredPrerequisites.Count == 1;

            confirmTitle = hasSingleRequiredPrerequisite
                ? Resources.Resources.Confirm_Uninstall_Prerequisite_Title_Single
                : string.Format(
                    CultureInfo.CurrentCulture,
                    Resources.Resources.Confirm_Uninstall_Prerequisite_Title_Multiple,
                    requiredPrerequisites.Count);

            confirmMessage = hasSingleRequiredPrerequisite
                ? string.Format(
                    CultureInfo.CurrentCulture,
                    Resources.Resources.Confirm_Uninstall_Prerequisite_Message_Single,
                    requiredPrerequisites[0].Name)
                : string.Format(
                    CultureInfo.CurrentCulture,
                    Resources.Resources.Confirm_Uninstall_Prerequisite_Message_Multiple,
                    requiredPrerequisites.Count,
                    string.Join(", ", requiredPrerequisites.Select(app => app.Name)));
        }
        else
        {
            confirmTitle = isSingle
                ? Resources.Resources.Confirm_Uninstall_Title_Single
                : string.Format(
                    CultureInfo.CurrentCulture,
                    Resources.Resources.Confirm_Uninstall_Title_Multiple,
                    apps.Count);
            confirmMessage = isSingle
                ? Resources.Resources.Confirm_Uninstall_Message_Single
                : string.Format(
                    CultureInfo.CurrentCulture,
                    Resources.Resources.Confirm_Uninstall_Message_Multiple,
                    apps.Count);
        }

        return _dialogService.ShowConfirmAsync(
            confirmTitle,
            confirmMessage,
            Resources.Resources.Confirm_Uninstall_Btn,
            Resources.Resources.Common_Cancel);
    }
}
