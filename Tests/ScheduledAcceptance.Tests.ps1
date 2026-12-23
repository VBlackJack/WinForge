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
