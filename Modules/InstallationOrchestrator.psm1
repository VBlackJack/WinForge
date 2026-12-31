<#
.SYNOPSIS
    WinForge - Installation Orchestrator v3.7.2

.DESCRIPTION
    High-level orchestration logic for application installation.

    This module coordinates installation across multiple sources:
    - Sequential installation with fallback (Winget -> Chocolatey -> Store -> DirectDownload);
      a session of SYSTEM uses Chocolatey -> DirectDownload -> Winget -> Store
    - Parallel installation for PowerShell 7+
    - Rollback execution (state tracking delegated to StateManager.psm1)
    - Environment restriction checking

    Works in conjunction with:
    - ApplicationDetection.psm1: Detection and verification functions
    - InstallationMethods.psm1: Individual installation method implementations

.NOTES
    Author: Julien Bombled
    v3.7.2

    Changelog v3.2.2:
    - ARCHITECTURE: Extracted from InstallationEngine.psm1 for improved maintainability
    - ARCHITECTURE: Contains only orchestration logic (Install-Application, Install-ApplicationsParallel)
    - ARCHITECTURE: State management (rollback, deployment resume) centralized here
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

Set-StrictMode -Version Latest

# === MODULE INITIALIZATION ===
$script:ModuleRoot = Split-Path -Parent $PSCommandPath
$script:RepositoryRoot = Split-Path $script:ModuleRoot -Parent

# Resolve feature flags in this module's scope, including direct imports.
Import-Module (Join-Path $script:RepositoryRoot 'Core\FeatureFlags.psm1') -ErrorAction Stop

# Import required modules
$script:CoreModulePath = Join-Path $script:RepositoryRoot 'Core\Core.psm1'
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
$script:EnvironmentDetectionPath = Join-Path $script:ModuleRoot 'EnvironmentDetection.psm1'

if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Invoke-NativeCommandUtf8 -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:CoreModulePath) {
        Import-Module -Name $script:CoreModulePath -Force
    }
}

if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        Import-Module -Name $script:LocalizationModulePath -Force
    }
}

if (-not (Get-Command -Name Test-IsWindowsSandbox -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:EnvironmentDetectionPath) {
        Import-Module -Name $script:EnvironmentDetectionPath -Force
    }
}

# Import sibling modules
$script:ApplicationDetectionPath = Join-Path $script:ModuleRoot 'ApplicationDetection.psm1'
if (-not (Get-Command -Name Test-ApplicationInstalled -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:ApplicationDetectionPath) {
        Import-Module -Name $script:ApplicationDetectionPath -Force
    }
}

# An upgrade also asks who holds a Chocolatey package: a manifest may export the first only
if (-not (Get-Command -Name Test-ChocolateyPackageInstalled -ErrorAction SilentlyContinue) -and
    (Test-Path -Path $script:ApplicationDetectionPath)) {
    Import-Module -Name $script:ApplicationDetectionPath -ErrorAction Stop
}

$script:InstallationMethodsPath = Join-Path $script:ModuleRoot 'InstallationMethods.psm1'
if (-not (Get-Command -Name Install-ViaWinget -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Test-ValidDownloadUrl -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Test-InstallerSignature -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Get-LastInstallOutcome -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:InstallationMethodsPath) {
        Import-Module -Name $script:InstallationMethodsPath -Force
    }
}

# DownloadValidation provides the shared direct-download validation leaves used by
# the sequential and parallel paths here (nested imports do not re-export).
$script:DownloadValidationPath = Join-Path $script:ModuleRoot 'DownloadValidation.psm1'
if (-not (Get-Command -Name Test-DirectDownloadChecksumGate -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DownloadValidationPath) {
        Import-Module -Name $script:DownloadValidationPath -Force
    }
}

$script:WingetCachePath = Join-Path $script:ModuleRoot 'WingetCache.psm1'
if (-not (Get-Command -Name Get-CachedWingetList -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:WingetCachePath) {
        Import-Module -Name $script:WingetCachePath -Force
    }
}

# Only a judged choco is run
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1') -ErrorAction Stop
# Only a judged winget is run by SYSTEM
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\PackagedProgramTrust.psm1') -ErrorAction Stop

# Order for an installation for all accounts: what a schedule installed before winget was
# reachable keeps being installed the same way, and Microsoft does not support winget as SYSTEM
$script:MachineScopeMethodOrder = @('Chocolatey', 'DirectDownload', 'Winget', 'Store')

# === TIMEOUT CONFIGURATION ===
# Import TimeoutSettings and StateManager modules for centralized configuration
$script:TimeoutSettingsPath = Join-Path $script:RepositoryRoot 'Core\TimeoutSettings.psm1'
$script:StateManagerPath = Join-Path $script:ModuleRoot 'StateManager.psm1'
$script:DefaultMaxParallelJobs = 5
$script:DefaultParallelTimeoutMs = 600000
$script:DefaultJobCheckIntervalSeconds = 2

$script:DirectoryConstantsPath = Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'
if (-not (Get-Command -Name Get-ExitCodes -ErrorAction SilentlyContinue)) {
    Import-Module -Name $script:DirectoryConstantsPath -Force
}
$script:WingetCodes = Get-ExitCodes -Manager 'Winget'
$script:GeneralCodes = Get-ExitCodes -Manager 'General'
# Below this many seconds left, no further source is started.
$script:MinimumSourceSeconds = 60
$script:ChocolateyUpgradeBusyCodes = @($script:GeneralCodes.InstallInProgress)
$script:WingetUpgradeBusyCodes = @($script:WingetCodes.InstallInProgress, $script:GeneralCodes.InstallInProgress)
$script:ChocolateyUpgradeSuccessRestartCodes = @($script:GeneralCodes.RebootRequired, $script:GeneralCodes.RebootInitiated)
$script:WingetUpgradeRestartCodes = @($script:WingetCodes.RebootRequiredToFinish, $script:WingetCodes.RebootInitiated) + $script:ChocolateyUpgradeSuccessRestartCodes
$script:WingetUpToDateCodes = @($script:WingetCodes.UpdateNotApplicable, $script:WingetCodes.UpgradeVersionNotNewer)
$script:DirectDownloadTimeoutSeconds = 600

# Parallel installation defaults
$script:ParallelInstallMaxRetries = 3
$script:ParallelLogRetentionDays = 7
$script:ParallelLogSubPath = 'Logs\Parallel'
# Longest a parallel worker waits for the others to open before it goes on alone.
$script:ParallelWorkerOpenTimeoutMs = 30000

if (Test-Path -Path $script:TimeoutSettingsPath) {
    Import-Module -Name $script:TimeoutSettingsPath -Force -ErrorAction SilentlyContinue
}

$script:DefaultInstallTimeoutSeconds = 1800
if (Get-Command -Name Get-TimeoutSetting -ErrorAction SilentlyContinue) {
    $configuredInstallTimeout = Get-TimeoutSetting -Name 'DefaultInstallTimeoutSeconds'
    if ($null -ne $configuredInstallTimeout) { $script:DefaultInstallTimeoutSeconds = [int]$configuredInstallTimeout }
}

if (Test-Path -Path $script:StateManagerPath) {
    Import-Module -Name $script:StateManagerPath -Force -ErrorAction SilentlyContinue
}

# Helper functions to get configured timeouts (with fallbacks)
function script:Get-ConfiguredMaxParallelJobs {
    if (Get-Command -Name Get-MaxParallelJobs -ErrorAction SilentlyContinue) {
        return Get-MaxParallelJobs
    }
    return $script:DefaultMaxParallelJobs
}

function script:Get-ConfiguredParallelTimeout {
    if (Get-Command -Name Get-ParallelTimeout -ErrorAction SilentlyContinue) {
        return Get-ParallelTimeout
    }
    return $script:DefaultParallelTimeoutMs
}

function script:Get-ConfiguredJobCheckInterval {
    $config = $null
    if (Get-Command -Name Get-TimeoutSettings -ErrorAction SilentlyContinue) {
        $config = Get-TimeoutSettings
    }
    if ($config -and $config.Parallel.JobCheckIntervalSeconds) {
        return $config.Parallel.JobCheckIntervalSeconds
    }
    return $script:DefaultJobCheckIntervalSeconds
}

# === STATE MANAGEMENT ===
# Rollback and deployment state functions are provided by StateManager.psm1
# (imported above at line 104-106). Only orchestration-specific functions
# that add UI/coordination logic beyond pure state management are defined here.

function Test-KeptRollbackRecord {
    # A catalogue that cannot be loaded must not stop a rollback: nothing is kept then
    param([string]$Name, [string]$Method, [string]$Identifier)
    try {
        if (-not (Get-Command -Name Test-SharedRuntimeApplication -ErrorAction SilentlyContinue)) {
            Import-Module -Name (Join-Path $script:ModuleRoot 'ApplicationDatabase.psm1') -ErrorAction Stop
        }
        return Test-SharedRuntimeApplication -Name $Name -Method $Method -Identifier $Identifier
    } catch {
        Write-Verbose (Get-LogString -Key 'database.load.failed' -Parameters @{ Error = $_.Exception.Message })
        return $false
    }
}

function Invoke-Rollback {
    <#
    .SYNOPSIS
        Rolls back installed applications from the current session.
    .DESCRIPTION
        Uninstalls applications that were installed during the current deployment session.
        Supports Winget and Chocolatey uninstallation methods.
        Delegates state tracking to StateManager.psm1.
    .PARAMETER Force
        Skip confirmation prompts.
    .OUTPUTS
        [hashtable] with Success, and RolledBack, Failed and Kept arrays. Kept lists the
        shared runtimes, which are not uninstalled and do not count as failed.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [switch]$Force
    )

    $result = @{
        Success = $true
        RolledBack = @()
        Failed = @()
        Kept = @()
    }

    $rollbackState = Get-RollbackState
    if ($rollbackState.InstalledApps.Count -eq 0) {
        Write-Status -Message (Get-LogString -Key 'rollback.no_apps') -Level 'Info'
        return $result
    }

    Write-Status -Message (Get-LogString -Key 'rollback.rolling_back' -Parameters @{ Count = $rollbackState.InstalledApps.Count }) -Level 'Info'

    foreach ($app in $rollbackState.InstalledApps) {
        $uninstalled = $false

        try {
            # Decided now, so that a record of an earlier version is protected too
            if (Test-KeptRollbackRecord -Name $app.AppName -Method $app.Method -Identifier $app.Identifier) {
                Write-Status -Message (Get-LogString -Key 'rollback.kept_runtime' -Parameters @{ AppName = $app.AppName }) -Level 'Info'
                # Its record goes too: a later summary must not list it as still to roll back
                Remove-RollbackEntry -Entry $app
                $result.Kept += $app.AppName
                continue
            }

            switch ($app.Method) {
                'Winget' {
                    if ($app.Identifier) {
                        $winget = Get-RunnableWinGet
                        # Caught below, as for Chocolatey
                        if ($winget.Refusal) { throw [System.UnauthorizedAccessException]::new($winget.Refusal) }
                        if ($winget.Program) {
                            $wingetArgs = @('uninstall', '--id', $app.Identifier, '--silent', '--accept-source-agreements') + $winget.ScopeArguments
                            $process = Invoke-NativeCommandUtf8 -FilePath $winget.Program -ArgumentList $wingetArgs -TimeoutSeconds $script:DefaultInstallTimeoutSeconds
                            $uninstalled = ($null -ne $process -and $process.ExitCode -eq 0)
                        }
                    }
                }
                'Chocolatey' {
                    if ($app.Identifier) {
                        $choco = Get-RunnableChocolatey
                        # Caught below: the application counts as failed, with the reason
                        if ($choco.Refusal) { throw [System.UnauthorizedAccessException]::new($choco.Refusal) }
                        if ($choco.Program) {
                            $chocoArgs = @('uninstall', $app.Identifier, '-y')
                            $process = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList $chocoArgs -TimeoutSeconds $script:DefaultInstallTimeoutSeconds
                            $uninstalled = ($null -ne $process -and $process.ExitCode -eq 0)
                        }
                    }
                }
                default {
                    Write-Status -Message (Get-LogString -Key 'rollback.cannot_auto_rollback' -Parameters @{ AppName = $app.AppName; Method = $app.Method }) -Level 'Warning'
                }
            }

            if ($uninstalled) {
                Remove-RollbackEntry -Entry $app
                Write-Status -Message (Get-LogString -Key 'rollback.rolled_back' -Parameters @{ AppName = $app.AppName }) -Level 'Success'
                $result.RolledBack += $app.AppName
            } else {
                Write-Status -Message (Get-LogString -Key 'rollback.rollback_failed' -Parameters @{ AppName = $app.AppName }) -Level 'Warning'
                $result.Failed += $app.AppName
                $result.Success = $false
            }
        } catch {
            Write-Status -Message (Get-LogString -Key 'rollback.rollback_error' -Parameters @{ AppName = $app.AppName; Error = $_.Exception.Message }) -Level 'Error'
            $result.Failed += $app.AppName
            $result.Success = $false
        }
    }

    return $result
}

function Test-IncompleteDeployment {
    <#
    .SYNOPSIS
        Checks if there is an incomplete deployment that can be resumed.
    .DESCRIPTION
        Wrapper around StateManager's Test-DeploymentInProgress for backwards compatibility.
    .OUTPUTS
        Boolean indicating if an incomplete deployment exists.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return Test-DeploymentInProgress
}

function Resume-Deployment {
    <#
    .SYNOPSIS
        Resumes an incomplete deployment from where it left off.
    .DESCRIPTION
        Returns the list of pending applications to be installed,
        displaying progress information to the user.
    .OUTPUTS
        Array of pending application names, or null if no deployment to resume.
    #>
    [CmdletBinding()]
    [OutputType([array])]
    param()

    $state = Get-DeploymentState
    if (-not $state -or $state.PendingApps.Count -eq 0) {
        Write-Status -Message (Get-LogString -Key 'deployment.no_incomplete') -Level 'Info'
        return $null
    }

    Write-Status -Message (Get-LogString -Key 'deployment.resuming' -Parameters @{ ProfileName = $state.ProfileName }) -Level 'Info'
    Write-Status -Message "  $(Get-LogString -Key 'deployment.completed_count' -Parameters @{ Count = $state.CompletedApps.Count })" -Level 'Info'
    Write-Status -Message "  $(Get-LogString -Key 'deployment.pending_count' -Parameters @{ Count = $state.PendingApps.Count })" -Level 'Info'
    Write-Status -Message "  $(Get-LogString -Key 'deployment.failed_count' -Parameters @{ Count = $state.FailedApps.Count })" -Level 'Info'

    return $state.PendingApps
}

# === ENVIRONMENT RESTRICTION HELPER ===

function Get-OptionalValue {
    <# .SYNOPSIS Returns a field of a catalog object or table, or $null when it is not stored. #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject[$Name] }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Test-EnvironmentRestriction {
    <#
    .SYNOPSIS
        Checks if an application is restricted in the current environment.

    .DESCRIPTION
        Validates whether the application can be installed in the current
        execution environment (Physical, Sandbox, VMware, etc.).

    .PARAMETER Application
        The application object to check.

    .OUTPUTS
        [hashtable] Contains Restricted (bool), Environment (string), Message (string)
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $result = @{
        Restricted = $false
        Environment = 'Unknown'
        Message = ''
    }

    $restrictions = @(Get-OptionalValue -InputObject $Application -Name 'EnvironmentRestrictions' | Where-Object { $_ })
    if ($restrictions.Count -eq 0) {
        return $result
    }

    if (-not (Get-Command -Name 'Get-SystemEnvironmentType' -ErrorAction SilentlyContinue)) {
        $envModule = Join-Path $script:RepositoryRoot 'Modules\EnvironmentDetection.psm1'
        if (Test-Path $envModule) {
            Import-Module $envModule -Force -WarningAction SilentlyContinue
        }
    }

    try {
        $currentEnv = Get-SystemEnvironmentType
        $result.Environment = $currentEnv.ToString()

        if ($restrictions -contains $currentEnv) {
            $result.Restricted = $true
            $result.Message = (Get-LogString -Key 'engine.env_restricted' -Parameters @{ AppName = $Application.Name; Environment = $currentEnv })
            Write-Status -Message $result.Message -Level 'Warning'
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'engine.env_check_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
    }

    return $result
}

# === INSTALLATION ORCHESTRATION ===

function Invoke-InstallationMethodSequence {
    <#
    .SYNOPSIS
        Tries installation methods in sequence: Winget -> Chocolatey -> Store -> DirectDownload.
        A session of SYSTEM uses Chocolatey -> DirectDownload -> Winget -> Store, without
        the sources that would install for its own account only (see Get-LeftOutSource).

    .DESCRIPTION
        Orchestrates installation attempts across multiple package managers,
        handling fallbacks and special cases like IgnoreExitCodeIfFileExists.

    .PARAMETER Application
        The application object to install.

    .PARAMETER LogCallback
        Optional scriptblock for parallel logging.

    .OUTPUTS
        [hashtable] Installation result
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [scriptblock]$LogCallback = $null,

        [Parameter()]
        [switch]$Force
    )

    $writeLog = {
        param([string]$Message, [string]$Level = 'Info')
        if ($LogCallback) {
            & $LogCallback -Message $Message -Level $Level
        } else {
            Write-Status -Message $Message -Level $Level
        }
    }

    $result = @{
        ApplicationName = $Application.Name
        Success = $false
        AlreadyInstalled = $false
        Method = $null
        Message = ''
        AttemptedMethods = @()
        FailureReasons = @()
        RestartRequired = $false
        ExitCode = $null
    }

    $sources = Get-OptionalValue -InputObject $Application -Name 'Sources'

    if (-not $sources) {
        $result.Message = (Get-LogString -Key 'orchestrator.no_sources')
        return $result
    }

    $testIgnoreExitCode = {
        $options = Get-OptionalValue -InputObject $Application -Name 'InstallationOptions'
        if (Get-OptionalValue -InputObject $options -Name 'IgnoreExitCodeIfFileExists') {
            if (Test-ApplicationInstalled -Application $Application) {
                return $true
            }
        }
        return $false
    }

    # An entry saved by an older editor lacks the sources it has none for
    $wingetId = Get-OptionalValue -InputObject $sources -Name 'Winget'
    $chocolateyId = Get-OptionalValue -InputObject $sources -Name 'Chocolatey'
    $storeId = Get-OptionalValue -InputObject $sources -Name 'Store'
    $directUrl = Get-OptionalValue -InputObject $sources -Name 'DirectUrl'

    $isOfficeApp = $wingetId -eq 'Microsoft.Office' -or
                   $chocolateyId -eq 'microsoft-office-deployment' -or
                   $Application.Name -match 'Office\s*(365|2019|2021|2024)'

    $getInstallResult = {
        param([object[]]$Output)
        if ($null -eq $Output -or $Output.Count -eq 0) { return $false }
        return $Output[-1] -eq $true
    }

    $completeSuccessfulInstall = {
        param(
            [string]$MethodName,
            [string]$MessageKey
        )

        $outcome = Get-LastInstallOutcome
        $result.Success = $true
        $result.Method = $MethodName
        # A forced Chocolatey call reinstalls; the flag then only protects rollback.
        if ($outcome.AlreadyInstalled -and -not ($Force -and $MethodName -eq 'Chocolatey')) {
            $MessageKey = 'orchestrator.result.already_installed'
        }
        $result.Message = (Get-LogString -Key $MessageKey)
        $result.RestartRequired = $outcome.RestartRequired
        $result.AlreadyInstalled = $outcome.AlreadyInstalled
        return $result
    }

    $waitForOfficeIfNeeded = {
        param([bool]$OfficeAware)

        if (-not $OfficeAware -or -not $isOfficeApp) {
            return
        }

        & $writeLog (Get-LogString -Key 'install.orchestrator.office_c2r_waiting') 'Info'
        $officeTimeout = Get-InstallationTimeout -AppName 'Office'
        $officeInstalled = Wait-ForOfficeInstallation -TimeoutSeconds $officeTimeout
        if (-not $officeInstalled) {
            $result.FailureReasons += (Get-LogString -Key 'orchestrator.failure.office_c2r_timeout')
        }
    }

    $installMethods = @(
        @{
            Name = 'Winget'
            Source = $wingetId
            AttemptKey = 'install.orchestrator.attempting_winget'
            AttemptParameters = { param($source) @{ PackageId = $source } }
            Invoke = {
                param($source)
                if ($Application.PSObject.Properties['SourceLock'] -and $Application.SourceLock) {
                    @(Install-ViaWinget -PackageId $source -Version $Application.SourceLock.Version -Force:$Force -TimeoutSeconds $secondsLeft)
                } else { @(Install-ViaWinget -PackageId $source -Force:$Force -TimeoutSeconds $secondsLeft) }
            }
            ResultKey = 'orchestrator.result.winget'
            VerifiedResultKey = 'orchestrator.result.winget_verified'
            FailureKey = 'orchestrator.failure.winget'
            FailureParameters = { param($source) @{ PackageId = $source } }
            OfficeAware = $true
        },
        @{
            Name = 'Chocolatey'
            Source = $chocolateyId
            AttemptKey = 'install.orchestrator.attempting_choco'
            AttemptParameters = { param($source) @{ PackageId = $source } }
            Invoke = {
                param($source)
                if ($Application.PSObject.Properties['SourceLock'] -and $Application.SourceLock) {
                    @(Install-ViaChocolatey -PackageName $source -Version $Application.SourceLock.Version -Force:$Force -TimeoutSeconds $secondsLeft)
                } else { @(Install-ViaChocolatey -PackageName $source -Force:$Force -TimeoutSeconds $secondsLeft) }
            }
            ResultKey = 'orchestrator.result.chocolatey'
            VerifiedResultKey = 'orchestrator.result.chocolatey_verified'
            FailureKey = 'orchestrator.failure.chocolatey'
            FailureParameters = { param($source) @{ PackageId = $source } }
            OfficeAware = $true
        },
        @{
            Name = 'Store'
            Source = $storeId
            AttemptKey = 'install.orchestrator.attempting_store'
            AttemptParameters = { param($source) @{ ProductId = $source } }
            Invoke = { param($source) @(Install-ViaStore -ProductId $source -Force:$Force -TimeoutSeconds $secondsLeft) }
            ResultKey = 'orchestrator.result.store'
            VerifiedResultKey = $null
            FailureKey = 'orchestrator.failure.store'
            FailureParameters = { param($source) @{ ProductId = $source } }
            OfficeAware = $false
        },
        @{
            Name = 'DirectDownload'
            Source = $directUrl
            AttemptKey = 'install.orchestrator.attempting_direct'
            AttemptParameters = { param($source) @{ Url = $source } }
            Invoke = {
                param($source)

                $installParams = @{ Url = $source; TimeoutSeconds = $secondsLeft }

                $installArgs = if ($Application.PSObject.Properties['InstallArguments']) { $Application.InstallArguments } else { $null }
                if ($installArgs) {
                    $installParams['CustomArguments'] = $installArgs
                    & $writeLog (Get-LogString -Key 'install.orchestrator.custom_args_detected' -Parameters @{ Arguments = $installArgs }) 'Verbose'
                }

                # Command and StoreApp rules have no path
                $detectionPath = Get-OptionalValue -InputObject (Get-OptionalValue -InputObject $Application -Name 'Detection') -Name 'Path'
                if ($detectionPath) {
                    $installParams['DetectionPath'] = $detectionPath
                }

                # Canonical checksum accessor (shared: DownloadValidation\Get-ExpectedChecksum).
                # SKIP_VALIDATION flows through so the fail-closed gate in
                # Install-ViaDirectDownload can honor the opt-out.
                $expectedChecksum = Get-ExpectedChecksum -Sources $sources
                if ($expectedChecksum) {
                    $installParams['ExpectedSHA256'] = $expectedChecksum
                }

                $expectedPublisher = Get-OptionalValue -InputObject $sources -Name 'ExpectedPublisher'
                if ($expectedPublisher) {
                    $installParams['ExpectedPublisher'] = $expectedPublisher
                }

                Write-Verbose "Calling Install-ViaDirectDownload"
                Write-Verbose "installParams: $($installParams | ConvertTo-Json -Compress)"
                $downloadOutput = @(Install-ViaDirectDownload @installParams)
                Write-Verbose "Install-ViaDirectDownload returned"
                Write-Verbose "downloadOutput count: $($downloadOutput.Count)"
                return $downloadOutput
            }
            ResultKey = 'orchestrator.result.direct_download'
            VerifiedResultKey = $null
            FailureKey = 'orchestrator.failure.direct_download'
            FailureParameters = { @{} }
            OfficeAware = $false
        }
    )

    if ($Application.PSObject.Properties['SourceLock'] -and $Application.SourceLock) {
        $sourceLock = $Application.SourceLock
        if ($sourceLock.Method -notin @('Winget','Chocolatey') -or -not $sourceLock.Version -or
            $sourceLock.Identifier -cne (Get-OptionalValue -InputObject $sources -Name $sourceLock.Method)) {
            throw 'Invalid source lock: method, identifier and version must match a supported catalog source.'
        }
        $installMethods = @($installMethods | Where-Object { $_.Name -eq $sourceLock.Method })
    }
    $leftOutReason = $null
    # MachineScope says that the account is SYSTEM, with or without a WinGet to run
    if ((Get-RunnableWinGet).MachineScope) {
        $installMethods = @(foreach ($name in $script:MachineScopeMethodOrder) { $installMethods | Where-Object { $_.Name -eq $name } })
        $leftOut = @(Get-LeftOutSource -Application $Application)
        $dropped = @($installMethods | Where-Object { $_.Source -and $leftOut -contains $_.Name } | ForEach-Object { $_.Name })
        if ($dropped.Count -gt 0) {
            $installMethods = @($installMethods | Where-Object { $leftOut -notcontains $_.Name })
            $leftOutReason = Get-LogString -Key 'orchestrator.failure.one_account_sources' -Parameters @{ Sources = $dropped -join ', ' }
            & $writeLog $leftOutReason 'Info'
        }
    }
    # One budget for all sources (see Get-InstallTimeBudget).
    $deadline = [datetime]::UtcNow.AddSeconds((Get-InstallTimeBudget))

    foreach ($method in $installMethods) {
        if (-not $method.Source) {
            continue
        }

        $secondsLeft = Get-SecondsLeft -Deadline $deadline
        if ($result.AttemptedMethods.Count -gt 0 -and $secondsLeft -lt $script:MinimumSourceSeconds) {
            $result.FailureReasons += (Get-LogString -Key 'install.method.time_budget_exhausted')
            break
        }

        $result.AttemptedMethods += $method.Name
        $attemptParameterFactory = $method.AttemptParameters
        & $writeLog (Get-LogString -Key $method.AttemptKey -Parameters (& $attemptParameterFactory $method.Source)) 'Verbose'

        $installer = $method.Invoke
        Clear-InstallOutcome
        $installOutput = & $installer $method.Source
        $outcome = Get-LastInstallOutcome
        $result.ExitCode = $outcome.ExitCode
        if (& $getInstallResult $installOutput) {
            & $waitForOfficeIfNeeded ([bool]$method.OfficeAware)
            return (& $completeSuccessfulInstall $method.Name $method.ResultKey)
        }

        # After a forced reinstall the old copy is still there and proves nothing.
        if (-not $Force -and $method.VerifiedResultKey -and (& $testIgnoreExitCode)) {
            & $writeLog (Get-LogString -Key 'install.orchestrator.success_despite_exit_code') 'Success'
            return (& $completeSuccessfulInstall $method.Name $method.VerifiedResultKey)
        }

        $failureParameterFactory = $method.FailureParameters
        $failureParameters = & $failureParameterFactory $method.Source
        $failureReason = if ($failureParameters.Count -gt 0) {
            Get-LogString -Key $method.FailureKey -Parameters $failureParameters
        } else {
            Get-LogString -Key $method.FailureKey
        }
        if ($outcome.Reason) {
            $failureReason = "$failureReason ($($outcome.Reason))"
        }
        $result.FailureReasons += $failureReason

        if ($outcome.StopSequence) {
            break
        }
    }

    if ($leftOutReason) {
        $result.FailureReasons += $leftOutReason
    }
    $result.Message = if ($result.AttemptedMethods.Count -gt 0) {
        Get-LogString -Key 'orchestrator.all_methods_failed' -Parameters @{ Reasons = ($result.FailureReasons -join '; ') }
    } elseif ($leftOutReason) {
        $leftOutReason
    } else {
        Get-LogString -Key 'orchestrator.no_valid_sources'
    }

    & $writeLog (Get-LogString -Key 'orchestrator.install_failed' -Parameters @{ Message = $result.Message }) 'Warning'
    return $result
}

function Get-ApplicationSources {
    <#
    .SYNOPSIS
        Gets the installation sources for an application.

    .DESCRIPTION
        Returns the Sources property of an application object, which contains
        Winget ID, Chocolatey package name, Store ID, DirectUrl, etc.

    .PARAMETER Application
        The application object from the database.

    .OUTPUTS
        PSCustomObject containing Winget, Chocolatey, Store, DirectUrl properties.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    if ($null -eq $Application) {
        return $null
    }

    return Get-OptionalValue -InputObject $Application -Name 'Sources'
}

function Get-UpgradeFailureReason {
    <#
    .SYNOPSIS
        Returns the localized reason for a failed upgrade exit code.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [int]$ExitCode
    )

    $key = switch ($ExitCode) {
        $script:WingetCodes.InstallInProgress { 'install.method.installer_busy' }
        $script:GeneralCodes.InstallInProgress { 'install.method.installer_busy' }
        $script:WingetCodes.RebootRequiredForInstall { 'orchestrator.upgrade.reason_reboot_first' }
        $script:WingetCodes.DownloadFailed { 'orchestrator.upgrade.reason_download' }
        $script:WingetCodes.DownloadSizeMismatch { 'orchestrator.upgrade.reason_download' }
        $script:WingetCodes.NoNetwork { 'orchestrator.upgrade.reason_network' }
        $script:WingetCodes.InstallerHashMismatch { 'orchestrator.upgrade.reason_hash' }
        $script:WingetCodes.PackageInUse { 'orchestrator.upgrade.reason_in_use' }
        $script:WingetCodes.FileInUse { 'orchestrator.upgrade.reason_in_use' }
        $script:WingetCodes.PackageInUseByApplication { 'orchestrator.upgrade.reason_in_use' }
        $script:WingetCodes.NoApplicableInstaller { 'orchestrator.upgrade.reason_no_installer' }
        default { 'orchestrator.upgrade.reason_exit_code' }
    }

    return Get-LogString -Key $key -Parameters @{ ExitCode = $ExitCode }
}

function Invoke-ApplicationUpgrade {
    <#
    .SYNOPSIS
        Attempts to upgrade an already installed application.

    .DESCRIPTION
        Upgrades with Winget, or with Chocolatey when Winget does not manage the
        package. "Already up to date" is a success; any other exit code is a
        failure. An application neither manager knows is reported with
        UpdateUnavailable.

    .PARAMETER Application
        The application object containing installation sources.

    .OUTPUTS
        [hashtable] Upgrade result with Success, AlreadyInstalled, Method, Message,
        RestartRequired, ExitCode and UpdateUnavailable.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $result = @{
        ApplicationName = $Application.Name
        Success = $false
        AlreadyInstalled = $true
        Method = $null
        Message = ''
        RestartRequired = $false
        ExitCode = $null
        UpdateUnavailable = $false
    }

    $sources = Get-ApplicationSources -Application $Application
    $wingetId = Get-OptionalValue -InputObject $sources -Name 'Winget'
    $chocolateyId = Get-OptionalValue -InputObject $sources -Name 'Chocolatey'
    $deadline = [datetime]::UtcNow.AddSeconds((Get-InstallTimeBudget))

    # An update by SYSTEM leaves out the same sources as an installation
    $leftOutReason = $null
    if ($chocolateyId -and (Get-RunnableWinGet).MachineScope -and
        @(Get-LeftOutSource -Application $Application) -contains 'Chocolatey') {
        $chocolateyId = $null
        $leftOutReason = Get-LogString -Key 'orchestrator.failure.one_account_sources' -Parameters @{ Sources = 'Chocolatey' }
    }

    $completeUpgrade = {
        param([string]$MethodName, [string]$MessageKey)

        $result.Success = $true
        $result.Method = $MethodName
        $result.Message = (Get-LogString -Key "orchestrator.result.$MessageKey")
        if (Get-Command -Name Clear-WingetCache -ErrorAction SilentlyContinue) { Clear-WingetCache }
        if (Get-Command -Name Clear-RegistryAppsCache -ErrorAction SilentlyContinue) { Clear-RegistryAppsCache }
        return $result
    }

    $failUpgrade = {
        param([string]$MethodName, [string]$Reason)

        $result.AlreadyInstalled = $false
        $result.Method = $MethodName
        $result.Message = (Get-LogString -Key 'orchestrator.result.upgrade_failed' -Parameters @{ Manager = $MethodName; Reason = $Reason })
        Write-Status -Message "$($Application.Name): $($result.Message)" -Level 'Warning'
        return $result
    }

    if ($wingetId -and (Test-CommandExists -Name 'winget')) {
        try {
            Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.attempting_winget' -Parameters @{ PackageId = $wingetId }) -Level 'Info'

            $arguments = @(
                'upgrade',
                '--id', $wingetId,
                '--exact',
                '--source', 'winget',
                '--accept-package-agreements',
                '--accept-source-agreements',
                '--silent'
            )

            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:WingetUpgradeBusyCodes -RetryDeadline $deadline -Command {
                Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList $arguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            $result.ExitCode = $process.ExitCode

            if (Test-NativeCommandTimedOut -Response $process) {
                return (& $failUpgrade 'Winget' (Get-LogString -Key 'orchestrator.upgrade.reason_timeout'))
            }
            if ($process.ExitCode -eq 0 -or $script:WingetUpgradeRestartCodes -contains $process.ExitCode) {
                $result.RestartRequired = $process.ExitCode -ne 0
                Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.success_winget' -Parameters @{ AppName = $Application.Name }) -Level 'Success'
                return (& $completeUpgrade 'Winget' 'upgraded')
            }
            if ($script:WingetUpToDateCodes -contains $process.ExitCode) {
                Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.no_update_winget' -Parameters @{ AppName = $Application.Name }) -Level 'Info'
                # "Not applicable" also covers a newer version shipped for another installer type.
                $upToDateKey = if ($process.ExitCode -eq $script:WingetCodes.UpdateNotApplicable) { 'no_applicable_update' } else { 'up_to_date' }
                return (& $completeUpgrade 'Winget' $upToDateKey)
            }
            $unavailableKey = switch ($process.ExitCode) {
                $script:WingetCodes.InstalledVersionUnknown { 'orchestrator.upgrade.reason_unknown_version' }
                $script:WingetCodes.PackagePinned { 'orchestrator.upgrade.reason_pinned' }
                default { $null }
            }
            if ($unavailableKey) {
                $result.UpdateUnavailable = $true
                $result.Method = 'Winget'
                $result.Message = (Get-LogString -Key 'orchestrator.result.update_unavailable_reason' -Parameters @{ Reason = (Get-LogString -Key $unavailableKey) })
                Write-Status -Message "$($Application.Name): $($result.Message)" -Level 'Warning'
                return $result
            }
            if ($process.ExitCode -ne $script:WingetCodes.NoPackageFound) {
                return (& $failUpgrade 'Winget' (Get-UpgradeFailureReason -ExitCode $process.ExitCode))
            }
            Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.not_managed_winget' -Parameters @{ AppName = $Application.Name }) -Level 'Verbose'
        } catch {
            return (& $failUpgrade 'Winget' $_.Exception.Message)
        }
    }

    $choco = $null
    $held = $false
    if ($chocolateyId -and (Test-CommandExists -Name 'choco')) {
        # The library folder says who holds the package, without starting anything. The judgement
        # rewrites or removes ChocolateyInstall: asked before it, and again when it refuses
        $held = Test-ChocolateyPackageInstalled -Id $chocolateyId
        $choco = Get-RunnableChocolatey
    }
    if ($choco -and $choco.Refusal) {
        if ($held -or (Test-ChocolateyPackageInstalled -Id $chocolateyId)) {
            return (& $failUpgrade 'Chocolatey' $choco.Refusal)
        }
        $result.ExitCode = $null
        $result.UpdateUnavailable = $true
        $result.Message = (Get-LogString -Key 'orchestrator.result.update_unavailable_reason' -Parameters @{ Reason = $choco.Refusal })
        Write-Status -Message "$($Application.Name): $($result.Message)" -Level 'Warning'
        return $result
    }
    if ($choco -and $choco.Program) {
        try {
            Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.attempting_choco' -Parameters @{ PackageId = $chocolateyId }) -Level 'Info'

            $arguments = @(
                'upgrade',
                $chocolateyId,
                '-y',
                '--no-progress',
                '--fail-on-not-installed'
            )

            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:ChocolateyUpgradeBusyCodes -RetryDeadline $deadline -Command {
                Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList $arguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            $result.ExitCode = $process.ExitCode

            if (Test-NativeCommandTimedOut -Response $process) {
                return (& $failUpgrade 'Chocolatey' (Get-LogString -Key 'orchestrator.upgrade.reason_timeout'))
            }
            if ($process.ExitCode -eq 0 -or $script:ChocolateyUpgradeSuccessRestartCodes -contains $process.ExitCode) {
                $result.RestartRequired = $process.ExitCode -ne 0
                Write-Status -Message (Get-LogString -Key 'orchestrator.upgrade.success_choco' -Parameters @{ AppName = $Application.Name }) -Level 'Success'
                return (& $completeUpgrade 'Chocolatey' 'upgraded')
            }

            # A failure only means "not managed" when the local list proves the package is absent.
            $listArguments = @(Get-ChocolateyListArguments -PackageName $chocolateyId -Exact)
            $list = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList $listArguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            $packageLine = '(?im)^\s*' + [regex]::Escape($chocolateyId) + '[\s|]+\d'
            $isManaged = -not ($list.Output -match '(?im)^\s*\d+ packages? installed' -and $list.Output -notmatch $packageLine)
            if ($isManaged) {
                return (& $failUpgrade 'Chocolatey' (Get-UpgradeFailureReason -ExitCode $process.ExitCode))
            }
        } catch {
            return (& $failUpgrade 'Chocolatey' $_.Exception.Message)
        }
    }

    $result.ExitCode = $null
    $result.UpdateUnavailable = $true
    $result.Message = if ($leftOutReason) {
        Get-LogString -Key 'orchestrator.result.update_unavailable_reason' -Parameters @{ Reason = $leftOutReason }
    } else {
        Get-LogString -Key 'orchestrator.result.update_unavailable'
    }
    Write-Status -Message "$($Application.Name): $($result.Message)" -Level 'Warning'
    return $result
}

function Install-Application {
    <#
    .SYNOPSIS
        Installs a single application using available methods.

    .DESCRIPTION
        Orchestrates application installation by:
        1. Checking environment restrictions
        2. Verifying if already installed (skip or upgrade based on ForceUpdate)
        3. Using custom install methods (WindowsFeature/Capability) if specified
        4. Trying standard methods in sequence (Winget -> Chocolatey -> Store -> DirectDownload;
           a session of SYSTEM uses Chocolatey -> DirectDownload -> Winget -> Store)

    .PARAMETER Application
        The application object containing installation sources and configuration.

    .PARAMETER Force
        Force installation even if already detected.

    .PARAMETER ForceUpdate
        If the app is already installed, attempt to upgrade it instead of skipping.

    .PARAMETER SkipRollbackJournal
        The caller owns a separate durable deployment receipt.

    .OUTPUTS
        [hashtable] Installation result with Success, Method, Message properties.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$ForceUpdate,
        [switch]$SkipRollbackJournal
    )

    $result = @{
        ApplicationName = $Application.Name
        Success = $false
        AlreadyInstalled = $false
        Method = $null
        Message = ''
        RestartRequired = $false
        ExitCode = $null
    }

    if ($Application.PSObject.Properties['SourceLock'] -and $Application.SourceLock) {
        $lock = $Application.SourceLock
        if ($lock.Method -notin @('Winget','Chocolatey') -or
            $lock.Version -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$' -or
            ($Application.PSObject.Properties['InstallMethod'] -and $Application.InstallMethod) -or
            $lock.Identifier -cne (Get-OptionalValue -InputObject (Get-ApplicationSources -Application $Application) -Name $lock.Method)) {
            $result.Message = 'Invalid source lock: use an exact supported package source and version without a custom installer.'
            return $result
        }
    }

    # 1. Check environment restrictions
    $envCheck = Test-EnvironmentRestriction -Application $Application
    if ($envCheck.Restricted) {
        $result.Message = (Get-LogString -Key 'engine.env_not_compatible' -Parameters @{ Environment = $envCheck.Environment })
        $result.Skipped = $true
        return $result
    }

    # 2. Check if already installed
    $isInstalled = Test-ApplicationInstalled -Application $Application
    $result.WasInstalled = [bool]$isInstalled
    if ($isInstalled -and $Application.PSObject.Properties['SourceLock'] -and $Application.SourceLock) {
        # A pinned profile must not silently upgrade, downgrade or accept an unknown version.
        $observed = Get-ApplicationsInstallationStatus -Applications @($Application)
        $actualVersion = $observed[$Application.AppId].Version
        if (-not $actualVersion -or $actualVersion -cne $Application.SourceLock.Version) {
            $result.Message = 'Installed version does not match the source lock; reconcile it before retrying.'
            return $result
        }
        $result.Success = $true
        $result.AlreadyInstalled = $true
        $result.Message = Get-LogString -Key 'orchestrator.already_installed_status'
        return $result
    }
    if (-not $Force) {
        if ($isInstalled) {
            if ($ForceUpdate) {
                Write-Status -Message (Get-LogString -Key 'orchestrator.checking_updates' -Parameters @{ AppName = $Application.Name }) -Level 'Info'
                $upgradeResult = Invoke-ApplicationUpgrade -Application $Application
                $upgradeResult.WasInstalled = $true
                return $upgradeResult
            }

            Write-Status -Message (Get-LogString -Key 'orchestrator.already_installed' -Parameters @{ AppName = $Application.Name }) -Level 'Success'
            $result.AlreadyInstalled = $true
            $result.Success = $true
            $result.Message = (Get-LogString -Key 'orchestrator.already_installed_status')
            return $result
        }
    }

    Write-Status -Message (Get-LogString -Key 'orchestrator.installing' -Parameters @{ AppName = $Application.Name }) -Level 'Info'

    # 3. Handle custom install methods (WindowsFeature, WindowsCapability)
    $installMethod = if ($Application.PSObject.Properties['InstallMethod']) { $Application.InstallMethod } else { $null }
    if ($installMethod) {
        $result = Invoke-CustomInstallMethod -Application $Application
    } else {
        $result = Invoke-InstallationMethodSequence -Application $Application -Force:$Force
    }
    $result.WasInstalled = [bool]$isInstalled
    if (-not $SkipRollbackJournal) {
        try {
            Add-InstallationRollbackEntry -Application $Application -Result $result -WasInstalled ([bool]$isInstalled)
        } catch {
            # The application is installed: a broken journal only loses the rollback entry.
            Write-Status -Message (Get-LogString -Key 'orchestrator.rollback_not_recorded' -Parameters @{ AppName = $Application.Name; Error = $_.Exception.Message }) -Level 'Warning'
            $result.RollbackRecorded = $false
        }
    }
    return $result
}

function Install-ApplicationsParallel {
    <#
    .SYNOPSIS
        Runs the common installation engine with bounded concurrency.
    .DESCRIPTION
        Workers import the same orchestrator used by sequential and GUI installs.
        Source fallback, retries, timeout enforcement and rollback recording remain
        in Install-Application and its leaf methods. PowerShell 5.1 runs sequentially.
    #>
    [CmdletBinding()]
    [OutputType([hashtable[]])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject[]]$Applications,
        [switch]$Force,
        [switch]$ForceUpdate,
        [ValidateRange(1, 10)]
        [int]$MaxParallel = 5
    )

    $orderedApps = @($Applications | Sort-Object -Property Priority)
    if ($PSVersionTable.PSVersion.Major -lt 7 -or $MaxParallel -eq 1) {
        foreach ($application in $orderedApps) {
            try {
                Install-Application -Application $application -Force:$Force -ForceUpdate:$ForceUpdate
            } catch {
                @{ ApplicationName=$application.Name; Success=$false; AlreadyInstalled=$false; Method=$null; Message=$_.Exception.Message }
            }
        }
        return
    }

    $orchestratorPath = Join-Path $script:RepositoryRoot 'Modules/InstallationOrchestrator.psm1'
    $forceInstall = $Force.IsPresent
    $forceUpgrade = $ForceUpdate.IsPresent
    $callerModulePath = $env:PSModulePath
    $openTimeoutMs = $script:ParallelWorkerOpenTimeoutMs
    $openedWorkers = [System.Threading.CountdownEvent]::new([Math]::Min($orderedApps.Count, $MaxParallel))
    try {
        $orderedApps | ForEach-Object -ThrottleLimit $MaxParallel -Parallel {
            $application = $_
            try {
                # Opening a worker rewrites the module path of the process: all open before any sets it back.
                $opened = $using:openedWorkers
                if (-not $opened.IsSet) {
                    try {
                        $null = $opened.Signal()
                    } catch [System.InvalidOperationException] {
                        Write-Verbose "Every worker was already counted: $($_.Exception.Message)"
                    }
                }
                # Set back before waiting too: a worker that opens late must not leave the user's path meanwhile
                $env:PSModulePath = $using:callerModulePath
                $null = $opened.Wait($using:openTimeoutMs)
                $env:PSModulePath = $using:callerModulePath

                Import-Module -Name $using:orchestratorPath -ErrorAction Stop
                Install-Application -Application $application -Force:$using:forceInstall -ForceUpdate:$using:forceUpgrade
            } catch {
                @{ ApplicationName=$application.Name; Success=$false; AlreadyInstalled=$false; Method=$null; Message=$_.Exception.Message }
            }
        }
    } finally {
        $env:PSModulePath = $callerModulePath
        $openedWorkers.Dispose()
    }
}

# === EXPORTS ===
# State management functions (Initialize-RollbackSession, Save-RollbackState,
# Add-RollbackEntry, Get-RollbackState, Clear-RollbackState, Initialize-DeploymentSession,
# Save-DeploymentState, Update-DeploymentProgress, Test-ValidStateData, Get-DeploymentState,
# Clear-DeploymentState) are exported by StateManager.psm1.
Export-ModuleMember -Function @(
    # Rollback orchestration (state functions from StateManager)
    'Invoke-Rollback',

    # Deployment wrappers (delegate to StateManager)
    'Test-IncompleteDeployment',
    'Resume-Deployment',

    # Environment
    'Test-EnvironmentRestriction',

    # Orchestration
    'Invoke-InstallationMethodSequence',
    'Get-ApplicationSources',
    'Invoke-ApplicationUpgrade',
    'Install-Application',
    'Install-ApplicationsParallel'
)
