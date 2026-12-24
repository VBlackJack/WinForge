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

# Sources that a session of SYSTEM leaves out because they install for one account only

BeforeAll {
    $script:RepositoryRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ScheduledDeployment.psm1') -Force
    # Detection first and in this scope: the orchestrator then uses the same instance
    Get-Module ApplicationDetection, InstallationOrchestrator -All | Remove-Module -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ApplicationDetection.psm1')
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force

    function script:Read-RepositoryJson([string]$RelativePath) {
        Get-Content -LiteralPath (Join-Path $script:RepositoryRoot $RelativePath) -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $script:Database = script:Read-RepositoryJson 'Apps\Database\applications.json'
    $script:OneAccount = (script:Read-RepositoryJson 'Config\schedule-unsupported-apps.json').oneAccountSources

    function script:New-App([string]$AppId) {
        $entry = $script:Database.Applications.$AppId
        [PSCustomObject]@{ AppId = $AppId; Name = $entry.Name; Sources = $entry.Sources; Detection = $entry.Detection }
    }

    function script:Set-Session([bool]$System, $Program = 'winget') {
        $answer = [PSCustomObject]@{ Program = $Program; Refusal = $null; MachineScope = $System; ScopeArguments = @(); QueryTimeoutSeconds = 0 }
        Mock Get-RunnableWinGet { $answer }.GetNewClosure() -ModuleName InstallationOrchestrator
    }
}

Describe 'The list of one-account sources' {
    It 'names thirteen applications of the catalogue that have a Chocolatey source' {
        @($script:OneAccount.ids).Count | Should -Be 13
        foreach ($id in $script:OneAccount.ids) {
            $script:Database.Applications.$id.Sources.Chocolatey | Should -Not -BeNullOrEmpty -Because $id
        }
    }

    It 'leaves out Chocolatey and the direct download only' {
        @($script:OneAccount.sources) -join ',' | Should -BeExactly 'Chocolatey,DirectDownload'
        $script:OneAccount.reason | Should -Not -BeNullOrEmpty
    }

    It 'holds out of reach all of them but those WinGet installs for all users' {
        $expected = @($script:OneAccount.ids | Where-Object { $_ -notin 'Tabby', 'Notion', 'Obsidian' })
        @($script:OneAccount.outOfReach) -join ',' | Should -BeExactly ($expected -join ',')
    }

    It 'says why in both languages' {
        $english = script:Read-RepositoryJson 'Config\Locales\en.json'
        $french = script:Read-RepositoryJson 'Config\Locales\fr.json'
        foreach ($key in 'failure.one_account_sources', 'one_account_list_unreadable') {
            $en = $english.orchestrator; $fr = $french.orchestrator
            foreach ($part in $key -split '\.') { $en = $en.$part; $fr = $fr.$part }
            $en | Should -Match '\{(Sources|Error)\}'
            $fr | Should -Match '\{(Sources|Error)\}'
            $fr | Should -Not -BeExactly $en
        }
    }

    It 'gives the Store package names and the machine paths measured' {
        $applications = $script:Database.Applications
        $applications.Tabby.Detection.AlternatePaths | Should -Contain '%ProgramFiles%\Tabby\Tabby.exe'
        $applications.Obsidian.Detection.AlternatePaths | Should -Contain '%ProgramFiles%\Obsidian\Obsidian.exe'
        $applications.Slack.Detection.StorePackageNames | Should -Contain 'com.tinyspeck.slackdesktop'
        $applications.Slack.Detection.Aliases | Should -Contain '91750D7E.Slack'
        $applications.MicrosoftTeams.Detection.StorePackageNames | Should -Contain 'MSTeams'
        $applications.Notion.Detection.StorePackageNames | Should -Contain 'com.notion.app.desktop.notion'
    }
}

Describe 'Installation by the sources of an application' {
    BeforeEach {
        $script:Tried = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status {} -ModuleName InstallationOrchestrator
        Mock Write-Status {} -ModuleName ApplicationDetection
        Mock Install-ViaWinget { $script:Tried.Add('Winget'); $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaChocolatey { $script:Tried.Add('Chocolatey'); $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaStore { $script:Tried.Add('Store'); $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaDirectDownload { $script:Tried.Add('DirectDownload'); $false } -ModuleName InstallationOrchestrator
    }

    It 'leaves them out as SYSTEM, <Case>, and the failure says why' -ForEach @(
        @{ Case = 'with WinGet'; Program = 'winget'; Forced = $false }
        @{ Case = 'without a WinGet to run'; Program = $null; Forced = $false }
        @{ Case = 'forced'; Program = 'winget'; Forced = $true }
    ) {
        script:Set-Session $true $Program

        $result = Invoke-InstallationMethodSequence -Application (script:New-App 'Tabby') -Force:$Forced

        $script:Tried -join ',' | Should -BeExactly 'Winget'
        $result.Success | Should -BeFalse
        $result.Message | Should -BeLike '*Winget failed*Sources left out (Chocolatey, DirectDownload): run by SYSTEM*'
    }

    It 'gives the reason alone when no source is left' {
        script:Set-Session $true
        $app = script:New-App 'Tabby'
        $app.Sources = [PSCustomObject]@{ Chocolatey = 'tabby'; DirectUrl = 'https://example.invalid/tabby.exe' }

        $result = Invoke-InstallationMethodSequence -Application $app

        $script:Tried.Count | Should -Be 0
        $result.Message | Should -BeLike 'Sources left out (Chocolatey, DirectDownload): run by SYSTEM*'
        @($result.FailureReasons).Count | Should -Be 1
    }

    It 'keeps Chocolatey first as SYSTEM for an application that is not listed' {
        script:Set-Session $true

        $result = Invoke-InstallationMethodSequence -Application (script:New-App 'GoogleChrome')

        $script:Tried[0] | Should -BeExactly 'Chocolatey'
        $result.Message | Should -Not -BeLike '*left out*'
    }

    It 'changes nothing for a session that is not SYSTEM' {
        script:Set-Session $false

        $result = Invoke-InstallationMethodSequence -Application (script:New-App 'Tabby')

        $script:Tried -join ',' | Should -BeExactly 'Winget,Chocolatey,DirectDownload'
        $result.Message | Should -Not -BeLike '*left out*'
    }

    It 'tries every source, with a warning, when the list is <Case>' -ForEach @(
        @{ Case = 'absent'; Content = $null }
        @{ Case = 'not JSON'; Content = '{"oneAccountSources":' }
        @{ Case = 'without the key'; Content = '{"applications":[]}' }
    ) {
        script:Set-Session $true
        $path = Join-Path $TestDrive "list-$([guid]::NewGuid().ToString('N')).json"
        if ($Content) { Set-Content -LiteralPath $path -Value $Content -Encoding UTF8 }
        $module = (Get-Command Get-LeftOutSource).Module
        $previous = & $module { $script:OneAccountListPath }
        try {
            & $module { param($value) $script:OneAccountListPath = $value } $path
            $null = Invoke-InstallationMethodSequence -Application (script:New-App 'Tabby')
        }
        finally {
            & $module { param($value) $script:OneAccountListPath = $value } $previous
        }

        $script:Tried -join ',' | Should -BeExactly 'Chocolatey,DirectDownload,Winget'
        Should -Invoke Write-Status -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            $Level -eq 'Warning' -and $Message -like 'The list of sources to leave out under SYSTEM cannot be read*'
        }
    }
}

Describe 'Update of an installed application' {
    BeforeEach {
        Mock Write-Status {} -ModuleName InstallationOrchestrator
        Mock Test-CommandExists { $Name -eq 'choco' } -ModuleName InstallationOrchestrator
        Mock Test-ChocolateyPackageInstalled { $true } -ModuleName InstallationOrchestrator
        Mock Get-RunnableChocolatey { [PSCustomObject]@{ Program = 'choco'; Refusal = $null } } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0; Output = '' } } -ModuleName InstallationOrchestrator
    }

    It 'does not use Chocolatey as SYSTEM for a listed application, and says why' {
        script:Set-Session $true

        $result = Invoke-ApplicationUpgrade -Application (script:New-App 'Tabby')

        $result.UpdateUnavailable | Should -BeTrue
        $result.Message | Should -BeLike '*cannot update it: Sources left out (Chocolatey): run by SYSTEM*'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 0 -Exactly
    }

    It 'uses Chocolatey as before for <Case>' -ForEach @(
        @{ Case = 'a session that is not SYSTEM'; System = $false; Id = 'Tabby' }
        @{ Case = 'an application that is not listed'; System = $true; Id = 'GoogleChrome' }
    ) {
        script:Set-Session $System

        (Invoke-ApplicationUpgrade -Application (script:New-App $Id)).Method | Should -Be 'Chocolatey'
    }
}

Describe 'A copy that an earlier schedule installed for SYSTEM alone' {
    BeforeAll {
        $script:Profile = Join-Path $TestDrive 'Windows\System32\config\systemprofile\AppData\Local'
        $script:Library = Join-Path $TestDrive 'chocolatey\lib'
        $script:PreviousLocal = $env:LOCALAPPDATA
        $script:PreviousPrograms = $env:ProgramFiles
        $env:LOCALAPPDATA = $script:Profile
        $env:ProgramFiles = Join-Path $TestDrive 'Program Files'
        $script:Key = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Discord'

        function script:New-OldCopy([string[]]$Proofs) {
            Remove-Item -LiteralPath $script:Profile, $script:Library, $env:ProgramFiles -Recurse -Force -ErrorAction SilentlyContinue
            if ($Proofs -contains 'file') {
                foreach ($file in 'Programs\Tabby\Tabby.exe', 'BraveSoftware\Brave-Browser\Application\brave.exe') {
                    $null = New-Item -ItemType File -Path (Join-Path $script:Profile $file) -Force
                }
            }
            if ($Proofs -contains 'Chocolatey') {
                foreach ($id in 'tabby', 'discord', 'brave') {
                    $null = New-Item -ItemType File -Path (Join-Path $script:Library "$id\$id.nupkg") -Force
                }
            }
        }
    }

    AfterAll {
        $env:LOCALAPPDATA = $script:PreviousLocal
        $env:ProgramFiles = $script:PreviousPrograms
    }

    BeforeEach {
        $script:Tried = [System.Collections.Generic.List[string]]::new()
        $script:KeyPresent = $false
        foreach ($module in 'InstallationOrchestrator', 'ApplicationDetection') {
            Mock Write-Status {} -ModuleName $module
        }
        # No winget list, no uninstall entry of this PC, and no registry of this account
        Mock Get-RunnableWinGet { [PSCustomObject]@{ Program = $null; Refusal = $null; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName ApplicationDetection
        Mock Get-RegistryInstalledApp {} -ModuleName ApplicationDetection
        Mock Test-RegistryKey { $script:KeyPresent -and $Path -eq $script:Key } -ModuleName ApplicationDetection
        Mock Get-ChocolateyLibraryPath { $script:Library } -ModuleName ApplicationDetection
        Mock Test-EnvironmentRestriction { @{ Restricted = $false } } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $script:Tried.Add('Winget'); $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaChocolatey { $script:Tried.Add('Chocolatey'); $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaDirectDownload { $script:Tried.Add('DirectDownload'); $false } -ModuleName InstallationOrchestrator
    }

    It '<Id> is <Expected> as SYSTEM=<System> with <Proofs>' -ForEach @(
        @{ Id = 'Tabby'; Proofs = @('file'); System = $true; Expected = 'installed again' }
        @{ Id = 'Tabby'; Proofs = @('Chocolatey'); System = $true; Expected = 'installed again' }
        @{ Id = 'Discord'; Proofs = @('key'); System = $true; Expected = 'installed again' }
        @{ Id = 'Tabby'; Proofs = @('file', 'Chocolatey'); System = $true; Expected = 'installed again' }
        @{ Id = 'Discord'; Proofs = @('key', 'Chocolatey'); System = $true; Expected = 'installed again' }
        @{ Id = 'Tabby'; Proofs = @('file'); System = $false; Expected = 'already there' }
        @{ Id = 'Tabby'; Proofs = @('Chocolatey'); System = $false; Expected = 'already there' }
        @{ Id = 'Discord'; Proofs = @('key'); System = $false; Expected = 'already there' }
        @{ Id = 'Tabby'; Proofs = @('file', 'Chocolatey'); System = $false; Expected = 'already there' }
        # Brave has no Chocolatey source any more, and its rule looks for all users only
        @{ Id = 'BraveBrowser'; Proofs = @('file', 'Chocolatey'); System = $true; Expected = 'installed again' }
    ) {
        script:New-OldCopy $Proofs
        $script:KeyPresent = $Proofs -contains 'key'
        script:Set-Session $System
        $account = $System
        Mock Test-SystemAccount { $account }.GetNewClosure() -ModuleName ApplicationDetection
        $there = $Expected -eq 'already there'
        $app = script:New-App $Id

        $result = Install-Application -Application $app -SkipRollbackJournal

        [bool]$result.AlreadyInstalled | Should -Be $there
        $script:Tried.Count -eq 0 | Should -Be $there
        Test-ApplicationInstalled -Application $app | Should -Be $there
        (Get-ApplicationsInstallationStatus -Applications @($app) 6>$null)[$Id].IsInstalled | Should -Be $there
    }

    It 'counts a copy for all users as SYSTEM, beside the old one' {
        script:New-OldCopy 'file', 'Chocolatey'
        $null = New-Item -ItemType File -Path (Join-Path $env:ProgramFiles 'Tabby\Tabby.exe') -Force
        script:Set-Session $true
        Mock Test-SystemAccount { $true } -ModuleName ApplicationDetection

        (Install-Application -Application (script:New-App 'Tabby') -SkipRollbackJournal).AlreadyInstalled | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Profile 'Programs\Tabby\Tabby.exe') | Should -BeTrue
    }

    It 'is not proven either by the detection of the parallel jobs' {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\ParallelDetection.psm1') -Force
        script:New-OldCopy 'file', 'Chocolatey'
        Mock Test-SystemAccount { $true } -ModuleName ApplicationDetection
        Mock Get-ParallelWingetList { '' } -ModuleName ParallelDetection

        Test-AppInstalledParallel -App (script:New-App 'Tabby') | Should -BeFalse
    }
}

Describe 'The scheduled copy of the engine' {
    It 'holds the list, read from the folder of the running engine' {
        Mock Set-ScheduledItemOwner {} -ModuleName ScheduledDeployment
        $copy = Join-Path $TestDrive 'engine'

        InModuleScope ScheduledDeployment -Parameters @{ Source = $script:RepositoryRoot; Destination = $copy } {
            param($Source, $Destination)
            Copy-ScheduledEngine -SourceRoot $Source -Destination $Destination
        }

        $relative = 'Config\schedule-unsupported-apps.json'
        (Get-FileHash -LiteralPath (Join-Path $copy $relative)).Hash |
            Should -Be (Get-FileHash -LiteralPath (Join-Path $script:RepositoryRoot $relative)).Hash
        $read = & (Get-Command Get-LeftOutSource).Module { $script:OneAccountListPath }
        $read | Should -Be (Join-Path $script:RepositoryRoot $relative)
    }
}
