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

using WinForge.GUI.Models;
using WinForge.GUI.Resources;
using WinForge.GUI.Services.Coordinators.Internal;
using WinForge.GUI.Services.Resume;

namespace WinForge.GUI.Services.Coordinators;

/// <summary>
/// Coordinates update discovery and update application workflows outside the ViewModel.
/// </summary>
public sealed class AppUpdateCoordinator : IAppUpdateCoordinator
{
    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IAppSettingsService _settingsService;
    private readonly IBatchResumeService _resumeService;
    private readonly ILoggerFactory _loggerFactory;
    private readonly ILoggingService _logger;
    private readonly IgnoredUpdateStore _ignoredUpdates;

    public AppUpdateCoordinator(
        IPowerShellBridge powerShellBridge,
        IAppSettingsService settingsService,
        IBatchResumeService resumeService,
        ILoggerFactory? loggerFactory = null,
        IgnoredUpdateStore? ignoredUpdates = null)
    {
        _powerShellBridge = powerShellBridge ?? throw new ArgumentNullException(nameof(powerShellBridge));
        _settingsService = settingsService ?? throw new ArgumentNullException(nameof(settingsService));
        _resumeService = resumeService ?? throw new ArgumentNullException(nameof(resumeService));
        _loggerFactory = loggerFactory ?? new LoggerFactory();
        _logger = _loggerFactory.CreateLogger<AppUpdateCoordinator>();
        _ignoredUpdates = ignoredUpdates ?? new IgnoredUpdateStore(settingsService, _loggerFactory);
    }

    /// <inheritdoc/>
    public async Task<AppUpdateScanResult> ScanForUpdatesAsync(
        IReadOnlyCollection<ApplicationModel> installedApps,
        bool forceRefresh = false,
        IProgress<AppOperationProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(installedApps);

        if (installedApps.Count == 0)
        {
            return new AppUpdateScanResult(0, 0, WasCancelled: false);
        }

        if (forceRefresh)
        {
            await InvalidateUpdateCacheBestEffortAsync().ConfigureAwait(false);
        }

        List<ApplicationModel> apps = installedApps.ToList();
        int maxParallelScans = Math.Clamp(_settingsService.LoadSettings().MaxParallelScans, 1, 20);
        AppOperationRunner runner = new AppOperationRunner(maxParallelScans, _loggerFactory);
        // The counts below leave the held updates out
        apps.ForEach(_ignoredUpdates.Track);

        try
        {
            IReadOnlyList<AppUpdateScanItemResult> itemResults = await runner.RunAsync(
                apps,
                CheckApplicationUpdateAsync,
                app => app,
                progress,
                cancellationToken).ConfigureAwait(false);

            int failedChecks = itemResults.Count(result => result.CheckFailed);
            await _ignoredUpdates.CheckReleaseAgesAsync(apps, _ => failedChecks == 0, cancellationToken)
                .ConfigureAwait(false);

            return new AppUpdateScanResult(
                apps.Count,
                apps.Count(InstalledState.IsUpdatable),
                cancellationToken.IsCancellationRequested)
            {
                FailedCount = failedChecks
            };
        }
        catch (OperationCanceledException)
        {
            return new AppUpdateScanResult(
                apps.Count,
                apps.Count(InstalledState.IsUpdatable),
                WasCancelled: true);
        }
    }

    /// <inheritdoc/>
    public async Task<AppUpdateResult> UpdateAsync(
        IReadOnlyCollection<ApplicationModel> applications,
        IProgress<AppOperationProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(applications);

        if (applications.Count == 0)
        {
            return new AppUpdateResult(0, 0, 0, 0, WasCancelled: false);
        }

        List<ApplicationModel> apps = applications.ToList();
        int updatedCount = 0;
        int failedCount = 0;
        int skippedCount = 0;
        int completed = 0;
        bool wasCancelled = false;
        int restartRequiredCount = 0;
        int updateUnavailableCount = 0;

        Guid batchId = await _resumeService.BeginBatchAsync(
            BatchOperationKind.Update,
            apps.Select(app => app.AppId).ToArray(),
            new BatchOptions(ForceUpdate: false),
            cancellationToken).ConfigureAwait(false);

        try
        {
            foreach (ApplicationModel? app in apps)
            {
                if (cancellationToken.IsCancellationRequested)
                {
                    wasCancelled = true;
                    skippedCount += apps.Count - completed;
                    break;
                }

                AppUpdateItemResult itemResult = await UpdateApplicationAsync(app, cancellationToken).ConfigureAwait(false);
                completed++;
                if (itemResult.RestartRequired)
                {
                    restartRequiredCount++;
                }

                switch (itemResult.Status)
                {
                    case AppUpdateItemStatus.Updated:
                        updatedCount++;
                        break;
                    case AppUpdateItemStatus.Failed:
                        failedCount++;
                        break;
                    case AppUpdateItemStatus.Skipped:
                        skippedCount++;
                        wasCancelled = true;
                        break;
                    case AppUpdateItemStatus.Unavailable:
                        updateUnavailableCount++;
                        break;
                }

                // Checkpoint inline since UpdateAsync is sequential and does not go through
                // AppOperationRunner. The runner-based callback path is reserved for the
                // parallel Install / Uninstall coordinators.
                try
                {
                    await _resumeService.AppendCompletedAsync(
                        batchId,
                        app.AppId,
                        ToOutcome(itemResult.Status),
                        cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    _logger.LogWarning($"[AppUpdateCoordinator] Checkpoint append failed for {app.AppId}: {ex.Message}");
                    throw;
                }

                progress?.Report(new AppOperationProgress(completed, apps.Count, app));
            }
        }
        catch (OperationCanceledException)
        {
            // UpdateApplicationAsync absorbs OperationCanceledException by design, so
            // this catch only fires when AppendCompletedAsync observes the same token
            // mid-batch. Preserve the original UpdateAsync contract that does not
            // throw on cancel; the wasCancelled signal is propagated through the
            // returned result instead.
            wasCancelled = true;
            skippedCount += apps.Count - completed;
        }

        // Mark with CancellationToken.None so the Completed transition is never lost
        // due to a late cancellation; a real crash bypasses this line entirely and
        // leaves the file in BatchState.InProgress, which is exactly the signal we
        // want for the next-startup resume prompt.
        await _resumeService.MarkBatchCompletedAsync(batchId, CancellationToken.None).ConfigureAwait(false);

        return new AppUpdateResult(apps.Count, updatedCount, failedCount, skippedCount, wasCancelled)
        {
            RestartRequiredCount = restartRequiredCount,
            UpdateUnavailableCount = updateUnavailableCount
        };
    }

    private static BatchItemOutcome ToOutcome(AppUpdateItemStatus status) => status switch
    {
        AppUpdateItemStatus.Updated => BatchItemOutcome.Updated,
        AppUpdateItemStatus.Failed => BatchItemOutcome.Failed,
        AppUpdateItemStatus.Skipped => BatchItemOutcome.Skipped,
        AppUpdateItemStatus.Unavailable => BatchItemOutcome.UpdateUnavailable,
        _ => throw new ArgumentOutOfRangeException(nameof(status), status, null)
    };

    private async Task<AppUpdateScanItemResult> CheckApplicationUpdateAsync(
        ApplicationModel app,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        bool hadUpdate = app.Status == ApplicationStatus.UpdateAvailable;
        app.StatusMessage = Resources.Resources.Common_Loading;
        UpdateCheckResult result = await _powerShellBridge.CheckApplicationUpdateAsync(app).ConfigureAwait(false);

        if (result.HasUpdate)
        {
            app.Status = ApplicationStatus.UpdateAvailable;
            app.CurrentVersion = result.CurrentVersion;
            app.AvailableVersion = result.AvailableVersion;
            app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
            return new AppUpdateScanItemResult(HasUpdate: true);
        }

        // No answer (an error, or no version for an application known to be outdated)
        // proves nothing: what was known stays.
        if (result.ErrorMessage is not null || (hadUpdate && string.IsNullOrEmpty(result.CurrentVersion)))
        {
            app.StatusMessage = hadUpdate
                ? Resources.Resources.Status_UpdateAvailable
                : Resources.Resources.Status_Installed;
            return new AppUpdateScanItemResult(HasUpdate: hadUpdate) { CheckFailed = true };
        }

        app.Status = ApplicationStatus.Installed;
        app.CurrentVersion = result.CurrentVersion;
        app.AvailableVersion = string.Empty;
        app.StatusMessage = Resources.Resources.Status_Installed;
        return new AppUpdateScanItemResult(HasUpdate: false);
    }

    private async Task<AppUpdateItemResult> UpdateApplicationAsync(
        ApplicationModel app,
        CancellationToken cancellationToken)
    {
        // Read before any status change: a retry starts from Failed.
        bool wasPresent = app.IsPresentAfterFailedUpdate || app.Status is ApplicationStatus.Installed or
            ApplicationStatus.AlreadyInstalled or ApplicationStatus.UpdateAvailable;

        try
        {
            cancellationToken.ThrowIfCancellationRequested();

            ApplicationStatus previousStatus = app.Status;
            app.Status = ApplicationStatus.Updating;
            app.StatusMessage = Resources.Resources.Status_Updating;

            InstallResult result = await _powerShellBridge.UpdateApplicationAsync(
                app,
                progress => app.StatusMessage = progress).ConfigureAwait(false);

            app.LogOutput = result.Logs;

            if (result.UpdateUnavailable)
            {
                // Nothing was changed and nothing proves it is up to date.
                app.Status = previousStatus;
                app.IsPresentAfterFailedUpdate = wasPresent && previousStatus == ApplicationStatus.Failed;
                app.StatusMessage = result.UnavailableReason is null
                    ? Resources.Resources.Status_UpdateUnavailable
                    : result.Message;
                return AppUpdateItemResult.Unavailable();
            }

            if (result.Success)
            {
                await RefreshUpdatedApplicationAsync(app, forceRefresh: true).ConfigureAwait(false);
                if (result.RestartRequired)
                {
                    app.StatusMessage = Resources.Resources.Status_RestartRequired;
                }

                return AppUpdateItemResult.Updated() with { RestartRequired = result.RestartRequired };
            }

            app.IsPresentAfterFailedUpdate = wasPresent;
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = Resources.Resources.Status_Failed;
            app.ErrorMessage = result.Message;
            return AppUpdateItemResult.Failed();
        }
        catch (OperationCanceledException)
        {
            app.Status = ApplicationStatus.Skipped;
            app.StatusMessage = Resources.Resources.Status_Skipped;
            return AppUpdateItemResult.Skipped();
        }
        catch (Exception ex)
        {
            app.IsPresentAfterFailedUpdate = wasPresent;
            app.Status = ApplicationStatus.Failed;
            app.StatusMessage = Resources.Resources.Status_Failed;
            app.ErrorMessage = ex.Message;
            return AppUpdateItemResult.Failed();
        }
    }

    private async Task RefreshUpdatedApplicationAsync(ApplicationModel app, bool forceRefresh)
    {
        UpdateCheckResult updateCheck = await _powerShellBridge.CheckApplicationUpdateAsync(app, forceRefresh).ConfigureAwait(false);

        if (!string.IsNullOrEmpty(updateCheck.CurrentVersion))
        {
            app.CurrentVersion = updateCheck.CurrentVersion;
        }
        else if (!string.IsNullOrEmpty(app.AvailableVersion))
        {
            app.CurrentVersion = app.AvailableVersion;
        }

        if (updateCheck.HasUpdate)
        {
            app.AvailableVersion = updateCheck.AvailableVersion;
            app.Status = ApplicationStatus.UpdateAvailable;
            app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
            return;
        }

        app.AvailableVersion = string.Empty;
        app.Status = ApplicationStatus.Installed;
        app.StatusMessage = Resources.Resources.Status_Installed;
    }

    private async Task InvalidateUpdateCacheBestEffortAsync()
    {
        try
        {
            await _powerShellBridge.InvalidateUpdateCacheAsync().ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"[AppUpdateCoordinator] Update cache invalidation failed: {ex.Message}");
        }
    }

    private sealed record AppUpdateScanItemResult(bool HasUpdate)
    {
        public bool CheckFailed { get; init; }
    }

    private enum AppUpdateItemStatus
    {
        Updated,
        Failed,
        Skipped,
        Unavailable
    }

    private sealed record AppUpdateItemResult(AppUpdateItemStatus Status)
    {
        public bool RestartRequired { get; init; }
        public static AppUpdateItemResult Unavailable() => new(AppUpdateItemStatus.Unavailable);
        public static AppUpdateItemResult Updated() => new(AppUpdateItemStatus.Updated);
        public static AppUpdateItemResult Failed() => new(AppUpdateItemStatus.Failed);
        public static AppUpdateItemResult Skipped() => new(AppUpdateItemStatus.Skipped);
    }
}
