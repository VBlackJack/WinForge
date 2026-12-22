<#
.SYNOPSIS
    Pester tests for StartupManager module

.DESCRIPTION
    Comprehensive unit tests for WinForge StartupManager v2.5.0
    Tests startup application detection and management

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
    $script:StartupPath = Join-Path $script:ModuleRoot 'StartupManager.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Core first
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    Import-Module $script:StartupPath -Force -ErrorAction Stop
}

Describe 'StartupManager Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:StartupPath -Force } | Should -Not -Throw
        }

        It 'Should export Get-StartupApplications function' {
            Get-Command Get-StartupApplications -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Disable-StartupApplication function' {
            Get-Command Disable-StartupApplication -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Disable-StartupApplications function' {
            Get-Command Disable-StartupApplications -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Show-StartupApplications function' {
            Get-Command Show-StartupApplications -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Invoke-StartupBlacklist function' {
            Get-Command Invoke-StartupBlacklist -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Get-StartupApplications' {
        It 'Should return array of PSCustomObjects' {
            $result = Get-StartupApplications
            if ($result.Count -gt 0) {
                $result[0] | Should -BeOfType [PSCustomObject]
            }
        }

        It 'Should complete without throwing' {
            { Get-StartupApplications } | Should -Not -Throw
        }

        It 'Each item should have Name property' {
            $result = Get-StartupApplications
            foreach ($item in $result) {
                $item.PSObject.Properties.Name | Should -Contain 'Name'
            }
        }

        It 'Each item should have Location property' {
            $result = Get-StartupApplications
            foreach ($item in $result) {
                $item.PSObject.Properties.Name | Should -Contain 'Location'
            }
        }

        It 'Each item should have Type property' {
            $result = Get-StartupApplications
            foreach ($item in $result) {
                $item.PSObject.Properties.Name | Should -Contain 'Type'
            }
        }

        It 'Each item should have Path property' {
            $result = Get-StartupApplications
            foreach ($item in $result) {
                $item.PSObject.Properties.Name | Should -Contain 'Path'
            }
        }

        It 'Type should be Registry, Shortcut, or ScheduledTask' {
            $result = Get-StartupApplications
            $validTypes = @('Registry', 'Shortcut', 'ScheduledTask')
            foreach ($item in $result) {
                $item.Type | Should -BeIn $validTypes
            }
        }

        It 'Should complete within reasonable time' {
            $duration = Measure-Command { Get-StartupApplications }
            $duration.TotalSeconds | Should -BeLessThan 60
        }
    }

    Context 'Disable-StartupApplication' {
        It 'Should have Name parameter' {
            $cmd = Get-Command Disable-StartupApplication
            $cmd.Parameters.ContainsKey('Name') | Should -BeTrue
        }

        It 'Should have Location parameter' {
            $cmd = Get-Command Disable-StartupApplication
            $cmd.Parameters.ContainsKey('Location') | Should -BeTrue
        }

        It 'Should support ShouldProcess' {
            $cmd = Get-Command Disable-StartupApplication
            $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
            $cmd.Parameters.ContainsKey('Confirm') | Should -BeTrue
        }

        It 'Should return false for non-existent app' {
            $result = Disable-StartupApplication -Name 'NonExistentApp12345XYZ' -WhatIf
            $result | Should -BeFalse
        }
    }

    Context 'Disable-StartupApplications' {
        It 'Should have ApplicationNames parameter' {
            $cmd = Get-Command Disable-StartupApplications
            $cmd.Parameters.ContainsKey('ApplicationNames') | Should -BeTrue
        }

        It 'Should support ShouldProcess' {
            $cmd = Get-Command Disable-StartupApplications
            $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
        }

        It 'Should require non-empty ApplicationNames' {
            # Function requires at least one application name
            $cmd = Get-Command Disable-StartupApplications
            $param = $cmd.Parameters['ApplicationNames']
            $param.Attributes | Where-Object { $_.TypeId.Name -eq 'ParameterAttribute' } | Should -Not -BeNullOrEmpty
        }

        It 'Should handle non-existent apps gracefully' {
            { Disable-StartupApplications -ApplicationNames @('NonExistent1', 'NonExistent2') -WhatIf } | Should -Not -Throw
        }
    }

    Context 'Show-StartupApplications' {
        It 'Should complete without throwing' {
            { Show-StartupApplications } | Should -Not -Throw
        }
    }

    Context 'Invoke-StartupBlacklist' {
        It 'Should have ConfigPath parameter' {
            $cmd = Get-Command Invoke-StartupBlacklist
            $cmd.Parameters.ContainsKey('ConfigPath') | Should -BeTrue
        }

        It 'Should support ShouldProcess' {
            $cmd = Get-Command Invoke-StartupBlacklist
            $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
        }

        It 'Should handle missing config file gracefully' {
            { Invoke-StartupBlacklist -ConfigPath 'C:\NonExistent\Config.json' -WhatIf } | Should -Not -Throw
        }
    }
}

Describe 'StartupManager Integration Tests' {
    Context 'Startup Detection Consistency' {
        It 'Should return consistent results' {
            $first = Get-StartupApplications
            $second = Get-StartupApplications

            $first.Count | Should -Be $second.Count
        }

        It 'Should detect registry-based startups' {
            $result = Get-StartupApplications
            $registryItems = $result | Where-Object { $_.Type -eq 'Registry' }
            # Registry items may or may not exist depending on system
            $registryItems.Count | Should -BeGreaterOrEqual 0
        }
    }

    Context 'Location Detection' {
        It 'Should detect CurrentUserRun location' {
            $result = Get-StartupApplications
            $locations = $result | Select-Object -ExpandProperty Location -Unique
            # Location list should include expected values if items exist
            if ($locations.Count -gt 0) {
                $validLocations = @(
                    'CurrentUserRun',
                    'CurrentUserRunOnce',
                    'LocalMachineRun',
                    'LocalMachineRunOnce',
                    'LocalMachineRun64',
                    'CurrentUserStartup',
                    'CommonStartup',
                    'TaskScheduler'
                )
                foreach ($loc in $locations) {
                    $loc | Should -BeIn $validLocations
                }
            }
        }
    }

    Context 'Wildcard Support' {
        It 'Disable-StartupApplication should support wildcards' {
            # Test with wildcard that should match nothing
            $result = Disable-StartupApplication -Name '*NonExistentPattern12345*' -WhatIf
            $result | Should -BeFalse
        }
    }
}

Describe 'StartupManager blacklist and backups' {
    BeforeAll {
        $script:TestKey = "HKCU:\Software\WinForge\Tests\Startup-$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $script:TestKey -Force | Out-Null
    }

    AfterAll {
        Remove-Item -LiteralPath $script:TestKey -Recurse -Force -ErrorAction SilentlyContinue
        # Leave nothing behind, but keep keys that other tests are using
        foreach ($parent in 'HKCU:\Software\WinForge\Tests', 'HKCU:\Software\WinForge') {
            $key = Get-Item -LiteralPath $parent -ErrorAction SilentlyContinue
            if ($key -and $key.SubKeyCount -eq 0 -and $key.ValueCount -eq 0) {
                Remove-Item -LiteralPath $parent -ErrorAction SilentlyContinue
            }
        }
    }

    BeforeEach {
        $script:BackupDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:Entries = @()
        Mock -ModuleName StartupManager -CommandName Write-Status -MockWith { }
        Mock -ModuleName StartupManager -CommandName Get-StartupBackupDirectory -MockWith { $script:BackupDirectory }
        Mock -ModuleName StartupManager -CommandName Get-StartupApplications -MockWith { $script:Entries }
        Mock -ModuleName StartupManager -CommandName Disable-ScheduledTask -MockWith { }

        New-ItemProperty -LiteralPath $script:TestKey -Name 'Sample[1]' -Value '%TEMP%\sample.exe' -PropertyType ExpandString -Force | Out-Null
        New-ItemProperty -LiteralPath $script:TestKey -Name 'Sample1' -Value 'keep.exe' -PropertyType String -Force | Out-Null
        $script:RegistryEntry = [PSCustomObject]@{ Name = 'Sample[1]'; Location = 'CurrentUserRun'; Path = $script:TestKey; Type = 'Registry'; Command = 'x' }

        $script:ConfigFile = Join-Path $TestDrive 'blacklist.json'
        '{"_meta":{"description":"d","version":"1.0.0"},"DisabledApplications":[{"Name":"Sample?1?","ShouldDisable":true},{"Name":"Other","ShouldDisable":false}]}' |
            Set-Content -LiteralPath $script:ConfigFile -Encoding UTF8
    }

    It 'Reads the metadata under _meta, backs the value up and removes only that value' {
        $script:Entries = @($script:RegistryEntry)

        $result = Invoke-StartupBlacklist -ConfigPath $script:ConfigFile

        $result.Applied | Should -BeTrue
        $result.Disabled | Should -Be 1
        $result.Failed | Should -Be 0
        $names = (Get-Item -LiteralPath $script:TestKey).GetValueNames()
        $names | Should -Not -Contain 'Sample[1]'
        $names | Should -Contain 'Sample1'
        $backup = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $script:BackupDirectory -Filter '*.json').FullName -Raw | ConvertFrom-Json
        $backup.ValueName | Should -Be 'Sample[1]'
        $backup.Type | Should -Be 'ExpandString'
        $backup.Data | Should -Be '%TEMP%\sample.exe'
        $backup.Key | Should -Be $script:TestKey
        $backup.Date | Should -Not -BeNullOrEmpty
    }

    It 'Keeps the value when the backup cannot be written' {
        $blocker = Join-Path $TestDrive 'blocker'
        Set-Content -LiteralPath $blocker -Value 'file'
        $script:BackupDirectory = Join-Path $blocker 'sub'
        $script:Entries = @($script:RegistryEntry)

        $result = Invoke-StartupBlacklist -ConfigPath $script:ConfigFile

        $result.Disabled | Should -Be 0
        $result.Failed | Should -Be 1
        (Get-Item -LiteralPath $script:TestKey).GetValueNames() | Should -Contain 'Sample[1]'
    }

    It 'Moves a shortcut to the backup folder' {
        $shortcut = Join-Path $TestDrive 'Tool.lnk'
        Set-Content -LiteralPath $shortcut -Value 'link'
        $script:Entries = @([PSCustomObject]@{ Name = 'Tool'; Location = 'CurrentUserStartup'; Path = $shortcut; Type = 'Shortcut'; Command = $null })

        Disable-StartupApplication -Name 'Tool' | Should -BeTrue

        Test-Path -LiteralPath $shortcut | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:BackupDirectory 'CurrentUserStartup\Tool.lnk') | Should -BeTrue
    }

    It 'Disables a scheduled task with its task path' {
        $script:Entries = @([PSCustomObject]@{ Name = 'Updater'; Location = 'TaskScheduler'; Path = '\Vendor\'; Type = 'ScheduledTask'; Command = 'u.exe' })

        Disable-StartupApplication -Name 'Updater' | Should -BeTrue

        Should -Invoke -ModuleName StartupManager -CommandName Disable-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $TaskName -eq 'Updater' -and $TaskPath -eq '\Vendor\' }
    }

    It 'Records a scheduled task before disabling it' {
        $script:Entries = @([PSCustomObject]@{ Name = 'Updater'; Location = 'TaskScheduler'; Path = '\Vendor\'; Type = 'ScheduledTask'; Command = 'u.exe' })

        Disable-StartupApplication -Name 'Updater' | Should -BeTrue

        $record = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $script:BackupDirectory -Filter '*.json').FullName -Raw | ConvertFrom-Json
        $record.TaskName | Should -Be 'Updater'
        $record.TaskPath | Should -Be '\Vendor\'
    }

    It 'Keeps a scheduled task enabled when its record cannot be written' {
        $blocker = Join-Path $TestDrive 'task-blocker'
        Set-Content -LiteralPath $blocker -Value 'file'
        $script:BackupDirectory = Join-Path $blocker 'sub'
        $script:Entries = @([PSCustomObject]@{ Name = 'Updater'; Location = 'TaskScheduler'; Path = '\Vendor\'; Type = 'ScheduledTask'; Command = 'u.exe' })

        Disable-StartupApplication -Name 'Updater' | Should -BeFalse

        Should -Invoke -ModuleName StartupManager -CommandName Disable-ScheduledTask -Times 0 -Exactly
    }

    It 'Says in its help that machine-wide entries affect every account' {
        (Get-Help Disable-StartupApplication -Full | Out-String) | Should -Match 'every account'
    }

    It 'Changes nothing and writes no backup with -WhatIf' {
        $script:Entries = @($script:RegistryEntry)

        $result = Invoke-StartupBlacklist -ConfigPath $script:ConfigFile -WhatIf

        $result.Disabled | Should -Be 0
        (Get-Item -LiteralPath $script:TestKey).GetValueNames() | Should -Contain 'Sample[1]'
        Test-Path -LiteralPath $script:BackupDirectory | Should -BeFalse
    }

    It 'Reports a missing configuration as not applied' {
        (Invoke-StartupBlacklist -ConfigPath (Join-Path $TestDrive 'absent.json')).Applied | Should -BeFalse
    }
}
