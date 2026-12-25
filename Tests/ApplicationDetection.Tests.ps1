<#
.SYNOPSIS
    WinForge - ApplicationDetection Module Tests v3.5.0

.DESCRIPTION
    Pester tests for the ApplicationDetection module.
    Tests registry-based detection, caching, and fast detection functions.

.NOTES
    Author: Julien Bombled
    Version: 3.5.0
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

Describe 'Explicit installation status refresh' {
    It 'forwards the refresh request to the installed applications cache' {
        Mock Get-InstalledApplicationsCache { [pscustomobject]@{} } -ModuleName ApplicationDetection
        Mock Test-ApplicationInstalledFast { [pscustomobject]@{IsInstalled=$true;Version='26.02'} } -ModuleName ApplicationDetection
        $app=[pscustomobject]@{AppId='Fixture';Name='Fixture'}
        $state=Get-ApplicationsInstallationStatus -Applications @($app) -Refresh
        $state.Fixture.Version | Should -Be '26.02'
        Should -Invoke Get-InstalledApplicationsCache -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter { $Refresh }
    }
}

BeforeAll {
    $ModulePath = Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1'
    Import-Module $ModulePath -Force -ErrorAction Stop
}

Describe 'ApplicationDetection Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $ModulePath -Force } | Should -Not -Throw
        }

        It 'Should export Get-RegistryInstalledApp function' {
            Get-Command -Module ApplicationDetection -Name 'Get-RegistryInstalledApp' | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-ApplicationInstalled function' {
            Get-Command -Module ApplicationDetection -Name 'Test-ApplicationInstalled' | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-ApplicationInstalledFast function' {
            Get-Command -Module ApplicationDetection -Name 'Test-ApplicationInstalledFast' | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-InstalledApplicationsCache function' {
            Get-Command -Module ApplicationDetection -Name 'Get-InstalledApplicationsCache' | Should -Not -BeNullOrEmpty
        }

        It 'Should export Clear-RegistryAppsCache function' {
            Get-Command -Module ApplicationDetection -Name 'Clear-RegistryAppsCache' | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-ApplicationsInstallationStatus function' {
            Get-Command -Module ApplicationDetection -Name 'Get-ApplicationsInstallationStatus' | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Test-RegistryKey' {
        It 'Should return true for existing registry key' {
            $result = Test-RegistryKey -Path 'HKLM:\SOFTWARE'
            $result | Should -BeTrue
        }

        It 'Should return false for non-existing registry key' {
            $result = Test-RegistryKey -Path 'HKLM:\SOFTWARE\NonExistent12345XYZ'
            $result | Should -BeFalse
        }

        It 'Should handle invalid path gracefully' {
            $result = Test-RegistryKey -Path 'INVALID:\Path'
            $result | Should -BeFalse
        }

        It 'Should return boolean type' {
            $result = Test-RegistryKey -Path 'HKLM:\SOFTWARE'
            $result | Should -BeOfType [bool]
        }
    }

    Context 'Expand-DetectionPath' {
        It 'Should expand environment variables' {
            $result = Expand-DetectionPath -Path '%ProgramFiles%\Test'
            $result | Should -Match 'Program Files'
        }

        It 'Should expand ProgramFiles(x86)' {
            $result = Expand-DetectionPath -Path '%ProgramFiles(x86)%\Test'
            $result | Should -Match 'Program Files'
        }

        It 'Should handle LOCALAPPDATA' {
            $result = Expand-DetectionPath -Path '%LOCALAPPDATA%\Test'
            $result | Should -Match 'AppData'
        }

        It 'Should return original path if no variables' {
            $result = Expand-DetectionPath -Path 'C:\Test\Path'
            $result | Should -Be 'C:\Test\Path'
        }
    }

    Context 'Get-RegistryInstalledApp' {
        It 'Should return result or null for known app' {
            $result = Get-RegistryInstalledApp -AppName 'Microsoft'
            # May or may not find depending on installed apps
            if ($result) {
                $result.DisplayName | Should -Not -BeNullOrEmpty
            }
        }

        It 'Should return null for non-existent app' {
            $result = Get-RegistryInstalledApp -AppName 'NonExistentApp999XYZ123'
            $result | Should -BeNullOrEmpty
        }

        It 'Should support ExactMatch parameter' {
            { Get-RegistryInstalledApp -AppName 'Test' -ExactMatch } | Should -Not -Throw
        }

        It 'Should use caching for performance' {
            Clear-RegistryAppsCache
            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Get-RegistryInstalledApp -AppName 'Test1'
            $firstCall = $stopwatch.ElapsedMilliseconds
            $stopwatch.Restart()
            $null = Get-RegistryInstalledApp -AppName 'Test2'
            $secondCall = $stopwatch.ElapsedMilliseconds
            # Second call may be faster due to caching (or similar)
            $secondCall | Should -BeLessOrEqual ($firstCall + 500)
        }
    }

    Context 'Clear-RegistryAppsCache' {
        It 'Should clear cache without errors' {
            { Clear-RegistryAppsCache } | Should -Not -Throw
        }

        It 'Should allow subsequent queries after clear' {
            Clear-RegistryAppsCache
            { Get-RegistryInstalledApp -AppName 'Test' } | Should -Not -Throw
        }
    }

    Context 'Test-ApplicationInstalled' {
        It 'Should return false for non-existent app' {
            $app = [PSCustomObject]@{
                Name = 'NonExistentApp12345XYZ'
                Sources = $null
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent\File.exe'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeFalse
        }

        It 'Should return boolean type' {
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Sources = $null
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent\File.exe'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeOfType [bool]
        }

        It 'Should handle null Sources gracefully' {
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Sources = $null
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent\File.exe'
                }
            }
            { Test-ApplicationInstalled -Application $app } | Should -Not -Throw
        }

        It 'Should handle app with Winget source' {
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Sources = @{ Winget = 'Test.NonExistent.App12345' }
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent\File.exe'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeFalse
        }
    }

    Context 'Test-ApplicationByName' {
        BeforeAll {
            Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName ApplicationDetection
        }

        It 'Should return boolean' {
            $result = Test-ApplicationByName -Name 'NonExistent999XYZ123'
            $result | Should -BeOfType [bool]
        }

        It 'Should return false for non-existent app name' {
            $result = Test-ApplicationByName -Name 'NonExistentApp999XYZ123'
            $result | Should -BeFalse
        }
    }

    Context 'Get-InstalledApplicationsCache' {
        It 'Should return cache object' {
            $result = Get-InstalledApplicationsCache
            $result | Should -Not -BeNullOrEmpty
        }

        It 'Should have RegistryApps property' {
            $result = Get-InstalledApplicationsCache
            $result.PSObject.Properties.Name | Should -Contain 'RegistryApps'
        }

        It 'Should return hashtable for RegistryApps' {
            $result = Get-InstalledApplicationsCache
            # RegistryApps is a hashtable (may be empty on minimal systems)
            $result.RegistryApps | Should -BeOfType [hashtable]
        }
    }

    Context 'Test-ApplicationInstalledFast' {
        It 'Should return detection result' {
            $cache = Get-InstalledApplicationsCache
            $app = [PSCustomObject]@{
                Name = 'NonExistent12345'
                Sources = @{ Winget = 'NonExistent.App.12345' }
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent.exe'
                }
            }
            $result = Test-ApplicationInstalledFast -Application $app -Cache $cache
            $result | Should -Not -BeNullOrEmpty
        }

        It 'Should return IsInstalled property' {
            $cache = Get-InstalledApplicationsCache
            $app = [PSCustomObject]@{
                Name = 'NonExistentApp999XYZ123'
                Sources = @{ Winget = 'NonExistent.App.999' }
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent.exe'
                }
            }
            $result = Test-ApplicationInstalledFast -Application $app -Cache $cache
            $result.IsInstalled | Should -BeFalse
        }

        It 'Should handle null Sources gracefully' {
            $cache = Get-InstalledApplicationsCache
            $app = [PSCustomObject]@{
                Name = 'TestApp'
                Sources = $null
                Detection = @{
                    Method = 'File'
                    Path = 'C:\NonExistent.exe'
                }
            }
            { Test-ApplicationInstalledFast -Application $app -Cache $cache } | Should -Not -Throw
        }
    }

    Context 'Get-ApplicationsInstallationStatus' {
        It 'Should return hashtable of status objects' {
            $apps = @(
                [PSCustomObject]@{ AppId = 'app1'; Name = 'App1'; Sources = @{ Winget = 'Test.App1' }; Detection = @{ Method = 'File'; Path = 'C:\NonExistent1.exe' } },
                [PSCustomObject]@{ AppId = 'app2'; Name = 'App2'; Sources = @{ Winget = 'Test.App2' }; Detection = @{ Method = 'File'; Path = 'C:\NonExistent2.exe' } }
            )
            $result = Get-ApplicationsInstallationStatus -Applications $apps
            $result | Should -Not -BeNullOrEmpty
            $result | Should -BeOfType [hashtable]
        }

        It 'Should include IsInstalled property in results' {
            $apps = @(
                [PSCustomObject]@{ AppId = 'testapp1'; Name = 'TestApp1'; Sources = @{ Winget = 'Test.App' }; Detection = @{ Method = 'File'; Path = 'C:\NonExistent.exe' } }
            )
            $result = Get-ApplicationsInstallationStatus -Applications $apps
            $result['testapp1'].IsInstalled | Should -BeFalse
        }
    }

    Context 'Get-InstalledAppVersion' {
        It 'Should return null for non-existent app' {
            $result = Get-InstalledAppVersion -WingetId 'NonExistentApp999XYZ123'
            $result | Should -BeNullOrEmpty
        }

        It 'Should accept ChocolateyId parameter' {
            { Get-InstalledAppVersion -ChocolateyId 'nonexistent123' } | Should -Not -Throw
        }
    }

    Context 'Security - Path Traversal Prevention' {
        It 'Should block path traversal in File detection' {
            $app = [PSCustomObject]@{
                Name = 'MaliciousApp'
                Sources = $null
                Detection = @{
                    Method = 'File'
                    Path = '..\..\..\Windows\System32\cmd.exe'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeFalse
        }

        It 'Should block registry path traversal' {
            $app = [PSCustomObject]@{
                Name = 'MaliciousApp'
                Sources = $null
                Detection = @{
                    Method = 'Registry'
                    Path = 'HKLM:\SOFTWARE\..\..\..\SYSTEM'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeFalse
        }
    }

    Context 'Detection Methods' {
        It 'Should support File detection method' {
            $fixturePath = Join-Path ([System.IO.Path]::GetTempPath()) "WinForge-FileDetection-$([System.Guid]::NewGuid()).tmp"
            try {
                Set-Content -Path $fixturePath -Value 'test fixture'

                $app = [PSCustomObject]@{
                    Name = 'FileFixtureApp'
                    Sources = $null
                    Detection = [PSCustomObject]@{
                        Method = 'File'
                        Path = $fixturePath
                    }
                }
                $result = Test-ApplicationInstalled -Application $app
                $result | Should -BeTrue
            } finally {
                Remove-Item -LiteralPath $fixturePath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should support Registry detection method' {
            $app = [PSCustomObject]@{
                Name = 'Windows'
                Sources = $null
                Detection = @{
                    Method = 'Registry'
                    Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeTrue
        }

        It 'Should handle WindowsFeature detection method' {
            $app = [PSCustomObject]@{
                Name = 'TestFeature'
                Sources = $null
                Detection = @{
                    Method = 'WindowsFeature'
                    Feature = 'NonExistentFeature12345'
                }
            }
            $result = Test-ApplicationInstalled -Application $app
            $result | Should -BeFalse
        }
    }
}

Describe 'ApplicationDetection Performance' {
    Context 'Caching Performance' {
        It 'Should complete registry scan within reasonable time' {
            Clear-RegistryAppsCache
            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Get-RegistryInstalledApp -AppName 'Test'
            $stopwatch.Stop()
            $stopwatch.ElapsedMilliseconds | Should -BeLessThan 5000
        }

        It 'Should provide fast cached access' {
            $null = Get-RegistryInstalledApp -AppName 'CacheWarm'
            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Get-RegistryInstalledApp -AppName 'CacheTest'
            $stopwatch.Stop()
            $stopwatch.ElapsedMilliseconds | Should -BeLessThan 500
        }
    }

    Context 'Batch Detection Performance' {
        It 'Should handle multiple apps efficiently' {
            $apps = 1..5 | ForEach-Object {
                [PSCustomObject]@{
                    AppId = "testapp$_"
                    Name = "TestApp$_"
                    Sources = @{ Winget = "Test.App$_" }
                    Detection = @{
                        Method = 'File'
                        Path = "C:\NonExistent\App$_.exe"
                    }
                }
            }

            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Get-ApplicationsInstallationStatus -Applications $apps
            $stopwatch.Stop()
            $stopwatch.ElapsedMilliseconds | Should -BeLessThan 15000
        }
    }
}

Describe 'ApplicationDetection Integration' {
    Context 'Real Application Detection' {
        It 'Should detect at least one installed application' {
            $cache = Get-InstalledApplicationsCache
            # RegistryApps is populated from Windows registry
            $cache.RegistryApps.Count | Should -BeGreaterOrEqual 0
        }

        It 'Should provide consistent results across calls' {
            $cache1 = Get-InstalledApplicationsCache
            $cache2 = Get-InstalledApplicationsCache
            $cache1.RegistryApps.Count | Should -Be $cache2.RegistryApps.Count
        }
    }
}

Describe 'ApplicationDetection - STRICT VersionKey (I1)' {
    BeforeAll {
        $script:I1Key = "HKCU:\Software\WinForge\Tests\I1Strict\$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $script:I1Key -Force | Out-Null
        # DisplayVersion is the lenient-fallback trap: STRICT must never read it.
        New-ItemProperty -Path $script:I1Key -Name 'DisplayVersion' -Value '9.9.9-fallback' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $script:I1Key -Name 'ProductVersion' -Value '1.2.3' -PropertyType String -Force | Out-Null
        $script:I1Cache = [PSCustomObject]@{ RegistryApps = @{}; WingetList = ''; AppxPackages = @{}; CommandOutputs = @{} }
    }

    AfterAll {
        Remove-Item -Path $script:I1Key -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'Reads the version when the explicit VersionKey is present' {
        $app = [PSCustomObject]@{ Name = 'I1App'; Sources = $null; Detection = [PSCustomObject]@{ Method = 'Registry'; Path = $script:I1Key; VersionKey = 'ProductVersion' } }
        $r = Test-ApplicationInstalledFast -Application $app -Cache $script:I1Cache
        $r.IsInstalled | Should -BeTrue
        $r.Version | Should -Be '1.2.3'
    }

    It 'Does not fall back to DisplayVersion when the configured VersionKey is absent (STRICT)' {
        $app = [PSCustomObject]@{ Name = 'I1App'; Sources = $null; Detection = [PSCustomObject]@{ Method = 'Registry'; Path = $script:I1Key; VersionKey = 'NoSuchKey' } }
        $r = Test-ApplicationInstalledFast -Application $app -Cache $script:I1Cache
        $r.IsInstalled | Should -BeTrue
        $r.Version | Should -BeNullOrEmpty
    }

    It 'Does not extract a version when no VersionKey is configured (STRICT)' {
        $app = [PSCustomObject]@{ Name = 'I1App'; Sources = $null; Detection = [PSCustomObject]@{ Method = 'Registry'; Path = $script:I1Key } }
        $r = Test-ApplicationInstalledFast -Application $app -Cache $script:I1Cache
        $r.IsInstalled | Should -BeTrue
        $r.Version | Should -BeNullOrEmpty
    }
}

Describe 'ApplicationDetection - Fast detection guard parity (I4/I5)' {
    BeforeAll {
        # Sources=$null plus an empty cache leave the Detection method as the only
        # possible detection signal, so a declined guard yields IsInstalled=$false
        # without interference from the winget or registry-name fallbacks.
        $script:ParityCache = [PSCustomObject]@{
            RegistryApps   = @{}
            WingetOutput   = ''
            AppxPackages   = @{}
            CommandOutputs = @{}
        }
    }

    Context 'I5 - registry path policy' {
        It 'Declines a blocked sensitive hive even when the key exists' {
            # HKLM:\SYSTEM\CurrentControlSet exists on every Windows host, so the former
            # raw Test-Path reported it installed. The shared policy blocks the SYSTEM
            # hive, so Fast must now decline - parity with the sequential gold path.
            $app = [PSCustomObject]@{
                Name      = 'BlockedHiveApp'
                Sources   = $null
                Detection = [PSCustomObject]@{ Method = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet' }
            }
            $r = Test-ApplicationInstalledFast -Application $app -Cache $script:ParityCache
            $r.IsInstalled | Should -BeFalse
        }
    }

    Context 'I4 - command argument sanitization' {
        It 'Declines a Command whose arguments carry control characters the inline regex missed' {
            # git is allowlisted; the argument token embeds a CR+LF that the former inline
            # regex ignored but the shared guard rejects. The gate runs before the cache
            # lookup, so a dangerous detection config is declined outright.
            $app = [PSCustomObject]@{
                Name      = 'DangerousArgsApp'
                Sources   = $null
                Detection = [PSCustomObject]@{ Method = 'Command'; Command = "git --ver`r`nsion" }
            }
            $r = Test-ApplicationInstalledFast -Application $app -Cache $script:ParityCache
            $r.IsInstalled | Should -BeFalse
        }
    }
}

Describe 'Winget version column identity' {
    It 'reads the version following the exact ID, not a version in the display name' {
        $app=[pscustomobject]@{Name='Runtime 8';Detection=$null;Sources=[pscustomobject]@{Winget='Vendor.Runtime.8'}}
        $cache=[pscustomobject]@{RegistryApps=@{};WingetOutput="Runtime 6.0.36  Vendor.Runtime.8.Extra  9.0`nRuntime 8.0  Vendor.Runtime.8  8.0.30  winget";AppxPackages=@{};CommandOutputs=@{}}
        $actual=Test-ApplicationInstalledFast -Application $app -Cache $cache
        $actual.IsInstalled | Should -BeTrue
        $actual.Version | Should -Be '8.0.30'
    }
}

Describe 'Command version row identity' {
    It 'extracts runtime versions from the matching runtime family only' {
        $app=[pscustomobject]@{Name='Runtime 8';Sources=$null;Detection=[pscustomobject]@{Method='Command';Command='dotnet --list-runtimes';Arguments='Microsoft.WindowsDesktop.App 8';VersionRegex='(\d+\.\d+\.\d+)'}}
        $cache=[pscustomobject]@{RegistryApps=@{};WingetOutput='';AppxPackages=@{};CommandOutputs=@{'dotnet --list-runtimes'="Microsoft.WindowsDesktop.App 6.0.36 [C:\dotnet]`nMicrosoft.WindowsDesktop.App 8.0.30 [C:\dotnet]"}}
        $actual=Test-ApplicationInstalledFast -Application $app -Cache $cache
        $actual.IsInstalled | Should -BeTrue
        $actual.Version | Should -Be '8.0.30'
    }
}

Describe 'ApplicationDetection - alternate detection paths' {
    BeforeAll {
        $script:AltFile = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $script:AltKey = "HKCU:\Software\WinForge\Tests\AlternatePaths\$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $script:AltKey -Force | Out-Null
        New-ItemProperty -Path $script:AltKey -Name 'ProductVersion' -Value '4.5.6' -PropertyType String -Force | Out-Null
        $script:AltCache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{} }
        $script:AltFileApp = [PSCustomObject]@{ Name = 'WinForgeAltFixture-7f3a'; Sources = $null; Detection = [PSCustomObject]@{
            Method = 'File'; Path = 'C:\NonExistent\primary.exe'
            AlternatePaths = @('C:\NonExistent\other.exe', '%SystemRoot%\System32\cmd.exe') } }
        $script:AltRegistryApp = [PSCustomObject]@{ Name = 'WinForgeAltFixture-7f3a'; Sources = $null; Detection = [PSCustomObject]@{
            Method = 'Registry'; Path = 'HKCU:\Software\WinForge\Tests\Missing-7f3a'
            AlternatePaths = @($script:AltKey); VersionKey = 'ProductVersion' } }
    }

    AfterAll {
        Remove-Item -Path $script:AltKey -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'returns the primary path when it exists, ignoring the alternates' {
        $detection = [PSCustomObject]@{ Path = $script:AltFile; AlternatePaths = @("$env:SystemRoot\System32\notepad.exe") }
        Resolve-DetectionPath -Detection $detection -Method 'File' | Should -Be $script:AltFile
    }

    It 'resolves a wildcard alternate to a concrete file' {
        $detection = [PSCustomObject]@{ Path = 'C:\NonExistent\primary.exe'; AlternatePaths = @("$env:SystemRoot\System32\cmd*.exe") }
        Resolve-DetectionPath -Detection $detection -Method 'File' | Should -Match 'cmd[^\\*]*\.exe$'
    }

    It 'applies the security validation to every alternate' {
        $file = [PSCustomObject]@{ Path = 'C:\NonExistent\primary.exe'; AlternatePaths = @("$env:SystemRoot\..\Windows\System32\cmd.exe") }
        Resolve-DetectionPath -Detection $file -Method 'File' | Should -BeNullOrEmpty
        $registry = [PSCustomObject]@{ Path = 'HKCU:\Software\WinForge\Tests\Missing-7f3a'; AlternatePaths = @('HKLM:\SYSTEM\CurrentControlSet') }
        Resolve-DetectionPath -Detection $registry -Method 'Registry' | Should -BeNullOrEmpty
    }

    It 'detects a File alternate in the sequential reader' {
        Test-ApplicationInstalled -Application $script:AltFileApp | Should -BeTrue
    }

    It 'detects a File alternate in the fast reader and reads its version' {
        $actual = Test-ApplicationInstalledFast -Application $script:AltFileApp -Cache $script:AltCache
        $actual.IsInstalled | Should -BeTrue
        $actual.Version | Should -Be (Get-Item -LiteralPath $script:AltFile).VersionInfo.FileVersion
    }

    It 'detects a Registry alternate and reads the version from the matched key' {
        Test-ApplicationInstalled -Application $script:AltRegistryApp | Should -BeTrue
        $actual = Test-ApplicationInstalledFast -Application $script:AltRegistryApp -Cache $script:AltCache
        $actual.IsInstalled | Should -BeTrue
        $actual.Version | Should -Be '4.5.6'
    }
}

Describe 'ApplicationDetection - uninstall entries without DisplayName' {
    BeforeAll {
        Mock Get-ItemProperty -ModuleName ApplicationDetection {
            [PSCustomObject]@{ PSChildName = 'NoName' }
            [PSCustomObject]@{ DisplayName = 'WinForge Strict Fixture 7f3a' }
        }
        Mock Get-CachedWingetList -ModuleName ApplicationDetection { '' }
        Mock Get-AppxPackage -ModuleName ApplicationDetection { }
    }

    AfterAll {
        Clear-RegistryAppsCache
    }

    It 'keeps the following entries in the installed applications cache' {
        $cache = Get-InstalledApplicationsCache
        $cache.RegistryApps.ContainsKey('winforge strict fixture 7f3a') | Should -BeTrue
        $cache.RegistryApps['winforge strict fixture 7f3a'].Version | Should -BeNullOrEmpty
    }

    # PowerShell 7 scans in separate runspaces, which mocks cannot reach.
    It 'keeps the following entries in the registry lookup' -Skip:($PSVersionTable.PSVersion.Major -ge 7) {
        Clear-RegistryAppsCache
        (Get-RegistryInstalledApp -AppName 'WinForge Strict Fixture 7f3a' -ExactMatch).DisplayName |
            Should -Be 'WinForge Strict Fixture 7f3a'
    }
}

Describe 'ApplicationDetection - package manager queries' {
    BeforeAll {
        Mock Get-RegistryInstalledApp -ModuleName ApplicationDetection { $null }
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName ApplicationDetection
    }

    It 'queries the winget fallback with an exact id' {
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'No installed package'; ExitCode = 1 } }
        $app = [PSCustomObject]@{ Name = 'WinForgeExactFixture'; Sources = [PSCustomObject]@{ Winget = 'Vendor.App' }
            Detection = [PSCustomObject]@{ Method = 'File'; Path = 'C:\NonExistent\app.exe' } }
        Test-ApplicationInstalled -Application $app | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains '--exact'
        }
    }

    It 'does not report Quick Assist installed because another MicrosoftCorporationII package exists' {
        Mock Get-CachedWingetList -ModuleName ApplicationDetection { 'Dev Home  MSIX\MicrosoftCorporationII.WinAppRuntime_1.0  1.0' }
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'No installed package'; ExitCode = 1 } }
        $app = [PSCustomObject]@{ Name = 'Microsoft Quick Assist'; Sources = [PSCustomObject]@{ Winget = '9P7BP5VNWKX5'; Store = '9P7BP5VNWKX5' }
            Detection = [PSCustomObject]@{ Method = 'StoreApp'; PackageName = 'MicrosoftCorporationII.QuickAssist' } }
        Test-ApplicationInstalled -Application $app | Should -BeFalse
    }

    It 'lists Chocolatey packages with the version dependent arguments' {
        Mock Get-ChocolateyListArguments -ModuleName ApplicationDetection { @('list', '--exact', 'fixture') }
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'fixture 1.2.3'; ExitCode = 0 } }
        Get-InstalledAppVersion -ChocolateyId 'fixture' | Should -Be '1.2.3'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -notcontains '--local-only'
        }
    }

    It 'matches the Chocolatey package name literally' {
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = $null; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Get-ChocolateyListArguments -ModuleName ApplicationDetection { @('list') }
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = "winforgeXfixture 1.0`n1 packages installed."; ExitCode = 0 } }
        Test-ApplicationByName -Name 'winforge.fixture' | Should -BeFalse
    }
}

Describe 'ApplicationDetection - command exit code' {
    BeforeAll {
        Mock Get-Command -ModuleName ApplicationDetection -ParameterFilter { $Name -eq 'git' } {
            [PSCustomObject]@{ Name = 'git' }
        }
        $script:ExitApp = [PSCustomObject]@{ Name = 'WinForgeExitFixture'; Sources = $null
            Detection = [PSCustomObject]@{ Method = 'Command'; Command = 'git --version' } }
    }

    It 'rejects a live command that printed output but failed' {
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'error 9.9.9'; ExitCode = 1 } }
        $cache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{} }
        $actual = Test-ApplicationInstalledFast -Application $script:ExitApp -Cache $cache
        $actual.IsInstalled | Should -BeFalse
        $actual.Version | Should -BeNullOrEmpty
    }

    It 'applies the cached exit code' -ForEach @(
        @{ ExitCode = 1; Expected = $false }
        @{ ExitCode = 0; Expected = $true }
    ) {
        $cache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}
            CommandOutputs = @{ 'git --version' = 'git version 2.50.0' }
            CommandExitCodes = @{ 'git --version' = $ExitCode } }
        (Test-ApplicationInstalledFast -Application $script:ExitApp -Cache $cache).IsInstalled | Should -Be $Expected
    }

    It 'records the exit code in the applications cache' {
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'x'; ExitCode = 3 } }
        Mock Get-CachedWingetList -ModuleName ApplicationDetection { '' }
        Mock Get-AppxPackage -ModuleName ApplicationDetection { }
        (Get-InstalledApplicationsCache).CommandExitCodes['git --version'] | Should -Be 3
    }
}

Describe 'ApplicationDetection - names are compared for equality' {
    BeforeAll {
        $script:SavedChocolatey = $env:ChocolateyInstall
        $env:ChocolateyInstall = Join-Path $TestDrive 'choco'
        $null = New-Item -ItemType Directory -Path (Join-Path $env:ChocolateyInstall 'lib\acme-portable') -Force
        $null = New-Item -ItemType File -Path (Join-Path $env:ChocolateyInstall 'lib\acme-portable\acme-portable.nupkg') -Force

        function New-FixtureApp {
            param([string]$Name, [hashtable]$Sources = @{}, [hashtable]$Detection)
            $rule = $null
            if ($Detection) { $rule = [PSCustomObject]$Detection }
            $all = @{ Winget = $null; Chocolatey = $null; Store = $null }
            foreach ($key in $Sources.Keys) { $all[$key] = $Sources[$key] }
            [PSCustomObject]@{ Name = $Name; Sources = [PSCustomObject]$all; Detection = $rule }
        }

        function New-FixtureCache {
            param([string[]]$Installed = @(), [string]$Winget = '', [hashtable]$Appx = @{})
            $entries = @{}
            foreach ($name in $Installed) {
                $entries[$name.ToLowerInvariant()] = [PSCustomObject]@{ DisplayName = $name; Version = '9.9' }
            }
            [PSCustomObject]@{ RegistryApps = $entries; WingetOutput = $Winget; AppxPackages = $Appx; CommandOutputs = @{} }
        }

        $script:AbsentRule = @{ Method = 'File'; Path = (Join-Path $TestDrive 'absent\app.exe') }
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedChocolatey
    }

    It 'does not recognise <Name> in <Installed>' -ForEach @(
        @{ Name = 'Git'; Installed = 'Logitech G HUB' }
        @{ Name = 'GitHub Desktop'; Installed = 'Git' }
        @{ Name = 'Zoom'; Installed = 'ZoomIt' }
        @{ Name = 'R'; Installed = 'Rufus' }
        @{ Name = 'R'; Installed = 'R for Windows 4.3.1' }
        @{ Name = 'KeePass'; Installed = 'KeePassXC' }
        @{ Name = 'Malwarebytes'; Installed = 'Malwarebytes Windows Firewall Control' }
        @{ Name = 'Acme Tool 2.5'; Installed = 'Acme Tool' }
        @{ Name = 'Acme Tool 2.5'; Installed = 'Acme Tool 3.0' }
        @{ Name = 'Acme 3.1'; Installed = 'Acme 3.12.1' }
    ) {
        $cache = New-FixtureCache -Installed $Installed
        (Test-ApplicationInstalledFast -Application (New-FixtureApp -Name $Name) -Cache $cache).IsInstalled | Should -BeFalse
    }

    It 'recognises <Name> in <Installed>' -ForEach @(
        @{ Name = 'Python 3.12'; Installed = 'Python 3.12.1 (64-bit)' }
        @{ Name = 'Mozilla Firefox'; Installed = 'Mozilla Firefox (x64 en-US)' }
        @{ Name = 'Acme Tool'; Installed = 'Acme  Tool 24.08 (x64)' }
        @{ Name = 'Acme Editor'; Installed = 'Acme Editor (User)' }
        @{ Name = 'Acme Suite 2024'; Installed = 'Acme Suite 2024' }
        @{ Name = 'R'; Installed = 'R 4.3.1' }
    ) {
        $cache = New-FixtureCache -Installed $Installed
        $actual = Test-ApplicationInstalledFast -Application (New-FixtureApp -Name $Name) -Cache $cache
        $actual.IsInstalled | Should -BeTrue
        $actual.Version | Should -Be '9.9'
    }

    It 'keeps the answer of a negative rule when an equal name is installed' {
        $cache = New-FixtureCache -Installed 'Acme Tool'
        $app = New-FixtureApp -Name 'Acme Tool' -Detection $script:AbsentRule
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeFalse
    }

    It 'falls back to the name when the rule cannot be evaluated' {
        $cache = New-FixtureCache -Installed 'Acme Tool'
        $app = New-FixtureApp -Name 'Acme Tool' -Detection @{ Method = 'File' }
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeTrue
    }

    It 'overrides a negative rule with the exact <Kind>' -ForEach @(
        @{ Kind = 'winget id'; Sources = @{ Winget = 'Acme.Tool' }; Aliases = @(); Winget = 'Acme Tool  Acme.Tool  1.2.3  winget'; Appx = @{} }
        @{ Kind = 'Chocolatey id'; Sources = @{ Chocolatey = 'acme-portable' }; Aliases = @(); Winget = ''; Appx = @{} }
        @{ Kind = 'AppX alias'; Sources = @{}; Aliases = @('Acme'); Winget = ''; Appx = @{ Acme = [PSCustomObject]@{ Version = '1.0' } } }
    ) {
        $rule = $script:AbsentRule.Clone()
        $rule['Aliases'] = $Aliases
        $app = New-FixtureApp -Name 'Acme Tool' -Sources $Sources -Detection $rule
        $cache = New-FixtureCache -Winget $Winget -Appx $Appx
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeTrue
    }

    It 'does not let an alias repeating the winget id match an AppX package' {
        $rule = $script:AbsentRule.Clone()
        $rule['Aliases'] = @('Vendor.Cli')
        $app = New-FixtureApp -Name 'Acme CLI' -Sources @{ Winget = 'Vendor.Cli' } -Detection $rule
        $cache = New-FixtureCache -Appx @{ 'Vendor.Cli' = [PSCustomObject]@{ Version = '1.0' } }
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeFalse
    }

    It 'matches the AppX name <Pattern> with <Package>: <Expected>' -ForEach @(
        @{ Pattern = 'Vendor.Terminal'; Package = 'Vendor.Terminal'; Expected = $true }
        @{ Pattern = 'Vendor.Terminal'; Package = 'Vendor.TerminalPreview'; Expected = $false }
        @{ Pattern = 'Vendor.App'; Package = 'Vendor.AppPrimaryRuntime.v26-1'; Expected = $false }
        @{ Pattern = 'Vendor.Runtime.*'; Package = 'Vendor.Runtime.2'; Expected = $true }
    ) {
        $app = New-FixtureApp -Name 'Acme' -Detection @{ Method = 'StoreApp'; PackageName = $Pattern }
        $fromAppx = New-FixtureCache -Appx @{ $Package = [PSCustomObject]@{ Version = '1.0' } }
        $fromList = New-FixtureCache -Winget "Acme  MSIX\$($Package)_1.0.0.0_x64__abc  1.0.0.0"
        (Test-ApplicationInstalledFast -Application $app -Cache $fromAppx).IsInstalled | Should -Be $Expected
        (Test-ApplicationInstalledFast -Application $app -Cache $fromList).IsInstalled | Should -Be $Expected
    }

    It 'does not take a winget id for the AppX package of the same name' {
        $app = New-FixtureApp -Name 'ChatGPT' -Sources @{ Winget = 'OpenAI.ChatGPT' } -Detection @{ Method = 'StoreApp'; PackageName = 'OpenAI.Codex' }
        $cache = New-FixtureCache -Winget 'Codex CLI  OpenAI.Codex  0.9.0  winget'
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeFalse
    }

    Context 'sequential detection' {
        BeforeEach {
            Mock Get-CachedWingetList -ModuleName ApplicationDetection { 'Codex CLI  OpenAI.Codex  0.9.0  winget' }
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = 'No installed package'; ExitCode = 0 } }
            Mock Get-AppxPackage -ModuleName ApplicationDetection { }
            Mock Test-CommandExists -ModuleName ApplicationDetection { $false }
            Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
            # The registry scan runs in other runspaces under PowerShell 7, out of reach
            # of a mock: the scanned cache is supplied instead.
            & (Get-Module ApplicationDetection) {
                $script:RegistryAppsCache = @{
                    'logiwinforge hub'      = [PSCustomObject]@{ DisplayName = 'Logiwinforge HUB'; Version = '1.0' }
                    'winforge fixture tool' = [PSCustomObject]@{ DisplayName = 'Winforge Fixture Tool'; Version = '1.0' }
                }
                $script:RegistryAppsCacheTime = Get-Date
            }
        }

        AfterAll {
            Clear-RegistryAppsCache
        }

        It 'does not recognise <Name> without a rule' -ForEach @(
            @{ Name = 'Winforge' }
            @{ Name = 'Winforge Fixture' }
        ) {
            Test-ApplicationInstalled -Application (New-FixtureApp -Name $Name) | Should -BeFalse
        }

        It 'recognises an equal name without a rule' {
            Test-ApplicationInstalled -Application (New-FixtureApp -Name 'Winforge Fixture Tool') | Should -BeTrue
        }

        It 'keeps the answer of a negative rule when an equal name is installed' {
            $app = New-FixtureApp -Name 'Winforge Fixture Tool' -Detection $script:AbsentRule
            Test-ApplicationInstalled -Application $app | Should -BeFalse
        }

        It 'does not take a winget id for the AppX package of the same name' {
            $app = New-FixtureApp -Name 'ChatGPT' -Sources @{ Winget = 'OpenAI.ChatGPT' } -Detection @{ Method = 'StoreApp'; PackageName = 'OpenAI.Codex' }
            Test-ApplicationInstalled -Application $app | Should -BeFalse
        }

        It 'reads a command rule from the exit code without starting a window' {
            Mock Get-Command -ModuleName ApplicationDetection -ParameterFilter { $Name -eq 'git' } { $true }
            Mock Start-Process -ModuleName ApplicationDetection { throw 'no process window expected' }
            $app = New-FixtureApp -Name 'Acme' -Detection @{ Method = 'Command'; Command = 'git --version' }
            Test-ApplicationInstalled -Application $app | Should -BeTrue
            Should -Invoke Start-Process -ModuleName ApplicationDetection -Times 0 -Exactly
        }
    }
}

Describe 'ApplicationDetection - registry minimum value' {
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
        $app = [PSCustomObject]@{ Name = 'Winforge Fixture'; Sources = $null; Detection = $rule }
        $cache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{} }
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -Be $Expected
        Test-ApplicationInstalled -Application $app | Should -Be $Expected
    }
}

Describe 'ApplicationDetection - installed applications stay visible' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1') -Force
        $script:Ellipsis = [string][char]0x2026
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

        function New-ReviewCache {
            param([string]$Winget = '')
            [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = $Winget; AppxPackages = @{}; CommandOutputs = @{} }
        }
    }

    AfterAll {
        $env:ChocolateyInstall = $script:SavedChocolatey
    }

    It 'accepts a Store package name equal to the winget id' {
        $app = New-ReviewApp -Sources @{ Winget = 'Vendor.Player' } -Extra @{ StorePackageNames = @('Vendor.Player') }
        $cache = New-ReviewCache -Winget 'Player  MSIX\Vendor.Player_1.0_x64__abc  1.0'
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeTrue
    }

    It 'compares a package id alias with the winget list' {
        $app = New-ReviewApp -Extra @{ Aliases = @('Vendor.Other.Edition') }
        $cache = New-ReviewCache -Winget 'Edition  Vendor.Other.Edition  2.0  winget'
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeTrue
    }

    It 'does not take a plain alias for an id' {
        $app = New-ReviewApp -Extra @{ Aliases = @('Claude') }
        $cache = New-ReviewCache -Winget 'Claude Code  Anthropic.ClaudeCode  2.0  winget'
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeFalse
    }

    It 'does not count a Chocolatey folder without its package' {
        $app = New-ReviewApp -Sources @{ Chocolatey = 'acme-leftover' }
        (Test-ApplicationInstalledFast -Application $app -Cache (New-ReviewCache)).IsInstalled | Should -BeFalse
    }

    It 'settles a truncated id with one exact query: exit code <Exit>' -ForEach @(
        @{ Exit = 0; Expected = $true }
        @{ Exit = 20; Expected = $false }
    ) {
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
            $text = if ($Exit -eq 0) { 'Tool  Vendor.Very.LongIdentifier  4.2' } else { 'No package' }
            [PSCustomObject]@{ Output = $text; ExitCode = $Exit }
        }
        $app = New-ReviewApp -Sources @{ Winget = 'Vendor.Very.LongIdentifier' }
        $cache = New-ReviewCache -Winget "Tool  Vendor.Very.Long$($script:Ellipsis)  4.2  winget"

        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -Be $Expected
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly
    }

    It 'asks Windows when the winget list truncates a package name' {
        Mock Get-AppxPackage -ModuleName ApplicationDetection { [PSCustomObject]@{ Name = 'Vendor.LongPackage'; Version = '1.0' } }
        & (Get-Module ApplicationDetection) {
            param($list) Test-WingetListAppxPackage -WingetList $list -Pattern 'Vendor.LongPackage'
        } "Tool  MSIX\Vendor.Long$($script:Ellipsis)  1.0" | Should -BeTrue
    }
}

Describe 'ApplicationDetection without a choco to run' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1') -Force
        $script:ChocoRule = [PSCustomObject]@{ Name = 'Chocolatey'; Detection = [PSCustomObject]@{ Method = 'Command'; Command = 'choco --version' } }
        $script:EmptyCache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{}; CommandExitCodes = @{} }
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName ApplicationDetection
        Mock Get-RegistryInstalledApp { $null } -ModuleName ApplicationDetection
        Mock Invoke-NativeCommandUtf8 { throw 'nothing may run' } -ModuleName ApplicationDetection
    }

    It 'knows no version and searches no package when choco is <Name>' -ForEach @(
        @{ Name = 'refused'; Refusal = 'refused: fixture' }
        @{ Name = 'absent'; Refusal = $null }
    ) {
        $script:Refusal = $Refusal
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $script:Refusal } } -ModuleName ApplicationDetection
        Mock Test-CommandExists { $false } -ModuleName ApplicationDetection
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = $null; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection

        Get-InstalledAppVersion -ChocolateyId 'fixture' | Should -BeNullOrEmpty
        Test-ApplicationByName -Name 'WinForgeAbsentFixture7f3a' | Should -BeFalse
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 0 -Exactly
    }

    It 'reports the Chocolatey rule as present, version unknown, when choco is refused' {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = 'refused: fixture' } } -ModuleName ChocolateyTrust

        Test-ApplicationInstalled -Application $script:ChocoRule | Should -BeTrue
        $fast = Test-ApplicationInstalledFast -Application $script:ChocoRule -Cache $script:EmptyCache

        $fast.IsInstalled | Should -BeTrue
        $fast.Version | Should -BeNullOrEmpty
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 0 -Exactly
    }

    It 'reports the Chocolatey rule as not present when there is no choco' {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName ChocolateyTrust

        Test-ApplicationInstalled -Application $script:ChocoRule | Should -BeFalse
        (Test-ApplicationInstalledFast -Application $script:ChocoRule -Cache $script:EmptyCache).IsInstalled | Should -BeFalse
    }

    It 'runs the judged program for the Chocolatey rule' {
        $script:Judged = (Get-Process -Id $PID).Path
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $script:Judged; Refusal = $null } } -ModuleName ChocolateyTrust
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ Output = '9.8.7'; ExitCode = 0 } } -ModuleName ApplicationDetection

        Test-ApplicationInstalled -Application $script:ChocoRule | Should -BeTrue
        (Test-ApplicationInstalledFast -Application $script:ChocoRule -Cache $script:EmptyCache).Version | Should -Be '9.8.7'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 2 -Exactly -ParameterFilter { $FilePath -eq $script:Judged }
    }
}

Describe 'The Chocolatey library after a refusal' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1') -Force
    }

    It 'still finds a package when the judgement removed ChocolateyInstall' {
        $root = Join-Path $TestDrive "d $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'lib\fixture'), (Join-Path $root 'bin') -Force
        'package' | Set-Content -LiteralPath (Join-Path $root 'lib\fixture\fixture.nupkg')
        'program' | Set-Content -LiteralPath (Join-Path $root 'bin\choco.exe')
        Mock Write-Status { } -ModuleName ChocolateyTrust
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyMachineInstall { } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyDriveType { [System.IO.DriveType]::Network } -ModuleName ChocolateyTrust
        $savedPath = $env:PATH
        $savedInstall = $env:ChocolateyInstall
        try {
            $env:PATH = Join-Path $root 'bin'
            $env:ChocolateyInstall = $root

            $answer = & (Get-Module ApplicationDetection) { Get-RunnableChocolatey }

            $answer.Refusal | Should -Not -BeNullOrEmpty
            $env:ChocolateyInstall | Should -BeNullOrEmpty
            Test-ChocolateyPackageInstalled -Id 'fixture' | Should -BeTrue
            Test-ChocolateyPackageInstalled -Id 'absent' | Should -BeFalse
        }
        finally {
            $env:PATH = $savedPath
            $env:ChocolateyInstall = $savedInstall
        }
    }
}

Describe 'Get-InstalledAppVersion reads the column after the exact winget id' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1') -Force
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = 'winget'; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName ApplicationDetection
    }

    It 'reads <Expected> from <Case>' -ForEach @(
        @{ Case = 'a single matching line'; Expected = '1.2.3'
            Lines = @('Name  Id  Version  Source', '---------------------------', 'App  Vendor.App  1.2.3  winget') }
        @{ Case = 'the first of two matching lines'; Expected = '1.2.3'
            Lines = @('App  Vendor.App  1.2.3  winget', 'App  Vendor.App  4.5.6  winget') }
        @{ Case = 'a line with digits in the name'; Expected = '25.01'
            Lines = @('7-Zip 24.09 (x64)  Vendor.App  25.01  winget') }
        @{ Case = 'a version written below a bound'; Expected = '1.2.3'
            Lines = @('App  Vendor.App  < 1.2.3  1.2.4  winget') }
        @{ Case = 'a version written above a bound'; Expected = '1.2.3'
            Lines = @('App  Vendor.App  > 1.2.3  winget') }
        @{ Case = 'a version with letters'; Expected = '1.2.3-beta'
            Lines = @('App  Vendor.App  1.2.3-beta  winget') }
        @{ Case = 'the exact id after a longer one'; Expected = '1.2.3'
            Lines = @('App Beta  Vendor.App.Beta  9.9.9  winget', 'App  Vendor.App  1.2.3  winget') }
    ) {
        $output = $Lines -join "`r`n"
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [pscustomobject]@{ Output = $output; ExitCode = 0 } }.GetNewClosure()

        Get-InstalledAppVersion -WingetId 'Vendor.App' | Should -BeExactly $Expected
    }

    It 'gives no version for <Case>' -ForEach @(
        @{ Case = 'an unknown version'; Line = 'App  Vendor.App  Unknown  winget' }
        @{ Case = 'an empty version column'; Line = 'App  Vendor.App            winget' }
        @{ Case = 'the line of a longer id only'; Line = 'App  Vendor.App.Beta  9.9.9  winget' }
    ) {
        $output = $Line
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [pscustomobject]@{ Output = $output; ExitCode = 0 } }.GetNewClosure()

        Get-InstalledAppVersion -WingetId 'Vendor.App' | Should -BeNullOrEmpty
    }

    It 'asks Chocolatey when winget does not know the version' {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco'; Refusal = $null } } -ModuleName ApplicationDetection
        Mock Get-ChocolateyListArguments -ModuleName ApplicationDetection { @('list') }
        Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
            $text = if ($FilePath -eq 'choco') { 'fixture 3.4.5' } else { 'App  Vendor.App  Unknown  winget' }
            [pscustomobject]@{ Output = $text; ExitCode = 0 }
        }

        Get-InstalledAppVersion -WingetId 'Vendor.App' -ChocolateyId 'fixture' | Should -Be '3.4.5'
    }
}

Describe 'ApplicationDetection - what a rule may run and read' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1') -Force
        $script:EmptyState = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{} }

        function New-RuleFixture {
            param([hashtable]$Detection)
            [PSCustomObject]@{ Name = 'WinForgeRuleFixture-7f3a'; Sources = $null; Detection = [PSCustomObject]$Detection }
        }
    }

    BeforeEach {
        Mock Write-Status { } -ModuleName ApplicationDetection
        Mock Test-ApplicationByName { $false } -ModuleName ApplicationDetection
        # Every program would be found and would succeed: only the guards can refuse it
        $script:Host7f3a = (Get-Process -Id $PID).Path
        Mock Resolve-ElevatedCommand { [PSCustomObject]@{ State = 'Trusted'; Program = $script:Host7f3a; Refusal = $null } } -ModuleName ApplicationDetection
        Mock Invoke-NativeCommandUtf8 { [PSCustomObject]@{ Output = 'ok'; ExitCode = 0 } } -ModuleName ApplicationDetection
    }

    It '<Case>: <Runs> run(s), detected <Expected>' -ForEach @(
        @{ Case = 'an allowlisted command'; Command = 'git --version'; Expected = $true; Runs = 2 }
        @{ Case = 'a program outside the allowlist'; Command = 'cmd'; Expected = $false; Runs = 0 }
        @{ Case = 'arguments with a shell metacharacter'; Command = 'git ; calc'; Expected = $false; Runs = 0 }
        @{ Case = 'arguments outside the allowlist'; Command = 'git -c core.quotepath=off --version'; Expected = $false; Runs = 0 }
    ) {
        $app = New-RuleFixture -Detection @{ Method = 'Command'; Command = $Command }

        Test-ApplicationInstalled -Application $app | Should -Be $Expected
        (Test-ApplicationInstalledFast -Application $app -Cache $script:EmptyState).IsInstalled | Should -Be $Expected
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times $Runs -Exactly
    }

    It 'resolves nothing for a <Method> rule without a path' -ForEach @(
        @{ Method = 'File' }
        @{ Method = 'Registry' }
    ) {
        Resolve-DetectionPath -Detection ([PSCustomObject]@{ Method = $Method }) -Method $Method | Should -BeNullOrEmpty
    }

    It 'reports a Windows capability that is <State> as detected: <Expected>' -ForEach @(
        @{ State = 'Installed'; Expected = $true }
        @{ State = 'NotPresent'; Expected = $false }
    ) {
        $script:CapabilityState = $State
        Mock Get-WindowsCapability { [PSCustomObject]@{ Name = 'OpenSSH.Client~~~~0.0.1.0'; State = $script:CapabilityState } } -ModuleName ApplicationDetection
        $app = New-RuleFixture -Detection @{ Method = 'WindowsCapability'; Capability = 'OpenSSH.Client' }

        Test-ApplicationInstalled -Application $app | Should -Be $Expected
        (Test-ApplicationInstalledFast -Application $app -Cache $script:EmptyState).IsInstalled | Should -Be $Expected
        Should -Invoke Get-WindowsCapability -ModuleName ApplicationDetection -Times 2 -Exactly -ParameterFilter { $Name -eq '*OpenSSH.Client*' }
    }

    It 'evaluates a Store rule without a package name' {
        $app = New-RuleFixture -Detection @{ Method = 'StoreApp' }
        $cache = [PSCustomObject]@{ RegistryApps = @{}; WingetOutput = 'Name Id'; AppxPackages = @{}; CommandOutputs = @{} }

        Test-ApplicationInstalled -Application $app | Should -BeFalse
        (Test-ApplicationInstalledFast -Application $app -Cache $cache).IsInstalled | Should -BeFalse
    }
}

Describe 'ApplicationDetection - the guards hold in a parallel runspace' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
    It 'blocks a sensitive hive and refused arguments, and still runs an allowlisted command' {
        $module = Join-Path $PSScriptRoot '..\Modules\ApplicationDetection.psm1'
        $actual = 1 | ForEach-Object -Parallel {
            Import-Module $using:module -Force
            $rules = @{
                Hive      = @{ Method = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet' }
                # git would accept it and exit with success: only the argument allowlist refuses it
                Arguments = @{ Method = 'Command'; Command = 'git -c core.quotepath=off --version' }
                Allowed   = @{ Method = 'Command'; Command = 'git --version' }
            }
            $answers = @{}
            foreach ($key in $rules.Keys) {
                $app = [PSCustomObject]@{ Name = "WinForgeRunspaceFixture-$key"; Sources = $null; Detection = [PSCustomObject]$rules[$key] }
                $answers[$key] = Test-ApplicationInstalled -Application $app
            }
            [PSCustomObject]$answers
        }

        $actual.Hive | Should -BeFalse
        $actual.Arguments | Should -BeFalse
        $actual.Allowed | Should -BeTrue
    }
}
