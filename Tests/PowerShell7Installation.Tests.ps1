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

# Nothing is installed here: every program that would be started is mocked
BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    # As the scripts that load the module do: Core and the texts are in the session
    Import-Module (Join-Path $script:Root 'Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Core\Localization.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    # What winget answers when the MSIX package is already there
    $script:UpdateNotApplicable = -1978335189
}

Describe 'PowerShell 7 goes to Program Files' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:WingetArguments = $null
        $script:Messages = [System.Collections.Generic.List[string]]::new()
        # The source after which the program is in Program Files, and those that say they failed
        $script:Delivers = ''
        $script:Fails = @()
        $script:Present = $false

        Mock Write-Status { $script:Messages.Add("$Level|$Message") } -ModuleName Prerequisites
        Mock Get-LogString { "$Key|$(if ($Parameters) { $Parameters['Source'] })" } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco.exe'; Refusal = $null } } -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName } -ModuleName Prerequisites
        Mock Remove-ProtectedStagingDirectory { } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = 'SKIP_VALIDATION' } } }
        } -ModuleName Prerequisites
        Mock Invoke-WebRequest { [System.IO.File]::WriteAllText($OutFile, 'payload') } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $script:Present } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess {
            $name = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
            $script:Calls.Add($name)
            if ($name -eq 'winget') { $script:WingetArguments = $ArgumentList }
            if ($name -eq $script:Delivers) { $script:Present = $true }
            $script:Fails -notcontains $name
        } -ModuleName Prerequisites
    }

    It 'asks WinGet for the last installer that goes to Program Files' {
        $script:Delivers = 'winget'

        Install-PowerShell7 -Force | Should -BeTrue

        $script:WingetArguments -join ' ' | Should -Be ('install --id Microsoft.PowerShell --exact --source winget ' +
            '--installer-type wix --silent --accept-package-agreements --accept-source-agreements --force')
        $script:Calls | Should -Be @('winget')
    }

    It 'goes on to <Next> when <Liar> says it succeeded and left nothing' -ForEach @(
        @{ Liar = 'WinGet'; Next = 'Chocolatey'; Delivers = 'choco'; Calls = @('winget', 'choco') }
        @{ Liar = 'Chocolatey'; Next = 'the package itself'; Delivers = 'msiexec'; Calls = @('winget', 'choco', 'msiexec') }
    ) {
        $script:Delivers = $Delivers

        Install-PowerShell7 -Force | Should -BeTrue

        $script:Calls | Should -Be $Calls
        @($script:Messages -match "^Warning\|prerequisites\.powershell\.not_in_program_files\|$Liar$").Count | Should -Be 1
        @($script:Messages -match '^Error\|').Count | Should -Be 0
    }

    It 'fails with one error when every source says it succeeded and left nothing' {
        Install-PowerShell7 -Force | Should -BeFalse

        $script:Calls | Should -Be @('winget', 'choco', 'msiexec')
        @($script:Messages -match 'not_in_program_files').Count | Should -Be 3
        @($script:Messages -match '^Success\|').Count | Should -Be 0
        @($script:Messages -match '^Error\|') | Should -Be @('Error|prerequisites.powershell.install_failed_machine|')
    }

    It 'takes no old copy for a success of a source that failed' {
        $script:Present = $true
        $script:Fails = @('winget')

        Install-PowerShell7 -Force | Should -BeTrue

        $script:Calls | Should -Be @('winget', 'choco')
    }

    It 'fails with an old copy when every source failed' {
        $script:Present = $true
        $script:Fails = 'winget', 'choco', 'msiexec'

        Install-PowerShell7 -Force | Should -BeFalse

        $script:Calls | Should -Be @('winget', 'choco', 'msiexec')
        @($script:Messages -match '^Success\|').Count | Should -Be 0
    }

    It 'installs in a version 7 session when Program Files has none' {
        # A session of the MSIX package or of a portable copy is of version 7 too
        Mock Test-PowerShell7Session { $true } -ModuleName Prerequisites
        $script:Delivers = 'winget'

        Install-PowerShell7 | Should -BeTrue

        $script:Calls | Should -Be @('winget')
        $script:WingetArguments | Should -Not -Contain '--force'
    }

    It 'starts nothing in a version 7 session when Program Files has it' {
        Mock Test-PowerShell7Session { $true } -ModuleName Prerequisites
        $script:Present = $true

        Install-PowerShell7 | Should -BeTrue

        $script:Calls.Count | Should -Be 0
        @($script:Messages -match '^Info\|prerequisites\.powershell\.already_installed').Count | Should -Be 1
    }

    It 'still asks WinGet, which upgrades, in a Windows PowerShell session' {
        Mock Test-PowerShell7Session { $false } -ModuleName Prerequisites
        $script:Present = $true

        Install-PowerShell7 | Should -BeTrue

        $script:Calls | Should -Be @('winget')
    }

    It 'writes exactly one error when <Case>' -ForEach @(
        @{ Case = 'an old copy is there and every source fails'; OldCopy = $true; Throws = $false; Key = 'install_failed_unknown' }
        @{ Case = 'nothing is there and every source fails'; OldCopy = $false; Throws = $false; Key = 'install_failed_machine' }
        @{ Case = 'the download throws'; OldCopy = $false; Throws = $true; Key = 'install_failed' }
    ) {
        $script:Present = $OldCopy
        $script:Fails = 'winget', 'choco', 'msiexec'
        if ($Throws) { Mock Invoke-WebRequest { throw 'no network' } -ModuleName Prerequisites }

        Install-PowerShell7 -Force | Should -BeFalse

        @($script:Messages -match '^Error\|') | Should -Be @("Error|prerequisites.powershell.$Key|")
    }

    It 'says what a download that fails means for schedules' {
        Mock Invoke-WebRequest { throw 'no network' } -ModuleName Prerequisites
        $script:Fails = 'winget', 'choco'

        Install-PowerShell7 -Force | Should -BeFalse

        @($script:Messages -match '^Error\|') | Should -Be @('Error|prerequisites.powershell.install_failed|')
        @($script:Messages -match '^Warning\|prerequisites\.powershell\.install_failed_machine').Count | Should -Be 1
    }

    It 'goes on when winget answers that nothing applies over the package of one account' {
        Mock Invoke-ExternalProcess {
            # The real judgement of exit codes, on a process that did not run
            & (Get-Module Prerequisites) { param($Code) $script:InstalledExitCodes -contains $Code } $script:UpdateNotApplicable
        } -ModuleName Prerequisites -ParameterFilter { $FilePath -eq 'winget' }
        $script:Delivers = 'choco'

        Install-PowerShell7 -Force | Should -BeTrue

        $script:Calls | Should -Be @('choco')
        @($script:Messages -match 'not_in_program_files\|WinGet$').Count | Should -Be 1
    }
}

# A daily schedule starts in Windows PowerShell when the machine had no PowerShell 7 at its creation
Describe 'PowerShell 7 step of a SYSTEM run' {
    BeforeEach {
        $script:Present = $true
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Get-LogString { $Key } -ModuleName Prerequisites
        Mock Test-PowerShell7Session { $false } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $script:Present } -ModuleName Prerequisites
        Mock Get-PowerShell7FileVersion { '7.6.1' } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco.exe'; Refusal = $null } } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess {
            $script:Calls.Add([System.IO.Path]::GetFileNameWithoutExtension($FilePath))
            $true
        } -ModuleName Prerequisites
    }

    It 'starts nothing when Program Files has it, and says which version' {
        Mock Test-SystemAccount { $true } -ModuleName Prerequisites

        Install-PowerShell7 | Should -BeTrue

        $script:Calls.Count | Should -Be 0
        Should -Invoke Get-LogString -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter {
            $Key -eq 'prerequisites.powershell.already_installed' -and $Parameters['Version'] -eq '7.6.1' }
    }

    It '<Label>' -ForEach @(
        @{ Label = 'installs again with -Force'; System = $true; Force = $true; Present = $true }
        @{ Label = 'installs when Program Files has none'; System = $true; Force = $false; Present = $false }
        @{ Label = 'still asks a source for another account'; System = $false; Force = $false; Present = $true }
    ) {
        Mock Test-SystemAccount { $System } -ModuleName Prerequisites
        $script:Present = $Present

        $null = Install-PowerShell7 -Force:$Force

        $script:Calls.Count | Should -BeGreaterThan 0
    }
}

Describe 'A PowerShell 7 that only PATH gives' {
    BeforeAll {
        $tokens = $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $script:Root 'Deploy-Win11Environment.ps1'), [ref]$tokens, [ref]$errors)
        $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -in 'Get-ResultValue', 'Get-PowerShell7RestartPath' }, $true) |
            ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
        $script:MinimumParallelMajorVersion = 7
    }

    It 'is never what a deployment restarts in' {
        $folder = Join-Path $TestDrive 'in path'
        $null = New-Item -ItemType File -Force (Join-Path $folder 'pwsh.exe')
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-NativeVersionText { $null } -ModuleName Prerequisites
        $formerPath = $env:PATH
        try {
            $env:PATH = "$folder;$formerPath"
            $result = Test-Prerequisites
        }
        finally {
            $env:PATH = $formerPath
        }

        $result.PowerShell7.Installed | Should -BeTrue
        $result.PowerShell7.ExecutablePath | Should -BeNullOrEmpty
        Get-PowerShell7RestartPath -PrerequisiteResult $result -HostMajorVersion 5 -AlreadyRestarted $false | Should -BeNullOrEmpty
    }
}

Describe 'Where PowerShell 7 has to be' {
    It 'looks in Program Files only, not in PATH' {
        $programFiles = Join-Path $TestDrive 'Program Files'
        Mock Get-ProgramFilesDirectory { $programFiles } -ModuleName Prerequisites
        InModuleScope Prerequisites { Test-PowerShell7InProgramFiles } | Should -BeFalse

        $null = New-Item -ItemType File -Force (Join-Path $programFiles 'PowerShell\7\pwsh.exe')
        InModuleScope Prerequisites { Test-PowerShell7InProgramFiles } | Should -BeTrue
    }

    It 'downloads a package of the last series with an MSI, with its checksum' {
        $source = (Get-Content -LiteralPath (Join-Path $script:Root 'Config\download-sources.json') -Raw -Encoding UTF8 | ConvertFrom-Json).prerequisites.powershell7
        $source.version | Should -Match '^7\.6\.\d+$'
        $source.downloadUrl | Should -BeLike "*/v$($source.version)/PowerShell-$($source.version)-win-x64.msi"
        $source.checksumUrl | Should -BeLike "*/v$($source.version)/hashes.sha256"
        $source.sha256 | Should -Match '^[0-9A-F]{64}$'
    }
}

Describe 'The WinGet line of the prerequisites' {
    BeforeEach {
        $script:Messages = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status { $script:Messages.Add("$Level|$Message") } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-NativeVersionText { if ($FilePath -eq 'C:\fixture\winget.exe') { 'v1.2.3' } } -ModuleName Prerequisites
        Mock Install-Chocolatey { $true } -ModuleName Prerequisites
        Mock Install-PowerShell7 { $true } -ModuleName Prerequisites
    }

    It 'shows <Status> <Version> for <Label>' -ForEach @(
        @{ Label = 'a program'; Program = 'C:\fixture\winget.exe'; Refusal = $null; Installed = $true; Refused = $false; Version = 'v1.2.3'; Status = '[OK]' }
        @{ Label = 'a refused program'; Program = $null; Refusal = 'not trusted'; Installed = $true; Refused = $true; Version = 'Refused'; Status = '[REFUSED]' }
        @{ Label = 'no program'; Program = $null; Refusal = $null; Installed = $false; Refused = $false; Version = 'Not installed'; Status = '[MISSING]' }
    ) {
        Mock Get-RunnableWinGet { [pscustomobject]@{ Program = $Program; Refusal = $Refusal; MachineScope = $false; ScopeArguments = @(); QueryTimeoutSeconds = 0 } } -ModuleName Prerequisites

        $results = Start-PrerequisitesInstallation -ToolsOnly

        $results.Winget.Installed | Should -Be $Installed
        $results.Winget.Refused | Should -Be $Refused
        $results.Winget.Version | Should -Be $Version
        $level = if ($Status -eq '[OK]') { 'Success' } else { 'Warning' }
        @($script:Messages -match [regex]::Escape("$level|$Status Winget : $Version")).Count | Should -Be 1
    }
}

# The PATH of the machine may hold a winget.exe that nobody judged
Describe 'WinGet by its name in the prerequisites' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'choco.exe'; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-DefaultDotNetRuntime { @{ Name = 'Fixture'; WingetId = 'Fixture.Id'; ChocolateyId = 'fixture' } } -ModuleName Prerequisites
        Mock Get-NativeVersionText { $null } -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName } -ModuleName Prerequisites
        Mock Remove-ProtectedStagingDirectory { } -ModuleName Prerequisites
        Mock Invoke-WebRequest { [System.IO.File]::WriteAllText($OutFile, 'payload') } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = 'SKIP_VALIDATION' }
                    java        = [pscustomobject]@{ wingetId = 'Fixture.Jre'; version = '21' } } }
        } -ModuleName Prerequisites
        # Every source fails, so that every one of them is tried
        Mock Invoke-ExternalProcess {
            $script:Calls.Add("$([System.IO.Path]::GetFileNameWithoutExtension($FilePath)) $($ArgumentList[0..2] -join ' ')")
            $false
        } -ModuleName Prerequisites
    }

    It '<Function> <Label>' -ForEach @(
        @{ Function = 'Install-PowerShell7'; Label = 'does not use the name as SYSTEM'; System = $true; Expected = @('choco', 'msiexec') }
        @{ Function = 'Install-PowerShell7'; Label = 'uses the name otherwise'; System = $false; Expected = @('winget', 'choco', 'msiexec') }
        @{ Function = 'Install-DotNetRuntime'; Label = 'does not use the name as SYSTEM'; System = $true; Expected = @('choco') }
        @{ Function = 'Install-DotNetRuntime'; Label = 'uses the name otherwise'; System = $false; Expected = @('winget', 'choco') }
        @{ Function = 'Install-VCRedist'; Label = 'does not use the name as SYSTEM'; System = $true; Expected = @('choco', 'choco') }
        @{ Function = 'Install-VCRedist'; Label = 'uses the name otherwise'; System = $false; Expected = @('choco', 'winget', 'choco', 'winget') }
        @{ Function = 'Install-JavaRuntime'; Label = 'does not use the name as SYSTEM'; System = $true; Expected = @('choco') }
        @{ Function = 'Install-JavaRuntime'; Label = 'uses the name otherwise'; System = $false; Expected = @('winget', 'choco') }
    ) {
        Mock Test-SystemAccount { $System } -ModuleName Prerequisites

        $null = & $Function -Force

        @($script:Calls | ForEach-Object { ($_ -split ' ')[0] }) | Should -Be $Expected
        foreach ($call in $script:Calls -like 'winget *') { $call | Should -BeLike 'winget install --id *' }
    }
}
