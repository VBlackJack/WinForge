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

Describe 'Console application selection' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
        Initialize-Localization -Locale 'en'
        Import-Module $script:GUIPath -Force -ErrorAction Stop
        Import-Module (Join-Path $script:ModuleRoot 'JsonSchemaValidation.psm1') -Force

        $script:SelectionRoot = Join-Path $TestDrive 'selection'
        New-Item -ItemType Directory -Path (Join-Path $script:SelectionRoot 'Profiles') -Force | Out-Null
        $script:PreviousState = & (Get-Module WinForgeGUI) {
            @{ Root = $script:RepositoryRoot; Database = $script:AppDatabase; Tags = $script:DatabaseTagsCache }
        }

        # One category and one tag: the shortest lists the menu can show
        & (Get-Module WinForgeGUI) {
            param($root)
            $script:RepositoryRoot = $root
            $script:AppDatabase = @{
                VSCode = [PSCustomObject]@{ Name = 'VSCode'; Category = 'Dev'; Tags = @('code') }
                Git    = [PSCustomObject]@{ Name = 'Git'; Category = 'Dev'; Tags = @() }
            }
            $script:DatabaseTagsCache = $null
        } $script:SelectionRoot

        # Answers one prompt at a time, and fails instead of looping forever
        function Set-Answers {
            param([string[]]$Answers)
            $script:Answers = [System.Collections.Generic.Queue[string]]::new()
            foreach ($answer in $Answers) { $script:Answers.Enqueue($answer) }
        }
    }

    AfterAll {
        & (Get-Module WinForgeGUI) {
            param($state)
            $script:RepositoryRoot = $state.Root
            $script:AppDatabase = $state.Database
            $script:DatabaseTagsCache = $state.Tags
        } $script:PreviousState
    }

    BeforeEach {
        Mock Show-Header -ModuleName WinForgeGUI { }
        Mock Show-Footer -ModuleName WinForgeGUI { }
        Mock Read-Host -ModuleName WinForgeGUI {
            if ($script:Answers.Count -eq 0) { throw 'The menu asked one question too many' }
            $script:Answers.Dequeue()
        }
    }

    It 'Returns <Expected> for <Case>' -ForEach @(
        @{ Case = 'Done at once'; Keys = @('0'); Expected = @() }
        @{ Case = 'Done with one application'; Keys = @('4', 'VSCode', '0'); Expected = @('VSCode') }
        @{ Case = 'Done with two applications'; Keys = @('4', 'VSCode', '4', 'Git', '0'); Expected = @('VSCode', 'Git') }
        @{ Case = 'the same application twice'; Keys = @('4', 'Git', '4', 'Git', '0'); Expected = @('Git') }
        @{ Case = 'removal down to none'; Keys = @('4', 'VSCode', '6', 'VSCode', '0'); Expected = @() }
        @{ Case = 'removal down to one'; Keys = @('4', 'VSCode', '4', 'Git', '6', 'VSCode', '0'); Expected = @('Git') }
        @{ Case = 'view then Done'; Keys = @('4', 'VSCode', '5', '', '0'); Expected = @('VSCode') }
        @{ Case = 'a search that finds nothing'; Keys = @('3', 'nothing-like-this', '0'); Expected = @() }
        @{ Case = 'cancel in the categories and in the tags'; Keys = @('1', '0', '2', '0', '0'); Expected = @() }
        @{ Case = 'the only category'; Keys = @('1', '1', '0'); Expected = @('Git', 'VSCode') }
        @{ Case = 'the only tag'; Keys = @('2', '1', '0'); Expected = @('VSCode') }
    ) {
        Set-Answers $Keys

        $result = @(InModuleScope WinForgeGUI { Select-ApplicationsFromDatabase })

        ($result | Sort-Object) -join ',' | Should -BeExactly (($Expected | Sort-Object) -join ',')
        $result.Count | Should -Be $Expected.Count
        $script:Answers.Count | Should -Be 0
    }

    It 'Writes a valid profile for <Count> application(s) picked from the database' -ForEach @(
        @{ Keys = @('0'); Count = 0 }
        @{ Keys = @('4', 'VSCode', '0'); Count = 1 }
        @{ Keys = @('4', 'VSCode', '4', 'Git', '0'); Count = 2 }
    ) {
        Set-Answers (@('Picked', 'd', 'N', '1') + $Keys + @('Y', ''))
        $file = Join-Path $script:SelectionRoot 'Profiles\Picked.json'
        Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        $result = Test-DeploymentProfile -ProfilePath $file
        $result.IsValid | Should -BeTrue -Because ($result.Errors -join '; ')
        $written = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        $written.Applications -is [array] | Should -BeTrue
        @($written.Applications).Count | Should -Be $Count
    }

    It 'Writes the profile named "<Name>"' -ForEach @(
        @{ Name = 'my.profile' }
        @{ Name = 'Dev 1.2' }
    ) {
        Set-Answers @($Name, 'd', 'N', '2', 'VSCode', 'Y', '')
        $file = Join-Path $script:SelectionRoot "Profiles\$Name.json"

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).Name | Should -BeExactly $Name
        Remove-Item -LiteralPath $file
    }

    It 'Deploys x.json.json under the name "x.json", beside x.json' {
        $root = Join-Path $TestDrive 'dotted'
        $folder = Join-Path $root 'Profiles'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        foreach ($name in @('x', 'x.json')) {
            Set-Content -LiteralPath (Join-Path $folder "$name.json") -Value '{ "Name": "P", "Version": "1.0.0", "Applications": [] }'
        }
        $seen = Join-Path $root 'seen.txt'
        Set-Content -LiteralPath (Join-Path $root 'Deploy-Win11Environment.ps1') -Value "param([string]`$ProfileName, [switch]`$TestMode) Set-Content -LiteralPath '$seen' -Value `$ProfileName; exit 0"
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $root
        try {
            # Profiles are listed by file name: x.json then x.json.json
            $files = @(Get-ChildItem -LiteralPath $folder -Filter '*.json')
            $number = 1 + [array]::IndexOf([string[]]$files.Name, 'x.json.json')
            Set-Answers @("$number", '3', 'Y', '')

            InModuleScope WinForgeGUI { Show-DeployProfileMenu } | Out-Null
        }
        finally {
            & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:SelectionRoot
        }

        $asked = Get-Content -LiteralPath $seen
        $asked | Should -BeExactly 'x.json'
        Import-Module (Join-Path $script:ModuleRoot 'ProfileManager.psm1') -Force
        Get-ProfilePath -ProfileName $asked -ProfilesDirectory $folder | Should -Be (Join-Path $folder 'x.json.json')
    }

    It 'Asks for the name again after "<Refused>", which the engine cannot load' -ForEach @(
        @{ Refused = '' }
        @{ Refused = 'my..profile' }
        @{ Refused = 'a/b' }
        @{ Refused = 'x' * 65 }
    ) {
        Set-Answers @($Refused, 'Renamed', 'd', 'N', '2', 'VSCode', 'Y', '')
        $file = Join-Path $script:SelectionRoot 'Profiles\Renamed.json'
        Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).Name | Should -BeExactly 'Renamed'
        $script:Answers.Count | Should -Be 0
    }

    It 'Saves an empty array, not a null entry, when Done is chosen at once' {
        Set-Answers @('Nothing', 'd', 'N', '1', '0', 'Y', '')

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        $file = Join-Path $script:SelectionRoot 'Profiles\Nothing.json'
        Get-Content -LiteralPath $file -Raw | Should -Match '"Applications":\s*\[\s*\]'
    }

    It 'Offers a parent list of <Count> and takes "<Key>" as <Case>' -ForEach @(
        @{ Count = 1; Key = '1'; Expected = @('Alpha'); Case = 'the only profile' }
        @{ Count = 1; Key = '0'; Expected = @(); Case = 'no parent' }
        @{ Count = 2; Key = '0'; Expected = @(); Case = 'no parent' }
    ) {
        $folder = Join-Path $script:SelectionRoot 'Profiles'
        Remove-Item -Path (Join-Path $folder '*.json') -ErrorAction SilentlyContinue
        foreach ($name in @('Alpha', 'Beta')[0..($Count - 1)]) {
            Set-Content -LiteralPath (Join-Path $folder "$name.json") -Value "{ `"Name`": `"$name`", `"Applications`": [] }"
        }
        Set-Answers @('Child', 'd', 'Y', $Key, '2', 'VSCode', 'Y', '')

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        $written = Get-Content -LiteralPath (Join-Path $folder 'Child.json') -Raw | ConvertFrom-Json
        $written.Inherits -is [array] | Should -BeTrue
        (@($written.Inherits) -join ',') | Should -BeExactly ($Expected -join ',')
    }

    It 'Opens the only entry of <Browser>, holding one application' -ForEach @(
        @{ Browser = 'Show-ApplicationsByCategory' }
        @{ Browser = 'Show-ApplicationsByTag' }
    ) {
        $previous = & (Get-Module WinForgeGUI) {
            $script:AppDatabase
            $script:AppDatabase = @{ VSCode = $script:AppDatabase['VSCode'] }
            $script:DatabaseTagsCache = $null
        }
        try {
            Set-Answers @('1', '')

            InModuleScope WinForgeGUI -Parameters @{ Browser = $Browser } { & $Browser } | Out-Null

            $script:Answers.Count | Should -Be 0
        }
        finally {
            & (Get-Module WinForgeGUI) {
                param($database)
                $script:AppDatabase = $database
                $script:DatabaseTagsCache = $null
            } $previous
        }
    }

    It 'Goes back from <Browser> on 0 without opening an entry' -ForEach @(
        @{ Browser = 'Show-ApplicationsByCategory' }
        @{ Browser = 'Show-ApplicationsByTag' }
        @{ Browser = 'Show-ProfileBrowser' }
    ) {
        $folder = Join-Path $script:SelectionRoot 'Profiles'
        Remove-Item -Path (Join-Path $folder '*.json') -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $folder 'Alpha.json') -Value '{ "Name": "Alpha", "Version": "1.0", "Description": "d", "Applications": [] }'
        Set-Answers @('0')

        InModuleScope WinForgeGUI -Parameters @{ Browser = $Browser } { & $Browser } | Out-Null

        $script:Answers.Count | Should -Be 0
        Should -Invoke Show-Header -ModuleName WinForgeGUI -Times 1 -Exactly
    }

    It 'Opens the only profile of the profile browser' {
        $folder = Join-Path $script:SelectionRoot 'Profiles'
        Remove-Item -Path (Join-Path $folder '*.json') -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $folder 'Alpha.json') -Value '{ "Name": "Alpha", "Version": "1.0", "Description": "d", "Inherits": [], "Applications": [] }'
        Set-Answers @('1', '')

        InModuleScope WinForgeGUI { Show-ProfileBrowser } | Out-Null

        $script:Answers.Count | Should -Be 0
    }

    It 'Offers the only profile to the deployment menu' {
        $folder = Join-Path $script:SelectionRoot 'Profiles'
        Remove-Item -Path (Join-Path $folder '*.json') -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Join-Path $folder 'Alpha.json') -Value '{ "Name": "Alpha", "Version": "1.0", "Applications": [] }'
        # Cancel at the mode question: nothing is deployed
        Set-Answers @('1', '0')

        InModuleScope WinForgeGUI { Show-DeployProfileMenu } | Out-Null

        $script:Answers.Count | Should -Be 0
    }
}

Describe 'Console profile menus with optional properties' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
        Initialize-Localization -Locale 'en'
        Import-Module $script:GUIPath -Force -ErrorAction Stop

        $script:MinimalRoot = Join-Path $TestDrive 'minimal'
        $folder = Join-Path $script:MinimalRoot 'Profiles'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        # The broken file sorts first: it must not hide the one after it
        Set-Content -LiteralPath (Join-Path $folder 'Aaa.json') -Value '{ not json'
        Set-Content -LiteralPath (Join-Path $folder 'Bare.json') -Value '{ "Name": "Bare", "Applications": [ { "AppId": "VSCode" }, { "Name": "Git" } ] }'

        $script:MinimalPreviousRoot = & (Get-Module WinForgeGUI) { $script:RepositoryRoot }
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:MinimalRoot

        function Set-Answers {
            param([string[]]$Answers)
            $script:Answers = [System.Collections.Generic.Queue[string]]::new()
            foreach ($answer in $Answers) { $script:Answers.Enqueue($answer) }
        }
    }

    AfterAll {
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:MinimalPreviousRoot
    }

    BeforeEach {
        $script:Shown = [System.Collections.Generic.List[string]]::new()
        Mock Show-Header -ModuleName WinForgeGUI { }
        Mock Show-Footer -ModuleName WinForgeGUI { }
        Mock Write-Host -ModuleName WinForgeGUI { $script:Shown.Add("$Object") }
        Mock Read-Host -ModuleName WinForgeGUI {
            if ($script:Answers.Count -eq 0) { throw 'The menu asked one question too many' }
            $script:Answers.Dequeue()
        }
    }

    It 'Lists and opens a profile without Inherits, Version or Description' {
        Set-Answers @('2', '')

        InModuleScope WinForgeGUI { Show-ProfileBrowser } | Out-Null

        $text = $script:Shown -join "`n"
        $text | Should -Match 'Aaa'
        $text | Should -Match '2\. Bare \(vUnknown\)'
        $text | Should -Match '- VSCode'
        $text | Should -Match '- Git'
        $script:Answers.Count | Should -Be 0
    }

    It 'Offers it for deployment' {
        # Cancel at the mode question: nothing is deployed
        Set-Answers @('2', '0')

        InModuleScope WinForgeGUI { Show-DeployProfileMenu } | Out-Null

        ($script:Shown -join "`n") | Should -Match '2\. Bare \(vUnknown\) - 2 apps'
        $script:Answers.Count | Should -Be 0
    }

    It 'Says why a broken profile cannot be opened' {
        Set-Answers @('1', '')

        InModuleScope WinForgeGUI { Show-ProfileBrowser } | Out-Null

        $script:Answers.Count | Should -Be 0
    }
}

Describe 'Console menus with zero or one item' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
        Initialize-Localization -Locale 'en'
        Import-Module $script:GUIPath -Force -ErrorAction Stop

        $script:FewRoot = Join-Path $TestDrive 'few'
        New-Item -ItemType Directory -Path (Join-Path $script:FewRoot 'Profiles') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:FewRoot 'Profiles\Alpha.json') -Value '{ "Name": "Alpha", "Applications": [] }'

        $script:FewState = & (Get-Module WinForgeGUI) {
            @{ Root = $script:RepositoryRoot; Database = $script:AppDatabase; Tags = $script:DatabaseTagsCache }
        }
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:FewRoot

        function Set-Answers {
            param([string[]]$Answers)
            $script:Answers = [System.Collections.Generic.Queue[string]]::new()
            foreach ($answer in $Answers) { $script:Answers.Enqueue($answer) }
        }

        function Set-Database {
            param([hashtable]$Database)
            & (Get-Module WinForgeGUI) {
                param($value)
                $script:AppDatabase = $value
                $script:DatabaseTagsCache = $null
            } $Database
        }
    }

    AfterAll {
        & (Get-Module WinForgeGUI) {
            param($state)
            $script:RepositoryRoot = $state.Root
            $script:AppDatabase = $state.Database
            $script:DatabaseTagsCache = $state.Tags
        } $script:FewState
    }

    BeforeEach {
        Set-Database @{
            VSCode = [PSCustomObject]@{ Name = 'VSCode'; Category = 'Dev'; Tags = @('code') }
            Git    = [PSCustomObject]@{ Name = 'Git'; Category = 'Dev'; Tags = @() }
        }
        $script:Shown = [System.Collections.Generic.List[string]]::new()
        Mock Show-Header -ModuleName WinForgeGUI { $script:Shown.Add("$Title") }
        Mock Show-Footer -ModuleName WinForgeGUI { }
        Mock Write-Host -ModuleName WinForgeGUI { $script:Shown.Add("$Object") }
        Mock Read-Host -ModuleName WinForgeGUI {
            if ($script:Answers.Count -eq 0) { throw 'The menu asked one question too many' }
            $script:Answers.Dequeue()
        }
    }

    It 'Shows a search with <Case>' -ForEach @(
        @{ Case = 'no match'; Term = 'nothing'; Count = 0 }
        @{ Case = 'one match'; Term = 'VSC'; Count = 1 }
    ) {
        Set-Answers @($Term, '')

        InModuleScope WinForgeGUI { Show-ApplicationSearch } | Out-Null

        ($script:Shown -join "`n") | Should -Match "\b$Count\b"
        $script:Answers.Count | Should -Be 0
    }

    It 'Shows the details for <Case>' -ForEach @(
        @{ Case = 'no match'; Term = 'nothing'; Expected = 'nothing' }
        @{ Case = 'one partial match'; Term = 'VSC'; Expected = 'VSCode' }
        @{ Case = 'an application with one tag'; Term = 'VSCode'; Expected = '(?m)^code$' }
        @{ Case = 'an application without tags'; Term = 'Git'; Expected = 'Git' }
    ) {
        Set-Answers @($Term, '')

        InModuleScope WinForgeGUI { Show-ApplicationDetails } | Out-Null

        ($script:Shown -join "`n") | Should -Match $Expected
        $script:Answers.Count | Should -Be 0
    }

    It 'Lists <Count> application(s) on one page' -ForEach @(
        @{ Count = 0 }
        @{ Count = 1 }
    ) {
        $database = @{}
        if ($Count) { $database['Git'] = [PSCustomObject]@{ Name = 'Git' } }
        Set-Database $database
        Set-Answers @('Q')

        InModuleScope WinForgeGUI { Show-AllApplications } | Out-Null

        $script:Answers.Count | Should -Be 0
    }

    It 'Lists a logs folder with <Count> file(s)' -ForEach @(
        @{ Count = 0 }
        @{ Count = 1 }
    ) {
        $logs = Join-Path $script:FewRoot 'Logs'
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        Remove-Item -Path (Join-Path $logs '*.log') -ErrorAction SilentlyContinue
        if ($Count) { Set-Content -LiteralPath (Join-Path $logs 'only.log') -Value 'x' }
        Set-Answers @('')

        InModuleScope WinForgeGUI { Show-LogsDirectory } | Out-Null

        $script:Answers.Count | Should -Be 0
    }

    It 'Says that a name is too long, not that its characters are wrong' {
        Set-Answers @(('x' * 65), 'Short', 'd', 'N', '2', '', 'N', '')

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        $text = $script:Shown -join "`n"
        $text | Should -Match 'too long'
        $text | Should -Not -Match 'Invalid profile name'
    }

    It 'Shows that 0 means no parent' {
        Set-Answers @('Child', 'd', 'Y', '0', '2', '', 'N', '')

        InModuleScope WinForgeGUI { Show-ProfileCreator } | Out-Null

        ($script:Shown -join "`n") | Should -Match '0\. None'
    }
}
