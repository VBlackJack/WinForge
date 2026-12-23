<#
.SYNOPSIS
    Pester tests for WinForgeGUI module

.DESCRIPTION
    Comprehensive unit tests for WinForge GUI v2.5.0
    Tests GUI initialization and exported functions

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
    $script:GUIPath = Join-Path $script:ModuleRoot 'WinForgeGUI.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Core first
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    Import-Module $script:GUIPath -Force -ErrorAction Stop
}

Describe 'WinForgeGUI Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:GUIPath -Force } | Should -Not -Throw
        }

        It 'Should export Initialize-GUIModules function' {
            Get-Command Initialize-GUIModules -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Show-MainMenu function' {
            Get-Command Show-MainMenu -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Show-Header function' {
            Get-Command Show-Header -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Show-Footer function' {
            Get-Command Show-Footer -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Read-Choice function' {
            Get-Command Read-Choice -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Initialize-GUIModules' {
        It 'Should return boolean' {
            $result = Initialize-GUIModules
            $result | Should -BeOfType [bool]
        }

        It 'Should complete without throwing' {
            { Initialize-GUIModules } | Should -Not -Throw
        }

        It 'Should return true on success' {
            $result = Initialize-GUIModules
            $result | Should -BeTrue
        }

        It 'Should load Core module' {
            Initialize-GUIModules | Out-Null
            Get-Command Write-Status -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Show-Header' {
        It 'Should have Title parameter' {
            $cmd = Get-Command Show-Header
            $cmd.Parameters.ContainsKey('Title') | Should -BeTrue
        }

        It 'Should be a function' {
            $cmd = Get-Command Show-Header
            $cmd.CommandType | Should -Be 'Function'
        }
    }

    Context 'Show-Footer' {
        It 'Should be available as function' {
            Get-Command Show-Footer | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Read-Choice' {
        It 'Should be available as function' {
            Get-Command Read-Choice | Should -Not -BeNullOrEmpty
        }

        It 'Should have Prompt parameter' {
            $cmd = Get-Command Read-Choice
            $cmd.Parameters.ContainsKey('Prompt') | Should -BeTrue
        }
    }

    Context 'Show-MainMenu' {
        It 'Should be available as function' {
            Get-Command Show-MainMenu | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'WinForgeGUI Integration Tests' {
    Context 'Module Dependencies' {
        It 'Should load all required modules via Initialize-GUIModules' {
            $result = Initialize-GUIModules
            $result | Should -BeTrue
        }

        It 'Should make Core functions available' {
            Initialize-GUIModules | Out-Null
            Get-Command Write-Status -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should be idempotent (multiple initializations safe)' {
            {
                Initialize-GUIModules | Out-Null
                Initialize-GUIModules | Out-Null
                Initialize-GUIModules | Out-Null
            } | Should -Not -Throw
        }
    }

    Context 'Function Availability' {
        It 'All exported functions should be available' {
            Get-Command Initialize-GUIModules | Should -Not -BeNullOrEmpty
            Get-Command Show-MainMenu | Should -Not -BeNullOrEmpty
            Get-Command Show-Header | Should -Not -BeNullOrEmpty
            Get-Command Show-Footer | Should -Not -BeNullOrEmpty
            Get-Command Read-Choice | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'Console profile wizard' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
        Initialize-Localization -Locale 'en'
        Import-Module $script:GUIPath -Force -ErrorAction Stop
        Import-Module (Join-Path $script:ModuleRoot 'JsonSchemaValidation.psm1') -Force

        $script:WizardRoot = Join-Path $TestDrive 'wizard'
        New-Item -ItemType Directory -Path (Join-Path $script:WizardRoot 'Profiles') -Force | Out-Null
        $script:RealRoot = & (Get-Module WinForgeGUI) { $script:RepositoryRoot }
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:WizardRoot
    }

    AfterAll {
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:RealRoot
    }

    It 'Writes a valid profile for <Count> application(s) entered as "<Ids>"' -ForEach @(
        @{ Ids = 'VSCode'; Count = 1 }
        @{ Ids = 'VSCode, Git'; Count = 2 }
        @{ Ids = ''; Count = 0 }
    ) {
        $script:Answers = [System.Collections.Generic.Queue[string]]::new()
        foreach ($answer in 'Mine', 'd', 'N', '2', $Ids, 'Y', '') { $script:Answers.Enqueue($answer) }
        Mock Show-Header -ModuleName WinForgeGUI { }
        Mock Read-Host -ModuleName WinForgeGUI { $script:Answers.Dequeue() }
        $file = Join-Path $script:WizardRoot 'Profiles\Mine.json'
        Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        $result = Test-DeploymentProfile -ProfilePath $file
        $result.IsValid | Should -BeTrue -Because ($result.Errors -join '; ')
        $written = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        $written.Applications -is [array] | Should -BeTrue
        @($written.Applications).Count | Should -Be $Count
    }
}
