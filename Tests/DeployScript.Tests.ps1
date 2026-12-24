#
# Tests for the helpers and wiring of Deploy-Win11Environment.ps1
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
    $script:ScriptPath = Join-Path $PSScriptRoot '..\Deploy-Win11Environment.ps1'
    Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force
    Initialize-Localization -Locale 'en'

    $parseErrors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$null, [ref]$parseErrors)
    $script:ParseErrors = @($parseErrors)
    $script:Source = Get-Content -LiteralPath $script:ScriptPath -Raw

    # Load only the functions under test: the script itself deploys when run
    $wanted = 'Get-ResultValue', 'Add-DeploymentResult', 'Invoke-SequentialInstallation',
        'Get-PowerShell7RestartPath', 'Get-PowerShell7RestartArgument',
        'Write-PrerequisiteOutcome', 'Invoke-PowerShell7Restart'
    $functions = $script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
        Where-Object { $wanted -contains $_.Name }
    foreach ($function in $functions) {
        . ([scriptblock]::Create($function.Extent.Text))
    }

    $script:ChildExecutionPolicy = 'Bypass'
    $script:MinimumParallelMajorVersion = 7

    function Write-Log { param($Message, $Level) }
    function Install-Application { param($Application, [switch]$Force) }
    function Get-SystemEnvironmentType { 'Physical' }
    function New-Stats {
        @{ InstalledSuccessfully = 0; AlreadyInstalled = 0; Failed = 0; Skipped = 0; UpdateUnavailable = 0; RestartRequired = 0 }
    }
}

Describe 'Deployment script' {
    It 'Parses without error' {
        $script:ParseErrors.Count | Should -Be 0
    }

    It 'Calls the localization helpers only with parameters they have' {
        $calls = $script:Ast.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Get-LocalizedString' }, $true)
        $known = (Get-Command Get-LocalizedString).Parameters.Keys
        $unknown = foreach ($call in $calls) {
            foreach ($element in $call.CommandElements) {
                if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and $known -notcontains $element.ParameterName) {
                    "line $($element.Extent.StartLineNumber): -$($element.ParameterName)"
                }
            }
        }

        @($unknown) | Should -BeNullOrEmpty
    }

    It 'Guards the system steps with -SkipSystemConfig and the blacklist with its own switch' {
        $script:Source | Should -Match '\$applySystemChanges = -not \$TestMode -and -not \$SkipSystemConfig'
        ([regex]::Matches($script:Source, '(?m)^if \(\$applySystemChanges\) \{')).Count | Should -Be 3
        $script:Source | Should -Match 'if \(\$applySystemChanges -and \$ApplyStartupBlacklist\)'
    }
}

Describe 'Deployment result counting' {
    It 'Counts a skipped hashtable result as skipped, not failed' {
        $stats = New-Stats
        Add-DeploymentResult -Result @{ Success = $false; AlreadyInstalled = $false; Skipped = $true } -Stats $stats | Should -Be 'Skipped'
        $stats.Failed | Should -Be 0
    }

    It 'Reads objects too and counts the restarts' {
        $stats = New-Stats
        Add-DeploymentResult -Result ([PSCustomObject]@{ Success = $true; RestartRequired = $true }) -Stats $stats |
            Should -Be 'InstalledSuccessfully'
        Add-DeploymentResult -Result @{ Success = $false } -Stats $stats | Should -Be 'Failed'
        $stats.RestartRequired | Should -Be 1
    }

    It 'Counts an installed application that cannot be updated apart' {
        $stats = New-Stats
        Add-DeploymentResult -Result @{ Success = $false; AlreadyInstalled = $true; UpdateUnavailable = $true } -Stats $stats |
            Should -Be 'UpdateUnavailable'
        $stats.UpdateUnavailable | Should -Be 1
        $stats.Failed | Should -Be 0
        $stats.AlreadyInstalled | Should -Be 0
    }

    It 'Names the failed prerequisite steps instead of reporting completion' {
        Mock Write-Log { }
        Write-PrerequisiteOutcome -PrerequisiteResult @{ FailedSteps = [string[]]@('Chocolatey', 'Java') }

        Should -Invoke Write-Log -Times 1 -Exactly
        Should -Invoke Write-Log -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*Chocolatey, Java*' }
    }

    It 'Reports completion when no prerequisite step failed' {
        Mock Write-Log { }
        Write-PrerequisiteOutcome -PrerequisiteResult @{ FailedSteps = [string[]]@() }

        Should -Invoke Write-Log -Times 1 -Exactly -ParameterFilter { $Level -eq 'Success' }
    }

    It 'Continues after an application that throws' {
        $stats = New-Stats
        Mock Install-Application { if ($Application.Name -eq 'A') { throw 'boom' }; @{ Success = $true; AlreadyInstalled = $false } }

        $apps = @([PSCustomObject]@{ Name = 'A'; Priority = 1 }, [PSCustomObject]@{ Name = 'B'; Priority = 2 })
        { Invoke-SequentialInstallation -Applications $apps -Stats $stats } | Should -Not -Throw

        $stats.Failed | Should -Be 1
        $stats.InstalledSuccessfully | Should -Be 1
    }
}

Describe 'Windows changes only on request' {
    BeforeAll {
        # The script would otherwise log into the real profile folder
        $script:RealDataFolder = '[Environment]::GetFolderPath(''LocalApplicationData'')'
        $script:Source.Contains($script:RealDataFolder) | Should -BeTrue
        # A copy of the script with stub modules: nothing on this machine is changed
        $script:Fixture = Join-Path $TestDrive 'deploy'
        $repository = Join-Path $PSScriptRoot '..'
        foreach ($folder in 'Core', 'Modules', 'Config\Locales', 'Profiles') {
            New-Item -ItemType Directory -Path (Join-Path $script:Fixture $folder) -Force | Out-Null
        }
        Copy-Item (Join-Path $repository 'Core\Localization.psm1') (Join-Path $script:Fixture 'Core')
        Copy-Item (Join-Path $repository 'Config\version.json') (Join-Path $script:Fixture 'Config')
        Copy-Item (Join-Path $repository 'Config\Locales\*.json') (Join-Path $script:Fixture 'Config\Locales')

        $admin = 'if (-not (Test-IsAdministrator)) {'
        $script:Source.Contains($admin) | Should -BeTrue
        Set-Content -LiteralPath (Join-Path $script:Fixture 'Deploy-Win11Environment.ps1') -Value ($script:Source.Replace($admin, 'if ($false) {').Replace($script:RealDataFolder, '$env:LOCALAPPDATA')) -Encoding UTF8

        $record = 'function Add-Record { param($Name) Add-Content -LiteralPath (Join-Path $PSScriptRoot ''..\calls.txt'') -Value $Name }'
        $stubs = @{
            'Core\Core.psm1' = 'function Write-Status { param($Message, $Level) }
function Initialize-Logging { param($LogPath) }'
            'Modules\EnvironmentDetection.psm1' = 'function Get-EnvironmentReport { $null }'
            'Modules\Prerequisites.psm1' = 'function Test-Prerequisites { @{} }'
            'Modules\ProfileManager.psm1' = 'function Get-DeploymentProfile { @{ Name = ''Stub''; Description = ''d''; InheritanceChain = @(''Stub''); Applications = @(); SystemConfig = @{ Security = @{ Firewall = $true } } } }
function ConvertTo-Hashtable { param($InputObject) $InputObject }'
            'Modules\InstallationEngine.psm1' = 'function Install-Application { }'
            'Modules\SystemConfig.psm1' = "$record
function Get-SystemChangePlan { param(`$Config) 'PLAN-LINE' }
function Get-SystemConfigAccountWarning { }
function Get-SystemConfigSkipped { }
function Get-SystemConfigPreviousState { param(`$Config) Add-Record 'state'; 'PREVIOUS-LINE' }
function Set-SystemConfiguration { param(`$Config) Add-Record 'settings'; if (`$env:WINFORGE_TEST_FAIL) { throw 'Security (Firewall)' } }"
            'Modules\StartMenuLayout.psm1' = "$record`nfunction Invoke-StartMenuOrganization { Add-Record 'organization' }"
            'Modules\StartMenuPinning.psm1' = "$record`nfunction Invoke-StartMenuPinning { param(`$BackupName, [switch]`$ApplyToCurrentUser) Add-Record 'pinning'; `$true }"
            'Modules\StartupManager.psm1' = "$record`nfunction Invoke-StartupBlacklist { Add-Record 'startup'; [pscustomobject]@{ Applied = `$true; Disabled = 0; Failed = 0 } }"
        }
        foreach ($stub in $stubs.GetEnumerator()) {
            Set-Content -LiteralPath (Join-Path $script:Fixture $stub.Key) -Value $stub.Value -Encoding UTF8
        }

        function Invoke-Fixture {
            param([string[]]$Switches = @(), [switch]$FailSettings)
            $calls = Join-Path $script:Fixture 'calls.txt'
            Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
            $previousData = $env:LOCALAPPDATA
            $env:LOCALAPPDATA = Join-Path $TestDrive 'appdata'
            if ($FailSettings) { $env:WINFORGE_TEST_FAIL = '1' }
            try {
                $hostPath = (Get-Process -Id $PID).Path
                $output = & $hostPath -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:Fixture 'Deploy-Win11Environment.ps1') -SkipPrerequisites @Switches
                $code = $LASTEXITCODE
            } finally {
                $env:LOCALAPPDATA = $previousData
                $env:WINFORGE_TEST_FAIL = $null
            }
            [pscustomobject]@{
                Code = $code
                Output = $output -join "`n"
                Calls = @(if (Test-Path -LiteralPath $calls) { Get-Content -LiteralPath $calls })
            }
        }
    }

    It 'Changes nothing by default and says how to ask' {
        $run = Invoke-Fixture

        $run.Code | Should -Be 0 -Because $run.Output
        $run.Calls | Should -BeNullOrEmpty
        $run.Output | Should -Match 'Add -ApplySystemConfig|Ajoutez -ApplySystemConfig'
        $run.Output | Should -Not -Match 'PLAN-LINE'
    }

    It 'Lists, records the previous state, then applies with -ApplySystemConfig' {
        $run = Invoke-Fixture -Switches '-ApplySystemConfig'

        $run.Code | Should -Be 0 -Because $run.Output
        $run.Calls | Should -Be @('state', 'settings', 'organization', 'pinning')
        $run.Output | Should -Match '(?s)PLAN-LINE.*PREVIOUS-LINE'
    }

    It 'Lets -SkipSystemConfig win' {
        $run = Invoke-Fixture -Switches '-ApplySystemConfig', '-SkipSystemConfig', '-ApplyStartupBlacklist'

        $run.Code | Should -Be 0 -Because $run.Output
        $run.Calls | Should -BeNullOrEmpty
    }

    It 'Says why nothing is changed with -SkipSystemConfig' {
        $run = Invoke-Fixture -Switches '-SkipSystemConfig'

        $run.Output | Should -Not -Match '\{Names\}'
        $run.Output | Should -Match '-SkipSystemConfig'
    }

    It 'Keeps the startup blacklist independent' {
        (Invoke-Fixture -Switches '-ApplyStartupBlacklist').Calls | Should -Be @('startup')
    }

    It 'Previews the list in test mode <Name> the switch and changes nothing' -ForEach @(
        @{ Name = 'without'; Switches = @('-TestMode') }
        @{ Name = 'with'; Switches = @('-TestMode', '-ApplySystemConfig') }
    ) {
        $run = Invoke-Fixture -Switches $Switches

        $run.Calls | Should -BeNullOrEmpty
        $run.Output | Should -Match 'PLAN-LINE'
    }

    It 'Gives the reason when the profile cannot be loaded' {
        $stub = Join-Path $script:Fixture 'Modules\ProfileManager.psm1'
        $previous = Get-Content -LiteralPath $stub -Raw
        try {
            Set-Content -LiteralPath $stub -Encoding UTF8 -Value 'function Get-DeploymentProfile { throw ''STUB-REASON'' }
function ConvertTo-Hashtable { param($InputObject) $InputObject }'
            $run = Invoke-Fixture
        } finally {
            Set-Content -LiteralPath $stub -Value $previous -Encoding UTF8 -NoNewline
        }

        $run.Code | Should -Be 1 -Because $run.Output
        $run.Output | Should -Match 'STUB-REASON'
        $run.Output | Should -Not -Match 'Profile not found|Profil non trouv'
    }

    It 'Exits with 1 and names the failed settings' {
        $run = Invoke-Fixture -Switches '-ApplySystemConfig' -FailSettings

        $run.Code | Should -Be 1 -Because $run.Output
        $run.Output | Should -Match '(failed|en \S+chec)\s*: Security \(Firewall\)'
    }
}

Describe 'Documentation of the default deployment' {
    It 'Says in <File> that settings need -ApplySystemConfig' -ForEach @(
        @{ File = 'Deploy-Win11Environment.ps1'; Pattern = 'Without this switch the\s+deployment installs applications only' }
        @{ File = 'Docs\USER_GUIDE.md'; Pattern = '(?s)installs applications only, unless.*-ApplySystemConfig.*every account.*Enable-ScheduledTask' }
        @{ File = 'Docs\USER_GUIDE.fr.md'; Pattern = '(?s)installe seulement des applications, sauf.*-ApplySystemConfig.*tous les comptes.*Enable-ScheduledTask' }
        @{ File = 'README.md'; Pattern = 'only with `-ApplySystemConfig`' }
        @{ File = 'README.fr.md'; Pattern = "qu'avec ``-ApplySystemConfig``" }
        @{ File = 'Docs\API_DOCUMENTATION.md'; Pattern = 'An API deployment installs applications only' }
        @{ File = 'Docs\API_DOCUMENTATION.fr.md'; Pattern = "lanc\S+ par l'API installe seulement des applications" }
    ) {
        Get-Content -LiteralPath (Join-Path $PSScriptRoot "..\$File") -Raw -Encoding UTF8 | Should -Match $Pattern
    }
}

Describe 'Profile creator command' {
    It 'Asks for the settings only when step 5 was filled, and keeps the backslash' {
        $html = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Tools\ProfileCreator.html') -Raw -Encoding UTF8

        $html | Should -Match ([regex]::Escape("'.\\Deploy-Win11Environment.ps1 -ProfileName `""))
        $html | Should -Match 'buildDeployCommand\(profile\.Name, systemConfigFilled\)'
        $html | Should -Match ([regex]::Escape("applySystemConfig ? command + ' -ApplySystemConfig' : command"))
    }
}

Describe 'Restart into PowerShell 7' {
    BeforeAll {
        $script:PwshPath = Join-Path $TestDrive 'pwsh.exe'
        Set-Content -LiteralPath $script:PwshPath -Value 'stub'
    }

    It 'Restarts only from an older host, with an existing executable, once' {
        $result = @{ PowerShell7 = @{ Installed = $false; ExecutablePath = $script:PwshPath } }

        Get-PowerShell7RestartPath -PrerequisiteResult $result -HostMajorVersion 5 -AlreadyRestarted $false | Should -Be $script:PwshPath
        Get-PowerShell7RestartPath -PrerequisiteResult $result -HostMajorVersion 7 -AlreadyRestarted $false | Should -BeNullOrEmpty
        Get-PowerShell7RestartPath -PrerequisiteResult $result -HostMajorVersion 5 -AlreadyRestarted $true | Should -BeNullOrEmpty
        Get-PowerShell7RestartPath -PrerequisiteResult @{ PowerShell7 = @{ ExecutablePath = $null } } -HostMajorVersion 5 -AlreadyRestarted $false |
            Should -BeNullOrEmpty
        Get-PowerShell7RestartPath -PrerequisiteResult $null -HostMajorVersion 5 -AlreadyRestarted $false | Should -BeNullOrEmpty
    }

    It 'Returns only the exit code of the child, whatever it prints' {
        $script:RestartMarkerVariable = 'WINFORGE_PS7_RESTARTED'
        $child = Join-Path $TestDrive 'child.cmd'
        Set-Content -LiteralPath $child -Value '@echo off', 'echo child output', 'exit /b 7' -Encoding Ascii

        $code = @(Invoke-PowerShell7Restart -Path $child -ArgumentList '-x')

        $code.Count | Should -Be 1
        $code[0] | Should -Be 7
        $env:WINFORGE_PS7_RESTARTED | Should -BeNullOrEmpty
    }

    It 'Passes every bound parameter on and adds -SkipPrerequisites' {
        $bound = [ordered]@{
            ProfileName = 'My profile'; SkipSystemConfig = [switch]$true; Force = [switch]$false
            MaxParallelJobs = 3; ValidateSources = [switch]$true; RepairSources = [switch]$true
            ApplyStartupBlacklist = [switch]$true; Parallel = [switch]$true; ApplySystemConfig = [switch]$true
        }

        $arguments = @(Get-PowerShell7RestartArgument -ScriptPath 'C:\Win Forge\Deploy.ps1' -BoundParameters $bound)

        $arguments -join '|' | Should -BeExactly ('-NoProfile|-ExecutionPolicy|Bypass|-File|C:\Win Forge\Deploy.ps1|-ProfileName|My profile|' +
            '-SkipSystemConfig|-MaxParallelJobs|3|-ValidateSources|-RepairSources|-ApplyStartupBlacklist|-Parallel|-ApplySystemConfig|-SkipPrerequisites')
    }

    It 'keeps the child non interactive for <Line>' -ForEach @(
        @{ Line = 'powershell.exe -NonInteractive -File a.ps1' }
        @{ Line = 'powershell.exe -noni -File a.ps1' }
        @{ Line = 'pwsh.exe /NONINT -NoProfile -Command x' }
        @{ Line = 'pwsh.exe -NoProfile -ExecutionPolicy Bypass -noninteractive -f a.ps1' }
    ) {
        $arguments = @(Get-PowerShell7RestartArgument -ScriptPath 'a.ps1' -BoundParameters @{} -ProcessArgument ($Line -split ' '))

        $arguments -join '|' | Should -BeExactly '-NoProfile|-NonInteractive|-ExecutionPolicy|Bypass|-File|a.ps1|-SkipPrerequisites'
    }

    It 'leaves the child interactive for <Line>' -ForEach @(
        @{ Line = 'powershell.exe -NoProfile -File a.ps1' }
        @{ Line = 'powershell.exe -File a.ps1 -NonInteractive' }
        @{ Line = 'powershell.exe -f a.ps1 -noni' }
        @{ Line = 'pwsh.exe -c a.ps1 -noni' }
        @{ Line = 'pwsh.exe -Command a.ps1 -NonInteractive' }
        @{ Line = 'pwsh.exe -non -File a.ps1' }
        @{ Line = 'C:\tools\-noni' }
    ) {
        $arguments = @(Get-PowerShell7RestartArgument -ScriptPath 'a.ps1' -BoundParameters @{} -ProcessArgument ($Line -split ' '))

        $arguments | Should -Not -Contain '-NonInteractive'
    }
}

Describe 'Deployment log and summary' {
    BeforeAll {
        # The script would otherwise log into the real profile folder
        $script:RealDataFolder = '[Environment]::GetFolderPath(''LocalApplicationData'')'
        $script:Source.Contains($script:RealDataFolder) | Should -BeTrue
        $repository = Join-Path $PSScriptRoot '..'
        $script:LogFixture = Join-Path $TestDrive 'logged'
        foreach ($folder in 'Core', 'Modules', 'Config\Locales') {
            New-Item -ItemType Directory -Path (Join-Path $script:LogFixture $folder) -Force | Out-Null
        }
        Copy-Item (Join-Path $repository 'Core\*.psm1') (Join-Path $script:LogFixture 'Core')
        Copy-Item (Join-Path $repository 'Config\version.json') (Join-Path $script:LogFixture 'Config')
        Copy-Item (Join-Path $repository 'Config\Locales\*.json') (Join-Path $script:LogFixture 'Config\Locales')
        Set-Content -LiteralPath (Join-Path $script:LogFixture 'Deploy-Win11Environment.ps1') -Encoding UTF8 -Value (
            $script:Source.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {').Replace($script:RealDataFolder, '$env:LOCALAPPDATA'))
        $stubs = @{
            'EnvironmentDetection' = 'function Get-EnvironmentReport { $null }'
            'Prerequisites' = 'function Test-Prerequisites { @{} }'
            'ProfileManager' = 'function Get-DeploymentProfile { @{ Name = ''Stub''; Description = ''d''; InheritanceChain = @(''Stub''); Applications = @(); SystemConfig = @{ Security = @{ Firewall = $true } } } }
function ConvertTo-Hashtable { param($InputObject) $InputObject }'
            'InstallationEngine' = 'function Install-Application { }'
            'SystemConfig' = 'function Get-SystemChangePlan { param($Config) ''PLAN-LINE'' }
function Get-SystemConfigPreviousState { param($Config) }
function Get-SystemConfigAccountWarning { ''ACCOUNT-WARNING'' }
function Get-SystemConfigSkipped { ''SKIPPED-ITEM'' }
function Set-SystemConfiguration { param($Config) Write-Status -Message ''FROM-MODULE'' -Level Warning }'
            'StartMenuLayout' = 'function Invoke-StartMenuOrganization { }'
            'StartMenuPinning' = 'function Invoke-StartMenuPinning { param($BackupName, [switch]$ApplyToCurrentUser) $true }'
            'StartupManager' = 'function Invoke-StartupBlacklist { }'
        }
        foreach ($stub in $stubs.GetEnumerator()) {
            Set-Content -LiteralPath (Join-Path $script:LogFixture "Modules\$($stub.Key).psm1") -Value $stub.Value -Encoding UTF8
        }
        $previousData = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'logdata'
        try {
            $hostPath = (Get-Process -Id $PID).Path
            $null = & $hostPath -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:LogFixture 'Deploy-Win11Environment.ps1') -SkipPrerequisites -ApplySystemConfig
            $script:LogCode = $LASTEXITCODE
            $script:Log = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'WinForge\Logs') -Filter 'deployment_*.log' | Get-Content -Encoding UTF8)
        } finally {
            $env:LOCALAPPDATA = $previousData
        }
    }

    It 'Writes the module messages to the log file, once, without losing the first lines' {
        @($script:Log -match 'FROM-MODULE').Count | Should -Be 1
        @($script:Log -match 'PLAN-LINE').Count | Should -Be 1
        ($script:Log -join "`n") | Should -Match '(?s)===.*PLAN-LINE'
        @($script:Log -match '\[Info\] ===.*WinForge').Count | Should -Be 1
    }

    It 'Warns about the account and summarises what was skipped, without failing' {
        $script:LogCode | Should -Be 0
        ($script:Log -join "`n") | Should -Match 'ACCOUNT-WARNING'
        ($script:Log -join "`n") | Should -Match '(skipped|ignor\S+)\s*: SKIPPED-ITEM'
    }
}

Describe 'Documentation of restore and scope' {
    It 'Explains in <File> how to restore' -ForEach @(
        @{ File = 'Docs\USER_GUIDE.md' }, @{ File = 'Docs\USER_GUIDE.fr.md' }
    ) {
        $guide = Get-Content -LiteralPath (Join-Path $PSScriptRoot "..\$File") -Raw -Encoding UTF8

        foreach ($command in 'ResetServerAddresses', 'Set-ItemProperty', 'Remove-ItemProperty', 'Set-Service', 'delayed-auto', 'Set-NetFirewallProfile') {
            $guide | Should -Match $command
        }
    }

    It 'Says in the <Language> list that shortcuts reach all users and the layout file is replaced' -ForEach @(
        @{ Language = 'en'; Pattern = 'all users.*LayoutModification\.json.*backed up' }
        @{ Language = 'fr'; Pattern = 'tous les utilisateurs.*LayoutModification\.json.*sauvegard' }
    ) {
        $locale = Get-Content -LiteralPath (Join-Path $PSScriptRoot "..\Config\Locales\$Language.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $locale.deploy.system_plan_start_menu_organization | Should -Match $Pattern
    }
}

Describe 'Profile creator import' {
    BeforeAll {
        $script:Node = (Get-Command node -ErrorAction SilentlyContinue)
        $harness = @'
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]).join('\n');
const elements = {};
for (const tag of html.matchAll(/<(input|select|textarea|div|span|button)\b[^>]*\bid="([^"$]+)"[^>]*>/g)) {
    const element = { id: tag[2], checked: /\schecked/.test(tag[0]), value: (tag[0].match(/value="([^"]*)"/) || [])[1] || '',
        style: {}, classList: { add() {}, remove() {}, toggle() {} }, innerHTML: '', textContent: '', appendChild() {}, addEventListener() {} };
    if (tag[1] === 'select') {
        const body = html.slice(tag.index, html.indexOf('</select>', tag.index));
        const options = [...body.matchAll(/<option value="([^"]*)"( selected)?/g)];
        let current = options.length ? (options.find(o => o[2]) || options[0])[1] : '';
        Object.defineProperty(element, 'value', { get: () => current, set: v => { current = options.some(o => o[1] === v) ? v : ''; } });
    }
    elements[tag[2]] = element;
}
let alerts = [];
const context = {
    console: { log() {}, warn() {}, error() {} }, alert: m => alerts.push(m), setTimeout() {},
    document: { getElementById: id => elements[id] || null, querySelectorAll: () => [], querySelector: () => null,
        addEventListener() {}, createElement: () => ({ style: {}, click() {} }), body: { appendChild() {}, removeChild() {} } },
    window: { addEventListener() {} }, Blob: function () {}, URL: { createObjectURL: () => '', revokeObjectURL() {} },
    FileReader: function () { this.readAsText = f => this.onload({ target: { result: f.text } }); }
};
vm.createContext(context);
vm.runInContext(scripts, context);
// Page navigation is not what is under test
context.showStep = () => {};
context.updateStats = () => {};
context.input = { target: { files: [{ text: fs.readFileSync(process.argv[3], 'utf8').replace(/^\uFEFF/, '') }] } };
vm.runInContext('loadProfile(input)', context);
const loadAlerts = alerts; alerts = [];
const profile = vm.runInContext('generateProfile()', context);
vm.runInContext('downloadJSON()', context);
process.stdout.write(JSON.stringify({ profile, load: loadAlerts.join(' '), download: alerts.join(' ') }));
'@
        Set-Content -LiteralPath (Join-Path $TestDrive 'harness.js') -Value $harness -Encoding UTF8

        function Invoke-Import {
            param([hashtable]$SystemConfig)
            $file = Join-Path $TestDrive 'import.json'
            Set-Content -LiteralPath $file -Encoding UTF8 -Value (@{ Name = 'Imported'; Description = 'd'; SystemConfig = $SystemConfig } | ConvertTo-Json -Depth 5)
            $output = & $script:Node.Source (Join-Path $TestDrive 'harness.js') (Join-Path $PSScriptRoot '..\Tools\ProfileCreator.html') $file
            $output -join '' | ConvertFrom-Json
        }
    }

    It 'Restores every imported value and adds none' {
        if (-not $script:Node) { Set-ItResult -Skipped -Because 'node is not installed' }
        $imported = @{
            Explorer = @{ ShowHiddenFiles = $true; DeveloperMode = $true }
            Taskbar = @{ StartAlignment = 'center'; SearchMode = 'box'; HideChat = $true }
            Network = @{ DnsServers = @('192.0.2.1', '192.0.2.2') }
            Privacy = @{ DisableTelemetry = $false; DisableWindowsTips = $true }
            Performance = @{ PowerPlan = 'Power Saver' }
            Security = @{ Firewall = $true }
        }

        $result = Invoke-Import -SystemConfig $imported

        $result.load | Should -Not -Match 'Erreur'
        foreach ($section in $imported.Keys) {
            foreach ($key in $imported[$section].Keys) {
                @($result.profile.SystemConfig.$section.$key) -join ',' | Should -Be (@($imported[$section][$key]) -join ',') -Because "$section.$key"
            }
            @($result.profile.SystemConfig.$section.PSObject.Properties).Count | Should -Be $imported[$section].Count -Because $section
        }
        @($result.profile.SystemConfig.PSObject.Properties).Count | Should -Be $imported.Count
        $result.download | Should -Match '-ApplySystemConfig'
    }

    It 'Asks for no setting when the imported profile has none' {
        if (-not $script:Node) { Set-ItResult -Skipped -Because 'node is not installed' }

        $result = Invoke-Import -SystemConfig @{}

        @($result.profile.SystemConfig.PSObject.Properties).Count | Should -Be 0
        $result.download | Should -Not -Match '-ApplySystemConfig'
    }
}

Describe 'Deployment summary counters' {
    BeforeAll {
        $function = $script:Ast.Find({ param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-CounterLevel' }, $true)
        . ([scriptblock]::Create($function.Extent.Text))
    }

    It 'Uses the level of a counter only above zero' {
        Get-CounterLevel -Count 0 -Level 'Error' | Should -Be 'Info'
        Get-CounterLevel -Count 2 -Level 'Error' | Should -Be 'Error'
        Get-CounterLevel -Count 0 -Level 'Success' | Should -Be 'Info'
    }

    It 'Writes the success and failure counters through it' {
        $script:Source | Should -Match "-Level \(Get-CounterLevel -Count \`$script:DeploymentStats\.Failed -Level 'Error'\)"
        $script:Source | Should -Match "-Level \(Get-CounterLevel -Count \`$script:DeploymentStats\.InstalledSuccessfully -Level 'Success'\)"
    }
}

Describe 'PowerShell 7 child process' {
    BeforeAll {
        $script:HostPath = (Get-Process -Id $PID).Path
        $script:ChildSwitches = '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'
        # Long enough that a loaded PC cannot end the sleeper before the function returns
        $script:SleeperSeconds = 90

        $script:RestartText = $script:Ast.Find({ param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PowerShell7Restart' }, $true).Extent.Text

        function Stop-ChildFromPidFile {
            param([string]$PidFile)
            if (Test-Path -LiteralPath $PidFile) {
                Get-Process -Id ([int](Get-Content -LiteralPath $PidFile)) -ErrorAction SilentlyContinue |
                    Where-Object Path -eq $script:HostPath | Stop-Process -ErrorAction SilentlyContinue
            }
        }
    }

    BeforeEach {
        $script:RestartMarkerVariable = 'WINFORGE_PS7_RESTARTED'
    }

    It 'Leaves the output of a background job readable' {
        # The API server runs the script in a job, whose standard output carries its protocol
        $child = Join-Path $TestDrive 'job child.cmd'
        Set-Content -LiteralPath $child -Value '@echo off', 'echo child output', 'exit /b 4' -Encoding Ascii
        $job = Start-Job -ScriptBlock {
            param($Definition, $Child)
            $script:RestartMarkerVariable = 'WINFORGE_PS7_RESTARTED'
            . ([scriptblock]::Create($Definition))
            Invoke-PowerShell7Restart -Path $Child -ArgumentList '-x'
        } -ArgumentList $script:RestartText, $child
        try {
            $null = Wait-Job -Job $job -Timeout 60
            $result = @(Receive-Job -Job $job -ErrorAction SilentlyContinue 6>$null)

            $job.State | Should -Be 'Completed'
            $result | Should -Be @(4)
        } finally {
            Remove-Job -Job $job -Force
        }
    }

    It 'Ends the child when the deployment is stopped' {
        $pidFile = Join-Path $TestDrive 'stopped.txt'
        $child = Join-Path $TestDrive 'waits.ps1'
        Set-Content -LiteralPath $child -Encoding UTF8 -Value @'
param($PidFile, $Seconds)
# Renamed into place, so that the test never reads half a number
Set-Content -LiteralPath "$PidFile.new" -Value $PID
Move-Item -LiteralPath "$PidFile.new" -Destination $PidFile
Start-Sleep -Seconds $Seconds
'@
        # The host of this test is lent to the runspace, so that it is the console there too
        $runspace = [runspacefactory]::CreateRunspace($Host)
        $runspace.Open()
        $shell = [powershell]::Create()
        $shell.Runspace = $runspace
        $null = $shell.AddScript({
                param($Definition, $Path, $Arguments)
                $script:RestartMarkerVariable = 'WINFORGE_PS7_RESTARTED'
                . ([scriptblock]::Create($Definition))
                Invoke-PowerShell7Restart -Path $Path -ArgumentList $Arguments
            }).AddArgument($script:RestartText).AddArgument($script:HostPath).AddArgument(
            [string[]]($script:ChildSwitches + @($child, $pidFile, "$script:SleeperSeconds")))
        try {
            $null = $shell.BeginInvoke()
            $waited = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path -LiteralPath $pidFile) -and $waited.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
            $process = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile))

            $waited.Restart()
            $shell.Stop()

            $waited.Elapsed.TotalSeconds | Should -BeLessThan ($script:SleeperSeconds / 2)
            $process.WaitForExit(10000) | Should -BeTrue -Because 'the child must not outlive the stop'
        } finally {
            Stop-ChildFromPidFile -PidFile $pidFile
            $shell.Dispose()
            $runspace.Dispose()
        }
    }

    It 'Returns the exit code while a program the child left behind still runs' {
        $pidFile = Join-Path $TestDrive 'sleeper.txt'
        $child = Join-Path $TestDrive 'leaves.ps1'
        Set-Content -LiteralPath $child -Encoding UTF8 -Value @'
param($HostPath, $PidFile, $Seconds)
# Without the shell, the sleeper inherits the handles of this process
$info = [System.Diagnostics.ProcessStartInfo]::new($HostPath, "-NoProfile -Command Start-Sleep -Seconds $Seconds")
$info.UseShellExecute = $false
$sleeper = [System.Diagnostics.Process]::Start($info)
Set-Content -LiteralPath $PidFile -Value $sleeper.Id
exit 3
'@
        try {
            $code = Invoke-PowerShell7Restart -Path $script:HostPath -ArgumentList ($script:ChildSwitches + @($child, $script:HostPath, $pidFile, "$script:SleeperSeconds"))
            $sleeper = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile)) -ErrorAction SilentlyContinue

            $code | Should -Be 3
            $sleeper | Should -Not -BeNullOrEmpty -Because 'the function must not wait for it'
        } finally {
            Stop-ChildFromPidFile -PidFile $pidFile
        }
    }

    It 'Hands every argument over intact' {
        $folder = Join-Path $TestDrive 'with space'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        $child = Join-Path $folder 'echo arguments.ps1'
        $received = Join-Path $folder 'received.txt'
        Set-Content -LiteralPath $child -Encoding UTF8 -Value '[System.IO.File]::WriteAllLines($args[0], [string[]]@($args | Select-Object -Skip 1))'
        $accented = 'Poste ' + [char]0xE9 + 'l' + [char]0xE8 + 've'
        $sent = 'My profile', $accented, '', 'say "hi"', 'quote"only', 'C:\Win Forge\', 'C:\WinForge\', 'back\\"slash'

        $code = Invoke-PowerShell7Restart -Path $script:HostPath -ArgumentList ($script:ChildSwitches + @($child, $received) + $sent)

        $code | Should -Be 0
        @(Get-Content -LiteralPath $received -Encoding UTF8) | Should -BeExactly $sent
    }
}

Describe 'PowerShell 7 that does not start' {
    BeforeAll {
        # The script would otherwise log into the real profile folder
        $realData = '[Environment]::GetFolderPath(''LocalApplicationData'')'
        $olderHost = '-HostMajorVersion $PSVersionTable.PSVersion.Major'
        $script:Source.Contains($realData) | Should -BeTrue
        $script:Source.Contains($olderHost) | Should -BeTrue
        $repository = Join-Path $PSScriptRoot '..'
        $script:RestartFixture = Join-Path $TestDrive 'restarted'
        foreach ($folder in 'Core', 'Modules', 'Config\Locales') {
            New-Item -ItemType Directory -Path (Join-Path $script:RestartFixture $folder) -Force | Out-Null
        }
        Copy-Item (Join-Path $repository 'Core\*.psm1') (Join-Path $script:RestartFixture 'Core')
        Copy-Item (Join-Path $repository 'Config\version.json') (Join-Path $script:RestartFixture 'Config')
        Copy-Item (Join-Path $repository 'Config\Locales\*.json') (Join-Path $script:RestartFixture 'Config\Locales')
        # Taken for an older host, so that both shells reach the restart
        Set-Content -LiteralPath (Join-Path $script:RestartFixture 'Deploy-Win11Environment.ps1') -Encoding UTF8 -Value (
            $script:Source.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {').Replace($realData, '$env:LOCALAPPDATA').Replace($olderHost, '-HostMajorVersion 5'))
        $stubs = @{
            'EnvironmentDetection' = 'function Get-EnvironmentReport { $null }'
            'Prerequisites' = 'function Test-Prerequisites { @{} }
function Start-PrerequisitesInstallation { param([switch]$Force) @{ FailedSteps = [string[]]@(); PowerShell7 = @{ ExecutablePath = $env:WINFORGE_TEST_PWSH } } }'
            'ProfileManager' = 'function Get-DeploymentProfile { @{ Name = ''StubProfile''; Description = ''d''; InheritanceChain = @(''StubProfile''); Applications = @(); SystemConfig = @{} } }
function ConvertTo-Hashtable { param($InputObject) $InputObject }'
            'InstallationEngine' = 'function Install-Application { }'
            'SystemConfig' = 'function Get-SystemChangePlan { param($Config) }'
        }
        foreach ($stub in $stubs.GetEnumerator()) {
            Set-Content -LiteralPath (Join-Path $script:RestartFixture "Modules\$($stub.Key).psm1") -Value $stub.Value -Encoding UTF8
        }

        function Invoke-RestartFixture {
            param([string]$PowerShell7Path)
            $previousData = $env:LOCALAPPDATA
            $env:LOCALAPPDATA = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $env:WINFORGE_TEST_PWSH = $PowerShell7Path
            try {
                $hostPath = (Get-Process -Id $PID).Path
                $null = & $hostPath -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:RestartFixture 'Deploy-Win11Environment.ps1')
                [pscustomobject]@{
                    Code = $LASTEXITCODE
                    Log = (Get-ChildItem (Join-Path $env:LOCALAPPDATA 'WinForge\Logs') -Filter 'deployment_*.log' | Get-Content -Encoding UTF8) -join "`n"
                }
            } finally {
                $env:LOCALAPPDATA = $previousData
                $env:WINFORGE_TEST_PWSH = $null
            }
        }
    }

    It 'Logs the reason and goes on with the deployment' {
        $broken = Join-Path $TestDrive 'broken.exe'
        Set-Content -LiteralPath $broken -Value 'not a program' -Encoding Ascii

        $run = Invoke-RestartFixture -PowerShell7Path $broken

        $run.Code | Should -Be 0 -Because $run.Log
        $run.Log | Should -Match '\[Warning\] PowerShell 7 (did not start, so|n.a pas d\S+marr\S+, le) [^:]+: \S'
        $run.Log | Should -Match '(?s)(did not start|n.a pas d\S+marr).*StubProfile'
    }

    It 'Ends with the exit code of a child that started and failed' {
        $failing = Join-Path $TestDrive 'failing.cmd'
        Set-Content -LiteralPath $failing -Value '@echo off', 'exit /b 7' -Encoding Ascii

        $run = Invoke-RestartFixture -PowerShell7Path $failing

        $run.Code | Should -Be 7 -Because $run.Log
        $run.Log | Should -Not -Match 'StubProfile'
    }
}

Describe 'Parallel installation log' {
    BeforeAll {
        # The branch of the script itself, run with a stubbed parallel engine
        $block = $script:Ast.Find({ param($node)
                $node -is [System.Management.Automation.Language.IfStatementAst] -and
                $node.Clauses[0].Item1.Extent.Text -eq '$Parallel' -and
                $node.Extent.Text -match 'Install-ApplicationsParallel' }, $true)
        $script:ParallelBlock = [scriptblock]::Create($block.Extent.Text)

        function Install-ApplicationsParallel { param($Applications, [switch]$Force, $MaxParallel) $script:ParallelResults }

        function Invoke-ParallelFixture {
            param([object[]]$Results, [object[]]$Applications = @())
            $script:ParallelResults = $Results
            $script:DeploymentStats = New-Stats
            $script:LogLines = [System.Collections.Generic.List[string]]::new()
            $Parallel = $true
            $Force = $false
            $MaxParallelJobs = 2
            $applications = $Applications
            . $script:ParallelBlock
            $script:LogLines -join "`n"
        }
    }

    BeforeEach {
        Mock Write-Log { $script:LogLines.Add("[$Level] $Message") }
        Mock Write-Host { }
    }

    It 'Logs the name and the reason of a failed application' {
        $log = Invoke-ParallelFixture -Results @{ ApplicationName = 'Alpha'; Success = $false; Message = 'no source answered' } `
            -Applications ([pscustomobject]@{ Name = 'Alpha'; Required = $true })

        $log | Should -Match '\[Error\] .*Failed: Alpha - no source answered'
        $log | Should -Match '\[Warning\] .*Required: 1'
        $script:DeploymentStats.Failed | Should -Be 1
    }

    It 'Logs a failure without a message or without a name' {
        Set-StrictMode -Version Latest
        $log = Invoke-ParallelFixture -Results @{ ApplicationName = 'Beta'; Success = $false }, @{ Success = $false }

        $log | Should -Match '\[Error\] .*Failed: Beta - Unknown'
        $log | Should -Match '\[Error\] .*Failed: Unknown - Unknown'
        $script:DeploymentStats.Failed | Should -Be 2
    }

    It 'Logs an update that is unavailable as a warning' {
        $log = Invoke-ParallelFixture -Results @{ ApplicationName = 'Gamma'; Success = $false; UpdateUnavailable = $true; Message = 'no package manager' }

        $log | Should -Match '\[Warning\] .*Gamma: no package manager'
        $log | Should -Not -Match '\[Error\]'
    }

    It 'Logs the applications that did not fail' {
        $log = Invoke-ParallelFixture -Results @{ ApplicationName = 'Delta'; Success = $true },
            @{ ApplicationName = 'Epsilon'; Success = $true; AlreadyInstalled = $true },
            @{ ApplicationName = 'Zeta'; Success = $false; Skipped = $true }

        $log | Should -Match '\[Success\] .*Completed: Delta'
        $log | Should -Match '\[Success\] .*Epsilon is already installed'
        $log | Should -Match '\[Warning\] .*\[SKIP\] .*Zeta'
        $log | Should -Not -Match '\[Error\]'
    }
}
