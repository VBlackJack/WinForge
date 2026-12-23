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
    Runs a real scheduled deployment as SYSTEM with a release package, on a disposable machine only.
.DESCRIPTION
    Schedules a profile of three applications with the package's New-ScheduledDeployment, starts
    the task with Start-ScheduledDeployment and waits for its end. Nothing of the engine is
    replaced. Records what the log of the SYSTEM run says, what the machine shows without the
    engine, and which WinGet SYSTEM finds and the engine uses, checks that both agree, then removes
    the schedule. The three applications, LocalSend that only WinGet provides included, must be
    installed for all users: a copy that only SYSTEM has fails the acceptance.
.PARAMETER ExpectedComputerName
    Name of the disposable machine: a VMware guest or a GitHub-hosted runner.
.PARAMETER RootPath
    Root of the extracted release package.
.PARAMETER ReportDirectory
    Receives the JSON report, the summary, the task information and the logs of the SYSTEM run.
    When a run does not end in time, also receives blocked-run.txt (processes of the task, their
    TCP connections, Windows Installer events) and chocolatey-logs; "-second" for the second run.
.PARAMETER IdentityPath
    The package-identity.json written by Expand-DownloadedRelease.ps1, repeated in the report.
.PARAMETER RunTimeoutSeconds
    Longest wait for one run of the task.
.PARAMETER WindowsPowerShell
    Proves a schedule on a machine without PowerShell 7, which must not have Chocolatey either.
    The task must start in Windows PowerShell 5.1, install PowerShell 7 and continue in it. The
    same schedule then runs a second time and must not install PowerShell 7 again.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$ExpectedComputerName,
    # Empty is refused: a variable that was not set must not select this checkout
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$RootPath,
    [Parameter(Mandatory)][string]$ReportDirectory,
    [string]$IdentityPath,
    [ValidateRange(60, 3600)][int]$RunTimeoutSeconds = 1200,
    [switch]$WindowsPowerShell
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# Exit codes of native commands are read, not terminating errors
$PSNativeCommandUseErrorActionPreference = $false

$ScheduleProfileName = 'ScheduledAcceptance'
$ScheduleDaysAhead = 30
$PollSeconds = 5
$ProbeTimeoutSeconds = 120
$SystemSid = 'S-1-5-18'
# How the version of a log header begins: the run that starts, then the one that continues it
$StartVersion = '5.1'
$ContinueVersion = '7'
# Results of a task that is running, has not run yet, or waits in the queue
$PendingTaskResults = @(267009, 267011, 267045)
# Settings the profile requests, so that "nothing changed" has something to prove
$RequestedDnsServers = @('9.9.9.9', '1.1.1.1')
$UninstallSubKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
# What every account of the machine sees
$MachineUninstallKeys = @(
    "HKLM:\$UninstallSubKey"
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
# An installer run by SYSTEM may register for SYSTEM only
$SystemUninstallKey = "Registry::HKEY_USERS\$SystemSid\$UninstallSubKey"
$UninstallKeys = $MachineUninstallKeys + "HKCU:\$UninstallSubKey" + $SystemUninstallKey
$ExplorerAdvancedSubKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
# 7-Zip is preinstalled on runner images with these packages; removing the program leaves them
$StaleChocolateyPackages = @('7zip', '7zip.install', '7zip.portable')
# What is kept of a run that does not end. The launcher is the program of the task's command line
$LauncherName = 'Start-ScheduledRun.ps1'
# Listed even outside the tree of the task: their parent may be gone, or a service
$InstallerProcessNames = @('msiexec.exe', 'choco.exe', 'winget.exe')
$InstallerEventMinutes = 30
$BlockedRunName = 'blocked-run'
$ChocolateyLogName = 'chocolatey-logs'
$SecondRunSuffix = '-second'

function Test-ScheduledAcceptanceHost {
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

function Get-ScheduledAcceptanceApplication {
    # FilePath is below Program Files; UninstallName is empty for an application that registers none.
    # SystemFolder is where a copy for SYSTEM alone would be, below its profile
    @(
        [pscustomobject]@{ AppId = '7Zip'; Name = '7-Zip'; Role = 'Chocolatey'; FilePath = '7-Zip\7z.exe'; UninstallName = '7-Zip*'; SystemFolder = '' }
        [pscustomobject]@{ AppId = 'LocalSend'; Name = 'LocalSend'; Role = 'WinGetOnly'; FilePath = 'LocalSend\localsend_app.exe'; UninstallName = 'LocalSend*'; SystemFolder = 'AppData\Local\Programs\LocalSend' }
        [pscustomobject]@{ AppId = 'FluentCleaner'; Name = 'FluentCleaner'; Role = 'DirectDownload'; FilePath = 'FluentCleaner-win-x64\FCleaner.exe'; UninstallName = ''; SystemFolder = '' }
    )
}

function New-ScheduledAcceptanceProfile {
    # No override: the sources are those of the catalog
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][object[]]$Application,
        [Parameter(Mandatory)][string[]]$DnsServers
    )
    [ordered]@{
        Name = $Name
        Description = 'Scheduled acceptance: a run as SYSTEM'
        Version = '1.0.0'
        Inherits = @()
        Applications = @($Application | ForEach-Object { $_.AppId })
        SystemConfig = [ordered]@{
            Network = @{ DnsServers = $DnsServers }
            Privacy = @{ DisableTelemetry = $true }
            Performance = @{ OptimizeServices = $true }
            Explorer = @{ ShowFileExtensions = $true }
        }
    }
}

function Test-ScheduledRunEnded {
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$State,
        [long]$LastTaskResult,
        [AllowNull()]$LastRunTime,
        [Parameter(Mandatory)][datetime]$StartedAt,
        [Parameter(Mandatory)][long[]]$PendingResult
    )
    if ($State -in 'Running', 'Queued') { return $false }
    if ($PendingResult -contains $LastTaskResult) { return $false }
    # The scheduler keeps whole seconds
    return $null -ne $LastRunTime -and [datetime]$LastRunTime -ge $StartedAt.AddSeconds(-5)
}

function Get-ApplicationLogOutcome {
    # What the deployment log says of one application. Text holds the templates of the package
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Text
    )
    $escaped = [regex]::Escape($Name)
    $patterns = [ordered]@{
        Failed = '\[FAIL\] ' + [regex]::Escape($Text.failed).Replace('\{AppName}', $escaped).Replace('\{Message}', '.*')
        Installed = '\[OK\] ' + [regex]::Escape($Text.completed).Replace('\{AppName}', $escaped) + '\s*$'
        AlreadyInstalled = '\[OK\] ' + [regex]::Escape($Text.already_installed).Replace('\{AppName}', $escaped) + '\s*$'
        Skipped = "\[SKIP\] .*\b$escaped\b"
        UpdateUnavailable = "\[WARN\] ${escaped}: "
    }
    $outcome = 'NotReported'
    foreach ($key in $patterns.Keys) {
        if (@($Line -match $patterns[$key]).Count) { $outcome = $key; break }
    }
    [pscustomobject]@{ Outcome = $outcome; Lines = @($Line | Where-Object { $_ -match "(?<![\w-])$escaped(?![\w-])" }) }
}

function Assert-InstalledAsReported {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Present,
        [Parameter(Mandatory)][string]$Outcome
    )
    if (-not $Present) { throw "$Name is absent from the machine; the log says: $Outcome." }
    if ($Outcome -ne 'Installed') { throw "$Name is on the machine, but the log does not report its installation: $Outcome." }
    "$Name is on the machine and reported as installed"
}

function Assert-NoSystemOnlyCopy {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$Evidence
    )
    if ($Evidence) { throw "$Name has a copy that only SYSTEM has, which no user can start: $Evidence" }
    "no copy of $Name for SYSTEM alone"
}

function Assert-ToldTruthfully {
    # Both outcomes are accepted, as long as machine, log and task result agree
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Present,
        [Parameter(Mandatory)][string]$Outcome,
        [AllowNull()]$TaskResult
    )
    if ($Present) { return Assert-InstalledAsReported -Name $Name -Present $Present -Outcome $Outcome }
    if ($Outcome -ne 'Failed') { throw "$Name is absent, but the log does not name it as failed: $Outcome." }
    if ($TaskResult -ne 1) { throw "$Name is absent and named as failed, but the task result is '$TaskResult', not 1." }
    "$Name is absent, named as failed, task result 1"
}

function Assert-TaskResultMatchesMachine {
    param(
        [Parameter(Mandatory)][object[]]$Application,
        [AllowNull()]$TaskResult
    )
    $bad = @($Application | Where-Object { -not $_.Present -or $_.LogOutcome -eq 'Failed' } | ForEach-Object Name)
    $expected = if ($bad.Count) { 1 } else { 0 }
    if ($null -eq $TaskResult -or $TaskResult -ne $expected) {
        throw "Task result '$TaskResult', expected $expected. Absent or failed: $(if ($bad.Count) { $bad -join ', ' } else { 'none' })."
    }
    "task result $TaskResult"
}

function Get-WinGetOnlyStatement {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Present,
        [Parameter(Mandatory)][string]$Outcome,
        [AllowNull()]$TaskResult
    )
    $machine = if ($Present) { 'installed' } else { 'absent' }
    "Seen for $Name, which only WinGet provides: $machine on the machine, log: $Outcome, task result: $TaskResult."
}

function Get-ExpectedTaskProgram {
    # The program the product gives its task: PowerShell 7 of Program Files, else the one of Windows
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ProgramFiles,
        [Parameter(Mandatory)][string]$SystemDirectory,
        [switch]$WindowsPowerShell
    )
    if ($WindowsPowerShell) { return Join-Path $SystemDirectory 'WindowsPowerShell\v1.0\powershell.exe' }
    Join-Path $ProgramFiles 'PowerShell\7\pwsh.exe'
}

function Assert-TaskProgram {
    param(
        [AllowNull()][AllowEmptyString()][string]$Program,
        [Parameter(Mandatory)][string]$Expected
    )
    if ("$Program".Trim('"') -ine $Expected) { throw "The task starts '$Program', not '$Expected'." }
    "the task starts $Expected"
}

function Assert-FilePresence {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][bool]$Expected
    )
    $there = Test-Path -LiteralPath $Path -PathType Leaf
    $said = "$(if ($there) { 'present' } else { 'absent' }): $Path"
    if ($there -ne $Expected) { throw "Unexpected, $said" }
    $said
}

function Assert-LogPowerShellVersion {
    # Template: the header line of the logger, as the locale file of the package words it
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line,
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][string]$Version
    )
    $pattern = '^' + [regex]::Escape($Template).Replace('\{Version}', '(?<version>\S+)') + '\s*$'
    $header = @($Line -match $pattern) | Select-Object -First 1
    if (-not $header) { throw "No line '$Template' in the log." }
    $read = [regex]::Match($header, $pattern).Groups['version'].Value
    if ($read -ne $Version -and -not $read.StartsWith("$Version.", [StringComparison]::Ordinal)) {
        throw "Expected PowerShell $Version, the log says: '$header'"
    }
    "'$header'"
}

function Assert-ContinuedInPowerShell7 {
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$First,
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Last,
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][string]$From,
        [Parameter(Mandatory)][string]$To
    )
    $start = Assert-LogPowerShellVersion -Line $First -Template $Template -Version $From
    $end = Assert-LogPowerShellVersion -Line $Last -Template $Template -Version $To
    "first log: $start, last log: $end"
}

function Assert-NoPowerShellInstallation {
    # The skip must be said too: a log without either line would prove nothing
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line,
        [Parameter(Mandatory)][string]$Installing,
        [Parameter(Mandatory)][string]$AlreadyInstalled
    )
    $installation = @($Line -match ('\] ' + [regex]::Escape($Installing) + '\s*$'))
    if ($installation.Count) { throw "PowerShell 7 is installed again: '$($installation[0])'" }
    $skip = @($Line -match ('\] ' + [regex]::Escape($AlreadyInstalled).Replace('\{Version}', '\S+') + '\s*$'))
    if (-not $skip.Count) { throw "The log does not say '$AlreadyInstalled'." }
    "'$($skip[0])'"
}

function Assert-RunSucceeded {
    # No run at all when the one before it never ended
    param([AllowNull()]$Run)
    if (-not $Run) { throw 'The run did not take place.' }
    if (-not $Run.Ended) { throw 'The run did not end by itself.' }
    if ($Run.Result -ne 0) { throw "Task result '$($Run.Result)', expected 0." }
    'ended by itself, task result 0'
}

function Wait-ScheduledRun {
    # Waits until the task that was started is over. Result is $null when it did not end in time
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$TaskPath,
        [Parameter(Mandatory)][datetime]$StartedAt,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [Parameter(Mandatory)][int]$PollSeconds,
        [Parameter(Mandatory)][long[]]$PendingResult,
        [scriptblock]$OnPoll = { }
    )
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $ended = $false
    $readings = 0
    while (-not $ended -and $watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        $null = & $OnPoll
        $current = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
        $info = Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $TaskPath
        # Two readings in a row: a task that is being started may look idle once
        $readings = if (Test-ScheduledRunEnded -State "$($current.State)" -LastTaskResult $info.LastTaskResult -LastRunTime $info.LastRunTime `
                -StartedAt $StartedAt -PendingResult $PendingResult) { $readings + 1 } else { 0 }
        $ended = $readings -ge 2
    }
    $watch.Stop()
    $info = Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $TaskPath
    [pscustomobject]@{
        Ended = $ended
        Result = if ($ended) { [long]$info.LastTaskResult } else { $null }
        Info = $info
        Duration = $watch.Elapsed.ToString('hh\:mm\:ss')
    }
}

function Test-ChildProcess {
    # A parent id may have been used again: a process older than its parent is not its child
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Parent, [Parameter(Mandatory)]$Process)
    if ($Process.ParentProcessId -ne $Parent.ProcessId) { return $false }
    return $null -eq $Parent.CreationDate -or $null -eq $Process.CreationDate -or $Process.CreationDate -ge $Parent.CreationDate
}

function Select-BlockedProcess {
    # The launcher's processes and their descendants, then the installers not met on the way
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Process,
        [Parameter(Mandatory)][string]$LauncherName,
        [Parameter(Mandatory)][string[]]$InstallerName
    )
    # Oldest first, so that an ancestor is met before its descendants
    $all = @($Process | Sort-Object CreationDate, ProcessId)
    $starts = @($all | Where-Object { "$($_.CommandLine)".Contains($LauncherName) } | ForEach-Object { @{ Process = $_; InTask = $true } })
    $starts += @($all | Where-Object { $InstallerName -contains $_.Name } | ForEach-Object { @{ Process = $_; InTask = $false } })
    # Also what ends a cycle of parents
    $seen = [System.Collections.Generic.HashSet[long]]::new()
    foreach ($start in $starts) {
        $pending = [System.Collections.Generic.Stack[object]]::new()
        $pending.Push([pscustomobject]@{ Process = $start.Process; Depth = 0; InTask = $start.InTask })
        while ($pending.Count) {
            $entry = $pending.Pop()
            if (-not $seen.Add([long]$entry.Process.ProcessId)) { continue }
            $entry
            $children = @($all | Where-Object { Test-ChildProcess -Parent $entry.Process -Process $_ })
            [array]::Reverse($children)
            foreach ($child in $children) {
                $pending.Push([pscustomobject]@{ Process = $child; Depth = $entry.Depth + 1; InTask = $entry.InTask })
            }
        }
    }
}

function Get-ProcessTreeLine {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Process,
        [Parameter(Mandatory)][string]$LauncherName,
        [Parameter(Mandatory)][string[]]$InstallerName
    )
    $entries = @(Select-BlockedProcess -Process $Process -LauncherName $LauncherName -InstallerName $InstallerName)
    if (-not @($entries | Where-Object InTask).Count) { "No process has $LauncherName in its command line." }
    $outside = $false
    foreach ($entry in $entries) {
        if (-not $entry.InTask -and -not $outside) {
            $outside = $true
            'Installers outside the tree of the task:'
        }
        $item = $entry.Process
        $started = if ($item.CreationDate) { $item.CreationDate.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture) } else { 'unknown' }
        # Kernel and user time are counted in units of 100 ns
        $seconds = ([double]$item.KernelModeTime + [double]$item.UserModeTime) / [timespan]::TicksPerSecond
        $command = if ($item.CommandLine) { $item.CommandLine -replace '\r?\n', ' ' } else { $item.Name }
        [string]::Format([cultureinfo]::InvariantCulture, '{0}pid={1} parent={2} started={3} cpu={4:0.0}s {5}',
            ('  ' * $entry.Depth), $item.ProcessId, $item.ParentProcessId, $started, $seconds, $command)
    }
}

function Get-BlockedConnectionLine {
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Process)
    $ids = @(Select-BlockedProcess -Process $Process -LauncherName $LauncherName -InstallerName $InstallerProcessNames |
            ForEach-Object { $_.Process.ProcessId })
    $lines = @(Get-NetTCPConnection -ErrorAction Stop | Where-Object { $ids -contains $_.OwningProcess } |
            ForEach-Object { "pid=$($_.OwningProcess) $($_.State) $($_.RemoteAddress):$($_.RemotePort)" })
    if ($lines.Count) { $lines } else { 'none' }
}

function Get-InstallerEventLine {
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$Minutes)
    $filter = @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; StartTime = (Get-Date).AddMinutes(-$Minutes) }
    try {
        $found = @(Get-WinEvent -FilterHashtable $filter -ErrorAction Stop)
    } catch {
        # An empty answer is an error for this command
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
        return 'none'
    }
    foreach ($item in $found) {
        $time = $item.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
        "$time $($item.Id) $(@("$($item.Message)" -split '\r?\n')[0])"
    }
}

function Copy-ChocolateyLog {
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$ChocolateyRoot, [Parameter(Mandatory)][string]$Destination)
    $source = Join-Path $ChocolateyRoot 'logs'
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "No folder $source" }
    $null = New-Item -ItemType Directory -Force -Path $Destination -ErrorAction Stop
    # One file that refuses the copy must not keep the others back
    $refused = @()
    Copy-Item -Path (Join-Path $source '*') -Destination $Destination -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable refused
    if ($refused.Count) { throw "Copy incomplete: $($refused -join '; ')" }
    "copied to $Destination"
}

function Add-BlockedRunPart {
    # Each part is on its own: its error takes its place in the file
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][scriptblock]$Collect
    )
    $lines = try { @(& $Collect) } catch { "Not collected: $($_.Exception.Message)" }
    Add-Content -LiteralPath $Path -Value (@("== $Title ==") + @($lines) + '') -Encoding utf8 -ErrorAction Stop
}

function Save-BlockedRun {
    # Why a run does not end, kept before anything is stopped. The command lines may hold secrets:
    # the script refuses every machine that is not disposable (Test-ScheduledAcceptanceHost).
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$ChocolateyRoot,
        [string]$Suffix = ''
    )
    try {
        $path = Join-Path $Directory "$BlockedRunName$Suffix.txt"
        $null = New-Item -ItemType File -Force -Path $path -ErrorAction Stop
        # The processes and connections first: they may be gone a moment later
        Add-BlockedRunPart -Path $path -Title 'Processes of the task and installers' -Collect {
            Get-ProcessTreeLine -Process @(Get-CimInstance Win32_Process -ErrorAction Stop) -LauncherName $LauncherName -InstallerName $InstallerProcessNames
        }
        Add-BlockedRunPart -Path $path -Title 'TCP connections of these processes' -Collect {
            Get-BlockedConnectionLine -Process @(Get-CimInstance Win32_Process -ErrorAction Stop)
        }
        Add-BlockedRunPart -Path $path -Title "Windows Installer events of the last $InstallerEventMinutes minutes" -Collect {
            Get-InstallerEventLine -Minutes $InstallerEventMinutes
        }
        Add-BlockedRunPart -Path $path -Title 'Chocolatey logs' -Collect {
            Copy-ChocolateyLog -ChocolateyRoot $ChocolateyRoot -Destination (Join-Path $Directory "$ChocolateyLogName$Suffix")
        }
    } catch {
        # Never in the place of the failure it describes
        Write-Warning "The blocked run could not be recorded: $($_.Exception.Message)"
    }
}

function Get-ProbeTaskArgument {
    # The policy of the scheduled task: Windows PowerShell may refuse scripts by default
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$EncodedCommand)
    "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $EncodedCommand"
}

function Get-LogProblemLine {
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line)
    # The summary writes "Failed: 0" at error level: a count of zero is not an error
    [pscustomobject]@{
        Warnings = @($Line | Where-Object { $_ -match '\[Warning\]' })
        Errors = @($Line | Where-Object { $_ -match '\[Error\]' -and $_ -notmatch '\[Error\]\s{2,}[^:\[\]]+:\s0\s*$' })
    }
}

function Test-ChocolateyRecord {
    # The package file, as the engine reads it: a folder without it is a leftover of an uninstall
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Package)
    Test-Path -LiteralPath (Join-Path $Root "lib\$Package\$Package.nupkg") -PathType Leaf
}

function Group-ArchiveWarning {
    # The engine warns once per program file of a ZIP: the summary counts these lines
    param(
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$Line,
        [AllowNull()][AllowEmptyString()][string]$Pattern
    )
    $kept = @($Line | Where-Object { -not $Pattern -or $_ -notmatch $Pattern })
    $kept
    $count = @($Line).Count - $kept.Count
    if ($count) { "$count lines flag a dangerous file type in a downloaded archive (all of them are in the JSON report and the log)" }
}

function Get-UninstallEntry {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$Key
    )
    Get-ItemProperty -Path $Key -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -like $Name } |
        ForEach-Object { "$($_.DisplayName) $(if ($_.PSObject.Properties['DisplayVersion']) { $_.DisplayVersion })".Trim() }
}

function Get-MachineTrace {
    # What the machine says, without the engine. Found: any trace at all. Present: installed
    param(
        [Parameter(Mandatory)]$Application,
        [Parameter(Mandatory)][string]$ProgramFiles,
        [Parameter(Mandatory)][string]$SystemProfile
    )
    $path = Join-Path $ProgramFiles $Application.FilePath
    $file = Test-Path -LiteralPath $path
    $entries = @(if ($Application.UninstallName) { Get-UninstallEntry -Name $Application.UninstallName -Key $UninstallKeys })
    $evidence = @(if ($file) { $path }) + @($entries | ForEach-Object { "uninstall entry $_" })
    $systemOnly = @()
    $present = $file
    if ($Application.Role -eq 'WinGetOnly') {
        # Installed for the machine: the program and its entry, both where every account sees them
        $present = $file -and @(Get-UninstallEntry -Name $Application.UninstallName -Key $MachineUninstallKeys).Count -gt 0
        $systemOnly = @(Get-UninstallEntry -Name $Application.UninstallName -Key $SystemUninstallKey |
                ForEach-Object { "uninstall entry of SYSTEM $_" })
        $folder = Join-Path $SystemProfile $Application.SystemFolder
        if (Test-Path -LiteralPath $folder) { $systemOnly += $folder }
    }
    [pscustomobject]@{
        Present = [bool]$present
        Found = [bool]($file -or ($Application.Role -eq 'WinGetOnly' -and ($entries.Count -or $systemOnly.Count)))
        Evidence = (@($evidence) + @($systemOnly)) -join '; '
        SystemOnly = $systemOnly -join '; '
    }
}

function Get-SystemWinGetProbeCode {
    # Runs as SYSTEM: what the session finds by name, then what the engine of the schedule runs
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$EnginePath,
        [Parameter(Mandatory)][string]$TemporaryPath
    )
    $code = @'
$found = Get-Command winget -ErrorAction SilentlyContinue
$version = if ($found) { try { "$(& $found.Source --version 2>&1)" } catch { $_.Exception.Message } }
$packaged = @(Get-ChildItem -Path "$env:ProgramW6432\WindowsApps\Microsoft.DesktopAppInstaller_*\winget.exe" -ErrorAction SilentlyContinue | ForEach-Object FullName)
$used = [ordered]@{ Program = $null; Refusal = $null; Version = $null; Error = $null }
$temporary = '__TEMPORARY__'
try {
    # Made by SYSTEM inside the protected folder, so that the engine accepts its owner and rights
    $null = New-Item -ItemType Directory -Path $temporary -ErrorAction Stop
    $env:TEMP = $temporary
    $env:TMP = $temporary
    Import-Module -Name '__MODULE__' -ErrorAction Stop
    $answer = Get-RunnableWinGet
    $used.Program = $answer.Program
    $used.Refusal = $answer.Refusal
    if ($answer.Program) { $used.Version = "$(& $answer.Program --version 2>&1)" }
} catch {
    $used.Error = $_.Exception.Message
} finally {
    Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction SilentlyContinue
}
[ordered]@{ Identity = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value; Command = if ($found) { $found.Source } else { $null }; Version = $version; PackagedPrograms = $packaged; Used = $used } |
    ConvertTo-Json -Depth 4 | Set-Content -LiteralPath '__RECEIPT__' -Encoding utf8
'@
    $values = @{ __TEMPORARY__ = $TemporaryPath; __MODULE__ = (Join-Path $EnginePath 'Core\PackagedProgramTrust.psm1'); __RECEIPT__ = $ReceiptPath }
    foreach ($key in $values.Keys) {
        $code = $code.Replace($key, [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($values[$key]))
    }
    $code
}

function Get-SystemWinGetStatement {
    # The measurement line: the WinGet that the engine of the schedule would start
    [OutputType([string])]
    param([Parameter(Mandatory)]$Used)
    if ($Used.Error) { return "not measured: $($Used.Error)" }
    if ($Used.Program) { return "$($Used.Program) $($Used.Version)".Trim() }
    if ($Used.Refusal) { return "refused: $($Used.Refusal)" }
    'none'
}

function New-ScheduledAcceptanceReport {
    # With a directory, report and summary are written after each step: a stopped script keeps them
    param([string]$Directory, $Identity)
    [pscustomobject]@{
        Computer = $env:COMPUTERNAME
        Identity = $Identity
        At = [datetime]::UtcNow.ToString('o')
        Directory = $Directory
        Completed = $false
        Checks = [System.Collections.Generic.List[object]]::new()
        Measurements = [ordered]@{}
        Applications = [System.Collections.Generic.List[object]]::new()
        Notes = [System.Collections.Generic.List[string]]::new()
        Warnings = [System.Collections.Generic.List[string]]::new()
        Errors = [System.Collections.Generic.List[string]]::new()
        ArchiveWarningPattern = ''
    }
}

function ConvertTo-ScheduledSummary {
    param([Parameter(Mandatory)]$Report)
    $failed = @($Report.Checks | Where-Object { -not $_.Passed }).Count
    '## Release acceptance: scheduled deployment as SYSTEM'
    ''
    "$($Report.Checks.Count) checks, $failed failed."
    if (-not $Report.Completed) { '**The script has not reached its end: the results are partial.**' }
    ''
    if ($Report.Identity) {
        "Run $($Report.Identity.RunId), commit $($Report.Identity.Commit), package version $($Report.Identity.PackageVersion), ZIP SHA256 $($Report.Identity.ZipSha256)."
        ''
    }
    '| Result | Check | Detail |'
    '|---|---|---|'
    foreach ($check in $Report.Checks) {
        $detail = ($check.Detail -replace '\|', '/') -replace '\r?\n', ' '
        "| $(if ($check.Passed) { 'pass' } else { '**FAIL**' }) | $($check.Name) | $detail |"
    }
    if ($Report.Measurements.Count) {
        ''
        '### Measurements'
        ''
        foreach ($key in $Report.Measurements.Keys) { "- ${key}: $($Report.Measurements[$key])" }
    }
    if ($Report.Applications.Count) {
        ''
        '### Applications'
        ''
        '| Application | On the machine | Evidence | Log |'
        '|---|---|---|---|'
        foreach ($item in $Report.Applications) {
            "| $($item.Name) | $(if ($item.Present) { 'present' } else { 'absent' }) | $($item.Evidence -replace '\|', '/') | $($item.LogOutcome) |"
        }
        foreach ($item in $Report.Applications) {
            foreach ($line in (Group-ArchiveWarning -Line $item.LogLines -Pattern $Report.ArchiveWarningPattern)) { "- $line" }
        }
    }
    foreach ($section in @(@{ Title = 'Notes (not checks)'; Lines = $Report.Notes }, @{ Title = 'Warnings of the run'; Lines = @(Group-ArchiveWarning -Line $Report.Warnings -Pattern $Report.ArchiveWarningPattern) }, @{ Title = 'Errors of the run'; Lines = $Report.Errors })) {
        if ($section.Lines.Count) {
            ''
            "### $($section.Title)"
            ''
            foreach ($line in $section.Lines) { "- $($line -replace '\r?\n', ' ')" }
        }
    }
}

function Save-ScheduledAcceptanceReport {
    param([Parameter(Mandatory)]$Report)
    if (-not $Report.Directory) { return }
    $Report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Report.Directory 'scheduled-acceptance.json') -Encoding utf8
    ConvertTo-ScheduledSummary -Report $Report | Set-Content -LiteralPath (Join-Path $Report.Directory 'summary.md') -Encoding utf8
}

function Invoke-ScheduledCheck {
    # The test returns a detail text and throws when the check fails
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )
    try {
        $detail = (@(& $Test) -join ' ')
        $passed = $true
    } catch {
        $detail = $_.Exception.Message
        $passed = $false
    }
    $Report.Checks.Add([pscustomobject]@{ Name = $Name; Passed = $passed; Detail = $detail })
    Write-Host ('[{0}] {1} {2}' -f $(if ($passed) { 'PASS' } else { 'FAIL' }), $Name, $detail)
    Save-ScheduledAcceptanceReport -Report $Report
}

function Test-ScheduledAcceptancePassed {
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Report)
    return $Report.Completed -and $Report.Checks.Count -gt 0 -and @($Report.Checks | Where-Object { -not $_.Passed }).Count -eq 0
}

$system = Get-CimInstance Win32_ComputerSystem
if (-not (Test-ScheduledAcceptanceHost -ComputerName $env:COMPUTERNAME -ExpectedComputerName $ExpectedComputerName -Model $system.Model `
            -GitHubActions $env:GITHUB_ACTIONS -RunnerEnvironment $env:RUNNER_ENVIRONMENT)) {
    throw 'Acceptance requires the explicitly named disposable VMware guest or GitHub-hosted runner.'
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run acceptance elevated inside the guest.' }
if (-not $PSCmdlet.ShouldProcess($ExpectedComputerName, 'Schedule and run as SYSTEM a deployment of 7-Zip, LocalSend, FluentCleaner and the WinForge prerequisites')) { return }

$root = (Resolve-Path -LiteralPath $RootPath).Path
$reportRoot = (New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
# Every read says UTF-8: Windows PowerShell would read a file without BOM as ANSI. What this
# script writes has a BOM there and none in PowerShell 7, and such a read takes both
$identity = if ($IdentityPath) { Get-Content -LiteralPath $IdentityPath -Raw -Encoding UTF8 | ConvertFrom-Json }
$report = New-ScheduledAcceptanceReport -Directory $reportRoot -Identity $identity
$applications = @(Get-ScheduledAcceptanceApplication)
$programFiles = $env:ProgramW6432
$systemDirectory = [Environment]::SystemDirectory
$powerShell7Path = Get-ExpectedTaskProgram -ProgramFiles $programFiles -SystemDirectory $systemDirectory
$taskProgram = Get-ExpectedTaskProgram -ProgramFiles $programFiles -SystemDirectory $systemDirectory -WindowsPowerShell:$WindowsPowerShell
# LocalApplicationData of SYSTEM, where the deployment of the task writes its log
$systemProfile = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$SystemSid").ProfileImagePath)
$systemLogDirectory = Join-Path $systemProfile 'AppData\Local\WinForge\Logs'
$logCopy = Join-Path $reportRoot 'system-logs'

function Get-SettingSnapshot {
    $services = (Get-Content -LiteralPath (Join-Path $root 'Config\SystemSettings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Services
    $names = @($services.ToDisable) + @($services.ToManual) + @('DiagTrack') | Sort-Object -Unique
    $lines = @(Get-DnsClientServerAddress -AddressFamily IPv4 | Sort-Object InterfaceAlias |
            ForEach-Object { "dns $($_.InterfaceAlias)=$($_.ServerAddresses -join ',')" })
    $lines += @(Get-CimInstance Win32_Service | Where-Object { $names -contains $_.Name } | Sort-Object Name |
            ForEach-Object { "service $($_.Name)=$($_.StartMode)" })
    # The deployment runs as SYSTEM: its settings, then those of the account of this script
    foreach ($hive in "Registry::HKEY_USERS\$SystemSid", 'HKCU:') {
        $advanced = Get-ItemProperty -Path "$hive\$ExplorerAdvancedSubKey" -ErrorAction SilentlyContinue
        $lines += "explorer $hive HideFileExt=$(if ($advanced -and $advanced.PSObject.Properties['HideFileExt']) { $advanced.HideFileExt })"
    }
    return $lines
}

function Copy-SystemLog {
    if (-not (Test-Path -LiteralPath $systemLogDirectory)) { return }
    $null = New-Item -ItemType Directory -Force -Path $logCopy
    # A log that is being written may refuse a copy: the next pass takes it
    Copy-Item -Path (Join-Path $systemLogDirectory '*') -Destination $logCopy -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-DeploymentLogName {
    @(Get-ChildItem -LiteralPath $systemLogDirectory -Filter 'deployment_*.log' -ErrorAction SilentlyContinue | ForEach-Object Name)
}

function Get-RunLogLine {
    param([AllowEmptyCollection()][object[]]$Log)
    @($Log | ForEach-Object { Get-Content -LiteralPath $_.FullName -Encoding UTF8 })
}

function Invoke-ScheduledRun {
    # Starts the schedule, waits for its end and reads the logs that this run wrote
    param([Parameter(Mandatory)]$Task, [Parameter(Mandatory)][string]$TaskPath, [Parameter(Mandatory)][string]$InfoName, [string]$Suffix = '')
    $known = @(Get-DeploymentLogName)
    $startedAt = Get-Date
    Start-ScheduledDeployment -Id $Task.Id
    $run = Wait-ScheduledRun -TaskName $Task.TaskName -TaskPath $TaskPath -StartedAt $startedAt -TimeoutSeconds $RunTimeoutSeconds `
        -PollSeconds $PollSeconds -PendingResult $PendingTaskResults -OnPoll { Copy-SystemLog }
    if (-not $run.Ended) { Save-BlockedRun -Directory $reportRoot -ChocolateyRoot $chocolateyRoot -Suffix $Suffix }
    # Times as text: Windows PowerShell writes a date in JSON as a number
    [ordered]@{ LastRunTime = "$($run.Info.LastRunTime)"; LastTaskResult = $run.Info.LastTaskResult; NextRunTime = "$($run.Info.NextRunTime)" } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $reportRoot $InfoName) -Encoding utf8
    Copy-SystemLog
    # One log for each PowerShell of the run, in the order of their names
    $logs = @(Get-ChildItem -LiteralPath $systemLogDirectory -Filter 'deployment_*.log' -ErrorAction SilentlyContinue |
            Where-Object { $known -notcontains $_.Name } | Sort-Object Name)
    $run | Add-Member -NotePropertyMembers @{
        Logs = $logs
        Lines = @(Get-RunLogLine -Log $logs)
        First = @(Get-RunLogLine -Log @($logs | Select-Object -First 1))
        Last = @(Get-RunLogLine -Log @($logs | Select-Object -Last 1))
    }
    $run
}

function Get-SystemWinGet {
    # A second task, beside the deployment, that only asks SYSTEM what it finds and uses
    param([Parameter(Mandatory)][string]$EnginePath, [Parameter(Mandatory)][string]$Program)
    $receipt = Join-Path $reportRoot 'system-winget.json'
    $temporary = Join-Path (Split-Path $EnginePath -Parent) "probe-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $code = Get-SystemWinGetProbeCode -ReceiptPath $receipt -EnginePath $EnginePath -TemporaryPath $temporary
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
    $name = "WinForgeAcceptance_probe_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $action = New-ScheduledTaskAction -Execute $Program -Argument (Get-ProbeTaskArgument -EncodedCommand $encoded)
    $account = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $null = Register-ScheduledTask -TaskName $name -Action $action -Principal $account
    try {
        Start-ScheduledTask -TaskName $name
        $deadline = (Get-Date).AddSeconds($ProbeTimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
            if ((Test-Path -LiteralPath $receipt) -and "$((Get-ScheduledTask -TaskName $name).State)" -ne 'Running') {
                return Get-Content -LiteralPath $receipt -Raw -Encoding UTF8 | ConvertFrom-Json
            }
        }
        throw "The probe task gave no answer in $ProbeTimeoutSeconds seconds."
    } finally {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        # A probe that was cut short leaves its folder
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

$task = $null
$taskFolder = $null
try {
    Import-Module (Join-Path $root 'Modules\ScheduledDeployment.psm1') -ErrorAction Stop
    $locale = Get-Content -LiteralPath (Join-Path $root 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $text = @{ completed = $locale.install.completed; failed = $locale.install.failed; already_installed = $locale.install.already_installed }
    $warning = ($locale.security.archive.dangerous_filetype_warning -split '\{Entry\}')[0]
    $report.ArchiveWarningPattern = '\[Warning\].*' + [regex]::Escape($warning)
    $engineText = @{ Header = $locale.log.powershell_version; Installing = $locale.prerequisites.powershell.installing; Already = $locale.prerequisites.powershell.already_installed }

    # The removal of the preinstalled 7-Zip leaves Chocolatey saying it has it: it would not install
    $chocolateyRoot = if ($env:ChocolateyInstall) { $env:ChocolateyInstall } else { Join-Path $env:ProgramData 'chocolatey' }
    if (-not (Get-MachineTrace -Application $applications[0] -ProgramFiles $programFiles -SystemProfile $systemProfile).Present) {
        foreach ($package in $StaleChocolateyPackages) {
            if (-not (Test-ChocolateyRecord -Root $chocolateyRoot -Package $package)) { continue }
            & (Join-Path $chocolateyRoot 'bin\choco.exe') uninstall $package --yes --skip-autouninstaller --skip-powershell --limit-output | Out-Host
            $report.Notes.Add("Removed the stale Chocolatey record '$package' (exit code $LASTEXITCODE): the program was already gone.")
        }
    }
    if ($WindowsPowerShell) {
        Invoke-ScheduledCheck $report 'PowerShell 7 is not in Program Files before the run' {
            Assert-FilePresence -Path $powerShell7Path -Expected $false
        }
        Invoke-ScheduledCheck $report 'Chocolatey is not there before the run' {
            Assert-FilePresence -Path (Join-Path $chocolateyRoot 'bin\choco.exe') -Expected $false
        }
    }
    foreach ($application in $applications) {
        Invoke-ScheduledCheck $report "$($application.Name) is absent before the run" {
            $trace = Get-MachineTrace -Application $application -ProgramFiles $programFiles -SystemProfile $systemProfile
            if ($trace.Found) { throw "Already present: $($trace.Evidence)" }
            if ($application.Role -eq 'Chocolatey') {
                $held = @($StaleChocolateyPackages | Where-Object { Test-ChocolateyRecord -Root $chocolateyRoot -Package $_ })
                if ($held.Count) { throw "Chocolatey already holds: $($held -join ', ')" }
                foreach ($package in $StaleChocolateyPackages) {
                    if (Test-Path -LiteralPath (Join-Path $chocolateyRoot "lib\$package")) { $report.Notes.Add("Chocolatey keeps a folder without its package for '$package': not a record.") }
                }
            }
        }
    }
    $settings = @(Get-SettingSnapshot)

    # The two folders the application gives, the profile saved in the one of the user
    $userProfiles = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinForge\Profiles'
    $defaultProfiles = Join-Path $root 'Profiles\Defaults'
    if (-not (Test-Path -LiteralPath $defaultProfiles -PathType Container)) { $defaultProfiles = Join-Path $root 'Profiles' }
    $null = New-Item -ItemType Directory -Force -Path $userProfiles
    $profilePath = Join-Path $userProfiles "$ScheduleProfileName.json"
    New-ScheduledAcceptanceProfile -Name $ScheduleProfileName -Application $applications -DnsServers $RequestedDnsServers |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $profilePath -Encoding utf8
    Copy-Item -LiteralPath $profilePath -Destination $reportRoot -Force

    $task = New-ScheduledDeployment -ProfileName $ScheduleProfileName -ProfileDirectories @($userProfiles, $defaultProfiles) `
        -ScheduledTime (Get-Date).AddDays($ScheduleDaysAhead) -TriggerType 'OneTime' -Confirm:$false
    $taskFolder = & (Get-Module ScheduledDeployment) { $script:TaskFolder }
    $snapshot = Split-Path $task.EnginePath -Parent
    $registered = Get-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder
    $report.Measurements['Schedule'] = "$($task.Id), engine version $($task.EngineVersion)"
    $report.Measurements['Protected folder'] = $snapshot
    $report.Measurements['Account of the task'] = $registered.Principal.UserId

    $first = Invoke-ScheduledRun -Task $task -TaskPath $taskFolder -InfoName 'scheduled-task-info.json'
    $ended = $first.Ended
    $result = $first.Result
    $logs = $first.Logs
    $lines = $first.Lines
    $report.Measurements['Ended by itself'] = $ended
    $report.Measurements['LastTaskResult'] = $first.Info.LastTaskResult
    $report.Measurements['Duration'] = $first.Duration

    $report.Measurements['Log of the run'] = if ($logs.Count) { ($logs | ForEach-Object FullName) -join '; ' } else { "none in $systemLogDirectory" }
    $report.Measurements['Account in the log header'] = "$($lines -match '^User: ' | Select-Object -First 1)"
    $problems = Get-LogProblemLine -Line $lines
    foreach ($line in $problems.Warnings) { $report.Warnings.Add($line) }
    foreach ($line in $problems.Errors) { $report.Errors.Add($line) }
    foreach ($application in $applications) {
        $trace = Get-MachineTrace -Application $application -ProgramFiles $programFiles -SystemProfile $systemProfile
        $said = Get-ApplicationLogOutcome -Line $lines -Name $application.Name -Text $text
        $report.Applications.Add([pscustomobject]@{ AppId = $application.AppId; Name = $application.Name; Role = $application.Role
                Present = $trace.Present; Evidence = $trace.Evidence; SystemOnly = $trace.SystemOnly; LogOutcome = $said.Outcome; LogLines = $said.Lines })
    }
    Save-ScheduledAcceptanceReport -Report $report

    Invoke-ScheduledCheck $report 'The run ended by itself' {
        if (-not $ended) { throw "Still not over after $RunTimeoutSeconds seconds." }
        "after $($report.Measurements['Duration'])"
    }
    Invoke-ScheduledCheck $report 'The task ran as SYSTEM from the protected copy' {
        if ($registered.Principal.UserId -notin 'SYSTEM', $SystemSid) { throw "Account of the task: $($registered.Principal.UserId)" }
        $action = @($registered.Actions)[0]
        if ($action.WorkingDirectory -ne $task.EnginePath -or $action.Arguments.IndexOf("$snapshot\", [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw "The action is not in the protected folder: $($action.Arguments)"
        }
        if (-not $logs.Count) { throw "No new deployment log in the profile of SYSTEM: $systemLogDirectory" }
        $expected = "Profile: $(Join-Path $snapshot "$ScheduleProfileName.json")"
        if (-not ($lines -match ([regex]::Escape($expected) + '\s*$'))) { throw "No line '$expected' in the log." }
        "log written in $systemLogDirectory"
    }
    Invoke-ScheduledCheck $report 'The task starts the expected PowerShell' {
        Assert-TaskProgram -Program @($registered.Actions)[0].Execute -Expected $taskProgram
    }
    if ($WindowsPowerShell) {
        Invoke-ScheduledCheck $report "The run started in Windows PowerShell $StartVersion and continued in PowerShell $ContinueVersion" {
            Assert-ContinuedInPowerShell7 -First $first.First -Last $first.Last -Template $engineText.Header -From $StartVersion -To $ContinueVersion
        }
        Invoke-ScheduledCheck $report 'PowerShell 7 is in Program Files after the run' {
            Assert-FilePresence -Path $powerShell7Path -Expected $true
        }
        # The child skips the prerequisites: only the part in Windows PowerShell installs it
        Invoke-ScheduledCheck $report 'Chocolatey is there after the run' {
            Assert-FilePresence -Path (Join-Path $chocolateyRoot 'bin\choco.exe') -Expected $true
        }
    }
    $wingetOnly = @($report.Applications | Where-Object Role -EQ 'WinGetOnly')[0]
    $report.Measurements['WinGet-only application'] = Get-WinGetOnlyStatement -Name $wingetOnly.Name -Present $wingetOnly.Present -Outcome $wingetOnly.LogOutcome -TaskResult $result
    Invoke-ScheduledCheck $report "$($wingetOnly.Name) is told truthfully" {
        Assert-ToldTruthfully -Name $wingetOnly.Name -Present $wingetOnly.Present -Outcome $wingetOnly.LogOutcome -TaskResult $result
    }
    foreach ($item in $report.Applications) {
        Invoke-ScheduledCheck $report "$($item.Name) is installed and reported so" {
            Assert-InstalledAsReported -Name $item.Name -Present $item.Present -Outcome $item.LogOutcome
        }
    }
    Invoke-ScheduledCheck $report "$($wingetOnly.Name) has no copy for SYSTEM alone" {
        Assert-NoSystemOnlyCopy -Name $wingetOnly.Name -Evidence $wingetOnly.SystemOnly
    }
    Invoke-ScheduledCheck $report 'The task result matches the machine' {
        Assert-TaskResultMatchesMachine -Application $report.Applications.ToArray() -TaskResult $result
    }
    if ($WindowsPowerShell) {
        # A task that is still running would not be started again
        $second = if ($ended) { Invoke-ScheduledRun -Task $task -TaskPath $taskFolder -InfoName 'scheduled-task-info-second.json' -Suffix $SecondRunSuffix }
        if ($second) {
            $report.Measurements['Second run'] = "$($second.Duration), task result $($second.Info.LastTaskResult)"
            $report.Measurements['Log of the second run'] = ($second.Logs | ForEach-Object FullName) -join '; '
        }
        Invoke-ScheduledCheck $report 'The second run ended by itself with task result 0' {
            Assert-RunSucceeded -Run $second
        }
        Invoke-ScheduledCheck $report "The second run started in Windows PowerShell $StartVersion and continued in PowerShell $ContinueVersion" {
            if (-not $second) { throw 'The run did not take place.' }
            Assert-ContinuedInPowerShell7 -First $second.First -Last $second.Last -Template $engineText.Header -From $StartVersion -To $ContinueVersion
        }
        Invoke-ScheduledCheck $report 'The second run does not install PowerShell 7 again' {
            if (-not $second) { throw 'The run did not take place.' }
            Assert-NoPowerShellInstallation -Line $second.Lines -Installing $engineText.Installing -AlreadyInstalled $engineText.Already
        }
    }
    Invoke-ScheduledCheck $report 'The run changes no Windows setting' {
        $difference = @(Compare-Object -ReferenceObject $settings -DifferenceObject @(Get-SettingSnapshot))
        if ($difference.Count) { throw "Settings changed: $(($difference | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }) -join '; ')" }
    }
    # A measure, asked after the run so that it cannot disturb it
    try {
        $probe = Get-SystemWinGet -EnginePath $task.EnginePath -Program @($registered.Actions)[0].Execute
        $report.Measurements['SYSTEM finds winget'] = if ($probe.Command) { "yes: $($probe.Command) $($probe.Version)" } else { 'no' }
        $report.Measurements['winget.exe in WindowsApps'] = "$($probe.PackagedPrograms -join '; ')"
        $report.Measurements['WinGet used by SYSTEM'] = Get-SystemWinGetStatement -Used $probe.Used
    } catch {
        $report.Measurements['SYSTEM finds winget'] = "not measured: $($_.Exception.Message)"
    }
    $report.Completed = $true
} catch {
    $report.Checks.Add([pscustomobject]@{ Name = 'The acceptance ran to its end'; Passed = $false; Detail = $_.Exception.Message })
    Write-Host "[FAIL] The acceptance ran to its end: $($_.Exception.Message)"
    $report.Completed = $true
} finally {
    Copy-SystemLog
    if ($task) {
        Invoke-ScheduledCheck $report 'The schedule and its protected folder are removed' {
            if ("$((Get-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder).State)" -eq 'Running') {
                # The product refuses to remove a running schedule
                Stop-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder
                Start-Sleep -Seconds $PollSeconds
                $report.Notes.Add('The task was still running and was stopped before its removal.')
            }
            Remove-ScheduledDeployment -Id $task.Id -Force
            if (Get-ScheduledTask -TaskName $task.TaskName -TaskPath $taskFolder -ErrorAction SilentlyContinue) { throw 'The task is still registered.' }
            $folder = Split-Path $task.EnginePath -Parent
            if (Test-Path -LiteralPath $folder) { throw "The protected folder is still there: $folder" }
            "removed $folder"
        }
    }
    Save-ScheduledAcceptanceReport -Report $report
    if ($env:GITHUB_STEP_SUMMARY) {
        # Without the BOM that Windows PowerShell would put before the first heading
        $summaryText = (@(ConvertTo-ScheduledSummary -Report $report) -join "`n") + "`n"
        [IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, $summaryText, [Text.UTF8Encoding]::new($false))
    }
}
if (-not (Test-ScheduledAcceptancePassed -Report $report)) { exit 1 }
# Explicit, so that a caller never reads the exit code of an earlier native command
exit 0
