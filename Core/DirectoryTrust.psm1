<#
.SYNOPSIS
    WinForge - Trust decision on folders whose content runs with elevated rights

.DESCRIPTION
    Tells who owns or can change a folder, and whether a path goes through a link.
    Also creates folders only administrators can change, among them the one an elevated
    session prepares installers in.

    This module imports no other module: a module that imports a shared module nested takes
    it away from the session when it is unloaded. Texts come from Get-LogString when the
    session has it, else they are the English ones below.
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

# Write data, append, write (extended) attributes, delete, delete child, change permissions,
# take ownership, generic write, generic all and maximum allowed
$script:ChangeFolderMask = 0x520D0156
$script:OwnerRightsSid = 'S-1-3-4'
$script:CreatorOwnerSid = 'S-1-3-0'
# Stands for "anybody" when a descriptor names nobody
$script:EveryoneSid = 'S-1-1-0'
$script:AdministratorsGroupSid = 'S-1-5-32-544'
$script:AdministratorSids = $null
$script:NetApiType = $null
$script:SystemSid = 'S-1-5-18'
$script:UsersSid = 'S-1-5-32-545'
# May own, or change, the staging root and its parents: SYSTEM, Administrators, TrustedInstaller
$script:ParentTrustedSids = @($script:SystemSid, $script:AdministratorsGroupSid,
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
# May own, or change, the staging folder itself
$script:StagingTrustedSids = @($script:SystemSid, $script:AdministratorsGroupSid)
# Rights on a parent that let someone swap a folder below it: delete child, delete, change
# permissions, take ownership, generic all and maximum allowed.
# Same value as in ChocolateyTrust.psm1.
$script:ReplaceChildMask = 0x120D0040
# A drive root cannot be deleted or renamed, whatever its DELETE right says
$script:DeleteRight = 0x00010000
$script:ProfileListKey = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
$script:CurrentVersionKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion'
# The only two folder names Remove-ProtectedStagingDirectory deletes
$script:StagingNamePattern = '\A(WinForge_|WinForge-staging-)[0-9a-f]{32}\z'
# Permanent folder of Program Files holding the elevated staging folders
$script:StagingRootName = 'WinForge-staging'
# A killed run cannot remove its folder; a later one does, once no run can still be using it
$script:StagingRetention = [timespan]::FromDays(1)

function Get-NetApiType {
    <#
    .SYNOPSIS
        Declares, in memory, the two Windows calls that list the members of a local group.
    .DESCRIPTION
        Not Add-Type: in Windows PowerShell it compiles through files of the temporary folder of
        the user, and this runs in elevated sessions.
    #>
    [CmdletBinding()]
    [OutputType([type])]
    param()

    if ($null -eq $script:NetApiType) {
        $name = [System.Reflection.AssemblyName]::new('WinForge.NetApi')
        $module = [System.Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly($name, [System.Reflection.Emit.AssemblyBuilderAccess]::Run).DefineDynamicModule($name.Name)
        $builder = $module.DefineType('WinForge.NetApi', [System.Reflection.TypeAttributes]'Public, Class')
        $signatures = @{
            NetLocalGroupGetMembers = @([IntPtr], [string], [int], [IntPtr].MakeByRefType(), [int], [int].MakeByRefType(), [int].MakeByRefType(), [IntPtr])
            NetApiBufferFree        = @(, [IntPtr])
        }
        foreach ($entry in $signatures.GetEnumerator()) {
            $method = $builder.DefinePInvokeMethod($entry.Key, 'netapi32.dll', [System.Reflection.MethodAttributes]'Public, Static, PinvokeImpl',
                [System.Reflection.CallingConventions]::Standard, [int], [type[]]$entry.Value,
                [System.Runtime.InteropServices.CallingConvention]::Winapi, [System.Runtime.InteropServices.CharSet]::Unicode)
            $method.SetImplementationFlags([System.Reflection.MethodImplAttributes]::PreserveSig)
        }
        $script:NetApiType = $builder.CreateType()
    }
    $script:NetApiType
}

function Get-AdministratorMemberBuffer {
    <#
    .SYNOPSIS
        Returns the memory holding one SID address per member of the Administrators group.
    .DESCRIPTION
        The call of the application: level 0 returns raw SIDs, so that nothing is resolved and a
        deleted account or an Entra ID role does not fail the whole group. The caller frees
        Buffer with Clear-AdministratorMemberBuffer.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    # The group name depends on the language of Windows
    $account = [Security.Principal.SecurityIdentifier]::new($script:AdministratorsGroupSid).Translate([Security.Principal.NTAccount]).Value
    $group = $account.Substring($account.LastIndexOf('\') + 1)

    $buffer = [IntPtr]::Zero
    $read = 0
    $total = 0
    # Level 0, no length limit, on this PC
    $status = (Get-NetApiType)::NetLocalGroupGetMembers([IntPtr]::Zero, $group, 0, [ref]$buffer, -1, [ref]$read, [ref]$total, [IntPtr]::Zero)
    if ($status -ne 0) {
        Clear-AdministratorMemberBuffer -Buffer $buffer
        throw [System.ComponentModel.Win32Exception]::new($status)
    }
    [pscustomobject]@{ Buffer = $buffer; Count = $read }
}

function Clear-AdministratorMemberBuffer {
    <# .SYNOPSIS Frees what Get-AdministratorMemberBuffer returned. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][IntPtr]$Buffer)

    if ($Buffer -ne [IntPtr]::Zero) { $null = (Get-NetApiType)::NetApiBufferFree($Buffer) }
}

function Get-AdministratorMemberSid {
    <#
    .SYNOPSIS
        Returns the SIDs of the direct members of the local Administrators group.
    .DESCRIPTION
        A member whose SID cannot be read is left out, the others are kept.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $members = Get-AdministratorMemberBuffer
    try {
        for ($index = 0; $index -lt $members.Count; $index++) {
            try {
                $address = [System.Runtime.InteropServices.Marshal]::ReadIntPtr($members.Buffer, $index * [IntPtr]::Size)
                # Reading address zero would end the process instead of throwing
                if ($address -ne [IntPtr]::Zero) { [Security.Principal.SecurityIdentifier]::new($address).Value }
            }
            catch {
                Write-Verbose "A member of the Administrators group cannot be read: $($_.Exception.Message)"
            }
        }
    }
    finally {
        Clear-AdministratorMemberBuffer -Buffer $members.Buffer
    }
}

function Get-AdministratorSid {
    <#
    .SYNOPSIS
        Returns the accounts that are administrators of this PC.
    .DESCRIPTION
        The current account when this process is elevated, and the direct members of the local
        Administrators group. When the group cannot be read, only the first case counts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($null -eq $script:AdministratorSids) {
        $sids = [System.Collections.Generic.List[string]]::new()
        if (Test-ElevatedSession) {
            $sids.Add([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        }
        try {
            foreach ($sid in Get-AdministratorMemberSid) { $sids.Add($sid) }
        } catch {
            Write-Verbose "The Administrators group cannot be read: $($_.Exception.Message)"
        }
        $script:AdministratorSids = $sids.ToArray()
    }
    $script:AdministratorSids
}

function Get-DirectoryTrustViolation {
    <#
    .SYNOPSIS
        Returns the SIDs, other than the trusted ones, that own or can change a folder.
    .PARAMETER Descriptor
        Security descriptor of the folder, inherited entries included.
    .PARAMETER TrustedSid
        The only accounts allowed to own or change it.
    .PARAMETER DeniedMask
        Rights that others must not hold.
    .PARAMETER AllowAdministratorOwner
        Also accept, as owner only, an administrator of this PC: the access list is judged the
        same way. Not for folders whose content SYSTEM runs.
    .PARAMETER SkipInheritOnly
        Ignore entries that only apply to children, to judge the folder itself.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Security.AccessControl.RawSecurityDescriptor]$Descriptor,
        [Parameter(Mandatory)][string[]]$TrustedSid,
        [int]$DeniedMask = $script:ChangeFolderMask,
        [switch]$SkipInheritOnly,
        [switch]$AllowAdministratorOwner
    )

    $violations = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Descriptor.Owner) { $violations.Add($script:EveryoneSid) }
    elseif ($TrustedSid -notcontains $Descriptor.Owner.Value -and
        -not ($AllowAdministratorOwner -and @(Get-AdministratorSid) -contains $Descriptor.Owner.Value)) {
        $violations.Add($Descriptor.Owner.Value)
    }

    # A missing list grants everything to everybody
    if ($null -eq $Descriptor.DiscretionaryAcl) {
        $violations.Add($script:EveryoneSid)
    }
    else {
        foreach ($ace in $Descriptor.DiscretionaryAcl) {
            if ($ace -isnot [System.Security.AccessControl.CommonAce]) {
                $violations.Add($script:EveryoneSid)
                continue
            }
            if ($ace.AceQualifier -ne [System.Security.AccessControl.AceQualifier]::AccessAllowed) { continue }
            $sid = $ace.SecurityIdentifier.Value
            # OWNER RIGHTS only speaks for the owner, judged above
            if ($TrustedSid -contains $sid -or $sid -eq $script:OwnerRightsSid) { continue }
            $inheritOnly = ([int]$ace.AceFlags -band [int][System.Security.AccessControl.AceFlags]::InheritOnly) -ne 0
            # CREATOR OWNER on children only: whoever can create them is judged by the other entries
            if ($inheritOnly -and ($SkipInheritOnly -or $sid -eq $script:CreatorOwnerSid)) { continue }
            if ($ace.AccessMask -band $DeniedMask) { $violations.Add($sid) }
        }
    }
    $violations | Select-Object -Unique
}

function Find-ReparsePointInPath {
    <#
    .SYNOPSIS
        Returns the first junction or symbolic link met from a path up to its root, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    while ($null -ne $item) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $item.FullName }
        if ($item -is [System.IO.FileInfo]) { $item = $item.Directory } else { $item = $item.Parent }
    }
}

function Get-MachineRegistryString {
    <#
    .SYNOPSIS
        Returns a text value of the 64-bit machine registry as written, or an empty string.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Name
    )

    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $subKey = $machine.OpenSubKey($Key)
        try {
            [string]$subKey.GetValue($Name, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        }
        finally {
            if ($subKey) { $subKey.Dispose() }
        }
    }
    finally {
        $machine.Dispose()
    }
}

function Get-StagingText {
    <# .SYNOPSIS Returns a message, localized when the session has Get-LogString. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Default,
        [hashtable]$Parameters = @{}
    )

    if (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue) {
        return Get-LogString -Key $Key -DefaultValue $Default -Parameters $Parameters
    }
    $text = $Default
    foreach ($name in $Parameters.Keys) { $text = $text.Replace("{$name}", [string]$Parameters[$name]) }
    return $text
}

function Get-ProgramDataDirectory {
    <#
    .SYNOPSIS
        Returns the ProgramData folder of this PC.
    .DESCRIPTION
        Read from the machine registry. GetFolderPath('CommonApplicationData') is not used: it
        follows the SystemDrive and ProgramData variables of the process, which a user can set.
        Only %SystemDrive% is replaced, with the drive of the Windows folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $raw = Get-MachineRegistryString -Key $script:ProfileListKey -Name 'ProgramData'
    $drive = [System.IO.Path]::GetPathRoot([Environment]::SystemDirectory).TrimEnd('\')
    $path = $raw -replace '%SystemDrive%', $drive
    if ($path.Contains('%') -or $path -notmatch '^[A-Za-z]:\\') {
        throw (Get-StagingText -Key 'security.staging.program_data_invalid' -Default 'The ProgramData folder of this PC cannot be read from the registry: {Value}' -Parameters @{ Value = $raw })
    }
    return $path
}

function Get-ProgramFilesDirectory {
    <#
    .SYNOPSIS
        Returns the 64-bit Program Files folder of this PC.
    .DESCRIPTION
        Read from the 64-bit view of the machine registry, so that a 32-bit process does not get
        Program Files (x86). Neither the environment variables nor GetFolderPath are used, and
        nothing is expanded with the environment of the process.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $path = Get-MachineRegistryString -Key $script:CurrentVersionKey -Name 'ProgramFilesDir'
    if ($path.Contains('%') -or $path -notmatch '^[A-Za-z]:\\') {
        throw (Get-StagingText -Key 'security.staging.program_files_invalid' -Default 'The Program Files folder of this PC cannot be read from the registry: {Value}' -Parameters @{ Value = $path })
    }
    return $path
}

function New-ProtectedDirectorySecurity {
    <#
    .SYNOPSIS
        Builds the descriptor of a folder only Administrators and SYSTEM can change.
    .DESCRIPTION
        Inheritance is cut, Administrators own the folder, and everything is inherited by
        folders and files.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.AccessControl.DirectorySecurity])]
    param([string[]]$ReadAndExecuteSid = @())

    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner([System.Security.Principal.SecurityIdentifier]::new($script:AdministratorsGroupSid))
    $rules = @($script:StagingTrustedSids | ForEach-Object { @{ Sid = $_; Rights = 'FullControl' } }) +
        @($ReadAndExecuteSid | ForEach-Object { @{ Sid = $_; Rights = 'ReadAndExecute' } })
    foreach ($rule in $rules) {
        $sid = [System.Security.Principal.SecurityIdentifier]::new($rule.Sid)
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, $rule.Rights, 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    return $security
}

function New-ProtectedDirectory {
    <#
    .SYNOPSIS
        Creates a folder already protected, so that nobody can prepare it meanwhile.
    .DESCRIPTION
        The security descriptor is part of the creation call. A folder that exists already is
        left unchanged: the caller judges it.
    .PARAMETER ReadAndExecuteSid
        Accounts that may read and run what the folder holds.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$ReadAndExecuteSid = @()
    )

    $security = New-ProtectedDirectorySecurity -ReadAndExecuteSid $ReadAndExecuteSid
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [System.IO.FileSystemAclExtensions]::Create([System.IO.DirectoryInfo]::new($Path), $security)
    }
    else {
        $null = [System.IO.Directory]::CreateDirectory($Path, $security)
    }
}

function Test-ElevatedSession {
    <# .SYNOPSIS Tells whether this process runs with administrator rights. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-StagingFolderTrusted {
    <#
    .SYNOPSIS
        Throws when accounts other than the trusted ones control a folder.
    .PARAMETER Check
        Arguments of Get-DirectoryTrustViolation, without the descriptor.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][hashtable]$Check
    )

    $bytes = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    $violations = @(Get-DirectoryTrustViolation -Descriptor ([System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)) @Check)
    if ($violations.Count -gt 0) {
        throw (Get-StagingText -Key 'security.staging.untrusted' -Default '{Path} can be changed by, or belongs to, {Accounts}.' -Parameters @{ Path = $Path; Accounts = $violations -join ', ' })
    }
}

function Assert-StagingPathHasNoLink {
    <# .SYNOPSIS Throws when a path goes through a junction or a symbolic link. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $link = Find-ReparsePointInPath -Path $Path
    if ($link) {
        throw (Get-StagingText -Key 'security.staging.link' -Default '{Path} is a link or junction.' -Parameters @{ Path = $link })
    }
}

function Remove-ExpiredStagingDirectory {
    <# .SYNOPSIS Deletes the old folders that interrupted runs left in the staging root. Never throws. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    try {
        $limit = [datetime]::UtcNow - $script:StagingRetention
        foreach ($folder in [System.IO.DirectoryInfo]::new($Root).GetDirectories()) {
            if ($folder.CreationTimeUtc -lt $limit) { Remove-ProtectedStagingDirectory -Path $folder.FullName }
        }
    }
    catch {
        Write-Verbose "Cannot clean ${Root}: $($_.Exception.Message)"
    }
}

function New-ProtectedStagingDirectory {
    <#
    .SYNOPSIS
        Creates the folder an installer is prepared in before it is run, and returns its path.
    .DESCRIPTION
        A session that is not elevated uses a folder below FallbackRoot: nothing is run from it
        with more rights than the user has.

        An elevated session uses a new folder that only Administrators and SYSTEM can change, so
        that the file cannot be swapped between its check and its run. It is made below a
        permanent folder of Program Files with the same protection. Not ProgramData: every user
        can create or move folders there, so a program without rights could plant that folder and
        keep an open handle on it, or block WinForge by creating it first, or take the name of a
        removed one that Windows Installer or a surviving process still refers to. Nobody without
        administrator rights can create anything in Program Files. An existing root is accepted
        when only the accounts trusted on Program Files itself can change it; the new folder
        only trusts Administrators and SYSTEM. Folders older than a day are removed there. OWNER
        RIGHTS is limited to reading: an elevated session may leave the user's own account as
        owner of the files it creates, and an owner can rewrite the access list of its file.
        Any failure throws UnauthorizedAccessException: FallbackRoot is never used instead.
    .PARAMETER FallbackRoot
        Temporary folder of the user, used only when the session is not elevated.
    .PARAMETER Private
        In an elevated session, the account running it may read the folder instead of every
        user: for a folder that stays on disk with what an installer wrote in it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$FallbackRoot,
        [switch]$Private
    )

    $id = [guid]::NewGuid().ToString('N')
    if (-not (Test-ElevatedSession)) {
        $fallback = [System.IO.Path]::Combine($FallbackRoot, "WinForge_$id")
        $null = [System.IO.Directory]::CreateDirectory($fallback)
        return $fallback
    }

    try {
        $programFiles = Get-ProgramFilesDirectory
        Assert-StagingPathHasNoLink -Path $programFiles
        $folder = [System.IO.DirectoryInfo]::new($programFiles)
        while ($null -ne $folder) {
            # A parent may let others add files, not replace what is below it
            $mask = $script:ReplaceChildMask
            if ($null -eq $folder.Parent) { $mask = $mask -band (-bnot $script:DeleteRight) }
            Assert-StagingFolderTrusted -Path $folder.FullName -Check @{
                TrustedSid              = $script:ParentTrustedSids
                DeniedMask              = $mask
                SkipInheritOnly         = $true
            }
            $folder = $folder.Parent
        }

        $root = [System.IO.Path]::Combine($programFiles, $script:StagingRootName)
        if (-not (Test-Path -LiteralPath $root)) {
            New-ProtectedDirectory -Path $root -ReadAndExecuteSid $script:UsersSid
        }
        # Made by an earlier run, or else: judge it
        Assert-StagingPathHasNoLink -Path $root
        # Judged like Program Files: a root made with its inherited entries is as safe as it
        Assert-StagingFolderTrusted -Path $root -Check @{ TrustedSid = $script:ParentTrustedSids }
        Remove-ExpiredStagingDirectory -Root $root

        $path = [System.IO.Path]::Combine($root, "WinForge-staging-$id")
        # Never adopt a folder somebody else made
        if (Test-Path -LiteralPath $path) {
            throw (Get-StagingText -Key 'security.staging.exists' -Default '{Path} exists already.' -Parameters @{ Path = $path })
        }
        $reader = if ($Private) { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } else { $script:UsersSid }
        New-ProtectedDirectory -Path $path -ReadAndExecuteSid $reader, $script:OwnerRightsSid
        # Creation succeeds silently on an existing folder: judge what is on disk
        Assert-StagingPathHasNoLink -Path $path
        Assert-StagingFolderTrusted -Path $path -Check @{ TrustedSid = $script:StagingTrustedSids }
        return $path
    }
    catch {
        $message = Get-StagingText -Key 'security.staging.refused' -Default 'No protected folder can be prepared for the installer, so nothing is run. {Reason}' -Parameters @{ Reason = $_.Exception.Message }
        throw [System.UnauthorizedAccessException]::new($message, $_.Exception)
    }
}

function Test-StagingFolderHeld {
    <#
    .SYNOPSIS
        Tells whether only Administrators and SYSTEM can change what a folder holds.
    .DESCRIPTION
        Else another program could swap a subfolder for a junction while it is being emptied.
        An owner limited by OWNER RIGHTS entries without change rights cannot either.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)

    $bytes = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetSecurityDescriptorBinaryForm()
    $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
    $ownerRights = @($descriptor.DiscretionaryAcl | Where-Object {
            $_ -is [System.Security.AccessControl.CommonAce] -and $_.SecurityIdentifier.Value -eq $script:OwnerRightsSid -and
            -not ([int]$_.AceFlags -band [int][System.Security.AccessControl.AceFlags]::InheritOnly)
        })
    if ($ownerRights.Count -gt 0 -and -not ($ownerRights | Where-Object { $_.AccessMask -band $script:ChangeFolderMask })) {
        $descriptor.Owner = [System.Security.Principal.SecurityIdentifier]::new($script:AdministratorsGroupSid)
    }
    return @(Get-DirectoryTrustViolation -Descriptor $descriptor -TrustedSid $script:StagingTrustedSids).Count -eq 0
}

function Remove-StagingItem {
    <#
    .SYNOPSIS
        Deletes a file or a folder, best effort, and never what a link leads to.
    .PARAMETER HeldOnly
        Do not enter a folder that others than Administrators and SYSTEM can change.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Item,
        [switch]$HeldOnly
    )

    try {
        $isLink = $Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint
        if ($Item -is [System.IO.DirectoryInfo] -and -not $isLink) {
            if ($HeldOnly) {
                $held = Test-StagingFolderHeld -Path $Item.FullName
                # Judged first, then read again: the listing of the parent may be out of date
                $Item.Refresh()
                $isLink = $Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint
                if (-not $held -and -not $isLink) {
                    Write-Verbose "Left in place, others can change it: $($Item.FullName)"
                    return
                }
            }
            if (-not $isLink) {
                foreach ($child in $Item.GetFileSystemInfos()) { Remove-StagingItem -Item $child -HeldOnly:$HeldOnly }
            }
        }
        if ($Item.Attributes -band [System.IO.FileAttributes]::ReadOnly -and -not $isLink) {
            $Item.Attributes = $Item.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
        }
        # On a link, removes the link alone
        $Item.Delete()
    }
    catch {
        # An installer still running keeps its file, and so the folder
        Write-Verbose "Cannot delete $($Item.FullName): $($_.Exception.Message)"
    }
}

function Remove-ProtectedStagingDirectory {
    <#
    .SYNOPSIS
        Deletes a folder made by New-ProtectedStagingDirectory. Never throws.
    .PARAMETER Path
        The folder. Nothing happens when it is empty, absent or named otherwise.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Path)

    try {
        if (-not $Path -or [System.IO.Path]::GetFileName($Path) -cnotmatch $script:StagingNamePattern) { return }
        $folder = [System.IO.DirectoryInfo]::new($Path)
        # Below the staging root the deletion runs with administrator rights
        $held = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($Path)) -eq $script:StagingRootName
        if ($folder.Exists) { Remove-StagingItem -Item $folder -HeldOnly:$held }
    }
    catch {
        Write-Verbose "Cannot delete ${Path}: $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Get-DirectoryTrustViolation, Find-ReparsePointInPath, Get-ProgramDataDirectory,
    Get-ProgramFilesDirectory, New-ProtectedDirectory, New-ProtectedStagingDirectory, Remove-ProtectedStagingDirectory
