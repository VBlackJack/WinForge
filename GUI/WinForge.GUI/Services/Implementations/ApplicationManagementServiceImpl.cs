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
using System.IO;
using System.Runtime.CompilerServices;
using System.Security;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services.LockedFiles;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// Implementation of IApplicationManagementService for application lifecycle operations.
/// </summary>
public class ApplicationManagementServiceImpl : ILiveStatusReader
{
    private const string PreferredUpdateSourcePropertyName = "PreferredUpdateSource";
    private const string DetectionPropertyName = "Detection";
    private const string DetectionMethodPropertyName = "Method";
    private const string DetectionCommandPropertyName = "Command";
    private const string DetectionVersionRegexPropertyName = "VersionRegex";
    private const string DetectionMethodCommand = "Command";
    private const string DetectionMethodFile = "File";
    private const string DetectionMethodRegistry = "Registry";
    private const string PrerequisiteTag = "prerequisite";
    private const string RuntimeBaseTag = "runtime-base";
    private const string RuntimeTag = "runtime";
    private const string EndOfSupportPropertyName = "EndOfSupport";
    private const string EndOfSupportFormat = "yyyy-MM-dd";
    private static readonly TimeSpan DetectionRegexTimeout = TimeSpan.FromMilliseconds(500);

    /// <summary>
    /// An uninstaller may remove its program a few seconds after the command returned:
    /// how often and how long the detection rule is asked again.
    /// </summary>
    private static readonly TimeSpan RemovalPollInterval = TimeSpan.FromSeconds(1);
    private static readonly TimeSpan RemovalTimeout = TimeSpan.FromSeconds(20);

    /// <summary>How long WinGet may run before the row says that a window may be waiting.</summary>
    private static readonly TimeSpan UninstallHintDelay = TimeSpan.FromSeconds(60);

    /// <summary>First Chocolatey major version whose list command only reads local packages.</summary>
    private const int ChocolateyLocalListMajorVersion = 2;

    /// <summary>
    /// Receives what the exit code tuple of <see cref="ExecuteUpdateCommandAsync"/> cannot
    /// carry: whether the command timed out or never started.
    /// </summary>
    private static readonly AsyncLocal<StrongBox<VendorCommandResult?>?> CommandCompletion = new();

    /// <summary>When the update of the current application began: its time limit counts from there.</summary>
    private static readonly AsyncLocal<DateTimeOffset?> UpdateStart = new();

    private readonly IRepositoryPathService _pathService;
    private readonly IPowerShellExecutionService _executionService;
    private readonly IApplicationCacheService _cacheService;
    private readonly IApplicationDetectionService _detectionService;
    private readonly IApplicationLauncher _launcher;
    private readonly ILoggingService _logger;

    /// <summary>
    /// Command-detection executable allowlist, loaded once on first use. Shared with
    /// the detection probe so the post-update verification path cannot launch an
    /// executable that catalog-driven detection would otherwise reject (fail-closed).
    /// </summary>
    private readonly VendorCommandRunner _commandRunner;
    private JsonApplicationDetectionService? _ruleDetection;
    private readonly IChocolateyProgramService _chocolatey;

    /// <summary>
    /// Initializes a new instance of the ApplicationManagementServiceImpl.
    /// </summary>
    public ApplicationManagementServiceImpl(
        IRepositoryPathService pathService,
        IPowerShellExecutionService executionService,
        IApplicationCacheService cacheService,
        IApplicationDetectionService detectionService,
        IApplicationLauncher launcher,
        ILoggerFactory? loggerFactory = null,
        JsonApplicationDetectionService? ruleDetection = null,
        IChocolateyProgramService? chocolatey = null)
    {
        _chocolatey = chocolatey ?? new ChocolateyProgramService(loggerFactory);
        _pathService = pathService ?? throw new ArgumentNullException(nameof(pathService));
        _executionService = executionService ?? throw new ArgumentNullException(nameof(executionService));
        _cacheService = cacheService ?? throw new ArgumentNullException(nameof(cacheService));
        _detectionService = detectionService ?? throw new ArgumentNullException(nameof(detectionService));
        _launcher = launcher ?? throw new ArgumentNullException(nameof(launcher));
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<ApplicationManagementServiceImpl>();
        _commandRunner = new VendorCommandRunner(_executionService, _pathService, _logger, _chocolatey);
        _ruleDetection = ruleDetection;
        BlockingPrograms = new BlockingProgramSearch(_logger);
    }

    /// <summary>Names the programs that keep an update from running. Tests replace it.</summary>
    internal BlockingProgramSearch BlockingPrograms { get; set; }

    /// <inheritdoc/>
    public async Task<List<ApplicationModel>> GetAllApplicationsAsync()
    {
        await _cacheService.EnsureApplicationsCacheAsync();

        IReadOnlyDictionary<string, JsonElement>? cache = _cacheService.ApplicationsCache;
        if (cache == null || cache.Count == 0)
        {
            return [];
        }

        List<ApplicationModel> applications = new List<ApplicationModel>();

        foreach (KeyValuePair<string, JsonElement> kvp in cache)
        {
            string appId = kvp.Key;
            JsonElement appData = kvp.Value;
            if (appData.ValueKind != JsonValueKind.Object)
            {
                _logger.LogWarning($"Unreadable catalogue entry ignored: {appId}");
                continue;
            }

            ApplicationModel app = new ApplicationModel
            {
                AppId = appId,
                Name = JsonHelper.GetJsonString(appData, "Name") ?? appId,
                Category = JsonHelper.GetJsonString(appData, "Category") ?? "Unknown",
                Description = JsonHelper.GetJsonString(appData, "Description") ?? string.Empty,
                Status = ApplicationStatus.Pending,
                IsSelected = false
            };

            // Get priority from DefaultPriority
            if (appData.TryGetProperty("DefaultPriority", out JsonElement priorityProp) &&
                JsonHelper.TryGetWholeNumber(priorityProp, out int priority))
            {
                app.Priority = priority;
            }

            // Get required from DefaultRequired
            if (appData.TryGetProperty("DefaultRequired", out JsonElement requiredProp) &&
                (requiredProp.ValueKind == JsonValueKind.True || requiredProp.ValueKind == JsonValueKind.False))
            {
                app.IsRequired = requiredProp.GetBoolean();
            }

            app.IsPrerequisite = HasTag(appData, PrerequisiteTag);
            app.IsRuntimeBase = HasTag(appData, RuntimeBaseTag);
            if (DateOnly.TryParseExact(
                    JsonHelper.GetJsonString(appData, EndOfSupportPropertyName),
                    EndOfSupportFormat,
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.None,
                    out DateOnly endOfSupport))
            {
                app.EndOfSupport = endOfSupport;
            }

            // Build sources list from Sources object
            List<string> sourcesList = new List<string>();
            if (appData.TryGetProperty("Sources", out JsonElement sourcesObj) &&
                sourcesObj.ValueKind == JsonValueKind.Object)
            {
                if (sourcesObj.TryGetProperty("Winget", out JsonElement winget) &&
                    winget.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrEmpty(winget.GetString()))
                {
                    sourcesList.Add("Winget");
                }
                if (sourcesObj.TryGetProperty("Chocolatey", out JsonElement choco) &&
                    choco.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrEmpty(choco.GetString()))
                {
                    sourcesList.Add("Chocolatey");
                }
                if (sourcesObj.TryGetProperty("Store", out JsonElement store) &&
                    store.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrEmpty(store.GetString()))
                {
                    sourcesList.Add("Store");
                }
                if (sourcesObj.TryGetProperty("DirectUrl", out JsonElement url) &&
                    url.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrEmpty(url.GetString()))
                {
                    sourcesList.Add("Direct");
                }
            }

            app.Sources = string.Join(", ", sourcesList);

            // Get ManualInstallOnly flag
            if (appData.TryGetProperty("ManualInstallOnly", out JsonElement manualProp) &&
                manualProp.ValueKind == JsonValueKind.True)
            {
                app.ManualInstallOnly = true;
            }

            // Get official URL (Homepage field)
            app.OfficialUrl = JsonHelper.GetJsonString(appData, "Homepage") ?? string.Empty;

            // Get install notes
            app.InstallNotes = JsonHelper.GetJsonString(appData, "InstallNotes") ?? string.Empty;

            applications.Add(app);
        }

        return applications.OrderBy(a => a.Name).ToList();
    }

    private static bool HasTag(JsonElement appData, string tag)
    {
        if (!appData.TryGetProperty("Tags", out JsonElement tagsElement) ||
            tagsElement.ValueKind != JsonValueKind.Array)
        {
            return false;
        }

        foreach (JsonElement tagElement in tagsElement.EnumerateArray())
        {
            if (tagElement.ValueKind == JsonValueKind.String &&
                string.Equals(tagElement.GetString(), tag, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
    }

    /// <inheritdoc/>
    public async Task<ApplicationStatus> GetApplicationStatusAsync(string appId)
    {
        string corePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "Core.psm1"));
        string dbModulePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDatabase.psm1"));
        string enginePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "InstallationEngine.psm1"));
        string detectionPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDetection.psm1"));

        try
        {
            string escapedAppId = PowerShellValidation.EscapeForPowerShell(appId);

            string script = $@"
$ErrorActionPreference = 'SilentlyContinue'

try {{
    Import-Module '{corePath}' -Force -ErrorAction SilentlyContinue
    Import-Module '{dbModulePath}' -Force -ErrorAction Stop
    Import-Module '{enginePath}' -Force -ErrorAction Stop
    Import-Module '{detectionPath}' -Force -ErrorAction Stop

    $app = Get-ApplicationById -AppId '{escapedAppId}'
    if (-not $app) {{
        Write-Output 'NOT_FOUND'
        exit
    }}

    $isInstalled = Test-ApplicationInstalled -Application $app
    if ($isInstalled) {{
        Write-Output 'INSTALLED'
    }} else {{
        Write-Output 'NOT_INSTALLED'
    }}
}} catch {{
    if ({PowerShellExecutionPolicy.BlockedCondition}) {{ Write-Output '{PowerShellExecutionPolicy.BlockedMarker}' }}
    Write-Output 'ERROR'
}}
";

            string output = await _executionService.ExecutePowerShellScriptAsync(script);
            string result = output.Trim().Split('\n').LastOrDefault()?.Trim() ?? string.Empty;

            return result switch
            {
                "INSTALLED" => ApplicationStatus.Installed,
                "NOT_INSTALLED" => ApplicationStatus.Pending,
                _ => ApplicationStatus.Pending
            };
        }
        catch
        {
            return ApplicationStatus.Pending;
        }
    }

    /// <inheritdoc/>
    public async Task<Dictionary<string, BatchAppStatus>?> GetBatchApplicationStatusAsync(IReadOnlyList<ApplicationModel> apps)
    {
        if (apps == null || apps.Count == 0)
        {
            return new Dictionary<string, BatchAppStatus>();
        }

        // Try fast detection first
        Dictionary<string, BatchAppStatus>? fastResult = await GetBatchApplicationStatusFastAsync(apps);
        if (fastResult != null)
        {
            return fastResult;
        }

        // Fall back to PowerShell detection
        return await GetBatchApplicationStatusPowerShellAsync(apps);
    }

    /// <inheritdoc/>
    public async Task<Dictionary<string, BatchAppStatus>?> GetLiveStatusAsync(IReadOnlyList<ApplicationModel> apps)
    {
        ArgumentNullException.ThrowIfNull(apps);
        _ruleDetection ??= new JsonApplicationDetectionService(_pathService, chocolatey: _chocolatey);

        // Off the caller's thread: registry and file rules are read synchronously.
        Dictionary<string, InstalledPackageInfo?> answers = await Task.Run(
            () => _ruleDetection.EvaluateRulesAsync(apps.Select(app => app.AppId).ToList()));

        Dictionary<string, BatchAppStatus> result = new Dictionary<string, BatchAppStatus>(StringComparer.OrdinalIgnoreCase);
        foreach (ApplicationModel app in apps)
        {
            bool answered = answers.TryGetValue(app.AppId, out InstalledPackageInfo? info);
            result[app.AppId] = info != null
                ? new BatchAppStatus(ApplicationStatus.Installed, info.InstalledVersion)
                : new BatchAppStatus(ApplicationStatus.Pending, null) { IsInconclusive = !answered };
        }

        return result;
    }

    /// <summary>
    /// Gets batch application status using optimized registry-first detection.
    /// </summary>
    private async Task<Dictionary<string, BatchAppStatus>?> GetBatchApplicationStatusFastAsync(IReadOnlyList<ApplicationModel> apps)
    {
        try
        {
            BatchDetectionResult detectionResult = await _detectionService.GetInstalledPackagesAsync();
            Dictionary<string, BatchAppStatus> result = new Dictionary<string, BatchAppStatus>(StringComparer.OrdinalIgnoreCase);

            foreach (ApplicationModel app in apps)
            {
                string appId = app.AppId;
                JsonElement entry = default;
                bool listed = _cacheService.ApplicationsCache?.TryGetValue(appId, out entry) == true;
                CatalogueIdentity? identity = listed ? CatalogueIdentity.FromJson(entry) : null;
                InstalledPackageInfo? packageInfo = PackageMatcher.FindDetectedPackage(app, detectionResult, identity);

                if (packageInfo != null)
                {
                    result[appId] = new BatchAppStatus(
                        ApplicationStatus.Installed,
                        packageInfo.InstalledVersion);
                }
                else
                {
                    // A rule that answered is proof; without one, a silent source proves nothing.
                    bool hasRule = listed && entry.TryGetProperty(DetectionPropertyName, out _);
                    result[appId] = new BatchAppStatus(ApplicationStatus.Pending, null)
                    {
                        IsInconclusive = !detectionResult.RuleResults.ContainsKey(appId) &&
                            (hasRule || !detectionResult.IsComplete)
                    };
                }
            }

            return result;
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Fast batch detection failed: {ex.Message}");
            return null;
        }
    }

    /// <summary>
    /// Gets batch application status using PowerShell detection.
    /// </summary>
    private async Task<Dictionary<string, BatchAppStatus>?> GetBatchApplicationStatusPowerShellAsync(IReadOnlyList<ApplicationModel> apps)
    {
        string corePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "Core.psm1"));
        string dbModulePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDatabase.psm1"));
        string enginePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "InstallationEngine.psm1"));
        string detectionPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDetection.psm1"));

        try
        {
            List<string> appIds = apps.Select(a => a.AppId).ToList();
            string appIdsJson = PowerShellValidation.EscapeForPowerShell(JsonSerializer.Serialize(appIds));

            string script = $@"
$ErrorActionPreference = 'SilentlyContinue'

try {{
    Import-Module '{corePath}' -Force -ErrorAction SilentlyContinue
    Import-Module '{dbModulePath}' -Force -ErrorAction Stop
    Import-Module '{enginePath}' -Force -ErrorAction Stop
    Import-Module '{detectionPath}' -Force -ErrorAction Stop

    $appIds = '{appIdsJson}' | ConvertFrom-Json
    $apps = @()
    foreach ($appId in $appIds) {{
        $app = Get-ApplicationById -AppId $appId
        if ($app) {{
            $apps += $app
        }}
    }}

    $results = Get-ApplicationsInstallationStatus -Applications $apps
    $results | ConvertTo-Json -Compress
}} catch {{
    if ({PowerShellExecutionPolicy.BlockedCondition}) {{ Write-Output '{PowerShellExecutionPolicy.BlockedMarker}' }}
    Write-Output ""___BATCH_ERROR___: $($_.Exception.Message)""
}}
";

            string output = await _executionService.ExecutePowerShellScriptAsync(script);
            string[] lines = output.Trim().Split('\n', StringSplitOptions.RemoveEmptyEntries);

            foreach (string line in lines)
            {
                if (line.Contains("___BATCH_ERROR___"))
                {
                    return null;
                }
            }

            foreach (string? line in lines.Reverse())
            {
                string trimmed = line.Trim();
                if (trimmed.StartsWith("{") && trimmed.EndsWith("}"))
                {
                    using JsonDocument doc = JsonDocument.Parse(trimmed);
                    JsonElement root = doc.RootElement;

                    Dictionary<string, BatchAppStatus> result = new Dictionary<string, BatchAppStatus>();
                    foreach (JsonProperty prop in root.EnumerateObject())
                    {
                        string appId = prop.Name;
                        bool isInstalled = false;
                        string? version = null;

                        if (prop.Value.ValueKind == JsonValueKind.Object)
                        {
                            if (prop.Value.TryGetProperty("IsInstalled", out JsonElement installedProp))
                            {
                                isInstalled = installedProp.ValueKind == JsonValueKind.True;
                            }
                            if (prop.Value.TryGetProperty("Version", out JsonElement versionProp) &&
                                versionProp.ValueKind == JsonValueKind.String)
                            {
                                version = versionProp.GetString();
                            }
                        }
                        else if (prop.Value.ValueKind == JsonValueKind.True ||
                                 prop.Value.ValueKind == JsonValueKind.False)
                        {
                            isInstalled = prop.Value.GetBoolean();
                        }

                        ApplicationStatus status = isInstalled ? ApplicationStatus.Installed : ApplicationStatus.Pending;
                        // This path only runs after the first detection failed, and the engine
                        // answers "not installed" also when it could not tell.
                        result[appId] = new BatchAppStatus(status, version) { IsInconclusive = !isInstalled };
                    }

                    return result;
                }
            }

            return null;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// The process that installs one application, with the definition it carries if any.
    /// </summary>
    internal ProcessStartInfo CreateInstallationStartInfo(ApplicationModel app, bool forceUpdate)
    {
        string corePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "Core.psm1"));
        string dbModulePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDatabase.psm1"));
        string enginePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "InstallationEngine.psm1"));
        string orchestratorPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "InstallationOrchestrator.psm1"));
        string detectionPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "ApplicationDetection.psm1"));

        string forceUpdateSwitch = forceUpdate ? " -ForceUpdate" : "";
        string encodedDefinition = app.FrozenDefinitionJson is null ? string.Empty :
            Convert.ToBase64String(Encoding.UTF8.GetBytes(app.FrozenDefinitionJson));
        string validatedAppId = PowerShellValidation.ValidateAppId(app.AppId);
        string escapedAppId = PowerShellValidation.EscapeForPowerShell(validatedAppId);

        string script = $@"
$ErrorActionPreference = 'Continue'

$script:OriginalHost = $host.UI.RawUI

try {{
    Import-Module '{corePath}' -Force -ErrorAction SilentlyContinue
    Import-Module '{dbModulePath}' -Force -ErrorAction Stop
    Import-Module '{enginePath}' -Force -ErrorAction Stop
    Import-Module '{orchestratorPath}' -Force -ErrorAction Stop

    $app = Get-ApplicationById -AppId '{escapedAppId}'
    if ('{encodedDefinition}') {{
        $app = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{encodedDefinition}')) | ConvertFrom-Json
        $app | Add-Member -NotePropertyName AppId -NotePropertyValue '{escapedAppId}' -Force
    }}
    if (-not $app) {{
        Write-Output '[STATUS] Application not found in database'
        @{{ Success = $false; Message = '{PowerShellValidation.EscapeForPowerShell(Resources.Resources.InstallResult_NotInCatalog)}'; Method = ''; AlreadyInstalled = $false }} | ConvertTo-Json -Compress
        exit
    }}

    Write-Output '[STATUS] Starting installation...'
    $result = Install-Application -Application $app{forceUpdateSwitch}
    $result['InstalledVersion'] = $null
    if ($result.Success) {{
        try {{
            Import-Module '{detectionPath}' -ErrorAction Stop
            Clear-RegistryAppsCache
            $observed = Get-ApplicationsInstallationStatus -Applications @($app) -Refresh
            $result['InstalledVersion'] = $observed[$app.AppId].Version
        }} catch {{ Write-Warning ""Version observation unavailable: $($_.Exception.Message)"" }}
    }}
    $result | ConvertTo-Json -Compress
}} catch {{
    $failureText = $_.Exception.Message
    if ({PowerShellExecutionPolicy.BlockedCondition}) {{ $failureText = '{PowerShellExecutionPolicy.BlockedMarker}' }}
    Write-Output ""[ERROR] $failureText""
    @{{ Success = $false; Message = $failureText; Method = ''; AlreadyInstalled = $false }} | ConvertTo-Json -Compress
}}
";

        string psPath = _executionService.GetPowerShellPath();
        string repoRoot = _pathService.GetSafeRepositoryRoot();
        string encodedScript = PowerShellHost.Encode(script);

        return new ProcessStartInfo
        {
            FileName = psPath,
            Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy {PowerShellExecutionPolicy.ProcessScopePolicy} -EncodedCommand {encodedScript}",
            WorkingDirectory = repoRoot,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            CreateNoWindow = true
        };
    }

    /// <inheritdoc/>
    public async Task<InstallResult> InstallApplicationAsync(
        ApplicationModel app,
        bool isDryRun,
        bool forceUpdate = false,
        Action<string>? progressCallback = null)
    {
        // Handle dry run mode
        if (isDryRun)
        {
            progressCallback?.Invoke($"{Resources.Resources.Common_DryRun} {LogFormat(nameof(Resources.Resources.AppManagement_SimulatingInstall), app.Name)}");
            await Task.Delay(500);
            return InstallResult.DryRun(app.Name);
        }

        return await Task.Run(async () =>
        {
            StringBuilder logBuilder = new StringBuilder();
            List<string> outputLines = new List<string>();

            try
            {
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_PreparingInstall), app.Name));

                ProcessStartInfo startInfo = CreateInstallationStartInfo(app, forceUpdate);

                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.Common_InstallingItem), app.Name));

                using Process process = new Process { StartInfo = startInfo };
                bool rawOutputOmitted = false;
                bool rawErrorOutputOmitted = false;

                process.OutputDataReceived += (sender, e) =>
                {
                    if (e.Data != null)
                    {
                        string line = e.Data.Trim();
                        if (!string.IsNullOrWhiteSpace(line))
                        {
                            bool isWinForgeLine =
                                line.StartsWith("[STATUS]", StringComparison.Ordinal) ||
                                line.StartsWith("[ERROR]", StringComparison.Ordinal) ||
                                line.StartsWith("[INFO]", StringComparison.Ordinal) ||
                                line.StartsWith("[SUCCESS]", StringComparison.Ordinal) ||
                                line.StartsWith("[WARNING]", StringComparison.Ordinal);
                            bool isJsonResult = line.StartsWith("{", StringComparison.Ordinal) &&
                                line.EndsWith("}", StringComparison.Ordinal);

                            if (isWinForgeLine && PowerShellExecutionPolicy.IsBlocked(line))
                            {
                                line = line.Replace(
                                    PowerShellExecutionPolicy.BlockedMarker,
                                    Resources.Resources.PowerShell_ExecutionPolicyBlocked,
                                    StringComparison.Ordinal);
                            }

                            if (isWinForgeLine || isJsonResult)
                            {
                                outputLines.Add(line);
                                logBuilder.AppendLine(line);
                            }

                            if (isWinForgeLine)
                            {
                                progressCallback?.Invoke($"{app.Name}: {line}");
                            }
                            else if (!isJsonResult)
                            {
                                // Vendor tools localize stdout according to Windows display language.
                                // Keep raw vendor text out of the main deployment log.
                                if (!rawOutputOmitted)
                                {
                                    rawOutputOmitted = true;
                                    logBuilder.AppendLine("Raw process output omitted from main log");
                                }
                            }
                        }
                    }
                };

                process.ErrorDataReceived += (sender, e) =>
                {
                    if (!string.IsNullOrWhiteSpace(e.Data))
                    {
                        if (!rawErrorOutputOmitted)
                        {
                            rawErrorOutputOmitted = true;
                            logBuilder.AppendLine("[STDERR] Raw process error output omitted from main log");
                            progressCallback?.Invoke($"{app.Name}: {GetLogResource(nameof(Resources.Resources.AppManagement_ProcessErrorReceived))}");
                        }
                    }
                };

                process.Start();
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();

                using CancellationTokenSource installTimeoutCts = new CancellationTokenSource(_executionService.InstallationTimeoutMs);
                try
                {
                    await process.WaitForExitAsync(installTimeoutCts.Token);
                }
                catch (OperationCanceledException) when (installTimeoutCts.IsCancellationRequested)
                {
                    try { process.Kill(entireProcessTree: true); } catch (Exception ex) { _logger.LogWarning($"Process kill failed (best effort): {ex.Message}"); }
                    throw new TimeoutException(string.Format(
                        CultureInfo.CurrentCulture,
                        Resources.Resources.InstallResult_TimedOut,
                        app.Name,
                        _executionService.InstallationTimeoutMs / 60000));
                }

                // Find JSON line in output
                string? jsonLine = null;
                for (int i = outputLines.Count - 1; i >= 0; i--)
                {
                    string trimmed = outputLines[i].Trim();
                    if (trimmed.StartsWith("{") && trimmed.EndsWith("}"))
                    {
                        jsonLine = trimmed;
                        break;
                    }
                }

                if (!string.IsNullOrEmpty(jsonLine))
                {
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(jsonLine);
                        JsonElement root = doc.RootElement;

                        InstallResult receipt = ParseEngineReceipt(root, logBuilder);
                        if (string.Equals(receipt.Message, Resources.Resources.PowerShell_ExecutionPolicyBlocked, StringComparison.Ordinal))
                        {
                            _logger.LogWarning("PowerShell execution policy refused to run the product scripts.");
                        }

                        progressCallback?.Invoke(receipt.Success
                            ? LogFormat(nameof(Resources.Resources.AppManagement_Completed), app.Name)
                            : LogFormat(nameof(Resources.Resources.AppManagement_FailedReason), app.Name, receipt.Message));
                        return receipt;
                    }
                    catch (JsonException)
                    {
                        return InstallResult.Failed(Resources.Resources.InstallResult_InvalidResponse, logBuilder.ToString());
                    }
                }

                // Native text can contain "not installed" or unrelated successes.
                // Only the structured orchestrator receipt can certify success.
                return InstallResult.Failed(
                    Resources.Resources.InstallResult_StatusUnknown,
                    logBuilder.ToString());
            }
            catch (Exception ex)
            {
                logBuilder.AppendLine($"Exception: {ex.Message}");
                _logger.LogError("Application management operation failed.", ex);
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.Common_ErrorWithMessage), ex.Message));
                return InstallResult.Failed(ex.Message, logBuilder.ToString());
            }
        });
    }

    /// <summary>
    /// Turns the JSON receipt of the installation engine into a result. A field the
    /// engine did not report reads as false or null.
    /// </summary>
    internal static InstallResult ParseEngineReceipt(JsonElement root, StringBuilder logBuilder)
    {
        bool success = IsTrue(root, "Success");
        string message = JsonHelper.GetJsonString(root, "Message") ?? string.Empty;
        string method = JsonHelper.GetJsonString(root, "Method") ?? string.Empty;
        if (!success && PowerShellExecutionPolicy.IsBlocked(message))
        {
            message = Resources.Resources.PowerShell_ExecutionPolicyBlocked;
        }

        int? exitCode = root.TryGetProperty("ExitCode", out JsonElement exitProp) &&
            exitProp.ValueKind == JsonValueKind.Number &&
            exitProp.TryGetInt32(out int parsedExitCode)
                ? parsedExitCode
                : null;

        logBuilder.AppendLine($"Result: Success={success}, Method={method}, Message={message}");

        return new InstallResult
        {
            Success = success,
            Message = message,
            Logs = logBuilder.ToString(),
            Method = method,
            MethodType = method.ToInstallationMethod(),
            AlreadyInstalled = IsTrue(root, "AlreadyInstalled"),
            InstalledVersion = success ? JsonHelper.GetJsonString(root, "InstalledVersion") : null,
            RestartRequired = IsTrue(root, "RestartRequired"),
            UpdateUnavailable = IsTrue(root, "UpdateUnavailable"),
            ExitCode = exitCode
        };
    }

    private static bool IsTrue(JsonElement root, string propertyName)
        => root.TryGetProperty(propertyName, out JsonElement property) &&
            property.ValueKind == JsonValueKind.True;

    /// <inheritdoc/>
    public async Task<InstallResult> UninstallApplicationAsync(
        ApplicationModel app,
        Action<string>? progressCallback = null)
    {
        await _cacheService.EnsureApplicationsCacheAsync();

        return await Task.Run(async () =>
        {
            StringBuilder logBuilder = new StringBuilder();

            try
            {
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_PreparingUninstall), app.Name));
                logBuilder.AppendLine($"Uninstalling: {app.Name}");

                string? wingetId = null;
                string? chocoPackage = null;

                if (_cacheService.TryGetApplicationData(app.AppId, out JsonElement appData))
                {
                    if (appData.TryGetProperty("Sources", out JsonElement sources))
                    {
                        wingetId = JsonHelper.GetJsonString(sources, "Winget");
                        chocoPackage = JsonHelper.GetJsonString(sources, "Chocolatey");
                    }
                }

                bool rejectedInvalidPackageId = false;
                if (UpdateSourcePolicy.RejectInvalidPackageId(wingetId, "Winget", logBuilder))
                {
                    wingetId = null;
                    rejectedInvalidPackageId = true;
                }

                if (UpdateSourcePolicy.RejectInvalidPackageId(chocoPackage, "Chocolatey", logBuilder))
                {
                    chocoPackage = null;
                    rejectedInvalidPackageId = true;
                }

                // Only a file or registry rule that sees the application now can tell
                // afterwards that it is still there.
                bool watched = (!string.IsNullOrEmpty(wingetId) || !string.IsNullOrEmpty(chocoPackage)) &&
                    HasWatchableRule(appData) &&
                    await IsSeenByItsRuleAsync(app.AppId);

                // Try Winget first
                bool wingetTried = false;
                if (!string.IsNullOrEmpty(wingetId))
                {
                    progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_UninstallingViaWinget), wingetId));
                    logBuilder.AppendLine($"Uninstalling via Winget: {wingetId}");

                    Task<VendorCommandResult> wingetRun = RunUninstallCommandAsync(
                        "winget",
                        $"uninstall --id \"{wingetId}\" --silent --accept-source-agreements",
                        logBuilder);
                    using (CancellationTokenSource hint = new CancellationTokenSource())
                    {
                        if (await Task.WhenAny(wingetRun, WaitBeforeHintAsync(UninstallHintDelay, hint.Token)) != wingetRun)
                        {
                            // Read by the user, unlike the progress kept for the log: in their language
                            progressCallback?.Invoke(string.Format(
                                CultureInfo.CurrentCulture, Resources.Resources.UninstallProgress_WaitingForClick, wingetId));
                        }

                        await hint.CancelAsync();
                    }

                    VendorCommandResult wingetResult = await wingetRun;

                    if (wingetResult.Success)
                    {
                        if (watched && await RemainsAfterRemovalAsync(app.AppId))
                        {
                            return ReportStillPresent(app, "Winget", logBuilder);
                        }

                        bool stillListed = await ForgetChocolateyLeftoverAsync(app, appData, chocoPackage, logBuilder);
                        progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Uninstalled), app.Name));
                        logBuilder.AppendLine("Winget uninstallation succeeded");
                        string? notice = stillListed
                            ? string.Format(CultureInfo.CurrentCulture, Resources.Resources.UninstallResult_ChocolateyStillListed, app.Name, chocoPackage)
                            : null;
                        return InstallResult.Successful(
                            notice ?? string.Format(CultureInfo.CurrentCulture, Resources.Resources.UninstallResult_Succeeded, app.Name),
                            logBuilder.ToString(),
                            "Winget",
                            alreadyInstalled: false,
                            notice: notice);
                    }

                    logBuilder.AppendLine($"Winget uninstallation failed (exit code: {wingetResult.ExitCode})");
                    wingetTried = !wingetResult.NotStarted;
                }

                // Try Chocolatey as fallback
                string? chocoRefusal = null;
                if (!string.IsNullOrEmpty(chocoPackage))
                {
                    progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_UninstallingViaChocolatey), chocoPackage));
                    logBuilder.AppendLine($"Uninstalling via Chocolatey: {chocoPackage}");

                    VendorCommandResult chocoResult = await RunUninstallCommandAsync(
                        "choco",
                        $"uninstall {chocoPackage} -y --no-progress",
                        logBuilder);

                    if (chocoResult.Success)
                    {
                        if (watched && await RemainsAfterRemovalAsync(app.AppId))
                        {
                            return ReportStillPresent(app, "Chocolatey", logBuilder);
                        }

                        progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Uninstalled), app.Name));
                        logBuilder.AppendLine("Chocolatey uninstallation succeeded");
                        return InstallResult.Successful(
                            string.Format(CultureInfo.CurrentCulture, Resources.Resources.UninstallResult_Succeeded, app.Name),
                            logBuilder.ToString(),
                            "Chocolatey",
                            alreadyInstalled: false);
                    }

                    logBuilder.AppendLine($"Chocolatey uninstallation failed (exit code: {chocoResult.ExitCode})");
                    // After a WinGet failure the refusal only says why when Chocolatey holds the package.
                    if (chocoResult.Refusal != null && (!wingetTried || IsHeldOrUnknown(chocoPackage, logBuilder)))
                    {
                        chocoRefusal = chocoResult.Refusal;
                    }
                }

                string errorMsg = chocoRefusal ?? (string.IsNullOrEmpty(wingetId) && string.IsNullOrEmpty(chocoPackage)
                    ? (rejectedInvalidPackageId
                        ? GetLogResource(nameof(Resources.Resources.AppManagement_InvalidPackageId))
                        : Resources.Resources.UninstallResult_NoSources)
                    : Resources.Resources.UninstallResult_AllMethodsFailed);

                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Failed), app.Name));
                logBuilder.AppendLine($"Uninstallation failed: {errorMsg}");
                return InstallResult.Failed(errorMsg, logBuilder.ToString());
            }
            catch (Exception ex)
            {
                logBuilder.AppendLine($"Exception: {ex.Message}");
                _logger.LogError("Application management operation failed.", ex);
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.Common_ErrorWithMessage), ex.Message));
                return InstallResult.Failed(ex.Message, logBuilder.ToString());
            }
        });
    }

    /// <inheritdoc/>
    public Task<UpdateCheckResult> CheckApplicationUpdateAsync(ApplicationModel app)
        => CheckApplicationUpdateAsync(app, forceRefresh: false);

    /// <inheritdoc/>
    public async Task<UpdateCheckResult> CheckApplicationUpdateAsync(ApplicationModel app, bool forceRefresh)
    {
        if (app.Status != ApplicationStatus.Installed &&
            app.Status != ApplicationStatus.AlreadyInstalled &&
            app.Status != ApplicationStatus.UpdateAvailable)
        {
            return UpdateCheckResult.UpToDate();
        }

        if (forceRefresh)
        {
            await InvalidateUpdateCacheAsync().ConfigureAwait(false);
        }

        await _cacheService.EnsureApplicationsCacheAsync();

        return await Task.Run(async () =>
        {
            try
            {
                string? wingetId = null;

                if (_cacheService.TryGetApplicationData(app.AppId, out JsonElement appData))
                {
                    if (appData.TryGetProperty("Sources", out JsonElement sources))
                    {
                        wingetId = JsonHelper.GetJsonString(sources, "Winget");
                    }
                }

                if (string.IsNullOrEmpty(wingetId))
                {
                    return UpdateCheckResult.NotCovered();
                }

                if (!PackageIdValidator.IsValidPackageId(wingetId))
                {
                    return FailUpdateCheck(app, "invalid winget package id");
                }

                WingetVersionAnswer installed = await GetInstalledVersionAsync(wingetId);
                if (installed.ExitCode == PackageManagerExitCodes.Winget.NoPackageFound)
                {
                    return UpdateCheckResult.NotCovered();
                }

                // A stopped list says nothing: it must not read as "up to date".
                if (installed.ExitCode != 0)
                {
                    return FailUpdateCheck(app, installed.Problem ?? "winget list gave no answer");
                }

                WingetVersionAnswer available = await GetRepositoryVersionAsync(wingetId);
                if (available.ExitCode == PackageManagerExitCodes.Winget.NoPackageFound)
                {
                    return UpdateCheckResult.NotCovered();
                }

                // winget show answers for any known package: nothing back means it failed
                // or timed out, which proves nothing about updates.
                if (string.IsNullOrEmpty(available.Version))
                {
                    return FailUpdateCheck(app, available.Problem ?? "winget show gave no version");
                }

                string installedVersion = installed.Version;
                string availableVersion = available.Version;
                if (string.IsNullOrEmpty(installedVersion))
                {
                    return UpdateCheckResult.UpToDate();
                }

                int comparison = VersionServiceImpl.CompareVersions(installedVersion, availableVersion);

                if (comparison < 0)
                {
                    return UpdateCheckResult.UpdateAvailable(installedVersion, availableVersion);
                }

                return UpdateCheckResult.UpToDate(installedVersion);
            }
            catch (Exception ex)
            {
                _logger.LogWarning($"Update check failed for '{app.AppId}': {ex.Message}");
                return UpdateCheckResult.Failed(ex.Message);
            }
        });
    }

    private UpdateCheckResult FailUpdateCheck(ApplicationModel app, string reason)
    {
        _logger.LogWarning($"Update check failed for '{app.AppId}': {reason}.");
        return UpdateCheckResult.Failed(GetLogResource(nameof(Resources.Resources.AppManagement_CannotDetermineVersion)));
    }

    /// <inheritdoc/>
    public async Task InvalidateUpdateCacheAsync()
    {
        try
        {
            _detectionService.InvalidateAllCache(CacheInvalidationReason.UserRequested);
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"[ApplicationManagementService] Detection cache invalidation failed: {ex.Message}");
        }

        try
        {
            string updateManagerPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "UpdateManager.psm1"));
            string script = PowerShellExecutionPolicy.ReportIfBlocked($@"
Import-Module '{updateManagerPath}' -Force -ErrorAction Stop
if (Get-Command -Name 'Clear-WingetUpdatesCache' -ErrorAction SilentlyContinue) {{
    Clear-WingetUpdatesCache
}} elseif (Get-Command -Name 'Clear-BatchUpdateCache' -ErrorAction SilentlyContinue) {{
    Clear-BatchUpdateCache
}}
");

            await _executionService.ExecutePowerShellScriptAsync(script).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"[ApplicationManagementService] Update cache invalidation failed: {ex.Message}");
        }
    }

    /// <inheritdoc/>
    public async Task<InstallResult> UpdateApplicationAsync(
        ApplicationModel app,
        Action<string>? progressCallback = null)
    {
        await _cacheService.EnsureApplicationsCacheAsync();

        return await Task.Run(async () =>
        {
            StringBuilder logBuilder = new StringBuilder();

            try
            {
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_PreparingUpdate), app.Name));
                logBuilder.AppendLine($"Updating: {app.Name}");
                // One time limit for every command and wait of this application.
                UpdateStart.Value = Clock();

                string? wingetId = null;
                string? chocoPackage = null;
                string? preferredUpdateSource = null;
                JsonElement appData = default;
                bool hasApplicationData = _cacheService.TryGetApplicationData(app.AppId, out appData);

                if (hasApplicationData)
                {
                    if (appData.TryGetProperty("Sources", out JsonElement sources))
                    {
                        wingetId = JsonHelper.GetJsonString(sources, "Winget");
                        chocoPackage = JsonHelper.GetJsonString(sources, "Chocolatey");
                    }

                    preferredUpdateSource = UpdateSourcePolicy.Normalize(
                        JsonHelper.GetJsonString(appData, PreferredUpdateSourcePropertyName));
                }

                bool rejectedInvalidPackageId = false;
                if (UpdateSourcePolicy.RejectInvalidPackageId(wingetId, UpdateSourcePolicy.SourceWinget, logBuilder))
                {
                    wingetId = null;
                    rejectedInvalidPackageId = true;
                }

                if (UpdateSourcePolicy.RejectInvalidPackageId(chocoPackage, UpdateSourcePolicy.SourceChocolatey, logBuilder))
                {
                    chocoPackage = null;
                    rejectedInvalidPackageId = true;
                }

                UpdateAttempt attempt;
                if (string.Equals(preferredUpdateSource, UpdateSourcePolicy.SourceChocolatey, StringComparison.OrdinalIgnoreCase))
                {
                    logBuilder.AppendLine($"Preferred update source: {UpdateSourcePolicy.SourceChocolatey}");
                    attempt = await TryUpdateViaChocolateyAsync(
                        app,
                        chocoPackage,
                        hasApplicationData ? appData : null,
                        verifyCommandDetection: true,
                        requireInstalled: false,
                        progressCallback,
                        logBuilder);
                }
                else if (string.Equals(preferredUpdateSource, UpdateSourcePolicy.SourceWinget, StringComparison.OrdinalIgnoreCase))
                {
                    logBuilder.AppendLine($"Preferred update source: {UpdateSourcePolicy.SourceWinget}");
                    attempt = await TryUpdateViaWingetAsync(app, wingetId, progressCallback, logBuilder);
                }
                else
                {
                    attempt = await TryUpdateViaWingetAsync(app, wingetId, progressCallback, logBuilder);
                    // A timed out installer may still be running: a second source must not start beside it.
                    // One still waiting for another installation would only meet it again, and one
                    // started too late would be stopped half way: the answer of winget stands.
                    if (attempt.Result is null && attempt.Failure?.TimedOut != true &&
                        !(attempt.Failure is UpdateFailure failed && InstallerBusyRetry.IsWingetBusy(failed.ExitCode)) &&
                        (string.IsNullOrEmpty(wingetId) || HasTimeForSecondSource()))
                    {
                        UpdateAttempt fallback = await TryUpdateViaChocolateyAsync(
                            app,
                            chocoPackage,
                            appData: null,
                            verifyCommandDetection: false,
                            requireInstalled: true,
                            progressCallback,
                            logBuilder);
                        attempt = attempt.Then(fallback);
                    }
                }

                if (attempt.Result != null)
                {
                    return attempt.Result;
                }

                if (attempt.Failure != null)
                {
                    string reason = attempt.Failure.Reason;
                    // Asked once, when no source is left to try.
                    if (hasApplicationData && PackageManagerExitCodes.IsWingetInUse(attempt.Failure.ExitCode))
                    {
                        reason = await BlockingPrograms.DescribeAsync(app.Name, appData, logBuilder) ?? reason;
                    }

                    string failureMessage = string.Format(
                        CultureInfo.CurrentCulture,
                        Resources.Resources.UpdateResult_Failed,
                        attempt.Failure.Source,
                        reason);
                    progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Failed), app.Name));
                    logBuilder.AppendLine($"Update failed: {attempt.Failure.Source} exit code {attempt.Failure.ExitCode}");
                    return new InstallResult
                    {
                        Success = false,
                        Message = failureMessage,
                        Logs = logBuilder.ToString(),
                        ExitCode = attempt.Failure.ExitCode
                    };
                }

                if (attempt.UnavailableReason != null)
                {
                    logBuilder.AppendLine($"Update unavailable: {attempt.UnavailableReason}");
                    return new InstallResult
                    {
                        Success = false,
                        UpdateUnavailable = true,
                        UnavailableReason = attempt.UnavailableReason,
                        Message = string.Format(
                            CultureInfo.CurrentCulture,
                            Resources.Resources.Status_UpdateUnavailableReason,
                            attempt.UnavailableReason),
                        Logs = logBuilder.ToString()
                    };
                }

                if (attempt.NotManaged)
                {
                    logBuilder.AppendLine("Update unavailable: no package manager manages this installation");
                    return new InstallResult
                    {
                        Success = false,
                        UpdateUnavailable = true,
                        Message = string.Format(CultureInfo.CurrentCulture, Resources.Resources.UpdateResult_Unavailable, app.Name),
                        Logs = logBuilder.ToString()
                    };
                }

                string errorMsg = UpdateSourcePolicy.IsPreferredSourceUnavailable(preferredUpdateSource, wingetId, chocoPackage)
                    ? string.Format(CultureInfo.CurrentCulture, Resources.Resources.UpdateResult_PreferredSourceUnavailable, preferredUpdateSource)
                    : rejectedInvalidPackageId
                        ? GetLogResource(nameof(Resources.Resources.AppManagement_InvalidPackageId))
                        : Resources.Resources.UpdateResult_NoSources;

                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Failed), app.Name));
                logBuilder.AppendLine($"Update failed: {errorMsg}");
                return InstallResult.Failed(errorMsg, logBuilder.ToString());
            }
            catch (Exception ex)
            {
                logBuilder.AppendLine($"Exception: {ex.Message}");
                _logger.LogError("Application management operation failed.", ex);
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.Common_ErrorWithMessage), ex.Message));
                return InstallResult.Failed(ex.Message, logBuilder.ToString());
            }
        });
    }

    /// <inheritdoc/>
    public Task<bool> LaunchApplicationAsync(ApplicationModel app) => _launcher.LaunchApplicationAsync(app);

    // No limit configured means that nothing runs short
    private bool HasTimeForSecondSource() =>
        _executionService.InstallationTimeoutMs <= 0 ||
        UpdateTimeLeft >= UpdateSourcePolicy.MinimumTimeForSecondSource;

    private async Task<UpdateAttempt> TryUpdateViaWingetAsync(
        ApplicationModel app,
        string? wingetId,
        Action<string>? progressCallback,
        StringBuilder logBuilder)
    {
        if (string.IsNullOrEmpty(wingetId))
        {
            return UpdateAttempt.NotAttempted;
        }

        string updating = LogFormat(nameof(Resources.Resources.AppManagement_UpdatingViaWinget), wingetId);
        progressCallback?.Invoke(updating);
        logBuilder.AppendLine($"Updating via Winget: {wingetId}");

        VendorCommandResult wingetResult = await RunWhenInstallerIdleAsync(
            "winget",
            $"upgrade --id \"{wingetId}\" --silent --accept-package-agreements --accept-source-agreements",
            InstallerBusyRetry.IsWingetBusy,
            updating,
            progressCallback,
            logBuilder);

        bool restartRequired = PackageManagerExitCodes.IsWingetRestart(wingetResult.ExitCode);
        if (wingetResult.Success || restartRequired)
        {
            progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Updated), app.Name));
            logBuilder.AppendLine("Winget update succeeded");
            return UpdateAttempt.Done(CreateUpdatedResult(
                app, UpdateSourcePolicy.SourceWinget, wingetResult.ExitCode, restartRequired, logBuilder));
        }

        if (PackageManagerExitCodes.IsWingetUpToDate(wingetResult.ExitCode))
        {
            // Nothing applicable is not proof that no newer version exists, so it has its own text.
            bool noApplicableUpdate = wingetResult.ExitCode == PackageManagerExitCodes.Winget.UpdateNotApplicable;
            progressCallback?.Invoke(LogFormat(
                noApplicableUpdate
                    ? nameof(Resources.Resources.UpdateResult_NoApplicableUpdate)
                    : nameof(Resources.Resources.AppManagement_AlreadyUpToDate),
                app.Name));
            logBuilder.AppendLine(noApplicableUpdate ? "No applicable update available" : "Application is already up to date");
            return UpdateAttempt.Done(new InstallResult
            {
                Success = true,
                AlreadyInstalled = true,
                Message = string.Format(
                    CultureInfo.CurrentCulture,
                    noApplicableUpdate
                        ? Resources.Resources.UpdateResult_NoApplicableUpdate
                        : Resources.Resources.UpdateResult_AlreadyUpToDate,
                    app.Name),
                Logs = logBuilder.ToString(),
                Method = UpdateSourcePolicy.SourceWinget,
                MethodType = UpdateSourcePolicy.SourceWinget.ToInstallationMethod(),
                ExitCode = wingetResult.ExitCode
            });
        }

        logBuilder.AppendLine($"Winget update failed (exit code: {wingetResult.ExitCode})");

        // Winget manages the application but will never update it: no other source may override that.
        string? blockedReason = wingetResult.ExitCode switch
        {
            PackageManagerExitCodes.Winget.InstalledVersionUnknown => Resources.Resources.UpdateUnavailable_VersionUnknown,
            PackageManagerExitCodes.Winget.PackagePinned => Resources.Resources.UpdateUnavailable_Pinned,
            _ => null
        };
        if (blockedReason != null)
        {
            return UpdateAttempt.Done(new InstallResult
            {
                Success = false,
                UpdateUnavailable = true,
                UnavailableReason = blockedReason,
                Message = string.Format(CultureInfo.CurrentCulture, Resources.Resources.Status_UpdateUnavailableReason, blockedReason),
                Logs = logBuilder.ToString(),
                ExitCode = wingetResult.ExitCode
            });
        }

        return wingetResult.NotStarted || wingetResult.ExitCode == PackageManagerExitCodes.Winget.NoPackageFound
            ? UpdateAttempt.Unmanaged
            : UpdateAttempt.Failed(UpdateSourcePolicy.SourceWinget, wingetResult);
    }

    private async Task<UpdateAttempt> TryUpdateViaChocolateyAsync(
        ApplicationModel app,
        string? chocoPackage,
        JsonElement? appData,
        bool verifyCommandDetection,
        bool requireInstalled,
        Action<string>? progressCallback,
        StringBuilder logBuilder)
    {
        if (string.IsNullOrEmpty(chocoPackage))
        {
            return UpdateAttempt.NotAttempted;
        }

        string updating = LogFormat(nameof(Resources.Resources.AppManagement_UpdatingViaChocolatey), chocoPackage);
        progressCallback?.Invoke(updating);
        logBuilder.AppendLine($"Updating via Chocolatey: {chocoPackage}");

        // Chocolatey must not install a second copy of an application it does not manage.
        string installedSwitch = requireInstalled ? " --fail-on-not-installed" : string.Empty;
        VendorCommandResult chocoResult = await RunWhenInstallerIdleAsync(
            "choco",
            $"upgrade {chocoPackage} -y --no-progress{installedSwitch}",
            InstallerBusyRetry.IsInstallerBusy,
            updating,
            progressCallback,
            logBuilder);

        bool restartRequired = PackageManagerExitCodes.IsInstallerRestart(chocoResult.ExitCode);
        if (chocoResult.Success || restartRequired)
        {
            if (verifyCommandDetection &&
                appData.HasValue &&
                !await VerifyCommandDetectionAsync(appData.Value, logBuilder))
            {
                progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Failed), app.Name));
                return UpdateAttempt.Done(InstallResult.Failed(
                    Resources.Resources.UpdateResult_VerificationFailed,
                    logBuilder.ToString()));
            }

            progressCallback?.Invoke(LogFormat(nameof(Resources.Resources.AppManagement_Updated), app.Name));
            logBuilder.AppendLine("Chocolatey update succeeded");
            return UpdateAttempt.Done(CreateUpdatedResult(
                app, UpdateSourcePolicy.SourceChocolatey, chocoResult.ExitCode, restartRequired, logBuilder));
        }

        logBuilder.AppendLine($"Chocolatey update failed (exit code: {chocoResult.ExitCode})");
        if (chocoResult.Refusal is string refusal)
        {
            return RefusedUpdate(chocoPackage, refusal, chocoResult.ExitCode, logBuilder);
        }

        if (chocoResult.NotStarted ||
            (requireInstalled && !await IsManagedByChocolateyAsync(chocoPackage, chocoResult.TimedOut, logBuilder)))
        {
            return UpdateAttempt.Unmanaged;
        }

        return UpdateAttempt.Failed(UpdateSourcePolicy.SourceChocolatey, chocoResult);
    }

    private UpdateAttempt RefusedUpdate(string chocoPackage, string refusal, int exitCode, StringBuilder logBuilder)
    {
        return IsHeldOrUnknown(chocoPackage, logBuilder)
            ? UpdateAttempt.Refused(UpdateSourcePolicy.SourceChocolatey, refusal, exitCode)
            : UpdateAttempt.Unavailable(refusal);
    }

    // Same rule as the engine: the library folder says whether Chocolatey holds the package.
    private bool IsHeldOrUnknown(string chocoPackage, StringBuilder logBuilder)
    {
        try
        {
            return IsChocolateyPackageRegistered(chocoPackage);
        }
        catch (Exception ex)
        {
            // Unknown is reported as a failure: a refusal must not pass for "nothing to update".
            logBuilder.AppendLine($"Chocolatey registration of {chocoPackage} not checked: {ex.Message}");
            _logger.LogWarning($"Chocolatey registration check failed: {ex.Message}");
            return true;
        }
    }

    /// <summary>
    /// Same rule as the engine: a failed upgrade only means "not managed" when the local
    /// list proves the package is absent.
    /// </summary>
    private async Task<bool> IsManagedByChocolateyAsync(string chocoPackage, bool upgradeTimedOut, StringBuilder logBuilder)
    {
        if (upgradeTimedOut)
        {
            return true;
        }

        // Chocolatey 1.x searches the remote feed unless told otherwise; 2.x refuses the switch.
        VendorCommandResult version = await RunUpdateCommandAsync("choco", "--version", logBuilder);
        System.Text.RegularExpressions.Match major = Regex.Match(
            version.Output, @"^\s*(\d+)\.\d+", RegexOptions.Multiline, DetectionRegexTimeout);
        string localSwitch = version.Success && major.Success &&
            int.Parse(major.Groups[1].Value, CultureInfo.InvariantCulture) < ChocolateyLocalListMajorVersion
                ? " --local-only"
                : string.Empty;

        VendorCommandResult list = await RunUpdateCommandAsync(
            "choco",
            $"list {chocoPackage} --exact{localSwitch}",
            logBuilder);

        string packageLine = @"^\s*" + Regex.Escape(chocoPackage) + @"[\s|]+\d";
        RegexOptions options = RegexOptions.IgnoreCase | RegexOptions.Multiline;
        return !Regex.IsMatch(list.Output, @"^\s*\d+ packages? installed", options, DetectionRegexTimeout) ||
            Regex.IsMatch(list.Output, packageLine, options, DetectionRegexTimeout);
    }

    private static InstallResult CreateUpdatedResult(
        ApplicationModel app,
        string source,
        int exitCode,
        bool restartRequired,
        StringBuilder logBuilder)
    {
        return new InstallResult
        {
            Success = true,
            Message = string.Format(CultureInfo.CurrentCulture, Resources.Resources.UpdateResult_Updated, app.Name),
            Logs = logBuilder.ToString(),
            Method = source,
            MethodType = source.ToInstallationMethod(),
            RestartRequired = restartRequired,
            ExitCode = exitCode
        };
    }

    private static string GetUpdateFailureReason(int exitCode) => exitCode switch
    {
        PackageManagerExitCodes.Winget.InstallInProgress or
            PackageManagerExitCodes.General.InstallInProgress => Resources.Resources.UpdateFailure_InstallerBusy,
        PackageManagerExitCodes.Winget.RebootRequiredForInstall => Resources.Resources.UpdateFailure_RestartFirst,
        PackageManagerExitCodes.Winget.DownloadFailed or
            PackageManagerExitCodes.Winget.DownloadSizeMismatch => Resources.Resources.UpdateFailure_Download,
        PackageManagerExitCodes.Winget.NoNetwork => Resources.Resources.UpdateFailure_Network,
        PackageManagerExitCodes.Winget.InstallerHashMismatch => Resources.Resources.UpdateFailure_Hash,
        PackageManagerExitCodes.Winget.PackageInUse or
            PackageManagerExitCodes.Winget.FileInUse or
            PackageManagerExitCodes.Winget.PackageInUseByApplication => Resources.Resources.UpdateFailure_InUse,
        PackageManagerExitCodes.Winget.NoApplicableInstaller => Resources.Resources.UpdateFailure_NoInstaller,
        _ => string.Format(CultureInfo.CurrentCulture, Resources.Resources.UpdateFailure_ExitCode, exitCode)
    };

    /// <summary>The first real failure of an update, kept for the final message.</summary>
    private sealed record UpdateFailure(string Source, int ExitCode, string Reason, bool TimedOut);

    /// <summary>
    /// Outcome of trying one update source: a final result, a failure that still allows
    /// the other source, or the proof that this source does not manage the application.
    /// </summary>
    private sealed record UpdateAttempt(
        InstallResult? Result,
        UpdateFailure? Failure,
        bool NotManaged,
        string? UnavailableReason = null)
    {
        public static UpdateAttempt NotAttempted { get; } = new(null, null, NotManaged: false);

        public static UpdateAttempt Unmanaged { get; } = new(null, null, NotManaged: true);

        public static UpdateAttempt Done(InstallResult result) => new(result, null, NotManaged: false);

        public static UpdateAttempt Failed(string source, VendorCommandResult command)
            => new(
                null,
                new UpdateFailure(
                    source,
                    command.ExitCode,
                    command.TimedOut ? Resources.Resources.UpdateFailure_TimedOut : GetUpdateFailureReason(command.ExitCode),
                    command.TimedOut),
                NotManaged: false);

        public static UpdateAttempt Refused(string source, string refusal, int exitCode)
            => new(null, new UpdateFailure(source, exitCode, refusal, TimedOut: false), NotManaged: false);

        // Not a result: a failure of the other source must still be reported.
        public static UpdateAttempt Unavailable(string reason)
            => new(null, null, NotManaged: false, reason);

        public UpdateAttempt Then(UpdateAttempt next)
            => new(next.Result, Failure ?? next.Failure, NotManaged || next.NotManaged, next.UnavailableReason);
    }

    private async Task<bool> VerifyCommandDetectionAsync(JsonElement appData, StringBuilder logBuilder)
    {
        if (!appData.TryGetProperty(DetectionPropertyName, out JsonElement detection) ||
            detection.ValueKind != JsonValueKind.Object)
        {
            logBuilder.AppendLine("Post-update command detection skipped: no detection configuration");
            return true;
        }

        string? method = JsonHelper.GetJsonString(detection, DetectionMethodPropertyName);
        string? commandLine = JsonHelper.GetJsonString(detection, DetectionCommandPropertyName);
        if (!string.Equals(method, DetectionMethodCommand, StringComparison.OrdinalIgnoreCase) ||
            string.IsNullOrWhiteSpace(commandLine))
        {
            logBuilder.AppendLine("Post-update command detection skipped: detection method is not Command");
            return true;
        }

        logBuilder.AppendLine($"Verifying update via command detection: {commandLine}");
        (bool Success, int ExitCode, string Output) detectionResult =
            await ExecuteCommandDetectionAsync(commandLine, logBuilder);

        if (detectionResult.ExitCode == VendorCommandRunner.NotVerifiedExitCode)
        {
            // Not looked at is not failed; the reason is already in the log.
            return true;
        }

        if (!detectionResult.Success)
        {
            logBuilder.AppendLine($"Post-update command detection failed (exit code: {detectionResult.ExitCode})");
            return false;
        }

        string? versionRegex = JsonHelper.GetJsonString(detection, DetectionVersionRegexPropertyName);
        if (!string.IsNullOrWhiteSpace(versionRegex) &&
            !IsDetectionOutputMatch(detectionResult.Output, versionRegex, logBuilder))
        {
            logBuilder.AppendLine("Post-update command detection failed: version pattern did not match");
            return false;
        }

        logBuilder.AppendLine("Post-update command detection succeeded");
        return true;
    }

    private static bool IsDetectionOutputMatch(string output, string versionRegex, StringBuilder logBuilder)
    {
        try
        {
            return Regex.IsMatch(output, versionRegex, RegexOptions.None, DetectionRegexTimeout);
        }
        catch (ArgumentException ex)
        {
            logBuilder.AppendLine($"Post-update command detection failed: invalid version pattern ({ex.Message})");
            return false;
        }
        catch (RegexMatchTimeoutException ex)
        {
            logBuilder.AppendLine($"Post-update command detection failed: version pattern timed out ({ex.Message})");
            return false;
        }
    }

    private static string GetLogResource(string resourceName)
        => DeploymentLog.GetResource(resourceName);

    private static string LogFormat(string resourceName, params object?[] args)
        => DeploymentLog.Format(resourceName, args);

    /// <summary>
    /// Kept as a protected member because derived test doubles call it when they stand in
    /// for a vendor command.
    /// </summary>
    protected static void AppendVendorOutputSummary(StringBuilder logBuilder, string output, string error)
        => DeploymentLog.AppendVendorOutputSummary(logBuilder, output, error);

    /// <summary>
    /// Gets the installed version of a package using winget list.
    /// </summary>
    private protected virtual Task<WingetVersionAnswer> GetInstalledVersionAsync(string wingetId)
        => _commandRunner.QueryWingetVersionAsync(
            wingetId,
            $"list --id \"{wingetId}\" --exact --disable-interactivity",
            VersionServiceImpl.ParseVersionFromWingetList);

    /// <summary>
    /// Gets the available version from repository using winget show.
    /// </summary>
    private protected virtual Task<WingetVersionAnswer> GetRepositoryVersionAsync(string wingetId)
        => _commandRunner.QueryWingetVersionAsync(
            wingetId,
            $"show --id \"{wingetId}\" --exact --disable-interactivity",
            VersionServiceImpl.ParseVersionFromWingetShow);

    /// <summary>
    /// Executes an update command and returns the result.
    /// </summary>
    protected virtual async Task<(bool Success, int ExitCode, string Output)> ExecuteUpdateCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
    {
        VendorCommandResult result = await RunVendorUpdateCommandAsync(command, arguments, logBuilder);
        if (CommandCompletion.Value is StrongBox<VendorCommandResult?> completion)
        {
            completion.Value = result;
        }

        return (result.Success, result.ExitCode, result.Output);
    }

    /// <summary>
    /// Starts the package manager process of an update command.
    /// </summary>
    private protected virtual Task<VendorCommandResult> RunVendorUpdateCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
        => _commandRunner.RunAsync(command, arguments, "Update command", logBuilder, UpdateTimeLeft);

    /// <summary>What is left of the time given to the current update, or null outside one.</summary>
    private protected TimeSpan? UpdateTimeLeft => UpdateStart.Value is DateTimeOffset start
        ? start + TimeSpan.FromMilliseconds(_executionService.InstallationTimeoutMs) - Clock()
        : null;

    /// <summary>The time the update limit is measured with. Tests replace it.</summary>
    internal Func<DateTimeOffset> Clock { get; set; } = () => DateTimeOffset.UtcNow;

    /// <summary>
    /// Runs an update command again while another installation holds the system, and returns
    /// the last answer.
    /// </summary>
    private async Task<VendorCommandResult> RunWhenInstallerIdleAsync(
        string command,
        string arguments,
        Func<int, bool> isBusy,
        string runningStatus,
        Action<string>? progressCallback,
        StringBuilder logBuilder)
    {
        VendorCommandResult result = await RunUpdateCommandAsync(command, arguments, logBuilder);
        foreach (TimeSpan delay in InstallerBusyRetry.Delays)
        {
            if (!isBusy(result.ExitCode) || UpdateTimeLeft - delay < InstallerBusyRetry.MinimumTimeForRetry)
            {
                break;
            }

            int seconds = (int)delay.TotalSeconds;
            progressCallback?.Invoke(string.Format(
                CultureInfo.CurrentCulture, Resources.Resources.UpdateProgress_InstallerBusy, seconds));
            logBuilder.AppendLine($"Another installation is in progress, next attempt in {seconds} seconds");
            await DelayAsync(delay);
            progressCallback?.Invoke(runningStatus);
            result = await RunUpdateCommandAsync(command, arguments, logBuilder);
        }

        return result;
    }

    private async Task<VendorCommandResult> RunUpdateCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
    {
        StrongBox<VendorCommandResult?> completion = new();
        CommandCompletion.Value = completion;
        (bool Success, int ExitCode, string Output) result = await ExecuteUpdateCommandAsync(command, arguments, logBuilder);
        return completion.Value ?? new VendorCommandResult(result.Success, result.ExitCode, result.Output);
    }

    /// <summary>
    /// Executes a command detection probe and returns the result.
    /// </summary>
    protected virtual async Task<(bool Success, int ExitCode, string Output)> ExecuteCommandDetectionAsync(
        string commandLine,
        StringBuilder logBuilder)
    {
        VendorCommandResult result = await _commandRunner.RunDetectionAsync(commandLine, logBuilder);
        return (result.Success, result.ExitCode, result.Output);
    }

    /// <summary>What the library of Chocolatey is found from. Tests replace it.</summary>
    internal ChocolateyHost LibraryHost { get; set; } = new();

    internal virtual bool IsChocolateyPackageRegistered(string package)
    {
        return ChocolateyLibrary.IsRegistered(package, LibraryHost);
    }

    /// <summary>The wait before the hint of a long uninstall; replaced by the tests.</summary>
    protected virtual Task WaitBeforeHintAsync(TimeSpan delay, CancellationToken cancellationToken) =>
        Task.Delay(delay, cancellationToken);

    /// <summary>Waits between two looks at a removal or two update attempts; replaced by the tests.</summary>
    protected virtual Task DelayAsync(TimeSpan delay) => Task.Delay(delay);

    private static bool HasWatchableRule(JsonElement entry)
    {
        // A shared runtime answers for Windows or for another program once its package is gone
        // (DirectX is part of Windows): its rule says nothing about the uninstaller.
        if (entry.ValueKind != JsonValueKind.Object ||
            HasTag(entry, RuntimeTag) ||
            !entry.TryGetProperty(DetectionPropertyName, out JsonElement detection) ||
            detection.ValueKind != JsonValueKind.Object)
        {
            return false;
        }

        string? method = JsonHelper.GetJsonString(detection, DetectionMethodPropertyName);
        return string.Equals(method, DetectionMethodFile, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(method, DetectionMethodRegistry, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Whether the rule of the application finds it. A rule that cannot tell says no.
    /// </summary>
    private async Task<bool> IsSeenByItsRuleAsync(string appId)
    {
        try
        {
            _ruleDetection ??= new JsonApplicationDetectionService(_pathService, chocolatey: _chocolatey);
            Dictionary<string, InstalledPackageInfo?> answers = await _ruleDetection.EvaluateRulesAsync([appId]);
            return answers.TryGetValue(appId, out InstalledPackageInfo? info) && info != null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException
            or JsonException or InvalidOperationException or ArgumentException or NotSupportedException)
        {
            _logger.LogWarning($"Detection of {appId} around its removal failed: {ex.Message}");
            return false;
        }
    }

    private async Task<bool> RemainsAfterRemovalAsync(string appId)
    {
        int waits = (int)(RemovalTimeout / RemovalPollInterval);
        for (int wait = 0; await IsSeenByItsRuleAsync(appId); wait++)
        {
            if (wait == waits)
            {
                return true;
            }

            await DelayAsync(RemovalPollInterval);
        }

        return false;
    }

    private InstallResult ReportStillPresent(ApplicationModel app, string method, StringBuilder logBuilder)
    {
        string notice = string.Format(CultureInfo.CurrentCulture, Resources.Resources.UninstallResult_StillDetected, app.Name);
        logBuilder.AppendLine($"{method} returned success, but the application is still detected");
        _detectionService.InvalidateCacheForApp(app.AppId, CacheInvalidationReason.ApplicationUninstalled);
        return InstallResult.Remaining(notice, logBuilder.ToString(), method);
    }

    /// <summary>
    /// WinGet removed the application, but Chocolatey may still list it. The registration
    /// is only forgotten when that cannot cost a program: a portable package is the
    /// program, and a package may follow another version than the one removed.
    /// </summary>
    /// <returns>Whether Chocolatey is left listing the package, or may be.</returns>
    private async Task<bool> ForgetChocolateyLeftoverAsync(
        ApplicationModel app,
        JsonElement entry,
        string? package,
        StringBuilder logBuilder)
    {
        if (string.IsNullOrEmpty(package))
        {
            return false;
        }

        try
        {
            // Judged first: that settles the variable choco reads, so the library read here is its own.
            string? refusal = _chocolatey.Find().Refusal;
            if (!IsChocolateyPackageRegistered(package))
            {
                return false;
            }

            string? reason = refusal ??
                await FindRemainingPresenceAsync(app, entry) ??
                ChocolateyLibrary.FindRemovalBlocker(package, LibraryHost);
            if (reason == null)
            {
                logBuilder.AppendLine($"Removing the remaining Chocolatey registration: {package}");
                VendorCommandResult result = await RunUninstallCommandAsync(
                    "choco",
                    $"uninstall {package} -y --skip-autouninstaller --skip-powershell",
                    logBuilder);
                if (result.Success)
                {
                    return false;
                }

                reason = result.Refusal ?? $"choco exited with code {result.ExitCode}";
            }

            logBuilder.AppendLine($"Chocolatey still lists {package}, left unchanged: {reason}");
        }
        catch (Exception ex)
        {
            // The application is gone: nothing here may turn that into a failure.
            logBuilder.AppendLine($"Chocolatey registration of {package} not checked: {ex.Message}");
            _logger.LogWarning($"Chocolatey registration check failed: {ex.Message}");
        }

        return true;
    }

    /// <summary>
    /// Scans again and returns why the application cannot be held for gone, or null.
    /// </summary>
    private async Task<string?> FindRemainingPresenceAsync(ApplicationModel app, JsonElement entry)
    {
        _detectionService.InvalidateAllCache(CacheInvalidationReason.UserRequested);
        BatchDetectionResult scan = await _detectionService.GetInstalledPackagesAsync(forceRefresh: true);
        if (!scan.IsComplete)
        {
            return "the detection scan was incomplete";
        }

        if (!scan.RuleResults.ContainsKey(app.AppId))
        {
            return "its detection rule could not be decided";
        }

        return PackageMatcher.IsStillPresent(app, scan, CatalogueIdentity.FromJson(entry))
            ? "the application is still detected"
            : null;
    }

    /// <summary>
    /// Executes an uninstall command and returns the result.
    /// </summary>
    protected virtual async Task<(bool Success, int ExitCode, string Output)> ExecuteUninstallCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
    {
        VendorCommandResult result = await _commandRunner.RunAsync(command, arguments, "Uninstall command", logBuilder);
        ReportCompletion(result);
        return (result.Success, result.ExitCode, result.Output);
    }

    /// <summary>Carries what the tuple of a command method cannot: whether it started.</summary>
    private protected static void ReportCompletion(VendorCommandResult result)
    {
        if (CommandCompletion.Value is StrongBox<VendorCommandResult?> completion)
        {
            completion.Value = result;
        }
    }

    private async Task<VendorCommandResult> RunUninstallCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
    {
        StrongBox<VendorCommandResult?> completion = new();
        CommandCompletion.Value = completion;
        (bool Success, int ExitCode, string Output) result = await ExecuteUninstallCommandAsync(command, arguments, logBuilder);
        return completion.Value ?? new VendorCommandResult(result.Success, result.ExitCode, result.Output);
    }
}
