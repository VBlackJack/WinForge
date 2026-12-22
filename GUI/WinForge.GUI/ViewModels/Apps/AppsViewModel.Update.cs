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
    /// Whether the ScanUpdates command can execute.
    /// Requires update-scannable apps and no active scanning.
    /// </summary>
    private bool CanScanUpdates =>
        !IsBusy &&
        !IsScanningUpdates &&
        !IsScanning &&
        _allApplications.Any(app => IsUpdateScannableStatus(app.Status));

    /// <summary>
    /// Re-scans installed applications for available updates only.
    /// Faster than full scan as it skips installation detection.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanScanUpdates))]
    private async Task ScanUpdatesAsync()
    {
        if (IsBusy) return;

        _lastOperationType = "scanupdates";
        IsScanningUpdates = true;
        UpdateCheckNotice = string.Empty;

        try
        {
            // Get installed apps only (includes UpdateAvailable which are also installed)
            List<ApplicationModel> installedApps = _allApplications
                .Where(a => InstalledState.IsInstalled(a.Status))
                .ToList();

            if (installedApps.Count == 0)
            {
                _lastOperationType = string.Empty;
                return;
            }

            AppUpdateScanResult result = await _updateCoordinator.ScanForUpdatesAsync(installedApps, forceRefresh: true);
            UpdatesAvailableCount = result.UpdatesAvailableCount;
            ShowUpdateCheckFailure(result.FailedCount > 0);

            // Apply filter to refresh view
            ApplyFilter();
            RefreshSelectionActionState();
            _lastOperationType = string.Empty;
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
        finally
        {
            IsScanningUpdates = false;
        }
    }

    /// <inheritdoc/>
    protected override void OnPropertyChanged(PropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);

        // Raised whenever a selection or a status changes, which also moves the menu item.
        if (e.PropertyName == nameof(SelectedPrimaryActionText))
        {
            UpdateAppCommand.NotifyCanExecuteChanged();
        }
    }

    private static bool IsPresentForUpdate(ApplicationModel app) =>
        IsUpdateScannableStatus(app.Status) || InstalledState.IsUpdatable(app);

    private bool CanUpdateApp(ApplicationModel? app) =>
        app != null && !IsBusy && IsPresentForUpdate(app);

    /// <summary>
    /// Updates a single application.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanUpdateApp))]
    private async Task UpdateAppAsync(ApplicationModel? app)
    {
        if (app == null || IsBusy || RefuseWhileScanning()) return;

        bool wasPresent = IsPresentForUpdate(app);
        SingleOperation = RunningOperation.Update;
        long startTimestamp = Stopwatch.GetTimestamp();
        int succeeded = 0;
        int failed = 1;
        try
        {
            AppUpdateResult result = await _updateCoordinator.UpdateAsync([app]);
            succeeded = result.UpdatedCount;
            failed = result.FailedCount;
            if (result.UpdatedCount > 0 && UpdatesAvailableCount > 0)
            {
                UpdatesAvailableCount--;
            }

            ShowBatchNotice(result.RestartRequiredCount, result.UpdateUnavailableCount);
            RefreshSelectionActionState();
        }
        catch (Exception ex)
        {
            app.IsPresentAfterFailedUpdate = wasPresent;
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = Resources.Resources.Status_Failed;
            app.ErrorMessage = ex.Message;
            ErrorMessage = string.Format(
                CultureInfo.CurrentCulture,
                Resources.Resources.Apps_Error_UpdateSingleFailed,
                app.Name,
                ex.Message);
        }
        finally
        {
            _deploymentStateService.RecordBatch(new BatchSummary(
                BatchOperationKind.Update,
                Total: 1,
                succeeded,
                failed,
                Skipped: Math.Max(0, 1 - succeeded - failed),
                WasCancelled: false,
                Stopwatch.GetElapsedTime(startTimestamp)));
            SingleOperation = RunningOperation.None;
        }
    }

    /// <summary>
    /// Whether the UpdateSelected command can execute.
    /// </summary>
    private bool CanUpdateSelected =>
        _allApplications.Any(InstalledState.IsUpdatable) &&
        !IsBusy;

    private bool CanUpdateOutdatedInSelection => SelectedCount > 0 && !IsBusy;

    /// <summary>
    /// Updates the outdated applications of the selection, and never anything outside it.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanUpdateOutdatedInSelection))]
    private async Task UpdateOutdatedInSelectionAsync()
    {
        if (IsBusy)
        {
            return;
        }

        List<ApplicationModel> outdated = _allApplications
            .Where(a => a.IsSelected && InstalledState.IsUpdatable(a))
            .ToList();
        if (outdated.Count == 0)
        {
            StatusMessage = Resources.Resources.Apps_NothingToUpdateInSelection;
            _toastService?.ShowInfo(Resources.Resources.Apps_NothingToUpdateInSelection);
            return;
        }

        _lastOperationType = "updateSelection";
        await RunUpdateBatchAsync(outdated, CancellationToken.None);
    }

    private static bool IsUpdateScannableStatus(ApplicationStatus status) =>
        InstalledState.IsInstalled(status);

    /// <summary>
    /// Updates all applications with available updates.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanUpdateSelected))]
    private async Task UpdateSelectedAsync()
    {
        // "All" only when nothing is selected: a selection is never widened. A row that
        // was never checked is not known to hold anything, so it does not count.
        bool hasSelection = _allApplications.Any(a => a.IsSelected && a.Status != ApplicationStatus.Pending);
        List<ApplicationModel> appsWithUpdates = _allApplications
            .Where(a => InstalledState.IsUpdatable(a) && (!hasSelection || a.IsSelected))
            .ToList();

        if (appsWithUpdates.Count == 0)
        {
            if (hasSelection)
            {
                StatusMessage = Resources.Resources.Apps_NothingToUpdateInSelection;
                _toastService?.ShowInfo(Resources.Resources.Apps_NothingToUpdateInSelection);
            }

            return;
        }

        _lastOperationType = "update";
        await RunUpdateBatchAsync(appsWithUpdates, CancellationToken.None);
    }

    private async Task<bool> RunUpdateBatchAsync(
        List<ApplicationModel> appsWithUpdates,
        CancellationToken externalCancellation)
    {
        // Retried and resumed updates arrive as failed or unknown: they are updates.
        using IDisposable? deployment = TryBeginDeployment(appsWithUpdates, appsWithUpdates);
        if (deployment is null)
        {
            return false;
        }

        try
        {
            IsInstalling = true;
            IsUpdating = true;
            IsPaused = false;
            _pauseGate.Resume();
            _batchCancellationTokenSource = CancellationTokenSource.CreateLinkedTokenSource(externalCancellation);
            AnnounceCancellationBetweenApplications(_batchCancellationTokenSource.Token);

            ResetBatchProgress(appsWithUpdates.Count);
            SuccessCount = 0;
            FailedCount = 0;
            SkippedCount = 0;
            EstimatedTimeRemaining = Resources.Resources.Progress_Calculating;

            _progressEstimator.Start(appsWithUpdates.Count);

            AppUpdateResult result = await _updateCoordinator.UpdateAsync(
                appsWithUpdates,
                new Progress<AppOperationProgress>(ApplyBatchProgress),
                _batchCancellationTokenSource.Token);

            CompleteBatchProgress(new AppOperationProgress(result.Total, result.Total, Current: null));

            if (result.UpdatedCount > 0)
            {
                UpdatesAvailableCount = Math.Max(0, UpdatesAvailableCount - result.UpdatedCount);
            }

            SuccessCount = result.UpdatedCount;
            FailedCount = result.FailedCount;
            SkippedCount = result.SkippedCount;

            if (result.WasCancelled)
            {
                LastDeploymentResult = DeploymentResult.Cancelled;
            }
            else if (FailedCount == 0)
            {
                LastDeploymentResult = DeploymentResult.Success;
            }
            else if (SuccessCount > 0)
            {
                LastDeploymentResult = DeploymentResult.PartialSuccess;
            }
            else
            {
                LastDeploymentResult = DeploymentResult.Failed;
            }

            SetBatchFailures(appsWithUpdates, retried => RunUpdateBatchAsync(retried, CancellationToken.None));
            IsSummaryDialogOpen = true;
            ShowBatchNotice(result.RestartRequiredCount, result.UpdateUnavailableCount);
            _lastOperationType = string.Empty;
        }
        finally
        {
            IsUpdating = false;
            IsInstalling = false;
            IsPaused = false;
            _batchCancellationTokenSource?.Dispose();
            _batchCancellationTokenSource = null;

            deployment.Dispose();
            RefreshSelectionActionState();
            ApplyFilter();
        }

        return true;
    }
}
