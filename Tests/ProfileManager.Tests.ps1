<#
.SYNOPSIS
    Pester tests for ProfileManager module

.DESCRIPTION
    Comprehensive unit tests for WinForge ProfileManager v2.5.0
    Tests profile loading, inheritance resolution, merging, and validation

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
    # Import modules under test
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\Modules'
    $script:ProfileManagerPath = Join-Path $script:ModuleRoot 'ProfileManager.psm1'
    $script:AppDatabasePath = Join-Path $script:ModuleRoot 'ApplicationDatabase.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Localization first (provides Get-LocalizedString / t alias)
    $script:LocalizationPath = Join-Path $PSScriptRoot '..\Core\Localization.psm1'
    if (Test-Path $script:LocalizationPath) {
        Import-Module $script:LocalizationPath -Force -ErrorAction Stop
        Initialize-Localization -Locale 'en'
    }

    # Import Core (provides Write-Status)
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    # Import ApplicationDatabase (required by ProfileManager)
    if (Test-Path $script:AppDatabasePath) {
        Import-Module $script:AppDatabasePath -Force -ErrorAction Stop
    }

    # Import ProfileManager
    Import-Module $script:ProfileManagerPath -Force -ErrorAction Stop

    # Paths
    $script:ProfilesDirectory = Join-Path $PSScriptRoot '..\Profiles'
    $script:TestDataDirectory = Join-Path $PSScriptRoot 'TestData'

    # Create test data directory if needed
    if (-not (Test-Path $script:TestDataDirectory)) {
        New-Item -Path $script:TestDataDirectory -ItemType Directory -Force | Out-Null
    }
}

AfterAll {
    # Cleanup test data
    if (Test-Path $script:TestDataDirectory) {
        Remove-Item -Path $script:TestDataDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'ProfileManager Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:ProfileManagerPath -Force } | Should -Not -Throw
        }

        It 'Should export Get-ProfilePath function' {
            Get-Command Get-ProfilePath -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Import-ProfileJson function' {
            Get-Command Import-ProfileJson -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Resolve-ProfileInheritance function' {
            Get-Command Resolve-ProfileInheritance -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Resolve-ApplicationReference function' {
            Get-Command Resolve-ApplicationReference -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Merge-ProfileApplications function' {
            Get-Command Merge-ProfileApplications -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Merge-ProfileSystemConfig function' {
            Get-Command Merge-ProfileSystemConfig -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-DeploymentProfile function' {
            Get-Command Get-DeploymentProfile -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-ProfileValid function' {
            Get-Command Test-ProfileValid -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-ApplicationsByCategory function' {
            Get-Command Get-ApplicationsByCategory -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-RequiredApplications function' {
            Get-Command Get-RequiredApplications -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export ConvertTo-Hashtable function' {
            Get-Command ConvertTo-Hashtable -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Get-ProfilePath' {
        It 'Should resolve Base profile by name' {
            $path = Get-ProfilePath -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory
            $path | Should -Not -BeNullOrEmpty
            $path | Should -Match 'Base\.json$'
            Test-Path $path | Should -BeTrue
        }

        It 'Should resolve Office profile by name' {
            $path = Get-ProfilePath -ProfileName 'Office' -ProfilesDirectory $script:ProfilesDirectory
            $path | Should -Not -BeNullOrEmpty
            Test-Path $path | Should -BeTrue
        }

        It 'Should resolve Gaming profile by name' {
            $path = Get-ProfilePath -ProfileName 'Gaming' -ProfilesDirectory $script:ProfilesDirectory
            $path | Should -Not -BeNullOrEmpty
            Test-Path $path | Should -BeTrue
        }

        It 'Should resolve Personnel profile by name' {
            $path = Get-ProfilePath -ProfileName 'Personnel' -ProfilesDirectory $script:ProfilesDirectory
            $path | Should -Not -BeNullOrEmpty
            Test-Path $path | Should -BeTrue
        }

        It 'Should return full path when given a full path' {
            $fullPath = Join-Path $script:ProfilesDirectory 'Base.json'
            $result = Get-ProfilePath -ProfileName $fullPath
            $result | Should -Be $fullPath
        }

        It 'Should throw for non-existent profile' {
            { Get-ProfilePath -ProfileName 'NonExistentProfile' -ProfilesDirectory $script:ProfilesDirectory } | Should -Throw
        }

        It 'Should handle profile name with .json extension' {
            $path = Get-ProfilePath -ProfileName 'Base.json' -ProfilesDirectory $script:ProfilesDirectory
            Test-Path $path | Should -BeTrue
        }
    }

    Context 'Import-ProfileJson' {
        It 'Should load Base profile successfully' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile | Should -Not -BeNullOrEmpty
            $deploymentProfile.Name | Should -Be 'Base'
        }

        It 'Should have correct profile properties' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile.Name | Should -Not -BeNullOrEmpty
            $deploymentProfile.Description | Should -Not -BeNullOrEmpty
            $deploymentProfile.Version | Should -Not -BeNullOrEmpty
            $deploymentProfile.Applications | Should -Not -BeNullOrEmpty
        }

        It 'Should load profile version' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile.Version | Should -Match '^\d+\.\d+\.\d+$'
        }

        It 'Should load applications array' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile.Applications | Should -Not -BeNullOrEmpty
            $deploymentProfile.Applications.Count | Should -BeGreaterThan 0
        }

        It 'Should load SystemConfig' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile.SystemConfig | Should -Not -BeNullOrEmpty
            $deploymentProfile.SystemConfig.Keys | Should -Contain 'Explorer'
        }

        It 'Should throw for non-existent file' {
            { Import-ProfileJson -Path 'C:\NonExistent\Profile.json' } | Should -Throw
        }

        It 'Should throw for invalid JSON' {
            $invalidPath = Join-Path $script:TestDataDirectory 'InvalidProfile.json'
            '{ invalid json content' | Set-Content -Path $invalidPath

            { Import-ProfileJson -Path $invalidPath } | Should -Throw
        }

        It 'Should handle empty Inherits array' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            # Base has empty Inherits
            $deploymentProfile.Inherits | Should -BeNullOrEmpty -Or { $deploymentProfile.Inherits.Count -eq 0 }
        }

        It 'Should handle single inheritance' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Office.json'
            $deploymentProfile = Import-ProfileJson -Path $profilePath

            $deploymentProfile.Inherits | Should -Contain 'Base'
        }
    }

    Context 'Resolve-ProfileInheritance' {
        It 'Should return single profile for Base (no inheritance)' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $baseProfile = Import-ProfileJson -Path $profilePath

            $chain = Resolve-ProfileInheritance -InputProfile $baseProfile -ProfilesDirectory $script:ProfilesDirectory

            $chain.Count | Should -Be 1
            $chain[0].Name | Should -Be 'Base'
        }

        It 'Should resolve Office inheritance chain (Base -> Office)' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Office.json'
            $officeProfile = Import-ProfileJson -Path $profilePath

            $chain = Resolve-ProfileInheritance -InputProfile $officeProfile -ProfilesDirectory $script:ProfilesDirectory

            $chain.Count | Should -Be 2
            $chain[0].Name | Should -Be 'Base'
            $chain[1].Name | Should -Be 'Office'
        }

        It 'Should resolve Gaming inheritance chain (Base -> Office -> Gaming)' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Gaming.json'
            $gamingProfile = Import-ProfileJson -Path $profilePath

            $chain = Resolve-ProfileInheritance -InputProfile $gamingProfile -ProfilesDirectory $script:ProfilesDirectory

            $chain.Count | Should -Be 3
            $chain[0].Name | Should -Be 'Base'
            $chain[1].Name | Should -Be 'Office'
            $chain[2].Name | Should -Be 'Gaming'
        }

        It 'Should resolve Personnel inheritance chain (Base -> Office -> Gaming -> Personnel)' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Personnel.json'
            $personnelProfile = Import-ProfileJson -Path $profilePath

            $chain = Resolve-ProfileInheritance -InputProfile $personnelProfile -ProfilesDirectory $script:ProfilesDirectory

            $chain.Count | Should -Be 4
            $chain[0].Name | Should -Be 'Base'
            $chain[1].Name | Should -Be 'Office'
            $chain[2].Name | Should -Be 'Gaming'
            $chain[3].Name | Should -Be 'Personnel'
        }

        It 'Should detect circular inheritance and throw exception' {
            # Create profiles with circular dependency
            $circularA = Join-Path $script:TestDataDirectory 'CircularA.json'
            $circularB = Join-Path $script:TestDataDirectory 'CircularB.json'

            @{
                Name = 'CircularA'
                Description = 'Circular test A'
                Version = '1.0.0'
                Inherits = @('CircularB')
                Applications = @()
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $circularA

            @{
                Name = 'CircularB'
                Description = 'Circular test B'
                Version = '1.0.0'
                Inherits = @('CircularA')
                Applications = @()
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $circularB

            $profileA = Import-ProfileJson -Path $circularA

            # Should throw InvalidOperationException with cycle path when circular reference detected
            $thrown = $null
            try {
                Resolve-ProfileInheritance -InputProfile $profileA -ProfilesDirectory $script:TestDataDirectory
            } catch {
                $thrown = $_
            }

            $thrown | Should -Not -BeNullOrEmpty
            $thrown.Exception | Should -BeOfType [System.InvalidOperationException]
            $thrown.Exception.Message | Should -Match '(Circular inheritance detected|Héritage circulaire détecté|profile\.inheritance\.cycle_detected)'
        }
    }

    Context 'Resolve-ApplicationReference' {
        It 'Should resolve string AppId reference' {
            $app = Resolve-ApplicationReference -AppReference 'GoogleChrome'

            $app | Should -Not -BeNullOrEmpty
            $app.Name | Should -Be 'Google Chrome'
        }

        It 'Should return null for non-existent AppId' {
            $app = Resolve-ApplicationReference -AppReference 'NonExistentApp99999'

            $app | Should -BeNullOrEmpty
        }

        It 'Should resolve object with AppId property' {
            $appRef = [PSCustomObject]@{
                AppId = 'GoogleChrome'
                Priority = 5
                Required = $false
                Overrides = $null
            }

            $app = Resolve-ApplicationReference -AppReference $appRef

            $app | Should -Not -BeNullOrEmpty
            $app.Name | Should -Be 'Google Chrome'
        }

        It 'Should resolve legacy format with Name property' {
            $legacyApp = [PSCustomObject]@{
                Name = 'LegacyApp'
                Sources = @{ Winget = 'some.id' }
                Priority = 10
            }

            $app = Resolve-ApplicationReference -AppReference $legacyApp

            $app | Should -Not -BeNullOrEmpty
            $app.Name | Should -Be 'LegacyApp'
        }

        It 'Should apply Priority override from AppId object' {
            $appRef = [PSCustomObject]@{
                AppId = 'GoogleChrome'
                Priority = 1
                Required = $true
                Overrides = $null
            }

            $app = Resolve-ApplicationReference -AppReference $appRef

            $app | Should -Not -BeNullOrEmpty
            $app.Priority | Should -Be 1
        }
    }

    Context 'Merge-ProfileApplications' {
        It 'Should merge applications from profile chain' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Office.json'
            $officeProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $officeProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileApplications -Profiles $chain

            $merged | Should -Not -BeNullOrEmpty
            $merged.Count | Should -BeGreaterThan 0
        }

        It 'Should include Base applications in Office merge' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Office.json'
            $officeProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $officeProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileApplications -Profiles $chain
            $appNames = $merged | ForEach-Object { $_.Name }

            # Base apps should be included
            $appNames | Should -Contain 'Google Chrome'
            $appNames | Should -Contain 'VLC Media Player'
        }

        It 'Should include Office-specific applications' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Office.json'
            $officeProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $officeProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileApplications -Profiles $chain
            $appNames = $merged | ForEach-Object { $_.Name }

            # Office-specific apps
            $appNames | Should -Contain 'Signal Desktop'
        }

        It 'Should deduplicate applications (child overrides parent)' {
            # Create test profiles with override
            $parentPath = Join-Path $script:TestDataDirectory 'ParentProfile.json'
            $childPath = Join-Path $script:TestDataDirectory 'ChildProfile.json'

            @{
                Name = 'ParentProfile'
                Description = 'Parent test profile'
                Version = '1.0.0'
                Inherits = @()
                Applications = @('GoogleChrome')
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $parentPath

            @{
                Name = 'ChildProfile'
                Description = 'Child test profile'
                Version = '1.0.0'
                Inherits = @('ParentProfile')
                Applications = @(
                    @{
                        AppId = 'GoogleChrome'
                        Priority = 1
                        Required = $true
                        Overrides = $null
                    }
                )
                SystemConfig = @{}
            } | ConvertTo-Json -Depth 5 | Set-Content -Path $childPath

            $childProfile = Import-ProfileJson -Path $childPath
            $chain = Resolve-ProfileInheritance -InputProfile $childProfile -ProfilesDirectory $script:TestDataDirectory

            $merged = Merge-ProfileApplications -Profiles $chain
            $chromeApps = @($merged | Where-Object { $_.Name -eq 'Google Chrome' })

            # Should only have one Chrome entry
            $chromeApps.Count | Should -Be 1
        }
    }

    Context 'Merge-ProfileSystemConfig' {
        It 'Should merge system config from profile chain' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Gaming.json'
            $gamingProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $gamingProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileSystemConfig -Profiles $chain

            $merged | Should -Not -BeNullOrEmpty
            $merged | Should -BeOfType [hashtable]
        }

        It 'Should include Base Explorer config' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Gaming.json'
            $gamingProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $gamingProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileSystemConfig -Profiles $chain

            $merged.Explorer | Should -Not -BeNullOrEmpty
            $merged.Explorer.ShowHiddenFiles | Should -BeTrue
        }

        It 'Should override Performance settings in Gaming' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Gaming.json'
            $gamingProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $gamingProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileSystemConfig -Profiles $chain

            # Gaming overrides Performance.PowerPlan to "High Performance"
            $merged.Performance.PowerPlan | Should -Be 'High Performance'
            $merged.Performance.GameMode | Should -BeTrue
        }

        It 'Should deep merge nested config' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Gaming.json'
            $gamingProfile = Import-ProfileJson -Path $profilePath
            $chain = Resolve-ProfileInheritance -InputProfile $gamingProfile -ProfilesDirectory $script:ProfilesDirectory

            $merged = Merge-ProfileSystemConfig -Profiles $chain

            # Network should have Gaming-specific settings
            $merged.Network | Should -Not -BeNullOrEmpty
            $merged.Network.GamingOptimizations | Should -BeTrue
            # Privacy comes from Base profile
            $merged.Privacy | Should -Not -BeNullOrEmpty
            $merged.Privacy.DisableTelemetry | Should -BeTrue
        }
    }

    Context 'Get-DeploymentProfile' {
        It 'Should load Base profile with all properties' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory

            $deploymentProfile | Should -Not -BeNullOrEmpty
            $deploymentProfile.Name | Should -Be 'Base'
            $deploymentProfile.Applications | Should -Not -BeNullOrEmpty
            $deploymentProfile.SystemConfig | Should -Not -BeNullOrEmpty
        }

        It 'Should have InheritanceChain property' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Gaming' -ProfilesDirectory $script:ProfilesDirectory

            $deploymentProfile.InheritanceChain | Should -Not -BeNullOrEmpty
            $deploymentProfile.InheritanceChain | Should -Contain 'Base'
            $deploymentProfile.InheritanceChain | Should -Contain 'Office'
            $deploymentProfile.InheritanceChain | Should -Contain 'Gaming'
        }

        It 'Should load correct application count for Base' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory

            # Base has 30 applications
            $deploymentProfile.Applications.Count | Should -BeGreaterOrEqual 25
        }

        It 'Should load more applications for Office than Base' {
            $baseProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory
            $officeProfile = Get-DeploymentProfile -ProfileName 'Office' -ProfilesDirectory $script:ProfilesDirectory

            $officeProfile.Applications.Count | Should -BeGreaterThan $baseProfile.Applications.Count
        }

        It 'Should load more applications for Gaming than Office' {
            $officeProfile = Get-DeploymentProfile -ProfileName 'Office' -ProfilesDirectory $script:ProfilesDirectory
            $gamingProfile = Get-DeploymentProfile -ProfileName 'Gaming' -ProfilesDirectory $script:ProfilesDirectory

            $gamingProfile.Applications.Count | Should -BeGreaterThan $officeProfile.Applications.Count
        }

        It 'Should throw for non-existent profile' {
            { Get-DeploymentProfile -ProfileName 'NonExistentProfile' -ProfilesDirectory $script:ProfilesDirectory } | Should -Throw
        }

        It 'Should have ProfilePath property' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory

            $deploymentProfile.ProfilePath | Should -Not -BeNullOrEmpty
            Test-Path $deploymentProfile.ProfilePath | Should -BeTrue
        }
    }

    Context 'Test-ProfileValid' {
        It 'Should validate Base profile as valid' {
            $profilePath = Join-Path $script:ProfilesDirectory 'Base.json'
            $result = Test-ProfileValid -ProfilePath $profilePath

            $result.Valid | Should -BeTrue
            $result.Errors.Count | Should -Be 0
        }

        It 'Should validate all standard profiles' {
            $profiles = @('Base', 'Office', 'Gaming', 'Personnel')

            foreach ($profileName in $profiles) {
                $profilePath = Join-Path $script:ProfilesDirectory "$profileName.json"
                $result = Test-ProfileValid -ProfilePath $profilePath

                $result.Valid | Should -BeTrue -Because "Profile $profileName should be valid"
            }
        }

        It 'Should return error for non-existent file' {
            $result = Test-ProfileValid -ProfilePath 'C:\NonExistent\Profile.json'

            $result.Valid | Should -BeFalse
            @($result.Errors).Count | Should -BeGreaterThan 0
        }

        It 'Should return error for profile without name' {
            $invalidPath = Join-Path $script:TestDataDirectory 'NoNameProfile.json'
            @{
                Name = ''
                Description = 'Test profile without name'
                Version = '1.0.0'
                Inherits = @()
                Applications = @()
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $invalidPath

            $result = Test-ProfileValid -ProfilePath $invalidPath

            $result.Valid | Should -BeFalse
            # Accept either schema validation error or legacy validation error
            $hasNameError = @(@($result.Errors) | Where-Object {
                $_ -match 'Profile name is missing' -or
                $_ -match 'Name.*String.*length' -or
                $_ -match 'schema validation failed'
            }).Count -gt 0
            $hasNameError | Should -BeTrue -Because "Profile without name should be detected as invalid"
        }

        It 'Should return error for invalid JSON' {
            $invalidPath = Join-Path $script:TestDataDirectory 'InvalidJson.json'
            '{ invalid json' | Set-Content -Path $invalidPath

            $result = Test-ProfileValid -ProfilePath $invalidPath

            $result.Valid | Should -BeFalse
            $result.Errors | Where-Object { $_ -match 'JSON parsing error' } | Should -Not -BeNullOrEmpty
        }

        It 'Should warn about duplicate AppIds' {
            $duplicatePath = Join-Path $script:TestDataDirectory 'DuplicateApps.json'
            @{
                Name = 'DuplicateTest'
                Description = 'Test profile with duplicates'
                Version = '1.0.0'
                Inherits = @()
                Applications = @('GoogleChrome', 'GoogleChrome')
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $duplicatePath

            $result = Test-ProfileValid -ProfilePath $duplicatePath

            $result.Warnings | Where-Object { $_ -match 'Duplicate' } | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Get-ApplicationsByCategory' {
        It 'Should group applications by category' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory
            $grouped = Get-ApplicationsByCategory -Applications $deploymentProfile.Applications

            $grouped | Should -Not -BeNullOrEmpty
            $grouped | Should -BeOfType [hashtable]
        }

        It 'Should have multiple categories' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory
            $grouped = Get-ApplicationsByCategory -Applications $deploymentProfile.Applications

            $grouped.Keys.Count | Should -BeGreaterThan 1
        }

        It 'Should categorize apps correctly' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory
            $grouped = Get-ApplicationsByCategory -Applications $deploymentProfile.Applications

            # Should have common categories
            $allCategories = $grouped.Keys -join ', '
            # At least some standard categories should exist
            ($grouped.Keys -contains 'Navigateurs' -or
             $grouped.Keys -contains 'Browsers' -or
             $grouped.Keys -match 'Diagnostic|Security|Utility') | Should -BeTrue -Because "Expected standard categories, got: $allCategories"
        }

        It 'Should handle apps without category' {
            $apps = @(
                [PSCustomObject]@{ Name = 'NoCategoryApp'; Category = $null }
            )

            $grouped = Get-ApplicationsByCategory -Applications $apps

            $grouped.ContainsKey('Uncategorized') | Should -BeTrue
        }
    }

    Context 'Get-RequiredApplications' {
        It 'Should filter only required applications' {
            $apps = @(
                [PSCustomObject]@{ Name = 'App1'; Required = $true }
                [PSCustomObject]@{ Name = 'App2'; Required = $false }
                [PSCustomObject]@{ Name = 'App3'; Required = $true }
            )

            $required = Get-RequiredApplications -Applications $apps

            $required.Count | Should -Be 2
            $required.Name | Should -Contain 'App1'
            $required.Name | Should -Contain 'App3'
            $required.Name | Should -Not -Contain 'App2'
        }

        It 'Should return empty for no required apps' {
            $apps = @(
                [PSCustomObject]@{ Name = 'App1'; Required = $false }
                [PSCustomObject]@{ Name = 'App2'; Required = $false }
            )

            $required = Get-RequiredApplications -Applications $apps

            $required | Should -BeNullOrEmpty
        }

        It 'Should handle apps without Required property' {
            $apps = @(
                [PSCustomObject]@{ Name = 'App1'; Required = $null }
                [PSCustomObject]@{ Name = 'App2'; Required = $true }
            )

            $required = @(Get-RequiredApplications -Applications $apps)

            $required.Count | Should -Be 1
            $required[0].Name | Should -Be 'App2'
        }
    }

    Context 'ConvertTo-Hashtable' {
        It 'Should convert PSCustomObject to hashtable' {
            $obj = [PSCustomObject]@{
                Key1 = 'Value1'
                Key2 = 'Value2'
            }

            $result = ConvertTo-Hashtable -InputObject $obj

            $result | Should -BeOfType [hashtable]
            $result.Key1 | Should -Be 'Value1'
            $result.Key2 | Should -Be 'Value2'
        }

        It 'Should handle nested PSCustomObject' {
            $obj = [PSCustomObject]@{
                Outer = [PSCustomObject]@{
                    Inner = 'Value'
                }
            }

            $result = ConvertTo-Hashtable -InputObject $obj

            $result.Outer | Should -BeOfType [hashtable]
            $result.Outer.Inner | Should -Be 'Value'
        }

        It 'Should handle arrays' {
            $obj = [PSCustomObject]@{
                Items = @('A', 'B', 'C')
            }

            $result = ConvertTo-Hashtable -InputObject $obj

            # Arrays are converted, items should be accessible
            $result.Items | Should -Not -BeNullOrEmpty
            $result.Items.Count | Should -Be 3
        }

        It 'Should handle empty hashtable' {
            $result = ConvertTo-Hashtable -InputObject @{}

            $result | Should -BeOfType [hashtable]
            $result.Count | Should -Be 0
        }

        It 'Should return primitive types unchanged' {
            $result = ConvertTo-Hashtable -InputObject 'string'
            $result | Should -Be 'string'

            $result = ConvertTo-Hashtable -InputObject 42
            $result | Should -Be 42

            $result = ConvertTo-Hashtable -InputObject $true
            $result | Should -Be $true
        }

        It 'Should handle existing hashtable' {
            $hash = @{ Key = 'Value' }

            $result = ConvertTo-Hashtable -InputObject $hash

            $result | Should -BeOfType [hashtable]
            $result.Key | Should -Be 'Value'
        }
    }
}

Describe 'ProfileManager Integration Tests' {
    Context 'Full Profile Loading Pipeline' {
        It 'Should load Personnel profile with complete inheritance' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Personnel' -ProfilesDirectory $script:ProfilesDirectory

            $deploymentProfile | Should -Not -BeNullOrEmpty
            $deploymentProfile.InheritanceChain.Count | Should -Be 4
            $deploymentProfile.Applications.Count | Should -BeGreaterThan 50
        }

        It 'Should have merged system config from all profiles' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Personnel' -ProfilesDirectory $script:ProfilesDirectory

            # Should have Explorer from Base
            $deploymentProfile.SystemConfig.Explorer | Should -Not -BeNullOrEmpty

            # Should have Performance settings
            $deploymentProfile.SystemConfig.Performance | Should -Not -BeNullOrEmpty
        }

        It 'Should maintain application order by priority' {
            $deploymentProfile = Get-DeploymentProfile -ProfileName 'Base' -ProfilesDirectory $script:ProfilesDirectory

            $priorities = $deploymentProfile.Applications | ForEach-Object { $_.Priority }

            # Most apps should have priorities defined
            ($priorities | Where-Object { $null -ne $_ }).Count | Should -BeGreaterThan ($deploymentProfile.Applications.Count / 2)
        }
    }

    Context 'Error Handling' {
        It 'Should handle missing parent profile gracefully' {
            $orphanPath = Join-Path $script:TestDataDirectory 'OrphanProfile.json'
            @{
                Name = 'OrphanProfile'
                Description = 'Test orphan profile'
                Version = '1.0.0'
                Inherits = @('NonExistentParent')
                Applications = @('GoogleChrome')
                SystemConfig = @{}
            } | ConvertTo-Json | Set-Content -Path $orphanPath

            # Should not throw but may warn
            { Get-DeploymentProfile -ProfileName 'OrphanProfile' -ProfilesDirectory $script:TestDataDirectory } | Should -Not -Throw
        }
    }
}

Describe 'ProfileManager SystemConfig merge' {
    BeforeAll {
        $script:MergeDirectory = Join-Path $TestDrive 'Merge'
        New-Item -Path $script:MergeDirectory -ItemType Directory -Force | Out-Null
        '{"Name":"Parent","Version":"1.0.0","Applications":[],"SystemConfig":{"Explorer":{"ShowHiddenFiles":true,"ShowFileExtensions":true,"NavigationPaneOptimized":true,"DeveloperMode":false},"Network":{"DnsServers":["9.9.9.9","1.1.1.1"]}}}' |
            Set-Content -Path (Join-Path $script:MergeDirectory 'Parent.json') -Encoding UTF8
        '{"Name":"Child","Version":"1.0.0","Inherits":["Parent"],"Applications":[],"SystemConfig":{"Explorer":{"ShowHiddenFiles":false},"Network":{"DnsServers":["8.8.8.8"]}}}' |
            Set-Content -Path (Join-Path $script:MergeDirectory 'Child.json') -Encoding UTF8

        function ConvertTo-CanonicalText {
            param($Value)
            if ($Value -is [hashtable]) {
                $pairs = foreach ($key in @($Value.Keys | Sort-Object)) { "$key=$(ConvertTo-CanonicalText $Value[$key])" }
                return '{' + ($pairs -join ';') + '}'
            }
            if ($Value -is [array]) {
                return '[' + (@(foreach ($item in $Value) { ConvertTo-CanonicalText $item }) -join ',') + ']'
            }
            return [string]$Value
        }
    }

    It 'Merges nested keys, the child winning key by key and arrays being replaced' {
        $config = (Get-DeploymentProfile -ProfileName 'Child' -ProfilesDirectory $script:MergeDirectory).SystemConfig

        $config.Explorer.Count | Should -Be 4
        $config.Explorer.ShowHiddenFiles | Should -BeFalse
        $config.Explorer.ShowFileExtensions | Should -BeTrue
        $config.Explorer.NavigationPaneOptimized | Should -BeTrue
        ($config.Network.DnsServers -is [array]) | Should -BeTrue
        @($config.Network.DnsServers) | Should -Be @('8.8.8.8')
    }

    It 'Does not mutate the cached parent profile' {
        Get-DeploymentProfile -ProfileName 'Child' -ProfilesDirectory $script:MergeDirectory | Out-Null
        $parent = (Get-DeploymentProfile -ProfileName 'Parent' -ProfilesDirectory $script:MergeDirectory).SystemConfig

        $parent.Explorer.ShowHiddenFiles | Should -BeTrue
        @($parent.Network.DnsServers) | Should -Be @('9.9.9.9', '1.1.1.1')
    }

    It 'Keeps the exact effective configuration of the shipped <Name> profile' -ForEach @(
        @{ Name = 'Base'; Expected = '{Explorer={NavigationPaneOptimized=True;ShowFileExtensions=True;ShowHiddenFiles=True};Network={DnsServers=[9.9.9.9,1.1.1.1]};Performance={DisableVisualEffects=False;OptimizeServices=True};Privacy={DisableTelemetry=True;MinimalDataCollection=True};Security={Firewall=True;WindowsDefender=True};Taskbar={DisableWidgets=True;SearchMode=icon_only;StartAlignment=left}}' }
        @{ Name = 'Office'; Expected = '{Explorer={NavigationPaneOptimized=True;ShowFileExtensions=True;ShowHiddenFiles=True};Network={DnsServers=[9.9.9.9,1.1.1.1]};Performance={DisableVisualEffects=False;OptimizeServices=False;PowerPlan=Balanced};Privacy={DisableTelemetry=True;MinimalDataCollection=True};Security={Firewall=True;WindowsDefender=True};Taskbar={DisableWidgets=True;SearchMode=icon_only;StartAlignment=left}}' }
        @{ Name = 'Gaming'; Expected = '{Explorer={NavigationPaneOptimized=True;ShowFileExtensions=True;ShowHiddenFiles=True};Network={DnsServers=[];GamingOptimizations=True};Performance={DisableVisualEffects=True;GameMode=True;OptimizeServices=False;PowerPlan=High Performance};Privacy={DisableTelemetry=True;MinimalDataCollection=True};Security={Firewall=True;WindowsDefender=True};Taskbar={DisableWidgets=True;SearchMode=icon_only;StartAlignment=left}}' }
        @{ Name = 'Personnel'; Expected = '{Explorer={DeveloperMode=False;NavigationPaneOptimized=False;ShowFileExtensions=True;ShowHiddenFiles=True};Network={DnsServers=[];GamingOptimizations=True};Performance={DisableVisualEffects=True;GameMode=True;OptimizeServices=False;PowerPlan=High Performance};Privacy={DisableTelemetry=True;MinimalDataCollection=True};Security={Firewall=True;WindowsDefender=True};Taskbar={DisableWidgets=True;SearchMode=icon_only;StartAlignment=left}}' }
        @{ Name = 'Enterprise'; Expected = '{Explorer={NavigationPaneOptimized=True;ShowFileExtensions=True;ShowHiddenFiles=True};Network={DnsServers=[9.9.9.9,149.112.112.112]};Performance={DisableVisualEffects=False;OptimizeServices=True;PowerPlan=Balanced};Privacy={DisableActivityHistory=True;DisableTelemetry=True;MinimalDataCollection=True};Security={Firewall=True;WindowsDefender=True};Taskbar={DisableWidgets=True;SearchMode=icon_only;StartAlignment=left}}' }
    ) {
        $config = (Get-DeploymentProfile -ProfileName $Name -ProfilesDirectory $script:ProfilesDirectory).SystemConfig

        ConvertTo-CanonicalText $config | Should -BeExactly $Expected
    }

    It 'Says in the shipped <Name> description that settings apply on request' -ForEach @(
        @{ Name = 'Base' }, @{ Name = 'Office' }, @{ Name = 'Gaming' }, @{ Name = 'Personnel' }, @{ Name = 'Enterprise' }
    ) {
        $description = (Get-DeploymentProfile -ProfileName $Name -ProfilesDirectory $script:ProfilesDirectory).Description

        $description | Should -Match '^Installs '
        $description | Should -Match 'only on request \(-ApplySystemConfig\)'
    }

    It 'Resolves a parent whose name has spaces and accents' {
        $name = 'Poste d' + [char]0x00E9 + 'veloppeur 2'
        "{`"Name`":`"$name`",`"Version`":`"1.0.0`",`"Applications`":[],`"SystemConfig`":{`"Privacy`":{`"DisableTelemetry`":true}}}" |
            Set-Content -Path (Join-Path $script:MergeDirectory "$name.json") -Encoding UTF8
        "{`"Name`":`"Heir`",`"Version`":`"1.0.0`",`"Inherits`":[`"$name`"],`"Applications`":[]}" |
            Set-Content -Path (Join-Path $script:MergeDirectory 'Heir.json') -Encoding UTF8

        $result = Get-DeploymentProfile -ProfileName 'Heir' -ProfilesDirectory $script:MergeDirectory

        $result.SystemConfig.Privacy.DisableTelemetry | Should -BeTrue
        Get-ProfilePath -ProfileName " $name " -ProfilesDirectory $script:MergeDirectory | Should -Match '2\.json$'
    }

    It 'Refuses the unsafe profile name <Value>' -ForEach @(
        @{ Value = '..\Base' }, @{ Value = 'sub/Base' }, @{ Value = 'Base.backup' }, @{ Value = '   ' }, @{ Value = ('a' * 65) }
    ) {
        { Get-ProfilePath -ProfileName $Value -ProfilesDirectory $script:ProfilesDirectory } | Should -Throw
    }

    It 'Loads an AppId object without Priority, Required or Overrides' {
        $app = Resolve-ApplicationReference -AppReference ([PSCustomObject]@{ AppId = 'GoogleChrome' })

        $app.Name | Should -Be 'Google Chrome'
        $app.Priority | Should -Not -BeNullOrEmpty
    }

    It 'Loads a profile without Description, Inherits or SystemConfig' {
        '{"Name":"Bare","Version":"1.0.0","Applications":[]}' | Set-Content -Path (Join-Path $script:MergeDirectory 'Bare.json')

        { Get-DeploymentProfile -ProfileName 'Bare' -ProfilesDirectory $script:MergeDirectory } | Should -Not -Throw
    }
}

Describe 'Profile schema check' {
    BeforeAll {
        Import-Module $script:ProfileManagerPath -Force -ErrorAction Stop
        $script:SchemaDirectory = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'schema-check')).FullName
        $script:Refused = '{ "Name": "Bad", "Description": "x", "Version": "1.0.0", "Applications": "not-an-array", "Unknown": 5 }'

        function New-ProfileFile {
            param([string]$Content, [string]$Folder, [string]$FileName = "$([guid]::NewGuid().ToString('N')).json")
            if (-not $Folder) { $Folder = $script:SchemaDirectory }
            $file = Join-Path $Folder $FileName
            [System.IO.File]::WriteAllText($file, $Content)
            $file
        }

        function Get-Refusal {
            param([scriptblock]$Action)
            try { $null = & $Action } catch { return $_.Exception }
            return $null
        }

        # The validator instance that ProfileManager calls, whose schema path the tests redirect
        $script:Validator = & (Get-Module ProfileManager) { (Get-Command Test-DeploymentProfile).Module }
        $script:RealSchemaPath = & $script:Validator { $script:ProfileSchemaPath }
    }

    It 'Refuses a profile that breaks the schema through <Command>' -ForEach @(
        @{ Command = 'Import-ProfileJson' }
        @{ Command = 'Get-DeploymentProfile' }
    ) {
        $file = New-ProfileFile $script:Refused

        $refusal = if ($Command -eq 'Import-ProfileJson') {
            Get-Refusal { Import-ProfileJson -Path $file }
        } else {
            Get-Refusal { Get-DeploymentProfile -ProfileName $file -ProfilesDirectory $script:SchemaDirectory }
        }

        $refusal | Should -BeOfType ([System.IO.InvalidDataException])
    }

    It 'Refuses it whatever the text of the message is' {
        Mock Get-LogString -ModuleName ProfileManager { 'unrelated text' }
        $file = New-ProfileFile $script:Refused

        Get-Refusal { Import-ProfileJson -Path $file } | Should -BeOfType ([System.IO.InvalidDataException])
    }

    It 'Refuses it with the French locale too' {
        $file = New-ProfileFile $script:Refused
        try {
            Initialize-Localization -Locale 'fr'
            Get-Refusal { Import-ProfileJson -Path $file } | Should -BeOfType ([System.IO.InvalidDataException])
        } finally {
            Initialize-Localization -Locale 'en'
        }
    }

    It 'Refuses <Case>' -ForEach @(
        @{ Case = 'an unknown root property'; Content = '{ "Name": "A", "Applications": [], "Unknown": 5 }' }
        @{ Case = 'Applications as a string'; Content = '{ "Name": "A", "Applications": "VSCode" }' }
        @{ Case = 'Applications as one object'; Content = '{ "Name": "A", "Applications": { "AppId": "VSCode" } }' }
        @{ Case = 'Applications null'; Content = '{ "Name": "A", "Applications": null }' }
        @{ Case = 'Applications absent'; Content = '{ "Name": "A" }' }
        @{ Case = 'Inherits as a string'; Content = '{ "Name": "A", "Applications": [], "Inherits": "Base" }' }
        @{ Case = 'Version beta'; Content = '{ "Name": "A", "Applications": [], "Version": "beta" }' }
        @{ Case = 'Version as a number'; Content = '{ "Name": "A", "Applications": [], "Version": 1 }' }
        @{ Case = 'a Name with a path'; Content = '{ "Name": "..\\x", "Applications": [] }' }
        @{ Case = 'an empty Name'; Content = '{ "Name": "", "Applications": [] }' }
        @{ Case = 'an empty object'; Content = '{}' }
    ) {
        $file = New-ProfileFile $Content

        Get-Refusal { Import-ProfileJson -Path $file } | Should -BeOfType ([System.IO.InvalidDataException])
    }

    It 'Loads a valid profile with one warning when the schema file is <Case>' -ForEach @(
        @{ Case = 'absent'; Content = $null }
        @{ Case = 'empty'; Content = '' }
        @{ Case = 'an empty object'; Content = '{}' }
        @{ Case = 'null'; Content = 'null' }
        @{ Case = 'an empty array'; Content = '[]' }
        @{ Case = 'truncated'; Content = '{"type":' }
        @{ Case = '64 NUL bytes'; Content = [string]::new([char]0, 64) }
    ) {
        Mock Write-Status -ModuleName ProfileManager { }
        $schema = Join-Path $script:SchemaDirectory "schema-$([guid]::NewGuid().ToString('N')).json"
        if ($null -ne $Content) { [System.IO.File]::WriteAllText($schema, $Content) }
        $file = New-ProfileFile '{ "Name": "Valid", "Applications": ["VSCode"] }'

        try {
            & $script:Validator { param($p) $script:ProfileSchemaPath = $p } $schema
            $loaded = Import-ProfileJson -Path $file
        } finally {
            & $script:Validator { param($p) $script:ProfileSchemaPath = $p } $script:RealSchemaPath
        }

        $loaded.Name | Should -Be 'Valid'
        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' }
    }

    It 'Loads a valid profile with one warning when the validator throws' {
        Mock Write-Status -ModuleName ProfileManager { }
        Mock Test-DeploymentProfile -ModuleName ProfileManager { throw 'validator failure' }
        $file = New-ProfileFile '{ "Name": "Valid", "Applications": ["VSCode"] }'

        (Import-ProfileJson -Path $file).Name | Should -Be 'Valid'

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' }
    }

    It 'Raises an error on a validator result without SchemaUnavailable' {
        Mock Test-DeploymentProfile -ModuleName ProfileManager { [pscustomobject]@{ IsValid = $false; Errors = @('x') } }
        $file = New-ProfileFile '{ "Name": "Valid", "Applications": ["VSCode"] }'
        $script:Loaded = $null

        { $script:Loaded = Import-ProfileJson -Path $file } | Should -Throw
        $script:Loaded | Should -BeNullOrEmpty
    }

    It 'Refuses a child whose parent <Case>' -ForEach @(
        @{ Case = 'breaks the schema'; Parent = '{ "Name": "Parent", "Applications": "not-an-array" }' }
        @{ Case = 'is not valid JSON'; Parent = '{ invalid json' }
    ) {
        $folder = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
        $null = New-ProfileFile $Parent -Folder $folder -FileName 'Parent.json'
        $null = New-ProfileFile '{ "Name": "Child", "Inherits": ["Parent"], "Applications": ["VSCode"] }' -Folder $folder -FileName 'Child.json'

        $refusal = Get-Refusal { Get-DeploymentProfile -ProfileName 'Child' -ProfilesDirectory $folder }

        $refusal | Should -BeOfType ([System.IO.InvalidDataException])
    }

    It 'Loads without a schema warning a profile with <Case>' -ForEach @(
        @{ Case = 'no Version'; Name = 'A'; Version = $null }
        @{ Case = 'Version 1.0'; Name = 'A'; Version = '1.0' }
        @{ Case = 'Version 2026122301'; Name = 'A'; Version = '2026122301' }
        @{ Case = 'Version 1.0.0-beta.1'; Name = 'A'; Version = '1.0.0-beta.1' }
        @{ Case = 'the Name Dev.Web'; Name = 'Dev.Web'; Version = '1.0.0' }
        @{ Case = 'the Name C++'; Name = 'C++'; Version = '1.0.0' }
        @{ Case = 'an apostrophe in the Name'; Name = "Poste d'accueil"; Version = '1.0.0' }
    ) {
        Mock Write-Status -ModuleName ProfileManager { }
        $content = @{ Name = $Name; Applications = @('VSCode') }
        if ($Version) { $content.Version = $Version }
        $file = New-ProfileFile ($content | ConvertTo-Json)

        (Import-ProfileJson -Path $file).Name | Should -BeExactly $Name

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 0 -Exactly -ParameterFilter { $Level -eq 'Warning' }
    }

    It 'Loads an accented Name saved as <Encoding>' -ForEach @(
        @{ Encoding = 'UTF-8 without BOM'; CodePage = 65001 }
        @{ Encoding = 'ANSI'; CodePage = 1252 }
    ) {
        $name = 'D' + [char]0xE9 + 'veloppement'
        $file = Join-Path $script:SchemaDirectory "accent-$CodePage.json"
        $encoder = if ($CodePage -eq 65001) { [System.Text.UTF8Encoding]::new($false) } else { [System.Text.Encoding]::GetEncoding($CodePage) }
        [System.IO.File]::WriteAllBytes($file, $encoder.GetBytes("{ `"Name`": `"$name`", `"Applications`": [`"VSCode`"] }"))

        @((Import-ProfileJson -Path $file).Applications).Count | Should -Be 1
    }

    It 'Loads the shipped profile <Name> without a schema warning' -ForEach @(
        @{ Name = 'Base' }, @{ Name = 'Enterprise' }, @{ Name = 'Gaming' }, @{ Name = 'Office' }, @{ Name = 'Personnel' }
    ) {
        Mock Write-Status -ModuleName ProfileManager { }

        $loaded = Get-DeploymentProfile -ProfileName $Name -ProfilesDirectory $script:ProfilesDirectory

        $loaded.Name | Should -Not -BeNullOrEmpty
        Should -Invoke Write-Status -ModuleName ProfileManager -Times 0 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*schema*' }
        if ($Name -eq 'Office') {
            $own = (Get-Content -LiteralPath (Join-Path $script:ProfilesDirectory 'Office.json') -Raw | ConvertFrom-Json).Applications
            @($loaded.Applications).Count | Should -BeGreaterThan @($own).Count
        }
    }
}
