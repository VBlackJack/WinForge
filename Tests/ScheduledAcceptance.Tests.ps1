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

# The acceptance script installs software: it is never run here beyond its refusal. Only its
# functions are loaded from the syntax tree.
BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent
    $script:ScriptPath = Join-Path $script:RepoRoot 'Tools\Test-ScheduledAcceptance.ps1'
    $tokens = $null
    $errors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
    if (@($errors).Count) { throw "The script does not parse: $($errors[0].Message)" }

    $names = 'Test-ScheduledAcceptanceHost', 'Get-ScheduledAcceptanceApplication', 'New-ScheduledAcceptanceProfile',
    'Test-ScheduledRunEnded', 'Get-ApplicationLogOutcome', 'Assert-InstalledAsReported', 'Assert-ToldTruthfully',
    'Assert-TaskResultMatchesMachine', 'Get-WinGetOnlyStatement', 'Get-LogProblemLine', 'New-ScheduledAcceptanceReport',
    'ConvertTo-ScheduledSummary', 'Save-ScheduledAcceptanceReport', 'Invoke-ScheduledCheck', 'Test-ScheduledAcceptancePassed',
    'Test-ChocolateyRecord', 'Group-ArchiveWarning', 'Assert-NoSystemOnlyCopy', 'Get-UninstallEntry', 'Get-MachineTrace',
    'Get-SystemWinGetProbeCode', 'Get-SystemWinGetStatement'
    $sources = foreach ($wanted in $names) {
        $definition = $script:Ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
            }, $true)
        if (-not $definition) { throw "Function not found: $wanted" }
        $definition.Extent.Text
    }
    . ([scriptblock]::Create($sources -join "`n"))

    $install = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json).install
    $script:Text = @{ completed = $install.completed; failed = $install.failed; already_installed = $install.already_installed }
}

Describe 'Scheduled acceptance guard' {
    It 'answers <Expected> for <Label>' -ForEach @(
        @{ Label = 'a named VMware guest'; Name = 'LAB'; Model = 'VMware Virtual Platform'; Actions = ''; Runner = ''; Expected = $true }
        @{ Label = 'another VMware guest'; Name = 'OTHER'; Model = 'VMware Virtual Platform'; Actions = ''; Runner = ''; Expected = $false }
        @{ Label = 'a normal PC'; Name = 'LAB'; Model = 'Laptop 14'; Actions = ''; Runner = ''; Expected = $false }
        @{ Label = 'GITHUB_ACTIONS alone'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = 'true'; Runner = ''; Expected = $false }
        @{ Label = 'RUNNER_ENVIRONMENT alone'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = ''; Runner = 'github-hosted'; Expected = $false }
        @{ Label = 'a self-hosted runner'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = 'true'; Runner = 'self-hosted'; Expected = $false }
        @{ Label = 'a named GitHub-hosted runner'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = 'true'; Runner = 'github-hosted'; Expected = $true }
        @{ Label = 'a runner under another name'; Name = 'OTHER'; Model = 'Virtual Machine'; Actions = 'true'; Runner = 'github-hosted'; Expected = $false }
    ) {
        Test-ScheduledAcceptanceHost -ComputerName 'LAB' -ExpectedComputerName $Name -Model $Model -GitHubActions $Actions -RunnerEnvironment $Runner |
            Should -Be $Expected
    }

    It 'refuses to run here under another computer name, and writes nothing' {
        $reports = Join-Path $TestDrive 'refused'
        # -WhatIf too: a broken guard would still stop before the first change
        { & $script:ScriptPath -ExpectedComputerName "not-$env:COMPUTERNAME" -RootPath $script:RepoRoot -ReportDirectory $reports -WhatIf } |
            Should -Throw '*disposable VMware guest or GitHub-hosted runner*'
        $reports | Should -Not -Exist
    }

    It 'stops the script before anything else when the host is refused' {
        $statements = @($script:Ast.EndBlock.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] })
        $guard = @($statements | Where-Object { $_.Extent.Text -match '^if \(-not \(Test-ScheduledAcceptanceHost' })
        $guard.Count | Should -Be 1
        $guard[0].Extent.Text | Should -Match 'throw '
        $before = @($statements | Where-Object { $_.Extent.StartOffset -lt $guard[0].Extent.StartOffset })
        # Only settings, constants and the read of the machine model may come before the guard
        @($before | Where-Object { $_ -isnot [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Extent.Text -notmatch '^Set-StrictMode ' }).Count |
            Should -Be 0
    }
}

Describe 'Scheduled acceptance applications' {
    BeforeAll {
        $script:Catalog = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Apps\Database\applications.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Applications
        $script:Applications = @(Get-ScheduledAcceptanceApplication)
    }

    It 'takes 7-Zip for its Chocolatey source' {
        $script:Applications[0].AppId | Should -Be '7Zip'
        $script:Catalog.'7Zip'.Sources.Chocolatey | Should -Not -BeNullOrEmpty
    }

    It 'takes an application that only WinGet provides' {
        $app = @($script:Applications | Where-Object Role -EQ 'WinGetOnly')[0]
        $sources = $script:Catalog.($app.AppId).Sources
        $sources.Winget | Should -Not -BeNullOrEmpty
        @($sources.Chocolatey, $sources.Store, $sources.DirectUrl | Where-Object { $_ }).Count | Should -Be 0
    }

    It 'takes a direct download with its SHA256 as only source' {
        $app = @($script:Applications | Where-Object Role -EQ 'DirectDownload')[0]
        $sources = $script:Catalog.($app.AppId).Sources
        $sources.ExpectedSHA256 | Should -Match '^[0-9A-Fa-f]{64}$'
        $sources.DirectUrl | Should -Not -BeNullOrEmpty
        @($sources.Winget, $sources.Chocolatey, $sources.Store | Where-Object { $_ }).Count | Should -Be 0
    }

    It 'names them as the catalog does and looks where the catalog detects them' {
        foreach ($app in $script:Applications) {
            $entry = $script:Catalog.($app.AppId)
            $entry.Name | Should -Be $app.Name
            if ($entry.Detection.Method -eq 'File') { $entry.Detection.Path | Should -Be "%ProgramFiles%\$($app.FilePath)" }
        }
    }

    It 'writes a profile the engine loads with the sources of the catalog' {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = Join-Path $TestDrive 'appdata'
            $null = New-Item -ItemType Directory -Force $env:LOCALAPPDATA
            $path = Join-Path $TestDrive 'ScheduledAcceptance.json'
            New-ScheduledAcceptanceProfile -Name 'ScheduledAcceptance' -Application $script:Applications -DnsServers '9.9.9.9' |
                ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding utf8
            Import-Module (Join-Path $script:RepoRoot 'Modules\ProfileManager.psm1') -Force
            $loaded = Get-DeploymentProfile -ProfileName $path -ProfilesDirectory $TestDrive
            @($loaded.Applications).Count | Should -Be 3
            @($loaded.Applications | Where-Object Name -EQ '7-Zip')[0].Sources.Chocolatey | Should -Be '7zip'
            $loaded.SystemConfig.Keys | Should -Contain 'Network'
        } finally {
            $env:LOCALAPPDATA = $saved
        }
    }
}

Describe 'End of the scheduled run' {
    It 'answers <Expected> for <Label>' -ForEach @(
        @{ Label = 'a running task'; State = 'Running'; Result = 267009; Ran = 1; Expected = $false }
        @{ Label = 'a queued task'; State = 'Queued'; Result = 0; Ran = 1; Expected = $false }
        @{ Label = 'a task that has not run'; State = 'Ready'; Result = 267011; Ran = 1; Expected = $false }
        @{ Label = 'the run of another day'; State = 'Ready'; Result = 0; Ran = -3600; Expected = $false }
        @{ Label = 'a run that succeeded'; State = 'Ready'; Result = 0; Ran = 0; Expected = $true }
        @{ Label = 'a run that failed'; State = 'Ready'; Result = 1; Ran = 2; Expected = $true }
    ) {
        $start = [datetime]'2026-01-01T10:00:00'
        Test-ScheduledRunEnded -State $State -LastTaskResult $Result -LastRunTime $start.AddSeconds($Ran) -StartedAt $start -PendingResult 267009, 267011, 267045 |
            Should -Be $Expected
    }

    It 'does not end without a run time' {
        Test-ScheduledRunEnded -State 'Ready' -LastTaskResult 0 -LastRunTime $null -StartedAt (Get-Date) -PendingResult 267009 | Should -BeFalse
    }
}

Describe 'Scheduled acceptance log' {
    It 'reads <Expected> from <Line>' -ForEach @(
        @{ Line = '[x] [Success]   [OK] Completed: 7-Zip'; Expected = 'Installed' }
        @{ Line = '[x] [Success]   [OK] 7-Zip is already installed'; Expected = 'AlreadyInstalled' }
        @{ Line = '[x] [Error]   [FAIL] Failed: 7-Zip - All methods failed: Winget'; Expected = 'Failed' }
        @{ Line = '[x] [Warning]   [SKIP] Skipping 7-Zip - Not compatible with Sandbox'; Expected = 'Skipped' }
        @{ Line = '[x] [Warning]   [WARN] 7-Zip: cannot be updated'; Expected = 'UpdateUnavailable' }
        @{ Line = '[x] [Success]   [OK] Completed: 7-Zip Extra'; Expected = 'NotReported' }
        @{ Line = '[x] [Info] [8] Processing: 7-Zip (Compression)'; Expected = 'NotReported' }
    ) {
        (Get-ApplicationLogOutcome -Line 'x', $Line -Name '7-Zip' -Text $script:Text).Outcome | Should -Be $Expected
    }

    It 'keeps the lines of the application' {
        $lines = '[x] Processing: 7-Zip (Compression)', '[x] Processing: LocalSend (Utility)'
        @((Get-ApplicationLogOutcome -Line $lines -Name '7-Zip' -Text $script:Text).Lines) | Should -Be @($lines[0])
    }

    It 'reports nothing without a log' {
        (Get-ApplicationLogOutcome -Line @() -Name '7-Zip' -Text $script:Text).Outcome | Should -Be 'NotReported'
    }

    It 'separates warnings and errors and ignores a zero count' {
        $found = Get-LogProblemLine -Line '[x] [Warning] careful', '[x] [Error]   Failed: 0', '[x] [Error]   Failed: 1', '[x] [Info] fine'
        @($found.Warnings).Count | Should -Be 1
        @($found.Errors) | Should -Be @('[x] [Error]   Failed: 1')
    }
}

Describe 'Scheduled acceptance verdicts' {
    It 'accepts an application that is there and reported as installed' {
        Assert-InstalledAsReported -Name 'A' -Present $true -Outcome 'Installed' | Should -Match 'reported as installed'
    }

    It 'refuses present = <Present> with the log <Outcome>' -ForEach @(
        @{ Present = $false; Outcome = 'Installed' }
        @{ Present = $false; Outcome = 'Failed' }
        @{ Present = $true; Outcome = 'Failed' }
        @{ Present = $true; Outcome = 'NotReported' }
        @{ Present = $true; Outcome = 'AlreadyInstalled' }
    ) {
        { Assert-InstalledAsReported -Name 'A' -Present $Present -Outcome $Outcome } | Should -Throw
    }

    It 'accepts both true outcomes of the WinGet-only application' {
        Assert-ToldTruthfully -Name 'A' -Present $true -Outcome 'Installed' -TaskResult 0 | Should -Match 'installed'
        Assert-ToldTruthfully -Name 'A' -Present $false -Outcome 'Failed' -TaskResult 1 | Should -Match 'absent'
    }

    It 'refuses present = <Present>, log <Outcome>, result <Result>' -ForEach @(
        @{ Present = $false; Outcome = 'Failed'; Result = 0 }
        @{ Present = $false; Outcome = 'Failed'; Result = $null }
        @{ Present = $false; Outcome = 'NotReported'; Result = 1 }
        @{ Present = $false; Outcome = 'Installed'; Result = 0 }
        @{ Present = $true; Outcome = 'Failed'; Result = 1 }
    ) {
        { Assert-ToldTruthfully -Name 'A' -Present $Present -Outcome $Outcome -TaskResult $Result } | Should -Throw
    }

    It 'answers <Passes> to the result <Result> with present = <Present>' -ForEach @(
        @{ Present = $true; Result = 0; Passes = $true }
        @{ Present = $true; Result = 1; Passes = $false }
        @{ Present = $false; Result = 1; Passes = $true }
        @{ Present = $false; Result = 0; Passes = $false }
        @{ Present = $true; Result = $null; Passes = $false }
    ) {
        $items = [pscustomobject]@{ Name = 'A'; Present = $Present; LogOutcome = 'Installed' }
        $check = { Assert-TaskResultMatchesMachine -Application $items -TaskResult $Result }
        if ($Passes) { $check | Should -Not -Throw } else { $check | Should -Throw }
    }

    It 'says which of the outcomes was seen' {
        Get-WinGetOnlyStatement -Name 'A' -Present $false -Outcome 'Failed' -TaskResult 1 |
            Should -Be 'Seen for A, which only WinGet provides: absent on the machine, log: Failed, task result: 1.'
    }
}

Describe 'Scheduled acceptance machine trace' {
    BeforeAll {
        # The constants of the script, under names that the mock can tell apart
        $script:MachineUninstallKeys = @('machine-key')
        $script:SystemUninstallKey = 'system-key'
        $script:UninstallKeys = @('machine-key', 'account-key', 'system-key')
        $script:LocalSend = @(Get-ScheduledAcceptanceApplication | Where-Object Role -EQ 'WinGetOnly')[0]
    }

    It 'sees <Label>' -ForEach @(
        @{ Label = 'an installation for the machine'; File = $true; Machine = $true; Account = $false; System = $false; Folder = $false; Present = $true; Found = $true; SystemOnly = $false }
        @{ Label = 'a program without a machine entry'; File = $true; Machine = $false; Account = $true; System = $false; Folder = $false; Present = $false; Found = $true; SystemOnly = $false }
        @{ Label = 'a machine entry without the program'; File = $false; Machine = $true; Account = $false; System = $false; Folder = $false; Present = $false; Found = $true; SystemOnly = $false }
        @{ Label = 'an entry of SYSTEM'; File = $false; Machine = $false; Account = $false; System = $true; Folder = $false; Present = $false; Found = $true; SystemOnly = $true }
        @{ Label = 'a folder in the profile of SYSTEM'; File = $true; Machine = $true; Account = $false; System = $false; Folder = $true; Present = $true; Found = $true; SystemOnly = $true }
        @{ Label = 'nothing'; File = $false; Machine = $false; Account = $false; System = $false; Folder = $false; Present = $false; Found = $false; SystemOnly = $false }
    ) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $programFiles = Join-Path $root 'ProgramFiles'
        $systemProfile = Join-Path $root 'SystemProfile'
        if ($File) { $null = New-Item -ItemType File -Force (Join-Path $programFiles $script:LocalSend.FilePath) }
        if ($Folder) { $null = New-Item -ItemType Directory -Force (Join-Path $systemProfile 'AppData\Local\Programs\LocalSend') }
        $held = @{ 'machine-key' = $Machine; 'account-key' = $Account; 'system-key' = $System }
        Mock Get-UninstallEntry { if (@($Key | Where-Object { $held[$_] }).Count) { 'LocalSend 1.0' } }

        $trace = Get-MachineTrace -Application $script:LocalSend -ProgramFiles $programFiles -SystemProfile $systemProfile

        $trace.Present | Should -Be $Present
        $trace.Found | Should -Be $Found
        [bool]$trace.SystemOnly | Should -Be $SystemOnly
    }

    It 'takes the program file alone for an application of another source' {
        $app = @(Get-ScheduledAcceptanceApplication)[0]
        $programFiles = Join-Path $TestDrive 'other'
        $null = New-Item -ItemType File -Force (Join-Path $programFiles $app.FilePath)
        Mock Get-UninstallEntry { }
        (Get-MachineTrace -Application $app -ProgramFiles $programFiles -SystemProfile $programFiles).Present | Should -BeTrue
    }

    It 'fails on a copy that only SYSTEM has' {
        Assert-NoSystemOnlyCopy -Name 'A' -Evidence '' | Should -Match 'no copy'
        { Assert-NoSystemOnlyCopy -Name 'A' -Evidence 'uninstall entry of SYSTEM A' } | Should -Throw '*only SYSTEM has*'
    }

    It 'requires every application, the one of WinGet included' {
        $loop = @($script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ForEachStatementAst] }, $true) |
                Where-Object { $_.Body.Extent.Text -match 'Assert-InstalledAsReported' })
        $loop.Count | Should -Be 1
        $loop[0].Condition.Extent.Text | Should -Be '$report.Applications'
        $script:Ast.Extent.Text | Should -Match 'Assert-NoSystemOnlyCopy -Name \$wingetOnly\.Name -Evidence \$wingetOnly\.SystemOnly'
    }
}

Describe 'Scheduled acceptance WinGet of SYSTEM' {
    It 'asks the engine of the schedule, with a temporary folder of its own' {
        # A stand-in engine, whose answer shows what the probe did before asking
        $engine = Join-Path $TestDrive "protected 'x'\engine"
        $null = New-Item -ItemType Directory -Force (Join-Path $engine 'Core')
        Set-Content -LiteralPath (Join-Path $engine 'Core\PackagedProgramTrust.psm1') -Value @'
function Get-RunnableWinGet {
    [pscustomobject]@{ Program = $null; Refusal = "TEMP=$env:TEMP TMP=$env:TMP there=$(Test-Path -LiteralPath $env:TMP)" }
}
'@
        $receipt = Join-Path $TestDrive 'probe.json'
        $temporary = Join-Path (Split-Path $engine -Parent) 'probe-temp'
        $code = Get-SystemWinGetProbeCode -ReceiptPath $receipt -EnginePath $engine -TemporaryPath $temporary
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
        $null = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -EncodedCommand $encoded 2>&1

        $answer = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
        $answer.Used.Error | Should -BeNullOrEmpty
        $answer.Used.Refusal | Should -Be "TEMP=$temporary TMP=$temporary there=True"
        $temporary | Should -Not -Exist
    }

    It 'still answers when the engine cannot be asked' {
        $receipt = Join-Path $TestDrive 'broken.json'
        $temporary = Join-Path $TestDrive 'broken-temp'
        $code = Get-SystemWinGetProbeCode -ReceiptPath $receipt -EnginePath (Join-Path $TestDrive 'absent') -TemporaryPath $temporary
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
        $null = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -EncodedCommand $encoded 2>&1

        $answer = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
        $answer.Identity | Should -Not -BeNullOrEmpty
        $answer.Used.Error | Should -Not -BeNullOrEmpty
        $temporary | Should -Not -Exist
    }

    It 'says <Expected>' -ForEach @(
        @{ Program = 'C:\w\winget.exe'; Refusal = $null; Failure = $null; Expected = 'C:\w\winget.exe v1' }
        @{ Program = $null; Refusal = 'too old'; Failure = $null; Expected = 'refused: too old' }
        @{ Program = $null; Refusal = $null; Failure = $null; Expected = 'none' }
        @{ Program = $null; Refusal = $null; Failure = 'no module'; Expected = 'not measured: no module' }
    ) {
        $used = [pscustomobject]@{ Program = $Program; Refusal = $Refusal; Version = if ($Program) { 'v1' }; Error = $Failure }
        Get-SystemWinGetStatement -Used $used | Should -Be $Expected
    }
}

Describe 'Scheduled acceptance results' {
    It 'leaves readable results after each check, marked as partial' {
        $folder = (New-Item -ItemType Directory -Force (Join-Path $TestDrive 'partial')).FullName
        $report = New-ScheduledAcceptanceReport -Directory $folder
        $report.Measurements['Duration'] = '00:01:00'
        Invoke-ScheduledCheck $report 'first' { throw 'broken | here' }
        $saved = Get-Content -LiteralPath (Join-Path $folder 'scheduled-acceptance.json') -Raw | ConvertFrom-Json
        @($saved.Checks).Count | Should -Be 1
        $saved.Completed | Should -BeFalse
        $summary = Get-Content -LiteralPath (Join-Path $folder 'summary.md') -Raw
        $summary | Should -Match 'results are partial'
        $summary | Should -Match 'broken / here'
        $summary | Should -Match 'Duration: 00:01:00'
    }

    It 'passes only a completed run whose checks all passed' {
        $report = New-ScheduledAcceptanceReport
        Invoke-ScheduledCheck $report 'only' { }
        Test-ScheduledAcceptancePassed -Report $report | Should -BeFalse
        $report.Completed = $true
        Test-ScheduledAcceptancePassed -Report $report | Should -BeTrue
        Invoke-ScheduledCheck $report 'second' { throw 'no' }
        Test-ScheduledAcceptancePassed -Report $report | Should -BeFalse
    }
}

Describe 'Scheduled acceptance Chocolatey record' {
    It 'holds a package by its file, not by a leftover folder' {
        $root = Join-Path $TestDrive 'chocolatey'
        $null = New-Item -ItemType Directory -Force (Join-Path $root 'lib\7zip.install')
        Test-ChocolateyRecord -Root $root -Package '7zip.install' | Should -BeFalse
        Set-Content -LiteralPath (Join-Path $root 'lib\7zip.install\7zip.install.nupkg') -Value 'x'
        Test-ChocolateyRecord -Root $root -Package '7zip.install' | Should -BeTrue
    }
}

Describe 'Scheduled acceptance archive warnings' {
    It 'counts them in the summary and keeps every line in the report' {
        $english = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $template = $english.security.archive.dangerous_filetype_warning
        $report = New-ScheduledAcceptanceReport
        $report.ArchiveWarningPattern = '\[Warning\].*' + [regex]::Escape(($template -split '\{Entry\}')[0])
        foreach ($entry in 'a.dll', 'b.exe') { $report.Warnings.Add("[x] [Warning]   $($template.Replace('{Entry}', $entry))") }
        $report.Warnings.Add('[x] [Warning]   prerequisite failed')
        $summary = (ConvertTo-ScheduledSummary -Report $report) -join "`n"
        $summary | Should -Not -Match 'a\.dll|b\.exe'
        $summary | Should -Match 'prerequisite failed'
        $summary | Should -Match '2 lines flag a dangerous file type'
        $report.Warnings.Count | Should -Be 3
    }

    It 'leaves the lines alone without such a warning' {
        @(Group-ArchiveWarning -Line 'one', 'two' -Pattern 'absent') | Should -Be @('one', 'two')
        @(Group-ArchiveWarning -Line @() -Pattern 'absent').Count | Should -Be 0
    }
}

Describe 'Scheduled acceptance workflow step' {
    BeforeAll {
        $workflow = (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.github\workflows\release-acceptance.yml') -Raw -Encoding UTF8) -replace "`r", ''
        $script:Engine = [regex]::Match($workflow, '(?s)\n  engine:\n.*?(?=\n  application:\n)').Value
        $script:Step = [regex]::Match($script:Engine, '(?s)- name: Deploy on schedule as SYSTEM\n.*?(?=\n      - name: )').Value
    }

    It 'is in the engine job, after the guest scenarios and before the upload' {
        $guest = $script:Engine.IndexOf('- name: Install, update, roll back and run as SYSTEM')
        $own = $script:Engine.IndexOf('- name: Deploy on schedule as SYSTEM')
        $guest | Should -BeGreaterThan 0
        $own | Should -BeGreaterThan $guest
        $script:Engine.IndexOf('- name: Upload the engine results') | Should -BeGreaterThan $own
    }

    It 'runs under the conditions of the guest scenarios' {
        $script:Step | Should -Match ([regex]::Escape('if: ${{ !cancelled() && steps.extract.outcome == ''success'' && steps.clean.outcome == ''success'' }}'))
        $script:Step | Should -Match 'Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force'
    }

    It 'calls the script with the package and its own result folder' {
        $script:Step | Should -Match ([regex]::Escape('.\Tools\Test-ScheduledAcceptance.ps1 -ExpectedComputerName $env:COMPUTERNAME -RootPath $env:PACKAGE_ROOT'))
        $script:Step | Should -Match ([regex]::Escape('-ReportDirectory results\scheduled '))
        $script:Step | Should -Match ([regex]::Escape('-Confirm:$false'))
    }

    It 'leaves the script the time to stop waiting by itself' {
        $script:Step -match 'timeout-minutes: (\d+)' | Should -BeTrue
        $minutes = [int]$Matches[1]
        $parameter = $script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'RunTimeoutSeconds' }
        ($minutes * 60 - $parameter.DefaultValue.Value) | Should -BeGreaterOrEqual 300
    }
}

Describe 'Scheduled acceptance without PowerShell 7' {
    BeforeAll {
        $names = 'Get-ExpectedTaskProgram', 'Assert-TaskProgram', 'Assert-FilePresence', 'Get-ProbeTaskArgument',
        'Assert-LogPowerShellVersion', 'Assert-ContinuedInPowerShell7', 'Assert-NoPowerShellInstallation',
        'Assert-RunSucceeded', 'Wait-ScheduledRun'
        $sources = foreach ($wanted in $names) {
            $definition = $script:Ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
                }, $true)
            if (-not $definition) { throw "Function not found: $wanted" }
            $definition.Extent.Text
        }
        . ([scriptblock]::Create($sources -join "`n"))

        $english = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:Header = $english.log.powershell_version
        $script:Installing = $english.prerequisites.powershell.installing
        $script:Already = $english.prerequisites.powershell.already_installed
    }

    It 'has a switch with its help' {
        $parameter = $script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'WindowsPowerShell' }
        $parameter.StaticType | Should -Be ([switch])
        $script:Ast.Extent.Text | Should -Match '(?m)^\.PARAMETER WindowsPowerShell\s*$'
    }

    It 'expects the PowerShell 7 of Program Files, or the one of the system folder with the switch' {
        Get-ExpectedTaskProgram -ProgramFiles 'C:\PF' -SystemDirectory 'C:\W\system32' | Should -Be 'C:\PF\PowerShell\7\pwsh.exe'
        Get-ExpectedTaskProgram -ProgramFiles 'C:\PF' -SystemDirectory 'C:\W\system32' -WindowsPowerShell |
            Should -Be 'C:\W\system32\WindowsPowerShell\v1.0\powershell.exe'
    }

    It 'judges the program of the task without regard to case or quotes' {
        Assert-TaskProgram -Program '"c:\pf\PowerShell\7\PWSH.EXE"' -Expected 'C:\PF\PowerShell\7\pwsh.exe' | Should -Match 'pwsh'
        { Assert-TaskProgram -Program 'C:\other\pwsh.exe' -Expected 'C:\PF\PowerShell\7\pwsh.exe' } | Should -Throw '*C:\other\pwsh.exe*'
    }

    It 'judges a file that must be there or not' {
        $file = Join-Path $TestDrive 'there.exe'
        Set-Content -LiteralPath $file -Value 'x'
        Assert-FilePresence -Path $file -Expected $true | Should -Match 'there'
        Assert-FilePresence -Path (Join-Path $TestDrive 'gone.exe') -Expected $false | Should -Match 'gone'
        { Assert-FilePresence -Path $file -Expected $false } | Should -Throw
        { Assert-FilePresence -Path (Join-Path $TestDrive 'gone.exe') -Expected $true } | Should -Throw
    }

    It 'starts the probe with the policy of the task' {
        Get-ProbeTaskArgument -EncodedCommand 'QQ==' | Should -Be '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand QQ=='
    }

    It 'quotes the header line of the version' {
        $line = $script:Header.Replace('{Version}', '5.1.26100.1')
        Assert-LogPowerShellVersion -Line 'x', $line -Template $script:Header -Version '5.1' | Should -Be "'$line'"
    }

    It 'refuses <Label> for version 7' -ForEach @(
        @{ Label = 'a log without header'; Version = $null }
        @{ Label = 'a log of 5.1'; Version = '5.1.1' }
        @{ Label = 'a version that only begins alike'; Version = '70.0' }
    ) {
        $lines = @('x')
        if ($Version) { $lines += $script:Header.Replace('{Version}', $Version) }
        { Assert-LogPowerShellVersion -Line $lines -Template $script:Header -Version '7' } | Should -Throw
    }

    It 'wants the first log in 5.1 and the last one in 7' {
        $five = $script:Header.Replace('{Version}', '5.1.1')
        $seven = $script:Header.Replace('{Version}', '7.5.0')
        Assert-ContinuedInPowerShell7 -First $five -Last $seven -Template $script:Header -From '5.1' -To '7' | Should -Match '5\.1\.1.*7\.5\.0'
        { Assert-ContinuedInPowerShell7 -First $seven -Last $seven -Template $script:Header -From '5.1' -To '7' } | Should -Throw
        { Assert-ContinuedInPowerShell7 -First $five -Last $five -Template $script:Header -From '5.1' -To '7' } | Should -Throw
        { Assert-ContinuedInPowerShell7 -First @() -Last @() -Template $script:Header -From '5.1' -To '7' } | Should -Throw
    }

    It 'sees that PowerShell 7 is not installed again' {
        $skip = '[x] [Info] ' + $script:Already.Replace('{Version}', '7.5.0')
        $install = '[x] [Info] ' + $script:Installing
        Assert-NoPowerShellInstallation -Line $skip -Installing $script:Installing -AlreadyInstalled $script:Already | Should -Match '7\.5\.0'
        { Assert-NoPowerShellInstallation -Line $skip, $install -Installing $script:Installing -AlreadyInstalled $script:Already } | Should -Throw
        { Assert-NoPowerShellInstallation -Line 'x' -Installing $script:Installing -AlreadyInstalled $script:Already } | Should -Throw
    }

    It 'wants a run that ended by itself with result 0' {
        Assert-RunSucceeded -Run ([pscustomobject]@{ Ended = $true; Result = 0 }) | Should -Match 'result 0'
        { Assert-RunSucceeded -Run ([pscustomobject]@{ Ended = $true; Result = 1 }) } | Should -Throw
        { Assert-RunSucceeded -Run ([pscustomobject]@{ Ended = $false; Result = $null }) } | Should -Throw
        { Assert-RunSucceeded -Run $null } | Should -Throw
    }

    It 'waits for two readings of an ended task' {
        $script:Readings = 0
        Mock Start-Sleep { }
        Mock Get-ScheduledTask { $script:Readings++; [pscustomobject]@{ State = if ($script:Readings -lt 3) { 'Running' } else { 'Ready' } } }
        Mock Get-ScheduledTaskInfo { [pscustomobject]@{ LastTaskResult = 0; LastRunTime = Get-Date } }
        $script:Polls = 0

        $run = Wait-ScheduledRun -TaskName 'n' -TaskPath '\p\' -StartedAt (Get-Date).AddSeconds(-1) -TimeoutSeconds 30 -PollSeconds 1 `
            -PendingResult 267009 -OnPoll { $script:Polls++ }

        $run.Ended | Should -BeTrue
        $run.Result | Should -Be 0
        $script:Polls | Should -Be 4
    }

    It 'gives up on a task that stays running' {
        Mock Start-Sleep { }
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Running' } }
        Mock Get-ScheduledTaskInfo { [pscustomobject]@{ LastTaskResult = 267009; LastRunTime = Get-Date } }

        $run = Wait-ScheduledRun -TaskName 'n' -TaskPath '\p\' -StartedAt (Get-Date) -TimeoutSeconds 1 -PollSeconds 1 -PendingResult 267009

        $run.Ended | Should -BeFalse
        $run.Result | Should -BeNullOrEmpty
    }

    It 'runs the schedule a second time with the switch' {
        @($script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-ScheduledRun' }, $true)).Count |
            Should -Be 2
    }

    It 'checks that Chocolatey came with the run, which only Windows PowerShell can have installed' {
        $checks = @($script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-ScheduledCheck' }, $true))
        $check = @($checks | Where-Object { $_.Extent.Text -match "'Chocolatey is there after the run'" })
        $check.Count | Should -Be 1
        $check[0].Extent.Text | Should -Match ([regex]::Escape("Assert-FilePresence -Path (Join-Path `$chocolateyRoot 'bin\choco.exe') -Expected `$true"))
        $run = $script:Ast.Find({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-ScheduledRun' }, $true)
        $check[0].Extent.StartOffset | Should -BeGreaterThan $run.Extent.StartOffset
        $block = $check[0].Parent
        while ($block -and $block -isnot [System.Management.Automation.Language.IfStatementAst]) { $block = $block.Parent }
        $block.Clauses[0].Item1.Extent.Text | Should -Be '$WindowsPowerShell'
    }

    It 'reads every file as UTF-8, the encoding that both shells read right' {
        $reads = @($script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Get-Content' }, $true))
        $reads.Count | Should -BeGreaterThan 0
        foreach ($read in $reads) { $read.Extent.Text | Should -Match '-Encoding UTF8' }
    }
}

Describe 'Scheduled acceptance workflow case without PowerShell 7' {
    BeforeAll {
        $workflow = (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.github\workflows\release-acceptance.yml') -Raw -Encoding UTF8) -replace "`r", ''
        $script:Job = [regex]::Match($workflow, '(?s)\n  engine:\n.*?(?=\n  application:\n)').Value
        $script:Steps = @($script:Job -split '\n(?=      - )' | Select-Object -Skip 1)
        $script:OwnCondition = "matrix\.case == 'without-powershell-7'"
        $script:Own = @($script:Steps | Where-Object { $_ -match $script:OwnCondition })
        $removal = @($script:Own | Where-Object { $_ -match '- name: Remove ' })
        $script:FromRemoval = if ($removal.Count) { @($script:Steps | Select-Object -Skip ([array]::IndexOf($script:Steps, $removal[0]))) } else { @() }
        $script:Run = @($script:Own | Where-Object { $_ -match 'Test-ScheduledAcceptance\.ps1' })
    }

    It 'has the case <Case> named <Name> with the artifact <Artifact>' -ForEach @(
        @{ Case = 'complete'; Name = 'Engine acceptance'; Artifact = 'release-acceptance-engine' }
        @{ Case = 'without-powershell-7'; Name = 'Engine acceptance without PowerShell 7'; Artifact = 'release-acceptance-without-powershell-7' }
    ) {
        $script:Job | Should -Match "- case: $Case\n +name: $Name\n +artifact: $Artifact\n"
        $script:Job | Should -Match ([regex]::Escape('name: ${{ matrix.name }}'))
        $script:Job | Should -Match ([regex]::Escape('name: ${{ matrix.artifact }}'))
        $script:Job | Should -Match 'fail-fast: false'
    }

    It 'keeps every step of one case out of the other, the common steps apart' {
        $common = 'uses: actions/checkout', '- name: Check the inputs', '- name: Download the package', '- name: Extract as a download', '- name: Upload the engine results'
        foreach ($step in $script:Steps) {
            if ($common | Where-Object { $step.Contains($_) }) {
                $step | Should -Not -Match 'matrix\.case'
            } elseif ($step -notmatch $script:OwnCondition) {
                # A step that needs the removal of 7-Zip is skipped with it
                $step | Should -Match "matrix\.case == 'complete'|steps\.clean\.outcome == 'success'"
            }
        }
        @($script:Steps | Where-Object { $_ -match 'id: clean' })[0] | Should -Match "matrix\.case == 'complete'"
    }

    It 'calls the script with the switch and the package, with its own results' {
        $script:Run.Count | Should -Be 1
        $script:Run[0] | Should -Match ([regex]::Escape('.\Tools\Test-ScheduledAcceptance.ps1 -ExpectedComputerName $env:COMPUTERNAME -RootPath $env:PACKAGE_ROOT'))
        $script:Run[0] | Should -Match '-WindowsPowerShell\b'
        $script:Run[0] | Should -Match ([regex]::Escape('-ReportDirectory results\windows-powershell '))
    }

    It 'uses no pwsh from the removal of PowerShell 7 on' {
        $script:FromRemoval.Count | Should -BeGreaterThan 2
        foreach ($step in $script:FromRemoval) {
            $step | Should -Not -Match 'shell: pwsh|\bpwsh\s+-'
            if ($step -match '(?m)^        run:') { $step | Should -Match '(?m)^        shell: powershell$' }
        }
    }

    It 'guards every removal with the runner' {
        $removals = @($script:Own | Where-Object { $_ -match '- name: Remove ' })
        $removals.Count | Should -Be 2
        foreach ($step in $removals) {
            $step | Should -Match ([regex]::Escape('$env:GITHUB_ACTIONS -cne ''true'''))
            $step | Should -Match ([regex]::Escape('$env:RUNNER_ENVIRONMENT -cne ''github-hosted'''))
        }
    }

    It 'leaves the script the time for two runs and its report' {
        $script:Run[0] -match 'timeout-minutes: (\d+)' | Should -BeTrue
        $minutes = [int]$Matches[1]
        $parameter = $script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'RunTimeoutSeconds' }
        ($minutes * 60 - 2 * $parameter.DefaultValue.Value) | Should -BeGreaterOrEqual 300
    }
}

Describe 'Scheduled acceptance of a run that stays blocked' {
    BeforeAll {
        $names = 'Test-ChildProcess', 'Select-BlockedProcess', 'Get-ProcessTreeLine', 'Get-BlockedConnectionLine',
        'Get-InstallerEventLine', 'Copy-ChocolateyLog', 'Add-BlockedRunPart', 'Save-BlockedRun'
        $sources = foreach ($wanted in $names) {
            $definition = $script:Ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
                }, $true)
            if (-not $definition) { throw "Function not found: $wanted" }
            $definition.Extent.Text
        }
        # The constants as the script sets them
        $constants = 'LauncherName', 'InstallerProcessNames', 'InstallerEventMinutes', 'BlockedRunName', 'ChocolateyLogName'
        $sources += foreach ($wanted in $constants) {
            $assignment = @($script:Ast.EndBlock.Statements | Where-Object {
                    $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq "`$$wanted"
                })
            if ($assignment.Count -ne 1) { throw "Constant not found: $wanted" }
            $assignment[0].Extent.Text
        }
        . ([scriptblock]::Create($sources -join "`n"))

        function New-TestProcess {
            param([int]$Id, [int]$Parent, [int]$Minute, [string]$Name = 'pwsh.exe', [string]$CommandLine = $Name)
            [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; CreationDate = ([datetime]'2026-01-01 10:00:00').AddMinutes($Minute)
                Name = $Name; CommandLine = $CommandLine; KernelModeTime = 10000000; UserModeTime = 25000000 }
        }
        function Get-TestTree {
            param([object[]]$Process)
            @(Get-ProcessTreeLine -Process $Process -LauncherName $LauncherName -InstallerName $InstallerProcessNames)
        }
        $script:Launcher = New-TestProcess -Id 10 -Parent 4 -Minute 0 -CommandLine 'pwsh.exe -File "C:\s\Start-ScheduledRun.ps1"'
    }

    It 'indents every descendant of the launcher by its depth' {
        $lines = Get-TestTree -Process (New-TestProcess -Id 30 -Parent 20 -Minute 2 -Name 'msiexec.exe'),
            (New-TestProcess -Id 20 -Parent 10 -Minute 1 -Name 'choco.exe' -CommandLine "choco.exe install`r`npowershell-core"),
            $script:Launcher, (New-TestProcess -Id 99 -Parent 4 -Minute 0 -Name 'other.exe')

        $lines.Count | Should -Be 3
        $lines[0] | Should -Match '^pid=10 parent=4 started=2026-01-01 10:00:00 cpu=3\.5s .*Start-ScheduledRun\.ps1'
        $lines[1] | Should -Match '^  pid=20 parent=10 .*choco\.exe install  ?powershell-core$'
        $lines[2] | Should -Match '^    pid=30 parent=20 '
    }

    It 'keeps an installer whose parent is gone, and what it started' {
        $lines = Get-TestTree -Process $script:Launcher, (New-TestProcess -Id 41 -Parent 40 -Minute 3 -Name 'setup.exe'),
            (New-TestProcess -Id 40 -Parent 7777 -Minute 2 -Name 'msiexec.exe'), (New-TestProcess -Id 50 -Parent 7778 -Minute 4 -Name 'winget.exe')

        $lines[1] | Should -Be 'Installers outside the tree of the task:'
        $lines[2] | Should -Match '^pid=40 parent=7777 '
        $lines[3] | Should -Match '^  pid=41 parent=40 '
        $lines[4] | Should -Match '^pid=50 '
        $lines.Count | Should -Be 5
    }

    It 'says that no process of the task was found' {
        $lines = Get-TestTree -Process (New-TestProcess -Id 40 -Parent 7 -Minute 2 -Name 'msiexec.exe')
        $lines[0] | Should -Be "No process has $LauncherName in its command line."
        $lines[2] | Should -Match '^pid=40 '
    }

    It 'does not take a process older than its parent for its child: the pid was used again' {
        $lines = Get-TestTree -Process $script:Launcher, (New-TestProcess -Id 60 -Parent 10 -Minute -5 -Name 'old.exe')
        $lines.Count | Should -Be 1
    }

    It 'ends on parents that form a cycle' {
        $first = New-TestProcess -Id 10 -Parent 20 -Minute 0 -CommandLine 'pwsh.exe -File Start-ScheduledRun.ps1'
        $lines = Get-TestTree -Process $first, (New-TestProcess -Id 20 -Parent 10 -Minute 0), (New-TestProcess -Id 0 -Parent 0 -Minute 0)
        $lines.Count | Should -Be 2
    }

    Context 'the collector' {
        BeforeEach {
            $script:Reports = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Chocolatey = Join-Path $script:Reports 'choco'
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $script:Chocolatey 'logs')
            Set-Content -LiteralPath (Join-Path $script:Chocolatey 'logs\chocolatey.log') -Value 'waiting'
            Mock Get-CimInstance { $script:Launcher }
            Mock Get-NetTCPConnection {
                [pscustomobject]@{ OwningProcess = 10; State = 'SynSent'; RemoteAddress = '192.0.2.1'; RemotePort = 443 }
                [pscustomobject]@{ OwningProcess = 999; State = 'Established'; RemoteAddress = '192.0.2.2'; RemotePort = 80 }
            }
            Mock Get-WinEvent { [pscustomobject]@{ TimeCreated = [datetime]'2026-01-01 10:05:00'; Id = 1040; Message = "Beginning a transaction`r`nmore" } }
        }

        It 'keeps the tree, the connections, the events and the Chocolatey logs' {
            Save-BlockedRun -Directory $script:Reports -ChocolateyRoot $script:Chocolatey

            $text = Get-Content -LiteralPath (Join-Path $script:Reports 'blocked-run.txt') -Raw -Encoding UTF8
            $text | Should -Match 'pid=10 parent=4 '
            $text | Should -Match 'pid=10 SynSent 192\.0\.2\.1:443'
            $text | Should -Not -Match '192\.0\.2\.2'
            $text | Should -Match '2026-01-01 10:05:00 1040 Beginning a transaction'
            $text | Should -Not -Match '(?m)^more'
            Join-Path $script:Reports 'chocolatey-logs\chocolatey.log' | Should -Exist
        }

        It 'writes the error of the part <Command> in its place and the other parts' -ForEach @(
            @{ Command = 'Get-CimInstance'; Kept = '1040 Beginning' }
            @{ Command = 'Get-NetTCPConnection'; Kept = '1040 Beginning' }
            @{ Command = 'Get-WinEvent'; Kept = 'SynSent' }
        ) {
            Mock $Command { throw "broken $Command" }

            { Save-BlockedRun -Directory $script:Reports -ChocolateyRoot $script:Chocolatey } | Should -Not -Throw

            $text = Get-Content -LiteralPath (Join-Path $script:Reports 'blocked-run.txt') -Raw -Encoding UTF8
            $text | Should -Match "broken $Command"
            $text | Should -Match $Kept
            Join-Path $script:Reports 'chocolatey-logs\chocolatey.log' | Should -Exist
        }

        It 'says that Chocolatey has no log folder' {
            Save-BlockedRun -Directory $script:Reports -ChocolateyRoot (Join-Path $script:Reports 'nowhere')
            Get-Content -LiteralPath (Join-Path $script:Reports 'blocked-run.txt') -Raw -Encoding UTF8 | Should -Match 'Not collected: .*nowhere'
        }

        It 'does not stop the acceptance when the report cannot be written' {
            { Save-BlockedRun -Directory (Join-Path $script:Chocolatey 'logs\chocolatey.log') -ChocolateyRoot $script:Chocolatey -WarningAction SilentlyContinue } |
                Should -Not -Throw
        }

        It 'keeps the files of the first run when the second one blocks too' {
            Save-BlockedRun -Directory $script:Reports -ChocolateyRoot $script:Chocolatey
            Save-BlockedRun -Directory $script:Reports -ChocolateyRoot $script:Chocolatey -Suffix '-second'
            foreach ($name in 'blocked-run.txt', 'blocked-run-second.txt', 'chocolatey-logs', 'chocolatey-logs-second') {
                Join-Path $script:Reports $name | Should -Exist
            }
        }
    }

    It 'collects in the run that did not end, before the task is stopped or removed' {
        function Get-Command_ {
            param($Root, [string]$Name)
            $Root.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq $Name }, $true)
        }
        $run = $script:Ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-ScheduledRun' }, $true)
        $save = @(Get-Command_ $script:Ast 'Save-BlockedRun')
        $save.Count | Should -Be 1
        $save[0].Extent.StartOffset | Should -BeGreaterThan (@(Get-Command_ $run 'Wait-ScheduledRun')[0].Extent.StartOffset)
        $save[0].Extent.EndOffset | Should -BeLessThan $run.Extent.EndOffset
        $block = $save[0].Parent
        while ($block -and $block -isnot [System.Management.Automation.Language.IfStatementAst]) { $block = $block.Parent }
        $block.Clauses[0].Item1.Extent.Text | Should -Be '-not $run.Ended'
        $ends = @(@(Get-Command_ $script:Ast 'Stop-ScheduledTask') + @(Get-Command_ $script:Ast 'Remove-ScheduledDeployment'))
        $ends.Count | Should -Be 2
        $calls = @(Get-Command_ $script:Ast 'Invoke-ScheduledRun')
        foreach ($call in $calls) {
            foreach ($end in $ends) { $call.Extent.StartOffset | Should -BeLessThan $end.Extent.StartOffset }
        }
        $calls[1].Extent.Text | Should -Match '-Suffix \$SecondRunSuffix'
    }
}
