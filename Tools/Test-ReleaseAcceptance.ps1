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
    Deploys three real applications with an extracted release package, on a disposable machine only.
.DESCRIPTION
    Runs the package's Deploy-Win11Environment.ps1 from Windows PowerShell 5.1: test mode,
    real deployment, second deployment, source validation in test mode. Checks the results without
    trusting WinForge, then with the package's own detection. A failed check does not stop the
    following ones.
    Precondition: PowerShell 7 is up to date. The deployment runs "winget install" for it, and
    an upgrade of the PowerShell that hosts this script can close the script.
.PARAMETER PackagePath
    Root of the extracted release package.
.PARAMETER ReportDirectory
    Receives the JSON report, the summary, the console outputs and the WinForge logs.
.PARAMETER IdentityPath
    The package-identity.json written by Expand-DownloadedRelease.ps1, repeated in the report.
.PARAMETER ExpectedComputerName
    Required outside a GitHub-hosted runner: the name of the disposable machine.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$PackagePath,
    [Parameter(Mandatory)][string]$ReportDirectory,
    [string]$ExpectedComputerName,
    [string]$IdentityPath
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
# Exit codes of the deployment are results to check, not terminating errors
$PSNativeCommandUseErrorActionPreference = $false

# Direct MSI download: WinDirStat rather than PuTTY, whose host is not a trusted download
# domain of the engine. URL and hash come from the winget manifest WinDirStat.WinDirStat 2.9.3.
$DirectDownloadUrl = 'https://github.com/windirstat/windirstat/releases/download/release/v2.9.3/WinDirStat-x64.msi'
$DirectDownloadSha256 = '96C4C4BEB63C7C5AD6B1A206F96560D7A9A2B6063F3CD175A82F392977A9AF5D'
# Settings the profile requests, so that "nothing changed" has something to prove
$RequestedDnsServers = @('9.9.9.9', '1.1.1.1')
$ExplorerAdvancedKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
# Where the engine prepares a download. The acceptance runs elevated, so only the protected
# folder of Program Files is accepted; the other places are known to name what was used
$DownloadFolderPattern = '^(WinForge_|WinForge-staging-)[0-9a-f]{32}$'
$StagingRootName = 'WinForge-staging'
$ProtectedDownloadPlace = 'Program Files'
$DownloadSourcePattern = '\\WinForge(_|-staging-)[0-9a-f]{32}(\\|$)'
# Files whose removal harms nothing and that any installer would write again
$HarmlessExtensions = @('.txt', '.log', '.md', '.htm', '.html', '.rtf', '.chm', '.url')
$RequiredDotNetRuntime = 'Microsoft.WindowsDesktop.App 10.'
$VCRuntimeKeys = @(
    'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x86'
)
$RestartLine = 'Restarting the deployment in PowerShell 7'
$PrerequisiteCompletedLine = 'Prerequisite installation workflow completed'
# Header of a log written by the Windows PowerShell part of a run
$WindowsPowerShellHeader = '^PowerShell: 5\.'
$AdministratorsSid = 'S-1-5-32-544'
# Everyone, Authenticated Users, Users
$UserSids = @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545')
# Write, append, attributes, delete, change permissions, take ownership, generic write and all
$WriteRightsMask = 0x500D0156

function Test-AcceptanceHostAllowed {
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$GitHubActions,
        [AllowNull()][AllowEmptyString()][string]$RunnerEnvironment,
        [AllowNull()][AllowEmptyString()][string]$ExpectedComputerName,
        [Parameter(Mandatory)][string]$ComputerName
    )
    # A name that was given must be right, on a runner too
    if ($ExpectedComputerName) { return $ExpectedComputerName -ieq $ComputerName }
    return $GitHubActions -ceq 'true' -and $RunnerEnvironment -ceq 'github-hosted'
}

function Get-AcceptanceApplication {
    param(
        [Parameter(Mandatory)][string]$DirectUrl,
        [Parameter(Mandatory)][string]$Sha256
    )
    @(
        [pscustomobject]@{ AppId = 'NotepadPlusPlus'; Name = 'Notepad++'; Source = 'Winget'; Identifier = 'Notepad++.Notepad++'; Sha256 = $null; ChocolateyName = 'notepadplusplus'; TestModeSources = 'Winget:Notepad++.Notepad++'; ProgramPath = 'Notepad++\notepad++.exe'; UninstallName = 'Notepad++*' }
        [pscustomobject]@{ AppId = 'WinMerge'; Name = 'WinMerge'; Source = 'Chocolatey'; Identifier = 'winmerge'; Sha256 = $null; ChocolateyName = 'winmerge'; TestModeSources = 'Choco:winmerge'; ProgramPath = 'WinMerge\WinMergeU.exe'; UninstallName = 'WinMerge*' }
        # Test mode names no direct URL: an empty list proves that no other source is left
        [pscustomobject]@{ AppId = 'WinDirStat'; Name = 'WinDirStat'; Source = 'DirectUrl'; Identifier = $DirectUrl; Sha256 = $Sha256; ChocolateyName = 'windirstat'; TestModeSources = ''; ProgramPath = 'WinDirStat\WinDirStat.exe'; UninstallName = 'WinDirStat*' }
    )
}

function New-AcceptanceProfile {
    param(
        [Parameter(Mandatory)][object[]]$Application,
        [Parameter(Mandatory)][string[]]$DnsServers
    )
    $references = foreach ($item in $Application) {
        # The override replaces every source: only the one under test remains
        $sources = [ordered]@{ Winget = $null; Chocolatey = $null; Store = $null; DirectUrl = $null }
        $sources[$item.Source] = $item.Identifier
        if ($item.Sha256) { $sources['ExpectedSHA256'] = $item.Sha256 }
        [ordered]@{ AppId = $item.AppId; Overrides = [ordered]@{ Sources = $sources } }
    }
    [ordered]@{
        Name = 'ReleaseAcceptance'
        Description = 'Release acceptance: one application per source'
        Version = '1.0.0'
        Inherits = @()
        Applications = @($references)
        SystemConfig = [ordered]@{
            Network = @{ DnsServers = $DnsServers }
            Privacy = @{ DisableTelemetry = $true }
            Performance = @{ OptimizeServices = $true }
            Explorer = @{ ShowFileExtensions = $true }
        }
    }
}

function New-AcceptanceReport {
    # With a path, the report is written after each check: a killed script keeps its results
    param([string]$Path, $Identity)
    [pscustomobject]@{
        Computer = $env:COMPUTERNAME
        Identity = $Identity
        At = [datetime]::UtcNow.ToString('o')
        Path = $Path
        Checks = [System.Collections.Generic.List[object]]::new()
        Notes = [System.Collections.Generic.List[string]]::new()
        Warnings = [System.Collections.Generic.List[string]]::new()
    }
}

function Save-AcceptanceReport {
    param([Parameter(Mandatory)]$Report)
    if ($Report.Path) { $Report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Report.Path -Encoding utf8 }
}

function Add-AcceptanceCheck {
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Passed,
        [AllowEmptyString()][string]$Detail = ''
    )
    $Report.Checks.Add([pscustomobject]@{ Name = $Name; Passed = $Passed; Detail = $Detail })
    Write-Host ('[{0}] {1} {2}' -f $(if ($Passed) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
    Save-AcceptanceReport -Report $Report
}

function Invoke-AcceptanceCheck {
    # The test returns a detail text and throws when the check fails
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )
    try {
        $detail = (@(& $Test) -join ' ')
        Add-AcceptanceCheck -Report $Report -Name $Name -Passed $true -Detail $detail
    } catch {
        Add-AcceptanceCheck -Report $Report -Name $Name -Passed $false -Detail $_.Exception.Message
    }
}

function Test-AcceptancePassed {
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Report)
    return $Report.Checks.Count -gt 0 -and @($Report.Checks | Where-Object { -not $_.Passed }).Count -eq 0
}

function ConvertTo-AcceptanceSummary {
    param([Parameter(Mandatory)]$Report)
    $failed = @($Report.Checks | Where-Object { -not $_.Passed }).Count
    '## Release acceptance: engine'
    ''
    "$($Report.Checks.Count) checks, $failed failed."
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
    foreach ($section in @(@{ Title = 'Notes (not checks)'; Lines = $Report.Notes }, @{ Title = 'Warnings of the first deployment'; Lines = $Report.Warnings })) {
        if ($section.Lines.Count) {
            ''
            "### $($section.Title)"
            ''
            foreach ($line in $section.Lines) { "- $($line -replace '\r?\n', ' ')" }
        }
    }
}

function Get-DownloadFolder {
    # Download folders below each root, directly or in its staging folder
    param([Parameter(Mandatory)][string[]]$Root)
    foreach ($path in $Root) {
        @(Get-ChildItem -LiteralPath $path -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $DownloadFolderPattern } | ForEach-Object FullName)
        @(Get-ChildItem -LiteralPath (Join-Path $path $StagingRootName) -Force -ErrorAction SilentlyContinue |
                ForEach-Object FullName)
    }
}

function Get-DownloadPlace {
    # Name of the root that holds a download folder, or nothing
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Folder,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Root
    )
    $path = $Folder.TrimEnd('\')
    if (-not $path -or (Split-Path $path -Leaf) -notmatch $DownloadFolderPattern) { return }
    $parent = Split-Path $path -Parent
    if ((Split-Path $parent -Leaf) -eq $StagingRootName) { $parent = Split-Path $parent -Parent }
    # Full paths: an installer may record the short form of TEMP
    $parent = [IO.Path]::GetFullPath($parent).TrimEnd('\')
    foreach ($place in $Root.Keys) {
        if ([IO.Path]::GetFullPath($Root[$place]).TrimEnd('\') -ieq $parent) { return $place }
    }
}

function Get-StagingSecurityProblem {
    param([Parameter(Mandatory)][System.Security.AccessControl.FileSystemSecurity]$Security)
    $sidType = [Security.Principal.SecurityIdentifier]
    $owner = $Security.GetOwner($sidType).Value
    if ($owner -ne $AdministratorsSid) { "owned by $owner, not by Administrators" }
    foreach ($rule in $Security.GetAccessRules($true, $true, $sidType)) {
        if ($rule.AccessControlType -eq 'Allow' -and $UserSids -contains $rule.IdentityReference.Value -and
            ([int]$rule.FileSystemRights -band $WriteRightsMask)) {
            "$($rule.IdentityReference.Value) may write: $($rule.FileSystemRights)"
        }
    }
}

function Assert-StagingRoot {
    # The engine keeps the root after use: without it, no download was prepared there
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw "No $Path folder." }
    $problems = @(Get-StagingSecurityProblem -Security (Get-Acl -LiteralPath $Path))
    if ($problems.Count) { throw "$Path is $($problems -join '; ')" }
    $Path
}

function Assert-SourceReport {
    # "name [healthy/total]" then one line per source, as Get-SourceHealthReport writes them
    param(
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line,
        [Parameter(Mandatory)][string]$Name
    )
    $header = "^\s*$([regex]::Escape($Name)) \[(\d+)/(\d+)\]"
    for ($index = 0; $index -lt @($Line).Count; $index++) {
        if ($Line[$index] -notmatch $header) { continue }
        $healthy = [int]$Matches[1]
        $total = [int]$Matches[2]
        $found = $Line[$index].Trim()
        if ($healthy -ge 1 -and $healthy -eq $total) { return "$found;" }
        $sources = @(for ($next = $index + 1; $next -lt $Line.Count -and $Line[$next] -match '^\s+\[(OK|FAIL|SKIP|\?\?)\]'; $next++) { $Line[$next].Trim() })
        throw "Not every source is healthy: $found $($sources -join '; ')"
    }
    throw "The report does not name $Name."
}

function Test-WindowsPowerShellLog {
    [OutputType([bool])]
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line)
    return [bool]@($Line -match $WindowsPowerShellHeader).Count
}

function Format-DeploymentDuration {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][timespan]$Duration
    )
    "Duration of the deployment '$Label': $($Duration.ToString('hh\:mm\:ss'))"
}

function Get-AcceptanceErrorLine {
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line)
    # The deployment summary writes "Failed: 0" at error level: a count of zero is not an error
    @($Line | Where-Object { $_ -match '\[Error\]' -and $_ -notmatch '\[Error\]\s{2,}[^:\[\]]+:\s0\s*$' })
}

function Get-PrerequisiteProblemLine {
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line)
    # A failed step is only a warning for the deployment, which goes on and exits with 0
    @($Line | Where-Object { $_ -match 'Prerequisite step \S+ (did not complete|failed)|finished with failed steps|Some prerequisite steps failed|Prerequisite installation failed' })
}

if (-not (Test-AcceptanceHostAllowed -GitHubActions $env:GITHUB_ACTIONS -RunnerEnvironment $env:RUNNER_ENVIRONMENT `
            -ExpectedComputerName $ExpectedComputerName -ComputerName $env:COMPUTERNAME)) {
    throw 'This script installs software. It runs on a GitHub-hosted runner, or on a disposable machine named with -ExpectedComputerName.'
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run the acceptance elevated.' }
if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, 'Install Notepad++, WinMerge, WinDirStat and the WinForge prerequisites')) { return }

$packageRoot = (Resolve-Path -LiteralPath $PackagePath).Path
$deployScript = Join-Path $packageRoot 'Deploy-Win11Environment.ps1'
$reportRoot = (New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
$logDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinForge\Logs'
$identity = if ($IdentityPath) { Get-Content -LiteralPath $IdentityPath -Raw | ConvertFrom-Json }
$report = New-AcceptanceReport -Path (Join-Path $reportRoot 'release-acceptance.json') -Identity $identity
$applications = @(Get-AcceptanceApplication -DirectUrl $DirectDownloadUrl -Sha256 $DirectDownloadSha256)
# The 64-bit Program Files, whatever process asks
$programFiles = $env:ProgramW6432
$downloadRoots = [ordered]@{ 'TEMP' = $env:TEMP; 'ProgramData' = $env:ProgramData; 'Program Files' = $programFiles }

function Get-UninstallEntry {
    Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] } |
        ForEach-Object {
            $version = if ($_.PSObject.Properties['DisplayVersion']) { $_.DisplayVersion } else { '' }
            $date = if ($_.PSObject.Properties['InstallDate']) { $_.InstallDate } else { '' }
            $source = if ($_.PSObject.Properties['InstallSource']) { $_.InstallSource } else { '' }
            [pscustomobject]@{ Name = [string]$_.DisplayName; Version = [string]$version; InstallDate = [string]$date; InstallSource = [string]$source; Key = $_.PSPath }
        }
}

function Get-ApplicationState {
    param([Parameter(Mandatory)]$Application)
    $path = Join-Path $env:ProgramFiles $Application.ProgramPath
    $file = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    $entries = @(Get-UninstallEntry | Where-Object { $_.Name -like $Application.UninstallName })
    [pscustomobject]@{
        Path = $path
        FilePresent = [bool]$file
        Entries = $entries
        Fingerprint = "$(if ($file) { $file.LastWriteTimeUtc.ToString('o') })|$(($entries | Sort-Object Key | ForEach-Object { "$($_.Name)=$($_.Version)@$($_.InstallDate)" }) -join ';')"
    }
}

function Get-SettingSnapshot {
    $services = (Get-Content -LiteralPath (Join-Path $packageRoot 'Config\SystemSettings.json') -Raw | ConvertFrom-Json).Services
    $names = @($services.ToDisable) + @($services.ToManual) + @('DiagTrack') | Sort-Object -Unique
    $lines = @(Get-DnsClientServerAddress -AddressFamily IPv4 | Sort-Object InterfaceAlias |
            ForEach-Object { "dns $($_.InterfaceAlias)=$($_.ServerAddresses -join ',')" })
    $lines += @(Get-CimInstance Win32_Service | Where-Object { $names -contains $_.Name } | Sort-Object Name |
            ForEach-Object { "service $($_.Name)=$($_.StartMode)" })
    $advanced = Get-ItemProperty -Path $ExplorerAdvancedKey -ErrorAction SilentlyContinue
    $lines += "explorer HideFileExt=$(if ($advanced -and $advanced.PSObject.Properties['HideFileExt']) { $advanced.HideFileExt })"
    return $lines
}

function Assert-SameLine {
    param([string[]]$Before, [string[]]$After, [string]$What)
    $difference = @(Compare-Object -ReferenceObject @($Before) -DifferenceObject @($After))
    if ($difference.Count) {
        throw "$What changed: $(($difference | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }) -join '; ')"
    }
}

function Get-ChocolateyPackageFolder {
    # Read from the folders of Chocolatey, without asking WinForge
    param([Parameter(Mandatory)]$Application)
    $root = if ($env:ChocolateyInstall) { $env:ChocolateyInstall } else { Join-Path $env:ProgramData 'chocolatey' }
    @(Get-ChildItem -Path (Join-Path $root "lib\$($Application.ChocolateyName)*") -Directory -ErrorAction SilentlyContinue | ForEach-Object Name)
}

function Assert-InstallationSource {
    # Evidence from outside WinForge that the source under test did the installation
    param([Parameter(Mandatory)]$Application)
    $folders = @(Get-ChocolateyPackageFolder $Application)
    if ($Application.Source -eq 'Chocolatey') {
        if ($folders -notcontains $Application.ChocolateyName) { throw 'Chocolatey holds no package folder for it.' }
        return "Chocolatey package folder $($folders -join ', ')"
    }
    if ($folders.Count) { throw "Chocolatey installed it: $($folders -join ', ')" }
    if ($Application.Source -eq 'DirectUrl') {
        $sources = @((Get-ApplicationState $Application).Entries | ForEach-Object InstallSource)
        $match = @($sources | Where-Object { $_ -match $DownloadSourcePattern })
        if (-not $match.Count) { throw "Not installed from a download folder of WinForge: '$($sources -join "', '")'" }
        $place = Get-DownloadPlace -Folder $match[0] -Root $downloadRoots
        if (-not $place) { throw "Unexpected place for a download folder: $($match[0])" }
        if ($place -ne $ProtectedDownloadPlace) { throw "Prepared in $place, not in ${ProtectedDownloadPlace}: $($match[0])" }
        return "installed from $($match[0]), place used: $place"
    }
    $listed = & winget.exe list --exact --id $Application.Identifier --accept-source-agreements 2>&1
    if ($LASTEXITCODE -ne 0) { throw "winget does not list it (exit code $LASTEXITCODE): $(@($listed)[-1])" }
    'listed by winget, no Chocolatey package folder'
}

function Assert-RestartedInPowerShell7 {
    param($Run)
    if (-not ($Run.Lines -match $RestartLine)) { throw 'The deployment did not restart in PowerShell 7.' }
}

function Test-UnbypassedRun {
    # Records what the Internet mark does without -ExecutionPolicy Bypass. A note, not a check:
    # the scripts are not signed.
    param([Parameter(Mandatory)][string]$ProfilePath)
    $preference = $env:PSExecutionPolicyPreference
    try {
        $env:PSExecutionPolicyPreference = $null
        $output = @(& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $deployScript -ProfileName $ProfilePath -TestMode -SkipPrerequisites 2>&1 |
                ForEach-Object { "$_" })
        $exitCode = $LASTEXITCODE
    } finally {
        $env:PSExecutionPolicyPreference = $preference
    }
    $output | Set-Content -LiteralPath (Join-Path $reportRoot 'remote-signed.console.txt') -Encoding utf8
    "Test mode under RemoteSigned, without Bypass: exit code $exitCode. First output: $($output | Where-Object { $_.Trim() } | Select-Object -First 1)"
}

function Invoke-Deployment {
    # Runs the packaged script as a user does, from Windows PowerShell 5.1
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$ProfilePath,
        [string[]]$Switches = @()
    )
    $known = @(Get-ChildItem -LiteralPath $logDirectory -Filter 'deployment_*.log' -ErrorAction SilentlyContinue | ForEach-Object Name)
    Write-Host "::group::Deployment: $Label"
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $deployScript -ProfileName $ProfilePath @Switches 2>&1 |
        Tee-Object -FilePath (Join-Path $reportRoot "$Label.console.txt") | Out-Host
    $exitCode = $LASTEXITCODE
    Write-Host '::endgroup::'
    $report.Notes.Add((Format-DeploymentDuration -Label $Label -Duration $watch.Elapsed))
    $new = @(Get-ChildItem -LiteralPath $logDirectory -Filter 'deployment_*.log' -ErrorAction SilentlyContinue |
            Where-Object { $known -notcontains $_.Name })
    $lines = [System.Collections.Generic.List[string]]::new()
    $windowsPowerShellLines = [System.Collections.Generic.List[string]]::new()
    foreach ($log in $new) {
        $content = [string[]]@(Get-Content -LiteralPath $log.FullName -Encoding UTF8)
        $lines.AddRange($content)
        if (Test-WindowsPowerShellLog -Line $content) { $windowsPowerShellLines.AddRange($content) }
    }
    [pscustomobject]@{
        ExitCode = $exitCode
        Lines = $lines.ToArray()
        WindowsPowerShellLines = $windowsPowerShellLines.ToArray()
        # Some reports go to the console only
        ConsoleLines = @(Get-Content -LiteralPath (Join-Path $reportRoot "$Label.console.txt") -Encoding UTF8)
    }
}

function Assert-ExitCode {
    param($Run, [int]$Expected)
    if ($Run.ExitCode -ne $Expected) { throw "Exit code $($Run.ExitCode), expected $Expected." }
    "exit code $($Run.ExitCode)"
}

function Assert-NoErrorLine {
    param($Run)
    if ($Run.Lines.Count -eq 0) { throw 'The run wrote no deployment log.' }
    $errors = @(Get-AcceptanceErrorLine -Line $Run.Lines)
    if ($errors.Count) { throw "$($errors.Count) error lines, first: $($errors[0])" }
    "$($Run.Lines.Count) log lines"
}

try {
    # A precondition of the run, not a result: the deployments below use -ExecutionPolicy Bypass
    $mark = Get-Content -LiteralPath $deployScript -Stream 'Zone.Identifier' -Raw -ErrorAction SilentlyContinue
    if ($mark -notmatch 'ZoneId=3') {
        Add-AcceptanceCheck -Report $report -Name 'Precondition: the package is marked as downloaded' -Passed $false -Detail 'No Internet mark on Deploy-Win11Environment.ps1.'
    }
    $report.Notes.Add('The package files carry the Internet mark. The deployments are proved with -ExecutionPolicy Bypass only.')
    foreach ($application in $applications) {
        Invoke-AcceptanceCheck $report "$($application.Name) is absent before the run" {
            $state = Get-ApplicationState $application
            if ($state.FilePresent -or $state.Entries.Count) { throw "Already present: $($state.Path) $(($state.Entries | ForEach-Object Name) -join ', ')" }
            $folders = @(Get-ChocolateyPackageFolder $application)
            if ($folders.Count) { throw "Chocolatey already holds: $($folders -join ', ')" }
        }
    }

    $profileDirectory = (New-Item -ItemType Directory -Force -Path (Join-Path $reportRoot 'acceptance profile')).FullName
    $profilePath = Join-Path $profileDirectory 'ReleaseAcceptance.json'
    New-AcceptanceProfile -Application $applications -DnsServers $RequestedDnsServers |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $profilePath -Encoding utf8

    $settings = @(Get-SettingSnapshot)
    $downloadsBefore = @(Get-DownloadFolder -Root @($downloadRoots.Values))

    # Without this, an exit code of 0 below would prove nothing
    $missing = Invoke-Deployment -Label 'missing-profile' -ProfilePath (Join-Path $profileDirectory 'Missing.json') -Switches '-TestMode', '-SkipPrerequisites'
    Invoke-AcceptanceCheck $report 'A missing profile ends with exit code 1' { Assert-ExitCode $missing 1 }

    $report.Notes.Add((Test-UnbypassedRun -ProfilePath $profilePath))

    $entriesBefore = @(Get-UninstallEntry | ForEach-Object { "$($_.Name)=$($_.Version)" } | Sort-Object)
    $preview = Invoke-Deployment -Label 'test-mode' -ProfilePath $profilePath -Switches '-TestMode'
    Invoke-AcceptanceCheck $report 'Test mode succeeds' { Assert-ExitCode $preview 0 }
    foreach ($application in $applications) {
        Invoke-AcceptanceCheck $report "Test mode lists $($application.Name)" {
            $expected = "$($application.Name) - Would install from: $($application.TestModeSources)"
            if (-not ($preview.Lines -match "$([regex]::Escape($expected.TrimEnd()))\s*$")) { throw "No line '$expected'." }
        }
    }
    Invoke-AcceptanceCheck $report 'Test mode installs nothing' {
        Assert-SameLine $entriesBefore @(Get-UninstallEntry | ForEach-Object { "$($_.Name)=$($_.Version)" } | Sort-Object) 'Installed software'
        foreach ($application in $applications) {
            if ((Get-ApplicationState $application).FilePresent) { throw "$($application.Name) was installed." }
        }
    }
    Invoke-AcceptanceCheck $report 'Test mode changes no Windows setting' { Assert-SameLine $settings @(Get-SettingSnapshot) 'Settings' }
    Invoke-AcceptanceCheck $report 'Test mode logs no error' { Assert-NoErrorLine $preview }

    $first = Invoke-Deployment -Label 'deployment' -ProfilePath $profilePath
    foreach ($line in @($first.Lines -match '\[Warning\]')) { $report.Warnings.Add($line) }
    Invoke-AcceptanceCheck $report 'Deployment succeeds' { Assert-ExitCode $first 0 }
    Invoke-AcceptanceCheck $report 'Deployment restarts in PowerShell 7' { Assert-RestartedInPowerShell7 $first }
    Invoke-AcceptanceCheck $report 'Every prerequisite step completes' {
        if (-not ($first.Lines -match $PrerequisiteCompletedLine)) { throw "No line '$PrerequisiteCompletedLine'." }
        $problems = @(Get-PrerequisiteProblemLine -Line $first.Lines)
        if ($problems.Count) { throw "$($problems.Count) problem lines, first: $($problems[0])" }
    }
    Invoke-AcceptanceCheck $report '.NET Desktop Runtime 10 is present' {
        $found = @(& (Join-Path $env:ProgramFiles 'dotnet\dotnet.exe') --list-runtimes | Where-Object { $_.StartsWith($RequiredDotNetRuntime) })
        if (-not $found.Count) { throw 'Not listed by dotnet --list-runtimes.' }
        $found[-1]
    }
    Invoke-AcceptanceCheck $report 'The Visual C++ redistributables are present' {
        foreach ($key in $VCRuntimeKeys) {
            if ((Get-ItemProperty -Path $key).Installed -ne 1) { throw "Not installed: $key" }
        }
    }
    Invoke-AcceptanceCheck $report 'Java runs' {
        # An installation changes the Path of the machine, not the one of this process
        $env:Path = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'), $env:Path) -join ';'
        $output = @(& java.exe -version 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0) { throw "java -version ended with $LASTEXITCODE." }
        $output[0]
    }
    foreach ($application in $applications) {
        Invoke-AcceptanceCheck $report "$($application.Name) is installed ($($application.Source))" {
            $state = Get-ApplicationState $application
            if (-not $state.FilePresent) { throw "Program file is missing: $($state.Path)" }
            if (-not $state.Entries.Count) { throw 'No uninstall entry.' }
            "$($state.Entries[0].Name) $($state.Entries[0].Version)"
        }
        Invoke-AcceptanceCheck $report "$($application.Name) was installed by $($application.Source)" { Assert-InstallationSource $application }
    }
    Invoke-AcceptanceCheck $report 'The package detects the three applications with a version' {
        Import-Module (Join-Path $packageRoot 'Modules\ApplicationDatabase.psm1')
        Import-Module (Join-Path $packageRoot 'Modules\ApplicationDetection.psm1')
        $packages = @($applications | ForEach-Object { ConvertTo-ProfileApplication -App (Get-ApplicationById -AppId $_.AppId) })
        $status = Get-ApplicationsInstallationStatus -Applications $packages -Refresh
        foreach ($application in $applications) {
            $found = $status[$application.AppId]
            if (-not $found.IsInstalled -or -not $found.Version) { throw "$($application.Name): installed=$($found.IsInstalled) version=$($found.Version)" }
            "$($application.Name) $($found.Version);"
        }
    }
    Invoke-AcceptanceCheck $report 'Deployment changes no Windows setting without -ApplySystemConfig' { Assert-SameLine $settings @(Get-SettingSnapshot) 'Settings' }
    Invoke-AcceptanceCheck $report 'Deployment logs no error' { Assert-NoErrorLine $first }

    # The control above ran in Windows PowerShell; this one takes the path of a real deployment
    $failing = Invoke-Deployment -Label 'missing-profile-real' -ProfilePath (Join-Path $profileDirectory 'Missing.json')
    Invoke-AcceptanceCheck $report 'A failed real deployment ends with exit code 1' {
        Assert-RestartedInPowerShell7 $failing
        Assert-ExitCode $failing 1
    }

    # An installer that runs again writes these files back, whatever the logs say
    $removed = @(foreach ($application in $applications) {
            $folder = Split-Path (Join-Path $env:ProgramFiles $application.ProgramPath) -Parent
            $file = Get-ChildItem -LiteralPath $folder -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $HarmlessExtensions -contains $_.Extension } | Sort-Object FullName | Select-Object -First 1
            if ($file) {
                Remove-Item -LiteralPath $file.FullName -Force
                $file.FullName
            } else {
                $report.Notes.Add("$($application.Name): no harmless file to remove before the second run.")
            }
        })

    $fingerprints = @($applications | ForEach-Object { "$($_.Name) $((Get-ApplicationState $_).Fingerprint)" })
    $second = Invoke-Deployment -Label 'second-deployment' -ProfilePath $profilePath
    Invoke-AcceptanceCheck $report 'Second deployment succeeds' { Assert-ExitCode $second 0 }
    Invoke-AcceptanceCheck $report 'Second deployment restarts in PowerShell 7' { Assert-RestartedInPowerShell7 $second }
    Invoke-AcceptanceCheck $report 'Second deployment does not bring back a removed file' {
        if (-not $removed.Count) { throw 'No file could be removed, so nothing is proved.' }
        $back = @($removed | Where-Object { Test-Path -LiteralPath $_ })
        if ($back.Count) { throw "Written again: $($back -join ', ')" }
        "$($removed.Count) files stay absent"
    }
    foreach ($application in $applications) {
        Invoke-AcceptanceCheck $report "Second deployment says $($application.Name) is already installed" {
            $name = [regex]::Escape($application.Name)
            if (-not ($second.Lines -match "$name is already installed")) { throw 'No "already installed" line.' }
            if ($second.Lines -match "Completed: $name") { throw 'The log reports an installation.' }
            # Written as soon as the deployment finds it absent, whatever the package manager answers next
            if (-not ($first.Lines -match "Installing: $name")) { throw 'The first run has no "Installing" line: its absence here proves nothing.' }
            if ($second.Lines -match "Installing: $name") { throw 'The second run started an installation.' }
        }
    }
    Invoke-AcceptanceCheck $report 'Second deployment installs nothing' {
        Assert-SameLine $fingerprints @($applications | ForEach-Object { "$($_.Name) $((Get-ApplicationState $_).Fingerprint)" }) 'Installed applications'
    }
    Invoke-AcceptanceCheck $report 'Second deployment changes no Windows setting' { Assert-SameLine $settings @(Get-SettingSnapshot) 'Settings' }
    Invoke-AcceptanceCheck $report 'Second deployment logs no error' { Assert-NoErrorLine $second }
    Invoke-AcceptanceCheck $report 'No download folder is left' {
        # Without a download, an empty result would mean nothing
        foreach ($application in @($applications | Where-Object Source -EQ 'DirectUrl')) { $null = Assert-InstallationSource $application }
        $left = @(Get-DownloadFolder -Root @($downloadRoots.Values) | Where-Object { $downloadsBefore -notcontains $_ })
        if ($left.Count) { throw "Left behind: $($left -join ', ')" }
        "no new folder below $($downloadRoots.Keys -join ', ')"
    }
    Invoke-AcceptanceCheck $report 'The staging folder of Program Files is closed to Users' {
        Assert-StagingRoot -Path (Join-Path $programFiles $StagingRootName)
    }
    Invoke-AcceptanceCheck $report 'Java step: the second deployment says Java is already installed' {
        $locale = Get-Content -LiteralPath (Join-Path $packageRoot 'Config\Locales\en.json') -Raw -Encoding UTF8 |
            ConvertFrom-Json -AsHashtable
        $expected = $locale.prerequisites.java.already_installed
        if (-not $second.WindowsPowerShellLines.Count) { throw 'No log of the Windows PowerShell part of the run.' }
        if (-not ($second.WindowsPowerShellLines -match [regex]::Escape($expected))) { throw "No line '$expected'." }
    }

    # Last, so that a failure here leaves the checks above untouched
    $validation = Invoke-Deployment -Label 'validate-sources' -ProfilePath $profilePath -Switches '-ValidateSources', '-TestMode'
    Invoke-AcceptanceCheck $report 'Source validation succeeds' { Assert-ExitCode $validation 0 }
    Invoke-AcceptanceCheck $report 'Source validation reports the three applications' {
        foreach ($application in $applications) { Assert-SourceReport -Line $validation.ConsoleLines -Name $application.Name }
    }
} catch {
    Add-AcceptanceCheck -Report $report -Name 'The acceptance ran to its end' -Passed $false -Detail $_.Exception.Message
} finally {
    if (Test-Path -LiteralPath $logDirectory) {
        Copy-Item -LiteralPath $logDirectory -Destination (Join-Path $reportRoot 'winforge-logs') -Recurse -Force -ErrorAction Continue
    }
    Save-AcceptanceReport -Report $report
    $summary = @(ConvertTo-AcceptanceSummary -Report $report)
    $summary | Set-Content -LiteralPath (Join-Path $reportRoot 'summary.md') -Encoding utf8
    if ($env:GITHUB_STEP_SUMMARY) { $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 }
}
if (-not (Test-AcceptancePassed -Report $report)) { exit 1 }
# Explicit, so that a caller never reads the exit code of an earlier native command
exit 0
