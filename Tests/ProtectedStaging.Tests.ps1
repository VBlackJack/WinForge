<#
.SYNOPSIS
    Pester tests for the folder an installer is prepared in before it is run.

.DESCRIPTION
    DirectoryTrust creates that folder; the installation, prerequisite and update modules use
    it and remove it. Nothing is installed or downloaded. Only the tests skipped without
    elevation create a folder in Program Files.

.NOTES
    Author: Julien Bombled
    Requires: Pester v5+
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

BeforeDiscovery {
    $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    $script:Engine = (Get-Process -Id $PID).Path
    Import-Module (Join-Path $script:Root 'Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Core\DirectoryConstants.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Core\DirectoryTrust.psm1') -ErrorAction Stop

    function script:New-StagingStandIn {
        <# A folder of the expected name, below the test drive #>
        $path = Join-Path $TestDrive "WinForge_$([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($path)
        $script:Staging = $path
        return $path
    }

    function script:Invoke-InCleanProcess {
        param([string]$Scenario)

        $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).ps1"
        Set-Content -LiteralPath $path -Value "`$ErrorActionPreference = 'Stop'`n`$env:LOCALAPPDATA = '$TestDrive'`n$Scenario" -Encoding UTF8
        $output = & $script:Engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $path 2>&1
        return ($output | Out-String).Trim()
    }
}

Describe 'The descriptor of a protected folder' {
    It 'cuts inheritance, gives the folder to Administrators and lets others only read and run' {
        InModuleScope DirectoryTrust {
            $security = New-ProtectedDirectorySecurity -ReadAndExecuteSid 'S-1-5-32-545', 'S-1-3-4'
            $type = [System.Security.Principal.SecurityIdentifier]

            $security.AreAccessRulesProtected | Should -BeTrue
            $security.GetOwner($type).Value | Should -Be 'S-1-5-32-544'
            $rules = @($security.GetAccessRules($true, $true, $type) | ForEach-Object {
                    "$($_.IdentityReference.Value) $($_.AccessControlType) $([int]$_.FileSystemRights) $($_.InheritanceFlags) $($_.PropagationFlags)"
                } | Sort-Object)
            $full = [int][System.Security.AccessControl.FileSystemRights]::FullControl
            $read = 0x1200A9
            $rules | Should -Be @(@(
                    "S-1-3-4 Allow $read ContainerInherit, ObjectInherit None"
                    "S-1-5-18 Allow $full ContainerInherit, ObjectInherit None"
                    "S-1-5-32-544 Allow $full ContainerInherit, ObjectInherit None"
                    "S-1-5-32-545 Allow $read ContainerInherit, ObjectInherit None"
                ) | Sort-Object)
        }
    }
}

# Needs an administrator: the folder is created in Program Files, owned by Administrators
Describe 'The staging folder of an elevated session' -Skip:(-not $script:IsAdmin) {
    BeforeAll {
        $script:Created = New-ProtectedStagingDirectory -FallbackRoot $TestDrive
        $script:Child = Join-Path $script:Created 'installer.bin'
        'payload' | Set-Content -LiteralPath $script:Child
    }

    AfterAll {
        Remove-ProtectedStagingDirectory -Path $script:Created
    }

    It 'is a new folder of the staging root with exactly the four entries' {
        Split-Path $script:Created -Parent | Should -Be (Join-Path (Get-ProgramFilesDirectory) 'WinForge-staging')
        Split-Path $script:Created -Leaf | Should -Match '\AWinForge-staging-[0-9a-f]{32}\z'
        $type = [System.Security.Principal.SecurityIdentifier]
        $security = Get-Acl -LiteralPath $script:Created
        $security.AreAccessRulesProtected | Should -BeTrue
        $security.GetOwner($type).Value | Should -Be 'S-1-5-32-544'
        @($security.GetAccessRules($true, $true, $type) | ForEach-Object { $_.IdentityReference.Value } | Sort-Object) |
            Should -Be @('S-1-3-4', 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-32-545')
    }

    It 'gives a file created in it the OWNER RIGHTS entry, limited to reading' {
        $type = [System.Security.Principal.SecurityIdentifier]
        $rule = @((Get-Acl -LiteralPath $script:Child).GetAccessRules($true, $true, $type) |
                Where-Object { $_.IdentityReference.Value -eq 'S-1-3-4' })

        $rule.Count | Should -Be 1
        $rule[0].IsInherited | Should -BeTrue
        [int]$rule[0].FileSystemRights | Should -Be 0x1200A9
    }

    It 'lets nobody but Administrators and SYSTEM change the folder or its files' {
        foreach ($path in $script:Created, $script:Child) {
            $bytes = (Get-Acl -LiteralPath $path).GetSecurityDescriptorBinaryForm()
            $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
            $others = @($descriptor.DiscretionaryAcl | Where-Object {
                    @('S-1-5-18', 'S-1-5-32-544') -notcontains $_.SecurityIdentifier.Value -and ($_.AccessMask -band 0x520D0156)
                })
            $others.Count | Should -Be 0 -Because $path
        }
    }
}

Describe 'New-ProtectedStagingDirectory without elevation' {
    It 'creates a new folder below the fallback root' {
        Mock Test-ElevatedSession { $false } -ModuleName DirectoryTrust

        $first = New-ProtectedStagingDirectory -FallbackRoot $TestDrive
        $second = New-ProtectedStagingDirectory -FallbackRoot $TestDrive

        $first | Should -Exist
        $first | Should -Not -Be $second
        Split-Path $first -Parent | Should -Be ([string]$TestDrive)
        Split-Path $first -Leaf | Should -Match '\AWinForge_[0-9a-f]{32}\z'
    }
}

Describe 'New-ProtectedStagingDirectory when elevated, parents and result judged' {
    BeforeAll {
        $script:Trusted = 'O:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
    }

    BeforeEach {
        # A stand-in for Program Files; every access list is the one the test gives
        $script:ProgramFiles = Join-Path $TestDrive "pf $([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($script:ProgramFiles)
        $script:Fallback = Join-Path $TestDrive "fallback $([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($script:Fallback)
        $script:Lists = @{}
        Mock Test-ElevatedSession { $true } -ModuleName DirectoryTrust
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName DirectoryTrust
        Mock Get-Acl {
            $asked = [string]$LiteralPath
            $sddl = if ($script:Lists.ContainsKey($asked)) { $script:Lists[$asked] }
                elseif ((Split-Path $asked -Leaf) -like 'WinForge-staging-*') { $script:Lists['staging'] }
            if (-not $sddl) { $sddl = $script:Trusted }
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm($sddl)
            $security
        } -ModuleName DirectoryTrust
        Mock New-ProtectedDirectory { $null = [System.IO.Directory]::CreateDirectory($Path) } -ModuleName DirectoryTrust
    }

    It 'creates the folder with Users and OWNER RIGHTS reading, where parents only let others add files' {
        $script:Lists[$script:ProgramFiles] = 'O:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;CI;0x100116;;;BU)(A;OICIIO;FA;;;CO)'

        $path = New-ProtectedStagingDirectory -FallbackRoot $script:Fallback

        Split-Path $path -Parent | Should -Be (Join-Path $script:ProgramFiles 'WinForge-staging')
        Split-Path $path -Leaf | Should -Match '\AWinForge-staging-[0-9a-f]{32}\z'
        Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 1 -Exactly -ParameterFilter {
            ($ReadAndExecuteSid -join ',') -eq 'S-1-5-32-545,S-1-3-4'
        }
    }

    It 'refuses <Name> and never falls back' -ForEach @(
        @{ Name = 'Program Files that users can rename'; Where = 'self'; Sddl = 'O:SYD:(A;;FA;;;BA)(A;;SD;;;BU)' }
        @{ Name = 'Program Files owned by a user'; Where = 'self'; Sddl = 'O:S-1-5-21-1-2-3-1001D:(A;;FA;;;BA)' }
        @{ Name = 'Program Files owned by the own account of an administrator'; Where = 'self'; Sddl = 'O:S-1-5-21-1-2-3-500D:(A;;FA;;;BA)' }
        @{ Name = 'a parent where users delete children'; Where = 'parent'; Sddl = 'O:SYD:(A;;FA;;;BA)(A;;DT;;;BU)' }
        @{ Name = 'a drive root where users change permissions'; Where = 'root'; Sddl = 'O:SYD:(A;;FA;;;BA)(A;;WD;;;AU)' }
    ) {
        $key = switch ($Where) {
            'self' { $script:ProgramFiles }
            'parent' { Split-Path $script:ProgramFiles -Parent }
            'root' { [System.IO.Path]::GetPathRoot($script:ProgramFiles) }
        }
        $script:Lists[$key] = $Sddl
        # Such an account is not enough: its programs without elevation own the folder too
        Mock Get-AdministratorSid { 'S-1-5-21-1-2-3-500' } -ModuleName DirectoryTrust

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
            Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) -ExpectedMessage '*nothing is run*'

        Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 0 -Exactly
        @(Get-ChildItem -LiteralPath $script:Fallback).Count | Should -Be 0
    }

    It 'accepts the DELETE right on a drive root' {
        $script:Lists[[System.IO.Path]::GetPathRoot($script:ProgramFiles)] = 'O:SYD:(A;;FA;;;BA)(A;;SD;;;BU)'

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } | Should -Not -Throw
    }

    It 'refuses a Program Files reached through a junction' {
        $link = Join-Path $TestDrive "link $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Junction -Path $link -Target $script:ProgramFiles
        $script:ProgramFiles = $link
        try {
            { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
                Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) -ExpectedMessage '*link or junction*'
            Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 0 -Exactly
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'refuses a staging root <Name>' -ForEach @(
        @{ Name = 'that a user made first'; Sddl = 'O:S-1-5-21-1-2-3-1001D:P(A;OICI;FA;;;BA)' }
        @{ Name = 'where users add folders'; Sddl = 'O:BAD:P(A;OICI;FA;;;BA)(A;;0x4;;;BU)' }
    ) {
        $root = Join-Path $script:ProgramFiles 'WinForge-staging'
        $null = [System.IO.Directory]::CreateDirectory($root)
        $script:Lists[$root] = $Sddl

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
            Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) -ExpectedMessage '*nothing is run*'

        Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 0 -Exactly
        @(Get-ChildItem -LiteralPath $root).Count | Should -Be 0
    }

    It 'removes the folders that interrupted runs left there more than a day ago, and only those' {
        $root = Join-Path $script:ProgramFiles 'WinForge-staging'
        $old = Join-Path $root "WinForge-staging-$('a' * 32)"
        $recent = Join-Path $root "WinForge-staging-$('b' * 32)"
        $other = Join-Path $root 'other'
        foreach ($folder in $old, $recent, $other) { $null = [System.IO.Directory]::CreateDirectory($folder) }
        'x' | Set-Content -LiteralPath (Join-Path $old 'installer.bin')
        foreach ($folder in $old, $other) { [System.IO.Directory]::SetCreationTimeUtc($folder, [datetime]::UtcNow.AddDays(-2)) }

        $path = New-ProtectedStagingDirectory -FallbackRoot $script:Fallback

        $old | Should -Not -Exist
        $recent | Should -Exist
        $other | Should -Exist
        $root | Should -Exist
        $path | Should -Exist
    }

    It 'refuses a folder that exists already' {
        Mock Test-Path { $true } -ModuleName DirectoryTrust -ParameterFilter { $LiteralPath -like '*WinForge-staging-*' }

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
            Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) -ExpectedMessage '*exists already*'

        Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 0 -Exactly -ParameterFilter { $Path -like '*WinForge-staging-*' }
    }

    It 'refuses a result <Name>' -ForEach @(
        @{ Name = 'owned by an account that is not trusted'; Sddl = 'O:S-1-5-21-1-2-3-1001D:P(A;OICI;FA;;;BA)' }
        @{ Name = 'that Users can write to'; Sddl = 'O:BAD:P(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;BU)' }
    ) {
        $script:Lists['staging'] = $Sddl

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
            Should -Throw -ExceptionType ([System.UnauthorizedAccessException])

        @(Get-ChildItem -LiteralPath $script:Fallback).Count | Should -Be 0
    }

    It 'does not accept an administrator as owner of the result' {
        Mock Get-AdministratorSid { 'S-1-5-21-1-2-3-500' } -ModuleName DirectoryTrust
        $script:Lists['staging'] = 'O:S-1-5-21-1-2-3-500D:P(A;OICI;FA;;;BA)'

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } | Should -Throw '*S-1-5-21-1-2-3-500*'
    }

    It 'reports a creation that fails as a refusal' {
        Mock New-ProtectedDirectory { throw 'disk is full' } -ModuleName DirectoryTrust

        { New-ProtectedStagingDirectory -FallbackRoot $script:Fallback } |
            Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) -ExpectedMessage '*disk is full*'
    }
}

Describe 'New-ProtectedStagingDirectory when elevated, on this PC' {
    It 'accepts the real Program Files and its parents' {
        Mock Test-ElevatedSession { $true } -ModuleName DirectoryTrust
        # Stops before anything is created
        Mock New-ProtectedDirectory { throw 'parents accepted' } -ModuleName DirectoryTrust

        { New-ProtectedStagingDirectory -FallbackRoot $TestDrive } | Should -Throw '*parents accepted*'
    }
}

Describe 'Get-ProgramDataDirectory' {
    It 'returns the ProgramData folder of this PC' {
        Get-ProgramDataDirectory | Should -Be ([Environment]::GetFolderPath('CommonApplicationData'))
    }

    It 'does not follow SystemDrive and ProgramData of the process, nor do the folders built on it' {
        $expected = Get-ProgramDataDirectory
        $scenario = @"
`$env:SystemDrive = '$TestDrive'
`$env:ProgramData = '$TestDrive\chosen by the user'
`$env:ALLUSERSPROFILE = '$TestDrive\chosen by the user'
'known=' + [Environment]::GetFolderPath('CommonApplicationData')
Import-Module '$script:Root\Modules\ScheduledDeployment.psm1'
Import-Module '$script:Root\Modules\Prerequisites.psm1'
Import-Module '$script:Root\Core\DirectoryTrust.psm1'
'data=' + (Get-ProgramDataDirectory)
'schedules=' + (& (Get-Module ScheduledDeployment) { `$script:ProfileSnapshotRoot })
'chocolatey=' + (& (Get-Module Prerequisites) { Get-ChocolateyInstallFolder -MachineValue '' })
"@

        $output = script:Invoke-InCleanProcess $scenario

        # The known folder API does follow them: the variables above did reach it
        $output | Should -Not -Match ([regex]::Escape("known=$expected"))
        $output | Should -Match ([regex]::Escape("data=$expected"))
        $output | Should -Match ([regex]::Escape("schedules=$expected\WinForgeProtected\ScheduledProfiles"))
        $output | Should -Match ([regex]::Escape("chocolatey=$expected\chocolatey"))
    }

    It 'replaces SystemDrive with the drive of the Windows folder' {
        Mock Get-MachineRegistryString { '%systemdrive%\Data' } -ModuleName DirectoryTrust

        Get-ProgramDataDirectory | Should -Be ([System.IO.Path]::GetPathRoot([Environment]::SystemDirectory) + 'Data')
    }

    It 'throws on <Value>' -ForEach @(
        @{ Value = '%ALLUSERSPROFILE%' }
        @{ Value = '%SystemDrive%\%Other%' }
        @{ Value = '\\server\share' }
        @{ Value = 'ProgramData' }
        @{ Value = '' }
    ) {
        $script:Raw = $Value
        Mock Get-MachineRegistryString { $script:Raw } -ModuleName DirectoryTrust

        { Get-ProgramDataDirectory } | Should -Throw '*cannot be read from the registry*'
    }
}

Describe 'Get-ProgramFilesDirectory' {
    BeforeAll {
        $script:ExpectedProgramFiles = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey(
            'SOFTWARE\Microsoft\Windows\CurrentVersion').GetValue('ProgramFilesDir')
    }

    It 'returns the 64-bit Program Files folder of this PC' {
        Get-ProgramFilesDirectory | Should -Be $script:ExpectedProgramFiles
        Get-ProgramFilesDirectory | Should -Not -BeLike '*(x86)*'
    }

    It 'does not follow Program Files and its variables changed in a child process' {
        $scenario = @"
foreach (`$name in 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432', 'CommonProgramFiles', 'SystemDrive') {
    [Environment]::SetEnvironmentVariable(`$name, '$TestDrive\chosen by the user')
}
'env=' + `$env:ProgramFiles
Import-Module '$script:Root\Core\DirectoryTrust.psm1'
'files=' + (Get-ProgramFilesDirectory)
"@

        $output = script:Invoke-InCleanProcess $scenario

        $output | Should -Match ([regex]::Escape("env=$TestDrive\chosen by the user"))
        $output | Should -Match ([regex]::Escape("files=$script:ExpectedProgramFiles") + '\r?(\n|$)')
    }

    It 'is the same from a 32-bit process' -Skip:(-not [Environment]::Is64BitOperatingSystem) {
        $engine = Join-Path ([Environment]::GetFolderPath('Windows')) 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
        $scenario = "`$env:LOCALAPPDATA = '$TestDrive'; Import-Module '$script:Root\Core\DirectoryTrust.psm1'; " +
            "'bits=' + [IntPtr]::Size; 'files=' + (Get-ProgramFilesDirectory)"
        $saved = $env:PSModulePath
        try {
            # A child of PowerShell 7 would otherwise load its modules
            $env:PSModulePath = $null
            $output = (& $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $scenario 2>&1 | Out-String)
        }
        finally {
            $env:PSModulePath = $saved
        }

        $output | Should -Match 'bits=4'
        $output | Should -Match ([regex]::Escape("files=$script:ExpectedProgramFiles") + '\r?\n')
    }

    It 'throws on <Value>' -ForEach @(
        @{ Value = '%ProgramFiles%' }
        @{ Value = 'C:\%Other%' }
        @{ Value = '\\server\share' }
        @{ Value = 'Program Files' }
        @{ Value = '' }
    ) {
        $script:Raw = $Value
        Mock Get-MachineRegistryString { $script:Raw } -ModuleName DirectoryTrust

        { Get-ProgramFilesDirectory } | Should -Throw '*cannot be read from the registry*'
    }
}

Describe 'The members of the Administrators group' {
    BeforeEach {
        InModuleScope DirectoryTrust { $script:AdministratorSids = $null }
    }

    AfterAll {
        InModuleScope DirectoryTrust { $script:AdministratorSids = $null }
    }

    It 'are read on this PC, the built-in Administrator among them' {
        $sids = @(InModuleScope DirectoryTrust { Get-AdministratorMemberSid })

        @($sids -match '\AS-1-5-21-\d+-\d+-\d+-500\z').Count | Should -Be 1
        @(InModuleScope DirectoryTrust { Get-AdministratorSid }) | Should -Contain ($sids -match '-500\z')[0]
    }

    It 'keep the others when one has no SID or cannot be read' {
        InModuleScope DirectoryTrust {
            $marshal = [System.Runtime.InteropServices.Marshal]
            $allocated = [System.Collections.Generic.List[IntPtr]]::new()
            function New-NativeBytes([byte[]]$Bytes) {
                $pointer = $marshal::AllocHGlobal($Bytes.Length)
                $marshal::Copy($Bytes, 0, $pointer, $Bytes.Length)
                $allocated.Add($pointer)
                $pointer
            }
            function Get-SidBytes([string]$Sid) {
                $value = [Security.Principal.SecurityIdentifier]::new($Sid)
                $bytes = [byte[]]::new($value.BinaryLength)
                $value.GetBinaryForm($bytes, 0)
                , $bytes
            }
            # No SID, then one of an unknown revision, between two good ones
            $entries = @(
                (New-NativeBytes (Get-SidBytes 'S-1-5-21-1-2-3-500'))
                [IntPtr]::Zero
                (New-NativeBytes ([byte[]](9, 1, 0, 0, 0, 0, 0, 5, 1, 0, 0, 0)))
                (New-NativeBytes (Get-SidBytes 'S-1-12-1-1-2-3-4'))
            )
            $script:FakeBuffer = $marshal::AllocHGlobal([IntPtr]::Size * $entries.Count)
            $allocated.Add($script:FakeBuffer)
            for ($i = 0; $i -lt $entries.Count; $i++) { $marshal::WriteIntPtr($script:FakeBuffer, $i * [IntPtr]::Size, $entries[$i]) }
            Mock Get-AdministratorMemberBuffer { [pscustomobject]@{ Buffer = $script:FakeBuffer; Count = 4 } }
            Mock Clear-AdministratorMemberBuffer {}

            try {
                @(Get-AdministratorMemberSid) | Should -Be @('S-1-5-21-1-2-3-500', 'S-1-12-1-1-2-3-4')
                Should -Invoke Clear-AdministratorMemberBuffer -Times 1 -Exactly
            }
            finally {
                foreach ($pointer in $allocated) { $marshal::FreeHGlobal($pointer) }
            }
        }
    }

    It 'leave only the current account of an elevated session when the group cannot be read' {
        Mock Get-AdministratorMemberBuffer { throw 'access denied' } -ModuleName DirectoryTrust
        Mock Test-ElevatedSession { $true } -ModuleName DirectoryTrust

        @(InModuleScope DirectoryTrust { Get-AdministratorSid }) |
            Should -Be @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    }

    It 'are none when the group cannot be read without elevation' {
        Mock Get-AdministratorMemberBuffer { throw 'access denied' } -ModuleName DirectoryTrust
        Mock Test-ElevatedSession { $false } -ModuleName DirectoryTrust

        @(InModuleScope DirectoryTrust { Get-AdministratorSid }).Count | Should -Be 0
    }
}

Describe 'Remove-ProtectedStagingDirectory' {
    It 'removes a folder named <Prefix> with its content, read-only files included' -ForEach @(
        @{ Prefix = 'WinForge_' }
        @{ Prefix = 'WinForge-staging-' }
    ) {
        $folder = Join-Path $TestDrive "$Prefix$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $folder 'sub\deeper') -Force
        'x' | Set-Content (Join-Path $folder 'sub\deeper\file.txt')
        Set-ItemProperty -LiteralPath (Join-Path $folder 'sub\deeper\file.txt') -Name IsReadOnly -Value $true

        Remove-ProtectedStagingDirectory -Path $folder

        $folder | Should -Not -Exist
    }

    It 'leaves a folder named <Name>' -ForEach @(
        @{ Name = 'other' }
        @{ Name = 'WinForge_1234' }
        @{ Name = 'WinForge-staging-' }
        @{ Name = 'WinForge_0123456789abcdef0123456789abcdef.old' }
    ) {
        $folder = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory -Path $folder -Force

        Remove-ProtectedStagingDirectory -Path $folder

        $folder | Should -Exist
    }

    It 'does not throw on an empty or absent path' {
        { Remove-ProtectedStagingDirectory -Path $null } | Should -Not -Throw
        { Remove-ProtectedStagingDirectory -Path '' } | Should -Not -Throw
        { Remove-ProtectedStagingDirectory -Path (Join-Path $TestDrive "WinForge_$('0' * 32)") } | Should -Not -Throw
    }

    It 'removes links without touching what they lead to' {
        $target = Join-Path $TestDrive "kept $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $target
        'keep' | Set-Content (Join-Path $target 'keep.txt')
        $folder = script:New-StagingStandIn
        $null = New-Item -ItemType Junction -Path (Join-Path $folder 'link') -Target $target
        $rootLink = Join-Path $TestDrive "WinForge_$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Junction -Path $rootLink -Target $target

        Remove-ProtectedStagingDirectory -Path $folder
        Remove-ProtectedStagingDirectory -Path $rootLink

        $folder | Should -Not -Exist
        $rootLink | Should -Not -Exist
        Join-Path $target 'keep.txt' | Should -Exist
    }

    It 'removes what it can when a file is in use, without throwing' {
        $folder = script:New-StagingStandIn
        'x' | Set-Content (Join-Path $folder 'free.txt')
        $locked = Join-Path $folder 'locked.txt'
        $stream = [System.IO.File]::Open($locked, 'CreateNew', 'Write', 'None')
        try {
            { Remove-ProtectedStagingDirectory -Path $folder } | Should -Not -Throw
            $locked | Should -Exist
            Join-Path $folder 'free.txt' | Should -Not -Exist
        }
        finally {
            $stream.Dispose()
        }
    }
}

Describe 'DirectoryTrust as a shared module' {
    BeforeAll {
        $script:Source = Get-Content -LiteralPath (Join-Path $script:Root 'Core\DirectoryTrust.psm1') -Raw -Encoding UTF8
    }

    It 'imports no other module' {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($script:Source, [ref]$null, [ref]$null)
        @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Import-Module' }, $true)).Count |
            Should -Be 0
    }

    It 'words a message in English when the session has no localization' {
        InModuleScope DirectoryTrust {
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Get-LogString' }

            Get-StagingText -Key 'none' -Default '{Path} exists already.' -Parameters @{ Path = 'C:\x' } |
                Should -Be 'C:\x exists already.'
        }
    }

    It 'has each of its texts in <Language>' -ForEach @(@{ Language = 'en' }, @{ Language = 'fr' }) {
        $locale = Get-Content -LiteralPath (Join-Path $script:Root "Config\Locales\$Language.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $keys = @([regex]::Matches($script:Source, "'security\.staging\.(\w+)'") | ForEach-Object { $_.Groups[1].Value })

        $keys.Count | Should -BeGreaterThan 0
        foreach ($key in $keys) { $locale.security.staging.$key | Should -Not -BeNullOrEmpty -Because $key }
    }

    It 'is known to the module loader' {
        Import-Module (Join-Path $script:Root 'Core\ModuleLoader.psm1') -Force
        $known = (Get-ModuleLoadStatus).AvailableCommands

        foreach ($name in (Get-Command -Module DirectoryTrust).Name) { $known | Should -Contain $name }
    }
}

Describe 'Direct download and its staging folder' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
        function script:Invoke-Download {
            param([hashtable]$More = @{})
            @(Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 'SKIP_VALIDATION' @More)[-1]
        }
    }

    BeforeEach {
        $script:Staging = $null
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Write-Host {} -ModuleName InstallationMethods
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock New-ProtectedStagingDirectory { script:New-StagingStandIn } -ModuleName InstallationMethods
        Mock Invoke-FileDownloadWithProgress { [System.IO.File]::WriteAllText($OutputPath, 'payload'); $true } -ModuleName InstallationMethods
        Mock Install-ExePackage { $true } -ModuleName InstallationMethods
    }

    It 'runs the installer from that folder and removes it' {
        script:Invoke-Download | Should -BeTrue

        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            (Split-Path $InstallerPath -Parent) -eq $script:Staging
        }
        $script:Staging | Should -Not -Exist
    }

    It 'removes it when <Case>' -ForEach @(
        @{ Case = 'the installer fails'; Mocked = 'Install-ExePackage'; Body = { $false } }
        @{ Case = 'the installer throws'; Mocked = 'Install-ExePackage'; Body = { throw 'broken' } }
        @{ Case = 'the download fails'; Mocked = 'Invoke-FileDownloadWithProgress'; Body = { $false } }
        @{ Case = 'the download throws'; Mocked = 'Invoke-FileDownloadWithProgress'; Body = { throw 'broken' } }
    ) {
        Mock $Mocked $Body -ModuleName InstallationMethods

        script:Invoke-Download | Should -BeFalse

        $script:Staging | Should -Not -BeNullOrEmpty
        $script:Staging | Should -Not -Exist
    }

    It 'removes it when the signature is refused' {
        Mock Test-InstallerSignature { $false } -ModuleName InstallationMethods

        script:Invoke-Download -More @{ ExpectedPublisher = 'Fixture' } | Should -BeFalse

        $script:Staging | Should -Not -Exist
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0 -Exactly
    }

    It 'downloads and runs nothing when the folder is refused, and says why' {
        Mock New-ProtectedStagingDirectory { throw [System.UnauthorizedAccessException]::new('refused folder') } -ModuleName InstallationMethods

        script:Invoke-Download | Should -BeFalse

        Should -Invoke Invoke-FileDownloadWithProgress -ModuleName InstallationMethods -Times 0 -Exactly
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -eq 'refused folder' }
        (Get-LastInstallOutcome).Reason | Should -Be 'refused folder'
    }
}

Describe 'The curl fallback of a direct download' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    It 'runs the curl of Windows and ignores the .curlrc of the user' {
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Invoke-WebRequest { throw 'dead link' } -ModuleName InstallationMethods
        Mock Start-Process { [pscustomobject]@{ ExitCode = 22 } } -ModuleName InstallationMethods
        Mock Start-BitsTransfer { throw 'no transfer' } -ModuleName InstallationMethods

        $null = Invoke-FileDownloadWithProgress -Url 'https://github.com/fixture/setup.exe' -OutputPath (Join-Path $TestDrive 'setup.exe')

        Should -Invoke Start-Process -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $ArgumentList[0] -ceq '-q' -and $FilePath -eq (Join-Path ([Environment]::SystemDirectory) 'curl.exe')
        }
    }
}

Describe 'Prerequisite installers and their staging folder' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        $script:Staging = $null
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { script:New-StagingStandIn } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = 'SKIP_VALIDATION' }
                    chocolatey  = [pscustomobject]@{ downloadUrl = 'https://example.invalid/choco'; expectedPublisher = 'Fixture' }
                } }
        } -ModuleName Prerequisites
        Mock Invoke-WebRequest { [System.IO.File]::WriteAllText($OutFile, 'payload') } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $true } -ModuleName Prerequisites
    }

    It 'installs PowerShell 7 from that folder and removes it' {
        Install-PowerShell7 -Force | Should -BeTrue

        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains "`"$(Join-Path $script:Staging 'ps.msi')`""
        }
        $script:Staging | Should -Not -Exist
    }

    It 'removes it when <Case>' -ForEach @(
        @{ Case = 'msiexec fails'; Mocked = 'Invoke-ExternalProcess'; Body = { $false } }
        @{ Case = 'the download throws'; Mocked = 'Invoke-WebRequest'; Body = { throw 'no network' } }
    ) {
        Mock $Mocked $Body -ModuleName Prerequisites

        Install-PowerShell7 -Force | Should -BeFalse

        $script:Staging | Should -Not -BeNullOrEmpty
        $script:Staging | Should -Not -Exist
    }

    It 'runs nothing for PowerShell 7 when the folder is refused, and reports an error' {
        Mock New-ProtectedStagingDirectory { throw [System.UnauthorizedAccessException]::new('refused folder') } -ModuleName Prerequisites

        Install-PowerShell7 -Force | Should -BeFalse

        Should -Invoke Invoke-WebRequest -ModuleName Prerequisites -Times 0 -Exactly
        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $Level -eq 'Error' }
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $Level -eq 'Error' -and $Message -like '*refused folder*' }
    }

    It 'reports a checksum mismatch as one error' {
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = '0' * 64 }
                } }
        } -ModuleName Prerequisites

        Install-PowerShell7 -Force | Should -BeFalse

        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $Level -eq 'Error' }
        $script:Staging | Should -Not -Exist
    }

    Context 'Chocolatey' {
        BeforeEach {
            $script:SavedInstall = $env:ChocolateyInstall
            Mock Set-ExecutionPolicy {} -ModuleName Prerequisites
            Mock Get-ChocolateyInstallFolder { Join-Path $TestDrive 'chocolatey' } -ModuleName Prerequisites
            Mock Assert-ChocolateyDirectoryTrusted {} -ModuleName Prerequisites
            Mock Test-InstallerSignature { $false } -ModuleName Prerequisites
            Mock Invoke-WebRequest {
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $zip = [System.IO.Compression.ZipFile]::Open($OutFile, 'Create')
                try { $null = $zip.CreateEntry('tools/chocolateyInstall.ps1') } finally { $zip.Dispose() }
            } -ModuleName Prerequisites
        }

        AfterEach {
            $env:ChocolateyInstall = $script:SavedInstall
        }

        It 'removes the folder when the signature is refused' {
            { Install-Chocolatey -Force } | Should -Throw '*Chocolatey installation failed*'

            $script:Staging | Should -Not -BeNullOrEmpty
            $script:Staging | Should -Not -Exist
        }

        It 'removes the folder when the download throws' {
            Mock Invoke-WebRequest { throw 'no network' } -ModuleName Prerequisites

            { Install-Chocolatey -Force } | Should -Throw '*no network*'

            $script:Staging | Should -Not -Exist
        }

        It 'downloads nothing when the folder is refused, and reports an error' {
            Mock New-ProtectedStagingDirectory { throw [System.UnauthorizedAccessException]::new('refused folder') } -ModuleName Prerequisites

            { Install-Chocolatey -Force } | Should -Throw '*refused folder*'

            Should -Invoke Invoke-WebRequest -ModuleName Prerequisites -Times 0 -Exactly
            Should -Invoke Write-Status -ModuleName Prerequisites -ParameterFilter { $Level -eq 'Error' -and $Message -like '*refused folder*' }
        }
    }
}

Describe 'Updates and their staging folder' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\UpdateManager.psm1') -Force -ErrorAction Stop
        $script:Archive = Join-Path $TestDrive 'update.zip'
        'archive' | Set-Content -LiteralPath $script:Archive
    }

    BeforeEach {
        $script:Staging = $null
        Mock Write-Status {} -ModuleName UpdateManager
        Mock New-ProtectedStagingDirectory { script:New-StagingStandIn } -ModuleName UpdateManager
        Mock Expand-Archive {} -ModuleName UpdateManager
        # Never write over the repository
        Mock Copy-Item {} -ModuleName UpdateManager
    }

    It 'unpacks an update into that folder and removes it' {
        Install-Update -UpdatePath $script:Archive -CreateBackup:$false | Should -BeTrue

        Should -Invoke Expand-Archive -ModuleName UpdateManager -Times 1 -Exactly -ParameterFilter { $DestinationPath -eq $script:Staging }
        $script:Staging | Should -Not -Exist
    }

    It 'removes it when <Command> throws during an update' -ForEach @(@{ Command = 'Expand-Archive' }, @{ Command = 'Copy-Item' }) {
        Mock $Command { throw 'broken' } -ModuleName UpdateManager

        Install-Update -UpdatePath $script:Archive -CreateBackup:$false | Should -BeFalse

        $script:Staging | Should -Not -Exist
    }

    It 'restores from that folder and removes it' {
        Restore-PreviousVersion -BackupPath $script:Archive

        Should -Invoke Expand-Archive -ModuleName UpdateManager -Times 1 -Exactly -ParameterFilter { $DestinationPath -eq $script:Staging }
        $script:Staging | Should -Not -Exist
    }

    It 'removes it when a restore throws' {
        Mock Copy-Item { throw 'broken' } -ModuleName UpdateManager

        { Restore-PreviousVersion -BackupPath $script:Archive } | Should -Throw '*broken*'

        $script:Staging | Should -Not -Exist
    }

    It 'unpacks and copies nothing when the folder is refused, and reports an error' {
        Mock New-ProtectedStagingDirectory { throw [System.UnauthorizedAccessException]::new('refused folder') } -ModuleName UpdateManager

        Install-Update -UpdatePath $script:Archive -CreateBackup:$false | Should -BeFalse
        { Restore-PreviousVersion -BackupPath $script:Archive } | Should -Throw '*refused folder*'

        Should -Invoke Expand-Archive -ModuleName UpdateManager -Times 0 -Exactly
        Should -Invoke Copy-Item -ModuleName UpdateManager -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName UpdateManager -Times 2 -Exactly -ParameterFilter { $Level -eq 'Error' -and $Message -like '*refused folder*' }
    }
}

Describe 'The temporary folder of a directly downloaded installer' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Write-Host {} -ModuleName InstallationMethods
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock Invoke-FileDownloadWithProgress { [System.IO.File]::WriteAllText($OutputPath, 'payload'); $true } -ModuleName InstallationMethods
        $script:Seen = $null
        Mock Install-ExePackage {
            $script:Seen = InModuleScope InstallationMethods { $script:InstallerTemporaryFolder }
            $script:SeenExisted = [bool]$script:Seen -and (Test-Path -LiteralPath $script:Seen)
            $true
        } -ModuleName InstallationMethods
    }

    It 'is inside the protected folder of an elevated session, and only for that installation' {
        $script:Staging = Join-Path $TestDrive "WinForge-staging-$([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($script:Staging)
        Mock New-ProtectedStagingDirectory { $script:Staging } -ModuleName InstallationMethods

        $null = Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 'SKIP_VALIDATION'

        $script:Seen | Should -Be (Join-Path $script:Staging 'temp')
        $script:SeenExisted | Should -BeTrue
        InModuleScope InstallationMethods { $script:InstallerTemporaryFolder } | Should -BeNullOrEmpty
        $script:Staging | Should -Not -Exist
    }

    It 'stays the one of the user without elevation' {
        Mock New-ProtectedStagingDirectory { script:New-StagingStandIn } -ModuleName InstallationMethods

        $null = Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 'SKIP_VALIDATION'

        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 1 -Exactly
        $script:Seen | Should -BeNullOrEmpty
    }

    It 'is given to the started process alone' {
        $temporary = Join-Path $TestDrive "temp $([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($temporary)
        $before = $env:TEMP, $env:TMP

        $result = InModuleScope InstallationMethods -Parameters @{ Temporary = $temporary } {
            param($Temporary)
            $script:InstallerTemporaryFolder = $Temporary
            try {
                Start-ProcessWithTimeout -FilePath (Join-Path ([Environment]::SystemDirectory) 'cmd.exe') `
                    -ArgumentList '/d', '/c', 'echo %TEMP%;%TMP%> "%TEMP%\seen.txt"' -NoNewWindow -PassThru -TimeoutSeconds 60
            }
            finally { $script:InstallerTemporaryFolder = $null }
        }

        $result.ExitCode | Should -Be 0
        (Get-Content -LiteralPath (Join-Path $temporary 'seen.txt')).Trim() | Should -Be "$temporary;$temporary"
        $env:TEMP, $env:TMP | Should -Be $before
    }
}

Describe 'Windows Installer is run from System32' {
    It 'whatever PATH holds, in <Module>' -ForEach @(
        @{ Module = 'InstallationMethods'; Command = { Start-ProcessWithTimeout -FilePath 'msiexec.exe' -ArgumentList '/?' -NoNewWindow -PassThru } }
        @{ Module = 'Prerequisites'; Command = { Invoke-ExternalProcess -FilePath 'msiexec.exe' -ArgumentList '/?' } }
    ) {
        Import-Module (Join-Path $script:Root "Modules\$Module.psm1") -Force -ErrorAction Stop
        Mock Start-Process {
            $process = [pscustomobject]@{ ExitCode = 0; Id = 1; HasExited = $true }
            $process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { $true }
            $process | Add-Member -MemberType ScriptMethod -Name Refresh -Value {} -PassThru
        } -ModuleName $Module

        $null = InModuleScope $Module -Parameters @{ Command = $Command } { param($Command) & ([scriptblock]::Create($Command.ToString())) }

        Should -Invoke Start-Process -ModuleName $Module -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq (Join-Path ([Environment]::SystemDirectory) 'msiexec.exe')
        }
    }
}

Describe 'Folders a user variable must not move' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $id = [guid]::NewGuid().ToString('N')
        $script:Real = Join-Path $TestDrive "real $id"
        $script:Chosen = Join-Path $TestDrive "chosen $id"
        foreach ($root in $script:Real, $script:Chosen) {
            $null = New-Item -ItemType Directory -Path (Join-Path $root 'PowerShell\7') -Force
            'x' | Set-Content -LiteralPath (Join-Path $root 'PowerShell\7\pwsh.exe')
        }
        $env:ProgramFiles = $script:Chosen
    }

    AfterEach {
        $env:ProgramFiles = $script:SavedProgramFiles
    }

    It 'takes the machine value of <Name>' -ForEach @(
        @{ Name = 'ProgramFiles' }
        @{ Name = 'ProgramFiles(x86)' }
        @{ Name = 'CommonProgramFiles' }
        @{ Name = 'PSModulePath' }
    ) {
        InModuleScope Prerequisites -Parameters @{ Name = $Name } {
            param($Name)
            Select-EnvironmentValue -Name $Name -MachineValue 'C:\machine' -UserValue 'C:\user' | Should -Be 'C:\machine'
            Select-EnvironmentValue -Name $Name -MachineValue '' -UserValue 'C:\user' | Should -BeNullOrEmpty
        }
    }

    It 'looks for PowerShell 7 in the Program Files of the registry' {
        Mock Get-ProgramFilesDirectory { $script:Real } -ModuleName Prerequisites

        InModuleScope Prerequisites { Get-PowerShell7ExecutablePath } | Should -Be (Join-Path $script:Real 'PowerShell\7\pwsh.exe')
    }

    It 'deploys a portable archive <Case> there' -ForEach @(
        @{ Case = 'detected'; DetectionPath = '%programfiles%\Tool\tool.exe'; Folder = 'Tool' }
        @{ Case = 'without detection path'; DetectionPath = ''; Folder = 'portable' }
    ) {
        Mock Get-ProgramFilesDirectory { $script:Real } -ModuleName InstallationMethods
        Mock Write-Status {} -ModuleName InstallationMethods
        $work = Join-Path $TestDrive "zip $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $work 'content') -Force
        'x' | Set-Content -LiteralPath (Join-Path $work 'content\tool.exe')
        $archive = Join-Path $work 'portable.zip'
        Compress-Archive -Path (Join-Path $work 'content\*') -DestinationPath $archive

        @(Install-ZipPackage -InstallerPath $archive -TempDir $work -DetectionPath $DetectionPath)[-1] | Should -BeTrue

        Join-Path $script:Real "$Folder\tool.exe" | Should -Exist
        Join-Path $script:Chosen $Folder | Should -Not -Exist
    }
}

Describe 'The permanent staging root, judged like Program Files' {
    BeforeAll {
        $script:TrustedInstaller = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
        # The entries an ordinary subfolder of Program Files inherits
        $script:Inherited = "D:AI(A;ID;FA;;;$script:TrustedInstaller)(A;CIIOID;GA;;;$script:TrustedInstaller)(A;ID;FA;;;SY)(A;OICIIOID;GA;;;SY)" +
            '(A;ID;FA;;;BA)(A;OICIIOID;GA;;;BA)(A;ID;0x1200a9;;;BU)(A;OICIIOID;GXGR;;;BU)(A;OICIIOID;GA;;;CO)' +
            '(A;ID;0x1200a9;;;AC)(A;OICIIOID;GXGR;;;AC)(A;ID;0x1200a9;;;S-1-15-2-2)(A;OICIIOID;GXGR;;;S-1-15-2-2)'
    }

    BeforeEach {
        $script:ProgramFiles = Join-Path $TestDrive "pf $([guid]::NewGuid().ToString('N'))"
        $script:StagingRoot = Join-Path $script:ProgramFiles 'WinForge-staging'
        $null = [System.IO.Directory]::CreateDirectory($script:StagingRoot)
        Mock Test-ElevatedSession { $true } -ModuleName DirectoryTrust
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName DirectoryTrust
        Mock Get-Acl {
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm($(if ([string]$LiteralPath -eq $script:StagingRoot) { $script:RootSddl }
                    else { 'O:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)' }))
            $security
        } -ModuleName DirectoryTrust
        Mock New-ProtectedDirectory { $null = [System.IO.Directory]::CreateDirectory($Path) } -ModuleName DirectoryTrust
    }

    It 'accepts a root owned by <Name> with inherited entries' -ForEach @(
        @{ Name = 'Administrators'; Owner = 'BA' }
        @{ Name = 'TrustedInstaller'; Owner = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' }
    ) {
        $script:RootSddl = "O:$Owner$script:Inherited"

        New-ProtectedStagingDirectory -FallbackRoot $TestDrive | Should -Exist
    }

    It 'still refuses a root where Users can add folders' {
        $script:RootSddl = "O:BA$script:Inherited(A;CI;0x4;;;BU)"

        { New-ProtectedStagingDirectory -FallbackRoot $TestDrive } | Should -Throw '*S-1-5-32-545*'
    }
}

Describe 'The temporary folder an installer can leave a program in' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Write-Host {} -ModuleName InstallationMethods
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock Invoke-FileDownloadWithProgress { [System.IO.File]::WriteAllText($OutputPath, 'payload'); $true } -ModuleName InstallationMethods
        $script:Made = [System.Collections.Generic.List[string]]::new()
        Mock New-ProtectedStagingDirectory {
            $path = Join-Path $TestDrive "WinForge-staging-$([guid]::NewGuid().ToString('N'))"
            $null = [System.IO.Directory]::CreateDirectory($path)
            $script:Made.Add($path)
            $path
        } -ModuleName InstallationMethods
        $script:Seen = $null
        # What a program left running would keep using
        $script:Installer = {
            $script:Seen = InModuleScope InstallationMethods { $script:InstallerTemporaryFolder }
            [System.IO.File]::WriteAllText((Join-Path $script:Seen 'unpacked.bin'), 'x')
            $true
        }
        Mock Install-ExePackage $script:Installer -ModuleName InstallationMethods
        Mock Install-ZipPackage $script:Installer -ModuleName InstallationMethods
        Mock Install-MsiPackage $script:Installer -ModuleName InstallationMethods
    }

    It 'outlives a <Type> installation, apart from the download, under a name the cleanup removes' -ForEach @(
        @{ Type = 'exe' }
        @{ Type = 'zip' }
    ) {
        Install-ViaDirectDownload -Url "https://github.com/fixture/setup.$Type" -ExpectedSHA256 'SKIP_VALIDATION' | Should -Contain $true

        $script:Made.Count | Should -Be 2
        Should -Invoke New-ProtectedStagingDirectory -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $Private }
        InModuleScope InstallationMethods { $script:InstallerTemporaryFolder } | Should -BeNullOrEmpty
        $script:Made[0] | Should -Not -Exist
        $script:Seen | Should -Be (Join-Path $script:Made[1] 'temp')
        Join-Path $script:Seen 'unpacked.bin' | Should -Exist

        Remove-ProtectedStagingDirectory -Path $script:Made[1]
        $script:Made[1] | Should -Not -Exist
    }

    It 'is removed with the download after an msi installation' {
        Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.msi' -ExpectedSHA256 'SKIP_VALIDATION' | Should -Contain $true

        $script:Made.Count | Should -Be 1
        $script:Seen | Should -Be (Join-Path $script:Made[0] 'temp')
        $script:Made[0] | Should -Not -Exist
    }

    It 'runs nothing when that folder is refused, and says why' {
        Mock New-ProtectedStagingDirectory {
            if ($script:Made.Count) { throw [System.UnauthorizedAccessException]::new('refused folder') }
            $path = Join-Path $TestDrive "WinForge-staging-$([guid]::NewGuid().ToString('N'))"
            $null = [System.IO.Directory]::CreateDirectory($path)
            $script:Made.Add($path)
            $path
        } -ModuleName InstallationMethods

        Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 'SKIP_VALIDATION' | Should -Contain $false

        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0 -Exactly
        (Get-LastInstallOutcome).Reason | Should -Be 'refused folder'
        $script:Made[0] | Should -Not -Exist
    }
}

Describe 'What the kept temporary folder and the cleanup let others do' {
    BeforeAll {
        $script:Held = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)'
    }

    BeforeEach {
        $script:ProgramFiles = Join-Path $TestDrive "pf $([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory($script:ProgramFiles)
        $script:Lists = @{}
        Mock Test-ElevatedSession { $true } -ModuleName DirectoryTrust
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName DirectoryTrust
        Mock Get-Acl {
            $sddl = $script:Lists[(Split-Path ([string]$LiteralPath) -Leaf)]
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm($(if ($sddl) { $sddl } else { $script:Held }))
            $security
        } -ModuleName DirectoryTrust
        Mock New-ProtectedDirectory { $null = [System.IO.Directory]::CreateDirectory($Path) } -ModuleName DirectoryTrust
    }

    It 'lets only the account of the session read a private folder' {
        $null = New-ProtectedStagingDirectory -FallbackRoot $TestDrive -Private

        $account = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        Should -Invoke New-ProtectedDirectory -ModuleName DirectoryTrust -Times 1 -Exactly -ParameterFilter {
            $Path -like '*WinForge-staging-*' -and ($ReadAndExecuteSid -join ',') -eq "$account,S-1-3-4"
        }
    }

    It 'does not enter <Name> below the staging root, and removes the rest' -ForEach @(
        @{ Name = 'a folder Users can write in'; Sddl = 'O:BAD:(A;;FA;;;BA)(A;;0x1301bf;;;BU)' }
        @{ Name = 'a folder owned by a user who can rewrite its list'; Sddl = 'O:S-1-5-21-1-2-3-1001D:(A;;FA;;;BA)' }
    ) {
        $folder = Join-Path $script:ProgramFiles "WinForge-staging\WinForge-staging-$([guid]::NewGuid().ToString('N'))"
        foreach ($name in 'open', 'closed') {
            $null = [System.IO.Directory]::CreateDirectory((Join-Path $folder $name))
            [System.IO.File]::WriteAllText((Join-Path $folder "$name\file.bin"), 'x')
        }
        $script:Lists['open'] = $Sddl

        Remove-ProtectedStagingDirectory -Path $folder

        Join-Path $folder 'open\file.bin' | Should -Exist
        Join-Path $folder 'closed' | Should -Not -Exist
    }

    It 'enters a folder whose owner OWNER RIGHTS limits to reading' {
        $folder = Join-Path $script:ProgramFiles "WinForge-staging\WinForge-staging-$([guid]::NewGuid().ToString('N'))"
        $null = [System.IO.Directory]::CreateDirectory((Join-Path $folder 'owned'))
        [System.IO.File]::WriteAllText((Join-Path $folder 'owned\file.bin'), 'x')
        $script:Lists['owned'] = 'O:S-1-5-21-1-2-3-1001D:(A;;FA;;;BA)(A;;0x1200a9;;;OW)'

        Remove-ProtectedStagingDirectory -Path $folder

        $folder | Should -Not -Exist
    }
}
