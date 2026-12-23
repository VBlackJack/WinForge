<#
.SYNOPSIS
    WinForge - Trust decision on a program of a Microsoft package an account without a profile runs

.DESCRIPTION
    SYSTEM has no package registration and does not find winget by name, so the program is
    taken from the package folder of Windows, and judged before it is run. Callers run the
    program they are given, and nothing else.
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
function Import-PackagedProgramLocalization {
    <# .SYNOPSIS Imports the texts when they are not there: another module may have removed them. #>
    if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
        Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\Localization.psm1')
    }
}
Import-PackagedProgramLocalization
if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue)) {
    Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\Core.psm1')
}
if (-not (Get-Command -Name Get-Timeout -ErrorAction SilentlyContinue)) {
    Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1')
}

# === CONSTANTS ===
# Only these may own, or change, what SYSTEM runs: SYSTEM, Administrators, TrustedInstaller
$script:PackagedTrustedSids = @('S-1-5-18', 'S-1-5-32-544',
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
# Rights on a parent that let someone swap a folder below it: delete child, delete, change
# permissions, take ownership, generic all and maximum allowed. Same as in DirectoryTrust.psm1
$script:ReplaceChildMask = 0x120D0040
# A drive root cannot be deleted or renamed, whatever its DELETE right says
$script:DeleteRight = 0x00010000
# X:\ : a share or a relative path is not judged
$script:DriveRootedPattern = '^[A-Za-z]:\\'

$script:PackageRootFolder = 'WindowsApps'
# Publisher id of Microsoft
$script:MicrosoftPublisherId = '8wekyb3d8bbwe'
# <name>_<version>_<architecture>__<publisher>. A bundle has ~ for the architecture: never counts
$script:PackageFolderFormat = '^{0}_(?<version>\d+(\.\d+){{1,3}})_(x64|arm64)__{1}$'
$script:SignerOrganization = 'O=Microsoft Corporation'

$script:WinGetPackage = @{
    PackageName    = 'Microsoft.DesktopAppInstaller'
    Executable     = 'winget.exe'
    # The oldest version that was tried as SYSTEM
    MinimumVersion = [version]'1.26.510.0'
    SignedFile     = @('winget.exe', 'WindowsPackageManager.dll')
    # Without its package identity WinGet looks for these in System32, then in PATH, where
    # somebody else may have put them
    RuntimeFile    = @('MSVCP140.dll', 'VCRUNTIME140.dll', 'VCRUNTIME140_1.dll', 'CONCRT140.dll')
}
$script:WinGetCommandName = 'winget'
$script:MachineScopeArguments = @('--scope', 'machine')

# Accepted programs, kept for the session: only trusted accounts can change them
$script:AcceptedPrograms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$script:StartedPrograms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
# Refusals already warned about in this session
$script:ReportedRefusals = [System.Collections.Generic.HashSet[string]]::new()
# Set once WinGet gave no answer
$script:NoAnswerRefusal = $null

# === FUNCTIONS ===

function Test-SystemAccount {
    <# .SYNOPSIS Tells whether this process runs as SYSTEM. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
}

function Get-PackagedProgramDriveType {
    <# .SYNOPSIS Returns the type of the drive of a root such as C:\. #>
    [CmdletBinding()]
    [OutputType([System.IO.DriveType])]
    param([Parameter(Mandatory)][string]$Root)

    return [System.IO.DriveInfo]::new($Root).DriveType
}

function Get-PackagedProgramDescriptor {
    <# .SYNOPSIS Returns the owner and access list of a file or folder. #>
    [CmdletBinding()]
    [OutputType([System.Security.AccessControl.RawSecurityDescriptor])]
    param([Parameter(Mandatory)][string]$Path)

    $bytes = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    return [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
}

function Get-PackagedProgramSignature {
    <# .SYNOPSIS Returns the Authenticode signature of a file. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    return Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
}

function Get-PackagedProgramSystemDirectory {
    <# .SYNOPSIS Returns the System32 folder of this PC. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [Environment]::SystemDirectory
}

function Get-PackagedProgramAccountName {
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

function Get-UntrustedAccountList {
    <#
    .SYNOPSIS
        Returns the names of the accounts, other than the trusted ones, that control an item.
    .PARAMETER Above
        The item is a parent: it is only judged on what would let someone replace what is below.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Item,
        [switch]$Above
    )

    $check = @{
        Descriptor = Get-PackagedProgramDescriptor -Path $Item.FullName
        TrustedSid = $script:PackagedTrustedSids
    }
    if ($Above) {
        # A parent may let others add files, not replace what is below it
        $check.DeniedMask = $script:ReplaceChildMask
        if (-not (Split-Path $Item.FullName -Parent)) { $check.DeniedMask = $script:ReplaceChildMask -band (-bnot $script:DeleteRight) }
        $check.SkipInheritOnly = $true
    }
    $violations = @(Get-DirectoryTrustViolation @check)
    if ($violations.Count -eq 0) { return }
    return @($violations | ForEach-Object { Get-PackagedProgramAccountName -Sid $_ }) -join ', '
}

function Assert-PackagedLocalPath {
    <# .SYNOPSIS Refuses a path that is not on a fixed drive, or goes through a link. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    # A share or a stick can show any access list
    if ($Path -notmatch $script:DriveRootedPattern -or
        (Get-PackagedProgramDriveType -Root ([System.IO.Path]::GetPathRoot($Path))) -ne [System.IO.DriveType]::Fixed) {
        $msg = Get-LogString -Key 'packagedProgram.not_local' -DefaultValue '{Path} is not on a fixed drive of this PC.' -Parameters @{ Path = $Path }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
    $link = Find-ReparsePointInPath -Path $Path
    if ($link) {
        $msg = Get-LogString -Key 'packagedProgram.link' -DefaultValue '{Path} is a link or junction, so what it leads to can change.' -Parameters @{ Path = $link }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
}

function Assert-PackagedItemTrusted {
    <# .SYNOPSIS Refuses a file or folder that others than the trusted accounts control, or a link. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Item,
        [switch]$Above
    )

    if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        $msg = Get-LogString -Key 'packagedProgram.link' -DefaultValue '{Path} is a link or junction, so what it leads to can change.' -Parameters @{ Path = $Item.FullName }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
    $accounts = Get-UntrustedAccountList -Item $Item -Above:$Above
    if ($accounts) {
        $msg = Get-LogString -Key 'packagedProgram.untrusted' -DefaultValue '{Path} can be changed by {Accounts}, who could replace the program.' -Parameters @{ Path = $Item.FullName; Accounts = $accounts }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
}

function Assert-PackagedFolderTrusted {
    <# .SYNOPSIS Judges the parents of a folder, then the folder and everything in it. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $folder = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    for ($parent = $folder.Parent; $null -ne $parent; $parent = $parent.Parent) {
        Assert-PackagedItemTrusted -Item $parent -Above
    }

    Assert-PackagedItemTrusted -Item $folder
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($folder.FullName)
    while ($pending.Count -gt 0) {
        foreach ($child in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
            Assert-PackagedItemTrusted -Item $child
            if ($child -is [System.IO.DirectoryInfo]) { $pending.Push($child.FullName) }
        }
    }
}

function Assert-PackagedSignature {
    <# .SYNOPSIS Refuses a file without a valid signature whose organization is Microsoft. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $status = 'FileNotFound'
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $signature = Get-PackagedProgramSignature -Path $Path
        $status = [string]$signature.Status
        # One line per part: a text search in the subject can be fooled by a quoted name
        if ($status -eq 'Valid' -and
            @($signature.SignerCertificate.SubjectName.Format($true) -split '\r?\n') -ccontains $script:SignerOrganization) { return }
    }
    $msg = Get-LogString -Key 'packagedProgram.not_signed' -DefaultValue '{Path} has no valid signature of Microsoft Corporation ({Status}).' -Parameters @{ Path = $Path; Status = $status }
    throw [System.UnauthorizedAccessException]::new($msg)
}

function Assert-PackagedRuntime {
    <# .SYNOPSIS Refuses a System32 folder without all the files the program loads. #>
    [CmdletBinding()]
    param([string[]]$RuntimeFile = @())

    $folder = Get-PackagedProgramSystemDirectory
    $missing = @($RuntimeFile | Where-Object { -not [System.IO.File]::Exists((Join-Path $folder $_)) })
    if ($missing.Count -eq 0) { return }
    $msg = Get-LogString -Key 'packagedProgram.runtime_missing' -DefaultValue 'the Visual C++ runtime is not complete in {Folder}: {Files}. Install Visual C++ 2015-2022 (x64).' -Parameters @{ Folder = $folder; Files = ($missing -join ', ') }
    throw [System.UnauthorizedAccessException]::new($msg)
}

function Find-PackagedProgram {
    <# .SYNOPSIS Returns the folder and version of the highest package that holds the program, or nothing. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$PackageName,
        [Parameter(Mandatory)][string]$Executable
    )

    $root = Join-Path (Get-ProgramFilesDirectory) $script:PackageRootFolder
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return }
    $pattern = $script:PackageFolderFormat -f [regex]::Escape($PackageName), $script:MicrosoftPublisherId

    $found = foreach ($folder in Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction Stop) {
        if ($folder.Name -notmatch $pattern) { continue }
        $version = [version]$Matches.version
        $program = Join-Path $folder.FullName $Executable
        if (Test-Path -LiteralPath $program -PathType Leaf) {
            [pscustomobject]@{ Folder = $folder.FullName; Program = $program; Version = $version }
        }
    }
    return $found | Sort-Object -Property Version -Descending | Select-Object -First 1
}

function Get-TrustedPackagedProgram {
    <#
    .SYNOPSIS
        Returns the program of the highest version of a Microsoft package, when it may be run.
    .DESCRIPTION
        Looks below the WindowsApps folder of Program Files for the x64 or arm64 packages of
        Microsoft that hold the program. Only the highest version is judged: when it is
        refused, no older one is tried. The whole package folder and its parents must be
        controlled by trusted accounts only, and the listed files must be signed.

        The path holds the version and goes away with an update of the package: ask each
        time, never store it.
    .PARAMETER SignedFile
        Files of the package whose signature is checked. The program by default.
    .PARAMETER RuntimeFile
        Files that must be in System32.
    .OUTPUTS
        [pscustomobject] Program is the full path to run; Refusal says why a program that is
        there is not run. Both are empty when there is no such program.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$PackageName,
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][version]$MinimumVersion,
        [string[]]$SignedFile,
        [string[]]$RuntimeFile = @()
    )

    $result = [pscustomobject]@{ Program = $null; Refusal = $null }
    if (-not $SignedFile) { $SignedFile = @($Executable) }
    try {
        Import-PackagedProgramLocalization
        $package = Find-PackagedProgram -PackageName $PackageName -Executable $Executable
        if (-not $package) { return $result }

        if ($package.Version -lt $MinimumVersion) {
            $msg = Get-LogString -Key 'packagedProgram.too_old' -DefaultValue '{Path} is too old: version {Minimum} or later is required. Update it from the Microsoft Store.' -Parameters @{ Path = $package.Program; Minimum = [string]$MinimumVersion }
            throw [System.UnauthorizedAccessException]::new($msg)
        }
        # What was checked is part of the key: another caller may ask for more
        $key = @($package.Program) + $SignedFile + $RuntimeFile -join '|'
        if (-not $script:AcceptedPrograms.Contains($key)) {
            Assert-PackagedLocalPath -Path $package.Program
            Assert-PackagedFolderTrusted -Path $package.Folder
            foreach ($name in $SignedFile) { Assert-PackagedSignature -Path (Join-Path $package.Folder $name) }
            Assert-PackagedRuntime -RuntimeFile $RuntimeFile
            $null = $script:AcceptedPrograms.Add($key)
        }
        $result.Program = $package.Program
    } catch {
        # Never "not found" and never an acceptance
        $result.Refusal = $_.Exception.Message
    }
    return $result
}

function Assert-TemporaryFolderTrusted {
    <#
    .SYNOPSIS
        Refuses a temporary folder that others than the trusted accounts control.
    .DESCRIPTION
        WinGet runs what it downloads from there. TMP, else TEMP: GetTempPath is not used,
        under PowerShell 7 it answers another folder for SYSTEM.
    #>
    [CmdletBinding()]
    param()

    $path = if ($env:TMP) { $env:TMP } else { $env:TEMP }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) {
        $msg = Get-LogString -Key 'packagedProgram.temporary_missing' -DefaultValue 'no temporary folder is set for this session.'
        throw [System.UnauthorizedAccessException]::new($msg)
    }
    Assert-PackagedLocalPath -Path $path

    $folder = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    $above = $false
    for ($item = $folder; $null -ne $item; $item = $item.Parent) {
        $accounts = Get-UntrustedAccountList -Item $item -Above:$above
        if ($accounts) {
            $msg = Get-LogString -Key 'packagedProgram.temporary_untrusted' -DefaultValue 'it would run what it downloads to {Path}, which {Accounts} can change. A WinForge schedule uses a protected folder.' -Parameters @{ Path = $item.FullName; Accounts = $accounts }
            throw [System.UnauthorizedAccessException]::new($msg)
        }
        $above = $true
    }
}

function Assert-ProgramStarts {
    <# .SYNOPSIS Refuses a program that does not answer its version: an old C++ runtime does that. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Program)

    if ($script:StartedPrograms.Contains($Program)) { return }
    $limit = Get-Timeout -TimeoutKey 'ProcessStart'
    $response = Invoke-NativeCommandUtf8 -FilePath $Program -ArgumentList @('--version') -TimeoutSeconds $limit
    if ($response.TimedOut -or $response.ExitCode -ne 0) {
        $msg = Get-LogString -Key 'packagedProgram.does_not_start' -DefaultValue '{Path} does not start (code {ExitCode}).' -Parameters @{ Path = $Program; ExitCode = $response.ExitCode }
        # Waited for once: the next caller would wait as long again
        if ($response.TimedOut) { Stop-WinGetUse -Seconds $limit }
        throw [System.UnauthorizedAccessException]::new($msg)
    }
    $null = $script:StartedPrograms.Add($Program)
}

function Write-WinGetRefusal {
    <# .SYNOPSIS Writes a refusal: a warning the first time, many callers ask. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message)

    $level = if ($script:ReportedRefusals.Contains($Message)) { 'Verbose' } else { 'Warning' }
    try {
        Write-Status -Message $Message -Level $level
    } catch {
        if ($level -eq 'Warning') {
            Write-Warning -Message $Message -WarningAction Continue
        } else {
            Write-Verbose $Message
        }
    }
    $null = $script:ReportedRefusals.Add($Message)
}

function Get-RunnableWinGet {
    <#
    .SYNOPSIS
        Says which winget may be run, and how.
    .DESCRIPTION
        A session that is not SYSTEM runs winget by name, as PATH finds it. SYSTEM runs the
        judged program of the App Installer package, for all accounts, with a time limit on
        each query, and never looks in PATH. The path holds the version: ask each time.
    .OUTPUTS
        [pscustomobject] Program is what to run; Refusal says why a program that is there is
        not run; MachineScope is true for SYSTEM even without a program; ScopeArguments are
        added to the commands of winget; QueryTimeoutSeconds is 0 without a time limit.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $result = [pscustomobject]@{
        Program             = $null
        Refusal             = $null
        MachineScope        = $false
        ScopeArguments      = @()
        QueryTimeoutSeconds = 0
    }
    if (-not (Test-SystemAccount)) {
        if (Get-Command -Name $script:WinGetCommandName -ErrorAction SilentlyContinue) { $result.Program = $script:WinGetCommandName }
        return $result
    }

    $result.MachineScope = $true
    $result.ScopeArguments = $script:MachineScopeArguments
    $result.QueryTimeoutSeconds = Get-Timeout -TimeoutKey 'WinGetQuery'
    if ($script:NoAnswerRefusal) {
        $result.Refusal = $script:NoAnswerRefusal
        Write-WinGetRefusal -Message $result.Refusal
        return $result
    }

    try { Import-PackagedProgramLocalization } catch { Write-Verbose $_.Exception.Message }
    $reason = $null
    try {
        $package = $script:WinGetPackage
        $found = Get-TrustedPackagedProgram @package
        $reason = $found.Refusal
        if ($found.Program) {
            Assert-TemporaryFolderTrusted
            Assert-ProgramStarts -Program $found.Program
            $result.Program = $found.Program
        }
    } catch {
        $reason = $_.Exception.Message
    }
    if (-not $reason) { return $result }

    # Set first: nothing that fails from here on may lose the refusal
    $result.Refusal = "WinGet was found but is not run: $reason"
    try {
        $result.Refusal = Get-LogString -Key 'packagedProgram.winget_refused' -DefaultValue 'WinGet was found but is not run: {Error}' -Parameters @{ Error = $reason }
    } catch {
        Write-Verbose $_.Exception.Message
    }
    Write-WinGetRefusal -Message $result.Refusal
    return $result
}

function Stop-WinGetUse {
    <#
    .SYNOPSIS
        Says that winget gave no answer: SYSTEM does not use it any more in this session.
    .DESCRIPTION
        In a parallel run each worker has its own state: the refusal holds for that worker only.
    .PARAMETER Seconds
        How long it was waited for.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$Seconds)

    if (-not (Test-SystemAccount)) { return }
    $script:NoAnswerRefusal = "WinGet gave no answer in $Seconds seconds and is not used any more in this run."
    try {
        Import-PackagedProgramLocalization
        $script:NoAnswerRefusal = Get-LogString -Key 'packagedProgram.no_answer' -DefaultValue 'WinGet gave no answer in {Seconds} seconds and is not used any more in this run.' -Parameters @{ Seconds = $Seconds }
    } catch {
        Write-Verbose $_.Exception.Message
    }
    Write-WinGetRefusal -Message $script:NoAnswerRefusal
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Test-SystemAccount',
    'Get-TrustedPackagedProgram',
    'Get-RunnableWinGet',
    'Stop-WinGetUse'
)
