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

using System.Collections.Concurrent;
using System.Text;
using WinForge.GUI.Models;
using WinForge.GUI.Resources;
using WinForge.GUI.Services.Coordinators.Internal;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services.Coordinators;

/// <summary>
/// Coordinates application installation status scans and update detection.
/// </summary>
public sealed class AppScanCoordinator : IAppScanCoordinator
{
    // What winget puts at the end of a value it cut.
    private const char CutValueMarker = '\u2026';

    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IApplicationDetectionService _detectionService;
    private readonly IAppSettingsService _settingsService;
    private readonly ILoggerFactory _loggerFactory;
    private readonly ILoggingService _logger;
    private readonly IgnoredUpdateStore _ignoredUpdates;

    public AppScanCoordinator(
        IPowerShellBridge powerShellBridge,
        IApplicationDetectionService detectionService,
        IAppSettingsService settingsService,
        ILoggerFactory? loggerFactory = null,
        IgnoredUpdateStore? ignoredUpdates = null)
    {
        _powerShellBridge = powerShellBridge ?? throw new ArgumentNullException(nameof(powerShellBridge));
        _detectionService = detectionService ?? throw new ArgumentNullException(nameof(detectionService));
        _settingsService = settingsService ?? throw new ArgumentNullException(nameof(settingsService));
        _loggerFactory = loggerFactory ?? new LoggerFactory();
        _logger = _loggerFactory.CreateLogger<AppScanCoordinator>();
        _ignoredUpdates = ignoredUpdates ?? new IgnoredUpdateStore(settingsService, _loggerFactory);
    }

    private volatile bool _updateCheckFailed;

    private volatile bool _batchCheckFailed;
    private readonly ConcurrentDictionary<string, byte> _uncheckedIds = new(StringComparer.OrdinalIgnoreCase);

    /// <inheritdoc/>
    public bool LastUpdateCheckFailed => _updateCheckFailed;

    /// <inheritdoc/>
    public IReadOnlyCollection<string>? LastUncheckedIds => _batchCheckFailed ? null : _uncheckedIds.Keys.ToList();

    /// <inheritdoc/>
    public async Task<AppScanResult> ScanAsync(
        IReadOnlyCollection<ApplicationModel> applications,
        IProgress<AppOperationProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(applications);

        if (applications.Count == 0)
        {
            return new AppScanResult(0, 0, 0, WasCancelled: false);
        }

        List<ApplicationModel> apps = applications.ToList();
        _updateCheckFailed = false;
        _batchCheckFailed = false;
        _uncheckedIds.Clear();
        // The counts below leave the held updates out
        apps.ForEach(_ignoredUpdates.Track);

        try
        {
            Dictionary<string, BatchAppStatus>? batchResults = await _powerShellBridge.GetBatchApplicationStatusAsync(apps).ConfigureAwait(false);
            if (batchResults != null)
            {
                _logger.LogInfo($"Batch detection succeeded: {batchResults.Count} apps checked");
                return await ScanWithBatchResultsAsync(
                    apps,
                    batchResults,
                    progress,
                    cancellationToken).ConfigureAwait(false);
            }

            AppOperationRunner runner = CreateRunner();
            IReadOnlyList<AppScanItemResult> itemResults = await runner.RunAsync(
                apps,
                ScanApplicationAsync,
                app => app,
                progress,
                cancellationToken).ConfigureAwait(false);

            await CheckReleaseAgesAsync(apps, _ => true, cancellationToken).ConfigureAwait(false);

            return BuildResult(apps, itemResults, WasCancelled: false) with
            {
                UpdateCheckFailed = _updateCheckFailed,
                UncheckedIds = LastUncheckedIds
            };
        }
        catch (OperationCanceledException)
        {
            return BuildResultFromCurrentState(apps, WasCancelled: true);
        }
    }

    private async Task<AppScanResult> ScanWithBatchResultsAsync(
        IReadOnlyList<ApplicationModel> apps,
        IReadOnlyDictionary<string, BatchAppStatus> batchResults,
        IProgress<AppOperationProgress>? progress,
        CancellationToken cancellationToken)
    {
        List<ApplicationModel> installedApps = new List<ApplicationModel>();
        int installedCount = 0;
        int completed = 0;
        HashSet<ApplicationModel> unsure = [];

        foreach (ApplicationModel app in apps)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (batchResults.TryGetValue(app.AppId, out BatchAppStatus? batchStatus))
            {
                if (batchStatus.IsInconclusive)
                {
                    unsure.Add(app);
                }

                app.Status = batchStatus.Status;
                if (InstalledState.IsInstalled(batchStatus.Status))
                {
                    app.StatusMessage = Resources.Resources.Status_Installed;
                    if (!string.IsNullOrEmpty(batchStatus.Version))
                    {
                        app.CurrentVersion = batchStatus.Version;
                    }

                    installedCount++;
                    installedApps.Add(app);
                }
                else
                {
                    app.StatusMessage = Resources.Resources.Status_Missing;
                }
            }
            else
            {
                unsure.Add(app);
                app.Status = ApplicationStatus.Pending;
                app.StatusMessage = Resources.Resources.Status_Missing;
            }

            completed++;
            progress?.Report(new AppOperationProgress(completed, apps.Count, app));
        }

        if (installedApps.Count > 0)
        {
            await CheckBatchUpdatesAsync(installedApps, cancellationToken).ConfigureAwait(false);
        }

        await CheckReleaseAgesAsync(apps, app => !unsure.Contains(app), cancellationToken).ConfigureAwait(false);

        int updatesCount = installedApps.Count(InstalledState.IsUpdatable);

        return new AppScanResult(apps.Count, installedCount, updatesCount, WasCancelled: false)
        {
            UpdateCheckFailed = _updateCheckFailed,
            UncheckedIds = LastUncheckedIds
        };
    }

    // A check that failed says nothing about whether an application still has an update
    private Task CheckReleaseAgesAsync(
        IReadOnlyList<ApplicationModel> apps,
        Func<ApplicationModel, bool> isSure,
        CancellationToken cancellationToken) =>
        _ignoredUpdates.CheckReleaseAgesAsync(
            apps,
            app => !_batchCheckFailed && !_uncheckedIds.ContainsKey(app.AppId) && isSure(app),
            cancellationToken);

    private async Task CheckBatchUpdatesAsync(
        IReadOnlyList<ApplicationModel> installedApps,
        CancellationToken cancellationToken)
    {
        try
        {
            IReadOnlyList<UpdateInfo> batchUpdates = await _detectionService.GetAvailableUpdatesAsync().ConfigureAwait(false);
            if (_detectionService is IUpdateCheckStatus { LastUpdateCheckFailed: true })
            {
                _updateCheckFailed = true;
                _batchCheckFailed = true;
            }

            if (batchUpdates.Count > 0)
            {
                int matchedUpdates = ApplyBatchUpdates(installedApps, batchUpdates, cancellationToken);
                matchedUpdates += await CheckCutUpdatesAsync(installedApps, batchUpdates, cancellationToken).ConfigureAwait(false);
                _logger.LogInfo($"Batch update check: {batchUpdates.Count} updates found, {matchedUpdates} matched");
                return;
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _updateCheckFailed = true;
            _batchCheckFailed = true;
            _logger.LogWarning($"Batch update detection failed, falling back to individual checks: {ex.Message}");
        }

        List<ApplicationModel> appsNeedingIndividualCheck = installedApps
            .Where(a => string.IsNullOrEmpty(a.CurrentVersion))
            .ToList();

        if (appsNeedingIndividualCheck.Count == 0)
        {
            return;
        }

        AppOperationRunner runner = CreateRunner();
        await runner.RunAsync(
            appsNeedingIndividualCheck,
            CheckAppUpdateAsync,
            app => app,
            progress: null,
            cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// A cut id in the batch answer is neither a match nor a miss: each application it may
    /// designate is asked for alone.
    /// </summary>
    private async Task<int> CheckCutUpdatesAsync(
        IReadOnlyList<ApplicationModel> installedApps,
        IReadOnlyList<UpdateInfo> batchUpdates,
        CancellationToken cancellationToken)
    {
        int matchedUpdates = 0;

        foreach (ApplicationModel app in installedApps)
        {
            string? target = PackageMatcher.Identities.GetValueOrDefault(app.AppId)?.WingetId;
            if (app.Status == ApplicationStatus.UpdateAvailable ||
                string.IsNullOrEmpty(target) ||
                !batchUpdates.Any(update => IsCutForm(update.Id, target)))
            {
                continue;
            }

            AppScanItemResult result = await CheckAppUpdateAsync(app, cancellationToken).ConfigureAwait(false);
            if (result.HasUpdate)
            {
                matchedUpdates++;
            }
        }

        return matchedUpdates;
    }

    private static bool IsCutForm(string listedId, string id)
    {
        return listedId.EndsWith(CutValueMarker) &&
            id.StartsWith(listedId.TrimEnd(CutValueMarker), StringComparison.OrdinalIgnoreCase);
    }

    private int ApplyBatchUpdates(
        IReadOnlyList<ApplicationModel> installedApps,
        IReadOnlyList<UpdateInfo> batchUpdates,
        CancellationToken cancellationToken)
    {
        Dictionary<string, UpdateInfo> updateLookup = new Dictionary<string, UpdateInfo>(StringComparer.OrdinalIgnoreCase);
        foreach (UpdateInfo update in batchUpdates)
        {
            if (!updateLookup.TryAdd(update.Id, update))
            {
                _logger.LogWarning($"Duplicate update id ignored: {update.Id}");
            }
        }
        int matchedUpdates = 0;

        foreach (ApplicationModel app in installedApps)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (updateLookup.TryGetValue(app.AppId, out UpdateInfo? directUpdate))
            {
                if (ApplyUpdateInfo(app, directUpdate))
                {
                    matchedUpdates++;
                }

                continue;
            }

            UpdateInfo? matchingUpdate = batchUpdates.FirstOrDefault(u => IsUpdateMatch(app, u));

            if (matchingUpdate != null && ApplyUpdateInfo(app, matchingUpdate))
            {
                matchedUpdates++;
            }
        }

        return matchedUpdates;
    }

    /// <summary>
    /// An update concerns an application only when it names the id the update command
    /// targets: never a part of an id or of a name, nor another edition.
    /// </summary>
    private static bool IsUpdateMatch(ApplicationModel app, UpdateInfo update)
    {
        CatalogueIdentity? identity = PackageMatcher.Identities.GetValueOrDefault(app.AppId);
        string? target = string.Equals(update.Source, UpdateSourcePolicy.SourceChocolatey, StringComparison.OrdinalIgnoreCase)
            ? identity?.ChocolateyId
            : identity?.WingetId;

        return string.Equals(update.Id, target, StringComparison.OrdinalIgnoreCase);
    }

    private static bool ApplyUpdateInfo(ApplicationModel app, UpdateInfo updateInfo)
    {
        // A text without digits, such as "Installed", is no version and is never compared: the
        // installed version of the same answer replaces it, when it gives one.
        string currentVersion = VersionServiceImpl.IsVersion(app.CurrentVersion)
            ? app.CurrentVersion
            : updateInfo.CurrentVersion;
        if (!VersionServiceImpl.IsVersion(currentVersion))
        {
            return false;
        }

        app.CurrentVersion = currentVersion;
        if (string.IsNullOrEmpty(updateInfo.NewVersion) ||
            VersionServiceImpl.CompareVersions(currentVersion, updateInfo.NewVersion) >= 0)
        {
            return false;
        }

        app.Status = ApplicationStatus.UpdateAvailable;
        app.AvailableVersion = updateInfo.NewVersion;
        app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
        return true;
    }

    private async Task<AppScanItemResult> CheckAppUpdateAsync(
        ApplicationModel app,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        UpdateCheckResult updateResult = await _powerShellBridge.CheckApplicationUpdateAsync(app).ConfigureAwait(false);
        NoteCheckFailure(app, updateResult);
        if (updateResult.HasUpdate)
        {
            app.Status = ApplicationStatus.UpdateAvailable;
            app.CurrentVersion = updateResult.CurrentVersion;
            app.AvailableVersion = updateResult.AvailableVersion;
            app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
            return new AppScanItemResult(IsInstalled: true, HasUpdate: true);
        }

        app.CurrentVersion = updateResult.CurrentVersion;
        return new AppScanItemResult(IsInstalled: true, HasUpdate: false);
    }

    private async Task<AppScanItemResult> ScanApplicationAsync(
        ApplicationModel app,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        ApplicationStatus status = await _powerShellBridge.GetApplicationStatusAsync(app.AppId).ConfigureAwait(false);
        if (InstalledState.IsInstalled(status))
        {
            app.Status = status;

            UpdateCheckResult updateResult = await _powerShellBridge.CheckApplicationUpdateAsync(app).ConfigureAwait(false);
            NoteCheckFailure(app, updateResult);
            if (updateResult.HasUpdate)
            {
                app.Status = ApplicationStatus.UpdateAvailable;
                app.CurrentVersion = updateResult.CurrentVersion;
                app.AvailableVersion = updateResult.AvailableVersion;
                app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
                return new AppScanItemResult(IsInstalled: true, HasUpdate: true);
            }

            app.CurrentVersion = updateResult.CurrentVersion;
            app.StatusMessage = Resources.Resources.Status_Installed;
            return new AppScanItemResult(IsInstalled: true, HasUpdate: false);
        }

        app.Status = status;
        app.StatusMessage = Resources.Resources.Status_Missing;
        return new AppScanItemResult(IsInstalled: false, HasUpdate: false);
    }

    private AppOperationRunner CreateRunner()
    {
        int maxParallelScans = Math.Clamp(_settingsService.LoadSettings().MaxParallelScans, 1, 20);
        return new AppOperationRunner(maxParallelScans, _loggerFactory);
    }

    private static AppScanResult BuildResult(
        IReadOnlyList<ApplicationModel> apps,
        IReadOnlyList<AppScanItemResult> itemResults,
        bool WasCancelled)
    {
        return new AppScanResult(
            apps.Count,
            itemResults.Count(result => result.IsInstalled),
            apps.Count(InstalledState.IsUpdatable),
            WasCancelled);
    }

    private static AppScanResult BuildResultFromCurrentState(
        IReadOnlyList<ApplicationModel> apps,
        bool WasCancelled)
    {
        return new AppScanResult(
            apps.Count,
            apps.Count(app => InstalledState.IsInstalled(app.Status) || app.Status == ApplicationStatus.UpdateAvailable),
            apps.Count(InstalledState.IsUpdatable),
            WasCancelled);
    }

    private void NoteCheckFailure(ApplicationModel app, UpdateCheckResult result)
    {
        if (result.ErrorMessage is not null)
        {
            _updateCheckFailed = true;
            _uncheckedIds.TryAdd(app.AppId, 0);
        }
    }

    private sealed record AppScanItemResult(bool IsInstalled, bool HasUpdate);
}
