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

using System.Globalization;
using System.Windows.Input;
using System.Windows.Threading;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Exceptions;
using WinForge.GUI.Models;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using CommunityToolkit.Mvvm.ComponentModel;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    /// <summary>Says that updates could not be checked; empty when the last check answered.</summary>
    [ObservableProperty]
    private string _updateCheckNotice = string.Empty;

    private sealed record KnownUpdate(ApplicationModel App, string CurrentVersion, string AvailableVersion);

    private static List<KnownUpdate> CaptureKnownUpdates(IEnumerable<ApplicationModel> apps) =>
        apps.Where(app => app.Status == ApplicationStatus.UpdateAvailable)
            .Select(app => new KnownUpdate(app, app.CurrentVersion, app.AvailableVersion))
            .ToList();

    /// <summary>
    /// A check that gave no answer proves nothing: applications still installed keep
    /// their badge, unless the installed version has reached the known one.
    /// </summary>
    /// <param name="knownUpdates">The updates known before the scan.</param>
    /// <param name="uncheckedIds">The applications without an answer; null means all.</param>
    /// <param name="wasCancelled">Applications the scan never reached are restored too.</param>
    private static void RestoreKnownUpdates(
        IEnumerable<KnownUpdate> knownUpdates,
        IReadOnlyCollection<string>? uncheckedIds,
        bool wasCancelled = false)
    {
        foreach (KnownUpdate known in knownUpdates)
        {
            bool installed = known.App.Status is ApplicationStatus.Installed or ApplicationStatus.AlreadyInstalled;
            bool notReached = wasCancelled && known.App.Status == ApplicationStatus.Pending;
            if (!installed && !notReached)
            {
                continue;
            }

            if (!wasCancelled && uncheckedIds is not null &&
                !uncheckedIds.Contains(known.App.AppId, StringComparer.OrdinalIgnoreCase))
            {
                continue;
            }

            // "Installed" in the place of a version does not take the place of a known one.
            string currentVersion = VersionServiceImpl.IsVersion(known.App.CurrentVersion) ||
                !VersionServiceImpl.IsVersion(known.CurrentVersion)
                    ? known.App.CurrentVersion
                    : known.CurrentVersion;
            if (VersionServiceImpl.IsVersion(currentVersion) && !string.IsNullOrEmpty(known.AvailableVersion) &&
                VersionServiceImpl.CompareVersions(currentVersion, known.AvailableVersion) >= 0)
            {
                continue;
            }

            known.App.Status = ApplicationStatus.UpdateAvailable;
            known.App.CurrentVersion = currentVersion;
            known.App.AvailableVersion = known.AvailableVersion;
            known.App.StatusMessage = Resources.Resources.Status_UpdateAvailable;
        }
    }

    private const int NamedUncheckedApplications = 3;
    private const string NameSeparator = ", ";

    private void ShowUpdateCheckFailure(bool failed, IReadOnlyCollection<string>? uncheckedIds) =>
        UpdateCheckNotice = failed ? FormatUpdateCheckFailure(uncheckedIds) : string.Empty;

    // Names the applications when the failure is theirs; general when the whole check failed.
    private string FormatUpdateCheckFailure(IReadOnlyCollection<string>? uncheckedIds)
    {
        if (uncheckedIds is null)
        {
            return Resources.Resources.Apps_UpdateCheckFailed;
        }

        HashSet<string> ids = new(uncheckedIds, StringComparer.OrdinalIgnoreCase);
        List<string> names = _allApplications
            .Where(app => ids.Contains(app.AppId))
            .Select(app => app.Name)
            .Order(StringComparer.CurrentCultureIgnoreCase)
            .Take(NamedUncheckedApplications)
            .ToList();
        if (names.Count == 0)
        {
            return Resources.Resources.Apps_UpdateCheckFailed;
        }

        string listed = string.Join(NameSeparator, names);
        int others = ids.Count - names.Count;
        return others == 0
            ? string.Format(CultureInfo.CurrentCulture, Resources.Resources.Apps_UpdateCheckFailedFor, listed)
            : string.Format(CultureInfo.CurrentCulture, Resources.Resources.Apps_UpdateCheckFailedForMore, listed, others);
    }

    partial void OnScannedCountChanged(int value)
    {
        _externalProgressCallback?.Invoke(value, ScanTotalCount);
    }
    private bool CanScan => !IsScanning && !IsBusy && _allApplications.Count > 0;
    [RelayCommand(CanExecute = nameof(CanScan))]
    private async Task ScanAsync()
    {
        if (_allApplications.Count == 0)
        {
            _externalCompletionCallback?.Invoke(0);
            return;
        }

        // A scan resets the statuses a running operation is building.
        if (IsBusy)
        {
            _externalCompletionCallback?.Invoke(UpdatesAvailableCount);
            return;
        }
        bool hasActiveScanFilter =
            HasSearchFilter ||
            HasCategoryFilter ||
            (HasStatusFilter && SelectedStatusFilter != StatusFilterOption.HasUpdates);
        List<ApplicationModel> appsToScan = hasActiveScanFilter
            ? _allApplications.Where(IsInScanScope).ToList()
            : _allApplications;
        if (appsToScan.Count == 0)
        {
            _externalCompletionCallback?.Invoke(UpdatesAvailableCount);
            return;
        }
        AppScanResult? scanResult = null;
        Action<int>? completionCallback = _externalCompletionCallback;
        _lastOperationType = "scan";
        IsScanning = true;
        List<KnownUpdate> knownUpdates = CaptureKnownUpdates(appsToScan);
        UpdateCheckNotice = string.Empty;
        ResetScanState(appsToScan, resetGlobalCounters: !hasActiveScanFilter);
        _scanCancellationTokenSource = new CancellationTokenSource();
        try
        {
            scanResult = await _scanCoordinator.ScanAsync(
                appsToScan,
                CreateScanProgress(),
                _scanCancellationTokenSource.Token);
            _lastOperationType = string.Empty;
        }
        finally
        {
            IsScanning = false;
            _scanCancellationTokenSource?.Dispose();
            _scanCancellationTokenSource = null;
            await InvokeOnUiAsync(() =>
            {
                bool checkFailed = scanResult?.UpdateCheckFailed == true;
                bool interrupted = scanResult is null || scanResult.WasCancelled;
                if (checkFailed || interrupted)
                {
                    RestoreKnownUpdates(knownUpdates, scanResult?.UncheckedIds, interrupted);
                }

                ShowUpdateCheckFailure(checkFailed, scanResult?.UncheckedIds);

                if (hasActiveScanFilter)
                {
                    UpdateCounters();
                }
                else if (interrupted || checkFailed)
                {
                    UpdateCounters();
                }
                else
                {
                    InstalledCount = scanResult!.InstalledCount;
                    UpdatesAvailableCount = scanResult.UpdatesAvailableCount;
                }

                ApplyFilter();
                RefreshSelectionActionState();
                CommandManager.InvalidateRequerySuggested();
                completionCallback?.Invoke(UpdatesAvailableCount);
            });
        }
    }

    private bool IsInScanScope(ApplicationModel app)
    {
        if (!string.IsNullOrWhiteSpace(SearchText))
        {
            bool matchesSearch =
                app.Name.Contains(SearchText, StringComparison.OrdinalIgnoreCase) ||
                app.AppId.Contains(SearchText, StringComparison.OrdinalIgnoreCase) ||
                app.Description.Contains(SearchText, StringComparison.OrdinalIgnoreCase);
            if (!matchesSearch)
            {
                return false;
            }
        }

        if (!string.IsNullOrEmpty(SelectedCategory) &&
            SelectedCategory != Resources.Resources.Apps_CategoryAll &&
            !app.Category.Equals(SelectedCategory, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        return SelectedStatusFilter switch
        {
            StatusFilterOption.Installed => InstalledState.IsInstalled(app.Status),
            StatusFilterOption.NotInstalled => !InstalledState.IsInstalled(app.Status),
            StatusFilterOption.Selected => app.IsSelected,
            StatusFilterOption.Favorites => app.IsFavorite,
            StatusFilterOption.HasUpdates => true,
            StatusFilterOption.Failed => app.Status == ApplicationStatus.Failed,
            _ => true
        };
    }

    [RelayCommand(CanExecute = nameof(CanRunOnOneApplication))]
    private async Task ScanAppAsync(ApplicationModel? app)
    {
        if (app == null || IsScanning || IsBusy) return;
        List<KnownUpdate> knownUpdates = CaptureKnownUpdates([app]);
        UpdateCheckNotice = string.Empty;
        PrepareAppForScan(app);
        try
        {
            AppScanResult result = await _scanCoordinator.ScanAsync([app]);
            if (result.UpdateCheckFailed || result.WasCancelled)
            {
                RestoreKnownUpdates(knownUpdates, result.UncheckedIds, result.WasCancelled);
                ShowUpdateCheckFailure(result.UpdateCheckFailed, result.UncheckedIds);
            }

            UpdateCounters();
            RefreshSelectionActionState();
        }
        catch (DetectionException ex)
        {
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = FormatLocalized("Apps_Error_DetectionFailed", "Detection failed: {0}", ex.Message);
            app.ErrorMessage = ex.Message;
            _logger.LogError($"DetectionException in ScanAppAsync for {ex.ApplicationId}", ex);
        }
        catch (PowerShellBridgeException ex)
        {
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = FormatLocalized("Apps_Error_PowerShell", "PowerShell error: {0}", ex.Message);
            app.ErrorMessage = ex.Message;
            _logger.LogError("PowerShellBridgeException in ScanAppAsync", ex);
        }
        catch (Exception ex)
        {
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = ex.Message;
            app.ErrorMessage = ex.Message;
            _logger.LogError("Unexpected exception in ScanAppAsync", ex);
        }
    }
    private bool CanScanSelected => !IsBusy;

    [RelayCommand(CanExecute = nameof(CanScanSelected))]
    private async Task ScanSelectedAsync()
    {
        List<ApplicationModel> selectedApps = _allApplications.Where(a => a.IsSelected).ToList();
        if (selectedApps.Count == 0 || IsScanning || IsBusy) return;
        IsScanning = true;
        List<KnownUpdate> knownUpdates = CaptureKnownUpdates(selectedApps);
        UpdateCheckNotice = string.Empty;
        AppScanResult? scanResult = null;
        ResetScanState(selectedApps, resetGlobalCounters: false);
        _scanCancellationTokenSource = new CancellationTokenSource();
        try
        {
            scanResult = await _scanCoordinator.ScanAsync(
                selectedApps,
                CreateScanProgress(),
                _scanCancellationTokenSource.Token);
        }
        finally
        {
            IsScanning = false;
            _scanCancellationTokenSource?.Dispose();
            _scanCancellationTokenSource = null;
            await InvokeOnUiAsync(() =>
            {
                bool interrupted = scanResult is null || scanResult.WasCancelled;
                if (scanResult?.UpdateCheckFailed == true || interrupted)
                {
                    RestoreKnownUpdates(knownUpdates, scanResult?.UncheckedIds, interrupted);
                    ShowUpdateCheckFailure(scanResult?.UpdateCheckFailed == true, scanResult?.UncheckedIds);
                }

                UpdateCounters();
                RefreshSelectionActionState();
                CommandManager.InvalidateRequerySuggested();
            });
        }
    }
    [RelayCommand]
    private void CancelScan() => _scanCancellationTokenSource?.Cancel();

    private IProgress<AppOperationProgress> CreateScanProgress() =>
        new Progress<AppOperationProgress>(ApplyScanProgress);

    private void ApplyScanProgress(AppOperationProgress progress)
    {
        ScanTotalCount = progress.Total;
        ScannedCount = progress.Completed;
    }

    private void ResetScanState(IReadOnlyCollection<ApplicationModel> apps, bool resetGlobalCounters)
    {
        ApplyScanProgress(new AppOperationProgress(0, apps.Count, Current: null));
        if (resetGlobalCounters)
        {
            InstalledCount = 0;
            UpdatesAvailableCount = 0;
        }
        foreach (ApplicationModel app in apps) PrepareAppForScan(app);
    }

    private static void PrepareAppForScan(ApplicationModel app)
    {
        app.Status = ApplicationStatus.Pending;
        app.StatusMessage = Resources.Resources.Status_Checking;
        app.CurrentVersion = string.Empty;
        app.AvailableVersion = string.Empty;
        app.ErrorMessage = null;
    }

    private static async Task InvokeOnUiAsync(Action action)
    {
        Dispatcher? dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher == null || dispatcher.CheckAccess())
        {
            action();
            return;
        }

        await dispatcher.InvokeAsync(action);
    }
}
