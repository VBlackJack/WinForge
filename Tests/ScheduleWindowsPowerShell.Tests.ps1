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
        # An engine reduced to its restart: the parent restarts, the child reports and ends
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
            "Set-Content -LiteralPath '$($script:Report)' -Encoding UTF8 -Value (@(`$env:TEMP) + [Environment]::GetCommandLineArgs())"
            "return (Stop-Deployment -ExitCode $Code)"
        )
        Set-Content -LiteralPath (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1') -Value $engine -Encoding UTF8

        $deployment = New-ScheduledDeployment -ProfileName Base -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime (Get-Date).AddHours(1)

        $windowsPowerShell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $script:Registered.Execute | Should -BeExactly $windowsPowerShell
        $start = [Diagnostics.ProcessStartInfo]::new($script:Registered.Execute, $script:Registered.Arguments)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        # The task has neither: the session of this test must not lend them to the run
        $start.EnvironmentVariables.Remove('PSModulePath')
        $start.EnvironmentVariables.Remove('WINFORGE_PS7_RESTARTED')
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
