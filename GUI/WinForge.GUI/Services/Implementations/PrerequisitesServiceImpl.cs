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

using System.Security.Principal;
using System.Text.Json;
using Microsoft.Win32;
using WinForge.GUI.Helpers;
using WinForge.GUI.Localization;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// Implementation of IPrerequisitesService for managing system prerequisites.
/// </summary>
public class PrerequisitesServiceImpl : IPrerequisitesService
{
    /// <summary>Prefix of the script line that names the steps which failed.</summary>
    private const string FailedStepsMarker = "___FAILED_STEPS___:";

    private readonly IRepositoryPathService _pathService;
    private readonly IPowerShellExecutionService _executionService;
    private readonly IVersionService _versionService;
    private readonly ISystemInfoService _systemInfoService;
    private readonly IAppSettingsService _settingsService;
    private readonly IChocolateyProgramService _chocolatey;
    private readonly ILoggingService _logger;

    /// <summary>
    /// Initializes a new instance of the PrerequisitesServiceImpl.
    /// </summary>
    public PrerequisitesServiceImpl(
        IRepositoryPathService pathService,
        IPowerShellExecutionService executionService,
        IVersionService versionService,
        ISystemInfoService systemInfoService,
        IAppSettingsService settingsService,
        IChocolateyProgramService? chocolatey = null,
        ILoggerFactory? loggerFactory = null)
    {
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<PrerequisitesServiceImpl>();
        _chocolatey = chocolatey ?? new ChocolateyProgramService();
        _pathService = pathService ?? throw new ArgumentNullException(nameof(pathService));
        _executionService = executionService ?? throw new ArgumentNullException(nameof(executionService));
        _versionService = versionService ?? throw new ArgumentNullException(nameof(versionService));
        _systemInfoService = systemInfoService ?? throw new ArgumentNullException(nameof(systemInfoService));
        _settingsService = settingsService ?? throw new ArgumentNullException(nameof(settingsService));
    }

    /// <summary>Where PowerShell 7 is looked for.</summary>
    internal string ProgramFilesDirectory { get; init; } =
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);

    /// <summary>What the elevated judgement of dotnet and java reads. Tests replace single members.</summary>
    internal ChocolateyHost CommandHost { get; init; } = new();

    /// <inheritdoc/>
    public async Task<PrerequisitesStatus> CheckPrerequisitesAsync()
    {
        // Refresh environment variables to pick up any changes from installations
        RefreshEnvironmentVariables();

        // Asked after the refresh, so that a Chocolatey just installed is found on the new PATH.
        ChocolateyProgram chocolatey = await Task.Run(_chocolatey.Find);

        // The file the application would start, read without starting it
        string? powerShell7 = PowerShellHost.FindPowerShell7(ProgramFilesDirectory);
        string powerShell7Version = powerShell7 is null
            ? "Not installed"
            : PowerShellHost.ReadPowerShell7Version(powerShell7);

        // An elevated process runs dotnet and java only by the path of a program it has judged.
        // JAVA_HOME is not read: PATH alone is searched.
        (ElevatedCommand? dotnet, ElevatedCommand? java) = await Task.Run(() =>
        {
            if (!CommandHost.IsElevated()) return ((ElevatedCommand?)null, (ElevatedCommand?)null);

            ElevatedCommandResolver resolver = new(CommandHost, _logger);
            return (resolver.Resolve("dotnet"), resolver.Resolve("java"));
        });

        string script = @"
$result = @{}

# Check Winget
try {
    $ver = winget --version 2>$null
    $result.WingetInstalled = $null -ne $ver
    $result.WingetVersion = if ($ver) { $ver.Trim() } else { 'Not installed' }
} catch {
    Write-Warning ""Winget check failed: $($_.Exception.Message)""
    $result.WingetInstalled = $false
    $result.WingetVersion = 'Not installed'
}

" + BuildChocolateyStep(chocolatey.Path) + @"
" + BuildRuntimeStep("DotNet", "dotnet", dotnet, command => @"# Check .NET Core
try {
    $runtimes = " + command + @" --list-runtimes 2>$null
    $result.DotNetInstalled = $null -ne $runtimes -and $runtimes.Count -gt 0
    if ($result.DotNetInstalled) {
        $versions = @($runtimes | ForEach-Object { if ($_ -match 'Microsoft\.NETCore\.App (\d+\.\d+)') { $matches[1] } }) | Select-Object -Unique
        $result.DotNetVersion = ($versions -join ', ')
    } else {
        $result.DotNetVersion = 'Not installed'
    }
} catch {
    Write-Warning "".NET Core check failed: $($_.Exception.Message)""
    $result.DotNetInstalled = $false
    $result.DotNetVersion = 'Not installed'
}
") + @"
# Check .NET Framework
try {
    $fxKey = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue
    if ($fxKey -and $fxKey.Release) {
        $result.DotNetFrameworkInstalled = $true
        $releaseNum = $fxKey.Release
        $fxVersion = switch ($true) {
            ($releaseNum -ge 533320) { '4.8.1' }
            ($releaseNum -ge 528040) { '4.8' }
            ($releaseNum -ge 461808) { '4.7.2' }
            default { '4.x' }
        }
        $result.DotNetFrameworkVersion = $fxVersion
    } else {
        $result.DotNetFrameworkInstalled = $false
        $result.DotNetFrameworkVersion = 'Not installed'
    }
} catch {
    Write-Warning "".NET Framework check failed: $($_.Exception.Message)""
    $result.DotNetFrameworkInstalled = $false
    $result.DotNetFrameworkVersion = 'Not installed'
}

# Check Visual C++ Redistributable
try {
    $vcKeys = @(
        'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    )
    $vcInfo = $null
    foreach ($key in $vcKeys) {
        if (Test-Path $key) {
            $vcInfo = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
            if ($vcInfo) { break }
        }
    }
    if ($vcInfo -and $vcInfo.Version) {
        $result.VCRedistInstalled = $true
        $result.VCRedistVersion = ""2015-2022 ($($vcInfo.Version))""
    } else {
        $result.VCRedistInstalled = $false
        $result.VCRedistVersion = 'Not installed'
    }
} catch {
    Write-Warning ""Visual C++ Redistributable check failed: $($_.Exception.Message)""
    $result.VCRedistInstalled = $false
    $result.VCRedistVersion = 'Not installed'
}

" + BuildRuntimeStep("Java", "java", java, command => @"# Check Java
try {
    $javaVer = " + command + @" -version 2>&1 | Select-Object -First 1
    if ($LASTEXITCODE -eq 0 -and $javaVer) {
        $result.JavaInstalled = $true
        $result.JavaVersion = $javaVer.ToString().Trim()
    } else {
        $result.JavaInstalled = $false
        $result.JavaVersion = 'Not installed'
    }
} catch {
    Write-Warning ""Java check failed: $($_.Exception.Message)""
    $result.JavaInstalled = $false
    $result.JavaVersion = 'Not installed'
}
") + @"
$result | ConvertTo-Json -Compress
";

        try
        {
            string output = await _executionService.ExecutePowerShellScriptAsync(script);
            string[] lines = output.Split('\n', StringSplitOptions.RemoveEmptyEntries);

            foreach (string? line in lines.Reverse())
            {
                string trimmed = line.Trim();
                if (trimmed.StartsWith("{") && trimmed.EndsWith("}"))
                {
                    using JsonDocument doc = JsonDocument.Parse(trimmed);
                    JsonElement root = doc.RootElement;

                    (bool dotnetInstalled, string dotnetVersion) = ReadRuntime(
                        root, "DotNet", dotnet, dotnet?.LeadingVersion);
                    (bool javaInstalled, string javaVersion) = ReadRuntime(
                        root, "Java", java, java?.Text);

                    return new PrerequisitesStatus
                    {
                        PowerShell7Installed = powerShell7 is not null,
                        PowerShellVersion = powerShell7Version,
                        WingetInstalled = JsonHelper.GetJsonBool(root, "WingetInstalled"),
                        WingetVersion = JsonHelper.GetJsonString(root, "WingetVersion") ?? string.Empty,
                        // A refused program is there: it is installed, and not usable.
                        ChocolateyInstalled = chocolatey.Refusal != null || JsonHelper.GetJsonBool(root, "ChocolateyInstalled"),
                        ChocolateyVersion = chocolatey.Refusal != null
                            ? string.Empty
                            : JsonHelper.GetJsonString(root, "ChocolateyVersion") ?? string.Empty,
                        ChocolateyRefusal = chocolatey.Refusal,
                        DotNetInstalled = dotnetInstalled,
                        DotNetVersion = dotnetVersion,
                        DotNetFrameworkInstalled = JsonHelper.GetJsonBool(root, "DotNetFrameworkInstalled"),
                        DotNetFrameworkVersion = JsonHelper.GetJsonString(root, "DotNetFrameworkVersion") ?? string.Empty,
                        VCRedistInstalled = JsonHelper.GetJsonBool(root, "VCRedistInstalled"),
                        VCRedistVersion = JsonHelper.GetJsonString(root, "VCRedistVersion") ?? string.Empty,
                        JavaInstalled = javaInstalled,
                        JavaVersion = javaVersion
                    };
                }
            }
        }
        catch
        {
            // Reported below: an unread status is not a list of absent tools
        }

        return new PrerequisitesStatus { CheckFailed = true };
    }

    // Not elevated, the script runs the program by name; elevated, the judged one, or nothing.
    private static string BuildRuntimeStep(
        string resultName, string name, ElevatedCommand? judged, Func<string, string> step)
    {
        if (judged is null) return step(name);

        if (judged.State == ElevatedCommandState.Trusted)
        {
            return step($"& '{PowerShellValidation.EscapeSingleQuoted(judged.Path!)}'");
        }

        return $@"# {resultName} is not run
$result.{resultName}Installed = $false
$result.{resultName}Version = 'Not installed'
";
    }

    // A program that was not run, or passed over before one that answers no, is not an absent one.
    private static (bool Installed, string Version) ReadRuntime(
        JsonElement root, string resultName, ElevatedCommand? judged, string? readVersion)
    {
        bool installed = JsonHelper.GetJsonBool(root, resultName + "Installed");
        bool unproved = !installed && judged is not null &&
            (judged.State is ElevatedCommandState.Present or ElevatedCommandState.Undecided ||
                judged.Refusal is not null);
        return unproved
            ? (true, readVersion ?? string.Empty)
            : (installed, JsonHelper.GetJsonString(root, resultName + "Version") ?? string.Empty);
    }

    // The script never looks for Chocolatey itself: it runs the judged program, or nothing.
    private static string BuildChocolateyStep(string? program)
    {
        if (program is null)
        {
            return @"
# Chocolatey is absent or refused: nothing is run
$result.ChocolateyInstalled = $false
$result.ChocolateyVersion = 'Not installed'
";
        }

        return $@"
# Check Chocolatey
try {{
    $ver = & '{PowerShellValidation.EscapeSingleQuoted(program)}' --version 2>$null
    $result.ChocolateyInstalled = $null -ne $ver
    $result.ChocolateyVersion = if ($ver) {{ $ver.Trim() }} else {{ 'Not installed' }}
}} catch {{
    Write-Warning ""Chocolatey check failed: $($_.Exception.Message)""
    $result.ChocolateyInstalled = $false
    $result.ChocolateyVersion = 'Not installed'
}}
";
    }

    /// <inheritdoc/>
    public async Task<bool> InstallPrerequisitesAsync(
        Action<string>? progressCallback = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();

        string prerequisitesModule = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Modules", "Prerequisites.psm1"));
        string corePath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "Core.psm1"));
        string localizationPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "Localization.psm1"));
        string moduleLoaderPath = PowerShellValidation.EscapeSingleQuoted(_pathService.GetPathForPowerShell("Core", "ModuleLoader.psm1"));
        string powerShellLocale = ResolvePowerShellLocaleCode(GetConfiguredLanguageCode());

        progressCallback?.Invoke(Loc.Prerequisites_Starting);

        try
        {
            progressCallback?.Invoke(Loc.Prerequisites_LoadingModules);

            string script = $@"
$ErrorActionPreference = 'Continue'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8NoBom
[Console]::InputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

try {{
    # Load core modules explicitly to ensure all dependencies are available
    Import-Module '{moduleLoaderPath}' -Force -ErrorAction SilentlyContinue
    Import-Module '{corePath}' -Force -ErrorAction SilentlyContinue
    Import-Module '{localizationPath}' -Force -ErrorAction SilentlyContinue
    Initialize-Localization -Locale '{powerShellLocale}'
    Import-Module '{prerequisitesModule}' -Force -ErrorAction Stop

    # Install the tools; the runtimes are chosen one by one on the page
    $result = Start-PrerequisitesInstallation -ToolsOnly

    # A failing step does not throw: the summary lists it
    $summary = @($result) | Where-Object {{ $_ -is [System.Collections.IDictionary] }} | Select-Object -Last 1
    if ($summary -and @($summary['FailedSteps']).Count -gt 0) {{
        Write-Output ""{FailedStepsMarker} $(@($summary['FailedSteps']) -join ', ')""
    }}

    # Output success marker
    Write-Output '___SUCCESS___'
}} catch {{
    $failureText = $_.Exception.Message
    if ({PowerShellExecutionPolicy.BlockedCondition}) {{ $failureText = '{PowerShellExecutionPolicy.BlockedMarker}' }}
    Write-Output ""___ERROR___: $failureText""
}}
";

            progressCallback?.Invoke(Loc.Prerequisites_Installing);

            string failedSteps = string.Empty;
            void ForwardOutput(string line)
            {
                if (line.StartsWith(FailedStepsMarker, StringComparison.Ordinal))
                {
                    failedSteps = line.Substring(FailedStepsMarker.Length).Trim();
                    return;
                }

                progressCallback?.Invoke(line);
            }

            (bool Success, string ErrorMessage) result = await _executionService.ExecutePowerShellWithStreamingAsync(script, ForwardOutput, cancellationToken);

            if (result.Success && failedSteps.Length > 0)
            {
                // The other steps ran, so their changes still apply.
                RefreshEnvironmentVariables();
                progressCallback?.Invoke(string.Format(Loc.Prerequisites_StepsFailed, failedSteps));
                return false;
            }

            if (result.Success)
            {
                // Refresh environment variables in current process
                RefreshEnvironmentVariables();
                progressCallback?.Invoke(Loc.Prerequisites_Complete);
                return true;
            }
            else
            {
                progressCallback?.Invoke(string.Format(Loc.Common_ErrorWithMessage, result.ErrorMessage));
                return false;
            }
        }
        catch (Exception ex)
        {
            progressCallback?.Invoke(string.Format(Loc.Common_ExceptionWithMessage, ex.Message));
            return false;
        }
    }

    /// <inheritdoc/>
    public async Task<bool> InstallPrerequisiteAsync(
        string prerequisiteName,
        Action<string>? progressCallback = null,
        CancellationToken cancellationToken = default)
    {
        // Validate prerequisite name
        HashSet<string> validPrerequisites = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "PowerShell7",
            "Chocolatey",
            "Winget",
            "DotNet",
            "DotNetFramework",
            "VCRedist",
            "Java"
        };

        if (!validPrerequisites.Contains(prerequisiteName))
        {
            throw new ArgumentException($"Unknown prerequisite: {prerequisiteName}", nameof(prerequisiteName));
        }

        progressCallback?.Invoke(string.Format(Loc.Common_InstallingItem, prerequisiteName));

        // For now, delegate to full prerequisites installation
        bool result = await InstallPrerequisitesAsync(progressCallback, cancellationToken);
        return result;
    }

    /// <inheritdoc/>
    public Task<SystemInfoModel> GetSystemInfoAsync()
    {
        return _systemInfoService.GetSystemInfoAsync();
    }

    /// <inheritdoc/>
    public Task<string> GetWinForgeVersionAsync()
    {
        return _versionService.GetWinForgeVersionAsync();
    }

    /// <inheritdoc/>
    public async Task<bool> IsPowerShell7AvailableAsync()
    {
        PrerequisitesStatus prereqs = await CheckPrerequisitesAsync();
        return prereqs.PowerShell7Installed;
    }

    /// <inheritdoc/>
    public bool IsRunningAsAdministrator()
    {
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        using WindowsIdentity identity = WindowsIdentity.GetCurrent();
        WindowsPrincipal principal = new WindowsPrincipal(identity);
        return principal.IsInRole(WindowsBuiltInRole.Administrator);
    }

    internal static string ResolvePowerShellLocaleCode(string? languageCode)
        => SupportedLocales.Resolve(languageCode);

    private string GetConfiguredLanguageCode()
    {
        try
        {
            return _settingsService.LoadSettings().LanguageCode;
        }
        catch
        {
            return SupportedLocales.Default;
        }
    }

    /// <summary>
    /// Chooses between the machine and the user value of an environment variable. The user value
    /// wins, except for ChocolateyInstall: a user must not choose what an elevated process runs.
    /// </summary>
    internal static string? SelectEnvironmentValue(string name, string? machineValue, string? userValue)
        => name == "ChocolateyInstall" ? machineValue : userValue ?? machineValue;

    /// <summary>
    /// Gives a variable of this process the value read from the registry. ChocolateyInstall is
    /// removed without a machine value: the one this process inherited may be the user's.
    /// </summary>
    internal static void ApplyEnvironmentValue(string name, string? machineValue, string? userValue)
    {
        string? value = SelectEnvironmentValue(name, machineValue, userValue);
        if (!string.IsNullOrEmpty(value))
        {
            Environment.SetEnvironmentVariable(name, value, EnvironmentVariableTarget.Process);
        }
        else if (name == "ChocolateyInstall")
        {
            Environment.SetEnvironmentVariable(name, null, EnvironmentVariableTarget.Process);
        }
    }

    /// <summary>
    /// Refreshes environment variables in the current process from the registry.
    /// This is needed after installing software that modifies PATH.
    /// </summary>
    private static void RefreshEnvironmentVariables()
    {
        try
        {
            using RegistryKey? machineKey = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(
                @"SYSTEM\CurrentControlSet\Control\Session Manager\Environment");
            using RegistryKey? userKey = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Environment");

            string machinePath = machineKey?.GetValue("Path", "", Microsoft.Win32.RegistryValueOptions.DoNotExpandEnvironmentNames) as string ?? "";
            string userPath = userKey?.GetValue("Path", "", Microsoft.Win32.RegistryValueOptions.DoNotExpandEnvironmentNames) as string ?? "";

            string combinedPath = $"{machinePath};{userPath}";
            combinedPath = Environment.ExpandEnvironmentVariables(combinedPath);
            while (combinedPath.Contains(";;"))
            {
                combinedPath = combinedPath.Replace(";;", ";");
            }

            Environment.SetEnvironmentVariable("Path", combinedPath, EnvironmentVariableTarget.Process);

            string[] commonVars = new[] { "JAVA_HOME", "ChocolateyInstall", "DOTNET_ROOT" };
            foreach (string? varName in commonVars)
            {
                string? machineValue = machineKey?.GetValue(varName) as string;
                string? userValue = userKey?.GetValue(varName) as string;
                ApplyEnvironmentValue(varName, machineValue, userValue);
            }
        }
        catch
        {
            // Environment refresh is non-critical
        }
    }
}
