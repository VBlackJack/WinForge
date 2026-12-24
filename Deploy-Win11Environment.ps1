<#
.SYNOPSIS
    WinForge - Main Deployment Script v3.7.2

.DESCRIPTION
    Orchestrates complete Windows 11 environment deployment with:
    - Environment detection (Sandbox/VM/Physical)
    - Prerequisites installation (auto-restart in PowerShell 7 if needed)
    - Profile-based application deployment (Sequential OR Parallel)
    - System configuration and Start menu, only with -ApplySystemConfig
    - Comprehensive logging and reporting

.PARAMETER ProfileName
    Name of the deployment profile (Base, Office, Gaming, Personnel, Enterprise, Diagnostic) or path to custom JSON

.PARAMETER TestMode
    Run in test mode without actual installation or system change. The changes
    -ApplySystemConfig would make are listed

.PARAMETER SkipPrerequisites
    Skip prerequisite installation phase

.PARAMETER ApplySystemConfig
    Apply the Windows settings of the profile, organize the Start menu and pin
    it (which rewrites the Default user's layout). Without this switch the
    deployment installs applications only. The changes are listed first; there
    is no rollback, the log records the previous DNS servers, service start
    types and firewall state

.PARAMETER SkipSystemConfig
    Apply no system change at all. Wins over -ApplySystemConfig and
    -ApplyStartupBlacklist

.PARAMETER ApplyStartupBlacklist
    Disable the startup entries listed in Config\startup-blacklist.json (off by
    default, independent of -ApplySystemConfig). Entries under HKLM Run and in
    the common Startup folder affect every account of the PC. Removed values,
    shortcuts and disabled tasks are recorded below
    %LOCALAPPDATA%\WinForge\Backups\Startup for a manual restore. Ignored with
    -SkipSystemConfig or -TestMode

.PARAMETER Force
    Force reinstallation of already installed applications

.PARAMETER Parallel
    Enable parallel installation (faster, 5 apps at a time)

.PARAMETER MaxParallelJobs
    Maximum number of parallel installations (default: 5)

.PARAMETER ValidateSources
    Validate installation sources before deployment (checks Winget, Chocolatey, DirectUrl availability)

.PARAMETER RepairSources
    Validate and attempt automatic repair of installation sources before deployment

.EXAMPLE
    .\Deploy-Win11Environment.ps1 -ProfileName "Gaming"

.EXAMPLE
    .\Deploy-Win11Environment.ps1 -ProfileName "Base" -ApplySystemConfig

.EXAMPLE
    .\Deploy-Win11Environment.ps1 -ProfileName "Personnel" -Parallel -Force

.EXAMPLE
    .\Deploy-Win11Environment.ps1 -ProfileName "Base" -Parallel -MaxParallelJobs 3

.NOTES
    Author: Julien Bombled
    Fixed: Auto-restart in PowerShell 7 after prerequisites installation
    Fixed: PowerShell 5.1 StrictMode compatibility
    Requires: Administrator privileges, PowerShell 5.1+
#>

#
# Copyright 2026 Julien Bombled
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ProfileName = 'Base',

    [Parameter()]
    [switch]$TestMode,

    [Parameter()]
    [switch]$SkipPrerequisites,

    [Parameter()]
    [switch]$SkipSystemConfig,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$Parallel,

    [Parameter()]
    [ValidateRange(1, 10)]
    [int]$MaxParallelJobs = 5,

    [Parameter()]
    [switch]$ValidateSources,

    [Parameter()]
    [switch]$RepairSources,

    [Parameter()]
    [switch]$ApplyStartupBlacklist,

    [Parameter()]
    [switch]$ApplySystemConfig
)

$formerModulePath = $env:PSModulePath
try { if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { $wfFiles = ''; try { $wfFiles = [string][Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion').GetValue('ProgramFilesDir', '', 'DoNotExpandEnvironmentNames') } catch { $wfFiles = '' }; if ($wfFiles -notmatch '^[A-Za-z]:\\[^%]*$') { $wfFiles = '' }; $wfOwn = [IO.Path]::Combine($PSHOME, 'Modules'); $env:PSModulePath = [string]::Join(';', [string[]]@(if ($PSVersionTable.PSVersion.Major -ge 6) { if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'PowerShell\Modules') }; $wfOwn; if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'WindowsPowerShell\Modules') }; [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\Modules') } else { if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'WindowsPowerShell\Modules') }; $wfOwn })) } } catch { $env:PSModulePath = "$PSHOME\Modules" }
# Stop-Deployment gives it back. No try around the script: one would let an error in a module end it.
# After an error that nothing catches, it is not given back.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# === SCRIPT INITIALIZATION ===

$script:ScriptRoot = $PSScriptRoot

# Import Localization module early for i18n support
$script:LocalizationModulePath = Join-Path $script:ScriptRoot 'Core\Localization.psm1'
if (Test-Path -Path $script:LocalizationModulePath) {
    Import-Module -Name $script:LocalizationModulePath -Force -ErrorAction SilentlyContinue
}
$script:InvokedViaCallOperator = $MyInvocation.InvocationName -ne $MyInvocation.MyCommand.Path
$script:StartTime = Get-Date
$script:DeploymentStats = @{
    TotalApplications = 0
    InstalledSuccessfully = 0
    AlreadyInstalled = 0
    Failed = 0
    Skipped = 0
    UpdateUnavailable = 0
    RestartRequired = 0
}
# Requested Windows changes that failed, by name
$script:SystemFailures = New-Object 'System.Collections.Generic.List[string]'

# Execution policy of the PowerShell 7 child process
$script:ChildExecutionPolicy = 'Bypass'
# Set while the deployment runs in the PowerShell 7 child, to restart only once
$script:RestartMarkerVariable = 'WINFORGE_PS7_RESTARTED'
$script:MinimumParallelMajorVersion = 7

# === LOGGING SETUP ===

$LogDirectory = Join-Path -Path (Join-Path -Path ([Environment]::GetFolderPath('LocalApplicationData')) -ChildPath 'WinForge') -ChildPath 'Logs'
if (-not (Test-Path -Path $LogDirectory)) {
    New-Item -Path $LogDirectory -ItemType Directory -Force | Out-Null
}

$LogTimestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$LogFile = Join-Path -Path $LogDirectory -ChildPath "deployment_$LogTimestamp.log"

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('Info', 'Success', 'Warning', 'Error', 'Verbose')]
        [string]$Level = 'Info'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $logMessage = "[$timestamp] [$Level] $Message"

    $logMessage | Out-File -FilePath $LogFile -Append -Encoding UTF8

    switch ($Level) {
        'Info'    { Write-Host $Message -ForegroundColor Cyan }
        'Success' { Write-Host $Message -ForegroundColor Green }
        'Warning' { Write-Host $Message -ForegroundColor Yellow }
        'Error'   { Write-Host $Message -ForegroundColor Red }
        'Verbose' { Write-Verbose $Message }
    }
}

function Get-CounterLevel {
    <#
    .SYNOPSIS
        Gives a counter of the summary its level only when it counts something.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [int]$Count,

        [Parameter(Mandatory)]
        [string]$Level
    )

    if ($Count -gt 0) { return $Level }
    return 'Info'
}

function Stop-Deployment {
    param(
        [Parameter(Mandatory)]
        [int]$ExitCode
    )

    $global:LASTEXITCODE = $ExitCode
    $env:PSModulePath = $formerModulePath
    if ($script:InvokedViaCallOperator) {
        return $ExitCode
    }

    exit $ExitCode
}

function Import-DeploymentModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter()]
        [switch]$Required
    )

    $modulePath = Join-Path -Path $script:ScriptRoot -ChildPath $RelativePath
    if (Test-Path -Path $modulePath) {
        Import-Module -Name $modulePath -Force -Global -WarningAction SilentlyContinue
        Write-Log -Message (Get-LocalizedString -Key 'launcher.module_loaded_specific' -Parameters @{ Name = $Name }) -Level 'Success'
        return $true
    }

    if ($Required) {
        throw (Get-LocalizedString -Key 'launcher.module_missing' -Parameters @{ Path = $modulePath })
    }

    return $false
}

function Invoke-OptionalModuleStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$ModuleName,

        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter(Mandatory)]
        [string]$MissingMessage,

        [Parameter(Mandatory)]
        [string]$ErrorMessage,

        [Parameter(Mandatory)]
        [scriptblock]$Action
    )

    Write-Log -Message $Title -Level 'Info'

    try {
        if (Import-DeploymentModule -Name $ModuleName -RelativePath $RelativePath) {
            & $Action
        } else {
            Write-Log -Message $MissingMessage -Level 'Warning'
            $script:SystemFailures.Add($ModuleName)
        }
    }
    catch {
        $script:SystemFailures.Add($ModuleName)
        Write-Log -Message "$ErrorMessage`: $($_.Exception.Message)" -Level 'Warning'
    }

    Write-Host ""
}

# === DEPLOYMENT HELPERS ===

function Get-ResultValue {
    <#
    .SYNOPSIS
        Reads an optional entry of a hashtable or property of an object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        $InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $InputObject) {
        return $null
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            return $InputObject[$Name]
        }
        return $null
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $null
}

function Add-DeploymentResult {
    <#
    .SYNOPSIS
        Counts one installation result and returns its outcome.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        $Result,

        [Parameter(Mandatory)]
        [hashtable]$Stats
    )

    if (Get-ResultValue -InputObject $Result -Name 'RestartRequired') {
        $Stats.RestartRequired++
    }

    $outcome = if (Get-ResultValue -InputObject $Result -Name 'Skipped') {
        'Skipped'
    } elseif (Get-ResultValue -InputObject $Result -Name 'UpdateUnavailable') {
        # Installed, but no package manager can update it: neither a failure nor an update
        'UpdateUnavailable'
    } elseif (Get-ResultValue -InputObject $Result -Name 'AlreadyInstalled') {
        'AlreadyInstalled'
    } elseif (Get-ResultValue -InputObject $Result -Name 'Success') {
        'InstalledSuccessfully'
    } else {
        'Failed'
    }

    $Stats[$outcome]++
    return $outcome
}

function Invoke-SequentialInstallation {
    <#
    .SYNOPSIS
        Installs the applications one by one. An application that throws is
        counted as failed and the next ones are still processed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Applications,

        [Parameter(Mandatory)]
        [hashtable]$Stats,

        [Parameter()]
        [switch]$Force
    )

    foreach ($app in @($Applications | Sort-Object -Property Priority)) {
        $appName = Get-ResultValue -InputObject $app -Name 'Name'

        try {
            Write-Log -Message "[$(Get-ResultValue -InputObject $app -Name 'Priority')] Processing: $appName ($(Get-ResultValue -InputObject $app -Name 'Category'))" -Level 'Info'

            # Check environment compatibility
            $restrictions = @(Get-ResultValue -InputObject $app -Name 'EnvironmentRestrictions' | Where-Object { $_ })
            if ($restrictions.Count -gt 0) {
                $currentEnv = Get-SystemEnvironmentType
                if ($restrictions -contains $currentEnv) {
                    Write-Log -Message "  [SKIP] $(Get-LocalizedString -Key 'install.skipping_environment' -Parameters @{ AppName = $appName; Environment = $currentEnv })" -Level 'Warning'
                    $Stats.Skipped++
                    Write-Host ""
                    continue
                }
            }

            # Attempt installation
            $installResult = @(Install-Application -Application $app -Force:$Force) | Select-Object -Last 1

            switch (Add-DeploymentResult -Result $installResult -Stats $Stats) {
                'UpdateUnavailable' {
                    Write-Log -Message "  [WARN] ${appName}: $(Get-ResultValue -InputObject $installResult -Name 'Message')" -Level 'Warning'
                }
                'AlreadyInstalled' {
                    Write-Log -Message "  [OK] $(Get-LocalizedString -Key 'install.already_installed' -Parameters @{ AppName = $appName })" -Level 'Success'
                }
                'InstalledSuccessfully' {
                    Write-Log -Message "  [OK] $(Get-LocalizedString -Key 'install.completed' -Parameters @{ AppName = $appName })" -Level 'Success'
                }
                'Failed' {
                    Write-Log -Message "  [FAIL] $(Get-LocalizedString -Key 'install.failed' -Parameters @{ AppName = $appName; Message = (Get-ResultValue -InputObject $installResult -Name 'Message') })" -Level 'Error'

                    if (Get-ResultValue -InputObject $app -Name 'Required') {
                        Write-Log -Message "  [WARN] $(Get-LocalizedString -Key 'profile.applications.required' -Parameters @{ Count = 1 })" -Level 'Warning'
                    }
                }
            }
        }
        catch {
            $Stats.Failed++
            Write-Log -Message "  [FAIL] $(Get-LocalizedString -Key 'install.failed' -Parameters @{ AppName = $appName; Message = $_.Exception.Message })" -Level 'Error'
        }

        Write-Host ""
    }
}

function Write-PrerequisiteOutcome {
    <#
    .SYNOPSIS
        Reports the end of the prerequisites workflow, naming the failed steps.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        $PrerequisiteResult
    )

    $failedSteps = @(Get-ResultValue -InputObject $PrerequisiteResult -Name 'FailedSteps' | Where-Object { $_ })
    if ($failedSteps.Count -gt 0) {
        Write-Log -Message (Get-LogString -Key 'deploy.prerequisites_incomplete' -Parameters @{ Steps = ($failedSteps -join ', ') } -DefaultValue 'Some prerequisite steps failed: {Steps}. The deployment continues.') -Level 'Warning'
        return
    }

    Write-Log -Message (Get-LocalizedString -Key 'prerequisites.workflow.completed') -Level 'Success'
}

function Get-PowerShell7RestartPath {
    <#
    .SYNOPSIS
        Returns the PowerShell 7 executable to restart into, or $null when the
        deployment must stay in the current host.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        $PrerequisiteResult,

        [Parameter(Mandatory)]
        [int]$HostMajorVersion,

        [Parameter(Mandatory)]
        [bool]$AlreadyRestarted
    )

    if ($AlreadyRestarted -or $HostMajorVersion -ge $script:MinimumParallelMajorVersion) {
        return $null
    }

    $powerShell7 = Get-ResultValue -InputObject $PrerequisiteResult -Name 'PowerShell7'
    $path = [string](Get-ResultValue -InputObject $powerShell7 -Name 'ExecutablePath')
    if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $path
    }
    return $null
}

function Get-PowerShell7RestartArgument {
    <#
    .SYNOPSIS
        Rebuilds the command line of this deployment from its bound parameters.
    .DESCRIPTION
        The child is non interactive when ProcessArgument, the command line of this process,
        says this one is: a task of SYSTEM must never wait for an answer.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$BoundParameters,

        [Parameter()]
        [string[]]$ProcessArgument = @()
    )

    '-NoProfile'
    # The first argument is the program; what follows -File or -Command belongs to the script
    foreach ($argument in @($ProcessArgument | Select-Object -Skip 1)) {
        if ($argument -notmatch '^[-/](?<name>[a-z]+)$') { continue }
        $name = $Matches['name']
        if ('file'.StartsWith($name, [System.StringComparison]::OrdinalIgnoreCase) -or
            'command'.StartsWith($name, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        # PowerShell accepts -noni and longer
        if ($name.Length -ge 4 -and 'noninteractive'.StartsWith($name, [System.StringComparison]::OrdinalIgnoreCase)) {
            '-NonInteractive'
            break
        }
    }
    '-ExecutionPolicy'
    $script:ChildExecutionPolicy
    '-File'
    $ScriptPath

    foreach ($name in $BoundParameters.Keys) {
        if ($name -eq 'SkipPrerequisites') {
            continue
        }

        $value = $BoundParameters[$name]
        if ($value -is [switch] -or $value -is [bool]) {
            if ([bool]$value) {
                "-$name"
            }
        } else {
            "-$name"
            [string]$value
        }
    }

    # The prerequisites have just been processed
    '-SkipPrerequisites'
}

function Write-SystemChangePlan {
    <#
    .SYNOPSIS
        Lists the Windows changes of -ApplySystemConfig without making any.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable]$Config,

        [Parameter()]
        [switch]$Preview
    )

    $titleKey = if ($Preview) { 'deploy.system_plan_preview_title' } else { 'deploy.system_plan_title' }
    Write-Log -Message (Get-LogString -Key $titleKey) -Level 'Warning'

    $lines = @(Get-SystemChangePlan -Config $Config)
    $lines += Get-LogString -Key 'deploy.system_plan_start_menu_organization'
    $lines += Get-LogString -Key 'deploy.system_plan_start_menu_pinning'
    foreach ($line in $lines) {
        Write-Log -Message "  $line" -Level 'Info'
    }

    $warning = Get-SystemConfigAccountWarning
    if ($warning) {
        Write-Log -Message $warning -Level 'Warning'
    }
}

function Start-ModuleLogging {
    <#
    .SYNOPSIS
        Sends the messages of the modules to the deployment log file, keeping
        what the file already holds.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # Initialize-Logging starts the file again with its header
    $written = @(if (Test-Path -LiteralPath $Path) { Get-Content -LiteralPath $Path -Encoding UTF8 })
    Initialize-Logging -LogPath $Path
    if ($written.Count -gt 0) {
        $written | Out-File -FilePath $Path -Append -Encoding UTF8
    }
}

function Invoke-PowerShell7Restart {
    <#
    .SYNOPSIS
        Runs the deployment in PowerShell 7 and returns only its exit code.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string[]]$ArgumentList
    )

    # Nested: the function stays whole for whoever loads it alone
    function ConvertTo-NativeArgument {
        param([string]$Argument)

        # An empty argument needs its quotes too, or the next one takes its place
        if ($Argument -and $Argument -notmatch '[\s"]') {
            return $Argument
        }

        # Backslashes count double in front of a quote, the closing one included
        $escaped = [regex]::Replace($Argument, '(\\*)"', '$1$1\"')
        $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
        return '"' + $escaped + '"'
    }

    # Locals, not script constants: the function stays whole for whoever loads it alone
    $consoleHostName = 'ConsoleHost'
    $waitStepMilliseconds = 200

    [Environment]::SetEnvironmentVariable($script:RestartMarkerVariable, '1')
    try {
        # Elsewhere, as in a background job, standard output may carry the protocol of the host
        if ($Host.Name -ne $consoleHostName) {
            & $Path @ArgumentList | Out-Host
            return $LASTEXITCODE
        }

        # No pipe: it would also wait for every program an installer leaves running
        $commandLine = @(foreach ($argument in $ArgumentList) { ConvertTo-NativeArgument -Argument $argument }) -join ' '
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new($Path, $commandLine)
        $startInfo.UseShellExecute = $false
        $startInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath

        $process = [System.Diagnostics.Process]::Start($startInfo)
        try {
            # In steps: PowerShell can only be stopped between two of them
            while (-not $process.WaitForExit($waitStepMilliseconds)) { }
            return $process.ExitCode
        } finally {
            if (-not $process.HasExited) {
                try {
                    $process.Kill()
                } catch {
                    # It ended on its own in the meantime
                    Write-Verbose $_.Exception.Message
                }
            }
            $process.Dispose()
        }
    } finally {
        [Environment]::SetEnvironmentVariable($script:RestartMarkerVariable, $null)
    }
}

# === ADMINISTRATOR CHECK ===

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    Write-Log -Message (Get-LocalizedString -Key 'core.admin_required') -Level 'Error'
    Write-Log -Message (Get-LocalizedString -Key 'core.admin_run_as') -Level 'Error'
    return (Stop-Deployment -ExitCode 1)
}

# === MODULE LOADING ===

# Load framework version dynamically
$versionPath = Join-Path $PSScriptRoot 'Config\version.json'
if (-not (Test-Path $versionPath)) {
    throw "Version file not found: $versionPath"
}

$versionData = Get-Content -Path $versionPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace([string]$versionData.Version)) {
    throw "Version property missing in $versionPath"
}

$frameworkVersion = [string]$versionData.Version

Write-Log -Message "=== $(Get-LocalizedString -Key 'setup.banner_title' -Parameters @{ Version = $frameworkVersion }) ===" -Level 'Info'
Write-Log -Message (Get-LocalizedString -Key 'setup.ps_version' -Parameters @{ Version = $PSVersionTable.PSVersion }) -Level 'Info'
Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.starting') -Level 'Info'

Write-Log -Message (Get-LocalizedString -Key 'launcher.log_file_path' -Parameters @{ Path = $LogFile }) -Level 'Info'
Write-Host ""

try {
    $requiredModules = @(
        @{ Name = 'Core'; Path = 'Core\Core.psm1' },
        @{ Name = 'EnvironmentDetection'; Path = 'Modules\EnvironmentDetection.psm1' },
        @{ Name = 'Prerequisites'; Path = 'Modules\Prerequisites.psm1' },
        @{ Name = 'ProfileManager'; Path = 'Modules\ProfileManager.psm1' },
        @{ Name = 'InstallationEngine'; Path = 'Modules\InstallationEngine.psm1' },
        @{ Name = 'SystemConfig'; Path = 'Modules\SystemConfig.psm1' }
    )

    foreach ($module in $requiredModules) {
        Import-DeploymentModule -Name $module.Name -RelativePath $module.Path -Required | Out-Null
    }
    Start-ModuleLogging -Path $LogFile

} catch {
    Write-Log -Message (Get-LocalizedString -Key 'launcher.load_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
    return (Stop-Deployment -ExitCode 1)
}

# FIXED: Use Write-Host for empty lines
Write-Host ""

# === ENVIRONMENT DETECTION ===

Write-Log -Message "=== Environment Detection ===" -Level 'Info'

try {
    $environmentReport = Get-EnvironmentReport

    if ($environmentReport) {
        Write-Log -Message "Environment Type: $($environmentReport.EnvironmentType)" -Level 'Info'
        Write-Log -Message "Computer Name: $($environmentReport.ComputerName)" -Level 'Info'
        Write-Log -Message "OS: $($environmentReport.OSVersion) (Build $($environmentReport.OSBuild))" -Level 'Info'
        Write-Log -Message "Manufacturer: $($environmentReport.Manufacturer)" -Level 'Info'
        Write-Log -Message "Model: $($environmentReport.Model)" -Level 'Info'
        Write-Log -Message "Total Memory: $($environmentReport.TotalMemoryGB) GB" -Level 'Info'
        Write-Log -Message "Is Virtual: $($environmentReport.IsVirtual)" -Level 'Info'

        $capabilities = $environmentReport.Capabilities

        Write-Host ""
        Write-Log -Message "Environment Capabilities:" -Level 'Info'
        Write-Log -Message "  - Can Install Drivers: $($capabilities.CanInstallDrivers)" -Level 'Info'
        Write-Log -Message "  - Can Install Virtualization: $($capabilities.CanInstallVirtualization)" -Level 'Info'
        Write-Log -Message "  - Is Persistent: $($capabilities.IsPersistent)" -Level 'Info'
        Write-Log -Message "  - Recommended Source: $($capabilities.RecommendedPackageSource)" -Level 'Info'
    } else {
        throw "Get-EnvironmentReport returned null"
    }

} catch {
    Write-Log -Message (Get-LocalizedString -Key 'launcher.env_detection_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Warning'
    Write-Log -Message (Get-LocalizedString -Key 'launcher.continuing_defaults') -Level 'Warning'

    # Create fallback environment report to prevent null reference errors
    $environmentReport = [PSCustomObject]@{
        EnvironmentType = 'Unknown'
        ComputerName = $env:COMPUTERNAME
        OSVersion = 'Unknown'
        OSBuild = 'Unknown'
        Manufacturer = 'Unknown'
        Model = 'Unknown'
        TotalMemoryGB = 0
        IsVirtual = $false
        Capabilities = @{
            CanInstallDrivers = $true
            CanInstallVirtualization = $true
            IsPersistent = $true
            RecommendedPackageSource = 'Winget'
        }
    }
}

Write-Host ""

# === PREREQUISITES INSTALLATION ===

$prereqResults = $null

if (-not $SkipPrerequisites) {
    Write-Log -Message "=== $(Get-LocalizedString -Key 'prerequisites.title') ===" -Level 'Info'

    if ($TestMode) {
        Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.test_mode') -Level 'Warning'
        $prereqResults = Test-Prerequisites
    } else {
        try {
            $prereqResults = Start-PrerequisitesInstallation -Force:$Force

            Write-Host ""
            Write-PrerequisiteOutcome -PrerequisiteResult (@($prereqResults) | Select-Object -Last 1)

        } catch {
            Write-Log -Message (Get-LocalizedString -Key 'prerequisites.workflow.failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
            Write-Log -Message (Get-LocalizedString -Key 'prerequisites.some_missing') -Level 'Warning'
            try {
                $prereqResults = Test-Prerequisites
            } catch {
                Write-Log -Message $_.Exception.Message -Level 'Verbose'
            }
        }

        # Continue in PowerShell 7 when it is installed and this host is older
        $restartPath = Get-PowerShell7RestartPath -PrerequisiteResult (@($prereqResults) | Select-Object -Last 1) `
            -HostMajorVersion $PSVersionTable.PSVersion.Major `
            -AlreadyRestarted ([bool][Environment]::GetEnvironmentVariable($script:RestartMarkerVariable))

        if ($restartPath) {
            Write-Log -Message (Get-LogString -Key 'deploy.restarting_ps7' -Parameters @{ Path = $restartPath } -DefaultValue 'Restarting the deployment in PowerShell 7: {Path}') -Level 'Warning'
            $restartArguments = @(Get-PowerShell7RestartArgument -ScriptPath $PSCommandPath -BoundParameters $PSBoundParameters -ProcessArgument ([Environment]::GetCommandLineArgs()))

            $childExitCode = $null
            try {
                $childExitCode = Invoke-PowerShell7Restart -Path $restartPath -ArgumentList $restartArguments
            } catch {
                Write-Log -Message (Get-LogString -Key 'deploy.restart_ps7_failed' -Parameters @{ Error = $_.Exception.GetBaseException().Message } -DefaultValue 'PowerShell 7 did not start, so the deployment goes on in Windows PowerShell: {Error}') -Level 'Warning'
            }

            if ($null -ne $childExitCode) {
                return (Stop-Deployment -ExitCode $childExitCode)
            }
        }
    }
} else {
    Write-Log -Message "=== $(Get-LocalizedString -Key 'prerequisites.checking') ===" -Level 'Info'
    Write-Log -Message (Get-LocalizedString -Key 'prerequisites.all_passed') -Level 'Warning'
    $prereqResults = Test-Prerequisites
}

# Validate the PowerShell version required by parallel mode
if ($Parallel -and $PSVersionTable.PSVersion.Major -lt 7) {
    Write-Log -Message (Get-LocalizedString -Key 'parallel.requires_ps7') -Level 'Warning'
    Write-Log -Message (Get-LocalizedString -Key 'parallel.current_version' -Parameters @{ Version = $PSVersionTable.PSVersion }) -Level 'Warning'
    Write-Log -Message (Get-LocalizedString -Key 'parallel.fallback_sequential') -Level 'Warning'
    $Parallel = $false
}

$modeText = if ($Parallel) {
    "$(Get-LocalizedString -Key 'gui.deploy.mode_name_parallel') (Max $MaxParallelJobs threads)"
} else {
    Get-LocalizedString -Key 'gui.deploy.mode_name_sequential'
}
Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.mode_label' -Parameters @{ Mode = $modeText }) -Level 'Info'
Write-Host ""

# === PROFILE LOADING ===

Write-Log -Message "=== $(Get-LocalizedString -Key 'profile.loading' -Parameters @{ Name = $ProfileName }) ===" -Level 'Info'

try {
    $profilesDirectory = Join-Path -Path $script:ScriptRoot -ChildPath 'Profiles'
    if ([System.IO.Path]::IsPathRooted($ProfileName)) {
        # A scheduled snapshot must resolve its parents beside the snapshot,
        # never against live repository profiles belonging to another identity.
        $profilesDirectory = Split-Path -Parent $ProfileName
    }
    $deploymentProfile = Get-DeploymentProfile -ProfileName $ProfileName -ProfilesDirectory $profilesDirectory

    Write-Log -Message (Get-LocalizedString -Key 'profile.loaded' -Parameters @{ Name = $deploymentProfile.Name; AppCount = $deploymentProfile.Applications.Count }) -Level 'Success'
    Write-Log -Message (Get-LocalizedString -Key 'gui.profiles.desc_label' -Parameters @{ Description = $deploymentProfile.Description }) -Level 'Info'

    # FIXED: Robust handling of InheritanceChain
    if ($deploymentProfile.InheritanceChain) {
        $chainCount = 0

        # Check if it's an array
        if ($deploymentProfile.InheritanceChain -is [array]) {
            $chainCount = $deploymentProfile.InheritanceChain.Count
        } elseif ($deploymentProfile.InheritanceChain -is [string]) {
            # Single string value
            $chainCount = 1
        } else {
            # Try to get Count property safely
            try {
                $chainCount = $deploymentProfile.InheritanceChain.Count
            } catch {
                $chainCount = 1
            }
        }

        if ($chainCount -gt 1) {
            $chainDisplay = if ($deploymentProfile.InheritanceChain -is [array]) {
                $deploymentProfile.InheritanceChain -join ' -> '
            } else {
                $deploymentProfile.InheritanceChain.ToString()
            }
            Write-Log -Message (Get-LocalizedString -Key 'profile.inheritance.inherits_from' -Parameters @{ Parent = $chainDisplay }) -Level 'Info'
        }
    }

    $applications = $deploymentProfile.Applications
    $systemConfig = $deploymentProfile.SystemConfig

    $script:DeploymentStats.TotalApplications = $applications.Count
    Write-Log -Message (Get-LocalizedString -Key 'profile.applications.total' -Parameters @{ Count = $applications.Count }) -Level 'Info'

} catch {
    Write-Log -Message (Get-LocalizedString -Key 'profile.load_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
    return (Stop-Deployment -ExitCode 1)
}

Write-Host ""

# === SOURCE VALIDATION (optional) ===

if ($ValidateSources -or $RepairSources) {
    $sourceHealthModule = Join-Path -Path $script:ScriptRoot -ChildPath 'Modules\SourceHealthCheck.psm1'
    if (Test-Path -Path $sourceHealthModule) {
        Import-Module -Name $sourceHealthModule -Force -Global
        Write-Log -Message (Get-LocalizedString -Key 'deploy.validating_sources') -Level 'Info'

        $healthResults = Test-SourceHealth -Applications $applications -CheckWinget -CheckChocolatey -CheckDirectUrl
        Get-SourceHealthReport -Results $healthResults

        if ($RepairSources) {
            Write-Log -Message (Get-LocalizedString -Key 'deploy.repairing_sources') -Level 'Info'
            $null = Repair-AppSources -HealthResults $healthResults
        }

        $criticalApps = @($healthResults | Where-Object { $_.HealthySourceCount -eq 0 -and $_.TotalSourceCount -gt 0 })
        if ($criticalApps.Count -gt 0) {
            Write-Log -Message (Get-LocalizedString -Key 'deploy.critical_no_sources' -Parameters @{ Count = $criticalApps.Count }) -Level 'Warning'
        }

        Write-Log -Message (Get-LocalizedString -Key 'deploy.validation_complete') -Level 'Info'
    } else {
        Write-Log -Message "SourceHealthCheck module not found - skipping source validation" -Level 'Warning'
    }
    Write-Host ""
}

# === APPLICATION INSTALLATION ===

Write-Log -Message "=== Application Installation ===" -Level 'Info'

if ($TestMode) {
    Write-Log -Message "TEST MODE: No applications will be installed" -Level 'Warning'
}

Write-Host ""

if (-not $TestMode) {
    # Parallel or sequential mode
    if ($Parallel) {
        Write-Log -Message (Get-LocalizedString -Key 'parallel.title') -Level 'Info'
        Write-Log -Message (Get-LocalizedString -Key 'parallel.max_threads' -Parameters @{ Count = $MaxParallelJobs }) -Level 'Success'
        Write-Host ""

        # Parallel installation
        $installResults = Install-ApplicationsParallel -Applications $applications -Force:$Force -MaxParallel $MaxParallelJobs

        # Process installation results. The workers have no log file: what they
        # say stays on the console, so each outcome is written to the log here.
        foreach ($result in @($installResults)) {
            $appName = Get-ResultValue -InputObject $result -Name 'ApplicationName'
            if (-not $appName) {
                $appName = Get-LocalizedString -Key 'common.unknown'
            }
            $message = Get-ResultValue -InputObject $result -Name 'Message'
            if (-not $message) {
                $message = Get-LocalizedString -Key 'common.unknown'
            }

            switch (Add-DeploymentResult -Result $result -Stats $script:DeploymentStats) {
                'Skipped' {
                    Write-Log -Message "  [SKIP] $(Get-LocalizedString -Key 'install.skipping_environment' -Parameters @{ AppName = $appName; Environment = (Get-SystemEnvironmentType) })" -Level 'Warning'
                }
                'UpdateUnavailable' {
                    Write-Log -Message "  [WARN] ${appName}: $message" -Level 'Warning'
                }
                'AlreadyInstalled' {
                    Write-Log -Message "  [OK] $(Get-LocalizedString -Key 'install.already_installed' -Parameters @{ AppName = $appName })" -Level 'Success'
                }
                'InstalledSuccessfully' {
                    Write-Log -Message "  [OK] $(Get-LocalizedString -Key 'install.completed' -Parameters @{ AppName = $appName })" -Level 'Success'
                }
                'Failed' {
                    Write-Log -Message "  [FAIL] $(Get-LocalizedString -Key 'install.failed' -Parameters @{ AppName = $appName; Message = $message })" -Level 'Error'

                    $app = $applications | Where-Object { (Get-ResultValue -InputObject $_ -Name 'Name') -eq $appName } | Select-Object -First 1
                    if (Get-ResultValue -InputObject $app -Name 'Required') {
                        Write-Log -Message "  [WARN] $(Get-LocalizedString -Key 'profile.applications.required' -Parameters @{ Count = 1 })" -Level 'Warning'
                    }
                }
            }
        }

    } else {
        Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.mode_sequential') -Level 'Info'
        Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.mode_parallel') -Level 'Warning'
        Write-Host ""

        # Sequential installation
        Invoke-SequentialInstallation -Applications @($applications) -Stats $script:DeploymentStats -Force:$Force
    }
} else {
    # Test mode - show the applications that would be installed
    $sortedApplications = $applications | Sort-Object -Property Priority
    foreach ($app in $sortedApplications) {
        $appSources = Get-ResultValue -InputObject $app -Name 'Sources'
        $sources = @()
        foreach ($sourceName in @('Winget', 'Chocolatey', 'Store')) {
            $sourceId = Get-ResultValue -InputObject $appSources -Name $sourceName
            if ($sourceId) {
                $label = if ($sourceName -eq 'Chocolatey') { 'Choco' } else { $sourceName }
                $sources += "${label}:$sourceId"
            }
        }

        Write-Log -Message "[$($app.Priority)] $($app.Name) - Would install from: $($sources -join ' | ')" -Level 'Info'
    }
}

# === SYSTEM CONFIGURATION ===

# -SkipSystemConfig covers every step that changes the system, not only the settings
$applySystemChanges = -not $TestMode -and -not $SkipSystemConfig

if ($SkipSystemConfig -and -not $TestMode) {
    Write-Log -Message (Get-LogString -Key 'deploy.system_changes_skip_switch') -Level 'Info'
}

$requestedConfig = @{}
if ($systemConfig) {
    foreach ($key in $systemConfig.Keys) {
        $requestedConfig[$key] = ConvertTo-Hashtable -InputObject $systemConfig[$key]
    }
}

if ($applySystemChanges -and -not $ApplySystemConfig) {
    Write-Log -Message (Get-LogString -Key 'deploy.system_changes_not_requested') -Level 'Info'
}

if (-not $SkipSystemConfig -and ($TestMode -or $ApplySystemConfig)) {
    Write-SystemChangePlan -Config $requestedConfig -Preview:$TestMode
}

if ($applySystemChanges) {
    if ($ApplySystemConfig) {
        Write-Log -Message "=== System Configuration ===" -Level 'Info'

        if ($requestedConfig.Count -gt 0) {
            try {
                # There is no rollback: record the current values before changing them
                foreach ($line in @(Get-SystemConfigPreviousState -Config $requestedConfig)) {
                    Write-Log -Message $line -Level 'Info'
                }

                Set-SystemConfiguration -Config $requestedConfig
            } catch {
                $script:SystemFailures.Add($_.Exception.Message)
                Write-Log -Message "System configuration failed: $($_.Exception.Message)" -Level 'Error'
            }
        } else {
            Write-Log -Message "No system configuration found in profile" -Level 'Info'
        }

        Write-Host ""
    }
}

# === START MENU ORGANIZATION ===

if ($applySystemChanges) {
    if ($ApplySystemConfig) {
        Invoke-OptionalModuleStep `
            -Title "=== Start Menu Organization ===" `
            -ModuleName 'StartMenuLayout' `
            -RelativePath 'Modules\StartMenuLayout.psm1' `
            -MissingMessage 'StartMenuLayout module not found, skipping organization' `
            -ErrorMessage 'Error during Start Menu organization' `
            -Action {
                Write-Log -Message "Organizing desktop shortcuts in Start Menu by category..." -Level 'Info'
                Invoke-StartMenuOrganization

                Write-Log -Message "Start Menu organization completed" -Level 'Success'
            }
    }
}

# === START MENU PINNING ===

if ($applySystemChanges) {
    if ($ApplySystemConfig) {
        Invoke-OptionalModuleStep `
            -Title "=== Start Menu Pinning (start2.bin method) ===" `
            -ModuleName 'StartMenuPinning' `
            -RelativePath 'Modules\StartMenuPinning.psm1' `
            -MissingMessage 'StartMenuPinning module not found, skipping pinning' `
            -ErrorMessage 'Error during Start Menu pinning' `
            -Action {
                Write-Log -Message "Capturing current Start Menu pinned items..." -Level 'Info'
                $pinningResult = Invoke-StartMenuPinning -BackupName "Deployment_$(Get-Date -Format 'yyyyMMdd_HHmmss')" -ApplyToCurrentUser

                if ($pinningResult) {
                    Write-Log -Message "Start Menu pinning deployed to Default profile" -Level 'Success'
                    Write-Log -Message "Layout also applied to current user account" -Level 'Success'
                    Write-Log -Message "New user accounts will inherit current pinned items" -Level 'Info'
                } else {
                    Write-Log -Message "Start Menu pinning deployment failed or was skipped" -Level 'Warning'
                    $script:SystemFailures.Add('StartMenuPinning')
                }
            }
    }
}

# === STARTUP APPLICATIONS MANAGEMENT ===

if ($applySystemChanges -and $ApplyStartupBlacklist) {
    Invoke-OptionalModuleStep `
        -Title "=== Startup Applications Management ===" `
        -ModuleName 'StartupManager' `
        -RelativePath 'Modules\StartupManager.psm1' `
        -MissingMessage 'StartupManager module not found, skipping startup management' `
        -ErrorMessage 'Error during startup management' `
        -Action {
            $startupResult = Invoke-StartupBlacklist
            if (-not $startupResult.Applied -or $startupResult.Failed -gt 0) {
                $script:SystemFailures.Add('StartupBlacklist')
            }

            if ($startupResult.Applied) {
                $level = if ($startupResult.Failed -gt 0) { 'Warning' } else { 'Success' }
                Write-Log -Message (Get-LogString -Key 'deploy.startup_blacklist_result' -Parameters @{ Disabled = $startupResult.Disabled; Failed = $startupResult.Failed } -DefaultValue 'Startup blacklist: {Disabled} entries disabled, {Failed} failed.') -Level $level
            } else {
                Write-Log -Message (Get-LogString -Key 'deploy.startup_blacklist_not_applied' -DefaultValue 'The startup blacklist could not be applied.') -Level 'Warning'
            }
        }
} elseif ($applySystemChanges) {
    Write-Log -Message (Get-LogString -Key 'deploy.startup_blacklist_not_requested' -DefaultValue 'Startup programs left unchanged (use -ApplyStartupBlacklist to apply the blacklist).') -Level 'Info'
}

# === DEPLOYMENT SUMMARY ===

$script:EndTime = Get-Date
$duration = $script:EndTime - $script:StartTime

Write-Log -Message "=== $(Get-LocalizedString -Key 'parallel.summary.title') ===" -Level 'Success'
Write-Log -Message "Profile: $ProfileName" -Level 'Info'
Write-Log -Message (Get-LocalizedString -Key 'system.info.environment' -Parameters @{ Type = $environmentReport.EnvironmentType }) -Level 'Info'
$summaryMode = if ($Parallel) { Get-LocalizedString -Key 'gui.deploy.mode_name_parallel' } else { Get-LocalizedString -Key 'gui.deploy.mode_name_sequential' }
Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.mode_label' -Parameters @{ Mode = $summaryMode }) -Level 'Info'
Write-Log -Message (Get-LocalizedString -Key 'parallel.summary.total_time' -Parameters @{ Time = $duration.ToString('hh\:mm\:ss') }) -Level 'Info'
Write-Host ""

if (-not $TestMode) {
    Write-Log -Message (Get-LocalizedString -Key 'parallel.summary.apps_processed' -Parameters @{ Count = $script:DeploymentStats.TotalApplications }) -Level 'Info'
    Write-Log -Message "  $(Get-LocalizedString -Key 'common.success'): $($script:DeploymentStats.InstalledSuccessfully)" -Level (Get-CounterLevel -Count $script:DeploymentStats.InstalledSuccessfully -Level 'Success')
    Write-Log -Message "  $(Get-LocalizedString -Key 'common.skipped'): $($script:DeploymentStats.AlreadyInstalled + $script:DeploymentStats.Skipped)" -Level 'Info'
    Write-Log -Message "  $(Get-LocalizedString -Key 'common.failed'): $($script:DeploymentStats.Failed)" -Level (Get-CounterLevel -Count $script:DeploymentStats.Failed -Level 'Error')
    if ($script:DeploymentStats.UpdateUnavailable -gt 0) {
        Write-Log -Message (Get-LogString -Key 'deploy.update_unavailable_count' -Parameters @{ Count = $script:DeploymentStats.UpdateUnavailable } -DefaultValue 'Installed, but cannot be updated: {Count}') -Level 'Warning'
    }
}

Write-Host ""
Write-Log -Message (Get-LocalizedString -Key 'launcher.log_file_path' -Parameters @{ Path = $LogFile }) -Level 'Info'

if ($script:SystemFailures.Count -gt 0) {
    Write-Log -Message (Get-LogString -Key 'deploy.system_changes_failed' -Parameters @{ Names = ($script:SystemFailures -join '; ') }) -Level 'Error'
}
if (Get-Command -Name Get-SystemConfigSkipped -ErrorAction SilentlyContinue) {
    $skippedSettings = @(Get-SystemConfigSkipped)
    if ($applySystemChanges -and $ApplySystemConfig -and $skippedSettings.Count -gt 0) {
        Write-Log -Message (Get-LogString -Key 'deploy.system_changes_skipped' -Parameters @{ Names = ($skippedSettings -join '; ') }) -Level 'Warning'
    }
}

# Determine overall deployment status and set exit code
if ($script:DeploymentStats.Failed -gt 0) {
    Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.completed_with_failures' -Parameters @{ Code = $script:DeploymentStats.Failed }) -Level 'Error'
    $exitCode = 1
} elseif ($script:SystemFailures.Count -gt 0) {
    $exitCode = 1
} elseif ($script:DeploymentStats.Skipped -gt 0) {
    Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.completed') -Level 'Warning'
    $exitCode = 0
} else {
    Write-Log -Message (Get-LocalizedString -Key 'gui.deploy.completed') -Level 'Success'
    $exitCode = 0
}

if ($script:DeploymentStats.RestartRequired -gt 0) {
    Write-Log -Message (Get-LogString -Key 'deploy.restart_required' -Parameters @{ Count = $script:DeploymentStats.RestartRequired } -DefaultValue 'Restart Windows to finish {Count} installation(s).') -Level 'Warning'
}

return (Stop-Deployment -ExitCode $exitCode)
