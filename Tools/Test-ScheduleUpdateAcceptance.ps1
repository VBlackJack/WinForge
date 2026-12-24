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
<#
.SYNOPSIS
    Updates schedules made by the previous release with the release under test, on a disposable
    machine only.
.DESCRIPTION
    The previous release, in its own folder and its own process, makes a daily schedule whose time
    of day has just passed, a weekly one that is disabled, and a spare one for the refusals. The
    release under test, in another folder, lists them, updates the first two with
    Update-ScheduledDeployment and refuses the others. Neither updated task may start by itself;
    the daily one is then started and must install its application as SYSTEM.
.PARAMETER ExpectedComputerName
    Name of the disposable machine: a VMware guest or a GitHub-hosted runner.
.PARAMETER PreviousRootPath
    Root of the extracted previous release.
.PARAMETER RootPath
    Root of the extracted release under test.
.PARAMETER ReportDirectory
    Receives the JSON report, the summary, the answer of the previous release and the logs of the
    SYSTEM run.
.PARAMETER IdentityPath
    The package-identity.json written by Expand-DownloadedRelease.ps1, repeated in the report.
.PARAMETER RunTimeoutSeconds
    Longest wait for the run of the updated task.
.PARAMETER NoRunWaitSeconds
    How long the updated tasks are watched. The Task Scheduler starts a missed task 10 minutes
    after the fact, so a shorter wait would prove nothing.
.PARAMETER PreviousTimeoutSeconds
    Longest wait for the process of the previous release.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$ExpectedComputerName,
    # Empty is refused: a variable that was not set must not select this checkout
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$PreviousRootPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$RootPath,
    [Parameter(Mandatory)][string]$ReportDirectory,
    [string]$IdentityPath,
    [ValidateRange(60, 3600)][int]$RunTimeoutSeconds = 900,
    [ValidateRange(630, 1800)][int]$NoRunWaitSeconds = 660,
    [ValidateRange(60, 1800)][int]$PreviousTimeoutSeconds = 600
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# Exit codes of native commands are read, not terminating errors
$PSNativeCommandUseErrorActionPreference = $false

$ScheduleProfileName = 'ScheduleUpdateAcceptance'
# One light application, installed for all users, that the image of the runner does not have
$ApplicationId = 'KeePass'
$ApplicationName = 'KeePass'
$ApplicationFile = 'KeePass Password Safe 2\KeePass.exe'
$ApplicationUninstallName = 'KeePass Password Safe*'
$PastStartMinutes = 15
# Days after today: the weekly schedule is never due while this script runs
$WeeklyDayOffsets = @(2, 4)
$PollSeconds = 5
# The start time in the request: an ISO text would come out of PowerShell 7's JSON as a date
$RequestTimeFormat = 'yyyyMMddHHmmss'
$SystemSid = 'S-1-5-18'
$TrustedSids = @('S-1-5-18', 'S-1-5-32-544')
$LocalServiceAccount = 'NT AUTHORITY\LOCALSERVICE'
# Write data, append, write attributes, delete child, delete, change rights, take ownership, generic
$WriteRightsMask = 0x500D0156
# SCHED_S_TASK_HAS_NOT_RUN
$NeverRunResult = 267011
$PendingTaskResults = @(267009, 267011, 267045)
$EngineLauncher = 'Deploy-Win11Environment.ps1'
# Written by each release for its own schedules: not part of the release
$SavedSchedulesFile = 'Config\scheduled-deployments.json'
$DeploymentTaskPrefix = 'WinForge_Deployment_'
$ReportTitle = '## Release acceptance: update of a schedule of the previous release'
$ReportName = 'schedule-update-acceptance.json'
$MachineUninstallKeys = @(
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

# The guard, the report and the waits are those of the scheduled acceptance, read from its source
$SharedFunctions = @(
    'Test-ScheduledAcceptanceHost', 'Test-ScheduledRunEnded', 'Wait-ScheduledRun', 'Get-ApplicationLogOutcome',
    'Assert-InstalledAsReported', 'Assert-RunSucceeded', 'Get-UninstallEntry', 'Get-LogProblemLine',
    'New-ScheduledAcceptanceReport', 'ConvertTo-ScheduledSummary', 'Group-ArchiveWarning', 'Invoke-ScheduledCheck',
    'Test-ScheduledAcceptancePassed'
)
$sharedPath = Join-Path $PSScriptRoot 'Test-ScheduledAcceptance.ps1'
$sharedAst = [System.Management.Automation.Language.Parser]::ParseFile($sharedPath, [ref]$null, [ref]$null)
$sharedSource = foreach ($wanted in $SharedFunctions) {
    $definition = $sharedAst.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
        }, $true)
    if (-not $definition) { throw "Function not found in ${sharedPath}: $wanted" }
    $definition.Extent.Text
}
. ([scriptblock]::Create($sharedSource -join "`n"))

function ConvertTo-UpdateSummary {
    [OutputType([string])]
    param([Parameter(Mandatory)]$Report)
    $lines = @(ConvertTo-ScheduledSummary -Report $Report)
    $lines[0] = $ReportTitle
    $lines
}

function Save-ScheduledAcceptanceReport {
    # Called by Invoke-ScheduledCheck, under the names of this acceptance
    param([Parameter(Mandatory)]$Report)
    if (-not $Report.Directory) { return }
    $Report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Report.Directory $ReportName) -Encoding utf8
    ConvertTo-UpdateSummary -Report $Report | Set-Content -LiteralPath (Join-Path $Report.Directory 'summary.md') -Encoding utf8
}

function Get-PreviousReleaseDriverCode {
    # Run by another process, so that nothing of the previous release stays loaded here
    [OutputType([string])]
    param()
    @'
param([Parameter(Mandatory)][string]$RequestPath, [Parameter(Mandatory)][string]$ReceiptPath)
$ErrorActionPreference = 'Stop'
$answer = [ordered]@{ Schedules = @(); Error = $null }
try {
    $request = Get-Content -LiteralPath $RequestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Import-Module (Join-Path $request.Root 'Modules\ScheduledDeployment.psm1') -ErrorAction Stop
    $command = Get-Command New-ScheduledDeployment -ErrorAction SilentlyContinue
    if (-not $command) { throw 'The previous release cannot make a schedule by command line.' }
    foreach ($item in @($request.Schedules)) {
        $days = @($item.Days | Where-Object { $_ })
        if (-not $command.Parameters.ContainsKey('DaysOfWeek')) { $days = @() }
        $arguments = @{
            ProfileName = $request.ProfileName
            ProfileDirectories = @($request.ProfileDirectories)
            ScheduledTime = [datetime]::ParseExact($item.Time, $request.TimeFormat, [cultureinfo]::InvariantCulture)
            TriggerType = $item.TriggerType
            Confirm = $false
        }
        if ($days.Count) { $arguments.DaysOfWeek = [string[]]$days }
        $made = @(New-ScheduledDeployment @arguments)[-1]
        if ($item.Disabled) { $null = Disable-ScheduledDeployment -Id $made.Id }
        $answer.Schedules += [ordered]@{ Key = $item.Key; Id = $made.Id; TaskName = $made.TaskName; EngineVersion = $made.EngineVersion; EnginePath = $made.EnginePath; Days = $days }
    }
} catch {
    $answer.Error = $_.Exception.Message
}
$answer | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ReceiptPath -Encoding utf8
'@
}

function New-PreviousReleaseRequest {
    # The past time of day of all three schedules; the weekly and the spare one are disabled
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$ProfileName,
        [Parameter(Mandatory)][string[]]$ProfileDirectories,
        [Parameter(Mandatory)][datetime]$Start,
        [Parameter(Mandatory)][int[]]$DayOffset,
        [Parameter(Mandatory)][datetime]$Today,
        [Parameter(Mandatory)][string]$TimeFormat
    )
    $time = $Start.ToString($TimeFormat, [cultureinfo]::InvariantCulture)
    $days = @($DayOffset | ForEach-Object { "$($Today.AddDays($_).DayOfWeek)" })
    [ordered]@{
        Root = $Root
        ProfileName = $ProfileName
        ProfileDirectories = $ProfileDirectories
        TimeFormat = $TimeFormat
        Schedules = @(
            [ordered]@{ Key = 'Daily'; TriggerType = 'Daily'; Time = $time; Days = @(); Disabled = $false }
            [ordered]@{ Key = 'Weekly'; TriggerType = 'Weekly'; Time = $time; Days = $days; Disabled = $true }
            [ordered]@{ Key = 'Spare'; TriggerType = 'Daily'; Time = $time; Days = @(); Disabled = $true }
        )
    }
}

function Assert-SameDay {
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Actual,
        [AllowNull()][AllowEmptyCollection()][object[]]$Expected
    )
    $said = (@($Actual | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object) -join ', ')
    $wanted = (@($Expected | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object) -join ', ')
    if ($said -ne $wanted) { throw "Days '$said', expected '$wanted'." }
    "days: $(if ($said) { $said } else { 'none' })"
}

function Assert-ScheduleListed {
    # What the release under test says of a schedule of the previous one
    [OutputType([string])]
    param(
        [AllowNull()]$Deployment,
        [Parameter(Mandatory)][string]$TriggerType,
        [Parameter(Mandatory)][datetime]$Start,
        [AllowEmptyCollection()][object[]]$Day = @()
    )
    if (-not $Deployment) { throw 'The schedule is not listed.' }
    if (-not $Deployment.PSObject.Properties['EngineOutdated']) { throw 'The listing has no EngineOutdated property.' }
    if (-not $Deployment.EngineOutdated) { throw 'Not listed as EngineOutdated.' }
    if ($Deployment.NeedsRecreation) { throw "Listed as to be created again: $($Deployment.RecreationReason)" }
    if ($Deployment.TriggerType -ne $TriggerType) { throw "Type '$($Deployment.TriggerType)', expected '$TriggerType'." }
    $read = $Deployment.ScheduledTime.ToString('HH:mm', [cultureinfo]::InvariantCulture)
    $wanted = $Start.ToString('HH:mm', [cultureinfo]::InvariantCulture)
    if ($read -ne $wanted) { throw "Time of day $read, expected $wanted." }
    $days = if ($Day.Count) { Assert-SameDay -Actual @($Deployment.Options['DaysOfWeek']) -Expected $Day } else { 'no days' }
    "outdated, $TriggerType at $read, $days"
}

function Assert-FutureStart {
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$StartBoundary,
        [Parameter(Mandatory)][datetime]$Original,
        [Parameter(Mandatory)][datetime]$Now
    )
    if (-not $StartBoundary) { throw 'The task has no start time.' }
    $start = [datetime]::Parse($StartBoundary, [cultureinfo]::InvariantCulture)
    if ($start -le $Now) { throw "The task starts in the past: $StartBoundary" }
    $read = $start.ToString('HH:mm', [cultureinfo]::InvariantCulture)
    $wanted = $Original.ToString('HH:mm', [cultureinfo]::InvariantCulture)
    if ($read -ne $wanted) { throw "Time of day $read, expected $wanted." }
    "starts $StartBoundary"
}

function Get-UnsafeAccessLine {
    # Who, besides SYSTEM and Administrators, owns or may change an item
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Security.AccessControl.RawSecurityDescriptor]$Descriptor,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$TrustedSid,
        [Parameter(Mandatory)][int]$WriteMask
    )
    if ($TrustedSid -notcontains "$($Descriptor.Owner)") { "$Path is owned by $($Descriptor.Owner)" }
    if ($null -eq $Descriptor.DiscretionaryAcl) { "$Path has no access list"; return }
    foreach ($entry in $Descriptor.DiscretionaryAcl) {
        if ("$($entry.AceQualifier)" -ne 'AccessAllowed') { continue }
        if ($TrustedSid -contains "$($entry.SecurityIdentifier)") { continue }
        if ($entry.AccessMask -band $WriteMask) { "$Path may be changed by $($entry.SecurityIdentifier)" }
    }
}

function Get-EngineDifferenceLine {
    # What the engine copy lacks, holds in another version, or holds in addition
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Engine,
        [Parameter(Mandatory)][string[]]$Folder,
        [Parameter(Mandatory)][string]$Launcher,
        [Parameter(Mandatory)][string[]]$Ignored
    )
    $sourceRoot = (Get-Item -LiteralPath $Source -Force).FullName.TrimEnd('\')
    $engineRoot = (Get-Item -LiteralPath $Engine -Force).FullName.TrimEnd('\')
    $expected = @(Get-Item -LiteralPath (Join-Path $sourceRoot $Launcher) -Force)
    foreach ($name in $Folder) {
        $path = Join-Path $sourceRoot $name
        if (Test-Path -LiteralPath $path -PathType Container) { $expected += @(Get-ChildItem -LiteralPath $path -Recurse -File -Force) }
    }
    $known = @{}
    foreach ($file in $expected) {
        $relative = $file.FullName.Substring($sourceRoot.Length + 1)
        if ($Ignored -contains $relative) { continue }
        $known[$relative] = $true
        $copy = Join-Path $engineRoot $relative
        if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) { "missing: $relative" }
        elseif ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash) { "differs: $relative" }
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $engineRoot -Recurse -File -Force)) {
        $relative = $file.FullName.Substring($engineRoot.Length + 1)
        if ($Ignored -notcontains $relative -and -not $known.ContainsKey($relative)) { "added: $relative" }
    }
}

function Assert-NoLine {
    # Passes with the given text when the list of problems is empty
    [OutputType([string])]
    param([AllowNull()][AllowEmptyCollection()][string[]]$Line, [Parameter(Mandatory)][string]$Then)
    $found = @($Line | Where-Object { $_ })
    if ($found.Count) { throw "$($found.Count) problems: $(@($found | Select-Object -First 5) -join '; ')" }
    $Then
}

function Assert-TaskSet {
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][string[]]$Actual,
        [AllowEmptyCollection()][string[]]$Expected
    )
    $difference = @(Compare-Object -ReferenceObject @($Expected | Sort-Object) -DifferenceObject @($Actual | Sort-Object))
    if ($difference.Count) {
        throw "Tasks of the folder differ: $(($difference | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }) -join '; ')"
    }
    "tasks: $(@($Actual | Sort-Object) -join ', ')"
}

function Get-ExpectedRefusal {
    # The message of the package under test for one reason of refusal
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Locale,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Id
    )
    $Locale.scheduledDeployment.update.$Key.Replace('{Id}', $Id)
}

function Assert-UpdateRefused {
    # Update must throw for the expected reason and leave everything State describes as it was.
    # Any other error, a defect of the product included, is a failure
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][scriptblock]$Update,
        [Parameter(Mandatory)][scriptblock]$State,
        [Parameter(Mandatory)][string]$Expected
    )
    $before = @(& $State) -join "`n"
    $refusal = $null
    try {
        $null = & $Update
    } catch {
        $refusal = $_.Exception.Message
    }
    if ($null -eq $refusal) { throw 'The update was accepted.' }
    if ($refusal -cne $Expected) { throw "Refused for another reason: '$refusal', expected '$Expected'." }
    if ((@(& $State) -join "`n") -cne $before) { throw "Refused ($refusal), but something changed." }
    "refused, nothing changed: $refusal"
}

function Assert-NotStarted {
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$State,
        [long]$LastTaskResult,
        [Parameter(Mandatory)][long]$NeverRun
    )
    if ($State -in 'Running', 'Queued' -or $LastTaskResult -ne $NeverRun) {
        throw "The task has started by itself: state $State, last result $LastTaskResult."
    }
    "never run, state $State"
}

function Invoke-PreviousRelease {
    # Returns the answer of the driver; the process is stopped when it does not end in time
    param(
        [Parameter(Mandatory)]$Request,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][int]$TimeoutSeconds
    )
    $driver = Join-Path $Directory 'previous-release-driver.ps1'
    $requestPath = Join-Path $Directory 'previous-release-request.json'
    $receiptPath = Join-Path $Directory 'previous-release-answer.json'
    Set-Content -LiteralPath $driver -Value (Get-PreviousReleaseDriverCode) -Encoding utf8
    $Request | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $requestPath -Encoding utf8
    $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$driver`" -RequestPath `"$requestPath`" -ReceiptPath `"$receiptPath`""
    $process = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $arguments -PassThru -NoNewWindow `
        -RedirectStandardOutput (Join-Path $Directory 'previous-release-output.txt') `
        -RedirectStandardError (Join-Path $Directory 'previous-release-error.txt')
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        $process.Kill()
        throw "The previous release did not end within $TimeoutSeconds seconds."
    }
    if (-not (Test-Path -LiteralPath $receiptPath)) { throw 'The previous release gave no answer.' }
    Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
}

$system = Get-CimInstance Win32_ComputerSystem
if (-not (Test-ScheduledAcceptanceHost -ComputerName $env:COMPUTERNAME -ExpectedComputerName $ExpectedComputerName -Model $system.Model `
            -GitHubActions $env:GITHUB_ACTIONS -RunnerEnvironment $env:RUNNER_ENVIRONMENT)) {
    throw 'Acceptance requires the explicitly named disposable VMware guest or GitHub-hosted runner.'
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run acceptance elevated inside the guest.' }
if (-not $PSCmdlet.ShouldProcess($ExpectedComputerName, "Schedule $ApplicationName with the previous release, update it and run it as SYSTEM")) { return }

$root = (Resolve-Path -LiteralPath $RootPath).Path
$previousRoot = (Resolve-Path -LiteralPath $PreviousRootPath).Path
$reportRoot = (New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
$identity = if ($IdentityPath) { Get-Content -LiteralPath $IdentityPath -Raw -Encoding UTF8 | ConvertFrom-Json }
$report = New-ScheduledAcceptanceReport -Directory $reportRoot -Identity $identity
$programPath = Join-Path $env:ProgramW6432 $ApplicationFile
$systemProfile = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$SystemSid").ProfileImagePath)
$systemLogDirectory = Join-Path $systemProfile 'AppData\Local\WinForge\Logs'
$logCopy = Join-Path $reportRoot 'system-logs'
$userProfiles = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinForge\Profiles'
$profilePath = Join-Path $userProfiles "$ScheduleProfileName.json"

function Copy-SystemLog {
    if (-not (Test-Path -LiteralPath $systemLogDirectory)) { return }
    $null = New-Item -ItemType Directory -Force -Path $logCopy
    # A log that is being written may refuse a copy: the next pass takes it
    Copy-Item -Path (Join-Path $systemLogDirectory '*') -Destination $logCopy -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-DeploymentLog {
    @(Get-ChildItem -LiteralPath $systemLogDirectory -Filter 'deployment_*.log' -ErrorAction SilentlyContinue | Sort-Object Name)
}

function Get-FolderTaskName {
    @(Get-ScheduledTask -TaskPath $taskFolder -ErrorAction SilentlyContinue | ForEach-Object TaskName)
}

function Get-ProtectedName {
    @(Get-ChildItem -LiteralPath $protectedRoot -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object Name)
}

function Get-TaskState {
    # Everything a refused update must leave as it was
    param([Parameter(Mandatory)][string]$TaskName)
    Export-ScheduledTask -TaskName $TaskName -TaskPath $taskFolder
    Get-FolderTaskName | Sort-Object
    Get-ProtectedName | Sort-Object
}

function Get-KeptProfileHash {
    param([Parameter(Mandatory)][string]$Id)
    (Get-FileHash -LiteralPath (Join-Path (Join-Path $protectedRoot $Id) "$ScheduleProfileName.json")).Hash
}

function Invoke-ScheduleUpdate {
    # Updates one schedule and records what was there before
    param([Parameter(Mandatory)]$Old)
    $namesBefore = @(Get-FolderTaskName)
    $result = [pscustomobject]@{ Old = $Old; New = $null; Error = $null; Expected = @(); NamesAfter = @(); ProfileHash = $null }
    try {
        $result.ProfileHash = Get-KeptProfileHash -Id $Old.Id
        $answer = @(Update-ScheduledDeployment -Id $Old.Id)
        if ($answer.Count -ne 1) { throw "Update returned $($answer.Count) objects, not one." }
        $result.New = $answer[0]
        $result.Expected = @($namesBefore | Where-Object { $_ -ne $Old.TaskName }) + $result.New.TaskName
    } catch {
        $result.Error = $_.Exception.Message
    }
    # Read now: the next update changes the folder again
    $result.NamesAfter = @(Get-FolderTaskName)
    $result
}

function Test-UpdatedSchedule {
    # Records the checks that both updates share
    param([Parameter(Mandatory)]$Update, [Parameter(Mandatory)][string]$Label, [Parameter(Mandatory)][datetime]$Start, [Parameter(Mandatory)][string]$State)
    Invoke-ScheduledCheck $report "$Label update replaces the task by one with a new id" {
        if (-not $Update.New) { throw "The update failed: $($Update.Error)" }
        if ($Update.New.Id -eq $Update.Old.Id) { throw "The id is unchanged: $($Update.New.Id)" }
        Assert-TaskSet -Actual $Update.NamesAfter -Expected $Update.Expected
    }
    if (-not $Update.New) { return }
    $task = Get-ScheduledTask -TaskName $Update.New.TaskName -TaskPath $taskFolder
    Invoke-ScheduledCheck $report "$Label update leaves the task $State, run by SYSTEM" {
        if ("$($task.State)" -ne $State) { throw "State $($task.State), expected $State." }
        if ($task.Principal.UserId -notin 'SYSTEM', $SystemSid) { throw "Account of the task: $($task.Principal.UserId)" }
        "$($task.State), $($task.Principal.UserId)"
    }
    Invoke-ScheduledCheck $report "$Label update starts in the future at the same time of day" {
        Assert-FutureStart -StartBoundary @($task.Triggers)[0].StartBoundary -Original $Start -Now (Get-Date)
    }
    Invoke-ScheduledCheck $report "$Label update carries the engine of the release under test" {
        $engine = $Update.New.EnginePath
        $version = (Get-Content -LiteralPath (Join-Path $engine 'Config\version.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Version
        if ($Update.New.EngineVersion -ne $packageVersion -or $version -ne $packageVersion) {
            throw "Version '$($Update.New.EngineVersion)' in the answer, '$version' in the folder, expected '$packageVersion'."
        }
        Assert-NoLine -Line @(Get-EngineDifferenceLine -Source $root -Engine $engine -Folder $engineFolders -Launcher $EngineLauncher -Ignored $SavedSchedulesFile) `
            -Then "version $version, every file of the release"
    }
    Invoke-ScheduledCheck $report "$Label update keeps the folder protected" {
        $directory = Join-Path $protectedRoot $Update.New.Id
        $items = @(Get-Item -LiteralPath $directory -Force) + @(Get-ChildItem -LiteralPath $directory -Recurse -Force)
        $unsafe = foreach ($item in $items) {
            $bytes = (Get-Acl -LiteralPath $item.FullName).GetSecurityDescriptorBinaryForm()
            Get-UnsafeAccessLine -Descriptor ([System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)) -Path $item.FullName `
                -TrustedSid $TrustedSids -WriteMask $WriteRightsMask
        }
        Assert-NoLine -Line @($unsafe) -Then "$($items.Count) items owned and writable by SYSTEM and Administrators only"
    }
    Invoke-ScheduledCheck $report "$Label update keeps the profile of the schedule, not the edited one" {
        if ((Get-KeptProfileHash -Id $Update.New.Id) -ne $Update.ProfileHash) { throw 'The kept profile is not the one of the old schedule.' }
        'same content as before the update'
    }
    Invoke-ScheduledCheck $report "$Label update removes the old folder" {
        $old = Join-Path $protectedRoot $Update.Old.Id
        if (Test-Path -LiteralPath $old) { throw "Still there: $old" }
        "removed $old"
    }
}

$taskFolder = $null
$protectedRoot = $null
$tasksBefore = @()
$foldersBefore = @()
# Cleanup removes what appeared since: nothing before this baseline is known
$baselineTaken = $false
$profileWritten = $false
try {
    Import-Module (Join-Path $root 'Modules\ScheduledDeployment.psm1') -ErrorAction Stop
    $module = Get-Module ScheduledDeployment
    $taskFolder = & $module { $script:TaskFolder }
    $protectedRoot = & $module { $script:ProfileSnapshotRoot }
    $engineFolders = @(& $module { $script:EngineFolders })
    $tasksBefore = @(Get-FolderTaskName)
    $foldersBefore = @(Get-ProtectedName)
    $baselineTaken = $true
    $locale = Get-Content -LiteralPath (Join-Path $root 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $text = @{ completed = $locale.install.completed; failed = $locale.install.failed; already_installed = $locale.install.already_installed }
    $packageVersion = (Get-Content -LiteralPath (Join-Path $root 'Config\version.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Version
    $previousVersion = (Get-Content -LiteralPath (Join-Path $previousRoot 'Config\version.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Version
    $report.Measurements['Previous release'] = $previousVersion
    $report.Measurements['Release under test'] = $packageVersion
    if ($previousVersion -eq $packageVersion) { throw "Both folders hold version ${packageVersion}: nothing would be outdated." }

    Invoke-ScheduledCheck $report "$ApplicationName is absent before the run" {
        $entries = @(Get-UninstallEntry -Name $ApplicationUninstallName -Key $MachineUninstallKeys)
        if ((Test-Path -LiteralPath $programPath) -or $entries.Count) { throw "Already present: $programPath $($entries -join ', ')" }
        "absent: $programPath"
    }

    $defaultProfiles = Join-Path $previousRoot 'Profiles\Defaults'
    if (-not (Test-Path -LiteralPath $defaultProfiles -PathType Container)) { $defaultProfiles = Join-Path $previousRoot 'Profiles' }
    $null = New-Item -ItemType Directory -Force -Path $userProfiles
    if (Test-Path -LiteralPath $profilePath) { throw "The profile already exists: $profilePath" }
    $scheduleProfile = [ordered]@{
        Name = $ScheduleProfileName
        Description = 'Schedule update acceptance'
        Version = '1.0.0'
        Inherits = @()
        Applications = @($ApplicationId)
    }
    $scheduleProfile | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $profilePath -Encoding utf8
    $profileWritten = $true

    $now = Get-Date
    # Whole minutes, as the time of day is compared
    $start = $now.AddMinutes(-$PastStartMinutes)
    $start = $start.AddTicks( - ($start.Ticks % [timespan]::TicksPerMinute))
    $request = New-PreviousReleaseRequest -Root $previousRoot -ProfileName $ScheduleProfileName -ProfileDirectories @($userProfiles, $defaultProfiles) `
        -Start $start -DayOffset $WeeklyDayOffsets -Today $now -TimeFormat $RequestTimeFormat
    $answer = Invoke-PreviousRelease -Request $request -Directory $reportRoot -TimeoutSeconds $PreviousTimeoutSeconds
    Invoke-ScheduledCheck $report 'The previous release makes the three schedules by command line' {
        if ($answer.Error) { throw $answer.Error }
        if (@($answer.Schedules).Count -ne 3) { throw "$(@($answer.Schedules).Count) schedules made." }
        $made = @(@($answer.Schedules | Where-Object Key -EQ 'Weekly')[0].Days)
        if ($made.Count -ne $WeeklyDayOffsets.Count) { throw "The weekly schedule has $($made.Count) days, not $($WeeklyDayOffsets.Count)." }
        "$((@($answer.Schedules) | ForEach-Object { "$($_.Key) $($_.Id)" }) -join ', '), start $($start.ToString('s'))"
    }
    if ($answer.Error -or @($answer.Schedules).Count -ne 3) { throw 'The schedules of the previous release are needed for every other check.' }
    $old = @{}
    foreach ($item in $answer.Schedules) { $old[$item.Key] = $item }
    $weeklyDays = @($old.Weekly.Days)

    # The profile is edited since: the update must keep the copy of the schedule
    $scheduleProfile.Description = 'Schedule update acceptance, edited after the schedules were made'
    $scheduleProfile | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $profilePath -Encoding utf8

    $listed = @(Get-ScheduledDeployment)
    Invoke-ScheduledCheck $report 'The settings of the old schedules are not in the folder under test' {
        $saved = Join-Path $root $SavedSchedulesFile
        if (Test-Path -LiteralPath $saved) {
            $content = Get-Content -LiteralPath $saved -Raw -Encoding UTF8
            foreach ($item in $old.Values) { if ($content -match $item.Id) { throw "$($item.Id) is in $saved" } }
        }
        'saved only by the previous release'
    }
    Invoke-ScheduledCheck $report 'The daily schedule is listed as outdated with its type and time' {
        Assert-ScheduleListed -Deployment ($listed | Where-Object Id -EQ $old.Daily.Id | Select-Object -First 1) -TriggerType 'Daily' -Start $start
    }
    Invoke-ScheduledCheck $report 'The weekly schedule is listed as outdated with its type, days and time' {
        Assert-ScheduleListed -Deployment ($listed | Where-Object Id -EQ $old.Weekly.Id | Select-Object -First 1) -TriggerType 'Weekly' -Start $start -Day $weeklyDays
    }
    Invoke-ScheduledCheck $report 'The spare schedule is listed as outdated' {
        Assert-ScheduleListed -Deployment ($listed | Where-Object Id -EQ $old.Spare.Id | Select-Object -First 1) -TriggerType 'Daily' -Start $start
    }
    $oldInfo = Get-ScheduledTaskInfo -TaskName $old.Daily.TaskName -TaskPath $taskFolder
    $report.Measurements['Last result of the old daily task before its update'] = "$($oldInfo.LastTaskResult) ($NeverRunResult is never run)"

    $logsBefore = @(Get-DeploymentLog | ForEach-Object Name)
    $daily = Invoke-ScheduleUpdate -Old $old.Daily
    $weekly = Invoke-ScheduleUpdate -Old $old.Weekly
    $noRun = [Diagnostics.Stopwatch]::StartNew()

    Test-UpdatedSchedule -Update $daily -Label 'The daily' -Start $start -State 'Ready'
    Test-UpdatedSchedule -Update $weekly -Label 'The weekly' -Start $start -State 'Disabled'
    Invoke-ScheduledCheck $report 'The weekly update keeps the days' {
        if (-not $weekly.New) { throw "The update failed: $($weekly.Error)" }
        $listedNew = Get-ScheduledDeployment -Id $weekly.New.Id | Select-Object -First 1
        Assert-SameDay -Actual @($listedNew.Options['DaysOfWeek']) -Expected $weeklyDays
    }

    # Refusals, during the wait
    Invoke-ScheduledCheck $report 'An up to date schedule is not updated' {
        if (-not $daily.New) { throw "The update failed: $($daily.Error)" }
        Assert-UpdateRefused -Update { Update-ScheduledDeployment -Id $daily.New.Id } -State { Get-TaskState -TaskName $daily.New.TaskName } `
            -Expected (Get-ExpectedRefusal -Locale $locale -Key 'upToDate' -Id $daily.New.Id)
    }
    # The spare keeps its genuine outdated folder: only the change to its task can refuse it
    $spareName = $old.Spare.TaskName
    $spareFolder = Join-Path (Join-Path $protectedRoot $old.Spare.Id) 'Engine'
    $spareXml = Export-ScheduledTask -TaskName $spareName -TaskPath $taskFolder
    $genuine = @((Get-ScheduledTask -TaskName $spareName -TaskPath $taskFolder).Actions)[0]
    $commandPrompt = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
    $tampering = @(
        @{ Label = 'run by another account'; Reason = 'changed'; Change = {
                $account = New-ScheduledTaskPrincipal -UserId $LocalServiceAccount -LogonType ServiceAccount
                $null = Set-ScheduledTask -TaskName $spareName -TaskPath $taskFolder -Principal $account
            }
        }
        @{ Label = 'with another launcher'; Reason = 'unprotected'; Change = {
                $argument = $genuine.Arguments.Replace('Start-ScheduledRun.ps1', 'Other-Run.ps1')
                $action = New-ScheduledTaskAction -Execute $genuine.Execute -Argument $argument -WorkingDirectory $genuine.WorkingDirectory
                $null = Set-ScheduledTask -TaskName $spareName -TaskPath $taskFolder -Action $action
            }
        }
        # An action outside the engine folder: the engine calls the whole task unprotected
        @{ Label = 'with a second action'; Reason = 'unprotected'; Change = {
                $extra = New-ScheduledTaskAction -Execute $commandPrompt -Argument '/c exit 0'
                $null = Set-ScheduledTask -TaskName $spareName -TaskPath $taskFolder -Action $genuine, $extra
            }
        }
        @{ Label = 'started at the logon of one user'; Reason = 'changed'; Change = {
                $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
                $null = Set-ScheduledTask -TaskName $spareName -TaskPath $taskFolder -Trigger $trigger
            }
        }
    )
    foreach ($case in $tampering) {
        Invoke-ScheduledCheck $report "An outdated schedule $($case.Label) is not updated" {
            if (-not (Test-Path -LiteralPath $spareFolder)) { throw "The folder of the spare schedule is gone: $spareFolder" }
            # Each case starts from the genuine task, whatever the one before left
            $null = Register-ScheduledTask -TaskName $spareName -TaskPath $taskFolder -Xml $spareXml -Force
            & $case.Change
            Assert-UpdateRefused -Update { Update-ScheduledDeployment -Id $old.Spare.Id } -State { Get-TaskState -TaskName $spareName } `
                -Expected (Get-ExpectedRefusal -Locale $locale -Key $case.Reason -Id $old.Spare.Id)
        }
    }
    # Added by hand, without a folder of their own. No trigger: they never start
    $byHand = @(
        @{ Label = 'shaped like a schedule but without its folder'; Reason = 'upToDate'; Shaped = $true }
        @{ Label = 'that starts another program'; Reason = 'unprotected'; Shaped = $false }
    )
    foreach ($case in $byHand) {
        Invoke-ScheduledCheck $report "A task added by hand $($case.Label) is not updated" {
            $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
            $directory = Join-Path $protectedRoot $id
            $name = "$DeploymentTaskPrefix$id"
            $action = if ($case.Shaped) {
                New-ScheduledTaskAction -Execute (Get-Process -Id $PID).Path -WorkingDirectory (Join-Path $directory 'Engine') `
                    -Argument "-NoProfile -File `"$(Join-Path $directory 'Start-ScheduledRun.ps1')`""
            } else {
                New-ScheduledTaskAction -Execute $commandPrompt -Argument '/c exit 0'
            }
            $account = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount
            $null = Register-ScheduledTask -TaskName $name -TaskPath $taskFolder -Action $action -Principal $account
            Assert-UpdateRefused -Update { Update-ScheduledDeployment -Id $id } -State { Get-TaskState -TaskName $name } `
                -Expected (Get-ExpectedRefusal -Locale $locale -Key $case.Reason -Id $id)
        }
    }
    try {
        $service = New-Object -ComObject 'Schedule.Service'
        $service.Connect()
        # Owner, group and access list
        $report.Measurements['Access list of the task folder'] = $service.GetFolder($taskFolder.TrimEnd('\')).GetSecurityDescriptor(7)
    } catch {
        $report.Measurements['Access list of the task folder'] = "not measured: $($_.Exception.Message)"
    }
    $report.Notes.Add('Whether a standard user can add a task in that folder is not tried: no acceptance script creates an account.')

    while ($noRun.Elapsed.TotalSeconds -lt $NoRunWaitSeconds) { Start-Sleep -Seconds $PollSeconds }
    $report.Measurements['Watched for a start by itself'] = "$([int]$noRun.Elapsed.TotalSeconds) seconds after the last update"
    foreach ($update in @(@{ Label = 'daily'; Value = $daily }, @{ Label = 'weekly'; Value = $weekly })) {
        Invoke-ScheduledCheck $report "The updated $($update.Label) task has not started by itself" {
            if (-not $update.Value.New) { throw "The update failed: $($update.Value.Error)" }
            $name = $update.Value.New.TaskName
            $info = Get-ScheduledTaskInfo -TaskName $name -TaskPath $taskFolder
            Assert-NotStarted -State "$((Get-ScheduledTask -TaskName $name -TaskPath $taskFolder).State)" -LastTaskResult $info.LastTaskResult -NeverRun $NeverRunResult
        }
    }
    Invoke-ScheduledCheck $report 'No deployment ran during the updates and the wait' {
        $new = @(Get-DeploymentLog | Where-Object { $logsBefore -notcontains $_.Name } | ForEach-Object Name)
        Assert-NoLine -Line $new -Then "no new log in $systemLogDirectory"
    }

    $run = $null
    $lines = @()
    if ($daily.New) {
        $known = @(Get-DeploymentLog | ForEach-Object Name)
        $startedAt = Get-Date
        Start-ScheduledDeployment -Id $daily.New.Id
        $run = Wait-ScheduledRun -TaskName $daily.New.TaskName -TaskPath $taskFolder -StartedAt $startedAt -TimeoutSeconds $RunTimeoutSeconds `
            -PollSeconds $PollSeconds -PendingResult $PendingTaskResults -OnPoll { Copy-SystemLog }
        Copy-SystemLog
        $lines = @(Get-DeploymentLog | Where-Object { $known -notcontains $_.Name } | ForEach-Object { Get-Content -LiteralPath $_.FullName -Encoding UTF8 })
        $report.Measurements['Run of the updated daily task'] = "$($run.Duration), task result $($run.Info.LastTaskResult)"
        $problems = Get-LogProblemLine -Line $lines
        foreach ($line in $problems.Warnings) { $report.Warnings.Add($line) }
        foreach ($line in $problems.Errors) { $report.Errors.Add($line) }
    }
    Invoke-ScheduledCheck $report 'The updated daily task ends with code 0' {
        Assert-RunSucceeded -Run $run
    }
    Invoke-ScheduledCheck $report "$ApplicationName is installed for all users and reported so" {
        $present = (Test-Path -LiteralPath $programPath -PathType Leaf) -and
            @(Get-UninstallEntry -Name $ApplicationUninstallName -Key $MachineUninstallKeys).Count -gt 0
        $said = Get-ApplicationLogOutcome -Line $lines -Name $ApplicationName -Text $text
        Assert-InstalledAsReported -Name $ApplicationName -Present $present -Outcome $said.Outcome
    }
    Invoke-ScheduledCheck $report 'The log of the run names the version under test' {
        $header = $locale.log.header.Replace('{Version}', $packageVersion)
        if (-not @($lines | Where-Object { $_.Contains($header) }).Count) { throw "No line '$header' in the log." }
        "'$header'"
    }
    $report.Completed = $true
} catch {
    $report.Checks.Add([pscustomobject]@{ Name = 'The acceptance ran to its end'; Passed = $false; Detail = $_.Exception.Message })
    Write-Host "[FAIL] The acceptance ran to its end: $($_.Exception.Message)"
    $report.Completed = $true
} finally {
    Copy-SystemLog
    if ($baselineTaken) {
        Invoke-ScheduledCheck $report 'The schedules and folders of this acceptance are removed' {
            # Only what appeared since the start
            foreach ($name in @(Get-FolderTaskName | Where-Object { $tasksBefore -notcontains $_ })) {
                if ("$((Get-ScheduledTask -TaskName $name -TaskPath $taskFolder).State)" -eq 'Running') {
                    Stop-ScheduledTask -TaskName $name -TaskPath $taskFolder
                    Start-Sleep -Seconds $PollSeconds
                    $report.Notes.Add("$name was still running and was stopped before its removal.")
                }
                try {
                    Remove-ScheduledDeployment -Id $name.Substring($DeploymentTaskPrefix.Length) -Force
                } catch {
                    $report.Notes.Add("$name was unregistered directly: $($_.Exception.Message)")
                    Unregister-ScheduledTask -TaskName $name -TaskPath $taskFolder -Confirm:$false
                }
            }
            $left = @(Get-FolderTaskName | Where-Object { $tasksBefore -notcontains $_ })
            $left += @(Get-ProtectedName | Where-Object { $foldersBefore -notcontains $_ })
            Assert-NoLine -Line $left -Then 'no task and no protected folder left'
        }
    }
    if ($profileWritten) { Remove-Item -LiteralPath $profilePath -Force -ErrorAction SilentlyContinue }
    Save-ScheduledAcceptanceReport -Report $report
    if ($env:GITHUB_STEP_SUMMARY) {
        $summaryText = (@(ConvertTo-UpdateSummary -Report $report) -join "`n") + "`n"
        [IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, $summaryText, [Text.UTF8Encoding]::new($false))
    }
}
if (-not (Test-ScheduledAcceptancePassed -Report $report)) { exit 1 }
# Explicit, so that a caller never reads the exit code of an earlier native command
exit 0
