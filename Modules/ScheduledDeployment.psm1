<#
.SYNOPSIS
    WinForge - Scheduled Deployment Manager v3.7.2

.DESCRIPTION
    Module for managing scheduled deployments:
    - Create scheduled tasks for automated deployments
    - List, edit, and cancel scheduled deployments
    - Support for one-time and recurring schedules
    - Integration with Windows Task Scheduler

.NOTES
    Author: Julien Bombled
    v3.7.2
    Requires: PowerShell 5.1+, Administrator privileges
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
$script:CoreModulePath = Join-Path $script:RepositoryRoot 'Core\Core.psm1'

if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:CoreModulePath) {
        Import-Module -Name $script:CoreModulePath -Force
    }
}

# Import Localization module for i18n support
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        Import-Module -Name $script:LocalizationModulePath -Force
    }
}

Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\DirectoryTrust.psm1')

# === CONSTANTS ===
$script:TaskNamePrefix = 'WinForge_Deployment_'
$script:LegacyTaskNamePrefix = 'Win11Forge_Deployment_'
$script:TaskFolder = '\WinForge\'
$script:LegacyTaskFolder = '\Win11Forge\'
$script:ScheduledDeploymentsPath = Join-Path $script:RepositoryRoot 'Config\scheduled-deployments.json'
# Parent of this folder receives the same protection. ProgramData\WinForge, used by the published
# version, is never read, repaired or deleted: any user can add files and folders to it.
$script:ProfileSnapshotRoot = Join-Path (Get-ProgramDataDirectory) 'WinForgeProtected\ScheduledProfiles'
# Private copy of the engine executed by the SYSTEM task, one per deployment
$script:EngineDirectoryName = 'Engine'
$script:EngineLauncherName = 'Deploy-Win11Environment.ps1'
# What the launcher loads relative to its own folder; an absent folder is skipped
$script:EngineFolders = @('Core', 'Modules', 'Config', 'Apps', 'Profiles', 'Schemas')
# \z, not $: $ also matches before a trailing line feed
$script:DeploymentIdPattern = '\A[0-9a-f]{8}\z'
# Same limit as ProfileManager: a longer profile would be scheduled, then not found at run time
$script:ProfileNameMaxLength = 64
# Same rule as ProfileManager: a dot only between two other allowed characters
$script:ProfileNamePattern = '^[\p{L}\p{N}_ -]+(\.[\p{L}\p{N}_ -]+)*\z'
# Only these may own, or change, a folder whose content SYSTEM runs or reads
$script:TrustedSids = @('S-1-5-18', 'S-1-5-32-544')
$script:AdministratorsSid = 'S-1-5-32-544'
# Local time, without offset, of a trigger start
$script:TriggerTimeFormat = 'yyyy-MM-ddTHH:mm:ss'
# Below the Program Files and the system folder. Never PATH: SYSTEM runs what the task names
$script:PowerShell7RelativePath = 'PowerShell\7\pwsh.exe'
$script:WindowsPowerShellRelativePath = 'WindowsPowerShell\v1.0\powershell.exe'
# Why a schedule has to be created again
$script:ReasonUnprotected = 'Unprotected'
$script:ReasonMissingProgram = 'MissingProgram'
# Trigger type behind each CIM class of a trigger read from the Task Scheduler
$script:TriggerTypeByClass = @{
    MSFT_TaskTimeTrigger   = 'OneTime'
    MSFT_TaskDailyTrigger  = 'Daily'
    MSFT_TaskWeeklyTrigger = 'Weekly'
    MSFT_TaskBootTrigger   = 'AtStartup'
    MSFT_TaskLogonTrigger  = 'AtLogon'
}
$script:TriggersWithTime = @('OneTime', 'Daily', 'Weekly')
$script:SystemSid = 'S-1-5-18'
$script:ProfileExtension = '.json'
$script:CatalogueRelativePath = 'Apps\Database\applications.json'
$script:RemovedListRelativePath = 'Config\removed-applications.json'
# A task replaced closer to its start than this could miss it, or run twice
$script:UpdateStartMarginMinutes = 10
# Script run by the task: it moves the temporary folder before anything of the engine loads
$script:TaskLauncherName = 'Start-ScheduledRun.ps1'
$script:TaskLauncherContent = @'
param(
    [Parameter(Mandatory)][string]$ProfileName,
    [switch]$Parallel,
    [switch]$TestMode
)
$ErrorActionPreference = 'Stop'
# A run stopped at its time limit does not reach its own cleanup
Get-ChildItem -LiteralPath $PSScriptRoot -Directory -Filter 'Temp-*' |
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
# Users can add files to the machine temporary folder, beside an extracted installer
$temporary = Join-Path $PSScriptRoot ('Temp-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $temporary -ItemType Directory
$env:TEMP = $temporary
$env:TMP = $temporary
$engineArguments = @{ ProfileName = $ProfileName }
if ($Parallel) { $engineArguments.Parallel = $true }
if ($TestMode) { $engineArguments.TestMode = $true }
# Same process: stopping the task stops the engine with it
try {
    & (Join-Path $PSScriptRoot 'Engine\Deploy-Win11Environment.ps1') @engineArguments
    $exitCode = $LASTEXITCODE
}
finally {
    Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction SilentlyContinue
}
exit $exitCode
'@

function Resolve-ScheduledProfileFile {
    <#
    .SYNOPSIS
        Finds the file of a profile name as Get-ProfilePath does, over several directories.
    .DESCRIPTION
        The exact <name>.json is looked for in every directory first, then the name without
        its extension. Returns the name of the file found, without .json, so that one profile
        written both ways has one key.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$ProfileName,
        [Parameter(Mandatory)][string[]]$Directories
    )
    $invalid = "Invalid or cyclic scheduled profile: $ProfileName"
    $stripped = $ProfileName
    if ($stripped.EndsWith($script:ProfileExtension, [System.StringComparison]::OrdinalIgnoreCase)) {
        $stripped = $stripped.Substring(0, $stripped.Length - $script:ProfileExtension.Length).Trim()
    }
    if ($ProfileName.Trim() -ne $ProfileName -or $stripped.Length -gt $script:ProfileNameMaxLength -or $stripped -notmatch $script:ProfileNamePattern) {
        throw [System.IO.InvalidDataException]::new($invalid)
    }
    $candidates = @($stripped)
    if ($ProfileName -ne $stripped -and $ProfileName -match $script:ProfileNamePattern) {
        if ($ProfileName.Length -le $script:ProfileNameMaxLength) {
            $candidates = @($ProfileName, $stripped)
        }
        elseif (@($Directories | Where-Object { Test-Path -LiteralPath (Join-Path $_ "$ProfileName$($script:ProfileExtension)") -PathType Leaf }).Count -gt 0) {
            throw [System.IO.InvalidDataException]::new($invalid)
        }
    }
    foreach ($candidate in $candidates) {
        foreach ($directory in $Directories) {
            $path = Join-Path $directory "$candidate$($script:ProfileExtension)"
            if (Test-Path -LiteralPath $path -PathType Leaf) { return @{ Name = $candidate; Path = $path } }
        }
    }
    throw [System.IO.FileNotFoundException]::new("Profile not found: $ProfileName")
}

function Get-ScheduledProfileBundle {
    <# .SYNOPSIS Captures a profile and its inheritance closure using GUI directory precedence. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$ProfileName,
        [Parameter(Mandatory)][string[]]$Directories,
        [Parameter()][hashtable]$Bundle = @{},
        [Parameter()][string[]]$Ancestors = @()
    )
    $file = Resolve-ScheduledProfileFile -ProfileName $ProfileName -Directories $Directories
    # From here the profile is known by the name of its file: Base and Base.json are one
    $name = $file.Name
    if ($Ancestors -contains $name -or $Ancestors.Count -ge 32) {
        throw [System.IO.InvalidDataException]::new("Invalid or cyclic scheduled profile: $ProfileName")
    }
    if ($Bundle.ContainsKey($name)) { return $Bundle }
    $source = $file.Path
    $content = Read-ProfileText -Path $source
    $profileData = $content | ConvertFrom-Json -ErrorAction Stop
    $Bundle[$name] = $content
    if ($profileData.PSObject.Properties['Inherits']) {
        foreach ($parent in @($profileData.Inherits)) {
            if ([string]::IsNullOrWhiteSpace($parent)) { continue }
            $null = Get-ScheduledProfileBundle -ProfileName $parent -Directories $Directories -Bundle $Bundle -Ancestors @($Ancestors + $name)
        }
    }
    return $Bundle
}

function Assert-ScheduledPathHasNoReparsePoint {
    <# .SYNOPSIS Refuses a path when it, or any of its parents, is a junction or a symbolic link. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $link = Find-ReparsePointInPath -Path $Path
    if ($link) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.reparsePoint' -DefaultValue 'Scheduled deployment storage must not traverse reparse points: {Path}' -Parameters @{ Path = $link }
        throw [System.IO.InvalidDataException]::new($msg)
    }
}

function Test-ScheduledDirectorySecurity {
    <#
    .SYNOPSIS
        Tells whether only Administrators and SYSTEM own and can change a folder.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Security.AccessControl.RawSecurityDescriptor]$Descriptor)

    return @(Get-DirectoryTrustViolation -Descriptor $Descriptor -TrustedSid $script:TrustedSids).Count -eq 0
}

function Protect-ScheduledProfileDirectory {
    <#
    .SYNOPSIS
        Creates a protected folder, or refuses an existing one that others could have prepared.
    .DESCRIPTION
        The security descriptor is part of the creation call, so there is no moment when the
        folder exists unprotected. An existing folder is never repaired: whoever created it
        may still hold a handle that a later change of permissions would not close.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $parent = Split-Path $Path -Parent
    if (Test-Path -LiteralPath $parent) { Assert-ScheduledPathHasNoReparsePoint -Path $parent }
    if (-not (Test-Path -LiteralPath $Path)) {
        $security = [System.Security.AccessControl.DirectorySecurity]::new()
        $security.SetAccessRuleProtection($true, $false)
        $security.SetOwner([System.Security.Principal.SecurityIdentifier]::new($script:AdministratorsSid))
        foreach ($sidText in $script:TrustedSids) {
            $sid = [System.Security.Principal.SecurityIdentifier]::new($sidText)
            $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        }
        if ($PSVersionTable.PSEdition -eq 'Core') {
            [System.IO.FileSystemAclExtensions]::Create([System.IO.DirectoryInfo]::new($Path), $security)
        }
        else {
            $null = [System.IO.Directory]::CreateDirectory($Path, $security)
        }
    }

    # Creation succeeds silently on an existing folder: always judge what is on disk
    Assert-ScheduledDirectoryTrusted -Path $Path
}

function Assert-ScheduledDirectoryTrusted {
    <#
    .SYNOPSIS
        Refuses a folder that is a link, or that others than Administrators and SYSTEM control.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    Assert-ScheduledPathHasNoReparsePoint -Path $Path
    $bytes = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
    if (-not (Test-Path -LiteralPath $Path -PathType Container) -or -not (Test-ScheduledDirectorySecurity -Descriptor $descriptor)) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.unsafeDirectory' -DefaultValue 'The folder {Path} cannot be trusted: it must be owned by Administrators or SYSTEM and nobody else may change it. An administrator must delete it.' -Parameters @{ Path = $Path }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
}

function Set-ScheduledItemOwner {
    <#
    .SYNOPSIS
        Gives the ownership of a file or folder to Administrators.
    .DESCRIPTION
        Whatever an elevated session creates on Windows client belongs to the account of the
        administrator, whose programs without elevation could then rewrite its access list and
        change what SYSTEM runs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$OwnerSid = $script:AdministratorsSid
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $security = if ($item -is [System.IO.DirectoryInfo]) {
        [System.Security.AccessControl.DirectorySecurity]::new()
    } else {
        [System.Security.AccessControl.FileSecurity]::new()
    }
    # Only the owner is set on this new object, so only the owner is written
    $security.SetOwner([System.Security.Principal.SecurityIdentifier]::new($OwnerSid))
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [System.IO.FileSystemAclExtensions]::SetAccessControl($item, $security)
    }
    else {
        $item.SetAccessControl($security)
    }
}

function Assert-ScheduledTreeTrusted {
    <#
    .SYNOPSIS
        Refuses a deployment folder when anything in it is not controlled by trusted accounts.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    # Refuses a link anywhere below, before the tree is walked
    $null = @(Get-ScheduledTreeFile -Path $Path)
    $items = @(Get-Item -LiteralPath $Path -Force -ErrorAction Stop) + @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction Stop)
    foreach ($item in $items) {
        Assert-ScheduledItemTrusted -Path $item.FullName
    }
}

function Assert-ScheduledItemTrusted {
    <# .SYNOPSIS Refuses a file or folder that others than Administrators and SYSTEM control. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $bytes = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
    if (-not (Test-ScheduledDirectorySecurity -Descriptor $descriptor)) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.unsafeDirectory' -DefaultValue 'The folder {Path} cannot be trusted: it must be owned by Administrators or SYSTEM and nobody else may change it. An administrator must delete it.' -Parameters @{ Path = $Path }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
}

# === ENGINE COPY ===

function Assert-ScheduledItemAllowed {
    <#
    .SYNOPSIS
        Refuses links in the engine source, and any reparse point in protected storage.
    .DESCRIPTION
        The source may sit in a OneDrive or redirected folder, whose items are reparse points
        that lead nowhere else: only symbolic links and junctions are refused there.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Item,
        [Parameter()][switch]$Source
    )
    if ($Source) {
        if (@('SymbolicLink', 'Junction') -notcontains $Item.LinkType) { return }
        $msg = Get-LogString -Key 'scheduledDeployment.error.sourceLink' -DefaultValue 'The WinForge folder must not contain symbolic links or junctions: {Path}' -Parameters @{ Path = $Item.FullName }
    }
    else {
        if (-not ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
        $msg = Get-LogString -Key 'scheduledDeployment.error.reparsePoint' -DefaultValue 'Scheduled deployment storage must not traverse reparse points: {Path}' -Parameters @{ Path = $Item.FullName }
    }
    throw [System.IO.InvalidDataException]::new($msg)
}

function Get-ScheduledTreeFile {
    <# .SYNOPSIS Lists the files below a folder without ever following a link. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][switch]$Source
    )
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count -gt 0) {
        foreach ($item in @(Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop)) {
            Assert-ScheduledItemAllowed -Item $item -Source:$Source
            if ($item.PSIsContainer) { $pending.Push($item.FullName) } else { Write-Output $item.FullName }
        }
    }
}

function Copy-ScheduledEngine {
    <#
    .SYNOPSIS
        Copies the engine into the protected deployment folder and verifies every file by hash.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$Destination
    )
    $source = (Get-Item -LiteralPath $SourceRoot -Force -ErrorAction Stop).FullName.TrimEnd('\')
    $files = @(Join-Path $source $script:EngineLauncherName)
    Assert-ScheduledItemAllowed -Item (Get-Item -LiteralPath $files[0] -Force -ErrorAction Stop) -Source
    foreach ($folder in $script:EngineFolders) {
        $folderPath = Join-Path $source $folder
        if (-not (Test-Path -LiteralPath $folderPath -PathType Container)) { continue }
        Assert-ScheduledItemAllowed -Item (Get-Item -LiteralPath $folderPath -Force -ErrorAction Stop) -Source
        $files += @(Get-ScheduledTreeFile -Path $folderPath -Source)
    }

    # Each folder and file changes owner as soon as it exists, and before its content is verified.
    # Nothing is re-owned later: something added by someone else keeps an owner that is refused.
    $null = New-Item -Path $Destination -ItemType Directory -ErrorAction Stop
    $target = (Get-Item -LiteralPath $Destination -Force -ErrorAction Stop).FullName.TrimEnd('\')
    Set-ScheduledItemOwner -Path $target
    foreach ($file in $files) {
        $relative = $file.Substring($source.Length + 1)
        $folder = $target
        foreach ($segment in @($relative -split '\\' | Select-Object -SkipLast 1)) {
            $folder = Join-Path $folder $segment
            if (-not (Test-Path -LiteralPath $folder)) {
                $null = [System.IO.Directory]::CreateDirectory($folder)
                Set-ScheduledItemOwner -Path $folder
            }
        }
        $copy = Join-Path $target $relative
        Copy-Item -LiteralPath $file -Destination $copy -ErrorAction Stop
        Set-ScheduledItemOwner -Path $copy
    }

    # Nothing may differ from the source, and nothing may have been added
    $mismatch = $null
    foreach ($file in $files) {
        $copy = Join-Path $target $file.Substring($source.Length + 1)
        $expected = (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($expected -ne (Get-FileHash -LiteralPath $copy -Algorithm SHA256 -ErrorAction Stop).Hash) {
            $mismatch = $copy
            break
        }
    }
    if (-not $mismatch -and @(Get-ScheduledTreeFile -Path $target).Count -ne $files.Count) { $mismatch = $target }
    if ($mismatch) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.engineVerification' -DefaultValue 'The engine copy does not match its source: {Path}' -Parameters @{ Path = $mismatch }
        throw [System.IO.InvalidDataException]::new($msg)
    }
}

function Get-ScheduledEngineVersion {
    <# .SYNOPSIS Reads the engine version from Config\version.json, or returns 'unknown'. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$SourceRoot)
    $versionPath = Join-Path $SourceRoot 'Config\version.json'
    if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
        $data = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json
        if ($data.PSObject.Properties['Version']) { return [string]$data.Version }
    }
    return 'unknown'
}

function Remove-ScheduledDeploymentDirectory {
    <#
    .SYNOPSIS
        Deletes the folder (engine copy and profile snapshot) of one deployment.
    .DESCRIPTION
        Only a direct child of the snapshot root named after a valid deployment ID is deleted,
        and only when neither it nor anything inside it is a reparse point.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)
    if ($Id -notmatch $script:DeploymentIdPattern) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.invalidDirectory' -DefaultValue 'Refusing to delete a folder for an invalid deployment ID: {Id}' -Parameters @{ Id = $Id }
        throw [System.IO.InvalidDataException]::new($msg)
    }
    $root = [System.IO.Path]::GetFullPath($script:ProfileSnapshotRoot).TrimEnd('\')
    $path = [System.IO.Path]::GetFullPath((Join-Path $root $Id))
    if ((Split-Path $path -Parent) -ne $root) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.invalidDirectory' -DefaultValue 'Refusing to delete a folder for an invalid deployment ID: {Id}' -Parameters @{ Id = $Id }
        throw [System.IO.InvalidDataException]::new($msg)
    }
    if (-not (Test-Path -LiteralPath $path)) { return }
    # Whoever can change these folders can swap a child for a junction between check and deletion
    Assert-ScheduledDirectoryTrusted -Path (Split-Path $root -Parent)
    Assert-ScheduledDirectoryTrusted -Path $root
    Assert-ScheduledPathHasNoReparsePoint -Path $path
    # Windows PowerShell follows junctions on recursive deletion: inspect the whole tree first
    $null = @(Get-ScheduledTreeFile -Path $path)
    Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
}

function Get-ScheduledPowerShellPath {
    <# .SYNOPSIS Returns the PowerShell of a task: PowerShell 7 for all users, else Windows PowerShell. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Not GetFolderPath: a 32-bit process gets Program Files (x86) from it
    $powerShell7 = Join-Path (Get-ProgramFilesDirectory) $script:PowerShell7RelativePath
    if (Test-Path -LiteralPath $powerShell7 -PathType Leaf) { return $powerShell7 }
    $windowsPowerShell = Join-Path ([Environment]::SystemDirectory) $script:WindowsPowerShellRelativePath
    if (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf) { return $windowsPowerShell }
    throw (Get-LogString -Key 'scheduledDeployment.error.powerShellNotFound' -DefaultValue 'PowerShell was not found: neither {PowerShell7Path} nor {WindowsPowerShellPath} exists.' -Parameters @{ PowerShell7Path = $powerShell7; WindowsPowerShellPath = $windowsPowerShell })
}

function Test-ScheduledProgramMissing {
    <# .SYNOPSIS Tells whether an action names a program by a full path where there is no file. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Action)

    if (-not $Action.PSObject.Properties['Execute']) { return $false }
    $program = ([string]$Action.Execute).Trim('"')
    # A bare name is searched by the scheduler: nothing to say about it
    if ($program -notmatch '^([A-Za-z]:\\|\\\\)') { return $false }
    return -not (Test-Path -LiteralPath $program -PathType Leaf)
}

function Get-ScheduledDeploymentRecreationReason {
    <#
    .SYNOPSIS
        Tells why a task has to be created again; empty for a sound one.
    .DESCRIPTION
        Unprotected: it runs code outside its protected engine copy. MissingProgram: its program
        is gone, so it never starts and nothing else says so. Unprotected wins.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object]$Task,
        [Parameter(Mandatory)][string]$Id
    )
    if (-not $Task.PSObject.Properties['Actions']) { return '' }
    $deploymentDirectory = Join-Path $script:ProfileSnapshotRoot $Id
    $engine = Join-Path $deploymentDirectory $script:EngineDirectoryName
    $launcher = '-File "' + (Join-Path $deploymentDirectory $script:TaskLauncherName) + '"'
    $reason = ''
    foreach ($action in @($Task.Actions)) {
        if ($null -eq $action) { continue }
        $directory = if ($action.PSObject.Properties['WorkingDirectory']) { [string]$action.WorkingDirectory } else { '' }
        $arguments = if ($action.PSObject.Properties['Arguments']) { [string]$action.Arguments } else { '' }
        if ($directory -ne $engine -or $arguments.IndexOf($launcher, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            return $script:ReasonUnprotected
        }
        if (Test-ScheduledProgramMissing -Action $action) { $reason = $script:ReasonMissingProgram }
    }
    return $reason
}

function Test-ScheduledDeploymentNeedsRecreation {
    <# .SYNOPSIS Tells whether a task has to be removed and created again. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][object]$Task,
        [Parameter(Mandatory)][string]$Id
    )
    return [bool](Get-ScheduledDeploymentRecreationReason -Task $Task -Id $Id)
}

# === LIVE TASK READING ===

function Get-ScheduledTriggerType {
    <# .SYNOPSIS Names the type of a trigger read from the Task Scheduler, or returns 'Unknown'. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Trigger)

    if (-not $Trigger.PSObject.Properties['CimClass'] -or $null -eq $Trigger.CimClass) { return 'Unknown' }
    $className = [string]$Trigger.CimClass.CimClassName
    if ($script:TriggerTypeByClass.ContainsKey($className)) { return $script:TriggerTypeByClass[$className] }
    return 'Unknown'
}

function ConvertFrom-ScheduledDaysMask {
    <# .SYNOPSIS Turns the day bit mask of a weekly trigger (Sunday = 1) into day names. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][int]$Mask)

    foreach ($day in [enum]::GetValues([System.DayOfWeek])) {
        if ($Mask -band (1 -shl [int]$day)) { [string]$day }
    }
}

function Get-ScheduledRunArgument {
    <#
    .SYNOPSIS
        Reads the profile path and the switches of the arguments of a task; null without a profile.
    .DESCRIPTION
        The switches are looked for only after the closing quote of the path: a profile name
        may itself contain the text of a switch.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter()][AllowEmptyString()][string]$Arguments)

    if ($Arguments -notmatch '-ProfileName "([^"]*)"(.*)\z') { return $null }
    $path = $Matches[1]
    $switches = $Matches[2]
    return @{
        ProfilePath = $path
        Parallel = $switches -match '(^|\s)-Parallel(\s|\z)'
        TestMode = $switches -match '(^|\s)-TestMode(\s|\z)'
    }
}

function Get-ScheduledDeploymentEngineVersion {
    <# .SYNOPSIS Returns the saved engine version of a schedule, else that of its engine copy, else empty. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter()][AllowEmptyString()][string]$SavedVersion
    )

    if ($SavedVersion) { return $SavedVersion }
    if ($Id -notmatch $script:DeploymentIdPattern) { return '' }
    try {
        $engine = Join-Path (Join-Path $script:ProfileSnapshotRoot $Id) $script:EngineDirectoryName
        $version = Get-ScheduledEngineVersion -SourceRoot $engine
        if ($version -eq 'unknown') { return '' }
        return $version
    }
    catch {
        Write-Verbose $_.Exception.Message
        return ''
    }
}

function Test-ScheduledEngineOlder {
    <# .SYNOPSIS Tells whether a version is older than the running one; false unless both are numbers. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter()][AllowEmptyString()][string]$Version)

    try { $running = Get-ScheduledEngineVersion -SourceRoot $script:RepositoryRoot }
    catch {
        Write-Verbose $_.Exception.Message
        return $false
    }
    $scheduled = 0L
    $current = 0L
    if ($Version -notmatch '\A[0-9]+\z' -or $running -notmatch '\A[0-9]+\z') { return $false }
    if (-not [long]::TryParse($Version, [ref]$scheduled) -or -not [long]::TryParse($running, [ref]$current)) { return $false }
    return $scheduled -lt $current
}

# === UPDATE CHECKS ===

function ConvertTo-ScheduledAccountSid {
    <# .SYNOPSIS Returns the SID of the account of a task, in any language; empty when unknown. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter()][AllowEmptyString()][string]$Name)

    if (-not $Name) { return '' }
    try {
        if ($Name -match '\AS-1-') { return [System.Security.Principal.SecurityIdentifier]::new($Name).Value }
        return [System.Security.Principal.NTAccount]::new($Name).Translate([System.Security.Principal.SecurityIdentifier]).Value
    }
    catch {
        Write-Verbose $_.Exception.Message
        return ''
    }
}

function Get-ScheduledNextStart {
    <#
    .SYNOPSIS
        Moves the start of a recurring schedule to its next run, at the same local time.
    .DESCRIPTION
        Whole days are added to the local time, so the wall clock does not move with daylight
        saving. A weekly schedule stops on one of its days. A time the clock skips is passed
        over: written as is, it would shift the schedule by an hour for good.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [Parameter(Mandatory)][datetime]$Start,
        [Parameter(Mandatory)][string]$TriggerType,
        [Parameter()][string[]]$DaysOfWeek,
        [Parameter(Mandatory)][datetime]$Now
    )

    if ($TriggerType -notin @('Daily', 'Weekly') -or $Start -gt $Now) { return $Start }
    $next = $Start
    while ($next -le $Now -or
        ($TriggerType -eq 'Weekly' -and $DaysOfWeek -notcontains [string]$next.DayOfWeek) -or
        [System.TimeZoneInfo]::Local.IsInvalidTime($next)) {
        $next = $next.AddDays(1)
    }
    return $next
}

function Get-ScheduledCatalogueId {
    <# .SYNOPSIS Lists the application IDs of a catalogue file. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $catalogue = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    foreach ($property in $catalogue.Applications.PSObject.Properties) { $property.Name }
}

function Get-ScheduledProfileApplicationId {
    <# .SYNOPSIS Lists the catalogue IDs that the profiles of a bundle refer to. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Bundle)

    foreach ($content in $Bundle.Values) {
        $profileData = $content | ConvertFrom-Json -ErrorAction Stop
        if (-not $profileData.PSObject.Properties['Applications']) { continue }
        foreach ($application in @($profileData.Applications)) {
            if ($application -is [string]) { $application }
            elseif ($application -and $application.PSObject.Properties['AppId']) { [string]$application.AppId }
        }
    }
}

function Assert-ScheduledProfileRunnable {
    <#
    .SYNOPSIS
        Refuses a kept profile that the run of the new schedule would refuse.
    .DESCRIPTION
        Loads the profile and its parents as the command line and a scheduled run do. An
        earlier version only warned about a profile that does not match its schema.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$ProfileName,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string[]]$Names
    )

    # Loaded on first use: only an update needs it
    if (-not (Get-Command -Name Get-DeploymentProfile -ErrorAction SilentlyContinue)) {
        Import-Module -Name (Join-Path $script:ModuleRoot 'ProfileManager.psm1') -ErrorAction Stop
    }
    try {
        # The interface reads the output of an update: no warning of the loading may reach it
        $null = Get-DeploymentProfile -ProfileName (Join-Path $Directory "$ProfileName$($script:ProfileExtension)") -ProfilesDirectory $Directory 3>$null
    }
    catch {
        $reason = $_.Exception.Message
        # The reason carries the path of the file, which may be that of a parent
        $refused = @($Names | Where-Object { $reason.IndexOf((Join-Path $Directory "$_$($script:ProfileExtension)"), [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
        $name = if ($refused.Count -gt 0) { $refused[0] } else { $ProfileName }
        $msg = Get-LogString -Key 'scheduledDeployment.update.profileRefused' -DefaultValue 'The profile {Profile} of scheduled deployment {Id} is refused by this version of WinForge: {Reason} The schedule was kept. Correct the profile, then remove the schedule and create it again.' -Parameters @{ Profile = $name; Id = $Id; Reason = $reason }
        throw [System.InvalidOperationException]::new($msg, $_.Exception)
    }
}

function Get-ScheduledMissingApplicationMessage {
    <#
    .SYNOPSIS
        Says why an update is refused for applications the running catalogue does not have.
    .DESCRIPTION
        Those WinForge removed are named apart: creating the schedule again drops them.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string[]]$AppIds
    )

    # Loaded on first use: only a refused update needs it
    if (-not (Get-Command -Name Get-RemovedApplication -ErrorAction SilentlyContinue)) {
        Import-Module -Name (Join-Path $script:ModuleRoot 'ApplicationDatabase.psm1') -ErrorAction Stop
    }
    $listPath = Join-Path $script:RepositoryRoot $script:RemovedListRelativePath
    $unknown = @()
    $removed = @()
    foreach ($appId in $AppIds) {
        $entry = Get-RemovedApplication -AppId $appId -Path $listPath
        if ($entry) { $removed += "$($entry.Name) ($($entry.Description))" } else { $unknown += $appId }
    }

    $sentences = @()
    if ($unknown.Count -gt 0) {
        $sentences += Get-LogString -Key 'scheduledDeployment.update.applicationsMissing' -DefaultValue 'Scheduled deployment {Id} installs applications that this version of WinForge does not have: {Applications}. Add them to the catalogue first, or remove the schedule and create it again.' -Parameters @{ Id = $Id; Applications = $unknown -join ', ' }
    }
    if ($removed.Count -gt 0) {
        $sentences += Get-LogString -Key 'scheduledDeployment.update.applicationsRemoved' -DefaultValue 'Scheduled deployment {Id} installs applications that WinForge no longer offers: {Applications}. If you remove the schedule and create it again, they will no longer be installed.' -Parameters @{ Id = $Id; Applications = $removed -join '; ' }
    }
    return $sentences -join ' '
}

function Get-ScheduledUpdatePlan {
    <#
    .SYNOPSIS
        Makes every check of an update, without changing anything; returns what to create.
    .DESCRIPTION
        A standard user may be able to add a task in the schedule folder, so nothing in the
        task is trusted by itself. Throws a localized message on the first refusal.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Id)

    $parameters = @{ Id = $Id }
    $changed = Get-LogString -Key 'scheduledDeployment.update.changed' -DefaultValue 'The task of scheduled deployment {Id} was changed outside WinForge: remove it and create it again.' -Parameters $parameters

    $reference = Resolve-ScheduledDeploymentTask -Id $Id
    # Read before the state: a run that starts during the checks must not become the baseline
    $taskInfo = $null
    $infoFailure = $null
    try { $taskInfo = Get-ScheduledTaskInfo -TaskName $reference.TaskName -TaskPath $reference.TaskPath -ErrorAction Stop }
    catch { $infoFailure = $_ }
    $task = Get-ScheduledTask -TaskName $reference.TaskName -TaskPath $reference.TaskPath -ErrorAction SilentlyContinue
    if (-not $task -or $Id -notmatch $script:DeploymentIdPattern) {
        throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.notFound' -DefaultValue 'Scheduled deployment {Id} was not found.' -Parameters $parameters))
    }
    if ($reference.TaskPath -ne $script:TaskFolder) {
        throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.legacyFolder' -DefaultValue 'Scheduled deployment {Id} was made by an earlier version and cannot be updated: remove it and create it again.' -Parameters $parameters))
    }
    if (@('Running', 'Queued') -contains [string]$task.State) {
        throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.running' -DefaultValue 'Scheduled deployment {Id} is running: update it once the run is over.' -Parameters $parameters))
    }
    $reason = Get-ScheduledDeploymentRecreationReason -Task $task -Id $Id
    if ($reason -eq $script:ReasonUnprotected) {
        throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.unprotected' -DefaultValue 'Scheduled deployment {Id} runs from a folder that is not protected and cannot be updated: remove it and create it again.' -Parameters $parameters))
    }
    $savedInfo = Get-SavedDeploymentInfo -Id $Id
    $savedVersion = if ($savedInfo) { [string]$savedInfo.EngineVersion } else { '' }
    $version = Get-ScheduledDeploymentEngineVersion -Id $Id -SavedVersion $savedVersion
    if (-not $reason -and -not (Test-ScheduledEngineOlder -Version $version)) {
        throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.upToDate' -DefaultValue 'Scheduled deployment {Id} has no older version of WinForge to replace: there is nothing to update.' -Parameters $parameters))
    }

    # The task itself: run by SYSTEM, one action on its own engine copy, one plain trigger
    $userId = if ($task.PSObject.Properties['Principal'] -and $task.Principal -and $task.Principal.PSObject.Properties['UserId']) { [string]$task.Principal.UserId } else { '' }
    if ((ConvertTo-ScheduledAccountSid -Name $userId) -ne $script:SystemSid) { throw [System.InvalidOperationException]::new($changed) }

    $directory = Join-Path $script:ProfileSnapshotRoot $Id
    $engine = Join-Path $directory $script:EngineDirectoryName
    $launcher = '-File "' + (Join-Path $directory $script:TaskLauncherName) + '"'
    $actions = @(if ($task.PSObject.Properties['Actions']) { $task.Actions | Where-Object { $_ } })
    if ($actions.Count -ne 1 -or -not $actions[0].PSObject.Properties['WorkingDirectory'] -or -not $actions[0].PSObject.Properties['Arguments'] -or
        [string]$actions[0].WorkingDirectory -ne $engine -or ([string]$actions[0].Arguments).IndexOf($launcher, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw [System.InvalidOperationException]::new($changed)
    }

    $triggers = @(if ($task.PSObject.Properties['Triggers']) { $task.Triggers | Where-Object { $_ } })
    if ($triggers.Count -ne 1) { throw [System.InvalidOperationException]::new($changed) }
    $trigger = $triggers[0]
    $type = Get-ScheduledTriggerType -Trigger $trigger
    $repetition = if ($trigger.PSObject.Properties['Repetition']) { $trigger.Repetition } else { $null }
    # A logon limited to one user, or a delayed start, would be lost by the new trigger
    $restricted = @('UserId', 'Delay', 'RandomDelay' | Where-Object { $trigger.PSObject.Properties[$_] -and $trigger.$_ })
    $intervalName = switch ($type) { 'Daily' { 'DaysInterval' } 'Weekly' { 'WeeksInterval' } default { '' } }
    if ($type -eq 'Unknown' -or $restricted.Count -gt 0 -or
        ($repetition -and $repetition.PSObject.Properties['Interval'] -and $repetition.Interval) -or
        ($trigger.PSObject.Properties['EndBoundary'] -and $trigger.EndBoundary) -or
        ($trigger.PSObject.Properties['Enabled'] -and $trigger.Enabled -eq $false) -or
        ($intervalName -and (-not $trigger.PSObject.Properties[$intervalName] -or $trigger.$intervalName -ne 1))) {
        throw [System.InvalidOperationException]::new($changed)
    }
    $days = @()
    if ($type -eq 'Weekly') {
        if ($trigger.PSObject.Properties['DaysOfWeek']) { $days = @(ConvertFrom-ScheduledDaysMask -Mask $trigger.DaysOfWeek) }
        if ($days.Count -eq 0) { throw [System.InvalidOperationException]::new($changed) }
    }

    # What the new schedule is made of has to be what only administrators could write
    foreach ($folder in @((Split-Path $script:ProfileSnapshotRoot -Parent), $script:ProfileSnapshotRoot, $directory)) {
        Assert-ScheduledDirectoryTrusted -Path $folder
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $directory -Filter "*$($script:ProfileExtension)" -Force -ErrorAction Stop)) {
        Assert-ScheduledItemAllowed -Item $item
        Assert-ScheduledItemTrusted -Path $item.FullName
    }

    $run = Get-ScheduledRunArgument -Arguments ([string]$actions[0].Arguments)
    if (-not $run) { throw [System.InvalidOperationException]::new($changed) }
    $profileName = [System.IO.Path]::GetFileNameWithoutExtension($run.ProfilePath)
    if ($run.ProfilePath -ne (Join-Path $directory "$profileName$($script:ProfileExtension)")) {
        throw [System.InvalidOperationException]::new($changed)
    }

    $bundle = Get-ScheduledProfileBundle -ProfileName $profileName -Directories @($directory)
    Assert-ScheduledProfileRunnable -Id $Id -ProfileName $profileName -Directory $directory -Names @($bundle.Keys)
    $oldCatalogue = Join-Path $engine $script:CatalogueRelativePath
    if (-not (Test-Path -LiteralPath $oldCatalogue -PathType Leaf)) { throw [System.InvalidOperationException]::new($changed) }
    Assert-ScheduledPathHasNoReparsePoint -Path $oldCatalogue
    Assert-ScheduledItemTrusted -Path $oldCatalogue
    $old = @(Get-ScheduledCatalogueId -Path $oldCatalogue)
    $new = @(Get-ScheduledCatalogueId -Path (Join-Path $script:RepositoryRoot $script:CatalogueRelativePath))
    $missing = @(Get-ScheduledProfileApplicationId -Bundle $bundle | Where-Object { $old -contains $_ -and $new -notcontains $_ } | Sort-Object -Unique)
    if ($missing.Count -gt 0) {
        throw [System.InvalidOperationException]::new((Get-ScheduledMissingApplicationMessage -Id $Id -AppIds $missing))
    }

    $now = Get-Date
    $time = $now
    if ($script:TriggersWithTime -contains $type) {
        if (-not $trigger.PSObject.Properties['StartBoundary'] -or -not $trigger.StartBoundary) { throw [System.InvalidOperationException]::new($changed) }
        $start = [datetime]$trigger.StartBoundary
        if ($type -eq 'OneTime' -and $start -le $now) {
            throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.pastTime' -DefaultValue 'Scheduled deployment {Id} was set for a time that has passed: remove it and create it again.' -Parameters $parameters))
        }
        $time = Get-ScheduledNextStart -Start $start -TriggerType $type -DaysOfWeek $days -Now $now
        if ($time -lt $now.AddMinutes($script:UpdateStartMarginMinutes)) {
            throw [System.InvalidOperationException]::new((Get-LogString -Key 'scheduledDeployment.update.tooClose' -DefaultValue 'Scheduled deployment {Id} starts in less than {Minutes} minutes: try again after it.' -Parameters @{ Id = $Id; Minutes = $script:UpdateStartMarginMinutes }))
        }
    }

    $creation = @{
        ProfileName = $profileName
        ProfileDirectories = @($directory)
        TriggerType = $type
        ScheduledTime = $time
        Parallel = $run.Parallel
        TestMode = $run.TestMode
    }
    if ($type -eq 'Weekly') { $creation.DaysOfWeek = $days }

    if ($infoFailure) { throw $infoFailure }
    return @{
        TaskName = $reference.TaskName
        TaskPath = $reference.TaskPath
        WasEnabled = [string]$task.State -ne 'Disabled'
        LastRunTime = Get-ScheduledLastRunText -TaskInfo $taskInfo
        Creation = $creation
    }
}

function Get-ScheduledLastRunText {
    <# .SYNOPSIS Returns the last run of a task as comparable text. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter()][AllowNull()][object]$TaskInfo)

    if (-not $TaskInfo -or -not $TaskInfo.PSObject.Properties['LastRunTime'] -or -not $TaskInfo.LastRunTime) { return '' }
    return ([datetime]$TaskInfo.LastRunTime).ToString('o', [cultureinfo]::InvariantCulture)
}

function Undo-ScheduledUpdate {
    <#
    .SYNOPSIS
        Gives the previous schedule its state back and removes the new one; never throws.
    .OUTPUTS
        [string] One sentence for each of the two that failed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Plan,
        [Parameter(Mandatory)][string]$OldId,
        [Parameter(Mandatory)][string]$NewId
    )

    if ($Plan.WasEnabled) {
        try {
            $null = Enable-ScheduledTask -TaskName $Plan.TaskName -TaskPath $Plan.TaskPath -ErrorAction Stop
        }
        catch {
            $sentence = Get-LogString -Key 'scheduledDeployment.warning.restoreFailed' -DefaultValue 'Could not enable scheduled deployment {Id} again: {Error}. Enable it yourself.' -Parameters @{ Id = $OldId; Error = $_.Exception.Message }
            Write-Status -Message $sentence -Level 'Warning'
            $sentence
        }
    }
    try {
        $null = Remove-ScheduledDeployment -Id $NewId -Force -Confirm:$false
    }
    catch {
        $sentence = Get-LogString -Key 'scheduledDeployment.warning.newNotRemoved' -DefaultValue 'Could not remove the unfinished schedule {Id}: {Error}. Remove it yourself.' -Parameters @{ Id = $NewId; Error = $_.Exception.Message }
        Write-Status -Message $sentence -Level 'Warning'
        $sentence
    }
}

# === SCHEDULED DEPLOYMENT CLASS ===

class ScheduledDeploymentInfo {
    [string]$Id
    [string]$ProfileName
    [datetime]$ScheduledTime
    [string]$TriggerType  # OneTime, Daily, Weekly, AtStartup, AtLogon
    [string]$Status       # Pending, Running, Completed, Failed, Cancelled
    [hashtable]$Options
    [datetime]$CreatedAt
    [string]$CreatedBy
    [string]$TaskName
    [datetime]$LastRunTime
    [string]$LastRunResult
    [string]$EngineVersion
    [string]$EnginePath
    [bool]$NeedsRecreation
    [string]$RecreationReason  # Unprotected, MissingProgram or empty
    [bool]$EngineOutdated      # Sound, and made with an older version than the running one
    [string]$UpdateWarning = '' # What an update could not clean up, else empty

    ScheduledDeploymentInfo() {
        $this.Id = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
        $this.CreatedAt = Get-Date
        $this.CreatedBy = [Environment]::UserName
        $this.Status = 'Pending'
        $this.Options = @{}
    }
}

# === VALIDATION FUNCTIONS ===

function Test-ScheduledTasksAvailable {
    <#
    .SYNOPSIS
        Tests if the ScheduledTasks module is available.
    .DESCRIPTION
        Checks whether the Get-ScheduledTask cmdlet is accessible in the current session,
        indicating that the Windows ScheduledTasks module is available for use.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    try {
        $null = Get-Command -Name Get-ScheduledTask -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Test-AdministratorPrivileges {
    <#
    .SYNOPSIS
        Tests if the current session has administrator privileges.
    .DESCRIPTION
        Evaluates the current Windows identity to determine whether the session is running
        with administrator (elevated) privileges, which are required for managing scheduled tasks.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-ScheduledDeploymentTaskName {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$TaskName
    )

    return $TaskName -like "$script:TaskNamePrefix*" -or $TaskName -like "$script:LegacyTaskNamePrefix*"
}

function Get-ScheduledDeploymentIdFromTaskName {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$TaskName
    )

    if ($TaskName -like "$script:TaskNamePrefix*") {
        return $TaskName.Substring($script:TaskNamePrefix.Length)
    }

    if ($TaskName -like "$script:LegacyTaskNamePrefix*") {
        return $TaskName.Substring($script:LegacyTaskNamePrefix.Length)
    }

    return $null
}

function Resolve-ScheduledDeploymentTask {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    $candidates = @(
        [pscustomobject]@{ TaskName = "$script:TaskNamePrefix$Id"; TaskPath = $script:TaskFolder },
        [pscustomobject]@{ TaskName = "$script:LegacyTaskNamePrefix$Id"; TaskPath = $script:TaskFolder },
        [pscustomobject]@{ TaskName = "$script:TaskNamePrefix$Id"; TaskPath = $script:LegacyTaskFolder },
        [pscustomobject]@{ TaskName = "$script:LegacyTaskNamePrefix$Id"; TaskPath = $script:LegacyTaskFolder }
    )

    foreach ($candidate in $candidates) {
        $task = Get-ScheduledTask -TaskName $candidate.TaskName -TaskPath $candidate.TaskPath -ErrorAction SilentlyContinue
        if ($task) {
            return $candidate
        }
    }

    return $candidates[0]
}

# === TASK SCHEDULER INTEGRATION ===

function New-ScheduledDeployment {
    <#
    .SYNOPSIS
        Creates a new scheduled deployment.

    .DESCRIPTION
        Schedules a WinForge deployment to run at a specified time using
        Windows Task Scheduler. The task runs a protected copy of the engine taken now,
        so a schedule keeps the version it was created with.

    .PARAMETER ProfileName
        Name of the deployment profile to use.

    .PARAMETER ScheduledTime
        DateTime when the deployment should run.

    .PARAMETER TriggerType
        Type of trigger: OneTime (default), Daily, Weekly, AtStartup, AtLogon.

    .PARAMETER DaysOfWeek
        For Weekly triggers, which days to run (Sunday, Monday, etc.).

    .PARAMETER Parallel
        If specified, run deployment in parallel mode.

    .PARAMETER TestMode
        If specified, run in test mode (dry run).

    .PARAMETER Description
        Optional description for the scheduled deployment.

    .PARAMETER Disabled
        Registers the task disabled: it does not run until it is enabled.

    .OUTPUTS
        [ScheduledDeploymentInfo] Information about the created scheduled deployment.

    .EXAMPLE
        New-ScheduledDeployment -ProfileName 'Office' -ScheduledTime (Get-Date).AddHours(2)

    .EXAMPLE
        New-ScheduledDeployment -ProfileName 'Base' -TriggerType Daily -ScheduledTime '03:00'
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([ScheduledDeploymentInfo])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [ValidateScript({
            if ($_.Length -gt $script:ProfileNameMaxLength) { throw (Get-LogString -Key 'profile.validation.name_too_long') }
            if ($_ -notmatch $script:ProfileNamePattern) { throw (Get-LogString -Key 'profile.validation.invalid_name' -Parameters @{ Name = $_ }) }
            $true
        })]
        [string]$ProfileName,

        [Parameter(Mandatory)]
        [datetime]$ScheduledTime,

        [Parameter()]
        [ValidateSet('OneTime', 'Daily', 'Weekly', 'AtStartup', 'AtLogon')]
        [string]$TriggerType = 'OneTime',

        [Parameter()]
        [ValidateSet('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')]
        [string[]]$DaysOfWeek,

        [Parameter()]
        [switch]$Parallel,

        [Parameter()]
        [switch]$TestMode,

        [Parameter()]
        [string]$Description,

        [Parameter()]
        [string[]]$ProfileDirectories,

        [Parameter()]
        [switch]$Disabled
    )

    # Validate prerequisites
    if (-not (Test-ScheduledTasksAvailable)) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.taskSchedulerUnavailable' -DefaultValue 'Windows Task Scheduler module is not available'
        throw [System.NotSupportedException]::new($msg)
    }

    if (-not (Test-AdministratorPrivileges)) {
        $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
        throw [System.UnauthorizedAccessException]::new($msg)
    }

    if (-not $ProfileDirectories) {
        $defaults = Join-Path $script:RepositoryRoot 'Profiles\Defaults'
        if (-not (Test-Path -LiteralPath $defaults -PathType Container)) { $defaults = Join-Path $script:RepositoryRoot 'Profiles' }
        $ProfileDirectories = @((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinForge\Profiles'), $defaults)
    }
    # The copy and the task carry the name of the file found: "Base.json" may mean Base
    $ProfileName = (Resolve-ScheduledProfileFile -ProfileName $ProfileName -Directories $ProfileDirectories).Name
    $bundle = Get-ScheduledProfileBundle -ProfileName $ProfileName -Directories $ProfileDirectories

    # Create deployment info
    $deployment = [ScheduledDeploymentInfo]::new()
    $deployment.ProfileName = $ProfileName
    $deployment.ScheduledTime = $ScheduledTime
    $deployment.TriggerType = $TriggerType
    $deployment.TaskName = "$script:TaskNamePrefix$($deployment.Id)"
    $deployment.Options = @{
        Parallel = $Parallel.IsPresent
        TestMode = $TestMode.IsPresent
        DaysOfWeek = $DaysOfWeek
    }

    # Build the action command
    $snapshotDirectory = Join-Path $script:ProfileSnapshotRoot $deployment.Id
    $engineDirectory = Join-Path $snapshotDirectory $script:EngineDirectoryName
    $launcherPath = Join-Path $snapshotDirectory $script:TaskLauncherName
    $profilePath = Join-Path $snapshotDirectory "$ProfileName.json"
    $arguments = "-ProfileName `"$profilePath`""

    if ($Parallel) {
        $arguments += ' -Parallel'
    }
    if ($TestMode) {
        $arguments += ' -TestMode'
    }

    # Create the scheduled task
    if ($PSCmdlet.ShouldProcess($deployment.TaskName, 'Create scheduled deployment task')) {
        $directoryCreated = $false
        $registered = $false
        try {
            # Each level is created protected, or checked, before anything is added below it.
            # Protect-ScheduledProfileDirectory leaves the folder in place: CreateDirectory then
            # changes nothing, and only keeps the flow independent of the security step.
            foreach ($sharedDirectory in @((Split-Path $script:ProfileSnapshotRoot -Parent), $script:ProfileSnapshotRoot)) {
                Protect-ScheduledProfileDirectory -Path $sharedDirectory
                $null = [System.IO.Directory]::CreateDirectory($sharedDirectory)
            }
            if (Test-Path -LiteralPath $snapshotDirectory) {
                throw (Get-LogString -Key 'scheduledDeployment.error.directoryExists' -DefaultValue 'The deployment folder already exists: {Path}. An administrator must delete it.' -Parameters @{ Path = $snapshotDirectory })
            }
            $directoryCreated = $true
            Protect-ScheduledProfileDirectory -Path $snapshotDirectory
            $null = [System.IO.Directory]::CreateDirectory($snapshotDirectory)
            $written = @{ $launcherPath = $script:TaskLauncherContent }
            foreach ($name in $bundle.Keys) { $written[(Join-Path $snapshotDirectory "$name.json")] = $bundle[$name] }
            foreach ($path in @($written.Keys)) {
                [System.IO.File]::WriteAllText($path, $written[$path], [System.Text.UTF8Encoding]::new($false))
                Set-ScheduledItemOwner -Path $path
                if ([System.IO.File]::ReadAllText($path) -cne $written[$path]) {
                    throw (Get-LogString -Key 'scheduledDeployment.error.engineVerification' -DefaultValue 'The engine copy does not match its source: {Path}' -Parameters @{ Path = $path })
                }
            }
            Copy-ScheduledEngine -SourceRoot $script:RepositoryRoot -Destination $engineDirectory
            $deployment.EngineVersion = Get-ScheduledEngineVersion -SourceRoot $engineDirectory
            $deployment.EnginePath = $engineDirectory
            Assert-ScheduledTreeTrusted -Path $snapshotDirectory

            # Create the action
            $powerShellPath = Get-ScheduledPowerShellPath
            $action = New-ScheduledTaskAction -Execute $powerShellPath -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$launcherPath`" $arguments" -WorkingDirectory $engineDirectory

            # Create the trigger based on type
            $trigger = switch ($TriggerType) {
                'OneTime' {
                    New-ScheduledTaskTrigger -Once -At $ScheduledTime
                }
                'Daily' {
                    New-ScheduledTaskTrigger -Daily -At $ScheduledTime
                }
                'Weekly' {
                    if (-not $DaysOfWeek) {
                        $DaysOfWeek = @('Monday')
                    }
                    New-ScheduledTaskTrigger -Weekly -DaysOfWeek $DaysOfWeek -At $ScheduledTime
                }
                'AtStartup' {
                    New-ScheduledTaskTrigger -AtStartup
                }
                'AtLogon' {
                    New-ScheduledTaskTrigger -AtLogon
                }
            }

            # The cmdlet writes a UTC offset, which pins the task to UTC: a daily 09:00 would move
            # with daylight saving time. Without offset, the scheduler follows the local clock.
            if ($TriggerType -in @('OneTime', 'Daily', 'Weekly')) {
                $start = [datetimeoffset]::Parse($trigger.StartBoundary, [cultureinfo]::InvariantCulture)
                $trigger.StartBoundary = $start.LocalDateTime.ToString($script:TriggerTimeFormat, [cultureinfo]::InvariantCulture)
            }

            # Create principal (run as SYSTEM for reliability)
            $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

            # Create settings
            $settings = New-ScheduledTaskSettingsSet `
                -AllowStartIfOnBatteries `
                -DontStopIfGoingOnBatteries `
                -StartWhenAvailable `
                -ExecutionTimeLimit (New-TimeSpan -Hours 4) `
                -RestartCount 3 `
                -RestartInterval (New-TimeSpan -Minutes 5) `
                -Disable:$Disabled

            # Build description
            $summaryText = if ($Description) {
                $Description
            } else {
                Get-LogString -Key 'scheduledDeployment.description.summary' -DefaultValue "WinForge scheduled deployment: Profile '{Profile}', Created by {User} on {Date}" -Parameters @{
                    Profile = $ProfileName
                    User = $deployment.CreatedBy
                    Date = $deployment.CreatedAt.ToString('yyyy-MM-dd HH:mm')
                }
            }
            $versionNote = Get-LogString -Key 'scheduledDeployment.description.pinnedVersion' -DefaultValue 'This schedule keeps WinForge version {Version}, the one it was created with.' -Parameters @{ Version = $deployment.EngineVersion }
            # The trailing tag is read back, whatever the language of the sentences before it
            $taskDescription = "$summaryText. $versionNote [profile:$ProfileName]"

            # Register the task
            $null = Register-ScheduledTask `
                -TaskName $deployment.TaskName `
                -TaskPath $script:TaskFolder `
                -Action $action `
                -Trigger $trigger `
                -Principal $principal `
                -Settings $settings `
                -Description $taskDescription `
                -Force
            $registered = $true
            if ($Disabled) { $deployment.Status = 'Cancelled' }

            # Log success
            $msg = Get-LogString -Key 'scheduledDeployment.created' -DefaultValue 'Scheduled deployment created: {Id}' -Parameters @{ Id = $deployment.Id }
            Write-Status -Message $msg -Level 'Success'

            # Save deployment info to local registry
            Save-ScheduledDeploymentInfo -Deployment $deployment

            return $deployment
        }
        catch {
            if ($directoryCreated -and -not $registered) {
                try {
                    Remove-ScheduledDeploymentDirectory -Id $deployment.Id
                }
                catch {
                    Write-Status -Message (Get-LogString -Key 'scheduledDeployment.warning.cleanupFailed' -DefaultValue 'Could not delete the files of deployment {Id}: {Error}' -Parameters @{ Id = $deployment.Id; Error = $_.Exception.Message }) -Level 'Warning'
                }
            }
            $msg = Get-LogString -Key 'scheduledDeployment.error.createFailed' -DefaultValue 'Failed to create scheduled deployment: {Error}' -Parameters @{ Error = $_.Exception.Message }
            Write-Status -Message $msg -Level 'Error'
            throw
        }
    }
}

function Get-ScheduledDeployment {
    <#
    .SYNOPSIS
        Gets information about scheduled deployments.

    .DESCRIPTION
        Retrieves scheduled deployment information from Windows Task Scheduler.

    .PARAMETER Id
        Optional deployment ID to filter by.

    .PARAMETER ProfileName
        Optional profile name to filter by.

    .PARAMETER IncludeCompleted
        Include completed/historical deployments.

    .OUTPUTS
        [ScheduledDeploymentInfo[]] Array of scheduled deployment information.

    .EXAMPLE
        Get-ScheduledDeployment

    .EXAMPLE
        Get-ScheduledDeployment -ProfileName 'Office'
    #>
    [CmdletBinding()]
    [OutputType([ScheduledDeploymentInfo[]])]
    param(
        [Parameter()]
        [string]$Id,

        [Parameter()]
        [string]$ProfileName,

        [Parameter()]
        [switch]$IncludeCompleted
    )

    if (-not (Test-ScheduledTasksAvailable)) {
        $msg = Get-LogString -Key 'scheduledDeployment.error.taskSchedulerUnavailable' -DefaultValue 'Windows Task Scheduler module is not available'
        Write-Verbose $msg
        return @()
    }

    $results = @()

    try {
        # Get all WinForge tasks, including legacy Win11Forge tasks so existing schedules remain manageable.
        $tasks = foreach ($taskFolder in @($script:TaskFolder, $script:LegacyTaskFolder)) {
            $queryErrors = @()
            Get-ScheduledTask -TaskPath $taskFolder -ErrorAction SilentlyContinue -ErrorVariable queryErrors |
                Where-Object { Test-ScheduledDeploymentTaskName -TaskName $_.TaskName } |
                Select-Object *, @{ Name = 'ResolvedTaskPath'; Expression = { $taskFolder } }
            # A folder that was never created holds no schedule; anything else is a failure
            foreach ($queryError in $queryErrors) {
                if ($queryError -is [System.Management.Automation.ErrorRecord] -and
                    $queryError.CategoryInfo.Category -ne [System.Management.Automation.ErrorCategory]::ObjectNotFound) {
                    throw $queryError
                }
            }
        }

        foreach ($task in $tasks) {
            try {
                $taskInfo = Get-ScheduledTaskInfo -TaskName $task.TaskName -TaskPath $task.ResolvedTaskPath -ErrorAction SilentlyContinue

                # Parse deployment ID from task name
                $deploymentId = Get-ScheduledDeploymentIdFromTaskName -TaskName $task.TaskName
                if (-not $deploymentId) {
                    continue
                }

                # Load saved deployment info
                $savedInfo = Get-SavedDeploymentInfo -Id $deploymentId

                $deployment = [ScheduledDeploymentInfo]::new()
                $deployment.Id = $deploymentId
                $deployment.TaskName = $task.TaskName
                $deployment.Status = switch ($task.State) {
                    'Ready' { 'Pending' }
                    'Running' { 'Running' }
                    'Disabled' { 'Cancelled' }
                    default { 'Unknown' }
                }

                # Extract info from saved data or task
                if ($savedInfo) {
                    $deployment.ProfileName = $savedInfo.ProfileName
                    $deployment.TriggerType = $savedInfo.TriggerType
                    $deployment.CreatedAt = $savedInfo.CreatedAt
                    $deployment.CreatedBy = $savedInfo.CreatedBy
                    $deployment.Options = $savedInfo.Options
                    $deployment.EngineVersion = $savedInfo.EngineVersion
                    $deployment.EnginePath = $savedInfo.EnginePath
                }
                else {
                    # Parse from task description: the tag, else the English sentence of older tasks
                    $description = [string]$task.Description
                    if ($description -match '\[profile:([^\]]+)\]\s*$' -or $description -match "Profile '([^']+)'") {
                        $deployment.ProfileName = $Matches[1]
                    }
                    $deployment.TriggerType = 'Unknown'
                    # The saved settings stay in the folder of the release that made the schedule
                    $liveTriggers = @($task.Triggers | Where-Object { $_ })
                    if ($liveTriggers.Count -gt 0) {
                        $deployment.TriggerType = Get-ScheduledTriggerType -Trigger $liveTriggers[0]
                        if ($deployment.TriggerType -eq 'Weekly' -and $liveTriggers[0].PSObject.Properties['DaysOfWeek']) {
                            $deployment.Options.DaysOfWeek = @(ConvertFrom-ScheduledDaysMask -Mask $liveTriggers[0].DaysOfWeek)
                        }
                    }
                    if ($task.PSObject.Properties['Actions']) {
                        foreach ($action in @($task.Actions)) {
                            if (-not $action -or -not $action.PSObject.Properties['Arguments']) { continue }
                            $run = Get-ScheduledRunArgument -Arguments ([string]$action.Arguments)
                            if ($run) {
                                $deployment.Options.Parallel = $run.Parallel
                                $deployment.Options.TestMode = $run.TestMode
                                break
                            }
                        }
                    }
                }
                $deployment.EngineVersion = Get-ScheduledDeploymentEngineVersion -Id $deploymentId -SavedVersion $deployment.EngineVersion

                # Get trigger time. A task whose trigger was deleted stays listed, to be removed
                $triggers = @($task.Triggers | Where-Object { $_ })
                if ($triggers.Count -gt 0) {
                    $trigger = $triggers[0]
                    if ($trigger.StartBoundary) {
                        $deployment.ScheduledTime = [datetime]$trigger.StartBoundary
                    }
                }
                elseif ($deployment.Status -eq 'Pending') {
                    # Without a trigger it never runs
                    $deployment.Status = 'Unknown'
                }

                # Get last run info
                if ($taskInfo) {
                    if ($taskInfo.LastRunTime -and $taskInfo.LastRunTime -ne [datetime]::MinValue) {
                        $deployment.LastRunTime = $taskInfo.LastRunTime
                    }
                    $deployment.LastRunResult = switch ($taskInfo.LastTaskResult) {
                        0 { 'Success' }
                        267009 { 'Running' }
                        267011 { 'Queued' }
                        default { "Error ($($taskInfo.LastTaskResult))" }
                    }
                }

                # Apply filters
                if ($Id -and $deployment.Id -ne $Id) { continue }
                if ($ProfileName -and $deployment.ProfileName -ne $ProfileName) { continue }
                if (-not $IncludeCompleted -and $deployment.Status -eq 'Completed') { continue }

                # Only returned: callers parse the output of this function, nothing may be printed
                $deployment.RecreationReason = Get-ScheduledDeploymentRecreationReason -Task $task -Id $deploymentId
                $deployment.NeedsRecreation = [bool]$deployment.RecreationReason
                $expired = $deployment.TriggerType -eq 'OneTime' -and $deployment.ScheduledTime -lt (Get-Date)
                $deployment.EngineOutdated = -not $deployment.NeedsRecreation -and -not $expired -and
                    (Test-ScheduledEngineOlder -Version $deployment.EngineVersion)

                $results += $deployment
            }
            catch {
                $msg = Get-LogString -Key 'scheduledDeployment.error.readFailed' -DefaultValue 'Failed to read the scheduled deployment task {Name}: {Error}' -Parameters @{ Name = $task.TaskName; Error = $_.Exception.Message }
                Write-Error -Message $msg -ErrorAction Continue
            }
        }
    }
    catch {
        # An empty list would read as "no schedule"
        $msg = Get-LogString -Key 'scheduledDeployment.error.listFailed' -DefaultValue 'Failed to list scheduled deployments: {Error}' -Parameters @{ Error = $_.Exception.Message }
        throw [System.InvalidOperationException]::new($msg, $_.Exception)
    }

    return $results
}

function Remove-ScheduledDeployment {
    <#
    .SYNOPSIS
        Removes a scheduled deployment.

    .DESCRIPTION
        Cancels and removes a scheduled deployment from Windows Task Scheduler, then deletes
        its engine copy and profile snapshot.

    .PARAMETER Id
        The deployment ID to remove.

    .PARAMETER Force
        Remove without confirmation.

    .EXAMPLE
        Remove-ScheduledDeployment -Id 'abc12345'

    .EXAMPLE
        Get-ScheduledDeployment | Remove-ScheduledDeployment -Force
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [string]$Id,

        [Parameter()]
        [switch]$Force
    )

    process {
        if (-not (Test-AdministratorPrivileges)) {
            $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
            throw [System.UnauthorizedAccessException]::new($msg)
        }

        $task = Resolve-ScheduledDeploymentTask -Id $Id

        if ($Force -or $PSCmdlet.ShouldProcess($task.TaskName, 'Remove scheduled deployment')) {
            try {
                $current = Get-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue
                if ($current -and [string]$current.State -eq 'Running') {
                    $msg = Get-LogString -Key 'scheduledDeployment.error.taskRunning' -DefaultValue 'The scheduled deployment {Id} is running: remove it once the run is over.' -Parameters @{ Id = $Id }
                    throw [System.InvalidOperationException]::new($msg)
                }

                Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction Stop

                # Remove saved info
                Remove-SavedDeploymentInfo -Id $Id

                # The task is gone: a leftover folder is reported, not treated as a failure
                try {
                    Remove-ScheduledDeploymentDirectory -Id $Id
                }
                catch {
                    Write-Status -Message (Get-LogString -Key 'scheduledDeployment.warning.cleanupFailed' -DefaultValue 'Could not delete the files of deployment {Id}: {Error}' -Parameters @{ Id = $Id; Error = $_.Exception.Message }) -Level 'Warning'
                }

                $msg = Get-LogString -Key 'scheduledDeployment.removed' -DefaultValue 'Scheduled deployment removed: {Id}' -Parameters @{ Id = $Id }
                Write-Status -Message $msg -Level 'Success'
            }
            catch {
                $msg = Get-LogString -Key 'scheduledDeployment.error.removeFailed' -DefaultValue 'Failed to remove scheduled deployment: {Error}' -Parameters @{ Error = $_.Exception.Message }
                Write-Status -Message $msg -Level 'Error'
                throw
            }
        }
    }
}

function Update-ScheduledDeployment {
    <#
    .SYNOPSIS
        Replaces a schedule with one that runs the current version of WinForge.

    .DESCRIPTION
        Accepts a schedule made with an older version, or whose program is gone. The new
        schedule uses the copy of the profile kept with the old one, at the same times, with
        the same options and the same enabled state, under a new ID. Everything is checked
        before anything changes, and the two tasks are never enabled together.
        A description given by hand is replaced by the default one, a disabled schedule stays
        disabled, and a missed run that is still waiting to start is dropped.
        Throws a localized message when the schedule cannot be updated.

    .PARAMETER Id
        The deployment ID to update.

    .OUTPUTS
        [ScheduledDeploymentInfo] The new scheduled deployment.

    .EXAMPLE
        Update-ScheduledDeployment -Id 'abc12345'
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([ScheduledDeploymentInfo])]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [string]$Id
    )

    process {
        if (-not (Test-AdministratorPrivileges)) {
            $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
            throw [System.UnauthorizedAccessException]::new($msg)
        }

        $plan = Get-ScheduledUpdatePlan -Id $Id
        if (-not $PSCmdlet.ShouldProcess($plan.TaskName, 'Update scheduled deployment')) { return }

        # Disabled first: until the old task is disabled, only that one may run
        $creation = $plan.Creation
        $deployment = New-ScheduledDeployment @creation -Disabled -Confirm:$false -WhatIf:$false

        $ranMeanwhile = $false
        try {
            $null = Disable-ScheduledTask -TaskName $plan.TaskName -TaskPath $plan.TaskPath -ErrorAction Stop
            $current = Get-ScheduledTask -TaskName $plan.TaskName -TaskPath $plan.TaskPath -ErrorAction Stop
            $taskInfo = Get-ScheduledTaskInfo -TaskName $plan.TaskName -TaskPath $plan.TaskPath -ErrorAction Stop
            $ranMeanwhile = -not $current -or @('Running', 'Queued') -contains [string]$current.State -or
                (Get-ScheduledLastRunText -TaskInfo $taskInfo) -ne $plan.LastRunTime
            if (-not $ranMeanwhile -and $plan.WasEnabled) {
                $null = Enable-ScheduledTask -TaskName $deployment.TaskName -TaskPath $script:TaskFolder -ErrorAction Stop
                $deployment.Status = 'Pending'
            }
        }
        catch {
            $failure = $_.Exception
            $msg = Get-LogString -Key 'scheduledDeployment.update.failed' -DefaultValue 'Could not update scheduled deployment {Id}, which was kept: {Error}' -Parameters @{ Id = $Id; Error = $failure.Message }
            $msg = @($msg) + @(Undo-ScheduledUpdate -Plan $plan -OldId $Id -NewId $deployment.Id) -join ' '
            throw [System.InvalidOperationException]::new($msg, $failure)
        }
        if ($ranMeanwhile) {
            $msg = Get-LogString -Key 'scheduledDeployment.update.ranMeanwhile' -DefaultValue 'Scheduled deployment {Id} ran while it was being updated, and was kept: try again once the run is over.' -Parameters @{ Id = $Id }
            $msg = @($msg) + @(Undo-ScheduledUpdate -Plan $plan -OldId $Id -NewId $deployment.Id) -join ' '
            throw [System.InvalidOperationException]::new($msg)
        }

        try {
            $null = Unregister-ScheduledTask -TaskName $plan.TaskName -TaskPath $plan.TaskPath -Confirm:$false -ErrorAction Stop
            Remove-SavedDeploymentInfo -Id $Id
            Remove-ScheduledDeploymentDirectory -Id $Id
        }
        catch {
            # The new schedule is in place and the old one disabled: nothing is lost or runs twice
            $deployment.UpdateWarning = Get-LogString -Key 'scheduledDeployment.warning.oldNotRemoved' -DefaultValue 'Scheduled deployment {NewId} replaces {Id}, which is disabled but could not be removed completely: {Error}' -Parameters @{ NewId = $deployment.Id; Id = $Id; Error = $_.Exception.Message }
            Write-Status -Message $deployment.UpdateWarning -Level 'Warning'
        }

        Write-Status -Message (Get-LogString -Key 'scheduledDeployment.updated' -DefaultValue 'Scheduled deployment {Id} updated: it is now {NewId}' -Parameters @{ Id = $Id; NewId = $deployment.Id }) -Level 'Success'
        return $deployment
    }
}

function Enable-ScheduledDeployment {
    <#
    .SYNOPSIS
        Enables a disabled scheduled deployment.
    .DESCRIPTION
        Re-enables a previously disabled scheduled deployment task in Windows Task Scheduler.
        Requires administrator privileges and throws an UnauthorizedAccessException if not elevated.

    .PARAMETER Id
        The deployment ID to enable.

    .EXAMPLE
        Enable-ScheduledDeployment -Id 'abc12345'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [string]$Id
    )

    process {
        if (-not (Test-AdministratorPrivileges)) {
            $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
            throw [System.UnauthorizedAccessException]::new($msg)
        }

        $task = Resolve-ScheduledDeploymentTask -Id $Id

        try {
            Enable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop

            $msg = Get-LogString -Key 'scheduledDeployment.enabled' -DefaultValue 'Scheduled deployment enabled: {Id}' -Parameters @{ Id = $Id }
            Write-Status -Message $msg -Level 'Success'
        }
        catch {
            $msg = Get-LogString -Key 'scheduledDeployment.error.enableFailed' -DefaultValue 'Failed to enable scheduled deployment: {Error}' -Parameters @{ Error = $_.Exception.Message }
            Write-Status -Message $msg -Level 'Error'
            throw
        }
    }
}

function Disable-ScheduledDeployment {
    <#
    .SYNOPSIS
        Disables a scheduled deployment without removing it.
    .DESCRIPTION
        Disables an active scheduled deployment task in Windows Task Scheduler while preserving
        its configuration. Requires administrator privileges and can be re-enabled later with
        Enable-ScheduledDeployment.

    .PARAMETER Id
        The deployment ID to disable.

    .EXAMPLE
        Disable-ScheduledDeployment -Id 'abc12345'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [string]$Id
    )

    process {
        if (-not (Test-AdministratorPrivileges)) {
            $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
            throw [System.UnauthorizedAccessException]::new($msg)
        }

        $task = Resolve-ScheduledDeploymentTask -Id $Id

        try {
            Disable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop

            $msg = Get-LogString -Key 'scheduledDeployment.disabled' -DefaultValue 'Scheduled deployment disabled: {Id}' -Parameters @{ Id = $Id }
            Write-Status -Message $msg -Level 'Success'
        }
        catch {
            $msg = Get-LogString -Key 'scheduledDeployment.error.disableFailed' -DefaultValue 'Failed to disable scheduled deployment: {Error}' -Parameters @{ Error = $_.Exception.Message }
            Write-Status -Message $msg -Level 'Error'
            throw
        }
    }
}

function Start-ScheduledDeployment {
    <#
    .SYNOPSIS
        Manually triggers a scheduled deployment to run immediately.
    .DESCRIPTION
        Forces an immediate execution of a scheduled deployment task, bypassing its configured
        trigger schedule. Requires administrator privileges and the task must already exist
        in Windows Task Scheduler.

    .PARAMETER Id
        The deployment ID to start.

    .EXAMPLE
        Start-ScheduledDeployment -Id 'abc12345'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [string]$Id
    )

    process {
        if (-not (Test-AdministratorPrivileges)) {
            $msg = Get-LogString -Key 'core.admin_required' -DefaultValue 'Administrator privileges required'
            throw [System.UnauthorizedAccessException]::new($msg)
        }

        $task = Resolve-ScheduledDeploymentTask -Id $Id

        try {
            Start-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop

            $msg = Get-LogString -Key 'scheduledDeployment.started' -DefaultValue 'Scheduled deployment started: {Id}' -Parameters @{ Id = $Id }
            Write-Status -Message $msg -Level 'Success'
        }
        catch {
            $msg = Get-LogString -Key 'scheduledDeployment.error.startFailed' -DefaultValue 'Failed to start scheduled deployment: {Error}' -Parameters @{ Error = $_.Exception.Message }
            Write-Status -Message $msg -Level 'Error'
            throw
        }
    }
}

# === PERSISTENCE FUNCTIONS ===

function Save-ScheduledDeploymentInfo {
    <#
    .SYNOPSIS
        Saves deployment info to local storage.
    .DESCRIPTION
        Persists a scheduled deployment's metadata (profile name, trigger type, creation time,
        and options) to the local JSON storage file for retrieval across sessions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ScheduledDeploymentInfo]$Deployment
    )

    try {
        $deployments = @{}

        if (Test-Path $script:ScheduledDeploymentsPath) {
            $content = Get-Content -Path $script:ScheduledDeploymentsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($content) {
                $existing = $content | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($existing) {
                    foreach ($prop in $existing.PSObject.Properties) {
                        $deployments[$prop.Name] = $prop.Value
                    }
                }
            }
        }

        $deployments[$Deployment.Id] = @{
            ProfileName = $Deployment.ProfileName
            TriggerType = $Deployment.TriggerType
            CreatedAt = $Deployment.CreatedAt.ToString('o')
            CreatedBy = $Deployment.CreatedBy
            Options = $Deployment.Options
            EngineVersion = $Deployment.EngineVersion
            EnginePath = $Deployment.EnginePath
        }

        # Ensure directory exists
        $configDir = Split-Path $script:ScheduledDeploymentsPath -Parent
        if (-not (Test-Path $configDir)) {
            New-Item -Path $configDir -ItemType Directory -Force | Out-Null
        }

        $deployments | ConvertTo-Json -Depth 10 | Set-Content -Path $script:ScheduledDeploymentsPath -Encoding UTF8
    }
    catch {
        Write-Status -Message "Could not save deployment info: $($_.Exception.Message)" -Level 'Warning'
    }
}

function Get-SavedDeploymentInfo {
    <#
    .SYNOPSIS
        Gets saved deployment info from local storage.
    .DESCRIPTION
        Reads the local JSON storage file and retrieves the metadata for a specific
        scheduled deployment by its ID. Returns null if the file or entry does not exist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    try {
        if (-not (Test-Path $script:ScheduledDeploymentsPath)) {
            return $null
        }

        $content = Get-Content -Path $script:ScheduledDeploymentsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if (-not $content) {
            return $null
        }

        $deployments = $content | ConvertFrom-Json -ErrorAction SilentlyContinue
        if (-not $deployments) {
            return $null
        }

        if ($deployments.PSObject.Properties[$Id]) {
            $info = $deployments.$Id
            return @{
                ProfileName = $info.ProfileName
                TriggerType = $info.TriggerType
                CreatedAt = [datetime]$info.CreatedAt
                CreatedBy = $info.CreatedBy
                EngineVersion = if ($info.PSObject.Properties['EngineVersion']) { $info.EngineVersion } else { $null }
                EnginePath = if ($info.PSObject.Properties['EnginePath']) { $info.EnginePath } else { $null }
                Options = if ($info.Options) {
                    $opts = @{}
                    foreach ($prop in $info.Options.PSObject.Properties) {
                        $opts[$prop.Name] = $prop.Value
                    }
                    $opts
                } else { @{} }
            }
        }

        return $null
    }
    catch {
        return $null
    }
}

function Remove-SavedDeploymentInfo {
    <#
    .SYNOPSIS
        Removes saved deployment info from local storage.
    .DESCRIPTION
        Deletes the metadata entry for a specific scheduled deployment from the local
        JSON storage file, preserving all other entries.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    try {
        if (-not (Test-Path $script:ScheduledDeploymentsPath)) {
            return
        }

        $content = Get-Content -Path $script:ScheduledDeploymentsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if (-not $content) {
            return
        }

        $deployments = $content | ConvertFrom-Json -ErrorAction SilentlyContinue
        if (-not $deployments) {
            return
        }

        $newDeployments = @{}
        foreach ($prop in $deployments.PSObject.Properties) {
            if ($prop.Name -ne $Id) {
                $newDeployments[$prop.Name] = $prop.Value
            }
        }

        $newDeployments | ConvertTo-Json -Depth 10 | Set-Content -Path $script:ScheduledDeploymentsPath -Encoding UTF8
    }
    catch {
        Write-Status -Message "Could not remove deployment info: $($_.Exception.Message)" -Level 'Warning'
    }
}

# === UTILITY FUNCTIONS ===

function Get-ScheduledDeploymentSummary {
    <#
    .SYNOPSIS
        Gets a summary of all scheduled deployments.
    .DESCRIPTION
        Queries all scheduled deployments including completed ones and returns aggregate
        counts broken down by status (Pending, Running, Completed, Failed, Disabled).

    .OUTPUTS
        [hashtable] Summary statistics.

    .EXAMPLE
        Get-ScheduledDeploymentSummary
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $deployments = @(Get-ScheduledDeployment -IncludeCompleted)

    return @{
        Total = $deployments.Count
        Pending = @($deployments | Where-Object { $_.Status -eq 'Pending' }).Count
        Running = @($deployments | Where-Object { $_.Status -eq 'Running' }).Count
        Completed = @($deployments | Where-Object { $_.Status -eq 'Completed' }).Count
        Failed = @($deployments | Where-Object { $_.Status -eq 'Failed' }).Count
        Cancelled = @($deployments | Where-Object { $_.Status -eq 'Cancelled' }).Count
        NextScheduled = ($deployments | Where-Object { $_.Status -eq 'Pending' -and $_.ScheduledTime -gt (Get-Date) } | Sort-Object ScheduledTime | Select-Object -First 1)
    }
}

function Initialize-ScheduledDeploymentTaskFolder {
    <#
    .SYNOPSIS
        Initializes the WinForge task folder in Task Scheduler.

    .DESCRIPTION
        Creates the \WinForge\ folder in Task Scheduler if it doesn't exist.
    #>
    [CmdletBinding()]
    param()

    if (-not (Test-AdministratorPrivileges)) {
        return
    }

    try {
        $scheduleService = New-Object -ComObject 'Schedule.Service'
        $scheduleService.Connect()
        $rootFolder = $scheduleService.GetFolder('\')

        try {
            $null = $rootFolder.GetFolder('WinForge')
        }
        catch {
            $null = $rootFolder.CreateFolder('WinForge')
            Write-Status -Message 'Created WinForge task folder' -Level 'Verbose'
        }
    }
    catch {
        # Task folder initialization is non-critical (will be created when needed)
        Write-Verbose "Task folder initialization deferred: $($_.Exception.Message)"
    }
}

# === MODULE INITIALIZATION ===

# Initialize task folder on module load (if admin)
Initialize-ScheduledDeploymentTaskFolder

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'New-ScheduledDeployment',
    'Get-ScheduledDeployment',
    'Remove-ScheduledDeployment',
    'Update-ScheduledDeployment',
    'Enable-ScheduledDeployment',
    'Disable-ScheduledDeployment',
    'Start-ScheduledDeployment',
    'Get-ScheduledDeploymentSummary',
    'Test-ScheduledTasksAvailable'
)
