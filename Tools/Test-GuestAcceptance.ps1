# Copyright 2026 Julien Bombled
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing, software distributed
# under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
# CONDITIONS OF ANY KIND, either express or implied. See the License for the
# specific language governing permissions and limitations under the License.

<# .SYNOPSIS Runs privileged acceptance only on an explicitly named disposable machine: a VMware guest or a GitHub-hosted runner. #>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$ExpectedComputerName,
    [Parameter(Mandatory)][string]$ReportPath,
    [string]$BaselineVersion = '24.09',
    [ValidateRange(10,600)][int]$ScheduledTaskTimeoutSeconds = 120,
    # Root of the engine under test; the folder above this script by default. Empty is refused:
    # a variable that was not set must not select this checkout.
    [ValidateNotNullOrEmpty()]
    [string]$RootPath
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
function Test-GuestAcceptanceHost {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$ComputerName,
        [Parameter(Mandatory)][string]$ExpectedComputerName,
        [AllowNull()][AllowEmptyString()][string]$Model,
        [AllowNull()][AllowEmptyString()][string]$GitHubActions,
        [AllowNull()][AllowEmptyString()][string]$RunnerEnvironment
    )
    if ($ComputerName -ine $ExpectedComputerName) { return $false }
    return $Model -match 'VMware' -or ($GitHubActions -ceq 'true' -and $RunnerEnvironment -ceq 'github-hosted')
}
$system=Get-CimInstance Win32_ComputerSystem
if (-not (Test-GuestAcceptanceHost -ComputerName $env:COMPUTERNAME -ExpectedComputerName $ExpectedComputerName -Model $system.Model `
        -GitHubActions $env:GITHUB_ACTIONS -RunnerEnvironment $env:RUNNER_ENVIRONMENT)) {
    throw 'Acceptance requires the explicitly named disposable VMware guest or GitHub-hosted runner.'
}
$hostedRunner=$system.Model -notmatch 'VMware'
$principal=[Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run acceptance elevated inside the guest.' }
if (-not $PSCmdlet.ShouldProcess($ExpectedComputerName,'Install/update 7-Zip, enable Telnet Client, exercise partial rollback and a SYSTEM task')) { return }
$root=if ($RootPath) { (Resolve-Path -LiteralPath $RootPath).Path } else { Split-Path $PSScriptRoot -Parent }
$reportDirectory=Split-Path ([IO.Path]::GetFullPath($ReportPath)) -Parent
$null=New-Item -ItemType Directory -Force -Path $reportDirectory
$results=[Collections.Generic.List[object]]::new()
$versionPath=Join-Path $root 'Config\version.json'
$rootVersion=if (Test-Path -LiteralPath $versionPath) { (Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json).Version } else { $null }
$UninstallTimeoutSeconds=120
$SevenZipProgram=Join-Path $env:ProgramFiles '7-Zip\7z.exe'

# What the machine says, without the engine
function Get-SevenZipTrace {
    if (Test-Path -LiteralPath $SevenZipProgram) { $SevenZipProgram }
    Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -like '7-Zip*' } | ForEach-Object DisplayName
}
function Assert-TelnetEnabled {
    $state="$((Get-WindowsOptionalFeature -Online -FeatureName TelnetClient).State)"
    if ($state -notin @('Enabled','EnablePending')) { throw "Telnet Client is not enabled on the machine (state: $state)." }
}

# Fake launcher of the scheduled scenario. The task runs a protected copy of it, so the receipt
# path is written into the script instead of being derived from the script's own folder.
function New-AcceptanceLauncherContent {
    param([Parameter(Mandatory)][string]$ReceiptPath)
    $template=@'
param([string]$ProfileName)
$identity=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
@{Identity=$identity;ProfilePath=$ProfileName;ProfileExists=(Test-Path -LiteralPath $ProfileName);LauncherDirectory=$PSScriptRoot} | ConvertTo-Json | Set-Content -LiteralPath '__RECEIPT__' -Encoding UTF8
'@
    $template.Replace('__RECEIPT__', [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($ReceiptPath))
}
$task=$null
try {
    Import-Module "$root/Modules/ApplicationDatabase.psm1" -ErrorAction Stop
    Import-Module "$root/Modules/InstallationOrchestrator.psm1" -ErrorAction Stop
    Import-Module "$root/Modules/ApplicationDetection.psm1" -ErrorAction Stop
    Import-Module "$root/Modules/DeploymentPlanning.psm1" -ErrorAction Stop
    $null=Get-Command winget -ErrorAction Stop
    $package=ConvertTo-ProfileApplication -App (Get-ApplicationById -AppId '7Zip')
    if (Test-ApplicationInstalled -Application $package) { throw '7-Zip is already installed; restore the clean guest checkpoint first.' }
    $telnet=Get-WindowsOptionalFeature -Online -FeatureName TelnetClient -ErrorAction SilentlyContinue
    $telnetState=if ($telnet) { "$($telnet.State)" } else { 'Absent' }
    # A runner image is not ours: it may ship the feature enabled. It is thrown away afterwards.
    if ($hostedRunner -and $telnetState -eq 'Enabled') {
        $null=Disable-WindowsOptionalFeature -Online -FeatureName TelnetClient -NoRestart
        $telnetState="$((Get-WindowsOptionalFeature -Online -FeatureName TelnetClient).State)"
        Write-Warning "Telnet Client was enabled on the runner image; disabled before the run, now $telnetState."
    }
    $featureUsable=$telnetState -eq 'Disabled'
    if (-not $featureUsable -and -not $hostedRunner) { throw "Telnet Client must initially be disabled (state: $telnetState)." }
    $package | Add-Member SourceLock ([pscustomobject]@{Method='Winget';Identifier=$package.Sources.Winget;Version=$BaselineVersion})
    $feature=[pscustomobject]@{AppId='AcceptanceTelnet';Name='Acceptance Telnet Client';Priority=2;EnvironmentRestrictions=@();InstallMethod='WindowsFeature';Sources=[pscustomobject]@{Winget=$null;Chocolatey=$null;Store=$null;DirectUrl=$null};Detection=[pscustomobject]@{Method='WindowsFeature';Feature='TelnetClient'}}
    $planned=@($package)
    $installedState=@{'7Zip'=@{IsInstalled=$false;Version=$null}}
    if ($featureUsable) {
        $planned+=$feature
        $installedState['AcceptanceTelnet']=@{IsInstalled=$false;Version=$null}
    }
    $plan=New-DeploymentPlan -Applications $planned -InstalledState $installedState
    $planPath=Join-Path $reportDirectory 'acceptance-plan.json'
    if (Test-Path -LiteralPath $planPath) { throw 'Use a new report directory for each acceptance run.' }
    Save-DeploymentPlan $plan $planPath
    $plan=Invoke-DeploymentPlan -Path $planPath -Confirm:$false
    if (@($plan.Results | Where-Object Status -eq 'Succeeded').Count -ne $planned.Count) { throw 'Baseline installation failed; inspect acceptance-plan.json.' }
    if (-not (Test-Path -LiteralPath $SevenZipProgram)) { throw "7-Zip is reported installed but $SevenZipProgram is missing." }
    if ($featureUsable) { Assert-TelnetEnabled }
    $results.Add(@{Scenario='Install';Passed=$true;DeploymentId=$plan.DeploymentId})

    $beforeUpdate=Get-ApplicationsInstallationStatus -Applications @($package) -Refresh
    $beforeVersion=$beforeUpdate['7Zip'].Version
    if (-not $beforeVersion) { throw 'The baseline installed version could not be independently observed.' }

    $package.PSObject.Properties.Remove('SourceLock')
    $update=Install-Application -Application $package -ForceUpdate
    if (-not $update.Success) { throw 'Update was not demonstrated.' }
    $current=Get-ApplicationsInstallationStatus -Applications @($package) -Refresh
    if (-not $current['7Zip'].Version -or $current['7Zip'].Version -eq $beforeVersion) { throw 'The installed version did not change; update acceptance failed.' }
    $results.Add(@{Scenario='Update';Passed=$true;ObservedVersion=$current['7Zip'].Version})

    $plan=Undo-DeploymentPlan -Path $planPath -Confirm:$false
    $recovery=@(Get-DeploymentRecovery $plan)
    if (@($recovery | Where-Object Status -eq 'RolledBack').Count -ne 1) { throw 'The package was not rolled back.' }
    # An uninstaller may return before it has finished
    $deadline=(Get-Date).AddSeconds($UninstallTimeoutSeconds)
    while (@(Get-SevenZipTrace).Count -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
    $left=@(Get-SevenZipTrace)
    if ($left.Count) { throw "7-Zip is still present after the rollback: $($left -join ', ')" }
    if ($featureUsable) {
        if (@($recovery | Where-Object { $_.AppId -eq 'AcceptanceTelnet' -and -not $_.CanRollback }).Count -ne 1) {
            throw 'Partial rollback did not retain the unsupported feature.'
        }
        Assert-TelnetEnabled
        $results.Add(@{Scenario='PartialRollback';Passed=$true;Unsupported='AcceptanceTelnet'})
    } else {
        # Not run is not passed: the other scenarios still give their result
        $results.Add(@{Scenario='PartialRollback';Passed=$false;Message="Not run: Telnet Client state is $telnetState."})
    }

    # Register through the production scheduler; the guest-only launcher records its real identity.
    Import-Module "$root/Modules/ScheduledDeployment.psm1" -ErrorAction Stop
    $fixture=Join-Path $reportDirectory 'scheduled fixture'
    $null=New-Item -ItemType Directory -Path $fixture
    $receipt=Join-Path $fixture 'system.json'
    '{"Name":"Acceptance","Inherits":[],"Applications":[]}' | Set-Content -LiteralPath (Join-Path $fixture 'Acceptance.json')
    New-AcceptanceLauncherContent -ReceiptPath $receipt | Set-Content -LiteralPath (Join-Path $fixture 'Deploy-Win11Environment.ps1') -Encoding UTF8
    $module=Get-Module ScheduledDeployment
    $previous=& $module { $script:RepositoryRoot }
    try {
        & $module { param($path) $script:RepositoryRoot=$path } $fixture
        $task=New-ScheduledDeployment -ProfileName Acceptance -ProfileDirectories @($fixture) -ScheduledTime (Get-Date).AddDays(1) -Confirm:$false
        $taskFolder = & $module { $script:TaskFolder }
        Start-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder
        $deadline=(Get-Date).AddSeconds($ScheduledTaskTimeoutSeconds)
        while (-not (Test-Path -LiteralPath $receipt) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
        Get-ScheduledTaskInfo -TaskName $task.TaskName -TaskPath $taskFolder |
            Select-Object LastRunTime, LastTaskResult, NextRunTime |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $reportDirectory 'scheduled-task-info.json') -Encoding UTF8
        $actual=Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
        if ($actual.Identity -ne 'S-1-5-18' -or -not $actual.ProfileExists) { throw 'SYSTEM execution or profile snapshot failed.' }
        if ($actual.LauncherDirectory -ne $task.EnginePath -or (Split-Path $actual.ProfilePath -Parent) -ne (Split-Path $task.EnginePath -Parent)) {
            throw 'SYSTEM did not run the protected engine copy with its profile snapshot.'
        }
        $results.Add(@{Scenario='ScheduledSystem';Passed=$true;Identity=$actual.Identity})
    } finally { & $module { param($path) $script:RepositoryRoot=$path } $previous }
} catch {
    $results.Add(@{Scenario='AcceptanceFailure';Passed=$false;Message=$_.Exception.Message})
} finally {
    if ($task) { Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder -Confirm:$false }
    @{Computer=$env:COMPUTERNAME;Model=$system.Model;Root=$root;RootVersion=$rootVersion;At=[datetime]::UtcNow.ToString('o');Passed=(@($results | Where-Object { -not $_.Passed }).Count -eq 0 -and $results.Count -eq 4);Results=$results.ToArray()} |
        ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
}
if (@($results | Where-Object { -not $_.Passed }).Count) { exit 1 }
# Explicit, so that a caller never reads the exit code of an earlier native command
exit 0

