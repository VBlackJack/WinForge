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

# A schedule of a PC without PowerShell 7, from the task to the PowerShell 7 child and back.
# No task is registered: the scheduler is mocked, and the test starts what the task would start.
BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:Root 'Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Core\Localization.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:Root 'Modules\ScheduledDeployment.psm1') -Force -ErrorAction Stop

    $tokens = $errors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $script:Root 'Deploy-Win11Environment.ps1'), [ref]$tokens, [ref]$errors)

    # The real text of the functions and of the statements the restart is made of
    function Get-DeployFunctionText {
        param([string[]]$Name)
        $found = @($script:Ast.FindAll({ param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Name -contains $node.Name }, $true))
        $found.Count | Should -Be $Name.Count
        $found | ForEach-Object { $_.Extent.Text }
    }
    function Get-DeployAssignmentText {
        param([string]$Variable)
        $found = @($script:Ast.FindAll({ param($node)
                    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq $Variable }, $true))
        $found.Count | Should -Be 1
        $found[0].Extent.Text
    }

    # An engine reduced to its restart: the parent restarts, the child runs the statements given
    function Set-EngineStub {
        param([string[]]$ChildStatement)
        $engine = @(
            '[CmdletBinding()]'
            'param([string]$ProfileName, [switch]$Parallel, [switch]$TestMode, [switch]$SkipPrerequisites)'
            '$formerModulePath = $env:PSModulePath'
            Get-DeployAssignmentText '$script:InvokedViaCallOperator'
            Get-DeployAssignmentText '$script:ChildExecutionPolicy'
            Get-DeployAssignmentText '$script:RestartMarkerVariable'
            Get-DeployAssignmentText '$script:MinimumParallelMajorVersion'
            Get-DeployFunctionText 'Stop-Deployment', 'Get-ResultValue', 'Get-PowerShell7RestartPath', 'Get-PowerShell7RestartArgument', 'Invoke-PowerShell7Restart'
            'if (-not $SkipPrerequisites) {'
            "    `$prerequisites = @{ PowerShell7 = @{ ExecutablePath = '$($script:ChildProgram)' } }"
            '    $restartPath = Get-PowerShell7RestartPath -PrerequisiteResult $prerequisites -HostMajorVersion $PSVersionTable.PSVersion.Major -AlreadyRestarted $false'
            '    if (-not $restartPath) { exit 90 }'
            '    ' + (Get-DeployAssignmentText '$restartArguments')
            '    $childExitCode = Invoke-PowerShell7Restart -Path $restartPath -ArgumentList $restartArguments'
            '    return (Stop-Deployment -ExitCode $childExitCode)'
            '}'
            $ChildStatement
        )
        Set-Content -LiteralPath (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1') -Value $engine -Encoding UTF8
    }

    # The program and the switches the task was registered with, without a window as a task has none
    function Get-TaskStartInfo {
        $start = [Diagnostics.ProcessStartInfo]::new($script:Registered.Execute, $script:Registered.Arguments)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        # The task has neither: the session of this test must not lend them to the run
        $start.EnvironmentVariables.Remove('PSModulePath')
        $start.EnvironmentVariables.Remove('WINFORGE_PS7_RESTARTED')
        return $start
    }

    $seven = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PowerShell\7\pwsh.exe'
    $script:ChildProgram = if (Test-Path -LiteralPath $seven -PathType Leaf) { $seven }
    else { Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe' }
}

Describe 'A schedule without PowerShell 7' {
    BeforeEach {
        $case = [guid]::NewGuid().ToString('N')
        $script:SourceRoot = Join-Path $TestDrive "source $case"
        $script:SnapshotRoot = Join-Path $TestDrive "data $case\ScheduledProfiles"
        $script:Report = Join-Path $TestDrive "report $case.txt"
        foreach ($folder in 'Config', 'Profiles') { $null = New-Item -ItemType Directory -Force (Join-Path $script:SourceRoot $folder) }
        '{"Version":"1234"}' | Set-Content (Join-Path $script:SourceRoot 'Config\version.json')
        '{"Name":"Base","Applications":[]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Base.json')

        InModuleScope ScheduledDeployment -Parameters @{ Source = $script:SourceRoot; Snapshot = $script:SnapshotRoot; Registry = (Join-Path $TestDrive 'registry.json') } {
            param($Source, $Snapshot, $Registry)
            $script:RepositoryRoot = $Source
            $script:ProfileSnapshotRoot = $Snapshot
            $script:ScheduledDeploymentsPath = $Registry
        }
        Mock Test-ScheduledTasksAvailable { $true } -ModuleName ScheduledDeployment
        Mock Test-AdministratorPrivileges { $true } -ModuleName ScheduledDeployment
        Mock Protect-ScheduledProfileDirectory {} -ModuleName ScheduledDeployment
        Mock Set-ScheduledItemOwner {} -ModuleName ScheduledDeployment
        Mock Assert-ScheduledTreeTrusted {} -ModuleName ScheduledDeployment
        Mock Register-ScheduledTask { $script:Registered = $Action } -ModuleName ScheduledDeployment
        Mock Write-Status {} -ModuleName ScheduledDeployment
        Mock Test-Path { $false } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*\PowerShell\7\pwsh.exe' }
    }

    It 'passes the exit code <Code> of the PowerShell 7 child back to the task' -ForEach @(
        @{ Code = 1 }
        @{ Code = 0 }
    ) {
        # The child reports where it runs, and ends
        Set-EngineStub -ChildStatement @(
            "Set-Content -LiteralPath '$($script:Report)' -Encoding UTF8 -Value (@(`$env:TEMP) + [Environment]::GetCommandLineArgs())"
            "return (Stop-Deployment -ExitCode $Code)"
        )

        $deployment = New-ScheduledDeployment -ProfileName Base -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime (Get-Date).AddHours(1)

        $windowsPowerShell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $script:Registered.Execute | Should -BeExactly $windowsPowerShell
        $start = Get-TaskStartInfo
        $start.RedirectStandardOutput = $true
        $process = [Diagnostics.Process]::Start($start)
        $output = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()

        $process.ExitCode | Should -Be $Code -Because $output
        $child = @(Get-Content -LiteralPath $script:Report -Encoding UTF8)
        $directory = Join-Path $script:SnapshotRoot $deployment.Id
        $child[0] | Should -BeLike "$directory\Temp-*"
        $child[0] | Should -Not -Exist
        $child | Should -Contain '-NonInteractive'
        @(Get-ChildItem $directory -Filter 'Temp-*').Count | Should -Be 0
    }

    It 'ends the task while a program the child left behind still runs' {
        # Long enough that a loaded PC cannot end the sleeper before the task ends
        $seconds = 90
        $pidFile = Join-Path $TestDrive 'left behind.txt'
        # Without the shell, the sleeper inherits the handles of the child
        Set-EngineStub -ChildStatement @(
            "`$info = [System.Diagnostics.ProcessStartInfo]::new('$($script:ChildProgram)', '-NoProfile -Command Start-Sleep -Seconds $seconds')"
            '$info.UseShellExecute = $false'
            '$sleeper = [System.Diagnostics.Process]::Start($info)'
            "Set-Content -LiteralPath '$pidFile' -Value `$sleeper.Id"
            'return (Stop-Deployment -ExitCode 3)'
        )
        $null = New-ScheduledDeployment -ProfileName Base -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime (Get-Date).AddHours(1)

        $process = $null
        try {
            # Nothing is redirected: reading a stream to its end would wait for the sleeper here
            $process = [Diagnostics.Process]::Start((Get-TaskStartInfo))
            $process.WaitForExit(2000 * $seconds) | Should -BeTrue
            $sleeper = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile)) -ErrorAction SilentlyContinue

            $process.ExitCode | Should -Be 3
            $sleeper | Should -Not -BeNullOrEmpty -Because 'the task must not wait for it'
        } finally {
            if ($process -and -not $process.HasExited) { $process.Kill() }
            if (Test-Path -LiteralPath $pidFile) {
                Get-Process -Id ([int](Get-Content -LiteralPath $pidFile)) -ErrorAction SilentlyContinue |
                    Where-Object Path -eq $script:ChildProgram | Stop-Process -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'The PowerShell of a task' {
    It 'takes Program Files from the machine, not from the folder of this process' {
        # A 32-bit process gets Program Files (x86) from .NET
        $script:ProgramFiles = Join-Path $TestDrive "programs $([guid]::NewGuid().ToString('N'))"
        $seven = Join-Path $script:ProgramFiles 'PowerShell\7\pwsh.exe'
        $null = New-Item -ItemType Directory -Force (Split-Path $seven -Parent)
        'x' | Set-Content -LiteralPath $seven
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName ScheduledDeployment

        InModuleScope ScheduledDeployment { Get-ScheduledPowerShellPath } | Should -BeExactly $seven
    }
}
