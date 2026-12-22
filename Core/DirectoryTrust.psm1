<#
.SYNOPSIS
    WinForge - Trust decision on folders whose content runs with elevated rights

.DESCRIPTION
    Tells who owns or can change a folder, and whether a path goes through a link.
    Callers read the access list and word their own messages.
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
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        if (([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            $sids.Add($identity.User.Value)
        }
        try {
            foreach ($member in Get-LocalGroupMember -SID $script:AdministratorsGroupSid -ErrorAction Stop) { $sids.Add($member.SID.Value) }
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

Export-ModuleMember -Function Get-DirectoryTrustViolation, Find-ReparsePointInPath
