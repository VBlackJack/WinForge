<#
.SYNOPSIS
    Pester tests for what WinForge does with winget when it runs as SYSTEM

.DESCRIPTION
    The answer of Get-RunnableWinGet and every native command are mocked: no winget is needed
    or run. A last group guards the engine against starting or looking up winget by name.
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
    Get-Module InstallationOrchestrator, InstallationMethods, ApplicationDetection, WingetCache, PackagedProgramTrust -All | Remove-Module -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationOrchestrator.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\InstallationMethods.psm1') -ErrorAction Stop
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\WingetCache.psm1') -ErrorAction Stop
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ApplicationDetection.psm1') -ErrorAction Stop

    $script:Program = 'C:\Program Files\WindowsApps\fixture\winget.exe'

    function script:New-SystemAnswer {
        [pscustomobject]@{
            Program = $script:Program; Refusal = $null; MachineScope = $true
            ScopeArguments = @('--scope', 'machine'); QueryTimeoutSeconds = 180
        }
    }

    function script:New-UserAnswer {
        [pscustomobject]@{
            Program = 'winget'; Refusal = $null; MachineScope = $false
            ScopeArguments = @(); QueryTimeoutSeconds = 0
        }
    }

    function script:New-Response([int]$ExitCode = 0, [string]$Output = '', [bool]$TimedOut = $false) {
        @{ ExitCode = $ExitCode; Output = $Output; TimedOut = $TimedOut }
    }

    # What winget prints for `show --versions`, the progress spinner included
    function script:New-VersionList([string]$Latest = '2.5.1') {
        "`r   - `r   \ `r   | `r`nFound Fixture [Fixture.Id]`r`nVersion`r`n-------`r`n$Latest`r`n1.0.0`r`n"
    }
}

Describe 'Install-ViaWinget as SYSTEM' {
    BeforeEach {
        Mock Write-Status { } -ModuleName InstallationMethods
        Mock Write-Host { } -ModuleName InstallationMethods
        Mock Start-Sleep { } -ModuleName InstallationMethods
        Mock Get-RunnableWinGet { New-SystemAnswer } -ModuleName InstallationMethods
        Mock Stop-WinGetUse { } -ModuleName InstallationMethods
        Mock Get-InstalledAppVersion { $null } -ModuleName InstallationMethods
        Mock Test-FeatureEnabled { $false } -ModuleName InstallationMethods

        $script:Calls = [System.Collections.Generic.List[object]]::new()
        # One response after the other for each command of winget; the last one stays
        $script:Answers = @{
            show    = @((New-Response -Output (New-VersionList)))
            install = @((New-Response))
            list    = @((New-Response -Output 'No installed package'))
        }
        Mock Invoke-NativeCommandUtf8 {
            $verb = $ArgumentList[0]
            $script:Calls.Add([pscustomobject]@{ Verb = $verb; Program = $FilePath; Arguments = @($ArgumentList); Timeout = $TimeoutSeconds })
            $answers = @($script:Answers[$verb])
            if ($answers.Count -gt 1) { $script:Answers[$verb] = @($answers[1..($answers.Count - 1)]) }
            $answers[0]
        } -ModuleName InstallationMethods
    }

    It 'installs the latest version, by its exact id, for all accounts' {
        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue

        $script:Calls.Verb | Should -Be @('show', 'install')
        $script:Calls[0].Arguments | Should -Be @('show', '--id', 'Fixture.Id', '--exact', '--source', 'winget', '--versions', '--accept-source-agreements')
        $script:Calls[0].Timeout | Should -Be 180
        $install = $script:Calls[1].Arguments
        @($install -eq '--exact').Count | Should -Be 1
        $install -join ' ' | Should -BeLike '*--scope machine*'
        $install -join ' ' | Should -BeLike '*--version 2.5.1*'
        $script:Calls.Program | Should -Be @($script:Program, $script:Program)
    }

    It 'reads a version that holds a plus sign' {
        $script:Answers.show = @((New-Response -Output (New-VersionList '1.2.3+45')))

        $null = Install-ViaWinget -PackageId 'Fixture.Id'

        $script:Calls[1].Arguments -join ' ' | Should -BeLike '*--version 1.2.3+45*'
    }

    It 'never installs without a version: <Case>' -ForEach @(
        @{ Case = 'no list'; Response = @{ ExitCode = 0; Output = 'nothing to see' } }
        @{ Case = 'something that is no version'; Response = @{ ExitCode = 0; Output = "Version`n-------`n<none>`n" } }
        @{ Case = 'a failed query'; Response = @{ ExitCode = -1978335212; Output = "-------`n1.0`n" } }
    ) {
        $script:Answers.show = @($Response)

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        $script:Calls.Verb | Should -Be @('show')
        (Get-LastInstallOutcome).Reason | Should -BeLike 'WinGet did not give the latest version of Fixture.Id*'
    }

    It 'retries a version query that fails for a moment, then installs' {
        $script:Answers.show = @((New-Response -ExitCode -1978335224), (New-Response -Output (New-VersionList)))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue

        $script:Calls.Verb | Should -Be @('show', 'show', 'install')
    }

    It 'installs nothing when the version query keeps failing' {
        $script:Answers.show = @((New-Response -ExitCode -1978335224))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        $script:Calls.Verb | Should -Be @('show', 'show', 'show')
        (Get-LastInstallOutcome).Reason | Should -BeLike '*after 3 attempts*'
    }

    It 'asks the version once when the installation is retried' {
        $script:Answers.install = @((New-Response -ExitCode -1978335224), (New-Response))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue

        $script:Calls.Verb | Should -Be @('show', 'install', 'install')
        @($script:Calls[2].Arguments -eq '--version').Count | Should -Be 1
    }

    It 'stops using winget when the version query gets no answer' {
        $script:Answers.show = @((New-Response -ExitCode -1 -TimedOut $true))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        $script:Calls.Verb | Should -Be @('show')
        Should -Invoke Stop-WinGetUse -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $Seconds -eq 180 }
    }

    It 'keeps using winget when the <Query> query was cut short and got no answer' -ForEach @(
        @{ Query = 'version'; Verb = 'show' }
        @{ Query = 'post-install list'; Verb = 'list' }
    ) {
        $script:Answers.install = @((New-Response -ExitCode 1234))
        $script:Answers[$Verb] = @((New-Response -ExitCode -1 -Output 'Native command timed out' -TimedOut $true))

        @(Install-ViaWinget -PackageId 'Fixture.Id' -TimeoutSeconds 10)[-1] | Should -BeFalse

        @($script:Calls | Where-Object { $_.Verb -eq $Verb })[-1].Timeout | Should -BeLessOrEqual 10
        Should -Invoke Stop-WinGetUse -ModuleName InstallationMethods -Times 0 -Exactly
    }

    It 'keeps using winget when the installed version query was cut short' {
        $script:Answers.list = @((New-Response -ExitCode -1 -TimedOut $true))

        InModuleScope InstallationMethods {
            Get-WingetInstalledVersion -PackageId 'Fixture.Id' -WinGet (Get-RunnableWinGet) -Deadline ([datetime]::UtcNow.AddSeconds(10))
        } | Should -BeNullOrEmpty

        Should -Invoke Stop-WinGetUse -ModuleName InstallationMethods -Times 0 -Exactly
    }

    It 'stops using winget when the installed version query had its full time' {
        $script:Answers.list = @((New-Response -ExitCode -1 -TimedOut $true))

        InModuleScope InstallationMethods {
            Get-WingetInstalledVersion -PackageId 'Fixture.Id' -WinGet (Get-RunnableWinGet) -Deadline ([datetime]::UtcNow.AddSeconds(900))
        } | Should -BeNullOrEmpty

        Should -Invoke Stop-WinGetUse -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter { $Seconds -eq 180 }
    }

    It 'gives the version query no more than the time left' {
        $null = Install-ViaWinget -PackageId 'Fixture.Id' -TimeoutSeconds 90

        $script:Calls[0].Timeout | Should -BeLessOrEqual 90
    }

    It 'says <Text> for exit code <Code>' -ForEach @(
        @{ Code = -1978335216; Text = 'WinGet has no installer of Fixture.Id for all the users of this PC' }
        @{ Code = -1978335140; Text = 'WinGet could not extract the archive of Fixture.Id*' }
        @{ Code = -1978335174; Text = 'Winget installation failed (exit code: -1978335174)' }
    ) {
        $script:Answers.install = @((New-Response -ExitCode $Code))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        (Get-LastInstallOutcome).Reason | Should -BeLike $Text
        $script:Calls.Verb | Should -Be @('show', 'install')
    }

    It 'installs the version a source lock gives, without reading another' {
        @(Install-ViaWinget -PackageId 'Fixture.Id' -Version '1.0')[-1] | Should -BeTrue

        $script:Calls.Verb | Should -Be @('install')
        $script:Calls[0].Arguments -join ' ' | Should -BeLike '*--exact --version 1.0 --scope machine*'
    }

    It 'still compares a locked version with the installed one' {
        $script:Answers.install = @((New-Response -ExitCode -1978335135))
        $script:Answers.list = @((New-Response -Output 'Fixture  Fixture.Id  1.0  winget'))

        @(Install-ViaWinget -PackageId 'Fixture.Id' -Version '2.0')[-1] | Should -BeFalse

        (Get-LastInstallOutcome).Reason | Should -Match '2\.0.*1\.0'
        $script:Calls[-1].Arguments -join ' ' | Should -BeLike '*--scope machine'
        $script:Calls[-1].Timeout | Should -BeLessOrEqual 180
    }

    It 'does not compare the version it read' {
        $script:Answers.install = @((New-Response -ExitCode -1978335135))
        Mock Get-InstalledAppVersion { '1.0' } -ModuleName InstallationMethods

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue
    }

    It 'checks what is installed for all accounts after an unknown code, with a limit' {
        $script:Answers.install = @((New-Response -ExitCode 1234))
        $script:Answers.list = @((New-Response -Output 'Fixture  Fixture.Id  2.5.1  winget'))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeTrue

        $script:Calls[-1].Arguments -join ' ' | Should -BeLike 'list*--scope machine'
        $script:Calls[-1].Timeout | Should -Be 180
    }

    It 'stops using winget when that check gets no answer' {
        $script:Answers.install = @((New-Response -ExitCode 1234))
        $script:Answers.list = @((New-Response -ExitCode -1 -Output 'Native command timed out' -TimedOut $true))

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        Should -Invoke Stop-WinGetUse -ModuleName InstallationMethods -Times 1 -Exactly
    }

    It 'fails with <Case> and runs nothing' -ForEach @(
        @{ Case = 'the refusal'; Refusal = 'refused: fixture'; Text = 'refused: fixture' }
        @{ Case = 'the absence for SYSTEM'; Refusal = $null; Text = 'WinGet is not on this PC for the SYSTEM account*' }
    ) {
        $script:Refusal = $Refusal
        Mock Get-RunnableWinGet { $answer = New-SystemAnswer; $answer.Program = $null; $answer.Refusal = $script:Refusal; $answer } -ModuleName InstallationMethods

        @(Install-ViaWinget -PackageId 'Fixture.Id')[-1] | Should -BeFalse

        (Get-LastInstallOutcome).Reason | Should -BeLike $Text
        $script:Calls.Count | Should -Be 0
    }

    It 'starts nothing for the Store' {
        Mock Test-IsWindowsSandbox { $false } -ModuleName InstallationMethods
        Mock Start-Process { } -ModuleName InstallationMethods

        @(Install-ViaStore -ProductId '9FIXTURE')[-1] | Should -BeFalse

        (Get-LastInstallOutcome).Reason | Should -BeLike '*installs 9FIXTURE for one account*'
        $script:Calls.Count | Should -Be 0
        Should -Invoke Start-Process -ModuleName InstallationMethods -Times 0 -Exactly
    }

    It 'leaves a session that is not SYSTEM as it was' {
        Mock Get-RunnableWinGet { New-UserAnswer } -ModuleName InstallationMethods
        $script:Answers.install = @((New-Response -ExitCode 1234))

        $null = Install-ViaWinget -PackageId 'Fixture.Id'

        $script:Calls.Verb | Should -Be @('install', 'list')
        $script:Calls[0].Arguments | Should -Be @('install', '--id', 'Fixture.Id', '--source', 'winget',
            '--accept-package-agreements', '--accept-source-agreements', '--no-upgrade', '--silent')
        $script:Calls[1].Arguments | Should -Be @('list', '--id', 'Fixture.Id', '--exact', '--source', 'winget', '--accept-source-agreements')
        $script:Calls[1].Timeout | Should -BeNullOrEmpty
        $script:Calls.Program | Should -Be @('winget', 'winget')
    }

    It 'keeps the archive code as an ordinary failure outside SYSTEM' {
        Mock Get-RunnableWinGet { New-UserAnswer } -ModuleName InstallationMethods
        $script:Answers.install = @((New-Response -ExitCode -1978335140))

        $null = Install-ViaWinget -PackageId 'Fixture.Id'

        (Get-LastInstallOutcome).Reason | Should -Be 'Winget installation failed (exit code: -1978335140)'
    }
}

Describe 'The order of the sources' {
    BeforeEach {
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Install-ViaWinget { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaChocolatey { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaStore { $false } -ModuleName InstallationOrchestrator
        Mock Install-ViaDirectDownload { $false } -ModuleName InstallationOrchestrator
        $script:App = [pscustomobject]@{
            Name = 'Fixture'; AppId = 'Fixture'
            Sources = [pscustomobject]@{ Winget = 'Fixture.Id'; Chocolatey = 'fixture'; Store = '9FIXTURE'; DirectUrl = 'https://example.invalid/a.exe' }
        }
    }

    It 'puts winget after Chocolatey and the direct download as SYSTEM' {
        Mock Get-RunnableWinGet { New-SystemAnswer } -ModuleName InstallationOrchestrator

        (Invoke-InstallationMethodSequence -Application $script:App).AttemptedMethods |
            Should -Be @('Chocolatey', 'DirectDownload', 'Winget', 'Store')
    }

    It 'keeps the usual order otherwise' {
        Mock Get-RunnableWinGet { New-UserAnswer } -ModuleName InstallationOrchestrator

        (Invoke-InstallationMethodSequence -Application $script:App).AttemptedMethods |
            Should -Be @('Winget', 'Chocolatey', 'Store', 'DirectDownload')
    }

    It 'uses only the source of a lock' {
        Mock Get-RunnableWinGet { New-SystemAnswer } -ModuleName InstallationOrchestrator
        $script:App | Add-Member -NotePropertyName SourceLock -NotePropertyValue ([pscustomobject]@{ Method = 'Winget'; Identifier = 'Fixture.Id'; Version = '1.0' })

        (Invoke-InstallationMethodSequence -Application $script:App).AttemptedMethods | Should -Be @('Winget')
    }
}

Describe 'Rollback of a winget installation' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\StateManager.psm1')
        $script:StateModules = @(Get-Module StateManager -All)
        $script:StatePaths = @($script:StateModules | ForEach-Object { [pscustomobject]@{ Module = $_; Path = & $_ { $script:RollbackStateFile } } })
    }

    BeforeEach {
        foreach ($module in $script:StateModules) { & $module { param($Path) $script:RollbackStateFile = $Path } "$TestDrive/rollback.json" }
        Clear-RollbackState
        Add-RollbackEntry -AppName Fixture -Method Winget -Identifier Fixture.Id
        Mock Write-Status { } -ModuleName StateManager
        Mock Write-Status { } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { @{ ExitCode = 0 } } -ModuleName InstallationOrchestrator
    }

    AfterAll {
        foreach ($saved in $script:StatePaths) { & $saved.Module { param($Path) $script:RollbackStateFile = $Path } $saved.Path }
    }

    It 'uninstalls for all accounts as SYSTEM' {
        Mock Get-RunnableWinGet { New-SystemAnswer } -ModuleName InstallationOrchestrator

        $receipt = InModuleScope InstallationOrchestrator { Invoke-Rollback -Force }

        $receipt.RolledBack | Should -Contain 'Fixture'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq $script:Program -and ($ArgumentList -join ' ') -eq 'uninstall --id Fixture.Id --silent --accept-source-agreements --scope machine'
        }
    }

    It 'fails with the refusal and runs nothing' {
        Mock Get-RunnableWinGet { $answer = New-SystemAnswer; $answer.Program = $null; $answer.Refusal = 'refused: fixture'; $answer } -ModuleName InstallationOrchestrator

        $receipt = InModuleScope InstallationOrchestrator { Invoke-Rollback -Force }

        $receipt.Failed | Should -Contain 'Fixture'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName InstallationOrchestrator -ParameterFilter { $Message -like '*refused: fixture*' }
    }
}

Describe 'Detection as SYSTEM' {
    BeforeEach {
        Clear-WingetCache
        foreach ($module in 'ApplicationDetection', 'WingetCache') {
            Mock Get-RunnableWinGet { New-SystemAnswer } -ModuleName $module
            Mock Stop-WinGetUse { } -ModuleName $module
        }
        $script:Response = New-Response -Output 'Fixture  Fixture.Id  1.2.3  winget'
        foreach ($module in 'ApplicationDetection', 'WingetCache') {
            Mock Invoke-NativeCommandUtf8 { [pscustomobject]$script:Response } -ModuleName $module
        }
    }

    AfterAll {
        Clear-WingetCache
    }

    It 'lists for all accounts, with a limit' {
        Get-CachedWingetList -Force | Should -BeLike '*Fixture.Id*'

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName WingetCache -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq $script:Program -and ($ArgumentList -join ' ') -eq 'list --accept-source-agreements --scope machine' -and $TimeoutSeconds -eq 180
        }
    }

    It 'searches without a scope, with a limit' {
        $null = Get-CachedWingetSearch -Query 'fixture'

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName WingetCache -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join ' ') -eq 'search fixture --accept-source-agreements' -and $TimeoutSeconds -eq 180
        }
    }

    It 'does not cache a <Command> that got no answer' -ForEach @(
        @{ Command = 'list' }
        @{ Command = 'search' }
    ) {
        $script:Response = New-Response -Output 'Native command timed out' -TimedOut $true
        $ask = if ($Command -eq 'list') { { Get-CachedWingetList } } else { { Get-CachedWingetSearch -Query 'silent' } }

        & $ask | Should -BeNullOrEmpty
        & $ask | Should -BeNullOrEmpty

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName WingetCache -Times 2 -Exactly
        Should -Invoke Stop-WinGetUse -ModuleName WingetCache -Times 2 -Exactly -ParameterFilter { $Seconds -eq 180 }
    }

    It 'reads the installed version for all accounts' {
        # Two rows: the version of a single matching row is not read, as before this change
        $script:Response = New-Response -Output "Fixture  Fixture.Id  1.2.3  winget`nFixture  Fixture.Id  1.2.3  winget"

        Get-InstalledAppVersion -WingetId 'Fixture.Id' | Should -Be '1.2.3'

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq $script:Program -and ($ArgumentList -join ' ') -eq 'list --id Fixture.Id --accept-source-agreements --scope machine' -and $TimeoutSeconds -eq 180
        }
    }

    It 'knows no version when the list gets no answer' {
        $script:Response = New-Response -Output 'Fixture.Id 9.9.9 timed out' -TimedOut $true

        Get-InstalledAppVersion -WingetId 'Fixture.Id' | Should -BeNullOrEmpty

        Should -Invoke Stop-WinGetUse -ModuleName ApplicationDetection -Times 1 -Exactly
    }

    It 'asks for one application for all accounts' {
        Mock Get-RegistryInstalledApp { $null } -ModuleName ApplicationDetection
        $app = [pscustomobject]@{ Name = 'WinForgeAbsentFixture'; Sources = [pscustomobject]@{ Winget = 'Fixture.Id' }
            Detection = [pscustomobject]@{ Method = 'File'; Path = 'C:\NonExistent\app.exe' } }

        Test-ApplicationInstalled -Application $app | Should -BeTrue

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join ' ') -eq 'list --id Fixture.Id --exact --accept-source-agreements --scope machine' -and $TimeoutSeconds -eq 180
        }
    }

    It 'asks for a cut id for all accounts' {
        $cut = "Fixture  Vendor.Fixtu$([char]0x2026)  1.0  winget"
        $script:Response = New-Response -Output 'Fixture  Vendor.Fixture  1.0  winget'

        InModuleScope ApplicationDetection -Parameters @{ List = $cut } { param($List) Find-WingetId -WingetList $List -Id 'Vendor.Fixture' } |
            Should -Not -BeNullOrEmpty

        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains '--scope' -and $TimeoutSeconds -eq 180
        }
    }
}

Describe 'No script starts or looks up winget by name' {
    BeforeAll {
        # Starting it, looking it up, or keeping its name to do so
        $script:ByNamePatterns = @(
            "(-FilePath|-Name|Get-Command|CommandName\s*=)\s*['""]?winget(\.exe)?['""]?(?![\w.-])"
            "(^|[|;{(=&])\s*winget(\.exe)?\s+(list|show|search|install|upgrade|uninstall|source|--)"
            "(&|Start-Process)\s*['""]winget(\.exe)?['""]"
        )

        function script:Get-ByNameLine([string[]]$Path) {
            foreach ($file in $Path) {
                # Help blocks name the commands; the line numbers are kept
                $text = [regex]::Replace([IO.File]::ReadAllText($file), '(?s)<#.*?#>', { param($m) $m.Value -replace '[^\n]', '' })
                foreach ($line in $text -split '\r?\n') {
                    if ($line.TrimStart().StartsWith('#')) { continue }
                    if (@($script:ByNamePatterns | Where-Object { $line -cmatch $_ }).Count -gt 0) {
                        [pscustomobject]@{ File = [IO.Path]::GetFileName($file); Line = $line.Trim() }
                    }
                }
            }
        }

        $script:Scripts = @(Get-ChildItem (Join-Path $script:RepositoryRoot 'Core'), (Join-Path $script:RepositoryRoot 'Modules'), (Join-Path $script:RepositoryRoot 'Tools') -Recurse -Include '*.ps1', '*.psm1' |
                ForEach-Object FullName) + (Join-Path $script:RepositoryRoot 'Deploy-Win11Environment.ps1')

        # Lines no schedule reaches, or that only a session other than SYSTEM reaches
        $script:Allowed = @{
            'ApplicationDatabase.psm1'      = 1
            'DeploymentPlanning.psm1'       = 1
            'ParallelDetection.psm1'        = 4
            'Prerequisites.psm1'            = 5
            'SourceHealthCheck.psm1'        = 2
            'UpdateManager.psm1'            = 2
            # The upgrade
            'InstallationOrchestrator.psm1' = 2
            # The lookup for a session that is not SYSTEM
            'PackagedProgramTrust.psm1'     = 1
            # Tools a person or a build runs, never a schedule
            'Search-ApplicationSources.ps1' = 2
            'Test-CatalogFreshness.ps1'     = 3
            'Test-GuestAcceptance.ps1'      = 1
            'Test-ReleaseAcceptance.ps1'    = 1
            # Its probe asks whether SYSTEM finds winget, and its version
            'Test-ScheduledAcceptance.ps1'  = 1
            'Test-WinGetConfiguration.ps1'  = 1
            'Validate-AppDatabase.ps1'      = 2
            'Validate-Framework.ps1'        = 2
        }
    }

    It 'allows only the listed lines' {
        $found = @{}
        foreach ($group in @(Get-ByNameLine $script:Scripts | Group-Object File)) { $found[$group.Name] = $group.Count }
        $report = { param($table) @($table.Keys | Sort-Object | ForEach-Object { "$_=$($table[$_])" }) -join ' ' }

        & $report $found | Should -Be (& $report $script:Allowed)
    }

    It 'reaches the subfolders' {
        $nested = Join-Path $TestDrive 'Core\Sub'
        $null = New-Item -ItemType Directory -Path $nested -Force
        Set-Content -LiteralPath (Join-Path $nested 'planted.psm1') -Value "Invoke-NativeCommandUtf8 -FilePath 'winget'"

        $files = @(Get-ChildItem (Join-Path $TestDrive 'Core') -Recurse -Include '*.ps1', '*.psm1' | ForEach-Object FullName)

        @(Get-ByNameLine $files).Count | Should -Be 1
    }

    It 'catches <Line>' -ForEach @(
        @{ Line = "if (Get-Command -Name 'winget' -ErrorAction SilentlyContinue) {" }
        @{ Line = 'if (Get-Command winget) {' }
        @{ Line = "if (Test-CommandExists -Name 'winget') {" }
        @{ Line = "`$r = Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList `$a" }
        @{ Line = '$list = winget list --id $id' }
        @{ Line = "& 'winget.exe' upgrade" }
    ) {
        $path = Join-Path $TestDrive 'line.psm1'
        Set-Content -LiteralPath $path -Value $Line

        @(Get-ByNameLine $path).Count | Should -Be 1
    }
}
