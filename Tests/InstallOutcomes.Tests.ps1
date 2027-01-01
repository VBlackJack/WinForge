<#
.SYNOPSIS
    Pester tests for the outcomes reported by installs and upgrades.

.DESCRIPTION
    Exit code handling of Winget, Chocolatey and direct installers, upgrade
    results, rollback journal failures and prerequisite step failures. Every
    external command is mocked.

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

BeforeAll {
    $script:RepositoryRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:RepositoryRoot 'Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1') -Force -ErrorAction Stop
}

Describe 'Install outcomes of the installation methods' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
        $script:Codes = Get-ExitCodes -Manager 'Winget'
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Write-Host { } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { $null } -ModuleName InstallationMethods
        Mock Test-FeatureEnabled { $false } -ModuleName InstallationMethods
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationMethods
    }

    It 'installs with --no-upgrade and a time limit' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains '--no-upgrade' -and $TimeoutSeconds -gt 0
        }
    }

    It 'ignores success wording when the exit code is a failure' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = -1978335216; Output = 'Successfully installed. already installed' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'waits out a busy installer then fails without verifying (<Code>)' -ForEach @(
        @{ Code = -1978334974 }, @{ Code = 1618 }
    ) {
        $script:BusyCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:BusyCode; Output = 'Fixture.Id' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 4 -Exactly
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 0 -ParameterFilter { $ArgumentList -contains 'list' }
        foreach ($expectedDelay in 15, 30, 60) {
            Should -Invoke Start-Sleep -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $Seconds -eq $expectedDelay }
        }
        (Get-LastInstallOutcome).AlreadyInstalled | Should -BeFalse
        (Get-LastInstallOutcome).Reason | Should -Not -BeNullOrEmpty
    }

    It 'retries a transient failure (<Code>)' -ForEach @(
        @{ Code = -1978335224 }, @{ Code = -1978335186 }, @{ Code = -1978334969 }
    ) {
        $script:TransientCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:TransientCode; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 3 -Exactly
    }

    It 'fails at once without verifying (<Code>)' -ForEach @(
        @{ Code = -1978335212 }, @{ Code = -1978334966 }, @{ Code = -1978334959 }, @{ Code = -1 }
    ) {
        $script:FinalCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:FinalCode; Output = 'Fixture.Id'; TimedOut = ($script:FinalCode -eq -1) } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'reports a pending restart as success (<Code>)' -ForEach @(
        @{ Code = -1978334967 }, @{ Code = -1978334965 }
    ) {
        $script:RestartCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:RestartCode; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).RestartRequired | Should -BeTrue
        (Get-LastInstallOutcome).ExitCode | Should -Be $Code
    }

    It 'reports the already installed code as such' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = -1978335135; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).AlreadyInstalled | Should -BeTrue
    }

    It 'treats Chocolatey <Code> as a success that needs a restart' -ForEach @(
        @{ Code = 3010 }, @{ Code = 1641 }
    ) {
        $script:ChocoCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:ChocoCode; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaChocolatey -PackageName 'fixture')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).RestartRequired | Should -BeTrue
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'install' -and $TimeoutSeconds -gt 0 }
    }

    It 'ignores installed wording from a failed Chocolatey run' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = '0 packages installed.' } }
            @{ ExitCode = 1; Output = 'The dependency has been installed. fixture already installed' }
        } -ModuleName InstallationMethods
        InModuleScope InstallationMethods { @(Install-ViaChocolatey -PackageName 'fixture')[-1] } | Should -BeFalse
    }

    It 'accepts MSI exit code <Code> with a restart flag' -ForEach @(
        @{ Code = 3010 }, @{ Code = 1641 }
    ) {
        $script:MsiCode = $Code
        Mock Start-ProcessWithTimeout { [PSCustomObject]@{ ExitCode = $script:MsiCode } } -ModuleName InstallationMethods
        @(Install-MsiPackage -InstallerPath 'C:\fixture.msi')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).RestartRequired | Should -BeTrue
    }

    It 'retries MSI 1618' {
        $script:MsiCalls = 0
        Mock Start-ProcessWithTimeout {
            $script:MsiCalls++
            [PSCustomObject]@{ ExitCode = $(if ($script:MsiCalls -lt 3) { 1618 } else { 0 }) }
        } -ModuleName InstallationMethods
        @(Install-MsiPackage -InstallerPath 'C:\fixture.msi')[-1] | Should -BeTrue
        Should -Invoke Start-ProcessWithTimeout -ModuleName InstallationMethods -Times 3 -Exactly
    }

    It 'does not run an EXE again after it asked for a restart' {
        Mock Start-ProcessWithTimeout { [PSCustomObject]@{ ExitCode = 3010 } } -ModuleName InstallationMethods
        @(Install-ExePackage -InstallerPath 'C:\fixture.exe')[-1] | Should -BeTrue
        Should -Invoke Start-ProcessWithTimeout -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'never runs an installer whose checksum failed, even if the file stays' {
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock Invoke-FileDownloadWithProgress {
            [System.IO.File]::WriteAllText($OutputPath, 'corrupt')
            '[INFO] downloading'
            $false
        } -ModuleName InstallationMethods
        Mock Remove-Item { } -ModuleName InstallationMethods
        Mock Install-ExePackage { $true } -ModuleName InstallationMethods
        Mock Get-ShellFolder { [string]$TestDrive } -ModuleName InstallationMethods

        $result = @(Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 ('0' * 64))

        $result[-1] | Should -BeFalse
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0
    }
}

Describe 'Microsoft Store installs' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        # Never let a test open the real Store window.
        Mock Start-Process { } -ModuleName InstallationMethods
        Mock Test-IsWindowsSandbox { $false } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { $null } -ModuleName InstallationMethods
    }

    It 'installs with --no-upgrade and a time limit' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaStore -ProductId '9FIXTURE')[-1] | Should -BeTrue
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains '--no-upgrade' -and $TimeoutSeconds -gt 0
        }
    }

    It 'ignores success wording when the exit code is a failure' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = -1978335216; Output = 'Successfully installed. already installed' } } -ModuleName InstallationMethods
        @(Install-ViaStore -ProductId '9FIXTURE')[-1] | Should -BeFalse
        Should -Invoke Start-Process -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'reports code <Code> as installed' -ForEach @(
        @{ Code = -1978335135; Already = $true; Restart = $false }
        @{ Code = -1978334967; Already = $false; Restart = $true }
    ) {
        $script:StoreCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:StoreCode; Output = '' } } -ModuleName InstallationMethods
        @(Install-ViaStore -ProductId '9FIXTURE')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).AlreadyInstalled | Should -Be $Already
        (Get-LastInstallOutcome).RestartRequired | Should -Be $Restart
    }

    It 'fails without opening the Store when winget <Case>' -ForEach @(
        @{ Case = 'is busy'; Code = -1978334974; Calls = 4 }
        @{ Case = 'times out'; Code = -1; Calls = 1 }
    ) {
        $script:StoreCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:StoreCode; Output = ''; TimedOut = ($script:StoreCode -eq -1) } } -ModuleName InstallationMethods
        @(Install-ViaStore -ProductId '9FIXTURE')[-1] | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times $Calls -Exactly
        Should -Invoke Start-Process -ModuleName InstallationMethods -Times 0
        (Get-LastInstallOutcome).Reason | Should -Not -BeNullOrEmpty
    }
}

Describe 'Direct download integrity' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Write-Host { } -ModuleName InstallationMethods
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock Get-ShellFolder { [string]$TestDrive } -ModuleName InstallationMethods
        Mock Invoke-WebRequest {
            [System.IO.File]::WriteAllText($OutFile, 'payload')
            [PSCustomObject]@{ StatusCode = 200 }
        } -ModuleName InstallationMethods
        Mock Install-ExePackage { $true } -ModuleName InstallationMethods
    }

    It 'refuses a mismatching checksum before execution' {
        @(Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 ('0' * 64))[-1] | Should -BeFalse
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0
    }

    It 'refuses a file whose checksum cannot be computed (<Case>)' -ForEach @(
        @{ Case = 'no result'; Throws = $false }
        @{ Case = 'exception'; Throws = $true }
    ) {
        $script:HashThrows = $Throws
        Mock Get-FileHash { if ($script:HashThrows) { throw 'file is locked' } } -ModuleName DownloadValidation
        Mock Get-FileHash { if ($script:HashThrows) { throw 'file is locked' } } -ModuleName InstallationMethods
        @(Install-ViaDirectDownload -Url 'https://github.com/fixture/setup.exe' -ExpectedSHA256 ('0' * 64))[-1] | Should -BeFalse
        Should -Invoke Get-FileHash -ModuleName DownloadValidation -Times 1
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0
    }
}

Describe 'Upgrade and install results of the orchestrator' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force -ErrorAction Stop
        $script:App = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @()
            Sources = [PSCustomObject]@{ Winget = 'Fixture.Id'; Chocolatey = 'fixture'; Store = $null; DirectUrl = $null }
        }
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationOrchestrator
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Test-CommandExists { $true } -ModuleName InstallationOrchestrator
        Mock Test-ApplicationInstalled { $true } -ModuleName InstallationOrchestrator
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationOrchestrator
        Mock Add-InstallationRollbackEntry { } -ModuleName InstallationOrchestrator
    }

    It 'reports winget <Code> as <Text> without running Chocolatey' -ForEach @(
        @{ Code = -1978335189; Text = 'No applicable update available' }
        @{ Code = -1978335153; Text = 'Already up to date' }
    ) {
        $script:WingetExit = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:WingetExit; Output = '' } } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeTrue
        $result.AlreadyInstalled | Should -BeTrue
        $result.Message | Should -Be $Text
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 0 -ParameterFilter { $FilePath -eq 'choco' }
    }

    It 'returns an upgrade failure instead of a success' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = -1978335224; Output = '' } } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeFalse
        $result.AlreadyInstalled | Should -BeFalse
        $result.ExitCode | Should -Be -1978335224
        $result.Message | Should -Match 'download failed'
    }

    It 'says that the application is in use for winget <Code>' -ForEach @(
        @{ Code = -1978334975 }, @{ Code = -1978334973 }, @{ Code = -1978334959 }
    ) {
        $script:WingetExit = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:WingetExit; Output = '' } } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeFalse
        $result.Message | Should -Match 'in use'
    }

    It 'falls back to Chocolatey when winget does not manage the application' {
        Mock Invoke-NativeCommandUtf8 {
            if ($FilePath -eq 'winget') { return @{ ExitCode = -1978335212; Output = '' } }
            @{ ExitCode = 3010; Output = '' }
        } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeTrue
        $result.Method | Should -Be 'Chocolatey'
        $result.RestartRequired | Should -BeTrue
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 1 -ParameterFilter {
            $FilePath -eq 'choco' -and $ArgumentList -contains '--fail-on-not-installed'
        }
    }

    It 'says it cannot update an application neither manager knows' {
        Mock Invoke-NativeCommandUtf8 {
            if ($FilePath -eq 'winget') { return @{ ExitCode = -1978335212; Output = '' } }
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = '0 packages installed.' } }
            @{ ExitCode = 1; Output = 'not installed' }
        } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeFalse
        $result.AlreadyInstalled | Should -BeTrue
        $result.UpdateUnavailable | Should -BeTrue
    }

    It 'fails when Chocolatey manages the package and cannot upgrade it' {
        Mock Invoke-NativeCommandUtf8 {
            if ($FilePath -eq 'winget') { return @{ ExitCode = -1978335212; Output = '' } }
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = "fixture 1.0.0`r`n1 packages installed." } }
            @{ ExitCode = 1; Output = '' }
        } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App -ForceUpdate
        $result.Success | Should -BeFalse
        $result.AlreadyInstalled | Should -BeFalse
        $result.ExitCode | Should -Be 1
    }

    It 'keeps a successful install when the rollback journal fails' {
        Mock Test-ApplicationInstalled { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $true } -ModuleName InstallationOrchestrator
        Mock Add-InstallationRollbackEntry { throw 'journal is corrupt' } -ModuleName InstallationOrchestrator
        $result = Install-Application -Application $script:App
        $result.Success | Should -BeTrue
        $result.RollbackRecorded | Should -BeFalse
        $result.RestartRequired | Should -BeFalse
    }

    It 'marks an environment restricted application as skipped' {
        Mock Test-EnvironmentRestriction { @{ Restricted = $true; Environment = 'Sandbox' } } -ModuleName InstallationOrchestrator
        (Install-Application -Application $script:App).Skipped | Should -BeTrue
    }
}

Describe 'Prerequisite steps' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Write-Host { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-Prerequisites { [ordered]@{ PowerShell7 = @{ Installed = $true; Version = '7' } } } -ModuleName Prerequisites
        Mock Install-Chocolatey { throw 'no network' } -ModuleName Prerequisites
        Mock Install-PowerShell7 { $true } -ModuleName Prerequisites
        Mock Install-DotNetRuntime { $false } -ModuleName Prerequisites
        Mock Install-VCRedist { $true } -ModuleName Prerequisites
        Mock Install-JavaRuntime { $true } -ModuleName Prerequisites
    }

    It 'continues after a failing step and lists the failures' {
        $result = Start-PrerequisitesInstallation
        $result.FailedSteps | Should -Be @('Chocolatey', 'DotNet')
        Should -Invoke Install-JavaRuntime -ModuleName Prerequisites -Times 1 -Exactly
    }

    It 'throws when no step could run' {
        foreach ($name in 'Install-PowerShell7', 'Install-DotNetRuntime', 'Install-VCRedist', 'Install-JavaRuntime') {
            Mock $name { throw 'blocked' } -ModuleName Prerequisites
        }
        { Start-PrerequisitesInstallation } | Should -Throw
    }
}

Describe 'Installed PowerShell 7 reporting' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    It 'exposes the executable path, null when absent' {
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Test-Path { $false } -ModuleName Prerequisites
        Mock Get-Command { $null } -ModuleName Prerequisites -ParameterFilter { $Name -eq 'pwsh.exe' }
        $result = Test-Prerequisites
        $result.PowerShell7.ContainsKey('ExecutablePath') | Should -BeTrue
        $result.PowerShell7.ExecutablePath | Should -BeNullOrEmpty
        $result.PowerShell7.Installed | Should -Be ($PSVersionTable.PSVersion.Major -ge 7)
    }
}

Describe 'Timeouts and the shared time budget' {
    BeforeAll {
        Get-Module InstallationOrchestrator, InstallationMethods -All | Remove-Module -Force
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force -ErrorAction Stop
        $script:App = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @(); Detection = $null
            Sources = [PSCustomObject]@{ Winget = 'Fixture.Id'; Chocolatey = 'fixture'; Store = $null; DirectUrl = $null }
        }
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationOrchestrator
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { $null } -ModuleName InstallationMethods
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationMethods
    }

    It 'starts no other source after a timeout' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = -1; Output = 'timed out'; TimedOut = $true } } -ModuleName InstallationMethods
        $result = Invoke-InstallationMethodSequence -Application $script:App
        $result.Success | Should -BeFalse
        $result.AttemptedMethods | Should -Be @('Winget')
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 0 -ParameterFilter { $FilePath -eq 'choco' }
    }

    It 'gives a long install the whole budget, below the GUI limit' {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = '' } } -ModuleName InstallationMethods
        $null = Invoke-InstallationMethodSequence -Application $script:App
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $TimeoutSeconds -gt 2100 -and $TimeoutSeconds -le 2700
        }
    }

    It 'stops trying sources when the budget is spent' {
        Mock Get-InstallTimeBudget { 1 } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaChocolatey { $true } -ModuleName InstallationOrchestrator
        (Invoke-InstallationMethodSequence -Application $script:App).Success | Should -BeFalse
        Should -Invoke Install-ViaChocolatey -ModuleName InstallationOrchestrator -Times 0
    }

    It 'treats a Chocolatey -1 as an ordinary error' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = '0 packages installed.' } }
            @{ ExitCode = -1; Output = 'an error has occurred'; TimedOut = $false }
        } -ModuleName InstallationMethods
        InModuleScope InstallationMethods { @(Install-ViaChocolatey -PackageName 'fixture')[-1] } | Should -BeFalse
        (InModuleScope InstallationMethods { Get-LastInstallOutcome }).StopSequence | Should -BeFalse
        (InModuleScope InstallationMethods { Get-LastInstallOutcome }).Reason | Should -Match 'exit code: -1'
    }

    It 'reports the exit code, not a timeout, for a Chocolatey upgrade that returns -1' {
        Mock Test-CommandExists { $true } -ModuleName InstallationOrchestrator
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 {
            if ($FilePath -eq 'winget') { return @{ ExitCode = -1978335212; Output = '' } }
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = "fixture 1.0.0`r`n1 packages installed." } }
            @{ ExitCode = -1; Output = ''; TimedOut = $false }
        } -ModuleName InstallationOrchestrator
        (Invoke-ApplicationUpgrade -Application $script:App).Message | Should -Match 'exit code -1'
    }

    It 'flags a killed native command and only that one' {
        $shell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        (Invoke-NativeCommandUtf8 -FilePath $shell -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 30') -TimeoutSeconds 1).TimedOut | Should -BeTrue
        (Invoke-NativeCommandUtf8 -FilePath $shell -ArgumentList @('-NoProfile', '-Command', 'exit -1') -TimeoutSeconds 60).TimedOut | Should -BeFalse
    }
}

Describe 'Forced reinstalls, source locks and packages already present' {
    BeforeAll {
        Get-Module InstallationOrchestrator, InstallationMethods -All | Remove-Module -Force
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Start-Process { } -ModuleName InstallationMethods
        Mock Test-IsWindowsSandbox { $false } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName InstallationMethods
        Mock Test-FeatureEnabled { $false } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { '1.0' } -ModuleName InstallationMethods
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationMethods
    }

    It 'drops --no-upgrade when <Command> is forced' -ForEach @(
        @{ Command = 'Install-ViaWinget'; Parameters = @{ PackageId = 'Fixture.Id' } }
        @{ Command = 'Install-ViaStore'; Parameters = @{ ProductId = '9FIXTURE' } }
    ) {
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = '' } } -ModuleName InstallationMethods
        $null = & $Command @Parameters -Force
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $ArgumentList -notcontains '--no-upgrade' }
    }

    It 'refuses another version than the locked one' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = 'Fixture 3.0 Edition  Fixture.Id  1.0  winget' } }
            @{ ExitCode = -1978335135; Output = '' }
        } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id' -Version '2.0')[-1] | Should -BeFalse
        (Get-LastInstallOutcome).Reason | Should -Match '2\.0.*1\.0'
        @(Install-ViaWinget -PackageId 'Fixture.Id' -Version '1.0')[-1] | Should -BeTrue
    }

    It 'marks a package Chocolatey already had' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = "fixture 1.0`r`n1 packages installed." } }
            @{ ExitCode = 0; Output = '' }
        } -ModuleName InstallationMethods
        @(Install-ViaChocolatey -PackageName 'fixture')[-1] | Should -BeTrue
        (Get-LastInstallOutcome).AlreadyInstalled | Should -BeTrue
    }

    It 'keeps the already installed flag after a forced hash retry' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList -contains '--force') { return @{ ExitCode = -1978335135; Output = '' } }
            @{ ExitCode = -1978335215; Output = '' }
        } -ModuleName InstallationMethods
        @(Install-ViaWinget -PackageId 'Fixture.Id' -ForceHashMismatch)[-1] | Should -BeTrue
        (Get-LastInstallOutcome).AlreadyInstalled | Should -BeTrue
    }
}

Describe 'Upgrade busy retries and unavailable updates' {
    BeforeAll {
        Get-Module InstallationOrchestrator, InstallationMethods -All | Remove-Module -Force
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force -ErrorAction Stop
        $script:App = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @()
            Sources = [PSCustomObject]@{ Winget = 'Fixture.Id'; Chocolatey = 'fixture'; Store = $null; DirectUrl = $null }
        }
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationOrchestrator
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationOrchestrator
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationOrchestrator
    }

    It 'waits for a busy installer during a <Manager> upgrade' -ForEach @(
        @{ Manager = 'winget'; Code = -1978334974 }
        @{ Manager = 'choco'; Code = 1618 }
    ) {
        $script:Manager = $Manager
        $script:BusyCode = $Code
        $script:Calls = 0
        Mock Invoke-NativeCommandUtf8 {
            if ($FilePath -ne $script:Manager) { return @{ ExitCode = -1978335212; Output = '' } }
            $script:Calls++
            @{ ExitCode = $(if ($script:Calls -lt 3) { $script:BusyCode } else { 0 }); Output = '' }
        } -ModuleName InstallationOrchestrator
        (Invoke-ApplicationUpgrade -Application $script:App).Success | Should -BeTrue
        $script:Calls | Should -Be 3
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 3 -Exactly -ParameterFilter {
            $FilePath -eq $script:Manager -and $ArgumentList[0] -eq 'upgrade' -and $TimeoutSeconds -gt 2100
        }
    }

    It 'says why winget <Code> cannot be updated' -ForEach @(
        @{ Code = -1978335152; Text = 'cannot be determined' }
        @{ Code = -1978335128; Text = 'pinned' }
    ) {
        $script:UnavailableCode = $Code
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = $script:UnavailableCode; Output = '' } } -ModuleName InstallationOrchestrator
        $result = Invoke-ApplicationUpgrade -Application $script:App
        $result.UpdateUnavailable | Should -BeTrue
        $result.AlreadyInstalled | Should -BeTrue
        $result.Message | Should -Match $Text
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 1 -Exactly
    }
}

Describe 'Prerequisite exit codes and summary' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    It 'accepts exit code <Code> as installed: <Expected>' -ForEach @(
        @{ Code = 3010; Expected = $true }
        @{ Code = 1641; Expected = $true }
        @{ Code = -1978335135; Expected = $true }
        @{ Code = -1978335189; Expected = $true }
        @{ Code = 1603; Expected = $false }
    ) {
        $script:ProcessCode = $Code
        Mock Start-Process { [PSCustomObject]@{ ExitCode = $script:ProcessCode } } -ModuleName Prerequisites
        InModuleScope Prerequisites { Invoke-ExternalProcess -FilePath 'winget' -ArgumentList 'install' } | Should -Be $Expected
    }

    It 'does not log a plain success when a step failed' {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Write-Host { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-Prerequisites { [ordered]@{} } -ModuleName Prerequisites
        foreach ($name in 'Install-Chocolatey', 'Install-PowerShell7', 'Install-DotNetRuntime', 'Install-VCRedist') {
            Mock $name { $true } -ModuleName Prerequisites
        }
        Mock Install-JavaRuntime { $false } -ModuleName Prerequisites
        $null = Start-PrerequisitesInstallation
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 0 -ParameterFilter { $Level -eq 'Success' }
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -ParameterFilter { $Level -eq 'Warning' -and $Message -match 'failed steps: Java' }
    }
}

Describe 'Failed reinstalls, direct installer timeouts and present packages' {
    BeforeAll {
        Get-Module InstallationOrchestrator, InstallationMethods -All | Remove-Module -Force
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force -ErrorAction Stop
        $script:App = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @(); Detection = $null
            Sources = [PSCustomObject]@{ Winget = $null; Chocolatey = 'fixture'; Store = $null; DirectUrl = $null }
        }
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationOrchestrator
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        Mock Test-CommandExists { $true } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { '1.0' } -ModuleName InstallationMethods
        Mock Get-ChocolateyListArguments { @('list', $PackageName) } -ModuleName InstallationMethods
        $script:ChocoExit = 0
        $script:Present = $true
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') {
                return @{ ExitCode = 0; Output = $(if ($script:Present) { "fixture 1.0`r`n1 packages installed." } else { '0 packages installed.' }) }
            }
            @{ ExitCode = $script:ChocoExit; Output = '' }
        } -ModuleName InstallationMethods
    }

    It 'does not certify a failed forced winget reinstall with the old copy' {
        Mock Invoke-NativeCommandUtf8 {
            if ($ArgumentList[0] -eq 'list') { return @{ ExitCode = 0; Output = 'Fixture  Fixture.Id  1.0  winget' } }
            @{ ExitCode = -1978335226; Output = '' }
        } -ModuleName InstallationMethods
        $result = InModuleScope InstallationMethods { @(Install-ViaWinget -PackageId 'Fixture.Id' -Force)[-1] }
        $result | Should -BeFalse
    }

    It 'says already installed when Chocolatey had the package' {
        (Invoke-InstallationMethodSequence -Application $script:App).Message | Should -Be 'Already installed'
        $output = InModuleScope InstallationMethods { @(Install-ViaChocolatey -PackageName 'fixture') }
        $output -join ' ' | Should -Match 'Already installed via Chocolatey'
    }

    It 'fails when Chocolatey fails on a package it already had' {
        $script:ChocoExit = 1603
        InModuleScope InstallationMethods { @(Install-ViaChocolatey -PackageName 'fixture')[-1] } | Should -BeFalse
    }

    It 'passes --force to a forced Chocolatey reinstall and reports it as installed' {
        (Invoke-InstallationMethodSequence -Application $script:App -Force).Message | Should -Not -Be 'Already installed'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $ArgumentList[0] -eq 'install' -and $ArgumentList -contains '--force'
        }
    }

    It 'returns busy instead of retrying with no time left' {
        $script:Present = $false
        $script:ChocoExit = 1618
        InModuleScope InstallationMethods { @(Install-ViaChocolatey -PackageName 'fixture' -TimeoutSeconds 30)[-1] } | Should -BeFalse
        (InModuleScope InstallationMethods { Get-LastInstallOutcome }).Reason | Should -Match 'Another installation'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'install' }
    }

    It 'ends the silent switch loop and the sequence on a timeout' {
        Mock Start-ProcessWithTimeout { throw [System.TimeoutException]::new('timed out') } -ModuleName InstallationMethods
        InModuleScope InstallationMethods { @(Install-ExePackage -InstallerPath 'fixture.exe')[-1] } | Should -BeFalse
        (InModuleScope InstallationMethods { Get-LastInstallOutcome }).StopSequence | Should -BeTrue
        Should -Invoke Start-ProcessWithTimeout -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'reports a killed direct installer as a timeout exception' {
        $shell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        { InModuleScope InstallationMethods -Parameters @{ Shell = $shell } { Start-ProcessWithTimeout -FilePath $Shell -ArgumentList '-NoProfile -Command Start-Sleep 30' -TimeoutSeconds 1 -NoNewWindow } } |
            Should -Throw -ExceptionType ([System.TimeoutException])
    }

    It 'gives <Type> installers the remaining time' -ForEach @(
        @{ Type = 'Install-MsiPackage'; File = 'fixture.msi' }
        @{ Type = 'Install-ExePackage'; File = 'fixture.exe' }
    ) {
        Mock Start-ProcessWithTimeout { [PSCustomObject]@{ ExitCode = 0 } } -ModuleName InstallationMethods
        $null = InModuleScope InstallationMethods -Parameters @{ Command = $Type; File = $File } { & $Command -InstallerPath $File -TimeoutSeconds 123 }
        Should -Invoke Start-ProcessWithTimeout -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -le 123 -and $TimeoutSeconds -gt 100 }
    }

    It 'hands the direct download the remaining budget' {
        Mock Install-ViaDirectDownload { $true } -ModuleName InstallationOrchestrator
        $direct = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @(); Detection = $null
            Sources = [PSCustomObject]@{ Winget = $null; Chocolatey = $null; Store = $null; DirectUrl = 'https://example.invalid/a.exe' }
        }
        $null = Invoke-InstallationMethodSequence -Application $direct
        Should -Invoke Install-ViaDirectDownload -ModuleName InstallationOrchestrator -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -gt 2100 }
    }
}

Describe 'Direct download time budget and forced sequence' {
    BeforeAll {
        Get-Module InstallationOrchestrator, InstallationMethods -All | Remove-Module -Force
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Write-Host { } -ModuleName InstallationMethods
    }

    It 'bounds the download and starts no installer without enough time left' {
        Mock Test-ValidDownloadUrl { $true } -ModuleName InstallationMethods
        Mock Resolve-DirectDownloadValidationMode { 'Skip' } -ModuleName InstallationMethods
        Mock Invoke-FileDownloadWithProgress { Set-Content -LiteralPath $OutputPath -Value 'x'; $true } -ModuleName InstallationMethods
        Mock Install-ExePackage { $true } -ModuleName InstallationMethods
        $installed = InModuleScope InstallationMethods {
            @(Install-ViaDirectDownload -Url 'https://example.invalid/a.exe' -ExpectedSHA256 'SKIP_VALIDATION' -TimeoutSeconds 30)[-1]
        }
        $installed | Should -BeFalse
        Should -Invoke Invoke-FileDownloadWithProgress -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -le 30 }
        Should -Invoke Install-ExePackage -ModuleName InstallationMethods -Times 0
        (InModuleScope InstallationMethods { Get-LastInstallOutcome }).Reason | Should -Match 'No time left'
    }

    It 'does not certify a failed forced reinstall because the old files exist' {
        Mock Install-ViaWinget { $false } -ModuleName InstallationOrchestrator
        Mock Test-ApplicationInstalled { $true } -ModuleName InstallationOrchestrator
        $app = [PSCustomObject]@{
            Name = 'Fixture'; AppId = 'Fixture'; EnvironmentRestrictions = @(); Detection = $null
            InstallationOptions = [PSCustomObject]@{ IgnoreExitCodeIfFileExists = $true }
            Sources = [PSCustomObject]@{ Winget = 'Fixture.Id'; Chocolatey = $null; Store = $null; DirectUrl = $null }
        }
        (Invoke-InstallationMethodSequence -Application $app -Force).Success | Should -BeFalse
    }
}

Describe 'Exit code and time limit of a direct installer' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop

        # Sleeps long enough to outlast every wait used here, and short enough to leave nothing
        function script:Start-Sleeper {
            $start = [System.Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\PING.EXE", '-n 45 127.0.0.1')
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            [System.Diagnostics.Process]::Start($start)
        }

        # The number alone could also be part of the command line of another program
        function script:Get-MarkedProcess {
            $pattern = "(root|child)-$script:Marker\.cmd|-w $script:Marker 127\.0\.0\.1"
            Get-CimInstance -ClassName Win32_Process | Where-Object { $_.CommandLine -match $pattern }
        }
    }

    BeforeEach {
        $script:Messages = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status { $script:Messages.Add("$Level|$Message") } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        $script:Folder = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
    }

    # These programs run for a second: Windows PowerShell can miss the code of one that ends at once
    It 'gives back exit code <Code>' -ForEach @(@{ Code = 0 }, @{ Code = 3010 }, @{ Code = 3 }) {
        $result = InModuleScope InstallationMethods -Parameters @{ Code = $Code } {
            Start-ProcessWithTimeout -FilePath $env:ComSpec -ArgumentList '/c', "ping -n 2 127.0.0.1 >nul & exit $Code" -NoNewWindow -PassThru -TimeoutSeconds 30
        }

        $result.ExitCode | Should -Be $Code
    }

    It 'reports an installer that ends with <Code> as installed, after one start' -ForEach @(@{ Code = 0 }, @{ Code = 3010 }) {
        $program = Join-Path $script:Folder 'setup.cmd'
        [System.IO.File]::WriteAllText($program, "@echo.>>`"%~dp0starts`"`r`n@ping -n 2 127.0.0.1 >nul`r`n@exit /b $Code`r`n")

        # No arguments of its own: each failure would start it again with the next silent switch
        InModuleScope InstallationMethods -Parameters @{ Path = $program } { @(Install-ExePackage -InstallerPath $Path)[-1] } | Should -BeTrue

        @(Get-Content -LiteralPath (Join-Path $script:Folder 'starts')).Count | Should -Be 1
    }

    It 'stops the child and the grandchild of an installer that does not end' {
        $script:Marker = [string](Get-Random -Minimum 100000 -Maximum 999999)
        $script:Tree = Join-Path $script:Folder "root-$script:Marker.cmd"
        $script:GrandchildStarted = Join-Path $script:Folder 'grandchild-started'
        [System.IO.File]::WriteAllText($script:Tree, "@cmd /c `"%~dp0child-$script:Marker.cmd`"`r`n")
        [System.IO.File]::WriteAllText((Join-Path $script:Folder "child-$script:Marker.cmd"),
            "@ping -n 45 -w $script:Marker 127.0.0.1 >nul`r`n")
        # Given back only when the whole tree runs, so that the limit can be short
        Mock Start-Process {
            $start = [System.Diagnostics.ProcessStartInfo]::new($env:ComSpec, "/c `"$script:Tree`"")
            $start.UseShellExecute = $false
            $process = [System.Diagnostics.Process]::Start($start)
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while ($watch.Elapsed.TotalSeconds -lt 20 -and -not (Get-MarkedProcess | Where-Object { $_.Name -eq 'PING.EXE' })) {
                [System.Threading.Thread]::Sleep(100)
            }
            if (Get-MarkedProcess | Where-Object { $_.Name -eq 'PING.EXE' }) { Set-Content -LiteralPath $script:GrandchildStarted -Value '1' }
            $process
        } -ModuleName InstallationMethods
        try {
            { InModuleScope InstallationMethods { Start-ProcessWithTimeout -FilePath 'fixture.exe' -NoNewWindow -PassThru -TimeoutSeconds 1 } } |
                Should -Throw -ExceptionType ([System.TimeoutException])

            $script:GrandchildStarted | Should -Exist
            [System.Threading.Thread]::Sleep(500)
            @(Get-MarkedProcess).Count | Should -Be 0
        } finally {
            Get-MarkedProcess | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'leaves alone a process whose parent had the same id before the installer' {
        $script:Started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $script:Started.Add((Start-Sleeper))
            [System.Threading.Thread]::Sleep(50)
            $script:Started.Add((Start-Sleeper))
            Mock Start-Process { $script:Started[1] } -ModuleName InstallationMethods
            # Older than the installer, so started by an earlier holder of its id
            $script:Listed = [pscustomobject]@{
                ProcessId = $script:Started[0].Id; ParentProcessId = $script:Started[1].Id; CreationDate = $script:Started[0].StartTime }
            Mock Get-CimInstance { $script:Listed } -ModuleName InstallationMethods

            { InModuleScope InstallationMethods { Start-ProcessWithTimeout -FilePath 'fixture.exe' -NoNewWindow -PassThru -TimeoutSeconds 1 } } |
                Should -Throw -ExceptionType ([System.TimeoutException])

            Should -Invoke Get-CimInstance -ModuleName InstallationMethods -Times 1 -Exactly
            $script:Started[1].WaitForExit(5000) | Should -BeTrue
            $script:Started[0].WaitForExit(500) | Should -BeFalse
        } finally {
            $script:Started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'says that an installer could not be stopped completely when the list of processes cannot be read' {
        $script:Started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $script:Started.Add((Start-Sleeper))
            Mock Start-Process { $script:Started[0] } -ModuleName InstallationMethods
            Mock Get-CimInstance { throw 'no list' } -ModuleName InstallationMethods

            { InModuleScope InstallationMethods { Start-ProcessWithTimeout -FilePath 'fixture.exe' -NoNewWindow -PassThru -TimeoutSeconds 1 } } |
                Should -Throw -ExceptionType ([System.TimeoutException])

            @($script:Messages -match "^Warning\|fixture\.exe \(process $($script:Started[0].Id)\).*could not be stopped completely").Count | Should -Be 1
        } finally {
            $script:Started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'still reports the time limit when the stop itself fails' {
        # Any other error would make Install-ExePackage start a second copy with the next switch
        $script:Started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $script:Started.Add((Start-Sleeper))
            Mock Start-Process { $script:Started[0] } -ModuleName InstallationMethods
            Mock Stop-ProcessTree { throw 'stop failed' } -ModuleName InstallationMethods

            InModuleScope InstallationMethods { @(Install-ExePackage -InstallerPath 'fixture.exe' -TimeoutSeconds 1)[-1] } | Should -BeFalse

            (InModuleScope InstallationMethods { Get-LastInstallOutcome }).StopSequence | Should -BeTrue
            Should -Invoke Start-Process -ModuleName InstallationMethods -Times 1 -Exactly
        } finally {
            $script:Started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'does not load <Module> without the shared stop of a process tree' -ForEach @(
        @{ Module = 'InstallationMethods'; Before = '' }
        # Prerequisites loads InstallationMethods, whose own check would answer in its place
        @{ Module = 'Prerequisites'; Before = 'InstallationMethods' }
    ) {
        # Else its absence would only show when a program has to be stopped
        $copy = Join-Path $script:Folder 'engine'
        foreach ($name in 'Core', 'Modules', 'Config') {
            Copy-Item -LiteralPath (Join-Path $script:RepositoryRoot $name) -Destination (Join-Path $copy $name) -Recurse
        }
        # Without a try around it, which would itself turn the missing file into a stop
        $first = if ($Before) { "Import-Module '$(Join-Path $script:RepositoryRoot "Modules\$Before.psm1")'; " }
        $command = "$($first)Import-Module '$copy\Modules\$Module.psm1'; if (Get-Module $Module) { 'IMPORT-DONE' }"
        $shell = (Get-Process -Id $PID).Path
        $arguments = '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $command

        # Windows PowerShell would throw on the first line of the error stream of the child
        $ErrorActionPreference = 'Continue'
        $with = @(& $shell @arguments 2>&1) -join ' '
        Remove-Item -LiteralPath (Join-Path $copy 'Core\ProcessTree.ps1')
        $without = @(& $shell @arguments 2>&1) -join ' '

        $with | Should -Match 'IMPORT-DONE'
        $without | Should -Not -Match 'IMPORT-DONE'
    }
}
