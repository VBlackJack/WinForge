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
    $script:ScriptPath = Join-Path $script:RepoRoot 'Tools\Test-ScheduleUpdateAcceptance.ps1'
    $tokens = $null
    $errors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$errors)
    if (@($errors).Count) { throw "The script does not parse: $($errors[0].Message)" }

    $names = 'Get-PreviousReleaseDriverCode', 'New-PreviousReleaseRequest', 'Assert-SameDay', 'Assert-ScheduleListed',
    'Assert-FutureStart', 'Get-UnsafeAccessLine', 'Get-EngineDifferenceLine', 'Assert-NoLine', 'Assert-TaskSet',
    'Assert-UpdateRefused', 'Get-ExpectedRefusal', 'Assert-NotStarted', 'Invoke-PreviousRelease'
    $sources = foreach ($wanted in $names) {
        $definition = $script:Ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
            }, $true)
        if (-not $definition) { throw "Function not found: $wanted" }
        $definition.Extent.Text
    }
    . ([scriptblock]::Create($sources -join "`n"))

    function Get-ScriptCommand {
        param([Parameter(Mandatory)][string]$Name)
        @($script:Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq $Name }, $true))
    }
}

Describe 'Schedule update acceptance guard' {
    It 'refuses to run here under another computer name, and writes nothing' {
        $reports = Join-Path $TestDrive 'refused'
        # -WhatIf too: a broken guard would still stop before the first change
        { & $script:ScriptPath -ExpectedComputerName "not-$env:COMPUTERNAME" -PreviousRootPath $script:RepoRoot -RootPath $script:RepoRoot `
                -ReportDirectory $reports -WhatIf } | Should -Throw '*disposable VMware guest or GitHub-hosted runner*'
        $reports | Should -Not -Exist
    }

    It 'stops before anything but the reading of the shared functions when the host is refused' {
        $statements = @($script:Ast.EndBlock.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] })
        $guard = @($statements | Where-Object { $_.Extent.Text -match '^if \(-not \(Test-ScheduledAcceptanceHost' })
        $guard.Count | Should -Be 1
        $guard[0].Extent.Text | Should -Match 'throw '
        $before = @($statements | Where-Object { $_.Extent.StartOffset -lt $guard[0].Extent.StartOffset })
        @($before | Where-Object {
                $_ -isnot [System.Management.Automation.Language.AssignmentStatementAst] -and
                $_.Extent.Text -notmatch '^Set-StrictMode ' -and $_.Extent.Text -notmatch '^\. \(\[scriptblock\]::Create\(\$sharedSource'
            }).Count | Should -Be 0
    }

    It 'takes its guard, report and waits from the scheduled acceptance, where each one is' {
        $shared = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'Tools\Test-ScheduledAcceptance.ps1'), [ref]$null, [ref]$null)
        $assignment = @($script:Ast.EndBlock.Statements | Where-Object { $_.Extent.Text -like '$SharedFunctions =*' })
        $names = @($assignment[0].Right.FindAll({ param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object Value)
        $names | Should -Contain 'Test-ScheduledAcceptanceHost'
        foreach ($name in $names) {
            $shared.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true) |
                Should -Not -BeNullOrEmpty -Because $name
        }
    }

    It 'watches the updated tasks past the 10 minutes after which a missed task starts' {
        $parameter = $script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'NoRunWaitSeconds' }
        $parameter.DefaultValue.Value | Should -BeGreaterThan 600
    }

    It 'takes an application that the catalog installs for all users where the script looks' {
        $catalog = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Apps\Database\applications.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Applications
        $values = @{}
        foreach ($name in 'ApplicationId', 'ApplicationName', 'ApplicationFile') {
            $assignment = @($script:Ast.EndBlock.Statements | Where-Object { $_.Extent.Text -like "`$$name =*" })
            $values[$name] = $assignment[0].Right.Expression.Value
        }
        $entry = $catalog.($values.ApplicationId)
        $entry.Name | Should -Be $values.ApplicationName
        $entry.Sources.Chocolatey | Should -Not -BeNullOrEmpty
        $entry.Detection.Path | Should -Be "%ProgramFiles%\$($values.ApplicationFile)"
    }
}

Describe 'Schedule update acceptance previous release' {
    It 'asks for a daily schedule and two disabled ones, one weekly on two days, all at the past time' {
        $today = [datetime]'2026-01-05 12:00:00'
        $request = New-PreviousReleaseRequest -Root 'C:\p' -ProfileName 'n' -ProfileDirectories 'C:\u' -Start $today.AddMinutes(-15) -DayOffset 2, 4 -Today $today -TimeFormat 'yyyyMMddHHmmss'
        @($request.Schedules).Count | Should -Be 3
        @($request.Schedules | ForEach-Object { $_.Time } | Sort-Object -Unique) | Should -Be '20260105114500'
        @($request.Schedules | Where-Object { $_.Disabled } | ForEach-Object { $_.Key }) | Should -Be 'Weekly', 'Spare'
        $request.Schedules[1].Days | Should -Be 'Wednesday', 'Friday'
    }

    It 'has a driver that parses and says when no schedule can be made by command line' {
        $errors = $null
        $code = Get-PreviousReleaseDriverCode
        $null = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$errors)
        @($errors).Count | Should -Be 0
        $code | Should -Match 'cannot make a schedule by command line'
    }

    It 'runs the real driver, which reads the request back from JSON and makes the schedules' {
        # A module that only answers: no task is made
        $root = Join-Path $TestDrive 'previous'
        $work = Join-Path $TestDrive 'work'
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $root 'Modules'), $work
        Set-Content -LiteralPath (Join-Path $root 'Modules\ScheduledDeployment.psm1') -Encoding utf8 -Value @'
function New-ScheduledDeployment {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$ProfileName, [string[]]$ProfileDirectories, [datetime]$ScheduledTime, [string]$TriggerType, [string[]]$DaysOfWeek)
    $id = "$TriggerType$([guid]::NewGuid().ToString('N'))"
    [pscustomobject]@{ Id = $id; TaskName = $id; EngineVersion = $ScheduledTime.ToString('yyyy-MM-dd HH:mm'); EnginePath = $ProfileName }
}
function Disable-ScheduledDeployment { param([string]$Id) }
'@
        $today = [datetime]'2026-01-05 12:00:00'
        $assignment = @($script:Ast.EndBlock.Statements | Where-Object { $_.Extent.Text -like '$RequestTimeFormat =*' })
        $request = New-PreviousReleaseRequest -Root $root -ProfileName 'n' -ProfileDirectories 'C:\u' -Start $today.AddMinutes(-15) -DayOffset 2, 4 -Today $today `
            -TimeFormat $assignment[0].Right.Expression.Value

        $answer = Invoke-PreviousRelease -Request $request -Directory $work -TimeoutSeconds 120

        $answer.Error | Should -BeNullOrEmpty
        @($answer.Schedules).Count | Should -Be 3
        @($answer.Schedules | ForEach-Object { $_.EngineVersion } | Sort-Object -Unique) | Should -Be '2026-01-05 11:45'
        @($answer.Schedules)[1].Days | Should -Be 'Wednesday', 'Friday'
    }

    It 'bounds the wait for that release' {
        $function = $script:Ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PreviousRelease' }, $true)
        $function.Extent.Text | Should -Match 'WaitForExit\(\$TimeoutSeconds \* 1000\)'
    }

    It 'makes the schedules by the previous release and updates them by the one under test' {
        (Get-ScriptCommand 'Update-ScheduledDeployment').Count | Should -BeGreaterThan 0
        (Get-ScriptCommand 'New-ScheduledDeployment').Count | Should -Be 0
    }
}

Describe 'Schedule update acceptance judgements' {
    BeforeAll {
        function New-Listed {
            param([bool]$Outdated = $true, [string]$Type = 'Weekly', [string[]]$Days = @('Friday', 'Monday'))
            [pscustomobject]@{ EngineOutdated = $Outdated; NeedsRecreation = $false; RecreationReason = ''; TriggerType = $Type
                ScheduledTime = [datetime]'2026-01-02 11:45:00'; Options = @{ DaysOfWeek = $Days } }
        }
        $script:Start = [datetime]'2026-01-01 11:45:00'
    }

    It 'accepts an outdated schedule with its type, days and time of day' {
        Assert-ScheduleListed -Deployment (New-Listed) -TriggerType 'Weekly' -Start $script:Start -Day 'Monday', 'Friday' |
            Should -Be 'outdated, Weekly at 11:45, days: Friday, Monday'
    }

    It 'refuses <Label>' -ForEach @(
        @{ Label = 'no schedule'; Arguments = $null }
        @{ Label = 'a schedule not outdated'; Arguments = @{ Outdated = $false } }
        @{ Label = 'another type'; Arguments = @{ Type = 'Daily' } }
        @{ Label = 'other days'; Arguments = @{ Days = @('Monday') } }
    ) {
        $deployment = if ($null -ne $Arguments) { New-Listed @Arguments }
        { Assert-ScheduleListed -Deployment $deployment -TriggerType 'Weekly' -Start $script:Start -Day 'Monday', 'Friday' } | Should -Throw
    }

    It 'wants a start in the future at the same time of day' {
        $now = [datetime]'2026-01-01 12:00:00'
        Assert-FutureStart -StartBoundary '2026-01-02T11:45:00' -Original $script:Start -Now $now | Should -Match '2026-01-02'
        { Assert-FutureStart -StartBoundary '2026-01-01T11:45:00' -Original $script:Start -Now $now } | Should -Throw '*past*'
        { Assert-FutureStart -StartBoundary '2026-01-02T12:45:00' -Original $script:Start -Now $now } | Should -Throw '*expected 11:45*'
        { Assert-FutureStart -StartBoundary '' -Original $script:Start -Now $now } | Should -Throw
    }

    It 'finds <Count> problem in the access list <Sddl>' -ForEach @(
        @{ Sddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'; Count = 0 }
        @{ Sddl = 'O:BAD:(A;;FA;;;SY)(A;;0x1200a9;;;BU)'; Count = 0 }
        @{ Sddl = 'O:BAD:(A;;FA;;;SY)(A;;0x1301bf;;;BU)'; Count = 1 }
        @{ Sddl = 'O:BAD:(A;OICIIO;GA;;;CO)'; Count = 1 }
        @{ Sddl = 'O:BUD:(A;;FA;;;SY)'; Count = 1 }
    ) {
        $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($Sddl)
        $mask = $script:Ast.EndBlock.Statements | Where-Object { $_.Extent.Text -like '$WriteRightsMask =*' }
        @(Get-UnsafeAccessLine -Descriptor $descriptor -Path 'p' -TrustedSid 'S-1-5-18', 'S-1-5-32-544' `
                -WriteMask $mask.Right.Expression.Value).Count | Should -Be $Count
    }

    It 'names what the engine copy lacks, changes or adds' {
        $source = Join-Path $TestDrive 'source'
        $engine = Join-Path $TestDrive 'engine'
        foreach ($root in $source, $engine) {
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $root 'Core'), (Join-Path $root 'Config')
            Set-Content -LiteralPath (Join-Path $root 'Run.ps1') -Value 'run'
            Set-Content -LiteralPath (Join-Path $root 'Core\a.psm1') -Value 'a'
        }
        Set-Content -LiteralPath (Join-Path $source 'Config\saved.json') -Value 'of the source'
        $arguments = @{ Source = $source; Engine = $engine; Folder = 'Core', 'Config'; Launcher = 'Run.ps1'; Ignored = 'Config\saved.json' }
        @(Get-EngineDifferenceLine @arguments).Count | Should -Be 0

        Set-Content -LiteralPath (Join-Path $source 'Core\b.psm1') -Value 'b'
        Set-Content -LiteralPath (Join-Path $engine 'Core\a.psm1') -Value 'other'
        Set-Content -LiteralPath (Join-Path $engine 'Core\c.psm1') -Value 'c'
        @(Get-EngineDifferenceLine @arguments | Sort-Object) | Should -Be 'added: Core\c.psm1', 'differs: Core\a.psm1', 'missing: Core\b.psm1'
    }

    It 'passes only an empty list of problems' {
        Assert-NoLine -Line @() -Then 'fine' | Should -Be 'fine'
        { Assert-NoLine -Line 'broken' -Then 'fine' } | Should -Throw '*broken*'
    }

    It 'compares the tasks of the folder whatever their order' {
        Assert-TaskSet -Actual 'b', 'a' -Expected 'a', 'b' | Should -Match 'a, b'
        { Assert-TaskSet -Actual 'a', 'b', 'c' -Expected 'a', 'b' } | Should -Throw '*c*'
    }

    It 'wants a refusal for the expected reason that changes nothing' {
        $script:Held = 'one'
        Assert-UpdateRefused -Update { throw 'no' } -State { $script:Held } -Expected 'no' | Should -Match 'refused, nothing changed: no'
        { Assert-UpdateRefused -Update { } -State { $script:Held } -Expected 'no' } | Should -Throw '*accepted*'
        { Assert-UpdateRefused -Update { $script:Held = 'two'; throw 'no' } -State { $script:Held } -Expected 'no' } | Should -Throw '*something changed*'
        { Assert-UpdateRefused -Update { throw 'other' } -State { 'x' } -Expected 'no' } | Should -Throw '*another reason*'
        { Assert-UpdateRefused -Update { Get-NoSuchCommandHere } -State { 'x' } -Expected 'no' } | Should -Throw '*another reason*'
    }

    It 'expects the message of the package for the reason <_>' -ForEach 'changed', 'unprotected', 'upToDate' {
        $locale = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\Locales\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $message = Get-ExpectedRefusal -Locale $locale -Key $_ -Id 'abcd1234'
        $message | Should -Match 'abcd1234'
        $message | Should -Not -Match '\{'
    }

    It 'names an expected reason for every refusal it asks for' {
        $calls = Get-ScriptCommand 'Assert-UpdateRefused'
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) { $call.Extent.Text | Should -Match '-Expected \(Get-ExpectedRefusal ' }
    }

    It 'takes a task for started unless it has never run' {
        Assert-NotStarted -State 'Ready' -LastTaskResult 267011 -NeverRun 267011 | Should -Match 'never run'
        { Assert-NotStarted -State 'Ready' -LastTaskResult 0 -NeverRun 267011 } | Should -Throw
        { Assert-NotStarted -State 'Running' -LastTaskResult 267011 -NeverRun 267011 } | Should -Throw
    }
}

Describe 'Schedule update acceptance of two updates in sequence' {
    BeforeAll {
        $sources = foreach ($wanted in 'Invoke-ScheduleUpdate', 'Test-UpdatedSchedule', 'Assert-TaskSet') {
            $script:Ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
                }, $true).Extent.Text
        }
        . ([scriptblock]::Create($sources -join "`n"))

        # Stubs: a folder of task names, and an update that replaces one of them
        function Get-FolderTaskName { $script:Names }
        function Get-KeptProfileHash { param([string]$Id) "hash of $Id" }
        function Update-ScheduledDeployment {
            param([string]$Id)
            $script:Names = @($script:Names | Where-Object { $_ -ne "task-$Id" }) + "task-new-$Id"
            [pscustomobject]@{ Id = "new-$Id"; TaskName = "task-new-$Id" }
        }
        function Get-ScheduledTask { }
        # Only the check of the task names: the others need a real task
        function Invoke-ScheduledCheck {
            param($Report, [string]$Name, [scriptblock]$Test)
            if ($Name -like '*with a new id') { & $Test }
        }
    }

    It 'judges each update by the tasks there were right after it' {
        $script:Names = @('task-daily', 'task-weekly', 'task-spare')
        $script:report = $null
        $script:taskFolder = '\f\'
        $daily = Invoke-ScheduleUpdate -Old ([pscustomobject]@{ Id = 'daily'; TaskName = 'task-daily' })
        $weekly = Invoke-ScheduleUpdate -Old ([pscustomobject]@{ Id = 'weekly'; TaskName = 'task-weekly' })

        foreach ($update in $daily, $weekly) {
            Test-UpdatedSchedule -Update $update -Label 'The' -Start (Get-Date) -State 'Ready' |
                Should -Match "task-new-$($update.Old.Id)"
        }
    }
}

Describe 'Schedule update acceptance workflow' {
    BeforeAll {
        $workflow = (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.github\workflows\release-acceptance.yml') -Raw -Encoding UTF8) -replace "`r", ''
        $script:Engine = [regex]::Match($workflow, '(?s)\n  engine:\n.*?(?=\n  application:\n)').Value
        $script:Fetch = [regex]::Match($script:Engine, '(?s)- name: Fetch the previous release for the schedule update\n.*?(?=\n      - name: )').Value
        $script:Step = [regex]::Match($script:Engine, '(?s)- name: Update a schedule of the previous release\n.*?(?=\n      (- name: |# ))').Value
    }

    It 'runs after the scheduled proof and before the removal of PowerShell 7' {
        $proof = $script:Engine.IndexOf("- name: Deploy on schedule as SYSTEM`n")
        $fetch = $script:Engine.IndexOf('- name: Fetch the previous release for the schedule update')
        $own = $script:Engine.IndexOf('- name: Update a schedule of the previous release')
        $proof | Should -BeGreaterThan 0
        $fetch | Should -BeGreaterThan $proof
        $own | Should -BeGreaterThan $fetch
        $script:Engine.IndexOf('- name: Remove the preinstalled 7-Zip and PowerShell 7') | Should -BeGreaterThan $own
    }

    It 'checks the previous release as the application job does' {
        foreach ($check in 'gh release view', 'Checksum mismatch', 'The digest GitHub gives', 'is the version under test') {
            $script:Fetch | Should -Match ([regex]::Escape($check))
        }
    }

    It 'runs in the complete case only, with its own limit and results' {
        $script:Step | Should -Match ([regex]::Escape('matrix.case == ''complete'''))
        $script:Step | Should -Match ([regex]::Escape('.\Tools\Test-ScheduleUpdateAcceptance.ps1 -ExpectedComputerName $env:COMPUTERNAME -PreviousRootPath $env:PREVIOUS_ROOT'))
        $script:Step | Should -Match ([regex]::Escape('-ReportDirectory results\schedule-update '))
        $script:Step | Should -Not -Match 'continue-on-error'
        $script:Step -match 'timeout-minutes: (\d+)' | Should -BeTrue
        $minutes = [int]$Matches[1]
        $waits = 'NoRunWaitSeconds', 'RunTimeoutSeconds' | ForEach-Object {
            $wanted = $_
            ($script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $wanted }).DefaultValue.Value
        }
        ($minutes * 60 - $waits[0] - $waits[1]) | Should -BeGreaterOrEqual 600
    }
}
