<#
.SYNOPSIS
    WinForge - Trust decision on the Chocolatey program an elevated process runs

.DESCRIPTION
    Finds the choco program and tells whether it may be run. Also judges the folder
    Chocolatey is installed to. Callers run the program they are given, and nothing else.
    The same judgement says which other command an elevated process may run.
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
$script:RepositoryRoot = Split-Path (Split-Path -Parent $PSCommandPath) -Parent

# Only what is missing: a copy nested here would leave the session with the module that removes us
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\DirectoryTrust.psm1')
function Import-ChocolateyLocalization {
    <# .SYNOPSIS Imports the texts when they are not there: another module may have removed them. #>
    if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
        Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\Localization.psm1')
    }
}
Import-ChocolateyLocalization
if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue)) {
    Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\Core.psm1')
}

# === CONSTANTS ===
# Only these may own, or change, the folder whose content runs as administrator:
# SYSTEM, Administrators, TrustedInstaller
$script:ChocolateyTrustedSids = @('S-1-5-18', 'S-1-5-32-544',
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
# Chocolatey lets users write its own logs there
$script:ChocolateyLogFolder = 'logs'
# Rights on a parent that let someone swap the install folder: delete child, delete, change
# permissions, take ownership, generic all and maximum allowed
$script:ReplaceChildMask = 0x120D0040
# A drive root cannot be deleted or renamed, whatever its DELETE right says
$script:DeleteRight = 0x00010000

$script:ChocolateyProgramFile = 'choco.exe'
# Chocolatey puts in these the shims that start the program one level up
$script:ChocolateyShimFolders = @('bin', 'redirects')
$script:ChocolateyLibraryFolder = 'lib'
# PATH entries that are followed: a share is found, then refused when judged
$script:FullPathPattern = '^([A-Za-z]:[\\/]|[\\/]{2})'
# After the drive: Windows drops the space or dots ending "X " when nothing follows, so the folder
# judged would not be the one the program is in. A colon there is a stream or a device path
$script:AmbiguousPathPattern = '[ .]\\|:'
# PowerShell takes these for a pattern, and may start the program of another path
$script:PatternCharacterPattern = '[\[\]`]'
# Command names of a detection rule that stand for Chocolatey
$script:ChocolateyCommandNames = @('choco', 'choco.exe')
$script:ChocolateyInstallVariable = 'ChocolateyInstall'
$script:ProgramExtension = '.exe'
# What a command name may be: only the program is ever run, the others are scripts
$script:CommandExtensions = @('.exe', '.cmd', '.bat', '.ps1')
# Its aliases are placeholders that only open the Store
$script:PlaceholderFolderName = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
$script:LeadingVersionPattern = '^[0-9]+(\.[0-9]+)*'
# X:\ : a share or a relative path is not judged
$script:DriveRootedPattern = '^[A-Za-z]:[\\/]'
$script:DriveRootLength = 3

# Refusals already warned about in this session
$script:ReportedRefusals = [System.Collections.Generic.HashSet[string]]::new()
# Programs already said not to be run: one line for each in a session
$script:ReportedPrograms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

# Last lookup of the library, and the PATH it came from. It says where to read, never what to run
$script:LookupPath = $null
$script:LookupProgram = $null

# === FUNCTIONS ===

function Get-AccountDisplayName {
    <# .SYNOPSIS Returns the account name of a SID, or the SID when it has none. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Sid)

    try {
        return [System.Security.Principal.SecurityIdentifier]::new($Sid).Translate([System.Security.Principal.NTAccount]).Value
    } catch {
        return $Sid
    }
}

function Assert-ChocolateyItemTrusted {
    <#
    .SYNOPSIS
        Refuses one folder or file that others than the trusted accounts control, or a link.
    .PARAMETER Folder
        The install folder, named in the message.
    .PARAMETER Above
        The item is a parent of the install folder: it is only judged on what would let someone
        replace the install folder, and the message does not ask to delete it.
    .PARAMETER Run
        The item is judged before a program is run, not before an installation: other message.
    .PARAMETER StrictOwner
        For a command other than choco: an administrator account is not accepted as owner, and
        a refusal only states the fact.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Item,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string[]]$TrustedSid,
        [switch]$Above,
        [switch]$Run,
        [switch]$StrictOwner
    )

    $parameters = @{ Folder = $Folder; Path = $Item.FullName }
    if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        $msg = if ($StrictOwner) {
            Get-LogString -Key 'packagedProgram.link' -DefaultValue '{Path} is a link or junction, so what it leads to can change.' -Parameters $parameters
        } elseif ($Run) {
            Get-LogString -Key 'prerequisites.chocolatey.run_link' -DefaultValue '{Path} is a link or junction, so what it leads to can change. An administrator must remove it, or take {Folder} out of PATH.' -Parameters $parameters
        } elseif ($Above) {
            Get-LogString -Key 'prerequisites.chocolatey.untrusted_parent_link' -DefaultValue 'Chocolatey is not installed into {Folder}: {Path}, above it, is a link or junction. Do not delete it. An administrator must choose a folder that is not behind a link, with the machine variable ChocolateyInstall.' -Parameters $parameters
        } else {
            Get-LogString -Key 'prerequisites.chocolatey.untrusted_link' -DefaultValue 'Chocolatey is not installed into {Folder}: {Path} is a link or junction. WinForge does not delete or repair it. An administrator must remove it, then run the prerequisites again.' -Parameters $parameters
        }
        throw [System.UnauthorizedAccessException]::new($msg)
    }

    $bytes = (Get-Acl -LiteralPath $Item.FullName -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    $check = @{
        Descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
        TrustedSid = $TrustedSid
        # Some elevated sessions leave their own account as owner of what they create. An owner
        # can rewrite the access list, so other commands do not get this
        AllowAdministratorOwner = -not $StrictOwner
    }
    if ($Above) {
        # A parent may let others add files, not replace what is below it
        $check.DeniedMask = $script:ReplaceChildMask
        if (-not (Split-Path $Item.FullName -Parent)) { $check.DeniedMask = $script:ReplaceChildMask -band (-bnot $script:DeleteRight) }
        $check.SkipInheritOnly = $true
    }
    $violations = @(Get-DirectoryTrustViolation @check)
    if ($violations.Count -eq 0) { return }

    $parameters.Accounts = @($violations | ForEach-Object { Get-AccountDisplayName -Sid $_ }) -join ', '
    $msg = if ($StrictOwner) {
        Get-LogString -Key 'packagedProgram.untrusted' -DefaultValue '{Path} can be changed by {Accounts}, who could replace the program.' -Parameters $parameters
    } elseif ($Run -and $Above) {
        Get-LogString -Key 'prerequisites.chocolatey.run_untrusted_parent' -DefaultValue '{Path}, above {Folder}, can be changed by {Accounts}, who could replace this folder. An administrator must remove these rights and, if one of these accounts is the owner, make Administrators the owner, or take {Folder} out of PATH.' -Parameters $parameters
    } elseif ($Run) {
        Get-LogString -Key 'prerequisites.chocolatey.run_untrusted' -DefaultValue '{Path} can be changed by {Accounts}, who could replace the program. An administrator must remove these rights and, if one of these accounts is the owner, make Administrators the owner, or take {Folder} out of PATH.' -Parameters $parameters
    } elseif ($Above) {
        Get-LogString -Key 'prerequisites.chocolatey.untrusted_parent' -DefaultValue 'Chocolatey is not installed into {Folder}: {Path}, above it, can be changed by {Accounts}, who could replace the folder. Do not delete or move {Path}. An administrator must remove these rights on it, or choose another folder with the machine variable ChocolateyInstall.' -Parameters $parameters
    } else {
        Get-LogString -Key 'prerequisites.chocolatey.untrusted_folder' -DefaultValue 'Chocolatey is not installed into {Folder}: {Path} can be changed by {Accounts}. WinForge does not delete or repair it. An administrator must check the content of {Folder}, then delete it, move it away, or make Administrators the owner of everything in it and remove the rights of other accounts, and run the prerequisites again.' -Parameters $parameters
    }
    throw [System.UnauthorizedAccessException]::new($msg)
}

function Test-ChocolateyInstalled {
    <#
    .SYNOPSIS
        Tells whether a folder holds a Chocolatey program that only trusted accounts control.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$TrustedSid
    )

    if (-not (Test-Path -LiteralPath (Join-Path $Path 'choco.exe') -PathType Leaf)) { return $false }
    try {
        foreach ($relative in 'choco.exe', 'bin', 'bin\choco.exe') {
            $item = Join-Path $Path $relative
            if (Test-Path -LiteralPath $item) {
                Assert-ChocolateyItemTrusted -Item (Get-Item -LiteralPath $item -Force -ErrorAction Stop) -Folder $Path -TrustedSid $TrustedSid
            }
        }
        return $true
    } catch [System.UnauthorizedAccessException] {
        Write-Verbose $_.Exception.Message
        return $false
    }
}

function Test-ElevatedProcess {
    <# .SYNOPSIS Tells whether this process runs with administrator rights. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ChocolateyCommandPath {
    <#
    .SYNOPSIS
        Returns the choco.exe found through PATH, or nothing.
    .DESCRIPTION
        Only full path entries are followed: a relative or padded one leads elsewhere from
        another folder. PATHEXT is not read: the user controls it, and an entry of it could
        lead to another program. No other extension either: Chocolatey is always choco.exe.
        The application follows the same rule.
    .PARAMETER SearchPath
        The PATH value to search. Without it, the PATH of this process.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$SearchPath)

    if (-not $PSBoundParameters.ContainsKey('SearchPath')) { $SearchPath = [string]$env:PATH }
    foreach ($folder in ($SearchPath -split ';')) {
        if (-not $folder -or $folder -cne $folder.Trim() -or $folder -notmatch $script:FullPathPattern) { continue }
        try {
            $candidate = [System.IO.Path]::Combine($folder, $script:ChocolateyProgramFile)
            # False for a folder of that name
            if (-not [System.IO.File]::Exists($candidate)) { continue }
            $program = [System.IO.Path]::GetFullPath($candidate)
            if ($program.Substring(2) -notmatch $script:AmbiguousPathPattern) { return $program }
        } catch [System.ArgumentException], [System.NotSupportedException] {
            # Windows PowerShell throws on an entry with invalid characters
            Write-Verbose $_.Exception.Message
        }
    }
}

function Get-ChocolateyMachineInstall {
    <# .SYNOPSIS Returns ChocolateyInstall of the machine scope, which only administrators write. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [Environment]::GetEnvironmentVariable($script:ChocolateyInstallVariable, 'Machine')
}

function Find-ChocolateyLibrary {
    <# .SYNOPSIS Returns the library folder of an install folder, or nothing. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Root)

    if (-not $Root) { return }
    try {
        $library = [System.IO.Path]::Combine($Root, $script:ChocolateyLibraryFolder)
        if ([System.IO.Directory]::Exists($library)) { return $library }
    } catch [System.ArgumentException] {
        # Windows PowerShell throws on invalid characters
        Write-Verbose $_.Exception.Message
    }
}

function Get-ChocolateyLibraryPath {
    <#
    .SYNOPSIS
        Returns the folder where Chocolatey keeps its packages, or nothing.
    .DESCRIPTION
        The library of the first of these folders that has one: ChocolateyInstall of the
        process, of the machine, then the folder of the choco.exe found through PATH, or its
        parent for a shim folder. Nothing is run, judged or written to the environment.
        The application follows the same rule.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $library = Find-ChocolateyLibrary -Root ([Environment]::GetEnvironmentVariable($script:ChocolateyInstallVariable, 'Process'))
    if (-not $library) { $library = Find-ChocolateyLibrary -Root (Get-ChocolateyMachineInstall) }
    if ($library) { return $library }

    $path = [string]$env:PATH
    if ($script:LookupPath -cne $path) {
        $script:LookupProgram = Get-ChocolateyCommandPath
        $script:LookupPath = $path
    }
    if (-not $script:LookupProgram) { return }
    $folder = [System.IO.Path]::GetDirectoryName($script:LookupProgram)
    if ($script:ChocolateyShimFolders -contains [System.IO.Path]::GetFileName($folder)) {
        $folder = [System.IO.Path]::GetDirectoryName($folder)
    }
    return Find-ChocolateyLibrary -Root $folder
}

function Set-ChocolateyProcessInstall {
    <# .SYNOPSIS Gives ChocolateyInstall of this process the given value, or removes it. #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Value)

    if ($Value) {
        [Environment]::SetEnvironmentVariable($script:ChocolateyInstallVariable, $Value, 'Process')
    } else {
        # A null given to .NET from PowerShell arrives empty, which does not remove it everywhere
        Remove-Item -LiteralPath "Env:\$($script:ChocolateyInstallVariable)" -ErrorAction SilentlyContinue
    }
}

function Get-ChocolateyDriveType {
    <# .SYNOPSIS Returns the type of the drive of a root such as C:\. #>
    [CmdletBinding()]
    [OutputType([System.IO.DriveType])]
    param([Parameter(Mandatory)][string]$Root)

    return [System.IO.DriveInfo]::new($Root).DriveType
}

function Assert-ChocolateyProgramTrusted {
    <#
    .SYNOPSIS
        Refuses a choco program that others than the trusted accounts could change or replace.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Program,
        [switch]$StrictOwner
    )

    # A share or a stick can show any access list, and a relative path does not lead to the
    # same file for the one who judges and the one who starts
    if ($Program -notmatch $script:DriveRootedPattern -or
        (Get-ChocolateyDriveType -Root $Program.Substring(0, $script:DriveRootLength)) -ne [System.IO.DriveType]::Fixed) {
        $msg = if ($StrictOwner) {
            Get-LogString -Key 'packagedProgram.not_local' -DefaultValue '{Path} is not on a fixed drive of this PC.' -Parameters @{ Path = $Program }
        } else {
            Get-LogString -Key 'prerequisites.chocolatey.run_not_local' -DefaultValue '{Path} is not a program on a fixed drive of this PC. An administrator must take its folder out of PATH.' -Parameters @{ Path = $Program }
        }
        throw [System.UnauthorizedAccessException]::new($msg)
    }

    $folder = Split-Path $Program -Parent
    Assert-ChocolateyDirectoryTrusted -Path $folder -SkipContent -Run -StrictOwner:$StrictOwner
    $items = @($Program)
    # bin\choco.exe is a shim that starts ..\choco.exe: that folder and that program run too
    $parent = Split-Path $folder -Parent
    if ($parent -and $script:ChocolateyShimFolders -contains [System.IO.Path]::GetFileName($folder)) {
        $target = Join-Path $parent $script:ChocolateyProgramFile
        if (Test-Path -LiteralPath $target -PathType Leaf) { $items += $parent, $target }
    }
    foreach ($path in $items) {
        Assert-ChocolateyItemTrusted -Item (Get-Item -LiteralPath $path -Force -ErrorAction Stop) -Folder $folder -TrustedSid $script:ChocolateyTrustedSids -Run -StrictOwner:$StrictOwner
    }
}

function Get-RunnableChocolatey {
    <#
    .SYNOPSIS
        Says which choco may be run: the only way WinForge runs Chocolatey.
    .DESCRIPTION
        PATH also holds folders of the user, so an elevated session judges the program found,
        its folder and the parents of that folder, before each run. Before that it gives
        ChocolateyInstall its machine value, or removes it: Chocolatey reads its configuration
        there. No verdict is kept, so that a repaired folder is accepted at the next check.
    .OUTPUTS
        [pscustomobject] Program is the full path to run; Refusal says why a program that is
        there is not run. Both are empty when there is no Chocolatey.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    try { Import-ChocolateyLocalization } catch { Write-Verbose $_.Exception.Message }
    $result = [pscustomobject]@{ Program = $null; Refusal = $null }
    # A function or an alias of that name is not a program: never run
    $program = Get-ChocolateyCommandPath
    if (-not $program) { return $result }

    if (Test-ElevatedProcess) {
        try {
            Set-ChocolateyProcessInstall -Value (Get-ChocolateyMachineInstall)
            Assert-ChocolateyProgramTrusted -Program $program
        } catch {
            $reason = $_.Exception.Message
            # Set first: nothing that fails from here on may lose the refusal
            $result.Refusal = "Chocolatey was found but is not run: $reason"
            try {
                $result.Refusal = Get-LogString -Key 'prerequisites.chocolatey.refused' -DefaultValue 'Chocolatey was found but is not run: {Error}' -Parameters @{ Error = $reason }
            } catch {
                Write-Verbose $_.Exception.Message
            }
            # Many callers ask: warn once for each reason
            $level = if ($script:ReportedRefusals.Contains($result.Refusal)) { 'Verbose' } else { 'Warning' }
            try {
                Write-Status -Message $result.Refusal -Level $level
            } catch {
                if ($level -eq 'Warning') {
                    Write-Warning -Message $result.Refusal -WarningAction Continue
                } else {
                    Write-Verbose $result.Refusal
                }
            }
            $null = $script:ReportedRefusals.Add($result.Refusal)
            return $result
        }
    }
    $result.Program = $program
    return $result
}

function Resolve-DetectionProgram {
    <#
    .SYNOPSIS
        Says which program a command detection rule may run.
    .DESCRIPTION
        A rule that names choco, whatever the folder, gets the judged program. Any other
        command is returned as given.
    .OUTPUTS
        [pscustomobject] as Get-RunnableChocolatey: with a Refusal the application is there
        but its version is unknown; with neither it is not there.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$FilePath)

    if ($script:ChocolateyCommandNames -notcontains [System.IO.Path]::GetFileName($FilePath)) {
        return [pscustomobject]@{ Program = $FilePath; Refusal = $null }
    }
    return Get-RunnableChocolatey
}

function Test-ProgramJudgementRequired {
    <# .SYNOPSIS Tells whether this process must judge a program before running it. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return Test-ElevatedProcess
}

function Write-CommandRefusal {
    <# .SYNOPSIS Says once that a program is not run, and returns the sentence. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Program,
        [Parameter(Mandatory)][string]$Reason
    )

    $refusal = "$Program is not run in an elevated session: $Reason"
    try {
        $refusal = Get-LogString -Key 'detect.security.command_not_run' -DefaultValue '{Path} is not run in an elevated session: {Reason}' -Parameters @{ Path = $Program; Reason = $Reason }
    } catch {
        Write-Verbose $_.Exception.Message
    }
    if ($script:ReportedPrograms.Add($Program)) {
        try {
            Write-Status -Message $refusal -Level 'Warning'
        } catch {
            Write-Warning -Message $refusal -WarningAction Continue
        }
    }
    return $refusal
}

function Test-StorePlaceholder {
    <# .SYNOPSIS Tells whether an alias only opens the Store: the App Installer alone holds it. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Alias)

    $folder = [System.IO.Path]::GetDirectoryName($Alias)
    if ([System.IO.Path]::GetFileName($folder) -eq $script:PlaceholderFolderName) { return $true }
    $name = [System.IO.Path]::GetFileName($Alias)
    $holders = @([System.IO.Directory]::GetDirectories($folder) |
            Where-Object { [System.IO.File]::Exists([System.IO.Path]::Combine($_, $name)) } |
            ForEach-Object { [System.IO.Path]::GetFileName($_) })
    return $holders.Count -gt 0 -and @($holders | Where-Object { $_ -ne $script:PlaceholderFolderName }).Count -eq 0
}

function Get-CommandCandidate {
    <#
    .SYNOPSIS
        Returns where a command is looked for.
    .DESCRIPTION
        A name is looked for as <name>.exe, .cmd, .bat then .ps1 in each full path entry of PATH,
        or as it is when it ends with one of them. Spaces around an entry, then one pair of
        quotation marks around it, are not part of the folder. A full path without one of these
        extensions is tried as it is, then with each. PATHEXT is not read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)

    $names = if ($script:CommandExtensions -contains [System.IO.Path]::GetExtension($Name)) {
        @($Name)
    } else {
        @($script:CommandExtensions | ForEach-Object { $Name + $_ })
    }
    if ($Name -cne [System.IO.Path]::GetFileName($Name)) {
        if ($names[0] -cne $Name) { $Name }
        return $names
    }
    foreach ($entry in (([string]$env:PATH) -split ';')) {
        $folder = $entry.Trim()
        if ($folder.Length -ge 2 -and $folder.StartsWith('"') -and $folder.EndsWith('"')) {
            $folder = $folder.Substring(1, $folder.Length - 2)
        }
        if ($folder -notmatch $script:FullPathPattern) { continue }
        foreach ($file in $names) {
            try {
                [System.IO.Path]::Combine($folder, $file)
            } catch [System.ArgumentException] {
                # Windows PowerShell throws on an entry with invalid characters
                Write-Verbose $_.Exception.Message
            }
        }
    }
}

function Get-UnrunProgramDescription {
    <#
    .SYNOPSIS
        Reads the product name and version of a program that is not run, from its file.
    .DESCRIPTION
        For a script, the program one folder above it says the product: <dir>\x.cmd, <dir>\..\x.exe.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Program)

    $result = [pscustomobject]@{ Text = $null; LeadingVersion = $null }
    try {
        $described = $Program
        if ([System.IO.Path]::GetExtension($Program) -ne $script:ProgramExtension) {
            $above = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($Program))
            if (-not $above) { return $result }
            $described = [System.IO.Path]::Combine($above,
                [System.IO.Path]::GetFileNameWithoutExtension($Program) + $script:ProgramExtension)
        }
        if (-not [System.IO.File]::Exists($described)) { return $result }

        $information = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($described)
        $version = ([string]$information.ProductVersion).Trim()
        $text = ('{0} {1}' -f ([string]$information.ProductName).Trim(), $version).Trim()
        if ($text) { $result.Text = $text }
        if ($version -match $script:LeadingVersionPattern) { $result.LeadingVersion = $Matches[0] }
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        Write-Verbose $_.Exception.Message
    }
    return $result
}

function Resolve-ElevatedCommand {
    <#
    .SYNOPSIS
        Says what may be done with the command of a detection rule or of a prerequisite.
    .DESCRIPTION
        An elevated process runs only a program that no standard user can change, judged as
        Chocolatey is, by its full path. A script is never run: it starts programs that nobody
        judged. Nothing is run here and no verdict is kept. Without elevation the command is
        returned as given and nothing is looked up. The application follows the same rule.
    .PARAMETER Command
        A program name, or the full path of a program.
    .OUTPUTS
        [pscustomobject] State is one of:
        Trusted    run Program. A Refusal then says that a program of that name was passed
                   over: a "no" from Program does not prove an absence.
        Present    a program is there and is not run; Text and LeadingVersion come from its file.
        Undecided  nothing says whether the program is there.
        Absent     no program of that name.
        Refused    a Chocolatey that is there and is not run.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Command)

    $result = [pscustomobject]@{ State = 'Trusted'; Program = $null; Refusal = $null; Text = $null; LeadingVersion = $null }
    if ($script:ChocolateyCommandNames -contains [System.IO.Path]::GetFileName($Command)) {
        $choco = Resolve-DetectionProgram -FilePath $Command
        $result.Program = $choco.Program
        $result.Refusal = $choco.Refusal
        if ($choco.Refusal) { $result.State = 'Refused' } elseif (-not $choco.Program) { $result.State = 'Absent' }
        return $result
    }
    if (-not (Test-ElevatedProcess)) {
        $result.Program = $Command
        return $result
    }
    try { Import-ChocolateyLocalization } catch { Write-Verbose $_.Exception.Message }

    if ($Command -cne [System.IO.Path]::GetFileName($Command)) {
        # A relative path leads elsewhere from another folder
        if ($Command -cne $Command.Trim() -or $Command -notmatch $script:FullPathPattern) {
            $reason = Get-LogString -Key 'detect.security.command_not_run_relative' -DefaultValue 'it is not a full path.'
            $result.State = 'Undecided'
            $result.Refusal = Write-CommandRefusal -Program $Command -Reason $reason
            return $result
        }
    }
    $candidates = @(Get-CommandCandidate -Name $Command)

    $present = $null
    $presentRefusal = $null
    $alias = $null
    $aliasRefusal = $null
    foreach ($candidate in $candidates) {
        try {
            # False for a folder of that name
            if (-not [System.IO.File]::Exists($candidate)) { continue }
            $program = [System.IO.Path]::GetFullPath($candidate)
            if ($program.Substring(2) -match $script:AmbiguousPathPattern) { continue }

            $file = [System.IO.FileInfo]::new($program)
            if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $file.Length -eq 0) {
                if (-not (Test-StorePlaceholder -Alias $program) -and -not $alias) {
                    $reason = Get-LogString -Key 'detect.security.command_not_run_alias' -DefaultValue 'it is an alias or an empty file.'
                    $alias = $program
                    $aliasRefusal = Write-CommandRefusal -Program $program -Reason $reason
                }
                continue
            }

            $reason = $null
            if ([System.IO.Path]::GetExtension($program) -eq $script:ProgramExtension -and $program -match $script:PatternCharacterPattern) {
                $reason = Get-LogString -Key 'detect.security.command_not_run_characters' -DefaultValue 'its path holds a square bracket or a backtick, which PowerShell can read as another path.'
            } elseif ([System.IO.Path]::GetExtension($program) -eq $script:ProgramExtension) {
                try {
                    Assert-ChocolateyProgramTrusted -Program $program -StrictOwner
                } catch {
                    # What cannot be judged is not run
                    $reason = $_.Exception.Message
                }
            } else {
                $reason = Get-LogString -Key 'detect.security.command_not_run_script' -DefaultValue 'a script starts programs that are not checked.'
            }
            if (-not $reason) {
                $result.Program = $program
                $result.Refusal = if ($presentRefusal) { $presentRefusal } else { $aliasRefusal }
                return $result
            }

            $refusal = Write-CommandRefusal -Program $program -Reason $reason
            if (-not $present) {
                $present = $program
                $presentRefusal = $refusal
            }
        } catch {
            # What cannot be read is neither run nor taken for absent
            if (-not $alias) {
                $alias = $candidate
                $aliasRefusal = Write-CommandRefusal -Program $candidate -Reason $_.Exception.Message
            }
        }
    }

    if ($present) {
        $description = Get-UnrunProgramDescription -Program $present
        $result.State = 'Present'
        $result.Refusal = $presentRefusal
        $result.Text = $description.Text
        $result.LeadingVersion = $description.LeadingVersion
    } elseif ($alias) {
        $result.State = 'Undecided'
        $result.Refusal = $aliasRefusal
    } else {
        $result.State = 'Absent'
    }
    return $result
}

function Assert-ChocolateyDirectoryTrusted {
    <#
    .SYNOPSIS
        Refuses an install folder that others than the trusted accounts control.
    .DESCRIPTION
        None of the parents may let others replace the folder, and the folder must be owned and
        changeable by trusted accounts only. Unless the machine setting says an administrator
        installed Chocolatey there, everything in it is judged the same way and may hold no link;
        the logs folder is the exception Chocolatey makes itself: users write there. The first
        refusal stops the check. Nothing is changed.
    .PARAMETER MachineValue
        ChocolateyInstall of the machine scope, which only administrators write.
    .PARAMETER MustExist
        Also refuse a missing folder: required for the last check before the folder is used.
    .PARAMETER Run
        Word a refusal for a program about to be run.
    .PARAMETER StrictOwner
        As for Assert-ChocolateyItemTrusted, on the folder and its parents, not on its content.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$TrustedSid = $script:ChocolateyTrustedSids,
        [AllowNull()][AllowEmptyString()]
        [string]$MachineValue = (Get-ChocolateyMachineInstall),
        [switch]$MustExist,
        # Judge the folder and its parents only
        [switch]$SkipContent,
        [switch]$Run,
        [switch]$StrictOwner
    )

    $exists = Test-Path -LiteralPath $Path
    if ($MustExist -and -not $exists) {
        $msg = Get-LogString -Key 'prerequisites.chocolatey.folder_missing' -DefaultValue 'Chocolatey is not installed: the folder {Folder} does not exist any more. Somebody else may be creating and deleting it. An administrator must find out who, then run the prerequisites again.' -Parameters @{ Folder = $Path }
        throw [System.UnauthorizedAccessException]::new($msg)
    }

    $current = $Path
    while ($current -and -not (Test-Path -LiteralPath $current)) { $current = Split-Path $current -Parent }
    if (-not $current) { return }

    $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
    $above = -not $exists
    while ($null -ne $item) {
        Assert-ChocolateyItemTrusted -Item $item -Folder $Path -TrustedSid $TrustedSid -Above:$above -Run:$Run -StrictOwner:$StrictOwner
        $above = $true
        $item = if ($item -is [System.IO.FileInfo]) { $item.Directory } else { $item.Parent }
    }
    if (-not $exists -or $SkipContent) { return }

    # Where an administrator installed, the content was created by elevated sessions, which on
    # Windows client leave their own account as owner: it proves nothing
    # The setting outlives an uninstall: the program itself must be there and be trusted
    if ($MachineValue -and [System.IO.Path]::GetFullPath($MachineValue).TrimEnd('\') -eq [System.IO.Path]::GetFullPath($Path).TrimEnd('\') -and
        (Test-ChocolateyInstalled -Path $Path -TrustedSid $TrustedSid)) { return }

    # Restricting a prepared folder does not give back what it already holds
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    $logs = Join-Path $Path $script:ChocolateyLogFolder
    while ($pending.Count -gt 0) {
        foreach ($child in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
            $isLink = [bool]($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            if ($child.FullName -eq $logs -and -not $isLink) { continue }
            Assert-ChocolateyItemTrusted -Item $child -Folder $Path -TrustedSid $TrustedSid
            if ($child -is [System.IO.DirectoryInfo]) { $pending.Push($child.FullName) }
        }
    }
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Get-RunnableChocolatey',
    'Get-ChocolateyCommandPath',
    'Get-ChocolateyLibraryPath',
    'Resolve-DetectionProgram',
    'Resolve-ElevatedCommand',
    'Test-ProgramJudgementRequired',
    'Assert-ChocolateyDirectoryTrusted',
    'Assert-ChocolateyItemTrusted',
    'Test-ChocolateyInstalled'
)
