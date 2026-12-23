<#
.SYNOPSIS
    Tests the catalogue writes, the import and the readers of reduced entries.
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
    $script:PreviousLocalAppData = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata'

    $script:Root = Split-Path $PSScriptRoot -Parent
    $script:DatabaseFolder = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'database')
    $script:Database = Join-Path $script:DatabaseFolder 'applications.json'

    function Set-TestCatalogue {
        param([string]$Content = '{"DatabaseVersion":"3.7.2","LastUpdated":"2026-01-01","TotalApplications":1,"Categories":{},"Tags":{},"Applications":{"Kept":{"Name":"Kept","Category":"Utility","Sources":{"Winget":"Vendor.Kept"}}}}')
        Set-Content -Path $script:Database -Value $Content -Encoding UTF8
        InModuleScope ApplicationDatabase -Parameters @{ Path = $script:Database } {
            param($Path)
            $script:DatabasePath = $Path
        }
        Clear-DatabaseCache
    }

    function Get-TestCatalogueIds {
        $database = Get-Content -Path $script:Database -Raw -Encoding UTF8 | ConvertFrom-Json
        @($database.Applications.PSObject.Properties.Name)
    }

    function New-TestImportFile {
        param([string]$Applications)
        $path = Join-Path $TestDrive "import-$([guid]::NewGuid().ToString('N')).json"
        Set-Content -Path $path -Value "{`"Applications`":$Applications}" -Encoding UTF8
        $path
    }

    # Holds every field the previous validation read, so that it cannot fail for another reason
    $script:CompleteEntry = '{"Name":"New","Category":"Utility","Homepage":"","DefaultPriority":50,"Sources":{"Winget":"Vendor.New","Chocolatey":null,"Store":null,"DirectUrl":null}}'

    # Written by v2026090801: its editor sent no empty source key, and its export copies the entry
    $script:OldExport = @'
{
  "ExportDate": "2026-12-23 00:47:27",
  "ExportedFrom": "WinForge",
  "ApplicationCount": 1,
  "Applications": {
    "MyTool": {
      "Name": "My Tool",
      "Category": "Utility",
      "Description": "",
      "Sources": {
        "Winget": "Vendor.MyTool"
      },
      "Detection": {
        "Method": "File",
        "Path": "C:\\Tools\\mytool.exe",
        "VersionKey": "",
        "MinVersion": ""
      },
      "DefaultPriority": 50,
      "DefaultRequired": false,
      "EnvironmentRestrictions": [],
      "Tags": [],
      "LastVerified": "2026-12-23",
      "Verified": false,
      "Homepage": ""
    }
  }
}
'@

    # Copies left by other test files would make -ModuleName ambiguous
    Get-Module -All -Name ApplicationDatabase | Remove-Module -Force
    Import-Module (Join-Path $script:Root 'Modules\ApplicationDatabase.psm1') -Force
}

AfterAll {
    # The module still points at the test catalogue
    Remove-Module ApplicationDatabase -Force -ErrorAction SilentlyContinue
    $env:LOCALAPPDATA = $script:PreviousLocalAppData
}

Describe 'Catalogue writes with the fields the editor omits' {
    BeforeEach { Set-TestCatalogue }

    It 'adds an application that has a WinGet source only, inside a try block' {
        $application = [pscustomobject]@{ AppId = 'OnlyWinget'; Name = 'Only'; Category = 'Utility'; Sources = [pscustomobject]@{ Winget = 'Vendor.Only' } }

        try { $result = Set-Application -Application $application } catch { throw "Set-Application threw: $_" }

        $result.Success | Should -BeTrue
        Get-TestCatalogueIds | Should -Contain 'OnlyWinget'
    }

    It 'reports missing required fields as validation errors' {
        $application = [pscustomobject]@{ Description = 'nothing else' }

        try { $result = Set-Application -Application $application } catch { throw "Set-Application threw: $_" }

        $result.Success | Should -BeFalse
        $result.Errors.Field | Should -Be @('AppId', 'Name', 'Category', 'Sources')
    }

    It 'says why the save failed' {
        New-Item -ItemType Directory -Path "$($script:Database).tmp" | Out-Null

        $result = Import-ApplicationsFromFile -Path (New-TestImportFile "{`"New`":$script:CompleteEntry}")

        $result.Success | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Import of an export written by v2026090801' {
    It 'accepts the entry in <Mode> mode' -ForEach @(
        @{ Mode = 'Merge'; Expected = @('Kept', 'MyTool') }
        @{ Mode = 'Replace'; Expected = @('Kept', 'MyTool') }
        @{ Mode = 'ReplaceAll'; Expected = @('MyTool') }
    ) {
        Set-TestCatalogue
        $path = Join-Path $TestDrive 'old-export.json'
        Set-Content -Path $path -Value $script:OldExport -Encoding UTF8

        $result = Import-ApplicationsFromFile -Path $path -Mode $Mode

        $result.Success | Should -BeTrue
        $result.Added | Should -Be 1
        $result.Errors | Should -BeNullOrEmpty
        Get-TestCatalogueIds | Should -Be $Expected
    }
}

Describe 'Import of entries that cannot all be accepted' {
    It 'skips each malformed entry with its reason and imports the others' {
        Set-TestCatalogue
        $path = New-TestImportFile '{"Text":"not an application","Bare":{},"Good":{"Name":"Good","Category":"Utility","Sources":{"Winget":"Vendor.Good"}}}'

        $result = Import-ApplicationsFromFile -Path $path

        $result.Success | Should -BeTrue
        $result.Added | Should -Be 1
        $result.Skipped | Should -Be 2
        $result.Errors.Count | Should -Be 2
        $result.Errors[0] | Should -Match 'Text'
        Get-TestCatalogueIds | Should -Be @('Kept', 'Good')
    }

    It 'writes nothing in <_> mode when the catalogue cannot be read' -ForEach 'Merge', 'Replace', 'ReplaceAll' {
        Set-TestCatalogue -Content '{ broken'
        $before = Get-Content -Path $script:Database -Raw

        $result = Import-ApplicationsFromFile -Path (New-TestImportFile "{`"Good`":$script:CompleteEntry}") -Mode $_

        $result.Success | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
        Get-Content -Path $script:Database -Raw | Should -BeExactly $before
    }

    It 'keeps the catalogue when ReplaceAll accepts no entry' {
        Set-TestCatalogue

        $result = Import-ApplicationsFromFile -Path (New-TestImportFile '{"Bare":{}}') -Mode ReplaceAll

        $result.Success | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
        $result.Errors.Count | Should -Be 1
        Get-TestCatalogueIds | Should -Be @('Kept')
    }
}

Describe 'Readers of an entry that omits its unused fields' {
    BeforeAll {
        Set-TestCatalogue -Content '{"DatabaseVersion":"3.7.2","LastUpdated":"2026-01-01","TotalApplications":1,"Categories":{},"Tags":{},"Applications":{"Short":{"Name":"Short","Category":"Utility","Tags":[],"Verified":false,"Sources":{"Winget":"Vendor.Short"}}}}'
    }

    It 'counts the sources' {
        $statistics = Get-DatabaseStatistics

        $statistics.AppsWithWinget | Should -Be 1
        $statistics.AppsWithChocolatey | Should -Be 0
        $statistics.AppsWithDirectUrl | Should -Be 0
    }

    It 'checks the sources' {
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 0; Output = 'Vendor.Short' } } -ModuleName ApplicationDatabase
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName ApplicationDatabase

        $result = @(Test-ApplicationSources)

        $result[0].WingetValid | Should -BeTrue
        $result[0].Errors | Should -BeNullOrEmpty
    }

    It 'records a rollback entry' {
        Get-Module -All -Name StateManager | Remove-Module -Force
        Import-Module (Join-Path $script:Root 'Modules\StateManager.psm1') -Force
        Mock Add-RollbackEntry {} -ModuleName StateManager
        $application = [pscustomobject]@{ Name = 'Short'; Sources = [pscustomobject]@{ Chocolatey = 'short' } }

        Add-InstallationRollbackEntry -Application $application -Result @{ Success = $true; AlreadyInstalled = $false; Method = 'Winget' } -WasInstalled $false

        Should -Invoke Add-RollbackEntry -ModuleName StateManager -Times 1 -Exactly -ParameterFilter { -not $Identifier }
    }

    It 'evaluates a Store application without a package name' {
        Import-Module (Join-Path $script:Root 'Modules\ParallelDetection.psm1') -Force
        $application = [pscustomobject]@{ Name = 'Short'; Detection = [pscustomobject]@{ Method = 'StoreApp' } }

        Test-StoreAppDetection -App $application -WingetListCache 'Name Id' | Should -BeFalse
    }

    It 'validates the catalogue from a strict script such as Run-All-Checks' {
        # The validator reads the catalogue next to it, so it runs on a copy of the tree
        $repo = Join-Path $TestDrive 'repo'
        foreach ($folder in 'Core', 'Modules', 'Config', 'Tools') {
            Copy-Item -Path (Join-Path $script:Root $folder) -Destination (Join-Path $repo $folder) -Recurse
        }
        $folder = New-Item -ItemType Directory -Path (Join-Path $repo 'Apps\Database')
        Copy-Item -Path $script:Database -Destination (Join-Path $folder 'applications.json')
        $validator = (Join-Path $repo 'Tools\Validate-AppDatabase.ps1').Replace("'", "''")
        $shell = (Get-Process -Id $PID).Path

        # The error id is read rather than the message, which is translated
        $command = "Set-StrictMode -Version Latest; `$ErrorActionPreference = 'Stop'; " +
            "try { & '$validator' | Out-Null } catch { 'CAUGHT ' + `$_.FullyQualifiedErrorId }"
        $report = & $shell -NoProfile -NonInteractive -Command $command 2>&1 | Out-String

        $report | Should -Not -Match 'CAUGHT'
    }
}

Describe 'Entries written from partial data' {
    BeforeEach { Set-TestCatalogue }

    It 'completes an imported entry that holds only a name, a category and a source' {
        $path = New-TestImportFile '{"Good":{"Name":"Good","Category":"Utility","Sources":{"Winget":"Vendor.Good"}}}'

        (Import-ApplicationsFromFile -Path $path).Success | Should -BeTrue
        $stored = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Good

        $stored.Sources.PSObject.Properties.Name | Should -Be @('Winget', 'Chocolatey', 'Store', 'DirectUrl')
        $profileApplication = ConvertTo-ProfileApplication -App (Get-ApplicationById -AppId 'Good')
        $profileApplication.Priority | Should -Be 50
        $profileApplication.Required | Should -BeFalse
        (Get-DatabaseStatistics).VerifiedApps | Should -Be 0
        @(Get-AllApplications -Tag 'absent') | Should -BeNullOrEmpty
        @(Get-AllApplications -Verified) | Should -BeNullOrEmpty
    }

    It 'keeps the values the imported file does hold' {
        $path = New-TestImportFile '{"Good":{"Name":"Good","Category":"Utility","DefaultPriority":7,"Tags":["mine"],"Sources":{"Winget":"Vendor.Good"}}}'

        (Import-ApplicationsFromFile -Path $path).Success | Should -BeTrue
        $stored = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Good

        $stored.DefaultPriority | Should -Be 7
        $stored.Tags | Should -Be @('mine')
    }

    It 'stores the four source keys and the install method of a new application' {
        $application = [pscustomobject]@{ AppId = 'Feature'; Name = 'Feature'; Category = 'Utility'; InstallMethod = 'WindowsFeature'; InstallArguments = '' }

        (Set-Application -Application $application).Success | Should -BeTrue
        $stored = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Feature

        $stored.InstallMethod | Should -Be 'WindowsFeature'
        $stored.Sources.PSObject.Properties.Name | Should -Be @('Winget', 'Chocolatey', 'Store', 'DirectUrl')
        $stored.PSObject.Properties['InstallArguments'] | Should -BeNullOrEmpty
        $stored.PSObject.Properties['AppId'] | Should -BeNullOrEmpty
    }

    It 'restores a removed entry exactly, and never over another one' {
        $entry = '{"Name":"Full","Category":"Utility","Dependencies":["Kept"],"Sources":{"Winget":"Vendor.Full"}}' | ConvertFrom-Json

        (Restore-Application -AppId 'Full' -Entry $entry).Success | Should -BeTrue
        $stored = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Full

        ($stored | ConvertTo-Json -Depth 5 -Compress) | Should -BeExactly ($entry | ConvertTo-Json -Depth 5 -Compress)
        (Restore-Application -AppId 'Kept' -Entry $entry).Success | Should -BeFalse
    }

    It 'overwrites an entry when asked to replace it' {
        $entry = '{"Name":"Before","Category":"Utility","Sources":{"Winget":"Vendor.Before"}}' | ConvertFrom-Json

        (Restore-Application -AppId 'Kept' -Entry $entry -Replace).Success | Should -BeTrue

        (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Kept.Name | Should -Be 'Before'
        Get-TestCatalogueIds | Should -Be @('Kept')
    }
}

Describe 'Installation of an application added with one source' {
    BeforeAll {
        Set-TestCatalogue
        $path = New-TestImportFile '{"Good":{"Name":"Good","Category":"Utility","Sources":{"Winget":"Vendor.Good"}}}'
        $null = Import-ApplicationsFromFile -Path $path
        $script:Imported = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Good
        Get-Module -All -Name InstallationOrchestrator, InstallationMethods | Remove-Module -Force
        Import-Module (Join-Path $script:Root 'Modules\InstallationOrchestrator.psm1') -Force
    }

    AfterAll {
        Get-Module -All -Name InstallationOrchestrator, InstallationMethods | Remove-Module -Force
    }

    It 'reaches the package manager' {
        Mock Write-Status {} -ModuleName InstallationOrchestrator
        Mock Test-CommandExists { $true } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = 'Vendor.Good' } } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $true } -ModuleName InstallationOrchestrator

        $null = Invoke-InstallationMethodSequence -Application $script:Imported

        Should -Invoke Install-ViaWinget -ModuleName InstallationOrchestrator -Times 1 -Exactly
    }

    It 'does not install from a source that was cleared in the editor' {
        Set-TestCatalogue
        $path = New-TestImportFile '{"Two":{"Name":"Two","Category":"Utility","Sources":{"Winget":"Vendor.Two","Chocolatey":"two"}}}'
        $null = Import-ApplicationsFromFile -Path $path
        # The editor saves a cleared field as an absent key
        $edited = ('{"AppId":"Two","Name":"Two","Category":"Utility","Sources":{"Winget":"Vendor.Two"}}' | ConvertFrom-Json)
        (Set-Application -Application $edited).Success | Should -BeTrue
        $stored = (Get-Content -Path $script:Database -Raw | ConvertFrom-Json).Applications.Two
        $stored.Sources.Chocolatey | Should -BeNullOrEmpty

        Mock Write-Status {} -ModuleName InstallationOrchestrator
        Mock Test-CommandExists { $true } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = 'Vendor.Two' } } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaChocolatey { $true } -ModuleName InstallationOrchestrator

        $result = Invoke-InstallationMethodSequence -Application $stored

        Should -Invoke Install-ViaWinget -ModuleName InstallationOrchestrator -Times 1 -Exactly
        Should -Invoke Install-ViaChocolatey -ModuleName InstallationOrchestrator -Times 0 -Exactly
        $result.Success | Should -BeFalse
    }
}
