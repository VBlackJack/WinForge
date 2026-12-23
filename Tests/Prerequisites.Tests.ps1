<#
.SYNOPSIS
    Pester tests for Prerequisites module

.DESCRIPTION
    Comprehensive unit tests for WinForge Prerequisites v2.5.0
    Tests prerequisite detection, environment refresh, and installation helpers

.NOTES
    Author: Julien Bombled
    Version: 2.5.0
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
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\Modules'
    $script:PrereqPath = Join-Path $script:ModuleRoot 'Prerequisites.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Core first
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    # Import Localization (provides Get-LocalizedString / t alias)
    $script:LocalizationPath = Join-Path $PSScriptRoot '..\Core\Localization.psm1'
    if (Test-Path $script:LocalizationPath) {
        Import-Module $script:LocalizationPath -Force -ErrorAction Stop
    }

    if (Get-Command -Name Initialize-Localization -ErrorAction SilentlyContinue) {
        Initialize-Localization -Locale 'en'
    }

    Import-Module $script:PrereqPath -Force -ErrorAction Stop
}

Describe 'Prerequisites Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:PrereqPath -Force } | Should -Not -Throw
        }

        It 'Should export Install-Chocolatey function' {
            Get-Command Install-Chocolatey -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Install-PowerShell7 function' {
            Get-Command Install-PowerShell7 -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Install-DotNetRuntime function' {
            Get-Command Install-DotNetRuntime -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Install-VCRedist function' {
            Get-Command Install-VCRedist -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Install-JavaRuntime function' {
            Get-Command Install-JavaRuntime -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-Prerequisites function' {
            Get-Command Test-Prerequisites -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Update-EnvironmentPath function' {
            Get-Command Update-EnvironmentPath -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Invoke-EnvironmentRefresh function' {
            Get-Command Invoke-EnvironmentRefresh -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Update-EnvironmentPath' {
        It 'Should return a boolean' {
            $result = Update-EnvironmentPath
            $result | Should -BeOfType [bool]
        }

        It 'Should complete without throwing' {
            { Update-EnvironmentPath } | Should -Not -Throw
        }

        It 'Should update PATH environment variable' {
            Update-EnvironmentPath
            # PATH should still be set (may or may not change)
            $env:PATH | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Invoke-EnvironmentRefresh' {
        It 'Should complete without throwing' {
            { Invoke-EnvironmentRefresh } | Should -Not -Throw
        }

        It 'Should maintain valid PATH' {
            Invoke-EnvironmentRefresh
            $env:PATH | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Test-Prerequisites' {
        BeforeAll {
            # The Chocolatey of the machine must not decide what these tests see
            Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        }

        It 'Should return an ordered dictionary' {
            $result = Test-Prerequisites
            $result | Should -BeOfType [System.Collections.Specialized.OrderedDictionary]
        }

        It 'Should have Chocolatey key' {
            $result = Test-Prerequisites
            $result.Contains('Chocolatey') | Should -BeTrue
        }

        It 'Should have PowerShell7 key' {
            $result = Test-Prerequisites
            $result.Contains('PowerShell7') | Should -BeTrue
        }

        It 'Should have Winget key' {
            $result = Test-Prerequisites
            $result.Contains('Winget') | Should -BeTrue
        }

        It 'Should have DotNet key' {
            $result = Test-Prerequisites
            $result.Contains('DotNet') | Should -BeTrue
        }

        It 'Should have DotNetFramework key' {
            $result = Test-Prerequisites
            $result.Contains('DotNetFramework') | Should -BeTrue
        }

        It 'Should have Java key' {
            $result = Test-Prerequisites
            $result.Contains('Java') | Should -BeTrue
        }

        It 'Should have VCRedist key' {
            $result = Test-Prerequisites
            $result.Contains('VCRedist') | Should -BeTrue
        }

        It 'Each prerequisite should have Installed property' {
            $result = Test-Prerequisites
            foreach ($key in $result.Keys) {
                $result[$key].Contains('Installed') | Should -BeTrue -Because "$key should have Installed property"
            }
        }

        It 'Each prerequisite should have Version property' {
            $result = Test-Prerequisites
            foreach ($key in $result.Keys) {
                $result[$key].Contains('Version') | Should -BeTrue -Because "$key should have Version property"
            }
        }

        It 'Installed properties should be boolean' {
            $result = Test-Prerequisites
            foreach ($key in $result.Keys) {
                $result[$key].Installed | Should -BeOfType [bool] -Because "$key.Installed should be boolean"
            }
        }

        It 'Should complete within reasonable time' {
            $duration = Measure-Command { Test-Prerequisites }
            $duration.TotalSeconds | Should -BeLessThan 30
        }
    }

    Context 'Install-Chocolatey' {
        It 'Should have Force parameter' {
            $cmd = Get-Command Install-Chocolatey
            $cmd.Parameters.ContainsKey('Force') | Should -BeTrue
        }

        It 'Should return boolean or not throw when already installed' {
            # If Chocolatey is installed, should return true without action
            # If not installed, would attempt installation (requires admin)
            $chocoInstalled = $null -ne (Get-Command -Name 'choco' -ErrorAction SilentlyContinue)
            # Keep the verdict independent of how the real Chocolatey of this machine is set up
            Mock Test-ElevatedProcess { $false } -ModuleName ChocolateyTrust
            if ($chocoInstalled) {
                $result = Install-Chocolatey
                $result | Should -BeTrue
            }
        }

        It 'Should fail closed before running Chocolatey bootstrap when install script signature is invalid' {
            $previousChocolateyInstall = $env:ChocolateyInstall
            $env:ChocolateyInstall = Join-Path -Path $TestDrive -ChildPath 'ChocolateyInstall'
            $tempRoot = Join-Path -Path $TestDrive -ChildPath 'ChocolateyTemp'
            $script:ChocolateyBootstrapMarker = Join-Path -Path $TestDrive -ChildPath 'chocolatey-bootstrap-ran.txt'

            try {
                New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null

                # The install folder comes from the machine, not from the variable above: keep the
                # test away from the real one. Its trust check has its own tests.
                Mock Get-ChocolateyInstallFolder { $env:ChocolateyInstall } -ModuleName Prerequisites
                Mock Assert-ChocolateyDirectoryTrusted { } -ModuleName Prerequisites

                Mock Write-Status { } -ModuleName Prerequisites
                Mock Get-LocalizedString { return $Key } -ModuleName Prerequisites
                Mock Set-ExecutionPolicy { } -ModuleName Prerequisites
                Mock Test-CommandAvailable { return $false } -ModuleName Prerequisites -ParameterFilter { $Name -eq 'choco' }
                Mock Get-ShellFolder { return $tempRoot } -ModuleName Prerequisites -ParameterFilter { $FolderType -eq 'Temp' }
                Mock Get-DownloadSources {
                    return [pscustomobject]@{
                        prerequisites = [pscustomobject]@{
                            chocolatey = [pscustomobject]@{
                                downloadUrl       = 'https://community.chocolatey.org/api/v2/package/chocolatey'
                                expectedPublisher = 'Chocolatey Software'
                            }
                        }
                    }
                } -ModuleName Prerequisites
                Mock Invoke-WebRequest {
                    $packageRoot = Join-Path -Path $TestDrive -ChildPath "ChocoPackage_$([guid]::NewGuid().ToString('N'))"
                    $toolsRoot = Join-Path -Path $packageRoot -ChildPath 'tools'
                    New-Item -Path $toolsRoot -ItemType Directory -Force | Out-Null

                    $markerPath = $script:ChocolateyBootstrapMarker.Replace("'", "''")
                    Set-Content -Path (Join-Path -Path $toolsRoot -ChildPath 'chocolateyInstall.ps1') `
                        -Value "Set-Content -LiteralPath '$markerPath' -Value 'executed' -NoNewline" `
                        -NoNewline `
                        -Encoding UTF8

                    $zipPath = [System.IO.Path]::ChangeExtension($OutFile, '.zip')
                    Compress-Archive -Path (Join-Path -Path $packageRoot -ChildPath '*') -DestinationPath $zipPath -Force
                    Move-Item -Path $zipPath -Destination $OutFile -Force
                } -ModuleName Prerequisites
                Mock Test-InstallerSignature { return $false } -ModuleName Prerequisites -ParameterFilter {
                    $FilePath -like '*chocolateyInstall.ps1' -and $ExpectedPublisher -eq 'Chocolatey Software'
                }
                Mock Copy-Item { } -ModuleName Prerequisites
                Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites

                $thrown = $null
                try {
                    Install-Chocolatey -Force
                } catch {
                    $thrown = $_.Exception
                }

                $thrown | Should -Not -BeNullOrEmpty
                $thrown.GetType().Name | Should -Be 'InstallationException'
                $thrown.Message | Should -Match 'Chocolatey installation failed'
                Test-Path -Path $script:ChocolateyBootstrapMarker | Should -BeFalse
                Should -Invoke -CommandName Test-InstallerSignature -ModuleName Prerequisites -Times 1
                Should -Invoke -CommandName Copy-Item -ModuleName Prerequisites -Times 0
                Should -Invoke -CommandName Invoke-EnvironmentRefresh -ModuleName Prerequisites -Times 0
            } finally {
                if ($null -eq $previousChocolateyInstall) {
                    Remove-Item -Path Env:\ChocolateyInstall -ErrorAction SilentlyContinue
                } else {
                    $env:ChocolateyInstall = $previousChocolateyInstall
                }
            }
        }
    }

    Context 'Install-PowerShell7' {
        It 'Should have Force parameter' {
            $cmd = Get-Command Install-PowerShell7
            $cmd.Parameters.ContainsKey('Force') | Should -BeTrue
        }

        It 'Should return true if PS7+ already running' {
            if ($PSVersionTable.PSVersion.Major -ge 7) {
                # Whatever this PC has in Program Files, nothing may be installed here
                Mock Test-PowerShell7InProgramFiles { $true } -ModuleName Prerequisites
                $result = Install-PowerShell7
                $result | Should -BeTrue
            }
        }

        It 'Should not invoke msiexec when direct download checksum mismatches' {
            $tempRoot = Join-Path -Path $TestDrive -ChildPath 'PrerequisitesChecksum'
            New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null

            Mock Write-Status { } -ModuleName Prerequisites
            Mock Get-LocalizedString { return $Key } -ModuleName Prerequisites
            Mock Test-CommandAvailable { return $false } -ModuleName Prerequisites
            Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
            Mock Get-ShellFolder { return $tempRoot } -ModuleName Prerequisites -ParameterFilter { $FolderType -eq 'Temp' }
            Mock Get-DownloadSources {
                return [pscustomobject]@{
                    prerequisites = [pscustomobject]@{
                        powershell7 = [pscustomobject]@{
                            downloadUrl = 'https://example.test/PowerShell-7.4.0-win-x64.msi'
                            sha256      = '0' * 64
                        }
                    }
                }
            } -ModuleName Prerequisites
            Mock Invoke-WebRequest {
                [System.IO.File]::WriteAllText($OutFile, 'payload-with-wrong-hash')
            } -ModuleName Prerequisites
            Mock Invoke-ExternalProcess { return $true } -ModuleName Prerequisites

            $result = Install-PowerShell7 -Force

            $result | Should -BeFalse
            Should -Invoke -CommandName Invoke-ExternalProcess -ModuleName Prerequisites -Times 0 -ParameterFilter {
                $FilePath -eq 'msiexec.exe'
            }
            Test-Path -Path (Join-Path -Path $tempRoot -ChildPath 'PowerShell-7.4.0-win-x64.msi') | Should -BeFalse
        }
    }

    Context 'Install-DotNetRuntime' {
        It 'Should have Force parameter' {
            $cmd = Get-Command Install-DotNetRuntime
            $cmd.Parameters.ContainsKey('Force') | Should -BeTrue
        }

        It 'Should have CmdletBinding' {
            $cmd = Get-Command Install-DotNetRuntime
            $cmd.CmdletBinding | Should -BeTrue
        }
    }

    Context 'Install-VCRedist' {
        It 'Should have Force parameter' {
            $cmd = Get-Command Install-VCRedist
            $cmd.Parameters.ContainsKey('Force') | Should -BeTrue
        }
    }

    Context 'Install-JavaRuntime' {
        It 'Should have Force parameter' {
            $cmd = Get-Command Install-JavaRuntime
            $cmd.Parameters.ContainsKey('Force') | Should -BeTrue
        }
    }
}

Describe 'Prerequisites Integration Tests' {
    BeforeAll {
        # The Chocolatey of the machine must not decide what these tests see
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
    }

    Context 'Detection Consistency' {
        It 'Test-Prerequisites should be deterministic' {
            $first = Test-Prerequisites
            $second = Test-Prerequisites

            foreach ($key in $first.Keys) {
                $first[$key].Installed | Should -Be $second[$key].Installed -Because "$key detection should be consistent"
            }
        }
    }

    Context 'Environment Refresh' {
        It 'Environment refresh should not break PATH' {
            Invoke-EnvironmentRefresh
            $env:PATH | Should -Not -BeNullOrEmpty
            # PATH should contain at least some of the original entries
            $env:PATH.Length | Should -BeGreaterThan 10
        }

        It 'Multiple refreshes should be safe' {
            {
                Invoke-EnvironmentRefresh
                Invoke-EnvironmentRefresh
                Invoke-EnvironmentRefresh
            } | Should -Not -Throw
        }
    }

    Context 'PowerShell Version Detection' {
        It 'Should correctly detect PowerShell version' {
            $result = Test-Prerequisites
            $currentMajor = $PSVersionTable.PSVersion.Major

            if ($currentMajor -ge 7) {
                $result.PowerShell7.Installed | Should -BeTrue
            }
        }

        It 'Should report PowerShell version string' {
            $result = Test-Prerequisites
            $result.PowerShell7.Version | Should -Not -BeNullOrEmpty
            $result.PowerShell7.Version | Should -Match '\d+\.\d+'
        }
    }
}

Describe 'A choco that only the command gate finds' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $Name -eq 'choco' } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
    }

    It 'is installed by Install-Chocolatey, as when absent' {
        # The first step of the installation, so that nothing is downloaded
        Mock Set-ExecutionPolicy { throw 'installation reached' } -ModuleName Prerequisites
        Mock Invoke-WebRequest { throw 'nothing may be downloaded' } -ModuleName Prerequisites

        { Install-Chocolatey } | Should -Throw '*installation reached*'

        Should -Invoke Get-RunnableChocolatey -ModuleName Prerequisites -Times 1 -Exactly
        Should -Invoke Invoke-WebRequest -ModuleName Prerequisites -Times 0 -Exactly
    }

    It 'is not installed for Test-Prerequisites' {
        $result = Test-Prerequisites

        $result.Chocolatey.Installed | Should -BeFalse
        $result.Chocolatey.Refused | Should -BeFalse
        $result.Chocolatey.Version | Should -Be 'Not installed'
    }
}

Describe 'Native commands that write on the error stream' {
    BeforeAll {
        $script:Repository = Split-Path $PSScriptRoot -Parent
        $script:Stubs = Join-Path $TestDrive 'native'
        foreach ($name in 'works', 'fails', 'none', 'late') {
            New-Item -ItemType Directory -Path (Join-Path $script:Stubs $name) -Force | Out-Null
        }
        Set-Content -LiteralPath (Join-Path $script:Stubs 'works\java.cmd') -Encoding Ascii -Value '@echo off',
            'echo openjdk version "21.0.1" 1>&2', 'echo. 1>&2', 'echo OpenJDK Runtime 1>&2', 'exit /b 0'
        Set-Content -LiteralPath (Join-Path $script:Stubs 'fails\java.cmd') -Encoding Ascii -Value '@echo off',
            'echo java is broken 1>&2', 'exit /b 1'
        Set-Content -LiteralPath (Join-Path $script:Stubs 'late\winforge-late.cmd') -Encoding Ascii -Value '@echo found'

        # Run with -File, so that the modules see the preference, as in a deployment
        $script:Child = Join-Path $script:Stubs 'child.ps1'
        Set-Content -LiteralPath $script:Child -Encoding UTF8 -Value @'
param($Repository, $Stubs, $Mode)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$originalPath = $env:Path
try {
    Import-Module (Join-Path $Repository 'Core\Localization.psm1') -Force
    Initialize-Localization -Locale 'en'
    Import-Module (Join-Path $Repository 'Core\Core.psm1') -Force
    Import-Module (Join-Path $Repository 'Modules\Prerequisites.psm1') -Force

    # Nothing is installed, and the stubs stay on PATH
    & (Get-Module Prerequisites) {
        function script:Invoke-EnvironmentRefresh { }
        function script:Test-CommandAvailable { $false }
        function script:Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } }
        function script:Invoke-ExternalProcess { throw 'nothing may be installed' }
        function script:Get-PowerShell7ExecutablePath { Join-Path ([Environment]::SystemDirectory) 'cmd.exe' }
        function script:Install-Chocolatey { $true }
        function script:Install-PowerShell7 { $true }
    }
    foreach ($module in Get-Module ChocolateyTrust -All) { & $module { function script:Test-ElevatedProcess { $false } } } # Said not elevated: the stubs are scripts, which an elevated session never runs

    # PATH is looked up at each call, also after the session failed to find a command
    $missingFirst = -not (Get-Command winforge-late -ErrorAction SilentlyContinue)
    try { & winforge-late } catch { $missingFirst = $missingFirst -and $true }
    $env:Path = "$originalPath;$(Join-Path $Stubs 'late')"
    $foundLater = & winforge-late

    $env:Path = "$(Join-Path $Stubs $Mode);$([Environment]::SystemDirectory)"
    $installed = Install-JavaRuntime 6>$null
    $status = Test-Prerequisites 6>$null
    $summary = @(Start-PrerequisitesInstallation -ToolsOnly 6>&1 | ForEach-Object { "$_" }) -join "`n"

    $missingCommand = $false
    try { $null = Invoke-NativeCommandUtf8 -FilePath 'winforge-no-such-command' } catch { $missingCommand = $true }
    $output = if ($Mode -eq 'none') { '' } else { (Invoke-NativeCommandUtf8 -FilePath 'java').Output }

    'RESULT:' + (@{
            Installed = $installed; Java = $status.Java.Installed; JavaVersion = [string]$status.Java.Version
            MissingFirst = $missingFirst; FoundLater = [string]$foundLater; MissingThrows = $missingCommand
            Output = $output; Preference = [string]$ErrorActionPreference; Summary = $summary
            PowerShell7 = $status.PowerShell7.Installed; PowerShell7Version = $status.PowerShell7.Version
            HostMajor = $PSVersionTable.PSVersion.Major
        } | ConvertTo-Json -Compress)
} finally {
    $env:Path = $originalPath
}
'@

        function Invoke-Child($Shell, $Mode) {
            $lines = & $Shell -NoProfile -ExecutionPolicy Bypass -File $script:Child $script:Repository $script:Stubs $Mode
            $line = @($lines | Where-Object { "$_".StartsWith('RESULT:') })
            if ($line.Count -ne 1) { throw "The child gave no result: $($lines -join ' | ')" }
            $line[0].Substring(7) | ConvertFrom-Json
        }
    }

    It 'Detects Java that writes its version on the error stream (<_>)' -ForEach 'powershell', 'pwsh' {
        $result = Invoke-Child $_ 'works'

        $result.Installed | Should -BeTrue
        $result.Java | Should -BeTrue
        $result.JavaVersion | Should -Be 'openjdk version "21.0.1" '.TrimEnd()
        $result.Preference | Should -Be 'Stop'
        $result.Output | Should -Match 'OpenJDK Runtime'
        $result.Output | Should -Not -Match 'RemoteException|NativeCommandError'
        $result.MissingThrows | Should -BeTrue
    }

    It 'Does not take a Java that fails, or none, for an installed one (<Shell>, <Mode>)' -ForEach @(
        @{ Shell = 'powershell'; Mode = 'fails' }, @{ Shell = 'pwsh'; Mode = 'fails' }
        @{ Shell = 'powershell'; Mode = 'none' }, @{ Shell = 'pwsh'; Mode = 'none' }
    ) {
        $result = Invoke-Child $Shell $Mode

        $result.Installed | Should -BeFalse
        $result.Java | Should -BeFalse
    }

    It 'Finds a command added to PATH after it was not found (<_>)' -ForEach 'powershell', 'pwsh' {
        $result = Invoke-Child $_ 'works'

        $result.MissingFirst | Should -BeTrue
        $result.FoundLater | Should -Be 'found'
    }

    It 'Reports the installed PowerShell 7 to a Windows PowerShell session' {
        $result = Invoke-Child 'powershell' 'works'
        $expected = (Get-Item (Join-Path ([Environment]::SystemDirectory) 'cmd.exe')).VersionInfo.ProductMajorPart

        $result.PowerShell7 | Should -BeTrue
        $result.PowerShell7Version | Should -Match "^$expected\.\d+\.\d+$"
        $result.Summary | Should -Match "\[OK\] PowerShell7 : $expected\.\d+\.\d+ \(this session runs Windows PowerShell 5\.1"
        $result.Summary | Should -Not -Match '\[MISSING\] PowerShell7'
    }

    It 'Reports its own version from PowerShell 7' {
        $result = Invoke-Child 'pwsh' 'works'

        $result.PowerShell7Version | Should -Match "^$($result.HostMajor)\."
        $result.Summary | Should -Not -Match 'this session runs Windows PowerShell'
    }
}

Describe 'Environment refresh cost' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    }

    It 'Does not list every command of the machine' {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Update-EnvironmentPath { $true } -ModuleName Prerequisites
        Mock Get-Command { } -ModuleName Prerequisites
        $originalPath = $env:Path

        try {
            Invoke-EnvironmentRefresh
        } finally {
            $env:Path = $originalPath
        }

        Should -Invoke Get-Command -ModuleName Prerequisites -Times 0 -Exactly
    }
}

Describe 'A .NET runtime stored with one source only' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco.exe'; Refusal = $null } } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
    }

    It 'is installed with <Key> alone' -ForEach @(
        @{ Key = 'Winget'; Program = 'winget' }
        @{ Key = 'Chocolatey'; Program = 'choco.exe' }
    ) {
        $path = Join-Path $TestDrive "runtimes $Key.json"
        @{ Applications = @{ Fixture = @{ Name = 'Fixture'; Tags = @('runtime-base', 'dotnet'); DefaultRequired = $true; Sources = @{ $Key = 'Fixture.Id' } } } } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
        InModuleScope Prerequisites -Parameters @{ Path = $path } {
            param($Path)
            $script:ApplicationDatabasePath = $Path
        }

        Install-DotNetRuntime | Should -BeTrue

        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $FilePath -eq $Program }
    }

    AfterAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    }
}

Describe 'The restart notice of PowerShell 7' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
    }

    It 'is written by a forced installation only in a Windows PowerShell session' {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $true } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
        Mock Get-LogString { $Key } -ModuleName Prerequisites

        Install-PowerShell7 -Force | Should -BeTrue

        $expected = [int]($PSVersionTable.PSVersion.Major -lt 7)
        Should -Invoke Write-Status -ModuleName Prerequisites -Times $expected -Exactly -ParameterFilter { $Message -eq 'prerequisites.powershell.restart_required' }
    }
}

Describe 'Install-Chocolatey and the temporary folder of the process' {
    BeforeAll {
        $script:TemporaryNames = @('TEMP', 'TMP')
    }

    BeforeEach {
        $script:SavedEnvironment = @{}
        foreach ($name in $script:TemporaryNames + @('ChocolateyInstall', 'Path')) {
            $script:SavedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }

        $caseRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $caseRoot 'chocolatey'
        $script:StagingRoot = Join-Path $caseRoot 'staging'
        $script:PackageSource = Join-Path $caseRoot 'package'
        $script:OtherTemporary = Join-Path $caseRoot 'other'
        $script:SetupMarker = Join-Path $caseRoot 'setup-ran.txt'
        New-Item -ItemType Directory -Path $script:StagingRoot, (Join-Path $script:PackageSource 'tools') | Out-Null

        # A setup that reloads the environment from the registry changes these two variables
        $script:SetupLines = @(
            "Set-Content -LiteralPath '$($script:SetupMarker.Replace("'", "''"))' -Value 'executed'"
            "`$env:TEMP = '$($script:OtherTemporary.Replace("'", "''"))'"
            "`$env:TMP = '$($script:OtherTemporary.Replace("'", "''"))'"
        )

        # Nothing of this PC is read or written: no machine PATH, folder, policy or download
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Set-ExecutionPolicy { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Get-ChocolateyInstallFolder { $script:InstallRoot } -ModuleName Prerequisites
        Mock Assert-ChocolateyDirectoryTrusted { } -ModuleName Prerequisites
        Mock New-ChocolateyDirectory { } -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { $script:StagingRoot } -ModuleName Prerequisites
        Mock Remove-ProtectedStagingDirectory { } -ModuleName Prerequisites
        Mock Add-ChocolateyToMachinePath { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Copy-Item { } -ModuleName Prerequisites
        Mock Test-InstallerSignature { $true } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{
                prerequisites = [pscustomobject]@{
                    chocolatey = [pscustomobject]@{
                        downloadUrl       = 'https://example.test/chocolatey'
                        expectedPublisher = 'Chocolatey Software'
                    }
                }
            }
        } -ModuleName Prerequisites
        Mock Invoke-WebRequest {
            Set-Content -LiteralPath (Join-Path $script:PackageSource 'tools\chocolateyInstall.ps1') -Value $script:SetupLines
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::CreateFromDirectory($script:PackageSource, $OutFile)
        } -ModuleName Prerequisites
    }

    AfterEach {
        foreach ($name in $script:SavedEnvironment.Keys) {
            if ($null -eq $script:SavedEnvironment[$name]) {
                Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
            } else {
                [Environment]::SetEnvironmentVariable($name, $script:SavedEnvironment[$name], 'Process')
            }
        }
    }

    It 'Should give TEMP and TMP their former values after the setup of Chocolatey' {
        $env:TEMP = $script:StagingRoot
        $env:TMP = $script:InstallRoot

        $null = Install-Chocolatey -Force

        $script:SetupMarker | Should -Exist
        $env:TEMP | Should -BeExactly $script:StagingRoot
        $env:TMP | Should -BeExactly $script:InstallRoot
    }

    It 'Should put TEMP and TMP back when the setup of Chocolatey throws, and report the error' {
        $script:SetupLines += "throw 'setup stopped here'"
        $env:TEMP = $script:StagingRoot
        $env:TMP = $script:InstallRoot

        { Install-Chocolatey -Force } | Should -Throw -ExpectedMessage '*setup stopped here*'

        $script:SetupMarker | Should -Exist
        $env:TEMP | Should -BeExactly $script:StagingRoot
        $env:TMP | Should -BeExactly $script:InstallRoot
    }

    It 'Should leave unset a variable that was not set before the setup of Chocolatey' {
        # TEMP stays set: the process still has a temporary folder meanwhile
        Remove-Item -LiteralPath Env:\TMP -ErrorAction SilentlyContinue

        $null = Install-Chocolatey -Force

        $script:SetupMarker | Should -Exist
        Test-Path -LiteralPath Env:\TMP | Should -BeFalse
    }
}

Describe 'A program that does not end' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1') -Force
        $script:ShellPath = (Get-Process -Id $PID).Path
        # Sleeps long enough to outlast every limit used here, and short enough to leave nothing
        $script:TreeScript = Join-Path $TestDrive 'tree.ps1'
        [System.IO.File]::WriteAllText($script:TreeScript, @'
param([int]$Depth, [string]$Folder, [int]$ExitCode = -1)
$me = [System.Diagnostics.Process]::GetCurrentProcess()
[System.IO.File]::WriteAllText("$Folder\$Depth.tmp", "$PID $($me.StartTime.Ticks)")
[System.IO.File]::Move("$Folder\$Depth.tmp", "$Folder\$Depth.id")
if ($Depth -gt 1) {
    $start = [System.Diagnostics.ProcessStartInfo]::new($me.MainModule.FileName,
        "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Depth $($Depth - 1) -Folder `"$Folder`"")
    $start.UseShellExecute = $false
    $null = [System.Diagnostics.Process]::Start($start)
}
if ($ExitCode -ge 0) {
    while (-not (Test-Path "$Folder\$($Depth - 1).id")) { [System.Threading.Thread]::Sleep(100) }
    exit $ExitCode
}
[System.Threading.Thread]::Sleep(45000)
'@)

        function script:Get-TreeArgumentList {
            param([int]$Depth, [string]$Folder, [int]$ExitCode = -1)
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:TreeScript`"",
            '-Depth', $Depth, '-Folder', "`"$Folder`"", '-ExitCode', $ExitCode
        }

        # Only the very processes of the tree: the start time tells an id used again apart
        function script:Get-TreeProcess {
            param([string]$Folder)
            foreach ($file in Get-ChildItem -LiteralPath $Folder -Filter '*.id') {
                $id, $ticks = (Get-Content -LiteralPath $file.FullName -Raw) -split ' '
                $process = Get-Process -Id $id -ErrorAction SilentlyContinue
                if ($process -and $process.StartTime.Ticks -eq [long]$ticks) { $process }
            }
        }

        function script:Start-Sleeper {
            $start = [System.Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\PING.EXE", '-n 45 127.0.0.1')
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            [System.Diagnostics.Process]::Start($start)
        }
    }

    BeforeEach {
        $script:Messages = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status { $script:Messages.Add("$Level|$Message") } -ModuleName Prerequisites
        $script:Folder = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
    }

    AfterEach {
        Get-TreeProcess -Folder $script:Folder | ForEach-Object { $_.Kill() }
    }

    It 'is stopped at the limit with its child and grandchild, and named in a warning' {
        # cmd, cmd and ping start in milliseconds, also on a loaded machine
        $marker = Get-Random -Minimum 100000 -Maximum 999999
        $root = Join-Path $script:Folder "root-$marker.cmd"
        $started = Join-Path $script:Folder 'grandchild-started'
        [System.IO.File]::WriteAllText($root, "@cmd /c `"%~dp0child-$marker.cmd`"`r`n")
        [System.IO.File]::WriteAllText((Join-Path $script:Folder "child-$marker.cmd"),
            "@echo.>`"$started`"`r`n@ping -n 45 -w $marker 127.0.0.1 >nul`r`n")
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $result = InModuleScope Prerequisites -Parameters @{ Script = $root } {
                Invoke-ExternalProcess -FilePath $env:ComSpec -ArgumentList '/c', "`"$Script`"" -TimeoutSeconds 8
            }

            $result | Should -BeFalse
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 35
            $started | Should -Exist
            [System.Threading.Thread]::Sleep(500)
            @(Get-CimInstance -ClassName Win32_Process | Where-Object { $_.CommandLine -match "$marker" }).Count | Should -Be 0
            @($script:Messages -match '^Warning\|cmd\.exe did not end within 1 minutes and was stopped').Count | Should -Be 1
        } finally {
            Get-CimInstance -ClassName Win32_Process | Where-Object { $_.CommandLine -match "$marker" } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'says that it could not be stopped completely when the list of processes cannot be read' {
        Mock Get-CimInstance { throw 'no list' } -ModuleName Prerequisites

        $result = InModuleScope Prerequisites {
            Invoke-ExternalProcess -FilePath "$env:SystemRoot\System32\PING.EXE" -ArgumentList '-n', '45', '127.0.0.1' -TimeoutSeconds 1
        }

        $result | Should -BeFalse
        @($script:Messages -match '^Warning\|PING\.EXE did not end within 1 minutes and could not be stopped completely').Count | Should -Be 1
        Should -Invoke Get-CimInstance -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $OperationTimeoutSec -eq 30 }
    }

    It 'leaves alone a child whose start is later than now' {
        $started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $started.Add((Start-Sleeper))
            [System.Threading.Thread]::Sleep(100)
            $started.Add((Start-Sleeper))
            $script:Listed = [pscustomobject]@{ ProcessId = $started[1].Id; CreationDate = $started[1].StartTime }
            # As after the clock was set back
            $script:Now = $started[0].StartTime.AddMilliseconds(20)
            Mock Get-Date { $script:Now } -ModuleName Prerequisites
            Mock Get-CimInstance { $script:Listed } -ModuleName Prerequisites

            $complete = InModuleScope Prerequisites -Parameters @{ Root = $started[0] } { Stop-ProcessTree -Process $Root }

            $complete | Should -BeTrue
            $started[1].WaitForExit(500) | Should -BeFalse
        } finally {
            $started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'starts again a program that found another installation running' {
        $program = Join-Path $script:Folder 'busy.cmd'
        [System.IO.File]::WriteAllText($program, "@if exist `"%~dp0ran`" exit /b 0`r`n@echo.>`"%~dp0ran`"`r`n@exit /b 1618`r`n")
        Mock Start-Sleep { } -ModuleName InstallationMethods
        Mock Write-Status { } -ModuleName InstallationMethods

        InModuleScope Prerequisites -Parameters @{ Path = $program } {
            Invoke-ExternalProcess -FilePath $Path -ArgumentList 'install' -TimeoutSeconds 30
        } | Should -BeTrue

        Should -Invoke Start-Sleep -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'gives <Expected> for exit code <Code> with a limit' -ForEach @(
        @{ Code = 0; Expected = $true }
        @{ Code = 3; Expected = $false }
    ) {
        InModuleScope Prerequisites -Parameters @{ Code = $Code } {
            Invoke-ExternalProcess -FilePath $env:ComSpec -ArgumentList '/c', "exit $Code" -TimeoutSeconds 30
        } | Should -Be $Expected
    }

    It 'does not wait for a program left running, and does not stop it' {
        $arguments = Get-TreeArgumentList -Depth 2 -Folder $script:Folder -ExitCode 0
        $watch = [System.Diagnostics.Stopwatch]::StartNew()

        $result = InModuleScope Prerequisites -Parameters @{ Path = $script:ShellPath; Arguments = $arguments } {
            Invoke-ExternalProcess -FilePath $Path -ArgumentList $Arguments -TimeoutSeconds 40
        }

        $result | Should -BeTrue
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 35
        @(Get-TreeProcess -Folder $script:Folder).Count | Should -Be 1
    }

    It 'leaves alone a process that the list gives as a child but <Case>' -ForEach @(
        @{ Case = 'is older than its parent'; BystanderFirst = $true; Shift = 0 }
        @{ Case = 'started at another time'; BystanderFirst = $false; Shift = 1 }
    ) {
        $started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $started.Add((Start-Sleeper))
            [System.Threading.Thread]::Sleep(50)
            $started.Add((Start-Sleeper))
            $bystander, $root = if ($BystanderFirst) { $started[0], $started[1] } else { $started[1], $started[0] }
            $script:RootFilter = "ParentProcessId=$($root.Id)"
            $script:Listed = [pscustomobject]@{ ProcessId = $bystander.Id; CreationDate = $bystander.StartTime.AddSeconds($Shift) }
            Mock Get-CimInstance { if ($Filter -eq $script:RootFilter) { $script:Listed } } -ModuleName Prerequisites

            InModuleScope Prerequisites -Parameters @{ Root = $root } { Stop-ProcessTree -Process $Root } | Should -BeTrue

            $root.WaitForExit(5000) | Should -BeTrue
            $bystander.WaitForExit(500) | Should -BeFalse
            Should -Invoke Get-CimInstance -ModuleName Prerequisites -Times 1 -Exactly
        } finally {
            $started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'ends on a circle in the list of processes' {
        $started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try {
            $started.Add((Start-Sleeper))
            [System.Threading.Thread]::Sleep(50)
            $started.Add((Start-Sleeper))
            $script:Circle = @{}
            foreach ($pair in @(@(0, 1), @(1, 0))) {
                $script:Circle["ParentProcessId=$($started[$pair[0]].Id)"] = [pscustomobject]@{
                    ProcessId = $started[$pair[1]].Id; CreationDate = $started[$pair[1]].StartTime }
            }
            $script:Listings = 0
            # Stops answering after a while, so that a walk that goes round fails instead of hanging
            Mock Get-CimInstance { $script:Listings++; if ($script:Listings -le 10) { $script:Circle[$Filter] } } -ModuleName Prerequisites

            InModuleScope Prerequisites -Parameters @{ Root = $started[0] } { Stop-ProcessTree -Process $Root }

            $started[0].WaitForExit(5000) | Should -BeTrue
            $started[1].WaitForExit(5000) | Should -BeTrue
            $script:Listings | Should -Be 2
        } finally {
            $started | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() }
        }
    }

    It 'gives way to the MSI when it is the Chocolatey of PowerShell 7, as SYSTEM' {
        $script:NeverEnds = Join-Path $script:Folder 'choco.cmd'
        [System.IO.File]::WriteAllText($script:NeverEnds, "@echo off`r`necho.>>`"%~dp0starts`"`r`nping -n 30 127.0.0.1 >nul`r`n")
        $script:Present = $false
        Mock Test-SystemAccount { $true } -ModuleName Prerequisites
        Mock Test-WinGetByNameAllowed { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $script:NeverEnds; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-PrerequisiteTimeout { if ($Operation -eq 'PowerShell7Chocolatey') { 3 } else { 60 } } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $script:Present } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = 'SKIP_VALIDATION' } } }
        } -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { $script:Folder } -ModuleName Prerequisites
        Mock Remove-ProtectedStagingDirectory { } -ModuleName Prerequisites
        Mock Invoke-WebRequest { } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess { $script:Present = $true; $true } -ModuleName Prerequisites -ParameterFilter { $FilePath -eq 'msiexec.exe' }

        Install-PowerShell7 | Should -BeTrue

        @($script:Messages -match '^Warning\|choco\.cmd did not end within 1 minutes').Count | Should -Be 1
        Should -Invoke Invoke-ExternalProcess -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $FilePath -eq 'msiexec.exe' }
        @(Get-Content -LiteralPath (Join-Path $script:Folder 'starts')).Count | Should -Be 1
    }

    It 'is given a limit by every Install function' {
        $path = Join-Path $PSScriptRoot '..\Modules\Prerequisites.psm1'
        $tree = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $functions = $tree.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -like 'Install-*' }, $true)
        $calls = @(foreach ($function in $functions) {
                $function.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -eq 'Invoke-ExternalProcess' }, $true)
            })

        $calls.Count | Should -BeGreaterThan 0
        $limit = '-TimeoutSeconds \(Get-PrerequisiteTimeout -Operation '
        @($calls | Where-Object { $_.Extent.Text -notmatch $limit }) | Should -BeNullOrEmpty
        $short = @($calls | Where-Object { $_.Extent.Text -match "$($limit)PowerShell7Chocolatey\)" })
        $short.Count | Should -Be 1
        $short[0].Extent.Text | Should -Match '-FilePath \$choco '
    }
}
