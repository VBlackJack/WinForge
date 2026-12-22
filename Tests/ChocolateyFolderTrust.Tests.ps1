<#
.SYNOPSIS
    Pester tests for the trust check on the Chocolatey install folder

.DESCRIPTION
    Real folders and access lists under TestDrive. The current user stands for a trusted
    account where a test needs a folder that passes, so no administrator is required.
    Nothing is installed or downloaded.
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

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\Core\Core.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
    Initialize-Localization -Locale 'en'
    Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    # The instance Prerequisites uses, made visible to the tests
    Import-Module (Join-Path $PSScriptRoot '..\Core\ChocolateyTrust.psm1')

    $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # SYSTEM, Administrators, TrustedInstaller
    $script:Defaults = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')

    # Accounts this machine already grants on the folders above TestDrive (sandbox accounts, for
    # example). The current user and the groups the tests add are never among them.
    $script:Ambient = @()
    $folder = (Get-Item -LiteralPath $TestDrive).FullName
    while ($folder) {
        $bytes = (Get-Acl -LiteralPath $folder).GetSecurityDescriptorBinaryForm()
        $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
        $script:Ambient += @(& (Get-Module ChocolateyTrust) {
            param($Descriptor, $Trusted) Get-DirectoryTrustViolation -Descriptor $Descriptor -TrustedSid $Trusted
        } $descriptor $script:Defaults)
        $folder = Split-Path $folder -Parent
    }
    $script:Ambient = @($script:Ambient | Where-Object { @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545', $script:Me) -notcontains $_ } | Select-Object -Unique)

    # Tests add accounts to the trusted ones and elevated runs rewrite ChocolateyInstall:
    # both outlive the reimport of Prerequisites
    $script:SavedTrustedSids = InModuleScope ChocolateyTrust { $script:ChocolateyTrustedSids }
    $script:SavedChocolateyInstall = $env:ChocolateyInstall
    function script:Restore-ChocolateyState {
        InModuleScope ChocolateyTrust -Parameters @{ Saved = $script:SavedTrustedSids } {
            param($Saved)
            $script:ChocolateyTrustedSids = $Saved
        }
        $env:ChocolateyInstall = $script:SavedChocolateyInstall
    }

    # Owned by the current user, with a protected list: that user, SYSTEM and Administrators,
    # then what the test adds
    function script:New-TestFolder {
        param([string]$Name, [string[]]$Grant = @(), [string]$Path)
        if (-not $Path) { $Path = Join-Path $TestDrive "$Name $([guid]::NewGuid().ToString('N'))" }
        $null = New-Item -ItemType Directory -Path $Path -Force
        # An elevated session creates folders owned by Administrators
        $null = & icacls.exe $Path /setowner "*$($script:Me)"
        $owner = (Get-Acl -LiteralPath $Path).GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        if ($owner -ne $script:Me) { throw "Test setup: $Path is owned by $owner, not by the current user" }
        $rules = @("*$($script:Me):(OI)(CI)F", '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F') + $Grant
        $null = & icacls.exe $Path /inheritance:r /grant:r $rules
        if ($LASTEXITCODE -ne 0) { throw "icacls failed on $Path" }
        return $Path
    }

    function script:Invoke-Check {
        param([string]$Path, [switch]$TrustMe, [string]$MachineValue)
        $trusted = @($script:Defaults) + $script:Ambient
        if ($TrustMe) { $trusted += $script:Me }
        $arguments = @{ Path = $Path; TrustedSid = $trusted }
        # Not given: the check reads the machine scope itself
        if ($PSBoundParameters.ContainsKey('MachineValue')) { $arguments.MachineValue = $MachineValue }
        InModuleScope Prerequisites -Parameters @{ Arguments = $arguments } {
            param($Arguments)
            Assert-ChocolateyDirectoryTrusted @Arguments
        }
    }
}

Describe 'Chocolatey install folder trust' {
    BeforeEach {
        # The current user stands for a standard account unless a test says otherwise
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
    }

    It 'accepts a folder only trusted accounts can change' {
        $folder = script:New-TestFolder -Name 'proper' -Grant '*S-1-5-32-545:(OI)(CI)RX'

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Not -Throw
    }

    It 'accepts a folder that does not exist yet' {
        $parent = script:New-TestFolder -Name 'empty parent'

        { script:Invoke-Check -Path (Join-Path $parent 'chocolatey') -TrustMe } | Should -Not -Throw
    }

    # Needs an administrator: the folder is created with Administrators as owner
    It 'creates a missing folder already protected' -Skip:(-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $folder = Join-Path (script:New-TestFolder -Name 'creation') 'chocolatey'

        InModuleScope Prerequisites -Parameters @{ Path = $folder } { param($Path) New-ChocolateyDirectory -Path $Path }

        (Get-Acl -LiteralPath $folder).AreAccessRulesProtected | Should -BeTrue
        { script:Invoke-Check -Path $folder -TrustMe } | Should -Not -Throw
    }

    It 'refuses a folder a standard user owns, and names that user' {
        $folder = script:New-TestFolder -Name 'owned'
        # Ownership alone: the access list gives that user no right to change anything
        $null = & icacls.exe $folder /grant:r "*$($script:Me):(OI)(CI)RX"
        $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $before = (Get-Acl -LiteralPath $folder).Sddl

        { script:Invoke-Check -Path $folder } | Should -Throw "*$folder can be changed by $account*administrator*"

        (Get-Acl -LiteralPath $folder).Sddl | Should -Be $before
    }

    It 'refuses a folder that <Name> can write to' -ForEach @(
        @{ Name = 'Users'; Sid = 'S-1-5-32-545' }
        @{ Name = 'Authenticated Users'; Sid = 'S-1-5-11' }
        @{ Name = 'Everyone'; Sid = 'S-1-1-0' }
    ) {
        $folder = script:New-TestFolder -Name 'writable' -Grant "*$($Sid):(OI)(CI)M"
        $account = [System.Security.Principal.SecurityIdentifier]::new($Sid).Translate([System.Security.Principal.NTAccount]).Value

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$folder can be changed by $account*"
    }

    It 'refuses a right inherited from the parent' {
        $parent = script:New-TestFolder -Name 'inherit' -Grant '*S-1-5-32-545:(CI)(AD,WD)'
        $folder = Join-Path $parent 'chocolatey'
        $null = New-Item -ItemType Directory -Path $folder

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$folder can be changed by*"
    }

    It 'refuses a protected folder that others can move out of its parent' {
        $parent = script:New-TestFolder -Name 'renamable' -Grant '*S-1-5-32-545:(OI)(CI)M'
        $folder = script:New-TestFolder -Path (Join-Path $parent 'chocolatey')

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$parent, above it, can be changed by*Do not delete or move*"
    }

    It 'refuses a missing folder below a parent others control' {
        $parent = script:New-TestFolder -Name 'controlled' -Grant '*S-1-5-32-545:(OI)(CI)F'

        { script:Invoke-Check -Path (Join-Path $parent 'chocolatey') -TrustMe } | Should -Throw "*$parent, above it, can be changed by*"
    }

    It 'refuses a junction' {
        $target = script:New-TestFolder -Name 'target'
        $link = Join-Path $TestDrive "link $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Junction -Path $link -Target $target
        try {
            { script:Invoke-Check -Path $link -TrustMe } | Should -Throw '*link or junction*'
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'accepts a parent where users may create folders, as in ProgramData by default' {
        $parent = script:New-TestFolder -Name 'programdata' -Grant '*S-1-5-32-545:(CI)(WD,AD,WEA,WA)'
        $folder = script:New-TestFolder -Path (Join-Path $parent 'chocolatey')

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Not -Throw
    }

    It 'refuses a missing folder when it has to exist' {
        $folder = Join-Path (script:New-TestFolder -Name 'vanished') 'chocolatey'

        {
            InModuleScope Prerequisites -Parameters @{ Path = $folder; Trusted = @($script:Defaults) + $script:Ambient + $script:Me } {
                param($Path, $Trusted)
                Assert-ChocolateyDirectoryTrusted -Path $Path -TrustedSid $Trusted -MustExist
            }
        } | Should -Throw '*does not exist*'
    }

    It 'refuses content that others can change, and names it' {
        $folder = script:New-TestFolder -Name 'restricted'
        $bin = script:New-TestFolder -Path (Join-Path $folder 'bin') -Grant '*S-1-5-32-545:(OI)(CI)M'

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$bin can be changed by*"
    }

    It 'does not judge the content of the folder an administrator installed to (<Name>)' -ForEach @(
        @{ Name = 'as written'; Format = { param($Path) $Path } }
        @{ Name = 'other case, trailing separator'; Format = { param($Path) $Path.ToUpperInvariant() + '\' } }
    ) {
        $folder = script:New-TestFolder -Name 'installed'
        'program' | Set-Content (Join-Path $folder 'choco.exe')
        $null = script:New-TestFolder -Path (Join-Path $folder 'lib') -Grant '*S-1-5-32-545:(OI)(CI)M'

        { script:Invoke-Check -Path $folder -TrustMe -MachineValue (& $Format $folder) } | Should -Not -Throw
    }

    It 'still judges that folder itself' {
        $folder = script:New-TestFolder -Name 'installed but open' -Grant '*S-1-5-32-545:(OI)(CI)M'

        { script:Invoke-Check -Path $folder -TrustMe -MachineValue $folder } | Should -Throw "*$folder can be changed by*"
    }

    It 'judges the content when the machine value is <Name>' -ForEach @(
        @{ Name = 'absent'; Value = '' }
        @{ Name = 'another folder'; Value = 'C:\Tools\elsewhere' }
    ) {
        $folder = script:New-TestFolder -Name 'prepared'
        $bin = script:New-TestFolder -Path (Join-Path $folder 'bin') -Grant '*S-1-5-32-545:(OI)(CI)M'

        { script:Invoke-Check -Path $folder -TrustMe -MachineValue $Value } | Should -Throw "*$bin can be changed by*"
    }

    It 'judges the content when the machine value is stale and <Name>' -ForEach @(
        @{ Name = 'no Chocolatey is there'; Program = $false }
        @{ Name = 'others can change choco.exe'; Program = $true }
    ) {
        $folder = script:New-TestFolder -Name 'stale'
        if ($Program) {
            'program' | Set-Content (Join-Path $folder 'choco.exe')
            $null = & icacls.exe (Join-Path $folder 'choco.exe') /grant '*S-1-5-32-545:M'
        }
        $null = script:New-TestFolder -Path (Join-Path $folder 'lib') -Grant '*S-1-5-32-545:(OI)(CI)M'

        # Something inside the folder is named, not the folder or a folder above it
        { script:Invoke-Check -Path $folder -TrustMe -MachineValue $folder } | Should -Throw "*$folder\* can be changed by*"
    }

    It 'does not take the machine value from the process environment' {
        $folder = script:New-TestFolder -Name 'claimed'
        $null = script:New-TestFolder -Path (Join-Path $folder 'bin') -Grant '*S-1-5-32-545:(OI)(CI)M'
        $saved = $env:ChocolateyInstall
        try {
            $env:ChocolateyInstall = $folder

            { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$(Join-Path $folder 'bin') can be changed by*"
        }
        finally {
            $env:ChocolateyInstall = $saved
        }
    }

    It 'refuses a junction inside the folder' {
        $folder = script:New-TestFolder -Name 'linked'
        $target = script:New-TestFolder -Name 'link target'
        $link = Join-Path $folder 'lib'
        $null = New-Item -ItemType Junction -Path $link -Target $target
        try {
            { script:Invoke-Check -Path $folder -TrustMe } | Should -Throw "*$link is a link or junction*"
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'accepts the logs folder that users may write' {
        $folder = script:New-TestFolder -Name 'with logs'
        $logs = script:New-TestFolder -Path (Join-Path $folder 'logs') -Grant '*S-1-5-32-545:(OI)(CI)M'
        'entry' | Set-Content (Join-Path $logs 'chocolatey.log')

        { script:Invoke-Check -Path $folder -TrustMe } | Should -Not -Throw
    }

    It 'gives ChocolateyInstall the machine value in an elevated process, or none' {
        $saved = $env:ChocolateyInstall
        try {
            InModuleScope Prerequisites {
                $env:ChocolateyInstall = 'C:\inherited from the user'
                Set-RefreshedEnvironmentValue -Name 'ChocolateyInstall' -MachineValue 'C:\machine' -UserValue 'C:\user'
                $env:ChocolateyInstall | Should -Be 'C:\machine'
                $env:ChocolateyInstall = 'C:\inherited from the user'
                Set-RefreshedEnvironmentValue -Name 'ChocolateyInstall' -MachineValue '' -UserValue 'C:\user'
                $env:ChocolateyInstall | Should -BeNullOrEmpty
            }
        }
        finally {
            $env:ChocolateyInstall = $saved
        }
    }

    It 'takes the install folder from the machine value only' {
        $saved = $env:ChocolateyInstall
        try {
            $env:ChocolateyInstall = Join-Path $TestDrive 'chosen by the user'
            InModuleScope Prerequisites {
                Get-ChocolateyInstallFolder -MachineValue '' |
                    Should -Be (Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'chocolatey')
                Get-ChocolateyInstallFolder -MachineValue 'D:\Tools\choco' | Should -Be 'D:\Tools\choco'
            }
        }
        finally {
            $env:ChocolateyInstall = $saved
        }
    }

    It 'does not let a user value replace ChocolateyInstall on environment refresh' {
        InModuleScope Prerequisites {
            Select-EnvironmentValue -Name 'ChocolateyInstall' -MachineValue 'C:\machine' -UserValue 'C:\user' | Should -Be 'C:\machine'
            Select-EnvironmentValue -Name 'ChocolateyInstall' -MachineValue '' -UserValue 'C:\user' | Should -BeNullOrEmpty
            Select-EnvironmentValue -Name 'JAVA_HOME' -MachineValue 'C:\machine' -UserValue 'C:\user' | Should -Be 'C:\user'
        }
    }
}

Describe 'Install-Chocolatey on a folder somebody prepared' {
    BeforeEach {
        # The current user stands for a standard account unless a test says otherwise
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
    }

    BeforeAll {
        $script:Planted = script:New-TestFolder -Name 'planted'
        $script:SavedInstall = $env:ChocolateyInstall
        $env:ChocolateyInstall = $script:Planted
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedInstall
    }

    It 'stops before any download when Chocolatey is not installed' {
        if (Get-Module Prerequisites | ForEach-Object { & $_ { Get-Command Get-ChocolateyInstallFolder -ErrorAction SilentlyContinue } }) {
            Mock Get-ChocolateyInstallFolder { $script:Planted } -ModuleName Prerequisites
        }
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Set-ExecutionPolicy {} -ModuleName Prerequisites
        Mock Get-DownloadSources { [pscustomobject]@{ prerequisites = [pscustomobject]@{ chocolatey = [pscustomobject]@{ downloadUrl = 'http://localhost.invalid/choco'; expectedPublisher = 'none' } } } } -ModuleName Prerequisites
        Mock Invoke-WebRequest { throw 'download attempted' } -ModuleName Prerequisites

        { Install-Chocolatey } | Should -Throw "*$($script:Planted) can be changed by*"

        Should -Invoke Invoke-WebRequest -ModuleName Prerequisites -Times 0 -Exactly
        @(Get-ChildItem -LiteralPath $script:Planted).Count | Should -Be 0
    }
}

Describe 'Install-Chocolatey checks what it is about to use' {
    BeforeAll {
        $script:SavedInstall = $env:ChocolateyInstall
        # The check inside Install-Chocolatey has no parameter: trust this machine's accounts
        InModuleScope ChocolateyTrust -Parameters @{ Extra = @($script:Ambient) + $script:Me } {
            param($Extra)
            $script:ChocolateyTrustedSids += $Extra
        }
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedInstall
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
        script:Restore-ChocolateyState
    }

    BeforeEach {
        # The current user stands for a standard account unless a test says otherwise
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        # The choco of this machine is not judged here, whatever the session
        Mock Test-ElevatedProcess { $false } -ModuleName ChocolateyTrust
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Set-ExecutionPolicy {} -ModuleName Prerequisites
        Mock Get-DownloadSources { [pscustomobject]@{ prerequisites = [pscustomobject]@{ chocolatey = [pscustomobject]@{ downloadUrl = 'http://localhost.invalid/choco'; expectedPublisher = 'none' } } } } -ModuleName Prerequisites
    }

    It 'checks a prepared folder with -Force when choco comes from elsewhere' {
        $script:Planted = script:New-TestFolder -Name 'forced' -Grant '*S-1-5-32-545:(OI)(CI)M'
        $env:ChocolateyInstall = $script:Planted
        Mock Get-ChocolateyInstallFolder { $script:Planted } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Invoke-WebRequest { throw 'download attempted' } -ModuleName Prerequisites

        { Install-Chocolatey -Force } | Should -Throw "*$($script:Planted) can be changed by*"

        Should -Invoke Invoke-WebRequest -ModuleName Prerequisites -Times 0 -Exactly
    }

    It 'does not use a folder that is gone after its creation' {
        $script:Target = Join-Path (script:New-TestFolder -Name 'raced') 'chocolatey'
        $env:ChocolateyInstall = $script:Target
        Mock Get-ChocolateyInstallFolder { $script:Target } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        # A package with a setup script; nothing is downloaded and nothing of it runs
        Mock Invoke-WebRequest {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::Open($OutFile, 'Create')
            try { $null = $zip.CreateEntry('tools/chocolateyInstall.ps1') } finally { $zip.Dispose() }
        } -ModuleName Prerequisites
        Mock Test-InstallerSignature { $true } -ModuleName Prerequisites
        Mock New-ChocolateyDirectory {} -ModuleName Prerequisites
        Mock Copy-Item { throw 'reached the installation' } -ModuleName Prerequisites

        { Install-Chocolatey } | Should -Throw '*does not exist*'

        $script:Target | Should -Not -Exist
    }
}

Describe 'Install-Chocolatey and a choco already on the PATH' {
    BeforeAll {
        InModuleScope ChocolateyTrust -Parameters @{ Extra = @($script:Ambient) + $script:Me } {
            param($Extra)
            $script:ChocolateyTrustedSids += $Extra
        }
    }

    AfterAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
        script:Restore-ChocolateyState
    }

    BeforeEach {
        # The current user stands for a standard account unless a test says otherwise
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
    }

    It 'refuses, when elevated, a choco.exe in a folder others can change' {
        $folder = script:New-TestFolder -Name 'per user' -Grant '*S-1-5-32-545:(OI)(CI)M'
        $script:Found = Join-Path $folder 'choco.exe'
        'program' | Set-Content $script:Found
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyCommandPath { $script:Found } -ModuleName ChocolateyTrust

        { Install-Chocolatey } | Should -Throw "*$folder can be changed by*"
    }

    It 'accepts, when elevated, a choco.exe only trusted accounts can change' {
        $folder = script:New-TestFolder -Name 'machine wide'
        $script:Found = Join-Path $folder 'choco.exe'
        'program' | Set-Content $script:Found
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyCommandPath { $script:Found } -ModuleName ChocolateyTrust

        Install-Chocolatey | Should -BeTrue
    }

    It 'does not judge it in a session that is not elevated' {
        $folder = script:New-TestFolder -Name 'not elevated' -Grant '*S-1-5-32-545:(OI)(CI)M'
        $script:Found = Join-Path $folder 'choco.cmd'
        '@echo 1.0' | Set-Content $script:Found
        Mock Test-ElevatedProcess { $false } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyCommandPath { $script:Found } -ModuleName ChocolateyTrust

        Install-Chocolatey | Should -BeTrue
    }
}

Describe 'Chocolatey refused is never run' {
    BeforeAll {
        InModuleScope ChocolateyTrust -Parameters @{ Extra = @($script:Ambient) + $script:Me } {
            param($Extra)
            $script:ChocolateyTrustedSids += $Extra
        }
        # A stand-in that leaves a trace when it runs
        function script:New-Program {
            param([string[]]$Grant = @())
            $folder = script:New-TestFolder -Name 'program' -Grant $Grant
            $script:Marker = Join-Path $TestDrive "ran $([guid]::NewGuid().ToString('N')).txt"
            $script:Found = Join-Path $folder 'choco.cmd'
            "@echo ran> `"$($script:Marker)`"`r`n@echo 9.9.9" | Set-Content $script:Found
        }
    }

    AfterAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
        script:Restore-ChocolateyState
    }

    BeforeEach {
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Write-Status {} -ModuleName ChocolateyTrust
        Mock Invoke-EnvironmentRefresh {} -ModuleName Prerequisites
        Mock Test-CommandAvailable { $Name -eq 'choco' } -ModuleName Prerequisites
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyCommandPath { $script:Found } -ModuleName ChocolateyTrust
        Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
        Mock Invoke-WebRequest { throw 'no download in tests' } -ModuleName Prerequisites
        Mock Get-DownloadSources { [pscustomobject]@{ prerequisites = [pscustomobject]@{ java = $null; powershell7 = [pscustomobject]@{ downloadUrl = 'http://localhost.invalid/x.msi'; sha256 = '0' } } } } -ModuleName Prerequisites
    }

    It 'reports a refused one as refused in test mode, without running it' {
        script:New-Program -Grant '*S-1-5-32-545:(OI)(CI)M'

        $result = Test-Prerequisites

        $result.Chocolatey['Refused'] | Should -BeTrue
        $result.Chocolatey.Installed | Should -BeTrue
        $folder = Split-Path $script:Found -Parent
        Should -Invoke Write-Status -ModuleName ChocolateyTrust -ParameterFilter { $Message -like "*$folder can be changed by*" }
        $script:Marker | Should -Not -Exist
    }

    It 'installs nothing with a refused one' {
        script:New-Program -Grant '*S-1-5-32-545:(OI)(CI)M'

        { Install-Chocolatey } | Should -Throw "*$(Split-Path $script:Found -Parent) can be changed by*"
        $null = Install-PowerShell7 -Force
        $null = Install-DotNetRuntime -Force
        $null = Install-VCRedist -Force
        $null = Install-JavaRuntime -Force

        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 0 -Exactly
        $script:Marker | Should -Not -Exist
    }

    It 'runs the trusted one it judged' {
        script:New-Program

        $result = Test-Prerequisites
        $null = Install-VCRedist

        $result.Chocolatey.Version | Should -Be '9.9.9'
        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -ParameterFilter { $FilePath -eq $script:Found }
    }
}

Describe 'An administrator as owner' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ScheduledDeployment.psm1') -Force

        # The current user owns it and may only read
        function script:New-OwnedFolder {
            param([string[]]$Grant = @())
            $folder = script:New-TestFolder -Name 'admin owned' -Grant $Grant
            $null = & icacls.exe $folder /grant:r "*$($script:Me):(OI)(CI)RX"
            return $folder
        }

        # The folder alone: the folders above TestDrive grant the current user by their access lists
        function script:Test-ChocolateyItem {
            param([string]$Path)
            InModuleScope Prerequisites -Parameters @{ Path = $Path; Trusted = @($script:Defaults) + $script:Ambient } {
                param($Path, $Trusted)
                Assert-ChocolateyItemTrusted -Item (Get-Item -LiteralPath $Path) -Folder $Path -TrustedSid $Trusted
            }
        }

        function script:Test-ScheduledCopy {
            param([string]$Path)
            InModuleScope ScheduledDeployment -Parameters @{ Path = $Path } {
                param($Path)
                $bytes = (Get-Acl -LiteralPath $Path).GetSecurityDescriptorBinaryForm()
                Test-ScheduledDirectorySecurity -Descriptor ([System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0))
            }
        }
    }

    It 'is accepted for Chocolatey and refused for the scheduled copy' {
        Mock Get-AdministratorSid { $script:Me } -ModuleName DirectoryTrust
        $folder = script:New-OwnedFolder

        { script:Test-ChocolateyItem -Path $folder } | Should -Not -Throw
        script:Test-ScheduledCopy -Path $folder | Should -BeFalse
    }

    It 'does not stretch to a standard account' {
        Mock Get-AdministratorSid { 'S-1-5-21-1-2-3-500' } -ModuleName DirectoryTrust
        $folder = script:New-OwnedFolder

        { script:Test-ChocolateyItem -Path $folder } | Should -Throw "*$folder can be changed by*"
        script:Test-ScheduledCopy -Path $folder | Should -BeFalse
    }

    It 'is refused when standard users may write' {
        Mock Get-AdministratorSid { $script:Me } -ModuleName DirectoryTrust
        $folder = script:New-OwnedFolder -Grant '*S-1-5-32-545:(OI)(CI)M'
        $users = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-545').Translate([System.Security.Principal.NTAccount]).Value

        { script:Test-ChocolateyItem -Path $folder } | Should -Throw "*$folder can be changed by $users*"
    }
}
