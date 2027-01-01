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

using System.IO;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Management.Automation;
using System.Text;
using WinForge.GUI.Models;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using PS = System.Management.Automation.PowerShell;

namespace WinForge.GUI.Services;

/// <summary>
/// Hybrid application detection service that combines multiple detection methods
/// for optimal performance and coverage.
///
/// Detection priority:
/// 1. Registry scan (fastest, ~20ms for full scan)
/// 2. WinGet PowerShell module (returns objects, ~500ms)
/// 3. AppX packages (Store apps, ~100ms)
///
/// Uses aggressive caching with configurable TTL.
/// </summary>
public class HybridDetectionService : IApplicationDetectionService, IUpdateCheckStatus, IDisposable
{
    private static readonly TimeSpan WingetCliQueryTimeout = TimeSpan.FromMinutes(5);
    private const string TableSeparator = "----------";

    private readonly RegistryDetectionService _registryService;
    private readonly JsonApplicationDetectionService _jsonDetectionService;
    private readonly ILoggingService _logger;

    // Set while one refresh runs; refreshes never overlap.
    private bool _listPartial;
    private readonly IAppxPackageProvider _appxPackageProvider;
    private readonly object _cacheLock = new();
    private readonly SemaphoreSlim _refreshSemaphore = new(1, 1);

    // Cache
    private BatchDetectionResult? _cache;
    private DateTime _cacheTime = DateTime.MinValue;
    private readonly TimeSpan _cacheTtl = TimeSpan.FromMinutes(5);

    // Update cache
    private IReadOnlyList<UpdateInfo>? _updateCache;
    private DateTime _updateCacheTime = DateTime.MinValue;
    private readonly TimeSpan _updateCacheTtl = TimeSpan.FromMinutes(10);

    // Statistics
    private int _cacheHits;
    private int _cacheMisses;
    private readonly List<TimeSpan> _detectionTimes = new();

    // WinGet module availability
    private bool? _winGetModuleAvailable;
    private readonly object _winGetCheckLock = new();

    // Disposal flag
    private bool _disposed;

    /// <summary>
    /// Event raised when the cache is refreshed.
    /// </summary>
    public event EventHandler<CacheRefreshedEventArgs>? CacheRefreshed;

    /// <summary>
    /// Event raised when the cache is invalidated.
    /// </summary>
    public event EventHandler<CacheInvalidatedEventArgs>? CacheInvalidated;

    public HybridDetectionService(
        ILoggerFactory loggerFactory,
        RegistryDetectionService registryService,
        JsonApplicationDetectionService jsonDetectionService,
        IAppxPackageProvider? appxPackageProvider = null)
    {
        _appxPackageProvider = appxPackageProvider ?? AppxPackageProvider.Shared;
        _registryService = registryService ?? throw new ArgumentNullException(nameof(registryService));
        _jsonDetectionService = jsonDetectionService ?? throw new ArgumentNullException(nameof(jsonDetectionService));
        _logger = loggerFactory?.CreateLogger<HybridDetectionService>() ?? throw new ArgumentNullException(nameof(loggerFactory));
    }

    /// <summary>
    /// Invalidates the cache for a specific application after installation/uninstallation.
    /// This triggers an immediate refresh on next access.
    /// </summary>
    /// <param name="appId">The application ID that was modified.</param>
    /// <param name="reason">The reason for invalidation.</param>
    public void InvalidateCacheForApp(string appId, CacheInvalidationReason reason)
    {
        lock (_cacheLock)
        {
            // Remove specific app from cache if present
            if (_cache?.Packages != null && _cache.Packages is Dictionary<string, InstalledPackageInfo> dict)
            {
                dict.Remove(appId);
            }

            // If it's an install/uninstall, we should force a full refresh on next access
            if (reason == CacheInvalidationReason.ApplicationInstalled ||
                reason == CacheInvalidationReason.ApplicationUninstalled)
            {
                _cacheTime = DateTime.MinValue; // Force cache expiration
            }
        }

        CacheInvalidated?.Invoke(this, new CacheInvalidatedEventArgs
        {
            AppId = appId,
            Reason = reason,
            Timestamp = DateTime.UtcNow
        });

        _logger.LogDebug($"Cache invalidated for {appId}: {reason}");
    }

    /// <summary>
    /// Invalidates the entire cache, forcing a refresh on next access.
    /// </summary>
    /// <param name="reason">The reason for invalidation.</param>
    public void InvalidateAllCache(CacheInvalidationReason reason)
    {
        lock (_cacheLock)
        {
            _cacheTime = DateTime.MinValue;
            _updateCacheTime = DateTime.MinValue;
        }

        CacheInvalidated?.Invoke(this, new CacheInvalidatedEventArgs
        {
            AppId = null,
            Reason = reason,
            Timestamp = DateTime.UtcNow
        });

        _logger.LogDebug($"Full cache invalidated: {reason}");
    }

    /// <inheritdoc/>
    public async Task<BatchDetectionResult> GetInstalledPackagesAsync(bool forceRefresh = false)
    {
        // Check cache first
        if (!forceRefresh)
        {
            lock (_cacheLock)
            {
                if (_cache != null && DateTime.UtcNow - _cacheTime < _cacheTtl)
                {
                    Interlocked.Increment(ref _cacheHits);
                    return new BatchDetectionResult
                    {
                        Packages = _cache.Packages,
                        RuleResults = _cache.RuleResults,
                        WingetList = _cache.WingetList,
                        DetectionTime = _cache.DetectionTime,
                        FromCache = true,
                        Timestamp = _cache.Timestamp
                    };
                }
            }
        }

        // Acquire semaphore to prevent concurrent refreshes
        await _refreshSemaphore.WaitAsync();
        try
        {
            // Double-check after acquiring semaphore
            if (!forceRefresh)
            {
                lock (_cacheLock)
                {
                    if (_cache != null && DateTime.UtcNow - _cacheTime < _cacheTtl)
                    {
                        Interlocked.Increment(ref _cacheHits);
                        return new BatchDetectionResult
                        {
                            Packages = _cache.Packages,
                            RuleResults = _cache.RuleResults,
                            WingetList = _cache.WingetList,
                            DetectionTime = _cache.DetectionTime,
                            FromCache = true,
                            Timestamp = _cache.Timestamp
                        };
                    }
                }
            }

            Interlocked.Increment(ref _cacheMisses);
            return await RefreshCacheInternalAsync(forceRefresh);
        }
        finally
        {
            _refreshSemaphore.Release();
        }
    }

    /// <summary>
    /// Internal method to refresh the cache.
    /// </summary>
    private async Task<BatchDetectionResult> RefreshCacheInternalAsync(bool manual)
    {
        Stopwatch stopwatch = Stopwatch.StartNew();
        Dictionary<string, InstalledPackageInfo> allPackages = new Dictionary<string, InstalledPackageInfo>(StringComparer.OrdinalIgnoreCase);

        // Step 1: Registry scan (fastest, ~20ms)
        bool sourceFailed = false;
        try
        {
            Dictionary<string, InstalledPackageInfo> registryPackages = await _registryService.ScanInstalledApplicationsAsync();
            foreach (KeyValuePair<string, InstalledPackageInfo> kvp in registryPackages)
            {
                allPackages[kvp.Key] = kvp.Value;
            }
            sourceFailed = _registryService.LastScanFailed;
            _logger.LogDebug($"Registry scan: {registryPackages.Count} packages");
        }
        catch (Exception ex)
        {
            sourceFailed = true;
            _logger.LogWarning($"Registry scan failed: {ex.Message}");
        }

        // Step 2: WinGet PowerShell module (if available, ~500ms)
        string wingetList = string.Empty;
        bool listFailed = false;
        string? moduleFailure = "not installed";
        if (await IsWinGetModuleAvailableAsync())
        {
            try
            {
                List<InstalledPackageInfo> wingetPackages = await GetWinGetPackagesAsync();
                foreach (InstalledPackageInfo pkg in wingetPackages)
                {
                    // WinGet provides better ID matching, merge with registry data
                    if (allPackages.TryGetValue(pkg.Id, out InstalledPackageInfo? existing))
                    {
                        // Update with WinGet's available version info
                        allPackages[pkg.Id] = new InstalledPackageInfo
                        {
                            Id = pkg.Id,
                            Name = existing.Name,
                            InstalledVersion = !string.IsNullOrEmpty(pkg.InstalledVersion)
                                ? pkg.InstalledVersion
                                : existing.InstalledVersion,
                            AvailableVersion = pkg.AvailableVersion,
                            Publisher = existing.Publisher ?? pkg.Publisher,
                            InstallLocation = existing.InstallLocation,
                            UninstallString = existing.UninstallString,
                            Source = DetectionSource.WinGet
                        };
                    }
                    else
                    {
                        allPackages[pkg.Id] = pkg;
                    }
                }
                _logger.LogDebug($"WinGet scan: {wingetPackages.Count} packages");
                moduleFailure = wingetPackages.Count > 0 ? null : "it returned no package";
            }
            catch (Exception ex)
            {
                moduleFailure = ex.Message;
            }
        }

        if (moduleFailure != null)
        {
            // Without a usable module the exact ids still come from winget itself.
            _logger.LogInfo($"WinGet module unused, reading winget list: {moduleFailure}");
            _listPartial = false;
            string? listed = await QueryCliInstalledListAsync();
            (wingetList, bool queryFailed) = await ResolveTruncatedIdsAsync(listed ?? string.Empty);
            listFailed = listed == null || _listPartial;
            sourceFailed |= queryFailed;
        }

        // Step 3: AppX packages (Store apps, ~100ms)
        try
        {
            List<InstalledPackageInfo> appxPackages = await GetAppXPackagesAsync();
            foreach (InstalledPackageInfo pkg in appxPackages)
            {
                // The id may already be a registry name or a winget id: the AppX package
                // is kept under its own key, since only it may answer for an AppX name.
                allPackages.TryAdd(allPackages.ContainsKey(pkg.Id) ? $@"appx\{pkg.Id}" : pkg.Id, pkg);
            }
            _logger.LogDebug($"AppX scan: {appxPackages.Count} packages");
        }
        catch (Exception ex)
        {
            sourceFailed = true;
            _logger.LogWarning($"AppX scan failed: {ex.Message}");
        }

        // Chocolatey ids, read from its library folder.
        foreach (string id in await Task.Run(GetChocolateyPackageIds))
        {
            allPackages[$@"chocolatey\{id}"] = new InstalledPackageInfo
            {
                Id = id,
                Name = id,
                Source = DetectionSource.Chocolatey
            };
        }

        // Step 4: JSON database detection (for runtimes with Command/custom Registry detection)
        // This catches .NET runtimes, Java, VC++ Redist, etc. that have special detection methods
        Dictionary<string, InstalledPackageInfo?> ruleResults = new Dictionary<string, InstalledPackageInfo?>(StringComparer.OrdinalIgnoreCase);
        try
        {
            ruleResults = await _jsonDetectionService.EvaluateRulesAsync();
            foreach ((string jsonKey, InstalledPackageInfo? info) in ruleResults)
            {
                if (info == null)
                {
                    continue;
                }

                // JSON detection has priority for its defined apps (especially runtimes)
                // because it uses the correct detection method from applications.json
                allPackages[jsonKey] = info;
                allPackages[info.Id] = info;
            }
            _logger.LogDebug($"JSON database scan: {ruleResults.Count} rules");
        }
        catch (Exception ex)
        {
            sourceFailed = true;
            _logger.LogWarning($"JSON database scan failed: {ex.Message}");
        }

        stopwatch.Stop();

        BatchDetectionResult result = new BatchDetectionResult
        {
            Packages = allPackages,
            RuleResults = ruleResults,
            WingetList = wingetList,
            IsComplete = !listFailed && !sourceFailed,
            DetectionTime = stopwatch.Elapsed,
            FromCache = false,
            Timestamp = DateTime.UtcNow
        };

        // Update cache
        lock (_cacheLock)
        {
            // A failed list is not "nothing listed": the next call asks again.
            if (!listFailed)
            {
                _cache = result;
                _cacheTime = DateTime.UtcNow;
            }

            _detectionTimes.Add(stopwatch.Elapsed);
            if (_detectionTimes.Count > 10)
                _detectionTimes.RemoveAt(0);
        }

        _logger.LogInfo($"Total detection: {allPackages.Count} packages in {stopwatch.ElapsedMilliseconds}ms");

        // Raise event
        CacheRefreshed?.Invoke(this, new CacheRefreshedEventArgs
        {
            PackageCount = allPackages.Count,
            DetectionTime = stopwatch.Elapsed,
            ManualRefresh = manual
        });

        return result;
    }

    /// <inheritdoc/>
    public async Task<InstalledPackageInfo?> GetPackageInfoAsync(string appId)
    {
        BatchDetectionResult result = await GetInstalledPackagesAsync();
        return result.GetPackage(appId);
    }

    /// <inheritdoc/>
    public async Task<string?> GetInstalledVersionAsync(string appId)
    {
        InstalledPackageInfo? info = await GetPackageInfoAsync(appId);
        return info?.InstalledVersion;
    }

    /// <inheritdoc/>
    public bool LastUpdateCheckFailed { get; private set; }

    /// <inheritdoc/>
    public async Task<IReadOnlyList<UpdateInfo>> GetAvailableUpdatesAsync()
    {
        // Check update cache
        lock (_cacheLock)
        {
            if (_updateCache != null && DateTime.UtcNow - _updateCacheTime < _updateCacheTtl)
            {
                LastUpdateCheckFailed = false;
                return _updateCache;
            }
        }

        UpdateQueryResult? module = await QueryModuleUpdatesAsync();
        UpdateQueryResult answer = module ?? UpdateQueryResult.Failed;

        // The CLI is consulted when the module is absent, failed or reported nothing.
        if (answer.Updates.Count == 0)
        {
            UpdateQueryResult cli = await QueryCliUpdatesAsync();
            // A partial answer still names real updates: its rows are worth showing.
            if (cli.Succeeded || cli.Updates.Count > 0)
            {
                answer = cli;
            }
        }

        LastUpdateCheckFailed = !answer.Succeeded;

        // A failed check is not "no update": leave the cache empty so the next call retries.
        if (!answer.Succeeded)
        {
            _logger.LogWarning("Update check failed; no answer was cached.");
            return answer.Updates;
        }

        lock (_cacheLock)
        {
            _updateCache = answer.Updates;
            _updateCacheTime = DateTime.UtcNow;
        }

        return answer.Updates;
    }

    /// <summary>
    /// Queries updates through the WinGet module; null when the module is not installed.
    /// </summary>
    internal virtual async Task<UpdateQueryResult?> QueryModuleUpdatesAsync()
    {
        if (!await IsWinGetModuleAvailableAsync())
        {
            return null;
        }

        try
        {
            return new UpdateQueryResult(true, await GetWinGetUpdatesAsync());
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"WinGet update check failed: {ex.Message}");
            return UpdateQueryResult.Failed;
        }
    }

    /// <summary>
    /// Queries updates through the winget CLI.
    /// </summary>
    internal virtual async Task<UpdateQueryResult> QueryCliUpdatesAsync()
    {
        try
        {
            return await GetWingetCliUpdatesAsync();
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"WinGet CLI update check failed: {ex.Message}");
            return UpdateQueryResult.Failed;
        }
    }

    /// <inheritdoc/>
    public async Task WarmCacheAsync()
    {
        _logger.LogInfo("Starting cache pre-warming...");
        Stopwatch stopwatch = Stopwatch.StartNew();

        // Warm main detection cache
        await GetInstalledPackagesAsync(forceRefresh: true);

        // Optionally pre-fetch updates in background
        _ = Task.Run(async () =>
        {
            try
            {
                await GetAvailableUpdatesAsync();
            }
            catch (Exception ex)
            {
                _logger.LogWarning($"Update pre-fetch failed: {ex.Message}");
            }
        });

        stopwatch.Stop();
        _logger.LogInfo($"Cache pre-warming completed in {stopwatch.ElapsedMilliseconds}ms");
    }

    /// <inheritdoc/>
    public void ClearCache()
    {
        lock (_cacheLock)
        {
            _cache = null;
            _cacheTime = DateTime.MinValue;
            _updateCache = null;
            _updateCacheTime = DateTime.MinValue;
            _cacheHits = 0;
            _cacheMisses = 0;
            _detectionTimes.Clear();
        }
    }

    /// <inheritdoc/>
    public CacheStatistics GetCacheStatistics()
    {
        lock (_cacheLock)
        {
            return new CacheStatistics
            {
                Hits = _cacheHits,
                Misses = _cacheMisses,
                PackageCount = _cache?.Count ?? 0,
                CacheAge = _cache != null ? DateTime.UtcNow - _cacheTime : TimeSpan.Zero,
                LastRefresh = _cache?.Timestamp,
                AverageDetectionTime = _detectionTimes.Count > 0
                    ? TimeSpan.FromMilliseconds(_detectionTimes.Average(t => t.TotalMilliseconds))
                    : TimeSpan.Zero
            };
        }
    }

    /// <summary>
    /// Checks if the Microsoft.WinGet.Client PowerShell module is available.
    /// </summary>
    internal virtual async Task<bool> IsWinGetModuleAvailableAsync()
    {
        lock (_winGetCheckLock)
        {
            if (_winGetModuleAvailable.HasValue)
                return _winGetModuleAvailable.Value;
        }

        bool isAvailable = await Task.Run(() =>
        {
            try
            {
                using PS ps = PS.Create();
                ps.AddCommand("Get-Module")
                  .AddParameter("ListAvailable")
                  .AddParameter("Name", "Microsoft.WinGet.Client");

                Collection<System.Management.Automation.PSObject> result = ps.Invoke();
                return result.Count > 0;
            }
            catch
            {
                return false;
            }
        }).ConfigureAwait(false);

        lock (_winGetCheckLock)
        {
            _winGetModuleAvailable = isAvailable;
        }

        _logger.LogDebug($"WinGet module available: {isAvailable}");
        return isAvailable;
    }

    /// <summary>
    /// Gets installed packages using the WinGet PowerShell module.
    /// Returns objects directly, no text parsing required.
    /// </summary>
    internal virtual async Task<List<InstalledPackageInfo>> GetWinGetPackagesAsync()
    {
        return await Task.Run(() =>
        {
            List<InstalledPackageInfo> packages = new List<InstalledPackageInfo>();

            using PS ps = PS.Create();

            // Import module and get packages
            ps.AddScript(@"
                    Import-Module Microsoft.WinGet.Client -ErrorAction Stop
                    Get-WinGetPackage -ErrorAction Stop | Select-Object Id, Name, InstalledVersion, IsUpdateAvailable, Source
                ");

            Collection<System.Management.Automation.PSObject> results = ps.Invoke();

            foreach (System.Management.Automation.PSObject result in results
                .OfType<System.Management.Automation.PSObject>()
                .Where(row => row.BaseObject != null))
            {
                string? id = result.Properties["Id"]?.Value?.ToString();
                string? name = result.Properties["Name"]?.Value?.ToString();

                if (string.IsNullOrEmpty(id)) continue;

                packages.Add(new InstalledPackageInfo
                {
                    Id = id,
                    Name = name ?? id,
                    InstalledVersion = result.Properties["InstalledVersion"]?.Value?.ToString() ?? "",
                    AvailableVersion = null, // Will be populated separately
                    Source = DetectionSource.WinGet
                });
            }

            return packages;
        }).ConfigureAwait(false);
    }

    /// <summary>
    /// Gets available updates using the WinGet PowerShell module.
    /// Single call returns all updates (~500ms total).
    /// </summary>
    private async Task<List<UpdateInfo>> GetWinGetUpdatesAsync()
    {
        return await Task.Run(() =>
        {
            List<UpdateInfo> updates = new List<UpdateInfo>();

            using PS ps = PS.Create();

            // Get packages with updates available
            ps.AddScript(@"
                Import-Module Microsoft.WinGet.Client -ErrorAction Stop
                Get-WinGetPackage -ErrorAction Stop |
                    Where-Object { $_.IsUpdateAvailable } |
                    Select-Object Id, Name, InstalledVersion, @{N='AvailableVersion';E={$_.AvailableVersions[0]}}, Source
            ");

            Collection<System.Management.Automation.PSObject> results = ps.Invoke();

            foreach (System.Management.Automation.PSObject result in results
                .OfType<System.Management.Automation.PSObject>()
                .Where(row => row.BaseObject != null))
            {
                string? id = result.Properties["Id"]?.Value?.ToString();
                if (string.IsNullOrEmpty(id)) continue;

                updates.Add(new UpdateInfo
                {
                    Id = id,
                    Name = result.Properties["Name"]?.Value?.ToString() ?? id,
                    CurrentVersion = result.Properties["InstalledVersion"]?.Value?.ToString() ?? "",
                    NewVersion = result.Properties["AvailableVersion"]?.Value?.ToString() ?? "",
                    Source = result.Properties["Source"]?.Value?.ToString() ?? "winget"
                });
            }

            return updates;
        }).ConfigureAwait(false);
    }

    /// <summary>
    /// Appends a row for each catalogue id winget list cut and one exact query confirms.
    /// </summary>
    private async Task<(string List, bool QueryFailed)> ResolveTruncatedIdsAsync(string wingetList)
    {
        List<string> cut = PackageMatcher.Identities.Values
            .SelectMany(PackageMatcher.GetPackageIds)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(id => PackageMatcher.IsTruncatedInList(wingetList, id))
            .ToList();

        StringBuilder resolved = new StringBuilder(wingetList);
        bool failed = false;
        foreach (string id in cut)
        {
            string? answer = await QueryCliExactAsync(id).ConfigureAwait(false);
            failed |= answer == null;
            if (!string.IsNullOrEmpty(answer))
            {
                string version = PackageMatcher.MatchListedId(answer, id).Groups["version"].Value;
                resolved.Append('\n').Append(id).Append("  ").Append(version);
            }
        }

        return (resolved.ToString(), failed);
    }

    /// <summary>
    /// Returns the output of winget list; empty without winget, null when it failed.
    /// </summary>
    internal virtual Task<string?> QueryCliInstalledListAsync()
    {
        return RunWingetListAsync("list --accept-source-agreements --disable-interactivity");
    }

    /// <summary>
    /// Asks winget for exactly one id; empty when it is not listed, null when it cannot be asked.
    /// </summary>
    internal virtual async Task<string?> QueryCliExactAsync(string id)
    {
        if (!PackageIdValidator.IsValidPackageId(id))
        {
            return string.Empty;
        }

        return await RunWingetListAsync(
            $"list --id \"{id}\" --exact --accept-source-agreements --disable-interactivity").ConfigureAwait(false);
    }

    /// <summary>
    /// The output of winget list: empty when nothing is listed, null when it failed.
    /// </summary>
    internal static string? ReadWingetListResult(int exitCode, string output)
    {
        if (exitCode == PackageManagerExitCodes.Winget.NoPackageFound)
        {
            return string.Empty;
        }

        // A source that failed makes winget exit with an error after listing the others.
        bool holdsRows = output.Split('\n')
            .SkipWhile(line => !line.Contains(TableSeparator, StringComparison.Ordinal))
            .Skip(1)
            .Any(line => !string.IsNullOrWhiteSpace(line));
        return exitCode == 0 || holdsRows ? output : null;
    }

    private async Task<string?> RunWingetListAsync(string arguments)
    {
        (int? exitCode, string output) = await RunWingetProcessAsync(arguments).ConfigureAwait(false);
        if (exitCode is not int code)
        {
            return null;
        }

        string? list = ReadWingetListResult(code, output);
        // Rows from a command that failed are kept, but something may be missing.
        _listPartial |= code != 0 && !string.IsNullOrEmpty(list);
        return list;
    }

    /// <summary>
    /// Runs winget; no exit code when it was stopped or could not be read, and an empty
    /// success without winget, since there is nothing to list.
    /// </summary>
    internal virtual async Task<(int? ExitCode, string Output)> RunWingetProcessAsync(string arguments)
    {
        WingetProcessRun run = await StartWingetAsync(arguments).ConfigureAwait(false);
        return run.NotFound ? (0, string.Empty) : (run.ExitCode, run.Output);
    }

    /// <summary>
    /// Starts one winget command and waits for it. The only place this service starts winget.
    /// </summary>
    internal virtual async Task<WingetProcessRun> StartWingetAsync(string arguments)
    {
        string verb = arguments.Split(' ', 2)[0];
        ProcessStartInfo startInfo = new ProcessStartInfo
        {
            FileName = "winget",
            Arguments = arguments,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            CreateNoWindow = true
        };

        try
        {
            using Process process = new Process { StartInfo = startInfo };
            process.Start();

            Task<string> outputTask = process.StandardOutput.ReadToEndAsync();
            Task<string> errorTask = process.StandardError.ReadToEndAsync();

            using CancellationTokenSource timeoutCts = new CancellationTokenSource(WingetCliQueryTimeout);
            try
            {
                await process.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (timeoutCts.IsCancellationRequested)
            {
                try
                {
                    process.Kill(entireProcessTree: true);
                }
                catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or AggregateException)
                {
                    _logger.LogDebug($"winget {verb} could not be stopped: {ex.Message}");
                }

                _logger.LogWarning($"WinGet CLI {verb} timed out.");
                return WingetProcessRun.Stopped;
            }

            string error = await errorTask.ConfigureAwait(false);
            string output = await outputTask.ConfigureAwait(false);
            if (process.ExitCode != 0)
            {
                _logger.LogDebug($"WinGet CLI {verb} exited with code {PackageManagerExitCodes.Hex(process.ExitCode)}.");
            }

            return new WingetProcessRun(process.ExitCode, output, error);
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            // Without winget asking again changes nothing.
            _logger.LogWarning($"WinGet CLI is not available: {ex.Message}");
            return WingetProcessRun.Stopped with { NotFound = true };
        }
        catch (Exception ex) when (ex is InvalidOperationException or IOException)
        {
            _logger.LogWarning($"WinGet CLI {verb} failed: {ex.Message}");
            return WingetProcessRun.Stopped;
        }
    }

    /// <summary>
    /// Gets available updates using the winget CLI when the WinGet PowerShell module is unavailable.
    /// </summary>
    private async Task<UpdateQueryResult> GetWingetCliUpdatesAsync()
    {
        const string arguments = "upgrade --include-unknown --accept-source-agreements --disable-interactivity";

        WingetProcessRun run = await StartWingetAsync(arguments).ConfigureAwait(false);
        if (run.ExitCode == PackageManagerExitCodes.Winget.InternalError)
        {
            _logger.LogWarning(
                $"WinGet CLI update check stopped with {PackageManagerExitCodes.Hex(PackageManagerExitCodes.Winget.InternalError)}, asking again.");
            run = await StartWingetAsync(arguments).ConfigureAwait(false);
        }

        // Without winget or without an exit code nothing is known about updates.
        if (run.ExitCode is not int exitCode)
        {
            return UpdateQueryResult.Failed;
        }

        string combinedOutput = string.IsNullOrWhiteSpace(run.Error)
            ? run.Output
            : string.Concat(run.Output, Environment.NewLine, run.Error);

        UpdateQueryResult result = ReadWingetUpgradeResult(exitCode, combinedOutput);
        if (!result.Succeeded)
        {
            _logger.LogWarning($"WinGet CLI update check exited with code {PackageManagerExitCodes.Hex(exitCode)}.");
        }

        return result;
    }

    /// <summary>
    /// Judges the answer of winget upgrade: rows from a failed command are a partial answer,
    /// and a table that cannot be read is no answer.
    /// </summary>
    internal static UpdateQueryResult ReadWingetUpgradeResult(int exitCode, string output)
    {
        List<UpdateInfo> updates = ParseWingetUpgradeOutput(output);
        if (updates.Count > 0)
        {
            return new UpdateQueryResult(exitCode == 0, updates);
        }

        bool nothingToUpdate = exitCode is 0
            or PackageManagerExitCodes.Winget.NoPackageFound
            or PackageManagerExitCodes.Winget.UpdateNotApplicable;
        return new UpdateQueryResult(nothingToUpdate && !HasUnreadTable(output), updates);
    }

    private static List<UpdateInfo> ParseWingetUpgradeOutput(string output)
    {
        List<UpdateInfo> updates = new List<UpdateInfo>();

        if (string.IsNullOrWhiteSpace(output))
        {
            return updates;
        }

        WingetUpgradeColumnLayout? layout = null;
        foreach (string line in SplitWingetOutputLines(output))
        {
            if (TryGetWingetUpgradeColumnLayout(line, out WingetUpgradeColumnLayout currentLayout))
            {
                layout = currentLayout;
                continue;
            }

            if (layout is null || IsWingetUpgradeNoiseLine(line))
            {
                continue;
            }

            WingetUpgradeColumnLayout columns = layout.Value;
            string name = GetColumnValue(line, columns.NameStart, columns.IdStart);
            string id = GetColumnValue(line, columns.IdStart, columns.VersionStart);
            string currentVersion = GetColumnValue(line, columns.VersionStart, columns.AvailableStart);
            string availableVersion = GetColumnValue(line, columns.AvailableStart, columns.SourceStart);
            string source = GetColumnValue(line, columns.SourceStart, line.Length);

            if (string.IsNullOrWhiteSpace(name) ||
                string.IsNullOrWhiteSpace(id) ||
                string.IsNullOrWhiteSpace(availableVersion))
            {
                continue;
            }

            updates.Add(new UpdateInfo
            {
                Id = id,
                Name = name,
                CurrentVersion = currentVersion,
                NewVersion = availableVersion,
                Source = string.IsNullOrWhiteSpace(source) ? "winget" : source
            });
        }

        return updates;
    }

    private static IEnumerable<string> SplitWingetOutputLines(string output)
    {
        foreach (string rawLine in output.Split('\n'))
        {
            foreach (string segment in rawLine.Split('\r'))
            {
                string line = segment.TrimEnd();
                if (!string.IsNullOrWhiteSpace(line))
                {
                    yield return line;
                }
            }
        }
    }

    private static bool TryGetWingetUpgradeColumnLayout(string line, out WingetUpgradeColumnLayout layout)
    {
        int idStart = line.IndexOf("ID", StringComparison.OrdinalIgnoreCase);
        int versionStart = line.IndexOf("Version", StringComparison.OrdinalIgnoreCase);
        int availableStart = line.IndexOf("Available", StringComparison.OrdinalIgnoreCase);
        if (availableStart < 0)
        {
            availableStart = line.IndexOf("Disponible", StringComparison.OrdinalIgnoreCase);
        }

        if (availableStart < 0)
        {
            availableStart = line.IndexOf("Verf\u00FCgbar", StringComparison.OrdinalIgnoreCase);
        }

        int sourceStart = line.IndexOf("Source", StringComparison.OrdinalIgnoreCase);
        if (sourceStart < 0)
        {
            sourceStart = line.IndexOf("Quelle", StringComparison.OrdinalIgnoreCase);
        }

        if (idStart > 0 &&
            versionStart > idStart &&
            availableStart > versionStart &&
            sourceStart > availableStart)
        {
            layout = new WingetUpgradeColumnLayout(0, idStart, versionStart, availableStart, sourceStart);
            return true;
        }

        layout = default;
        return false;
    }

    // The separator follows the header: without a recognised one the language is unknown.
    private static bool HasUnreadTable(string output) =>
        SplitWingetOutputLines(output)
            .TakeWhile(line => !TryGetWingetUpgradeColumnLayout(line, out _))
            .Select(line => line.Trim())
            .Any(line => line.StartsWith(TableSeparator, StringComparison.Ordinal) && line.All(ch => ch is '-' or ' '));

    private static bool IsWingetUpgradeNoiseLine(string line)
    {
        string trimmed = line.Trim();
        return trimmed.Length == 0 ||
               trimmed.All(ch => ch == '-' || ch == ' ') ||
               trimmed is "-" or "\\" or "|" or "/" ||
               trimmed.Contains("upgrades available", StringComparison.OrdinalIgnoreCase) ||
               (trimmed.Contains("mises", StringComparison.OrdinalIgnoreCase) &&
                trimmed.Contains("disponibles", StringComparison.OrdinalIgnoreCase)) ||
               trimmed.StartsWith("The following packages", StringComparison.OrdinalIgnoreCase) ||
               trimmed.StartsWith("Les packages suivants", StringComparison.OrdinalIgnoreCase) ||
               trimmed.StartsWith("No installed package", StringComparison.OrdinalIgnoreCase) ||
               trimmed.StartsWith("No available upgrade", StringComparison.OrdinalIgnoreCase) ||
               trimmed.StartsWith("Aucun package", StringComparison.OrdinalIgnoreCase);
    }

    private static string GetColumnValue(string line, int start, int end)
    {
        if (start < 0 || start >= line.Length || end <= start)
        {
            return string.Empty;
        }

        int safeEnd = Math.Min(end, line.Length);
        return line.Substring(start, safeEnd - start).Trim();
    }

    private readonly record struct WingetUpgradeColumnLayout(
        int NameStart,
        int IdStart,
        int VersionStart,
        int AvailableStart,
        int SourceStart);

    private IEnumerable<string> GetChocolateyPackageIds()
    {
        try
        {
            return ChocolateyLibrary.GetPackageIds();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            _logger.LogWarning($"Chocolatey library scan failed: {ex.Message}");
            return [];
        }
    }

    /// <summary>
    /// Gets installed AppX/MSIX packages (Microsoft Store apps).
    /// </summary>
    private async Task<List<InstalledPackageInfo>> GetAppXPackagesAsync()
    {
        List<InstalledPackageInfo> packages = new List<InstalledPackageInfo>();

        // Every scan reads afresh; the StoreApp rules of the same scan reuse this answer.
        _appxPackageProvider.Invalidate();

        foreach (AppxPackageEntry package in await _appxPackageProvider.GetPackagesAsync().ConfigureAwait(false))
        {
            string name = package.Name;

            // Skip internal framework packages and system apps
            // Note: .NET Desktop Runtime and other runtimes are detected via JSON database
            // detection (Step 4) using their proper detection methods (command/registry)
            if (name.StartsWith("Microsoft.NET.") || name.StartsWith("Microsoft.VCLibs."))
                continue;
            if (name.StartsWith("Microsoft.Windows.") && !name.Contains("Terminal"))
                continue;
            // Skip internal framework packages but allow user-facing apps
            if (name.StartsWith("Microsoft.UI.") || name.StartsWith("Microsoft.WinUI."))
                continue;

            packages.Add(new InstalledPackageInfo
            {
                Id = name,
                Name = name,
                InstalledVersion = package.Version ?? "",
                Publisher = package.Publisher,
                InstallLocation = package.InstallLocation,
                Source = DetectionSource.AppX
            });
        }

        return packages;
    }

    public void Dispose()
    {
        Dispose(true);
        GC.SuppressFinalize(this);
    }

    /// <summary>
    /// Releases the unmanaged resources and optionally releases managed resources.
    /// </summary>
    protected virtual void Dispose(bool disposing)
    {
        if (_disposed) return;

        if (disposing)
        {
            _refreshSemaphore.Dispose();

            // Clear event handlers to prevent memory leaks
            CacheRefreshed = null;
            CacheInvalidated = null;

            // Clear caches
            lock (_cacheLock)
            {
                _cache = null;
                _updateCache = null;
                _detectionTimes.Clear();
            }
        }

        _disposed = true;
    }
}

/// <summary>
/// One run of winget: no exit code when it did not finish, and <see cref="NotFound"/> when
/// there is no winget to run.
/// </summary>
internal sealed record WingetProcessRun(int? ExitCode, string Output, string Error = "", bool NotFound = false)
{
    public static WingetProcessRun Stopped => new WingetProcessRun(null, string.Empty);
}

/// <summary>
/// Answer of one update source. An empty list only means "no update" when the query succeeded.
/// </summary>
internal sealed record UpdateQueryResult(bool Succeeded, List<UpdateInfo> Updates)
{
    public static UpdateQueryResult Failed => new UpdateQueryResult(false, []);
}
