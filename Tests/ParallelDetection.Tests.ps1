<#
.SYNOPSIS
    Pester tests for ParallelDetection module

.DESCRIPTION
    Comprehensive unit tests for WinForge ParallelDetection v3.5.0
    Tests parallel application detection methods

.NOTES
    Author: Julien Bombled
    Version: 3.5.0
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
    # Import modules under test
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\Modules'
    $script:ParallelDetectionPath = Join-Path $script:ModuleRoot 'ParallelDetection.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Core first
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    # Import ParallelDetection
    Import-Module $script:ParallelDetectionPath -Force -ErrorAction Stop
}

Describe 'ParallelDetection Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:ParallelDetectionPath -Force } | Should -Not -Throw
        }

        It 'Should export Test-AppInstalledParallel function' {
            Get-Command Test-AppInstalledParallel -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-RegistryDetection function' {
            Get-Command Test-RegistryDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-FileDetection function' {
            Get-Command Test-FileDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-CommandDetection function' {
            Get-Command Test-CommandDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-WindowsFeatureDetection function' {
            Get-Command Test-WindowsFeatureDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-WindowsCapabilityDetection function' {
            Get-Command Test-WindowsCapabilityDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-StoreAppDetection function' {
            Get-Command Test-StoreAppDetection -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Test-AppInstalledParallel - Basic Functionality' {
        It 'Should require App parameter' {
            { Test-AppInstalledParallel -App $null } | Should -Throw
        }

        It 'Should accept App object with Detection property' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = 'C:\NonExistent\Path\test.exe'
            }
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Detection = $detection
            }
            $result = Test-AppInstalledParallel -App $app
            $result | Should -BeOfType [bool]
        }

        It 'Should return false for non-existent file detection' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = 'C:\NonExistent\Path\app12345.exe'
            }
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Detection = $detection
            }
            $result = Test-AppInstalledParallel -App $app
            $result | Should -BeFalse
        }

        It 'Should return boolean for app without Detection config' {
            $app = [PSCustomObject]@{
                Name = 'NonExistentApp12345XYZ'
                Detection = $null
            }
            $result = Test-AppInstalledParallel -App $app
            $result | Should -BeOfType [bool]
        }
    }

    Context 'Test-RegistryDetection' {
        It 'Should return false for non-existent registry key' {
            $detection = [PSCustomObject]@{
                Method = 'Registry'
                Path = 'HKLM:\SOFTWARE\NonExistentKey12345'
            }
            $result = Test-RegistryDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should return true for existing registry key' {
            $detection = [PSCustomObject]@{
                Method = 'Registry'
                Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion'
            }
            $result = Test-RegistryDetection -Detection $detection
            $result | Should -BeTrue
        }

        It 'Should return false when Path property is missing' {
            $detection = [PSCustomObject]@{
                Method = 'Registry'
            }
            $result = Test-RegistryDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should return false for a sensitive hive outside the allowlist (I5)' {
            $detection = [PSCustomObject]@{
                Method = 'Registry'
                Path = 'HKLM:\SYSTEM\CurrentControlSet\Services'
            }
            # Blocked by the shared registry guard before any existence check.
            $result = Test-RegistryDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should block path traversal attempts' {
            $detection = [PSCustomObject]@{
                Method = 'Registry'
                Path = 'HKLM:\SOFTWARE\..\Windows'
            }
            $result = Test-RegistryDetection -Detection $detection
            $result | Should -BeFalse
        }
    }

    Context 'Test-FileDetection' {
        It 'Should return false for non-existent file' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = 'C:\NonExistent\Path\file12345.exe'
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should return true for existing file' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = "$env:SystemRoot\System32\notepad.exe"
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeTrue
        }

        It 'Should expand environment variables in path' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = '%SystemRoot%\System32\notepad.exe'
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeTrue
        }

        It 'Should handle wildcard paths' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = "$env:SystemRoot\System32\note*.exe"
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeTrue
        }

        It 'Should block path traversal attempts' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = 'C:\Windows\..\Windows\System32\notepad.exe'
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should return false when Path is missing' {
            $detection = [PSCustomObject]@{
                Method = 'File'
            }
            $result = Test-FileDetection -Detection $detection
            $result | Should -BeFalse
        }
    }

    Context 'Test-CommandDetection' {
        # Note: The module has a whitelist of allowed executables (java, dotnet, python, node, git, docker, etc.)
        # cmd and powershell are NOT in the whitelist for security reasons

        It 'Should return false for non-whitelisted command' {
            $detection = [PSCustomObject]@{
                Method = 'Command'
                Command = 'cmd'
            }
            $result = Test-CommandDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should return false for non-existent command' {
            $detection = [PSCustomObject]@{
                Method = 'Command'
                Command = 'nonexistentcommand12345xyz'
            }
            $result = Test-CommandDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should accept whitelisted commands like git' {
            $detection = [PSCustomObject]@{
                Method = 'Command'
                Command = 'git --version'
            }
            # Will be true if git is installed, false otherwise
            $result = Test-CommandDetection -Detection $detection
            $result | Should -BeOfType [bool]
        }

        It 'Should return false for a whitelisted command with dangerous arguments (I4)' {
            $detection = [PSCustomObject]@{
                Method = 'Command'
                Command = 'git ; calc'
            }
            # git is whitelisted, but the injected ';' must be blocked before execution.
            $result = Test-CommandDetection -Detection $detection
            $result | Should -BeFalse
        }
    }

    Context 'Test-WindowsFeatureDetection' {
        It 'Should handle Windows Sandbox feature' {
            $detection = [PSCustomObject]@{
                Method = 'WindowsFeature'
                Feature = 'Containers-DisposableClientVM'
            }
            $result = Test-WindowsFeatureDetection -Detection $detection
            $result | Should -BeOfType [bool]
        }

        It 'Should return false for non-existent feature' {
            $detection = [PSCustomObject]@{
                Method = 'WindowsFeature'
                Feature = 'NonExistentFeature12345'
            }
            $result = Test-WindowsFeatureDetection -Detection $detection
            $result | Should -BeFalse
        }
    }

    Context 'Test-WindowsCapabilityDetection' {
        It 'Should handle OpenSSH capability' {
            $detection = [PSCustomObject]@{
                Method = 'WindowsCapability'
                Capability = 'OpenSSH.Client'
            }
            $result = Test-WindowsCapabilityDetection -Detection $detection
            $result | Should -BeOfType [bool]
        }

        It 'Should return false for non-existent capability' {
            $detection = [PSCustomObject]@{
                Method = 'WindowsCapability'
                Capability = 'NonExistentCapability12345'
            }
            $result = Test-WindowsCapabilityDetection -Detection $detection
            $result | Should -BeFalse
        }

        It 'Should detect an installed capability via the -Name filter (I6)' {
            Mock Get-WindowsCapability {
                [PSCustomObject]@{ Name = 'OpenSSH.Client~~~~0.0.1.0'; State = 'Installed' }
            } -ModuleName ParallelDetection
            $detection = [PSCustomObject]@{
                Method = 'WindowsCapability'
                Capability = 'OpenSSH.Client'
            }
            Test-WindowsCapabilityDetection -Detection $detection | Should -BeTrue
            Should -Invoke -CommandName Get-WindowsCapability -ModuleName ParallelDetection -Times 1
        }
    }

    Context 'Test-StoreAppDetection' {
        It 'Should return boolean for Store app detection' {
            $app = [PSCustomObject]@{
                Name = 'Microsoft Store'
                Sources = [PSCustomObject]@{
                    Store = '9WZDNCRFJBMP'
                }
                Detection = [PSCustomObject]@{
                    Method = 'StoreApp'
                    PackageName = 'Microsoft.WindowsStore'
                }
            }
            $result = Test-StoreAppDetection -App $app
            $result | Should -BeOfType [bool]
        }

        It 'Should use WingetListCache when provided' {
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Sources = [PSCustomObject]@{
                    Store = 'TestStoreId'
                }
                Detection = [PSCustomObject]@{
                    Method = 'StoreApp'
                    PackageName = 'Test.Package'
                }
            }
            $cache = 'Test.Package 1.0.0 installed'
            $result = Test-StoreAppDetection -App $app -WingetListCache $cache
            $result | Should -BeTrue
        }
    }

    Context 'Special App Detection' {
        It 'Should detect PowerToys if installed' {
            $detection = [PSCustomObject]@{
                Method = 'File'
                Path = "${env:ProgramFiles}\PowerToys\PowerToys.exe"
            }
            $app = [PSCustomObject]@{
                Name = 'Microsoft PowerToys'
                Detection = $detection
            }
            $result = Test-AppInstalledParallel -App $app
            $result | Should -BeOfType [bool]
        }

        It 'Should detect Quick Assist if installed' {
            $detection = [PSCustomObject]@{
                Method = 'StoreApp'
                PackageName = 'MicrosoftCorporationII.QuickAssist'
            }
            $app = [PSCustomObject]@{
                Name = 'Microsoft Quick Assist'
                Detection = $detection
            }
            $result = Test-AppInstalledParallel -App $app
            $result | Should -BeOfType [bool]
        }
    }

    Context 'WingetListCache Parameter' {
        It 'Should accept WingetListCache parameter' {
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Detection = $null
            }
            $cache = 'TestApp 1.0.0'
            $result = Test-AppInstalledParallel -App $app -WingetListCache $cache
            $result | Should -BeOfType [bool]
        }

        It 'Should use cache for detection when provided' {
            $app = [PSCustomObject]@{
                Name = 'CachedTestApp'
                Detection = $null
            }
            $cache = 'CachedTestApp 2.0.0 matched'
            $result = Test-AppInstalledParallel -App $app -WingetListCache $cache
            # Should find match in cache
            $result | Should -BeTrue
        }

        It 'Should return false when app not in cache' {
            $app = [PSCustomObject]@{
                Name = 'NotInCacheApp12345'
                Detection = $null
            }
            $cache = 'OtherApp 1.0.0'
            $result = Test-AppInstalledParallel -App $app -WingetListCache $cache
            $result | Should -BeFalse
        }
    }
}

Describe 'ParallelDetection - alternate detection paths' {
    It 'detects a File alternate through the dispatch' {
        $app = [PSCustomObject]@{ Name = 'AltFixture'; Detection = [PSCustomObject]@{
            Method = 'File'; Path = 'C:\NonExistent\primary.exe'; AlternatePaths = @('%SystemRoot%\System32\notepad.exe') } }
        Test-AppInstalledParallel -App $app | Should -BeTrue
    }

    It 'detects a Registry alternate through the dispatch' {
        $app = [PSCustomObject]@{ Name = 'AltFixture'; Detection = [PSCustomObject]@{
            Method = 'Registry'; Path = 'HKLM:\SOFTWARE\NonExistent-7f3a'
            AlternatePaths = @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion') } }
        Test-AppInstalledParallel -App $app | Should -BeTrue
    }
}

Describe 'ParallelDetection - identity matching' {
    BeforeAll {
        $script:SavedChocolatey = $env:ChocolateyInstall
        $env:ChocolateyInstall = Join-Path $TestDrive 'choco'
        $script:ChatFixture = [PSCustomObject]@{
            Name = 'ChatGPT'
            Sources = [PSCustomObject]@{ Winget = 'OpenAI.ChatGPT' }
            Detection = [PSCustomObject]@{ Method = 'StoreApp'; PackageName = 'OpenAI.Codex' }
        }
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedChocolatey
    }

    It 'does not take the winget id of the CLI for the AppX package' {
        Test-AppInstalledParallel -App $script:ChatFixture -WingetListCache 'Codex CLI  OpenAI.Codex  0.9.0' | Should -BeFalse
    }

    It 'recognises the AppX package in the winget list' {
        Test-AppInstalledParallel -App $script:ChatFixture -WingetListCache 'ChatGPT  MSIX\OpenAI.Codex_1.0_x64__abc  1.0' | Should -BeTrue
    }

    It 'does not recognise a name by a part of it when there is no rule' {
        $app = [PSCustomObject]@{ Name = 'Winforge'; Detection = $null }
        $list = "Logi Winforge HUB  Vendor.Hub  1.0`nWinforge Fixture Suite  Vendor.Suite  2.0"
        Test-AppInstalledParallel -App $app -WingetListCache $list | Should -BeFalse
    }

    It 'overrides a negative rule with the exact winget id' {
        $app = [PSCustomObject]@{
            Name = 'Acme'
            Sources = [PSCustomObject]@{ Winget = 'Acme.Tool' }
            Detection = [PSCustomObject]@{ Method = 'File'; Path = (Join-Path $TestDrive 'absent.exe') }
        }
        Test-AppInstalledParallel -App $app -WingetListCache 'Acme  Acme.Tool  1.0' | Should -BeTrue
    }
}

Describe 'ParallelDetection - registry minimum value' {
    It '<Case>: <Expected>' -ForEach @(
        @{ Case = 'equal'; Value = 'CurrentMajorVersionNumber'; Minimum = 10; Expected = $true }
        @{ Case = 'higher'; Value = 'CurrentMajorVersionNumber'; Minimum = 9; Expected = $true }
        @{ Case = 'lower'; Value = 'CurrentMajorVersionNumber'; Minimum = 11; Expected = $false }
        @{ Case = 'value that is not a number'; Value = 'ProductName'; Minimum = 1; Expected = $false }
        @{ Case = 'minimum that is not a number'; Value = 'CurrentMajorVersionNumber'; Minimum = 'ten'; Expected = $false }
        @{ Case = 'missing value'; Value = 'WinforgeAbsent'; Minimum = 1; Expected = $false }
    ) {
        $rule = [PSCustomObject]@{
            Method = 'Registry'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
            RegistryValue = $Value; MinimumValue = $Minimum
        }
        Test-AppInstalledParallel -App ([PSCustomObject]@{ Name = 'Winforge Fixture'; Detection = $rule }) | Should -Be $Expected
    }
}

Describe 'ParallelDetection - installed applications stay visible' {
    BeforeAll {
        $script:SavedChocolatey = $env:ChocolateyInstall
        $env:ChocolateyInstall = Join-Path $TestDrive 'choco'
        $null = New-Item -ItemType Directory -Path (Join-Path $env:ChocolateyInstall 'lib\acme-leftover') -Force

        function New-ReviewApp {
            param([hashtable]$Sources = @{}, [hashtable]$Extra = @{})
            $all = @{ Winget = $null; Chocolatey = $null; Store = $null }
            foreach ($key in $Sources.Keys) { $all[$key] = $Sources[$key] }
            $rule = @{ Method = 'File'; Path = 'C:\NonExistent\winforge-review.exe' }
            foreach ($key in $Extra.Keys) { $rule[$key] = $Extra[$key] }
            [PSCustomObject]@{ Name = 'Winforge Review'; Sources = [PSCustomObject]$all; Detection = [PSCustomObject]$rule }
        }
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedChocolatey
    }

    It 'accepts a Store package name equal to the winget id' {
        $app = New-ReviewApp -Sources @{ Winget = 'Vendor.Player' } -Extra @{ StorePackageNames = @('Vendor.Player') }
        Test-AppInstalledParallel -App $app -WingetListCache 'Player  MSIX\Vendor.Player_1.0_x64__abc  1.0' | Should -BeTrue
    }

    It 'compares a package id alias with the winget list' {
        $app = New-ReviewApp -Extra @{ Aliases = @('Vendor.Other.Edition') }
        Test-AppInstalledParallel -App $app -WingetListCache 'Edition  Vendor.Other.Edition  2.0  winget' | Should -BeTrue
    }

    It 'does not count a Chocolatey folder without its package' {
        $app = New-ReviewApp -Sources @{ Chocolatey = 'acme-leftover' }
        Test-AppInstalledParallel -App $app -WingetListCache 'Nothing  Vendor.Nothing  1.0' | Should -BeFalse
    }

    It 'settles a truncated id with one exact query' {
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
            [PSCustomObject]@{ Output = 'Tool  Vendor.Very.LongIdentifier  4.2'; ExitCode = 0 }
        }
        $app = New-ReviewApp -Sources @{ Winget = 'Vendor.Very.LongIdentifier' }
        $list = "Tool  Vendor.Very.Long$([char]0x2026)  4.2  winget"

        Test-AppInstalledParallel -App $app -WingetListCache $list | Should -BeTrue
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly
    }
}

Describe 'ParallelDetection and the Chocolatey rule' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ParallelDetection.psm1') -Force
    }

    BeforeEach {
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ Output = ''; ExitCode = 0 } } -ModuleName ParallelDetection
    }

    It 'is <Expected> when choco is <Name>' -ForEach @(
        @{ Name = 'refused'; Program = $null; Refusal = 'refused: fixture'; Expected = $true; Runs = 0 }
        @{ Name = 'absent'; Program = $null; Refusal = $null; Expected = $false; Runs = 0 }
        @{ Name = 'judged'; Program = 'host'; Refusal = $null; Expected = $true; Runs = 1 }
    ) {
        $script:Answer = [pscustomobject]@{ Program = $(if ($Program) { (Get-Process -Id $PID).Path }); Refusal = $Refusal }
        Mock Get-RunnableChocolatey { $script:Answer } -ModuleName ChocolateyTrust

        InModuleScope ParallelDetection {
            Test-CommandDetection -Detection ([PSCustomObject]@{ Command = 'choco --version' })
        } | Should -Be $Expected
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ParallelDetection -Times $Runs -Exactly
    }
}
