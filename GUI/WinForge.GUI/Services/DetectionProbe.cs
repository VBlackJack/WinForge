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

#nullable enable

using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Enumeration;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>
/// Shared detection engine for probing ad-hoc and catalog detection configurations.
/// </summary>
public sealed class DetectionProbe : IDetectionProbe
{
    private const char PackageNameWildcard = '*';
    private const int CommandTimeoutMs = 5000;
    private const int SuccessExitCode = 0;

    /// <summary>
    /// Upper bound on the file system entries examined while expanding one wildcard path.
    /// </summary>
    private const int MaxWildcardEntriesExamined = 10000;

    private static readonly char[] WildcardCharacters = ['*', '?'];
    private const string WindowsFeatureElevationRequiredDetail =
        "Administrator privileges are required to query Windows features.";

    private static readonly string[] WindowsFeatureElevationErrorMarkers =
    [
        "requires elevation",
        "elevated",
        "administrator",
        "administrateur",
        "access is denied",
        "denied",
        "refus",
        "privilege",
        "privil"
    ];

    /// <summary>
    /// Regex pattern for validating Windows feature names.
    /// Only allows alphanumeric characters, hyphens, and underscores.
    /// </summary>
    private static readonly Regex ValidFeatureNamePattern = new(
        @"^[a-zA-Z0-9\-_]+$",
        RegexOptions.Compiled,
        TimeSpan.FromMilliseconds(100));

    /// <summary>
    /// Regex timeout for version extraction patterns to prevent ReDoS attacks.
    /// Intentionally not configurable: surfacing this to user config would let an
    /// attacker who controls the configuration disable the protection entirely.
    /// </summary>
    private static readonly TimeSpan RegexTimeout = TimeSpan.FromMilliseconds(500);

    /// <summary>
    /// Names of the JSON array properties holding the registry-path validation policy.
    /// </summary>
    private const string AllowedRegistryPatternsPropertyName = "allowedPatterns";
    private const string BlockedRegistryPatternsPropertyName = "blockedPatterns";

    /// <summary>
    /// Maximum registry path length accepted (guards against DoS via very deep paths).
    /// </summary>
    private const int MaxRegistryPathLength = 512;

    private readonly ILoggingService _logger;
    private readonly IAppxPackageProvider _appxPackageProvider;
    private readonly IDetectionProcessRunner _processRunner;
    private readonly IChocolateyProgramService _chocolatey;

    /// <summary>
    /// Base names of executables permitted for the Command detection method.
    /// Loaded fail-closed: any load failure yields an empty set, which denies
    /// every Command detection rather than allowing all.
    /// </summary>
    private readonly HashSet<string> _allowedDetectionExecutables;
    private readonly HashSet<string> _allowedDetectionArguments;

    /// <summary>
    /// Registry-path validation patterns, read from the same Config file as the
    /// PowerShell stack so the two cannot drift. Loaded fail-closed: any load failure
    /// yields an empty allow-list, which denies every Registry detection rather than
    /// allowing all (never fails open on an empty block-list).
    /// </summary>
    private readonly IReadOnlyList<Regex> _allowedRegistryPatterns;
    private readonly IReadOnlyList<Regex> _blockedRegistryPatterns;

    /// <summary>
    /// Initializes a new instance of the detection probe.
    /// </summary>
    public DetectionProbe(
        ILoggerFactory? loggerFactory = null,
        IRepositoryPathService? repositoryPathService = null,
        IAppxPackageProvider? appxPackageProvider = null,
        IChocolateyProgramService? chocolatey = null)
        : this(loggerFactory, repositoryPathService, appxPackageProvider, new DetectionProcessRunner(), chocolatey)
    {
    }

    /// <summary>
    /// Initializes a probe that launches processes through the supplied runner.
    /// </summary>
    internal DetectionProbe(
        ILoggerFactory? loggerFactory,
        IRepositoryPathService? repositoryPathService,
        IAppxPackageProvider? appxPackageProvider,
        IDetectionProcessRunner processRunner,
        IChocolateyProgramService? chocolatey = null)
    {
        _chocolatey = chocolatey ?? new ChocolateyProgramService(loggerFactory);
        _appxPackageProvider = appxPackageProvider ?? AppxPackageProvider.Shared;
        _processRunner = processRunner;
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<DetectionProbe>();
        _allowedDetectionExecutables = DetectionExecutableAllowlist.Load(repositoryPathService, _logger);
        _allowedDetectionArguments = DetectionExecutableAllowlist.LoadAllowedArguments(repositoryPathService, _logger);
        (_allowedRegistryPatterns, _blockedRegistryPatterns) = LoadRegistryPolicy(repositoryPathService);
    }

    /// <summary>What the elevated judgement of a command reads. Tests replace single members.</summary>
    internal ChocolateyHost CommandHost { get; init; } = new();

    /// <summary>
    /// Loads the registry-path validation policy from the shared configuration file.
    /// Fails closed: a missing, unreadable, or malformed file (or one with no usable
    /// allowed patterns) produces an empty allow-list, denying every Registry
    /// detection rather than permitting arbitrary registry reads.
    /// </summary>
    private (IReadOnlyList<Regex> Allowed, IReadOnlyList<Regex> Blocked) LoadRegistryPolicy(
        IRepositoryPathService? repositoryPathService)
    {
        List<Regex> allowed = new List<Regex>();
        List<Regex> blocked = new List<Regex>();

        if (repositoryPathService is null)
        {
            _logger.LogWarning(
                "Registry detection policy unavailable (no repository path service); Registry detection is disabled.");
            return (allowed, blocked);
        }

        string policyPath = repositoryPathService.GetPath(
            WinForgePathNames.ConfigDirectoryName,
            WinForgePathNames.DetectionRegistryPolicyFileName);

        if (!File.Exists(policyPath))
        {
            _logger.LogError(
                $"Registry detection policy not found at '{policyPath}'; Registry detection is disabled.");
            return (allowed, blocked);
        }

        try
        {
            string json = File.ReadAllText(policyPath);
            using JsonDocument document = JsonDocument.Parse(json);
            allowed = CompileRegistryPatterns(document.RootElement, AllowedRegistryPatternsPropertyName);
            blocked = CompileRegistryPatterns(document.RootElement, BlockedRegistryPatternsPropertyName);

            if (allowed.Count == 0)
            {
                _logger.LogError(
                    $"Registry detection policy '{policyPath}' has no usable allowed patterns; Registry detection is disabled.");
            }
        }
        catch (Exception ex)
        {
            _logger.LogError("Failed to load registry detection policy; Registry detection is disabled.", ex);
            return (new List<Regex>(), new List<Regex>());
        }

        return (allowed, blocked);
    }

    /// <summary>
    /// Compiles the regex patterns from a named JSON array property. Patterns are
    /// matched case-insensitively, mirroring the PowerShell -match operator.
    /// </summary>
    private static List<Regex> CompileRegistryPatterns(JsonElement root, string propertyName)
    {
        List<Regex> patterns = new List<Regex>();

        if (root.TryGetProperty(propertyName, out JsonElement array) &&
            array.ValueKind == JsonValueKind.Array)
        {
            foreach (JsonElement entry in array.EnumerateArray())
            {
                string? value = entry.GetString();
                if (!string.IsNullOrWhiteSpace(value))
                {
                    patterns.Add(new Regex(
                        value,
                        RegexOptions.IgnoreCase | RegexOptions.Compiled,
                        RegexTimeout));
                }
            }
        }

        return patterns;
    }

    /// <summary>
    /// Validates a registry path against the shared allow/block policy. A path is
    /// allowed only when it matches an allowed pattern and no blocked pattern. With
    /// an empty allow-list (fail-closed load) every path is denied.
    /// </summary>
    private bool IsRegistryPathAllowed(string path)
    {
        string normalizedPath = path.Replace('/', '\\');

        try
        {
            foreach (Regex blocked in _blockedRegistryPatterns)
            {
                if (blocked.IsMatch(normalizedPath))
                {
                    return false;
                }
            }

            if (normalizedPath.Length > MaxRegistryPathLength)
            {
                return false;
            }

            foreach (Regex allowed in _allowedRegistryPatterns)
            {
                if (allowed.IsMatch(normalizedPath))
                {
                    return true;
                }
            }
        }
        catch (RegexMatchTimeoutException)
        {
            // Fail closed on a pathological path that times out a pattern match.
            return false;
        }

        return false;
    }

    /// <inheritdoc/>
    public async Task<DetectionProbeResult> ProbeAsync(
        DetectionConfiguration config,
        PathValidationPolicy pathPolicy,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(config);
        cancellationToken.ThrowIfCancellationRequested();

        try
        {
            return config.Method.ToDetectionMethod() switch
            {
                DetectionMethod.Registry => DetectRegistry(config),
                DetectionMethod.Command => await DetectCommandAsync(config, cancellationToken),
                DetectionMethod.File => DetectFile(config, pathPolicy),
                DetectionMethod.WindowsFeature => await DetectWindowsFeatureAsync(config, cancellationToken),
                DetectionMethod.StoreApp => await DetectStoreAppAsync(config, cancellationToken),
                _ => DetectionProbeResult.Unsupported($"Unsupported detection method: {config.Method}")
            };
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            _logger.LogError("Detection probe failed", ex);
            return DetectionProbeResult.Error(ex.Message);
        }
    }

    /// <summary>
    /// Returns the primary path followed by the alternate paths of a rule.
    /// </summary>
    private static List<string> GetPathCandidates(DetectionConfiguration config)
    {
        List<string> candidates = new List<string>();
        if (!string.IsNullOrWhiteSpace(config.Path))
        {
            candidates.Add(config.Path);
        }

        if (config.AlternatePaths != null)
        {
            candidates.AddRange(config.AlternatePaths.Where(path => !string.IsNullOrWhiteSpace(path)));
        }

        return candidates;
    }

    /// <summary>
    /// Probes each candidate in order and returns the first match. Without a match, a probe
    /// failure or a refusal outranks an absence, which outranks a rejected candidate.
    /// </summary>
    private static DetectionProbeResult ProbeCandidates(
        IReadOnlyList<string> candidates,
        Func<string, DetectionProbeResult> probeCandidate)
    {
        List<DetectionProbeResult> misses = new List<DetectionProbeResult>();
        // Select is lazy: nothing after the first match is probed.
        foreach (DetectionProbeResult result in candidates.Select(probeCandidate))
        {
            if (result.Outcome == DetectionOutcome.Found)
            {
                return result;
            }

            misses.Add(result);
        }

        return misses.FirstOrDefault(miss => miss.Outcome == DetectionOutcome.Error)
            ?? misses.FirstOrDefault(miss => miss.IsRefused)
            ?? misses.FirstOrDefault(miss => miss.Outcome == DetectionOutcome.NotFound)
            ?? misses[0];
    }

    /// <summary>
    /// Detects application via registry.
    /// </summary>
    private DetectionProbeResult DetectRegistry(DetectionConfiguration config)
    {
        List<string> candidates = GetPathCandidates(config);
        if (candidates.Count == 0)
        {
            return DetectionProbeResult.InvalidInput("Registry path is required.");
        }

        return ProbeCandidates(candidates, path => DetectRegistryPath(config, path));
    }

    private DetectionProbeResult DetectRegistryPath(DetectionConfiguration config, string path)
    {
        try
        {
            // Security: validate the path against the shared registry policy before
            // opening any key (mirrors the PowerShell DetectionRegistryGuard, same file).
            if (!IsRegistryPathAllowed(path))
            {
                _logger.LogWarning(
                    $"Registry detection blocked: '{path}' is not allowed by the registry policy.");
                return DetectionProbeResult.Refused("Registry path is not allowed for detection.");
            }

            (RegistryKey? hive, string? subKey) = ParseRegistryPath(path);
            if (hive == null || subKey == null)
            {
                return DetectionProbeResult.InvalidInput("Unsupported registry hive.");
            }
            using RegistryKey? key = hive.OpenSubKey(subKey);
            if (key == null)
            {
                return DetectionProbeResult.NotFound();
            }

            // Checked first: a VersionKey must not hide the comparison.
            if (config.MinimumValue.HasValue && !MeetsMinimum(key, config.RegistryValue, config.MinimumValue.Value))
            {
                return DetectionProbeResult.NotFound();
            }

            string? version = null;

            if (!string.IsNullOrEmpty(config.VersionKey))
            {
                object? versionValue = key.GetValue(config.VersionKey);
                if (versionValue == null)
                {
                    return DetectionProbeResult.NotFound();
                }

                version = versionValue.ToString();

                if (!string.IsNullOrEmpty(config.VersionRegex) && version != null)
                {
                    try
                    {
                        Match match = Regex.Match(version, config.VersionRegex, RegexOptions.None, RegexTimeout);
                        if (match.Success && match.Groups.Count > 1)
                        {
                            version = match.Groups[1].Value;
                        }
                    }
                    catch (RegexMatchTimeoutException)
                    {
                        _logger.LogWarning("Version regex timed out during registry detection - possible ReDoS pattern");
                    }
                }
            }
            else if (!string.IsNullOrEmpty(config.RegistryValue))
            {
                object? value = key.GetValue(config.RegistryValue);
                if (value == null)
                {
                    return DetectionProbeResult.NotFound();
                }

                if (!string.IsNullOrEmpty(config.ExpectedValue) &&
                    value.ToString() != config.ExpectedValue)
                {
                    return DetectionProbeResult.NotFound();
                }

                version = value.ToString();
            }

            return DetectionProbeResult.Found(DetectionSource.Registry, version);
        }
        catch (Exception ex)
        {
            _logger.LogError("Registry detection failed", ex);
            return DetectionProbeResult.Error(ex.Message);
        }
    }

    private static bool MeetsMinimum(RegistryKey key, string? valueName, JsonElement minimum)
    {
        if (string.IsNullOrEmpty(valueName))
        {
            return false;
        }

        string? stored = Convert.ToString(key.GetValue(valueName), CultureInfo.InvariantCulture);
        return long.TryParse(minimum.ToString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long required) &&
            long.TryParse(stored, NumberStyles.Integer, CultureInfo.InvariantCulture, out long actual) &&
            actual >= required;
    }

    /// <summary>
    /// Parses a registry path like "HKLM:\SOFTWARE\..." into hive and subkey.
    /// </summary>
    private static (RegistryKey? Hive, string? SubKey) ParseRegistryPath(string path)
    {
        // XM1: real separator normalization (the previous Replace("\\","\\") was a no-op).
        string normalizedPath = path.Replace('/', '\\').TrimEnd('\\');

        RegistryKey? hive = null;
        string? subKey = null;

        if (normalizedPath.StartsWith("HKLM:\\", StringComparison.OrdinalIgnoreCase) ||
            normalizedPath.StartsWith("HKEY_LOCAL_MACHINE\\", StringComparison.OrdinalIgnoreCase))
        {
            hive = Registry.LocalMachine;
            subKey = normalizedPath.Contains(":\\", StringComparison.Ordinal)
                ? normalizedPath[(normalizedPath.IndexOf(":\\", StringComparison.Ordinal) + 2)..]
                : normalizedPath[(normalizedPath.IndexOf('\\') + 1)..];
        }
        else if (normalizedPath.StartsWith("HKCU:\\", StringComparison.OrdinalIgnoreCase) ||
                 normalizedPath.StartsWith("HKEY_CURRENT_USER\\", StringComparison.OrdinalIgnoreCase))
        {
            hive = Registry.CurrentUser;
            subKey = normalizedPath.Contains(":\\", StringComparison.Ordinal)
                ? normalizedPath[(normalizedPath.IndexOf(":\\", StringComparison.Ordinal) + 2)..]
                : normalizedPath[(normalizedPath.IndexOf('\\') + 1)..];
        }

        return (hive, subKey);
    }

    /// <summary>
    /// Detects application via command execution.
    /// </summary>
    private async Task<DetectionProbeResult> DetectCommandAsync(
        DetectionConfiguration config,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrEmpty(config.Command))
        {
            return DetectionProbeResult.InvalidInput("Command is required.");
        }

        try
        {
            string[] parts = config.Command.Split(' ', 2);
            // The service finds choco itself: PATH and PATHEXT could lead this name elsewhere.
            // An elevated process finds every other program itself too, without PATHEXT.
            bool isChocolatey = ChocolateyProgramService.IsChocolateyCommand(parts[0]);
            bool elevated = !isChocolatey && CommandHost.IsElevated();
            string executable = isChocolatey || elevated
                ? parts[0]
                : ResolveExecutablePath(parts[0], Environment.GetEnvironmentVariable);

            // Security: only allowlisted executables may be launched for Command detection.
            // Mirrors the PowerShell modules' allowlist gate and closes the arbitrary command
            // execution path that an imported catalog could otherwise reach.
            string executableName = Path.GetFileName(executable);
            if (!_allowedDetectionExecutables.Contains(executableName))
            {
                _logger.LogWarning(
                    $"Command detection blocked: '{executable}' is not in the detection allowlist.");
                return DetectionProbeResult.Refused("Executable is not allowed for command detection.");
            }

            string arguments = parts.Length > 1 ? parts[1] : string.Empty;

            // Security: the executable allowlist alone is not sufficient, because it permits
            // interpreters (python, node, pwsh, ruby, perl, php) that accept code as an
            // argument - and rejecting metacharacters does not stop them, since
            // "pwsh -Command Start-Process calc" contains none. Detection only ever needs to
            // ask a program for its version, so the arguments are allowlisted too.
            if (!DetectionArgumentGuard.IsAllowed(arguments, _allowedDetectionArguments))
            {
                _logger.LogWarning(
                    $"Command detection blocked: arguments for '{executable}' are not on the detection argument allowlist.");
                return DetectionProbeResult.Refused("Command arguments are not allowed for command detection.");
            }

            if (ChocolateyProgramService.IsChocolateyCommand(executable))
            {
                ChocolateyProgram chocolatey = await Task.Run(_chocolatey.Find, cancellationToken);
                if (chocolatey.Refusal != null)
                {
                    // It is there: never "not installed", which would offer to install it.
                    _logger.LogWarning($"Command detection: {chocolatey.Refusal}");
                    return DetectionProbeResult.Found(DetectionSource.Command, Loc.Status_Refused);
                }

                if (chocolatey.Path is null)
                {
                    return DetectionProbeResult.NotFound("Chocolatey was not found.");
                }

                executable = chocolatey.Path;
            }

            if (elevated)
            {
                return await DetectElevatedCommandAsync(config, executable, arguments, cancellationToken);
            }

            return await RunCommandRuleAsync(config, executable, arguments, cancellationToken);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            _logger.LogError("Command detection failed", ex);
            return DetectionProbeResult.Error(ex.Message);
        }
    }

    // Only a program that no standard user can change is run. For any other, the rule is answered
    // from the file, and a "no" that was not proved is a refusal, never an absence.
    private async Task<DetectionProbeResult> DetectElevatedCommandAsync(
        DetectionConfiguration config,
        string command,
        string arguments,
        CancellationToken cancellationToken)
    {
        ElevatedCommand found = await Task.Run(
            () => new ElevatedCommandResolver(CommandHost, _logger)
                .Resolve(command, GetKnownExecutablePaths(command, CommandHost.ReadVariable)),
            cancellationToken);

        switch (found.State)
        {
            case ElevatedCommandState.Trusted:
                DetectionProbeResult result =
                    await RunCommandRuleAsync(config, found.Path!, arguments, cancellationToken);
                return result.Outcome == DetectionOutcome.NotFound && found.Refusal is not null
                    ? DetectionProbeResult.Refused(found.Refusal)
                    : result;

            case ElevatedCommandState.Absent:
                return DetectionProbeResult.NotFound("Command was not found.");

            case ElevatedCommandState.Present
                when string.IsNullOrEmpty(config.Arguments) ||
                    found.Text?.StartsWith(config.Arguments, StringComparison.OrdinalIgnoreCase) == true:
                return DetectionProbeResult.Found(
                    DetectionSource.Command,
                    (found.Text is null ? null : ReadCommandVersion(config.VersionRegex, found.Text))
                        ?? found.LeadingVersion);

            default:
                return DetectionProbeResult.Refused(found.Refusal!);
        }
    }

    private string? ReadCommandVersion(string? versionRegex, string text)
    {
        if (string.IsNullOrEmpty(versionRegex))
        {
            return null;
        }

        try
        {
            Match match = Regex.Match(text, versionRegex, RegexOptions.None, RegexTimeout);
            if (match.Success)
            {
                return match.Groups.Count > 1 ? match.Groups[1].Value : match.Value;
            }
        }
        catch (RegexMatchTimeoutException)
        {
            _logger.LogWarning("Version regex timed out during command detection - possible ReDoS pattern");
        }

        return null;
    }

    private async Task<DetectionProbeResult> RunCommandRuleAsync(
        DetectionConfiguration config,
        string executable,
        string arguments,
        CancellationToken cancellationToken)
    {
        ProcessStartInfo processStartInfo = CreateStartInfo(executable, arguments);
        DetectionProcessResult run = await _processRunner.RunAsync(processStartInfo, CommandTimeoutMs, cancellationToken);
        if (run.StartError != null)
        {
            // An elevated process starts only a program it has found and judged: it is there.
            if (CommandHost.IsElevated())
            {
                _logger.LogWarning($"Command detection: '{executable}' could not be started: {run.StartError}");
                return DetectionProbeResult.Error(run.StartError);
            }

            _logger.LogWarning($"Command detection: '{executable}' not found: {run.StartError}");
            return DetectionProbeResult.NotFound(run.StartError);
        }

        if (run.TimedOut)
        {
            // A command stopped by the time limit proves nothing either way.
            return DetectionProbeResult.Error("Command timed out.");
        }

        // Without an expected output pattern only a successful exit proves presence:
        // placeholders such as the Store python.exe stub print text and fail.
        if (string.IsNullOrEmpty(config.Arguments) && run.ExitCode != SuccessExitCode)
        {
            return DetectionProbeResult.NotFound($"Command exited with code {run.ExitCode}.");
        }

        string output = run.Output;
        string errorOutput = run.Error;
        string combinedOutput = output + "\n" + errorOutput;

        if (!string.IsNullOrEmpty(config.Arguments) &&
            !combinedOutput.Contains(config.Arguments, StringComparison.OrdinalIgnoreCase))
        {
            return DetectionProbeResult.NotFound();
        }

        string? version = null;

        if (!string.IsNullOrEmpty(config.VersionRegex))
        {
            string searchText = combinedOutput;
            if (!string.IsNullOrEmpty(config.Arguments))
            {
                string[] lines = combinedOutput.Split('\n');
                string? matchingLine = lines.FirstOrDefault(line =>
                    line.Contains(config.Arguments, StringComparison.OrdinalIgnoreCase));
                if (matchingLine != null)
                {
                    searchText = matchingLine;
                }
            }

            version = ReadCommandVersion(config.VersionRegex, searchText);
        }

        return DetectionProbeResult.Found(DetectionSource.Command, version);
    }

    /// <summary>
    /// Detects application via file existence.
    /// </summary>
    private DetectionProbeResult DetectFile(DetectionConfiguration config, PathValidationPolicy pathPolicy)
    {
        List<string> candidates = GetPathCandidates(config);
        if (candidates.Count == 0)
        {
            return DetectionProbeResult.InvalidInput("File path is required.");
        }

        return ProbeCandidates(candidates, path => DetectFilePath(path, pathPolicy));
    }

    private DetectionProbeResult DetectFilePath(string path, PathValidationPolicy pathPolicy)
    {
        try
        {
            string expandedPath = Environment.ExpandEnvironmentVariables(path);

            if (!IsValidExpandedPath(expandedPath, pathPolicy))
            {
                _logger.LogWarning($"Security: Invalid expanded path: {expandedPath}");
                return DetectionProbeResult.InvalidInput("Invalid expanded path.");
            }

            string? matchedPath = FindFile(expandedPath, _logger);
            if (matchedPath == null)
            {
                return DetectionProbeResult.NotFound();
            }

            return DetectionProbeResult.Found(DetectionSource.File, ReadFileVersion(matchedPath));
        }
        catch (Exception ex)
        {
            _logger.LogError("File detection failed", ex);
            return DetectionProbeResult.Error(ex.Message);
        }
    }

    /// <summary>
    /// Reads the version resource of a present file. A file without one, or one that cannot
    /// be opened (an app execution alias is an empty reparse point), has no version.
    /// </summary>
    private static string? ReadFileVersion(string path)
    {
        try
        {
            FileVersionInfo versionInfo = FileVersionInfo.GetVersionInfo(path);
            string? version = versionInfo.FileVersion ?? versionInfo.ProductVersion;
            // Some version resources are written "2, 2, 0, 0"
            return string.IsNullOrWhiteSpace(version)
                ? null
                : RegistryDetectionService.NormalizeVersion(version.Trim());
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException
            or Win32Exception or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>
    /// Returns the file designated by a validated path, expanding '*' and '?' one segment at
    /// a time below the literal root. Matches are visited in descending ordinal order
    /// (case-insensitive), so the first file found is stable.
    /// </summary>
    internal static string? FindFile(string path, ILoggingService logger)
    {
        if (path.IndexOfAny(WildcardCharacters) < 0)
        {
            return File.Exists(path) ? path : null;
        }

        string root = Path.GetPathRoot(path) ?? string.Empty;
        string[] segments = path[root.Length..].Split(
            [Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar],
            StringSplitOptions.RemoveEmptyEntries);

        int firstWildcard = Array.FindIndex(segments, segment => segment.IndexOfAny(WildcardCharacters) >= 0);
        if (firstWildcard < 0)
        {
            return null;
        }

        string literalRoot = Path.Join([root, .. segments[..firstWildcard]]);
        int remainingEntries = MaxWildcardEntriesExamined;
        string? match = FindBelow(literalRoot, segments[firstWildcard..], 0, ref remainingEntries);
        if (match == null && remainingEntries < 0)
        {
            logger.LogWarning($"File detection gave up on '{path}': too many entries to examine.");
        }

        return match;
    }

    private static string? FindBelow(string directory, string[] segments, int index, ref int remainingEntries)
    {
        string segment = segments[index];
        bool isFileSegment = index == segments.Length - 1;

        if (segment.IndexOfAny(WildcardCharacters) < 0)
        {
            string literal = Path.Join(directory, segment);
            if (isFileSegment)
            {
                return File.Exists(literal) ? literal : null;
            }

            DirectoryInfo literalDirectory = new DirectoryInfo(literal);
            return literalDirectory.Exists && !literalDirectory.Attributes.HasFlag(FileAttributes.ReparsePoint)
                ? FindBelow(literal, segments, index + 1, ref remainingEntries)
                : null;
        }

        DirectoryInfo parent = new DirectoryInfo(directory);
        if (!parent.Exists)
        {
            return null;
        }

        EnumerationOptions options = new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = true };
        IEnumerable<FileSystemInfo> entries = isFileSegment
            ? parent.EnumerateFiles("*", options)
            : parent.EnumerateDirectories("*", options);

        List<FileSystemInfo> matches = new List<FileSystemInfo>();
        foreach (FileSystemInfo entry in entries)
        {
            if (--remainingEntries < 0)
            {
                return null;
            }

            if (!FileSystemName.MatchesSimpleExpression(segment, entry.Name, ignoreCase: true))
            {
                continue;
            }

            // Reparse points are never traversed; a matched file is only tested for presence.
            if (isFileSegment || !entry.Attributes.HasFlag(FileAttributes.ReparsePoint))
            {
                matches.Add(entry);
            }
        }

        foreach (FileSystemInfo candidate in matches.OrderByDescending(entry => entry.Name, StringComparer.OrdinalIgnoreCase))
        {
            string? found = isFileSegment
                ? candidate.FullName
                : FindBelow(candidate.FullName, segments, index + 1, ref remainingEntries);
            if (found != null)
            {
                return found;
            }
        }

        return null;
    }

    /// <summary>
    /// Detects a Store application among the current user's AppX packages. As in the
    /// PowerShell engine, the package name only has to start with PackageName.
    /// </summary>
    private async Task<DetectionProbeResult> DetectStoreAppAsync(
        DetectionConfiguration config,
        CancellationToken cancellationToken)
    {
        string? packageName = config.PackageName;
        if (string.IsNullOrWhiteSpace(packageName))
        {
            return DetectionProbeResult.Unsupported("StoreApp detection requires a package name.");
        }

        IReadOnlyList<AppxPackageEntry> packages = await _appxPackageProvider.GetPackagesAsync(cancellationToken);

        // Names are compared whole, so that a sibling (Terminal Preview) does not count.
        // A rule asks for a prefix with one trailing wildcard.
        bool isPrefix = packageName.EndsWith(PackageNameWildcard);
        string name = isPrefix ? packageName[..^1] : packageName;
        if (name.Length == 0)
        {
            return DetectionProbeResult.Unsupported("StoreApp detection requires a package name.");
        }

        AppxPackageEntry? match = packages
            .Where(package => isPrefix
                ? package.Name.StartsWith(name, StringComparison.OrdinalIgnoreCase)
                : package.Name.Equals(name, StringComparison.OrdinalIgnoreCase))
            .OrderBy(package => package.Name, StringComparer.OrdinalIgnoreCase)
            .FirstOrDefault();

        return match == null
            ? DetectionProbeResult.NotFound()
            : DetectionProbeResult.Found(DetectionSource.AppX, match.Version);
    }

    /// <summary>
    /// Validates an expanded file path for security.
    /// Blocks paths with dangerous patterns that could result from malicious environment variables.
    /// </summary>
    private bool IsValidExpandedPath(string path, PathValidationPolicy policy)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;

        if (path.Contains('\0')) return false;
        if (path.Contains('%')) return false;

        if (path.Contains(".."))
        {
            _logger.LogWarning("Security: Path traversal blocked in pre-normalized path");
            return false;
        }

        // Parentheses are legal in Windows paths ("Program Files (x86)") and the path only
        // reaches file APIs, never a shell.
        char[] dangerousChars = new[] { ';', '&', '|', '`', '$', '<', '>', '"', '\'' };
        if (path.IndexOfAny(dangerousChars) >= 0) return false;

        if (!Path.IsPathRooted(path)) return false;

        // Wildcards are expanded below a literal root only.
        if ((Path.GetPathRoot(path) ?? string.Empty).IndexOfAny(WildcardCharacters) >= 0) return false;

        try
        {
            string normalizedPath = Path.GetFullPath(path);

            if (normalizedPath.Contains(".."))
            {
                _logger.LogWarning("Security: Path traversal blocked in normalized path");
                return false;
            }

            if (policy == PathValidationPolicy.Strict && !IsAllowedCatalogRoot(normalizedPath))
            {
                _logger.LogWarning($"Security: Path outside allowed roots blocked: {normalizedPath}");
                return false;
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Security: Path normalization failed: {ex.Message}");
            return false;
        }

        return true;
    }

    private static bool IsAllowedCatalogRoot(string normalizedPath)
    {
        string windowsPath = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        string systemDrive = windowsPath.Length >= 3 ? windowsPath.Substring(0, 3) : "C:\\";
        string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        string programFilesX86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

        string[] allowedRoots = new[] { programFiles, programFilesX86, localAppData, appData, userProfile, systemDrive };

        foreach (string root in allowedRoots)
        {
            if (!string.IsNullOrEmpty(root) && normalizedPath.StartsWith(Path.TrimEndingDirectorySeparator(root).TrimEnd('\\') + '\\', StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
    }

    /// <summary>
    /// Detects Windows feature.
    /// </summary>
    private async Task<DetectionProbeResult> DetectWindowsFeatureAsync(
        DetectionConfiguration config,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrEmpty(config.FeatureName))
        {
            return DetectionProbeResult.InvalidInput("Windows feature name is required.");
        }

        if (!ValidFeatureNamePattern.IsMatch(config.FeatureName))
        {
            _logger.LogWarning("Invalid Windows feature name rejected for security");
            return DetectionProbeResult.InvalidInput("Invalid Windows feature name.");
        }

        try
        {
            string command = $"(Get-WindowsOptionalFeature -Online -FeatureName '{config.FeatureName}').State";
            string encodedCommand = PowerShellHost.Encode(command);

            ProcessStartInfo processStartInfo = CreateStartInfo(
                PowerShellHost.WindowsPowerShellPath,
                $"-NoProfile -EncodedCommand {encodedCommand}");

            DetectionProcessResult run = await _processRunner.RunAsync(processStartInfo, CommandTimeoutMs, cancellationToken);
            if (run.StartError != null)
            {
                return DetectionProbeResult.NotFound();
            }

            if (run.TimedOut)
            {
                _logger.LogWarning("Windows feature detection timed out");
                return DetectionProbeResult.Error("Windows feature detection timed out.");
            }

            string output = run.Output;
            string error = run.Error;
            int exitCode = run.ExitCode;

            if (!string.IsNullOrEmpty(error))
            {
                _logger.LogWarning($"Windows feature detection stderr: {error}");
            }

            return ClassifyWindowsFeatureResult(exitCode, output, error);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            _logger.LogError("Windows feature detection failed", ex);
            return DetectionProbeResult.Error(ex.Message);
        }
    }

    private static ProcessStartInfo CreateStartInfo(string fileName, string arguments)
    {
        return new ProcessStartInfo
        {
            FileName = fileName,
            Arguments = arguments,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            UseShellExecute = false,
            CreateNoWindow = true
        };
    }

    internal static DetectionProbeResult ClassifyWindowsFeatureResult(
        int exitCode,
        string output,
        string error)
    {
        if (output.Trim().Equals("Enabled", StringComparison.OrdinalIgnoreCase))
        {
            return DetectionProbeResult.Found(DetectionSource.WindowsFeature, "enabled");
        }

        if (exitCode == 0)
        {
            return DetectionProbeResult.NotFound();
        }

        string trimmedError = error.Trim();
        if (IsWindowsFeatureElevationError(trimmedError))
        {
            return DetectionProbeResult.Error(WindowsFeatureElevationRequiredDetail);
        }

        if (!string.IsNullOrEmpty(trimmedError))
        {
            return DetectionProbeResult.Error(trimmedError);
        }

        return DetectionProbeResult.Error($"Windows feature detection failed with exit code {exitCode}.");
    }

    private static bool IsWindowsFeatureElevationError(string error)
    {
        return WindowsFeatureElevationErrorMarkers.Any(marker =>
            error.Contains(marker, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>
    /// Resolves common executable names to their full paths.
    /// This helps when the executable isn't in the GUI process's PATH.
    /// </summary>
    internal static string ResolveExecutablePath(string executable, Func<string, string?> readVariable)
    {
        if (Path.IsPathRooted(executable) && File.Exists(executable))
            return executable;

        string executableLower = executable.ToLowerInvariant();
        string? pathResolvedExecutable = ResolveExecutableFromPath(executable, readVariable);
        if (!string.IsNullOrEmpty(pathResolvedExecutable))
        {
            return pathResolvedExecutable;
        }

        foreach (string path in GetKnownExecutablePaths(executableLower, readVariable))
        {
            if (!string.IsNullOrEmpty(path) && File.Exists(path))
            {
                return path;
            }
        }

        return executable;
    }

    // Where a program is usually installed, searched after PATH.
    private static IReadOnlyList<string> GetKnownExecutablePaths(string executable, Func<string, string?> readVariable)
    {
        Dictionary<string, string[]> knownPaths = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase)
        {
            ["dotnet"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet", "dotnet.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "dotnet", "dotnet.exe")
            },
            ["java"] = new[]
            {
                readVariable("JAVA_HOME") is string javaHome && !string.IsNullOrEmpty(javaHome)
                    ? Path.Combine(javaHome, "bin", "java.exe")
                    : "",
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Java", "jdk-21", "bin", "java.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Eclipse Adoptium", "jdk-21", "bin", "java.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Microsoft", "jdk-21", "bin", "java.exe")
            },
            // javac proves the development kit; it is looked for in the same places as java.
            ["javac"] = new[]
            {
                readVariable("JAVA_HOME") is string jdkHome && !string.IsNullOrEmpty(jdkHome)
                    ? Path.Join(jdkHome, "bin", "javac.exe")
                    : "",
                Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Java", "jdk-21", "bin", "javac.exe"),
                Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Eclipse Adoptium", "jdk-21", "bin", "javac.exe"),
                Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Microsoft", "jdk-21", "bin", "javac.exe")
            },
            ["node"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "node.exe")
            },
            ["python"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Python", "Python312", "python.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Python", "Python311", "python.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Python312", "python.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Python311", "python.exe")
            },
            ["git"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "bin", "git.exe")
            },
            ["codex"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "codex.cmd"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "codex.ps1"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "codex.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "codex.exe")
            },
            ["claude"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "claude.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "claude.cmd"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "claude.ps1")
            },
            ["agy"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "agy.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "agy.exe")
            },
            ["ollama"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Ollama", "ollama.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Ollama", "ollama.exe")
            },
            ["aish"] = new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "aish.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "aish.exe")
            }
        };

        return knownPaths.TryGetValue(executable, out string[]? paths) ? paths : [];
    }

    private static string? ResolveExecutableFromPath(string executable, Func<string, string?> readVariable)
    {
        string? path = readVariable("PATH");
        if (string.IsNullOrWhiteSpace(path))
        {
            return null;
        }

        IReadOnlyList<string> extensions = GetExecutableExtensions(executable);
        foreach (string directory in path.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            foreach (string extension in extensions)
            {
                string candidate = Path.Combine(directory.Trim(), executable + extension);
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
        }

        return null;
    }

    private static IReadOnlyList<string> GetExecutableExtensions(string executable)
    {
        if (!string.IsNullOrEmpty(Path.GetExtension(executable)))
        {
            return [string.Empty];
        }

        string? pathExt = Environment.GetEnvironmentVariable("PATHEXT");
        if (string.IsNullOrWhiteSpace(pathExt))
        {
            return [".exe", ".cmd", ".bat", ".ps1", string.Empty];
        }

        return pathExt.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Append(string.Empty)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }
}

/// <summary>
/// Result of one detection process.
/// </summary>
internal sealed record DetectionProcessResult(
    int ExitCode,
    string Output,
    string Error,
    bool TimedOut = false,
    string? StartError = null);

/// <summary>
/// Launches the processes a detection rule needs.
/// </summary>
internal interface IDetectionProcessRunner
{
    Task<DetectionProcessResult> RunAsync(
        ProcessStartInfo startInfo,
        int timeoutMs,
        CancellationToken cancellationToken);
}

/// <summary>
/// Runs a detection process and kills its whole tree when it times out or is cancelled.
/// </summary>
internal sealed class DetectionProcessRunner : IDetectionProcessRunner
{
    public async Task<DetectionProcessResult> RunAsync(
        ProcessStartInfo startInfo,
        int timeoutMs,
        CancellationToken cancellationToken)
    {
        using Process process = new Process { StartInfo = startInfo };
        try
        {
            process.Start();
        }
        catch (Win32Exception ex)
        {
            return new DetectionProcessResult(0, string.Empty, string.Empty, StartError: ex.Message);
        }

        Task<string> outputTask = process.StandardOutput.ReadToEndAsync(cancellationToken);
        Task<string> errorTask = process.StandardError.ReadToEndAsync(cancellationToken);
        Task waitTask = process.WaitForExitAsync(cancellationToken);
        Task completedTask = await Task.WhenAny(waitTask, Task.Delay(timeoutMs, cancellationToken));
        if (completedTask != waitTask)
        {
            try
            {
                process.Kill(entireProcessTree: true);
            }
            catch (Exception ex) when (ex is InvalidOperationException or Win32Exception or AggregateException)
            {
                // The tree exited on its own, or a member of it cannot be terminated.
                Debug.WriteLine($"Detection process kill failed: {ex.Message}");
            }

            cancellationToken.ThrowIfCancellationRequested();
            return new DetectionProcessResult(0, string.Empty, string.Empty, TimedOut: true);
        }

        await waitTask;
        return new DetectionProcessResult(process.ExitCode, await outputTask, await errorTask);
    }
}

/// <summary>
/// Lists the current user's AppX packages and caches the answer. A failure is remembered
/// too, briefly, so that the rules of one scan do not each wait for the same timeout.
/// Windows PowerShell is asked, because the embedded PowerShell host does not carry the
/// Appx module.
/// </summary>
public sealed class AppxPackageProvider : IAppxPackageProvider
{
    private const int ListTimeoutMs = 60000;
    private const string ModulePathVariable = "PSModulePath";

    private const string ListScript =
        "$ProgressPreference = 'SilentlyContinue'; " +
        "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " +
        "Get-AppxPackage -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ " +
        "Name = $_.Name; Version = [string]$_.Version; Publisher = $_.Publisher; " +
        "InstallLocation = $_.InstallLocation } } | ConvertTo-Json -Compress";

    private static readonly TimeSpan CacheLifetime = TimeSpan.FromMinutes(5);

    // A scan starts by invalidating, so this only has to outlast the rest of one scan.
    private static readonly TimeSpan FailureLifetime = TimeSpan.FromMinutes(1);

    private readonly IDetectionProcessRunner _processRunner;
    private readonly SemaphoreSlim _refreshLock = new(1, 1);
    private volatile CachedPackages? _cache;
    private volatile CachedFailure? _failure;

    internal AppxPackageProvider(IDetectionProcessRunner processRunner)
    {
        _processRunner = processRunner;
    }

    /// <summary>
    /// Instance shared by the detection probe and the installed-package scan.
    /// </summary>
    public static AppxPackageProvider Shared { get; } = new AppxPackageProvider(new DetectionProcessRunner());

    /// <inheritdoc/>
    public void Invalidate()
    {
        _cache = null;
        _failure = null;
    }

    /// <inheritdoc/>
    public async Task<IReadOnlyList<AppxPackageEntry>> GetPackagesAsync(CancellationToken cancellationToken = default)
    {
        await _refreshLock.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            CachedPackages? cached = _cache;
            if (cached != null && DateTime.UtcNow - cached.ReadAt < CacheLifetime)
            {
                return cached.Packages;
            }

            CachedFailure? failure = _failure;
            if (failure != null && DateTime.UtcNow - failure.ReadAt < FailureLifetime)
            {
                throw new InvalidOperationException(failure.Message);
            }

            IReadOnlyList<AppxPackageEntry> packages;
            try
            {
                packages = await ReadPackagesAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                _failure = new CachedFailure(ex.Message, DateTime.UtcNow);
                throw;
            }

            _cache = new CachedPackages(packages, DateTime.UtcNow);
            return packages;
        }
        finally
        {
            _refreshLock.Release();
        }
    }

    private async Task<IReadOnlyList<AppxPackageEntry>> ReadPackagesAsync(CancellationToken cancellationToken)
    {
        ProcessStartInfo startInfo = new ProcessStartInfo
        {
            FileName = PowerShellHost.WindowsPowerShellPath,
            Arguments = "-NoProfile -NonInteractive -EncodedCommand " + PowerShellHost.Encode(ListScript),
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            UseShellExecute = false,
            CreateNoWindow = true
        };

        // A module path inherited from PowerShell 7 stops Windows PowerShell loading Appx.
        startInfo.Environment.Remove(ModulePathVariable);

        DetectionProcessResult run =
            await _processRunner.RunAsync(startInfo, ListTimeoutMs, cancellationToken).ConfigureAwait(false);
        if (run.StartError != null || run.TimedOut || run.ExitCode != 0)
        {
            throw new InvalidOperationException(
                $"AppX package listing failed: {run.StartError ?? (run.TimedOut ? "timed out" : run.Error.Trim())}");
        }

        return ParsePackages(run.Output);
    }

    internal static IReadOnlyList<AppxPackageEntry> ParsePackages(string json)
    {
        if (string.IsNullOrWhiteSpace(json))
        {
            return [];
        }

        using JsonDocument document = JsonDocument.Parse(json.Trim().TrimStart('\uFEFF'));

        // ConvertTo-Json writes a single package as an object rather than an array.
        IEnumerable<JsonElement> elements = document.RootElement.ValueKind == JsonValueKind.Array
            ? document.RootElement.EnumerateArray()
            : [document.RootElement];

        return elements
            .Select(element => new AppxPackageEntry(
                ReadString(element, "Name") ?? string.Empty,
                ReadString(element, "Version"),
                ReadString(element, "Publisher"),
                ReadString(element, "InstallLocation")))
            .Where(package => package.Name.Length > 0)
            .ToList();
    }

    private static string? ReadString(JsonElement element, string name)
    {
        return element.TryGetProperty(name, out JsonElement value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;
    }

    private sealed record CachedPackages(IReadOnlyList<AppxPackageEntry> Packages, DateTime ReadAt);

    private sealed record CachedFailure(string Message, DateTime ReadAt);
}
