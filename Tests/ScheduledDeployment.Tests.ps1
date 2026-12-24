<#
.SYNOPSIS
    Pester tests for ScheduledDeployment module

.DESCRIPTION
    Comprehensive unit tests for WinForge ScheduledDeployment v3.5.0
    Tests scheduled deployment creation, listing, and management

.NOTES
    Author: Julien Bombled
    Version: 3.5.0
    Requires: Pester v5+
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

$script:IsAdmin = $false
try {
    $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {
    $script:IsAdmin = $false
}

BeforeAll {
    # Import modules under test
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\Modules'
    $script:ScheduledDeploymentPath = Join-Path $script:ModuleRoot 'ScheduledDeployment.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Core first (provides Write-Status)
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    # Import Localization (provides Get-LocalizedString / t alias)
    $script:LocalizationPath = Join-Path $PSScriptRoot '..\Core\Localization.psm1'
    if (Test-Path $script:LocalizationPath) {
        Import-Module $script:LocalizationPath -Force -ErrorAction Stop
    }

    if (Get-Command -Name Initialize-Localization -ErrorAction SilentlyContinue) {
        Initialize-Localization -Locale 'en'
    }

    # Import ScheduledDeployment
    Import-Module $script:ScheduledDeploymentPath -Force -ErrorAction Stop

    # Check if we have admin rights for integration tests (already set, refresh in case context changed)
    try {
        $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        $script:IsAdmin = $false
    }
}

Describe 'ScheduledDeployment Module' {
    BeforeEach {
        # Hermeticity: redirect persistence to a temp file so the suite never mutates the
        # tracked Config\scheduled-deployments.json. Re-applied before every test because a
        # -Force re-import re-runs the module body and resets the module-scope path.
        InModuleScope ScheduledDeployment -Parameters @{ TempPath = (Join-Path $TestDrive 'scheduled-deployments.json') } {
            param($TempPath)
            $script:ScheduledDeploymentsPath = $TempPath
        }
    }

    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:ScheduledDeploymentPath -Force } | Should -Not -Throw
        }

        It 'Should export New-ScheduledDeployment function' {
            Get-Command New-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-ScheduledDeployment function' {
            Get-Command Get-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Remove-ScheduledDeployment function' {
            Get-Command Remove-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Enable-ScheduledDeployment function' {
            Get-Command Enable-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Disable-ScheduledDeployment function' {
            Get-Command Disable-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Start-ScheduledDeployment function' {
            Get-Command Start-ScheduledDeployment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Get-ScheduledDeploymentSummary function' {
            Get-Command Get-ScheduledDeploymentSummary -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Test-ScheduledTasksAvailable function' {
            Get-Command Test-ScheduledTasksAvailable -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Test-ScheduledTasksAvailable' {
        It 'Should return boolean' {
            $result = Test-ScheduledTasksAvailable
            $result | Should -BeOfType [bool]
        }

        It 'Should return true on Windows with ScheduledTasks module' {
            # On Windows, this should typically be true
            if ($IsWindows -or $env:OS -eq 'Windows_NT') {
                Test-ScheduledTasksAvailable | Should -BeTrue
            }
        }
    }

    Context 'New-ScheduledDeployment Parameter Validation' {
        It 'Should require ProfileName parameter' {
            { New-ScheduledDeployment -ScheduledTime (Get-Date).AddHours(1) } | Should -Throw
        }

        It 'Should require ScheduledTime parameter' {
            { New-ScheduledDeployment -ProfileName 'Base' } | Should -Throw
        }

        It 'Should accept valid TriggerType values' {
            # Validate that the parameter set validation works for each valid type
            $validTypes = @('OneTime', 'Daily', 'Weekly', 'AtStartup', 'AtLogon')
            foreach ($type in $validTypes) {
                # We only test parameter binding here - actual execution will fail due to admin check or profile validation
                $cmd = Get-Command New-ScheduledDeployment
                $paramSet = $cmd.Parameters['TriggerType']
                $paramSet.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } |
                    ForEach-Object { $_.ValidValues } | Should -Contain $type -Because "TriggerType should accept '$type'"
            }
        }

        It 'Should reject invalid TriggerType' {
            {
                New-ScheduledDeployment -ProfileName 'Base' -ScheduledTime (Get-Date).AddHours(1) -TriggerType 'InvalidType'
            } | Should -Throw
        }
    }

    Context 'Get-ScheduledDeployment' {
        It 'Should return array or empty without errors' {
            { Get-ScheduledDeployment } | Should -Not -Throw
        }

        It 'Should accept Id parameter' {
            { Get-ScheduledDeployment -Id 'test123' } | Should -Not -Throw
        }

        It 'Should accept ProfileName parameter' {
            { Get-ScheduledDeployment -ProfileName 'Base' } | Should -Not -Throw
        }

        It 'Should accept IncludeCompleted switch' {
            { Get-ScheduledDeployment -IncludeCompleted } | Should -Not -Throw
        }
    }

    Context 'Get-ScheduledDeploymentSummary' {
        It 'Should return hashtable with expected keys' {
            $summary = Get-ScheduledDeploymentSummary

            $summary | Should -BeOfType [hashtable]
            $summary.Keys | Should -Contain 'Total'
            $summary.Keys | Should -Contain 'Pending'
            $summary.Keys | Should -Contain 'Running'
            $summary.Keys | Should -Contain 'Completed'
            $summary.Keys | Should -Contain 'Failed'
            $summary.Keys | Should -Contain 'Cancelled'
        }

        It 'Should return non-negative counts' {
            $summary = Get-ScheduledDeploymentSummary

            $summary.Total | Should -BeGreaterOrEqual 0
            $summary.Pending | Should -BeGreaterOrEqual 0
            $summary.Running | Should -BeGreaterOrEqual 0
        }
    }
}

Describe 'ScheduledDeployment Integration Tests' -Skip:(-not $script:IsAdmin) {
    # These tests require administrator privileges and actually create/remove tasks

    BeforeAll {
        $script:TestProfilesDir = Join-Path $PSScriptRoot '..\Profiles'
        $script:TestDeploymentId = $null
    }

    BeforeEach {
        # Same hermeticity guard as the unit Describe: keep persistence off the tracked file.
        InModuleScope ScheduledDeployment -Parameters @{ TempPath = (Join-Path $TestDrive 'scheduled-deployments.json') } {
            param($TempPath)
            $script:ScheduledDeploymentsPath = $TempPath
        }
        # Keep engine copies and profile snapshots out of the real ProgramData
        InModuleScope ScheduledDeployment -Parameters @{ SnapshotPath = (Join-Path $TestDrive 'data\ScheduledProfiles') } {
            param($SnapshotPath)
            $script:ProfileSnapshotRoot = $SnapshotPath
        }
    }

    AfterAll {
        # Cleanup any test tasks
        if ($script:TestDeploymentId) {
            Remove-ScheduledDeployment -Id $script:TestDeploymentId -Force -ErrorAction SilentlyContinue
        }
    }

    Context 'Create and Manage Scheduled Deployment' {
        It 'Should create a one-time scheduled deployment' {
            $scheduledTime = (Get-Date).AddHours(24)

            $deployment = New-ScheduledDeployment `
                -ProfileName 'Base' `
                -ScheduledTime $scheduledTime `
                -TriggerType 'OneTime' `
                -TestMode

            $deployment | Should -Not -BeNullOrEmpty
            $deployment.Id | Should -Not -BeNullOrEmpty
            $deployment.ProfileName | Should -Be 'Base'
            $deployment.TriggerType | Should -Be 'OneTime'
            $deployment.Status | Should -Be 'Pending'

            $script:TestDeploymentId = $deployment.Id
        }

        It 'Should list the created deployment' {
            $deployments = Get-ScheduledDeployment -Id $script:TestDeploymentId

            $deployments | Should -Not -BeNullOrEmpty
            $deployments.Id | Should -Be $script:TestDeploymentId
        }

        It 'Should disable the deployment' {
            { Disable-ScheduledDeployment -Id $script:TestDeploymentId } | Should -Not -Throw

            $deployment = Get-ScheduledDeployment -Id $script:TestDeploymentId
            $deployment.Status | Should -Be 'Cancelled'
        }

        It 'Should enable the deployment' {
            { Enable-ScheduledDeployment -Id $script:TestDeploymentId } | Should -Not -Throw

            $deployment = Get-ScheduledDeployment -Id $script:TestDeploymentId
            $deployment.Status | Should -Be 'Pending'
        }

        It 'Should remove the deployment' {
            { Remove-ScheduledDeployment -Id $script:TestDeploymentId -Force } | Should -Not -Throw

            $deployment = Get-ScheduledDeployment -Id $script:TestDeploymentId
            $deployment | Should -BeNullOrEmpty

            $script:TestDeploymentId = $null
        }
    }

    Context 'Profile Validation' {
        It 'Should throw for non-existent profile' {
            {
                New-ScheduledDeployment `
                    -ProfileName 'NonExistentProfile12345' `
                    -ScheduledTime (Get-Date).AddHours(1)
            } | Should -Throw
        }
    }
}

Describe 'ScheduledDeployment Error Handling' {
    Context 'Non-Admin Operations' {
        It 'Should throw when creating deployment without admin rights' {
            # Skip this test if running as admin
            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            if ($isAdmin) {
                Set-ItResult -Skipped -Because 'Running as administrator - test requires non-admin context'
                return
            }

            {
                New-ScheduledDeployment `
                    -ProfileName 'Base' `
                    -ScheduledTime (Get-Date).AddHours(1)
            } | Should -Throw
        }
    }

    Context 'Admin Operations Cleanup' {
        BeforeAll {
            # Schedules that already exist belong to the user: the cleanup must leave them
            $script:ExistingDeploymentIds = @(Get-ScheduledDeployment | ForEach-Object { $_.Id })
        }

        AfterAll {
            # Cleanup any tasks that might have been created during testing
            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            if ($isAdmin) {
                Get-ScheduledDeployment | Where-Object { $script:ExistingDeploymentIds -notcontains $_.Id } | ForEach-Object {
                    Remove-ScheduledDeployment -Id $_.Id -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Admin detection works correctly' {
            # Just verify that admin detection works - this test always runs
            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            $isAdmin | Should -BeOfType [bool]
        }
    }
}

Describe 'ScheduledDeployment protected engine copy' {
    BeforeAll {
        # An earlier Describe may re-import the module; start from a fresh instance
        Import-Module $script:ScheduledDeploymentPath -Force
    }

    BeforeEach {
        $script:SourceRoot = Join-Path $TestDrive "source $([guid]::NewGuid().ToString('N'))"
        $script:DataRoot = Join-Path $TestDrive "data $([guid]::NewGuid().ToString('N'))"
        $script:SnapshotRoot = Join-Path $script:DataRoot 'ScheduledProfiles'
        foreach ($folder in @('Core', 'Modules\Nested', 'Config', 'Profiles', 'GUI')) {
            $null = New-Item -ItemType Directory -Force (Join-Path $script:SourceRoot $folder)
        }
        'param()' | Set-Content (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1')
        'core' | Set-Content (Join-Path $script:SourceRoot 'Core\Core.psm1')
        'nested' | Set-Content (Join-Path $script:SourceRoot 'Modules\Nested\Tool.psm1')
        '{"Version":"1234"}' | Set-Content (Join-Path $script:SourceRoot 'Config\version.json')
        '{"Name":"Base","Applications":[]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Base.json')
        'not needed' | Set-Content (Join-Path $script:SourceRoot 'GUI\app.txt')

        InModuleScope ScheduledDeployment -Parameters @{ Source = $script:SourceRoot; Snapshot = $script:SnapshotRoot; Registry = (Join-Path $TestDrive 'registry.json') } {
            param($Source, $Snapshot, $Registry)
            $script:RepositoryRoot = $Source
            $script:ProfileSnapshotRoot = $Snapshot
            $script:ScheduledDeploymentsPath = $Registry
        }
        Mock Test-ScheduledTasksAvailable { $true } -ModuleName ScheduledDeployment
        Mock Test-AdministratorPrivileges { $true } -ModuleName ScheduledDeployment
        Mock Protect-ScheduledProfileDirectory {} -ModuleName ScheduledDeployment
        # A normal session cannot give ownership to Administrators
        Mock Set-ScheduledItemOwner {} -ModuleName ScheduledDeployment
        Mock Get-ScheduledTask {} -ModuleName ScheduledDeployment
        Mock Get-ScheduledTaskInfo {} -ModuleName ScheduledDeployment
        Mock Register-ScheduledTask {} -ModuleName ScheduledDeployment
        Mock Unregister-ScheduledTask {} -ModuleName ScheduledDeployment
        Mock Write-Status {} -ModuleName ScheduledDeployment
        # Test folders belong to the user: answer as for a folder only administrators can change
        $script:TrustedSddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
        Mock Get-Acl {
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm($script:TrustedSddl)
            $security
        } -ModuleName ScheduledDeployment
        # The action and trigger builders are pure, but the launcher requires a machine-wide pwsh
        Mock Test-Path { $true } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*\PowerShell\7\pwsh.exe' }

        $script:NewSchedule = {
            New-ScheduledDeployment -ProfileName Base -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime (Get-Date).AddHours(1)
        }
    }

    It 'points the task at a protected copy of the engine' {
        $script:Registered = $null
        Mock Register-ScheduledTask { $script:Registered = @{ Action = $Action; Description = $Description } } -ModuleName ScheduledDeployment

        $deployment = & $script:NewSchedule

        $engine = Join-Path (Join-Path $script:SnapshotRoot $deployment.Id) 'Engine'
        $registered = $script:Registered
        $registered.Action.WorkingDirectory | Should -Be $engine
        $registered.Action.Arguments | Should -BeLike "*-File `"$(Split-Path $engine -Parent)\Start-ScheduledRun.ps1`"*"
        $registered.Action.Arguments | Should -Not -BeLike "*$($script:SourceRoot)*"
        $registered.Description | Should -BeLike '*1234*created with*'
        Join-Path $engine 'Modules\Nested\Tool.psm1' | Should -Exist
        Join-Path $engine 'GUI' | Should -Not -Exist
        $deployment.EngineVersion | Should -Be '1234'
        $deployment.EnginePath | Should -Be $engine
    }

    It 'protects the data folder, the snapshot root and the deployment folder in that order' {
        $script:Protected = [System.Collections.Generic.List[string]]::new()
        Mock Protect-ScheduledProfileDirectory { $script:Protected.Add($Path) } -ModuleName ScheduledDeployment

        $deployment = & $script:NewSchedule

        $protected = @($script:Protected)
        $protected | Should -Be @($script:DataRoot, $script:SnapshotRoot, (Join-Path $script:SnapshotRoot $deployment.Id))
    }

    It 'refuses a copy that differs from its source and deletes it' {
        Mock Copy-Item {
            [System.IO.File]::Copy($LiteralPath, $Destination)
            if ($Destination -like '*Core.psm1') { [System.IO.File]::AppendAllText($Destination, 'tampered') }
        } -ModuleName ScheduledDeployment

        { & $script:NewSchedule } | Should -Throw '*does not match its source*'

        Should -Invoke Register-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
        @(Get-ChildItem $script:SnapshotRoot).Count | Should -Be 0
    }

    It 'deletes what it created when registration fails' {
        Mock Register-ScheduledTask { throw 'registration refused' } -ModuleName ScheduledDeployment

        { & $script:NewSchedule } | Should -Throw '*registration refused*'

        @(Get-ChildItem $script:SnapshotRoot).Count | Should -Be 0
    }

    It 'deletes the deployment folder on removal' {
        $deployment = & $script:NewSchedule
        $directory = Join-Path $script:SnapshotRoot $deployment.Id

        Remove-ScheduledDeployment -Id $deployment.Id -Force

        $directory | Should -Not -Exist
        $script:SnapshotRoot | Should -Exist
    }

    It 'never deletes outside the snapshot root for the ID <_>' -ForEach @('..', '..\victim', 'abcd1234\..\..\victim', '*') {
        $victim = Join-Path $script:DataRoot 'victim'
        $null = New-Item -ItemType Directory -Force $victim, $script:SnapshotRoot
        $id = $_

        { InModuleScope ScheduledDeployment -Parameters @{ Id = $id } { param($Id) Remove-ScheduledDeploymentDirectory -Id $Id } } |
            Should -Throw '*invalid deployment ID*'

        $victim | Should -Exist
        $script:SnapshotRoot | Should -Exist
    }

    It 'refuses to delete a junction or a folder containing one' -ForEach @('deployment', 'child') {
        $victim = Join-Path $script:DataRoot 'victim'
        $null = New-Item -ItemType Directory -Force $victim, $script:SnapshotRoot
        'keep' | Set-Content (Join-Path $victim 'keep.txt')
        $link = Join-Path $script:SnapshotRoot 'abcd1234'
        if ($_ -eq 'child') {
            $null = New-Item -ItemType Directory $link
            $link = Join-Path $link 'link'
        }
        $null = New-Item -ItemType Junction -Path $link -Target $victim
        try {
            { InModuleScope ScheduledDeployment { Remove-ScheduledDeploymentDirectory -Id 'abcd1234' } } |
                Should -Throw '*reparse points*'
            Join-Path $victim 'keep.txt' | Should -Exist
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'keeps the target of a junction nested below the folder when the schedule is removed' {
        $deployment = & $script:NewSchedule
        $directory = Join-Path $script:SnapshotRoot $deployment.Id
        $outside = Join-Path $TestDrive "outside $($deployment.Id)"
        $null = New-Item -ItemType Directory -Force (Join-Path $outside 'sub')
        'keep' | Set-Content (Join-Path $outside 'sub\keep.txt')
        $link = Join-Path $directory 'Engine\Modules\Nested\link'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        try {
            Remove-ScheduledDeployment -Id $deployment.Id -Force

            Get-Content (Join-Path $outside 'sub\keep.txt') | Should -Be 'keep'
            $directory | Should -Exist
            Should -Invoke Write-Status -ModuleName ScheduledDeployment -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*reparse points*' }
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'flags a task that runs from an unprotected folder and leaves it in place' {
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{
                TaskName = 'WinForge_Deployment_abcd1234'; State = 'Ready'; Description = "Profile 'Base'"; Triggers = @()
                Actions = @([pscustomobject]@{ WorkingDirectory = 'C:\Tools\WinForge'; Arguments = '-File "C:\Tools\WinForge\Deploy-Win11Environment.ps1"' })
            }
        } -ModuleName ScheduledDeployment

        # The GUI parses the output of this call: nothing but the objects may be printed
        $output = @(& { Get-ScheduledDeployment } 6>&1 3>&1)

        $output.Count | Should -Be 1
        $output[0].NeedsRecreation | Should -BeTrue
        Should -Invoke Write-Status -ModuleName ScheduledDeployment -Times 0 -Exactly
        Should -Invoke Unregister-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
    }

    It 'does not flag a task that runs its own engine copy' {
        InModuleScope ScheduledDeployment {
            $engine = Join-Path $script:ProfileSnapshotRoot 'abcd1234\Engine'
            $launcher = Join-Path $script:ProfileSnapshotRoot 'abcd1234\Start-ScheduledRun.ps1'
            $task = [pscustomobject]@{ Actions = @([pscustomobject]@{ WorkingDirectory = $engine; Arguments = "-NoProfile -File `"$launcher`"" }) }
            Test-ScheduledDeploymentNeedsRecreation -Task $task -Id 'abcd1234' | Should -BeFalse
        }
    }

    It 'reads the profile name back from the description <Description>' -ForEach @(
        @{ Description = "Deploiement planifie : profil 'Ignored'. Version 1. [profile:Base]" }
        @{ Description = "WinForge scheduled deployment: Profile 'Base', Created by me on 2026-01-01" }
    ) {
        $script:Description = $Description
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{ TaskName = 'WinForge_Deployment_abcd1234'; State = 'Ready'; Description = $script:Description; Triggers = @() }
        } -ModuleName ScheduledDeployment

        @(Get-ScheduledDeployment)[0].ProfileName | Should -Be 'Base'
    }

    It 'moves TEMP inside the deployment folder before the engine runs, and keeps its exit code' {
        '[CmdletBinding()] param([string]$ProfileName) Write-Output "$env:TEMP|$env:TMP"; exit 3' |
            Set-Content (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1')
        $script:Registered = $null
        Mock Register-ScheduledTask { $script:Registered = $Action } -ModuleName ScheduledDeployment

        $deployment = & $script:NewSchedule

        $start = [Diagnostics.ProcessStartInfo]::new('pwsh', $script:Registered.Arguments)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $process = [Diagnostics.Process]::Start($start)
        $output = $process.StandardOutput.ReadToEnd().Trim()
        $process.WaitForExit()
        $process.ExitCode | Should -Be 3
        $temporary = $output.Split('|')
        $temporary[0] | Should -BeLike "$(Join-Path $script:SnapshotRoot $deployment.Id)\Temp-*"
        $temporary[1] | Should -Be $temporary[0]
        $temporary[0] | Should -Not -Exist
    }

    It 'refuses a deployment folder that already exists' {
        Mock Test-Path { $true } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -match '\\ScheduledProfiles\\[0-9a-f]{8}$' }

        { & $script:NewSchedule } | Should -Throw '*already exists*'

        Should -Invoke Register-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
    }

    It 'refuses a junction inside the engine source' {
        $elsewhere = Join-Path $TestDrive "elsewhere $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Force $elsewhere
        $link = Join-Path $script:SourceRoot 'Modules\linked'
        $null = New-Item -ItemType Junction -Path $link -Target $elsewhere
        try {
            { & $script:NewSchedule } | Should -Throw '*symbolic links or junctions*'
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'accepts a cloud placeholder in the source and refuses it in protected storage' {
        InModuleScope ScheduledDeployment {
            $placeholder = [pscustomobject]@{ FullName = 'C:\OneDrive\WinForge\Core'; LinkType = $null; Attributes = [System.IO.FileAttributes]'Directory, ReparsePoint' }
            { Assert-ScheduledItemAllowed -Item $placeholder -Source } | Should -Not -Throw
            { Assert-ScheduledItemAllowed -Item $placeholder } | Should -Throw '*reparse points*'
        }
    }

    It 'limits profile names to the length ProfileManager accepts' {
        $profileManager = Get-Content (Join-Path $PSScriptRoot '..\Modules\ProfileManager.psm1') -Raw
        $profileManager -match '\$script:MaxProfileNameLength = (\d+)' | Should -BeTrue
        $limit = [int]$Matches[1]

        InModuleScope ScheduledDeployment { $script:ProfileNameMaxLength } | Should -Be $limit
        { New-ScheduledDeployment -ProfileName ('a' * ($limit + 1)) -ScheduledTime (Get-Date).AddHours(1) } |
            Should -Throw -ErrorId 'ParameterArgumentValidationError*'
    }

    It 'schedules "Dev 1.2" and lists it under that name' {
        '{"Name":"Dev 1.2","Applications":[]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Dev 1.2.json')
        $script:Description = $null
        Mock Register-ScheduledTask { $script:Description = $Description } -ModuleName ScheduledDeployment

        $deployment = New-ScheduledDeployment -ProfileName 'Dev 1.2' -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime (Get-Date).AddHours(1)

        $deployment.ProfileName | Should -BeExactly 'Dev 1.2'
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{ TaskName = 'WinForge_Deployment_abcd1234'; State = 'Ready'; Description = $script:Description; Triggers = @() }
        } -ModuleName ScheduledDeployment
        @(Get-ScheduledDeployment)[0].ProfileName | Should -BeExactly 'Dev 1.2'
    }

    It 'copies Base under its file name when asked for "Base.json", and its run finds it' {
        '{"Name":"Base","Version":"1.0.0","Applications":["VSCode"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Base.json')
        '{"Name":"Heir","Version":"1.0.0","Applications":["Git"],"Inherits":["Base.json"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Heir.json')
        $source = Join-Path $script:SourceRoot 'Profiles'

        $child = New-ScheduledDeployment -ProfileName Heir -ProfileDirectories @($source) -ScheduledTime (Get-Date).AddHours(1)
        $root = New-ScheduledDeployment -ProfileName 'Base.json' -ProfileDirectories @($source) -ScheduledTime (Get-Date).AddHours(1)

        $copy = Join-Path $script:SnapshotRoot $child.Id
        Join-Path $copy 'Base.json' | Should -Exist
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ProfileManager.psm1') -Force
        @((Get-DeploymentProfile -ProfileName (Join-Path $copy 'Heir.json') -ProfilesDirectory $copy).Applications).Count | Should -Be 2
        $root.ProfileName | Should -BeExactly 'Base'
        Join-Path (Join-Path $script:SnapshotRoot $root.Id) 'Base.json' | Should -Exist
    }

    It 'deletes nothing when the <_> folder is not trusted' -ForEach @('root', 'parent') {
        $deployment = & $script:NewSchedule
        $directory = Join-Path $script:SnapshotRoot $deployment.Id
        $script:Untrusted = if ($_ -eq 'root') { $script:SnapshotRoot } else { $script:DataRoot }
        Mock Get-Acl {
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm('O:BAD:(A;OICI;FA;;;BA)(A;CI;DCLC;;;BU)')
            $security
        } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -eq $script:Untrusted }

        Remove-ScheduledDeployment -Id $deployment.Id -Force

        Join-Path $directory 'Engine\Deploy-Win11Environment.ps1' | Should -Exist
        Should -Invoke Write-Status -ModuleName ScheduledDeployment -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*cannot be trusted*' }
    }

    It 'refuses to remove a schedule while its task is running' {
        $deployment = & $script:NewSchedule
        $directory = Join-Path $script:SnapshotRoot $deployment.Id
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Running' } } -ModuleName ScheduledDeployment

        { Remove-ScheduledDeployment -Id $deployment.Id -Force } | Should -Throw '*is running*'

        Should -Invoke Unregister-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
        $directory | Should -Exist
    }

    It 'removes only the task of a schedule made by the published version' {
        $old = Join-Path $script:DataRoot 'WinForge\ScheduledProfiles\abcd1234'
        $null = New-Item -ItemType Directory -Force $old
        'keep' | Set-Content (Join-Path $old 'Base.json')

        Remove-ScheduledDeployment -Id 'abcd1234' -Force

        Should -Invoke Unregister-ScheduledTask -ModuleName ScheduledDeployment -Times 1 -Exactly
        Should -Invoke Get-Acl -ModuleName ScheduledDeployment -Times 0 -Exactly
        Should -Invoke Write-Status -ModuleName ScheduledDeployment -Times 0 -Exactly -ParameterFilter { $Level -eq 'Warning' }
        Get-Content (Join-Path $old 'Base.json') | Should -Be 'keep'
    }

    It 'still lists the tasks that follow one it cannot read' {
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{ TaskName = 'WinForge_Deployment_aaaa1111'; State = 'Ready'; Description = ''; Triggers = @([pscustomobject]@{ StartBoundary = 'not a date' }) }
            [pscustomobject]@{ TaskName = 'WinForge_Deployment_bbbb2222'; State = 'Ready'; Description = ''; Triggers = @() }
        } -ModuleName ScheduledDeployment

        $listed = @(Get-ScheduledDeployment -ErrorVariable listErrors 2>$null)

        $listed.Id | Should -Be 'bbbb2222'
        @($listErrors | Where-Object { "$_" -like '*WinForge_Deployment_aaaa1111*' }).Count | Should -BeGreaterThan 0
    }

    It 'runs the engine in the process of the task, after removing older temporary folders' {
        '[CmdletBinding()] param([string]$ProfileName) Write-Output "$PID|$env:TEMP"; exit 5' |
            Set-Content (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1')
        $script:Registered = $null
        Mock Register-ScheduledTask { $script:Registered = $Action } -ModuleName ScheduledDeployment
        $deployment = & $script:NewSchedule
        $directory = Join-Path $script:SnapshotRoot $deployment.Id
        # Left behind by a run stopped at its time limit
        $stale = Join-Path $directory 'Temp-stale'
        $null = New-Item -ItemType Directory $stale
        'left' | Set-Content (Join-Path $stale 'installer.tmp')

        $start = [Diagnostics.ProcessStartInfo]::new('pwsh', $script:Registered.Arguments)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $process = [Diagnostics.Process]::Start($start)
        $output = $process.StandardOutput.ReadToEnd().Trim()
        $process.WaitForExit()

        $process.ExitCode | Should -Be 5
        $output.Split('|')[0] | Should -Be "$($process.Id)"
        $stale | Should -Not -Exist
        @(Get-ChildItem $directory -Filter 'Temp-*').Count | Should -Be 0
    }

    # Only trigger objects are built: registration is mocked
    It 'starts a <_> schedule at the local time, without offset' -ForEach @('OneTime', 'Daily', 'Weekly') {
        $script:Trigger = $null
        Mock Register-ScheduledTask { $script:Trigger = @($Trigger)[0] } -ModuleName ScheduledDeployment
        $at = (Get-Date).Date.AddDays(2).AddHours(9)

        $deployment = New-ScheduledDeployment -ProfileName Base -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') -ScheduledTime $at -TriggerType $_ -DaysOfWeek Monday

        $script:Trigger.StartBoundary | Should -BeExactly $at.ToString('yyyy-MM-ddTHH:mm:ss', [cultureinfo]::InvariantCulture)

        $script:TaskName = $deployment.TaskName
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{ TaskName = $script:TaskName; State = 'Ready'; Description = ''; Triggers = @($script:Trigger) }
        } -ModuleName ScheduledDeployment
        @(Get-ScheduledDeployment)[0].ScheduledTime | Should -Be $at
    }

    It 'gives every copied file and folder to Administrators before registering' {
        $script:Owned = [System.Collections.Generic.List[string]]::new()
        Mock Set-ScheduledItemOwner { $script:Owned.Add($Path) } -ModuleName ScheduledDeployment
        $script:Missed = $null
        Mock Register-ScheduledTask {
            $folder = Split-Path $Action.WorkingDirectory -Parent
            $script:Missed = @(Get-ChildItem -LiteralPath $folder -Recurse -Force | Where-Object { $script:Owned -notcontains $_.FullName })
        } -ModuleName ScheduledDeployment

        $null = & $script:NewSchedule

        Should -Invoke Register-ScheduledTask -ModuleName ScheduledDeployment -Times 1 -Exactly
        $script:Missed | Should -BeNullOrEmpty
    }

    It 'registers nothing when a copied file is not owned by a trusted account' {
        Mock Get-Acl {
            $security = [System.Security.AccessControl.FileSecurity]::new()
            $security.SetSecurityDescriptorSddlForm('O:S-1-5-21-1-2-3-1001D:(A;;FA;;;SY)(A;;FA;;;BA)')
            $security
        } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*Core.psm1' }

        { & $script:NewSchedule } | Should -Throw '*Core.psm1 cannot be trusted*'

        Should -Invoke Register-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
        @(Get-ChildItem $script:SnapshotRoot).Count | Should -Be 0
    }

    It 'starts the task with <Label>' -ForEach @(
        @{ Label = 'the PowerShell 7 of Program Files when it is there'; HasSeven = $true }
        @{ Label = 'the Windows PowerShell of the system folder without PowerShell 7'; HasSeven = $false }
    ) {
        $script:HasSeven = $HasSeven
        Mock Test-Path { $script:HasSeven } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*\PowerShell\7\pwsh.exe' }
        $script:Registered = $null
        Mock Register-ScheduledTask { $script:Registered = $Action } -ModuleName ScheduledDeployment

        $null = & $script:NewSchedule

        $expected = if ($HasSeven) { Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PowerShell\7\pwsh.exe' }
        else { Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe' }
        $script:Registered.Execute | Should -BeExactly $expected
        $script:Registered.Arguments | Should -BeLike '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File *'
    }

    It 'registers nothing and names both places when neither PowerShell is there' {
        Mock Test-Path { $false } -ModuleName ScheduledDeployment -ParameterFilter {
            $LiteralPath -like '*\PowerShell\7\pwsh.exe' -or $LiteralPath -like '*\WindowsPowerShell\v1.0\powershell.exe' }

        { & $script:NewSchedule } | Should -Throw '*PowerShell was not found*\PowerShell\7\pwsh.exe*\WindowsPowerShell\v1.0\powershell.exe*'

        Should -Invoke Register-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
        @(Get-ChildItem $script:SnapshotRoot).Count | Should -Be 0
    }

    It 'gives the reason <Reason> for a task <Label>' -ForEach @(
        @{ Label = 'whose program is gone'; Own = $true; Present = $false; Reason = 'MissingProgram' }
        @{ Label = 'whose program is there'; Own = $true; Present = $true; Reason = '' }
        @{ Label = 'that is unprotected and whose program is gone'; Own = $false; Present = $false; Reason = 'Unprotected' }
        @{ Label = 'that is unprotected'; Own = $false; Present = $true; Reason = 'Unprotected' }
    ) {
        $directory = if ($Own) { Join-Path $script:SnapshotRoot 'abcd1234' } else { 'C:\Tools\WinForge' }
        $program = Join-Path $TestDrive "program $([guid]::NewGuid().ToString('N')).exe"
        if ($Present) { 'x' | Set-Content -LiteralPath $program }
        $script:Task = [pscustomobject]@{
            TaskName = 'WinForge_Deployment_abcd1234'; State = 'Ready'; Description = ''; Triggers = @()
            Actions = @([pscustomobject]@{
                    Execute = $program; WorkingDirectory = (Join-Path $directory 'Engine')
                    Arguments = "-NoProfile -File `"$(Join-Path $directory 'Start-ScheduledRun.ps1')`""
                })
        }
        Mock Get-ScheduledTask { if ($TaskPath -eq '\WinForge\') { $script:Task } } -ModuleName ScheduledDeployment

        $listed = @(Get-ScheduledDeployment)[0]

        $listed.RecreationReason | Should -BeExactly $Reason
        $listed.NeedsRecreation | Should -Be ($Reason -ne '')
        InModuleScope ScheduledDeployment -Parameters @{ Task = $script:Task } {
            param($Task)
            Test-ScheduledDeploymentNeedsRecreation -Task $Task -Id 'abcd1234'
        } | Should -Be ($Reason -ne '')
    }

    It 'copies an ANSI profile whose parent has an accented name' {
        # The file is made of Latin-1 bytes: the ANSI code page of the PC has to read them the same way
        $accent = [string][char]0xE9
        $codePage = [System.Text.Encoding]::GetEncoding(0)
        if ($codePage.GetString([byte[]]@(0xE9)) -cne $accent) {
            Set-ItResult -Skipped -Because "the ANSI code page $($codePage.CodePage) of this PC cannot read this file"
            return
        }
        $profiles = Join-Path $script:SourceRoot 'Profiles'
        $parent = "Caf$([char]0xE9)"
        # One byte per accented character, as a Windows editor saves them in the ANSI code page
        $ansi = [System.Text.Encoding]::GetEncoding(28591)
        [System.IO.File]::WriteAllBytes((Join-Path $profiles "$parent.json"), $ansi.GetBytes("{`"Name`":`"$parent`",`"Applications`":[]}"))
        [System.IO.File]::WriteAllBytes((Join-Path $profiles 'Child.json'), $ansi.GetBytes("{`"Name`":`"Child`",`"Inherits`":[`"$parent`"],`"Applications`":[]}"))

        $deployment = New-ScheduledDeployment -ProfileName Child -ProfileDirectories @($profiles) -ScheduledTime (Get-Date).AddHours(1)

        $copy = Join-Path (Join-Path $script:SnapshotRoot $deployment.Id) "$parent.json"
        [System.IO.File]::ReadAllText($copy, [System.Text.UTF8Encoding]::new($false, $true)) | Should -BeExactly "{`"Name`":`"$parent`",`"Applications`":[]}"
    }

    It 'reads the registry as UTF-8 even without a byte order mark' {
        $name = "Zo$([char]0xE9)"
        InModuleScope ScheduledDeployment -Parameters @{ Name = $name } {
            param($Name)
            $entry = "{`"ProfileName`":`"$Name`",`"TriggerType`":`"Daily`",`"CreatedAt`":`"2026-01-01T00:00:00`",`"CreatedBy`":`"$Name`",`"Options`":null}"
            [System.IO.File]::WriteAllText($script:ScheduledDeploymentsPath, "{`"aaaa1111`":$entry,`"bbbb2222`":$entry}", [System.Text.UTF8Encoding]::new($false))

            (Get-SavedDeploymentInfo -Id 'aaaa1111').ProfileName | Should -BeExactly $Name
            # Rewriting the file for one schedule must keep the names of the others
            Remove-SavedDeploymentInfo -Id 'aaaa1111'
            (Get-SavedDeploymentInfo -Id 'bbbb2222').ProfileName | Should -BeExactly $Name
            $added = [ScheduledDeploymentInfo]::new()
            $added.ProfileName = 'Base'
            Save-ScheduledDeploymentInfo -Deployment $added
            (Get-SavedDeploymentInfo -Id 'bbbb2222').ProfileName | Should -BeExactly $Name
        }
    }
}

Describe 'ScheduledDeployment folder trust' {
    BeforeAll {
        Import-Module $script:ScheduledDeploymentPath -Force
    }

    It 'keeps schedules outside the folder any user can add files to' {
        $expected = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'WinForgeProtected\ScheduledProfiles'

        InModuleScope ScheduledDeployment { $script:ProfileSnapshotRoot } | Should -Be $expected
    }

    It 'trusts <Sddl> : <Trusted>' -ForEach @(
        @{ Sddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'; Trusted = $true }
        @{ Sddl = 'O:SYD:P(A;OICI;FA;;;SY)(A;OICI;0x1200a9;;;BU)(A;OICIIO;FA;;;CO)'; Trusted = $true }
        @{ Sddl = 'O:S-1-5-21-1-2-3-1001D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'; Trusted = $false }
        @{ Sddl = 'O:BAD:(A;OICI;FA;;;BA)(A;CI;DCLC;;;BU)'; Trusted = $false }
        @{ Sddl = 'O:BAD:(A;OICIIO;GW;;;BU)'; Trusted = $false }
        @{ Sddl = 'O:BAD:(A;;WD;;;AU)'; Trusted = $false }
        @{ Sddl = 'O:BAD:(A;;WO;;;WD)'; Trusted = $false }
        @{ Sddl = 'O:BAD:(A;;SD;;;BU)'; Trusted = $false }
        @{ Sddl = 'O:BA'; Trusted = $false }
    ) {
        InModuleScope ScheduledDeployment -Parameters @{ Sddl = $Sddl; Trusted = $Trusted } {
            param($Sddl, $Trusted)
            $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($Sddl)
            Test-ScheduledDirectorySecurity -Descriptor $descriptor | Should -Be $Trusted
        }
    }

    It 'refuses a folder somebody else created, without changing it' -Skip:$script:IsAdmin {
        $folder = Join-Path $TestDrive 'planted'
        $null = New-Item -ItemType Directory $folder
        $before = (Get-Acl -LiteralPath $folder).Sddl

        { InModuleScope ScheduledDeployment -Parameters @{ Path = $folder } { param($Path) Protect-ScheduledProfileDirectory -Path $Path } } |
            Should -Throw '*administrator must delete it*'

        (Get-Acl -LiteralPath $folder).Sddl | Should -Be $before
    }

    It 'sets the owner of a file and of a folder' {
        $folder = Join-Path $TestDrive 'owner set'
        $null = New-Item -ItemType Directory $folder
        'x' | Set-Content (Join-Path $folder 'file.txt')
        # A normal session can only give ownership to itself
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value

        foreach ($path in $folder, (Join-Path $folder 'file.txt')) {
            InModuleScope ScheduledDeployment -Parameters @{ Path = $path; Sid = $me } { param($Path, $Sid) Set-ScheduledItemOwner -Path $Path -OwnerSid $Sid }
            (Get-Acl -LiteralPath $path).GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be $me
        }
    }

    It 'refuses a file a user owns inside a tree' {
        $folder = Join-Path $TestDrive 'user tree'
        $null = New-Item -ItemType Directory $folder
        $file = Join-Path $folder 'file.txt'
        'x' | Set-Content $file
        # Only the owner is wrong: the list gives that user no right to change the file
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $null = & icacls.exe $file /setowner "*$me"
        $null = & icacls.exe $file /inheritance:r /grant:r "*$($me):RX" '*S-1-5-18:F' '*S-1-5-32-544:F'
        (Get-Acl -LiteralPath $file).GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be $me
        # The folder passes, so that the file is what gets judged
        Mock Get-Acl {
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
            $security
        } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -eq $folder }

        { InModuleScope ScheduledDeployment -Parameters @{ Path = $folder } { param($Path) Assert-ScheduledTreeTrusted -Path $Path } } |
            Should -Throw "*$file cannot be trusted*"
    }

    # Needs an administrator: only an elevated session may give ownership to Administrators
    It 'gives ownership to Administrators' -Skip:(-not $script:IsAdmin) {
        $file = Join-Path $TestDrive 'to administrators.txt'
        'x' | Set-Content $file
        # An elevated session already creates it owned by Administrators: start from another owner
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $null = & icacls.exe $file /setowner "*$me"
        (Get-Acl -LiteralPath $file).GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be $me

        InModuleScope ScheduledDeployment -Parameters @{ Path = $file } { param($Path) Set-ScheduledItemOwner -Path $Path }

        (Get-Acl -LiteralPath $file).GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be 'S-1-5-32-544'
    }

    It 'creates a folder that it then trusts, and refuses it once others may write' -Skip:(-not $script:IsAdmin) {
        $folder = Join-Path $TestDrive 'created'

        InModuleScope ScheduledDeployment -Parameters @{ Path = $folder } {
            param($Path)
            Protect-ScheduledProfileDirectory -Path $Path
            (Get-Acl -LiteralPath $Path).AreAccessRulesProtected | Should -BeTrue
            { Protect-ScheduledProfileDirectory -Path $Path } | Should -Not -Throw

            $acl = Get-Acl -LiteralPath $Path
            $users = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
            $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($users, 'Write', 'Allow'))
            Set-Acl -LiteralPath $Path -AclObject $acl
            { Protect-ScheduledProfileDirectory -Path $Path } | Should -Throw '*administrator must delete it*'
        }
    }
}

Describe 'ScheduledDeployment listing' {
    BeforeAll {
        Import-Module $script:ScheduledDeploymentPath -Force
    }

    BeforeEach {
        Mock Test-ScheduledTasksAvailable { $true } -ModuleName ScheduledDeployment
        Mock Get-ScheduledTaskInfo {} -ModuleName ScheduledDeployment
        Mock Get-SavedDeploymentInfo {} -ModuleName ScheduledDeployment
    }

    It 'keeps a task whose trigger was deleted' {
        Mock Get-ScheduledTask {
            if ($TaskPath -ne '\WinForge\') { return }
            [pscustomobject]@{ TaskName = 'WinForge_Deployment_abcd1234'; State = 'Ready'; Description = ''; Triggers = $null; Actions = @() }
        } -ModuleName ScheduledDeployment

        $listed = @(Get-ScheduledDeployment -ErrorVariable listErrors 2>$null)

        $listed.Id | Should -Be 'abcd1234'
        $listed.Status | Should -Be 'Unknown'
        @($listErrors).Count | Should -Be 0
    }

    It 'throws when the Task Scheduler cannot be asked, <Case>' -ForEach @(
        @{ Case = 'by an exception'; Query = { throw 'service stopped' } }
        @{ Case = 'by an error record'; Query = { Write-Error -Message 'service stopped' -Category ResourceUnavailable -ErrorAction SilentlyContinue } }
    ) {
        Mock Get-ScheduledTask $Query -ModuleName ScheduledDeployment

        { Get-ScheduledDeployment } | Should -Throw '*service stopped*'
        { Get-ScheduledDeploymentSummary } | Should -Throw '*service stopped*'
    }

    It 'reads a task folder that was never created as no schedule' {
        Mock Get-ScheduledTask { Write-Error -Message 'no such folder' -Category ObjectNotFound -ErrorAction SilentlyContinue } -ModuleName ScheduledDeployment

        @(Get-ScheduledDeployment).Count | Should -Be 0
    }
}

Describe 'ScheduledDeployment update' {
    BeforeAll {
        Import-Module $script:ScheduledDeploymentPath -Force

        # A scheduler made of a hashtable: the mocks below read and change it
        function script:Get-FakeKey {
            param([string]$Name, [string]$Path = '\WinForge\')
            "$Path$Name"
        }
        function script:Get-FakeTask {
            param([Parameter(Mandatory)][object]$Deployment)
            $script:Tasks[(script:Get-FakeKey $Deployment.TaskName)]
        }
        function script:New-OldSchedule {
            param([string]$Type = 'Daily', [hashtable]$More = @{}, [string]$ProfileName = 'Child')
            $script:EngineVersionSource | Set-Content (Join-Path $script:SourceRoot 'Config\version.json')
            $deployment = New-ScheduledDeployment -ProfileName $ProfileName -ProfileDirectories @(Join-Path $script:SourceRoot 'Profiles') `
                -ScheduledTime (Get-Date).Date.AddDays(2).AddHours(9) -TriggerType $Type @More
            '{"Version":"200"}' | Set-Content (Join-Path $script:SourceRoot 'Config\version.json')
            $script:Registrations = 0
            $deployment
        }
        function script:Assert-NothingChanged {
            param([Parameter(Mandatory)][object]$Old, [string]$State = 'Ready')
            @($script:Tasks.Keys).Count | Should -Be 1
            @($script:Tasks.Values)[0].TaskName | Should -Be $Old.TaskName
            @($script:Tasks.Values)[0].State | Should -Be $State
            @(Get-ChildItem $script:SnapshotRoot).Name | Should -Be @($Old.Id)
        }
    }

    BeforeEach {
        $script:SourceRoot = Join-Path $TestDrive "source $([guid]::NewGuid().ToString('N'))"
        $script:SnapshotRoot = Join-Path (Join-Path $TestDrive "data $([guid]::NewGuid().ToString('N'))") 'ScheduledProfiles'
        $script:Registry = Join-Path $TestDrive "registry $([guid]::NewGuid().ToString('N')).json"
        foreach ($folder in @('Core', 'Config', 'Profiles', 'Apps\Database')) {
            $null = New-Item -ItemType Directory -Force (Join-Path $script:SourceRoot $folder)
        }
        'param()' | Set-Content (Join-Path $script:SourceRoot 'Deploy-Win11Environment.ps1')
        '{"Applications":{"AppA":{},"AppB":{},"AppC":{}}}' | Set-Content (Join-Path $script:SourceRoot 'Apps\Database\applications.json')
        '{"Name":"Base","Applications":["AppA"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Base.json')
        '{"Name":"Child","Inherits":["Base"],"Applications":[{"AppId":"AppB"},"Unknown"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Child.json')
        $script:EngineVersionSource = '{"Version":"100"}'

        InModuleScope ScheduledDeployment -Parameters @{ Source = $script:SourceRoot; Snapshot = $script:SnapshotRoot; Registry = $script:Registry } {
            param($Source, $Snapshot, $Registry)
            $script:RepositoryRoot = $Source
            $script:ProfileSnapshotRoot = $Snapshot
            $script:ScheduledDeploymentsPath = $Registry
        }

        $script:Tasks = @{}
        $script:LastRun = @{}
        $script:Registrations = 0
        Mock Test-ScheduledTasksAvailable { $true } -ModuleName ScheduledDeployment
        Mock Test-AdministratorPrivileges { $true } -ModuleName ScheduledDeployment
        Mock Protect-ScheduledProfileDirectory {} -ModuleName ScheduledDeployment
        Mock Set-ScheduledItemOwner {} -ModuleName ScheduledDeployment
        Mock Write-Status {} -ModuleName ScheduledDeployment
        Mock Get-Acl {
            $security = [System.Security.AccessControl.DirectorySecurity]::new()
            $security.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
            $security
        } -ModuleName ScheduledDeployment
        Mock Test-Path { $true } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*\PowerShell\7\pwsh.exe' }
        Mock Test-ScheduledProgramMissing { [string]$Action.Execute -like '*gone.exe' } -ModuleName ScheduledDeployment
        Mock Register-ScheduledTask {
            $script:Registrations++
            $task = [pscustomobject]@{
                TaskName = $TaskName; State = if ($Settings.Enabled) { 'Ready' } else { 'Disabled' }; Description = $Description
                Actions = @($Action); Triggers = @($Trigger); Principal = $Principal
            }
            $script:Tasks["$TaskPath$TaskName"] = $task
        } -ModuleName ScheduledDeployment
        Mock Get-ScheduledTask {
            if ($PesterBoundParameters.ContainsKey('TaskName')) {
                $key = "$TaskPath$TaskName"
                if ($script:Tasks.ContainsKey($key)) { $script:Tasks[$key] }
            }
            else {
                foreach ($key in @($script:Tasks.Keys)) { if ($key -eq "$TaskPath$($script:Tasks[$key].TaskName)") { $script:Tasks[$key] } }
            }
        } -ModuleName ScheduledDeployment
        Mock Get-ScheduledTaskInfo { [pscustomobject]@{ LastRunTime = $script:LastRun["$TaskName"]; LastTaskResult = 0 } } -ModuleName ScheduledDeployment
        Mock Disable-ScheduledTask { $script:Tasks["$TaskPath$TaskName"].State = 'Disabled'; 'noise' } -ModuleName ScheduledDeployment
        Mock Enable-ScheduledTask { $script:Tasks["$TaskPath$TaskName"].State = 'Ready'; 'noise' } -ModuleName ScheduledDeployment
        Mock Unregister-ScheduledTask { $script:Tasks.Remove("$TaskPath$TaskName") } -ModuleName ScheduledDeployment
    }

    Context 'listing without saved settings' {
        It 'reads a <_> schedule back from its task' -ForEach @('OneTime', 'Daily', 'Weekly', 'AtStartup', 'AtLogon') {
            $null = script:New-OldSchedule -Type $_ -More @{ Parallel = $true }
            Remove-Item -LiteralPath $script:Registry

            $listed = @(Get-ScheduledDeployment)[0]

            $listed.TriggerType | Should -Be $_
            $listed.Options.Parallel | Should -BeTrue
            $listed.Options.TestMode | Should -BeFalse
            $listed.EngineVersion | Should -Be '100'
            $listed.EngineOutdated | Should -BeTrue
        }

        It 'reads the days of a weekly schedule from its bit mask' {
            $null = script:New-OldSchedule -Type Weekly -More @{ DaysOfWeek = 'Sunday', 'Wednesday', 'Saturday'; TestMode = $true }
            Remove-Item -LiteralPath $script:Registry

            $listed = @(Get-ScheduledDeployment)[0]

            $listed.Options.DaysOfWeek | Should -Be @('Sunday', 'Wednesday', 'Saturday')
            $listed.Options.TestMode | Should -BeTrue
        }

        It 'says Unknown for a trigger it does not recognize' {
            $old = script:New-OldSchedule
            (script:Get-FakeTask $old).Triggers = @([pscustomobject]@{ StartBoundary = '2030-01-01T09:00:00' })
            Remove-Item -LiteralPath $script:Registry

            @(Get-ScheduledDeployment)[0].TriggerType | Should -Be 'Unknown'
        }
    }

    Context 'the outdated flag' {
        It 'is <Outdated> for an engine copy of version <Label>' -ForEach @(
            @{ Label = 'older'; Content = '{"Version":"199"}'; Outdated = $true }
            @{ Label = 'equal'; Content = '{"Version":"200"}'; Outdated = $false }
            @{ Label = 'newer'; Content = '{"Version":"201"}'; Outdated = $false }
            @{ Label = 'not a number'; Content = '{"Version":"1.9"}'; Outdated = $false }
            @{ Label = 'unreadable'; Content = '{ broken'; Outdated = $false }
        ) {
            $old = script:New-OldSchedule
            Remove-Item -LiteralPath $script:Registry
            $Content | Set-Content (Join-Path $script:SnapshotRoot "$($old.Id)\Engine\Config\version.json")

            $listed = @(Get-ScheduledDeployment)

            $listed.Count | Should -Be 1
            $listed[0].EngineOutdated | Should -Be $Outdated
            if ($Label -eq 'unreadable') { $listed[0].EngineVersion | Should -BeNullOrEmpty }
        }

        It 'is not set on a one-time schedule whose date has passed' {
            $old = script:New-OldSchedule -Type OneTime
            (script:Get-FakeTask $old).Triggers[0].StartBoundary = '2020-01-01T09:00:00'

            @(Get-ScheduledDeployment)[0].EngineOutdated | Should -BeFalse
        }

        It 'is not set on a schedule that has to be created again' {
            $old = script:New-OldSchedule
            (script:Get-FakeTask $old).Actions[0].Execute = 'C:\gone.exe'

            $listed = @(Get-ScheduledDeployment)[0]

            $listed.RecreationReason | Should -Be 'MissingProgram'
            $listed.EngineOutdated | Should -BeFalse
        }
    }

    Context 'Update-ScheduledDeployment' {
        It 'replaces a <_> schedule with one of the same settings on the current engine' -ForEach @('OneTime', 'Daily', 'Weekly', 'AtStartup', 'AtLogon') {
            $old = script:New-OldSchedule -Type $_ -More @{ Parallel = $true; TestMode = $true; DaysOfWeek = 'Tuesday', 'Friday' }
            Remove-Item -LiteralPath $script:Registry
            $before = (script:Get-FakeTask $old).Triggers[0]

            $output = @(Update-ScheduledDeployment -Id $old.Id)

            $output.Count | Should -Be 1
            $new = $output[0]
            $new.Id | Should -Not -Be $old.Id
            $new.TriggerType | Should -Be $_
            $new.Status | Should -Be 'Pending'
            $new.EngineVersion | Should -Be '200'
            @($script:Tasks.Keys) | Should -Be @(script:Get-FakeKey $new.TaskName)
            $task = script:Get-FakeTask $new
            $task.State | Should -Be 'Ready'
            $task.Actions[0].Arguments | Should -BeLike "*$($new.Id)\Child.json`" -Parallel -TestMode"
            $task.Triggers[0].CimClass.CimClassName | Should -Be $before.CimClass.CimClassName
            $task.Triggers[0].StartBoundary | Should -Be $before.StartBoundary
            if ($_ -eq 'Weekly') { $task.Triggers[0].DaysOfWeek | Should -Be $before.DaysOfWeek }
            @(Get-ChildItem $script:SnapshotRoot).Name | Should -Be @($new.Id)
        }

        It 'replaces a schedule whose program is gone, at the current version' {
            $script:EngineVersionSource = '{"Version":"200"}'
            $old = script:New-OldSchedule
            (script:Get-FakeTask $old).Actions[0].Execute = 'C:\gone.exe'

            (Update-ScheduledDeployment -Id $old.Id).Id | Should -Not -Be $old.Id
        }

        It 'updates a schedule of the profile "Dev 1.2"' {
            '{"Name":"Dev 1.2","Applications":["AppA"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Dev 1.2.json')
            $old = script:New-OldSchedule -ProfileName 'Dev 1.2'

            $new = Update-ScheduledDeployment -Id $old.Id

            $new.ProfileName | Should -BeExactly 'Dev 1.2'
            (script:Get-FakeTask $new).Actions[0].Arguments | Should -BeLike "*$($new.Id)\Dev 1.2.json`"*"
        }

        It 'keeps a disabled schedule disabled' {
            $old = script:New-OldSchedule
            (script:Get-FakeTask $old).State = 'Disabled'

            $new = Update-ScheduledDeployment -Id $old.Id

            $new.Status | Should -Be 'Cancelled'
            (script:Get-FakeTask $new).State | Should -Be 'Disabled'
            Should -Invoke Enable-ScheduledTask -ModuleName ScheduledDeployment -Times 0 -Exactly
        }

        It 'copies the profile kept with the schedule, not the profile as it is now' {
            $old = script:New-OldSchedule
            '{"Name":"Child","Applications":["AppC"]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\Child.json')
            $kept = Get-Content (Join-Path $script:SnapshotRoot "$($old.Id)\Child.json") -Raw

            $new = Update-ScheduledDeployment -Id $old.Id

            Get-Content (Join-Path $script:SnapshotRoot "$($new.Id)\Child.json") -Raw | Should -BeExactly $kept
        }

        It 'takes no switch from the name of a profile' {
            '{"Name":"x -Parallel","Applications":[]}' | Set-Content (Join-Path $script:SourceRoot 'Profiles\x -Parallel.json')
            $old = script:New-OldSchedule -ProfileName 'x -Parallel'
            Remove-Item -LiteralPath $script:Registry

            @(Get-ScheduledDeployment)[0].Options.Parallel | Should -BeFalse
            $new = Update-ScheduledDeployment -Id $old.Id

            (script:Get-FakeTask $new).Actions[0].Arguments | Should -BeLike '*x -Parallel.json"'
        }

        It 'accepts SYSTEM under its French name' {
            $old = script:New-OldSchedule
            $french = "Syst$([char]0xE8)me"
            (script:Get-FakeTask $old).Principal.UserId = $french
            Mock ConvertTo-ScheduledAccountSid { 'S-1-5-18' } -ModuleName ScheduledDeployment -ParameterFilter { $Name -eq $french }

            (Update-ScheduledDeployment -Id $old.Id).Id | Should -Not -Be $old.Id
        }

        It 'keeps the local time of a recurring schedule that started long ago' {
            $old = script:New-OldSchedule
            $start = (Get-Date).Date.AddDays(-200).AddHours(9)
            (script:Get-FakeTask $old).Triggers[0].StartBoundary = $start.ToString('yyyy-MM-ddTHH:mm:ss')

            $new = Update-ScheduledDeployment -Id $old.Id

            $new.ScheduledTime.TimeOfDay | Should -Be $start.TimeOfDay
            $new.ScheduledTime | Should -BeGreaterThan (Get-Date)
            $new.ScheduledTime | Should -BeLessThan (Get-Date).AddDays(2)
        }

        It 'refuses <Label>' -ForEach @(
            @{ Label = 'another account'; Message = '*changed outside*'; Change = { param($t) $t.Principal.UserId = 'S-1-5-21-1-2-3-1001' } }
            @{ Label = 'an unknown account'; Message = '*changed outside*'; Change = { param($t) $t.Principal.UserId = 'no such account 4f1c' } }
            @{ Label = 'two actions'; Message = '*changed outside*'; Change = { param($t) $t.Actions = @($t.Actions[0], $t.Actions[0]) } }
            @{ Label = 'two triggers'; Message = '*changed outside*'; Change = { param($t) $t.Triggers = @($t.Triggers[0], $t.Triggers[0]) } }
            @{ Label = 'a repetition'; Message = '*changed outside*'; Change = { param($t) $t.Triggers = @(New-ScheduledTaskTrigger -Once -At (Get-Date).AddDays(2) -RepetitionInterval (New-TimeSpan -Minutes 5)) } }
            @{ Label = 'an end date'; Message = '*changed outside*'; Change = { param($t) $t.Triggers[0].EndBoundary = '2040-01-01T00:00:00' } }
            @{ Label = 'an interval of two days'; Message = '*changed outside*'; Change = { param($t) $t.Triggers[0].DaysInterval = 2 } }
            @{ Label = 'a logon trigger of one user'; Message = '*changed outside*'; Change = { param($t) $t.Triggers = @(New-ScheduledTaskTrigger -AtLogOn -User 'someone') } }
            @{ Label = 'a delayed start'; Message = '*changed outside*'; Change = { param($t) $t.Triggers = @(New-ScheduledTaskTrigger -AtStartup); $t.Triggers[0].Delay = 'PT5M' } }
            @{ Label = 'a random delay'; Message = '*changed outside*'; Change = { param($t) $t.Triggers[0].RandomDelay = 'PT5M' } }
            @{ Label = 'the launcher of another folder'; Message = '*not protected*'; Change = { param($t) $t.Actions[0].Arguments = $t.Actions[0].Arguments -replace '[0-9a-f]{8}\\Start-', 'aaaa1111\Start-' } }
            @{ Label = 'a profile outside its folder'; Message = '*changed outside*'; Change = { param($t) $t.Actions[0].Arguments = $t.Actions[0].Arguments -replace '-ProfileName ".*"', '-ProfileName "C:\Temp\Child.json"' } }
            @{ Label = 'a running task'; Message = '*is running*'; Change = { param($t) $t.State = 'Running' } }
            @{ Label = 'a start in five minutes'; Message = '*less than 10 minutes*'; Change = { param($t) $t.Triggers[0].StartBoundary = (Get-Date).AddMinutes(5).ToString('yyyy-MM-ddTHH:mm:ss') } }
            @{ Label = 'a daily run in five minutes'; Message = '*less than 10 minutes*'; Change = { param($t) $t.Triggers[0].StartBoundary = (Get-Date).AddDays(-3).AddMinutes(5).ToString('yyyy-MM-ddTHH:mm:ss') } }
        ) {
            $old = script:New-OldSchedule
            $task = script:Get-FakeTask $old
            & $Change $task
            $state = $task.State

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw $Message

            $script:Registrations | Should -Be 0
            script:Assert-NothingChanged -Old $old -State $state
        }

        It 'refuses a one-time schedule whose date has passed' {
            $old = script:New-OldSchedule -Type OneTime
            (script:Get-FakeTask $old).Triggers[0].StartBoundary = '2020-01-01T09:00:00'

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*time that has passed*'

            script:Assert-NothingChanged -Old $old
        }

        It 'refuses a schedule of the current version, and one that does not exist' {
            $script:EngineVersionSource = '{"Version":"200"}'
            $old = script:New-OldSchedule

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*nothing to update*'
            { Update-ScheduledDeployment -Id 'ffff0000' } | Should -Throw '*was not found*'

            script:Assert-NothingChanged -Old $old
        }

        It 'refuses a task of the folder of an earlier version' {
            $old = script:New-OldSchedule
            $task = script:Get-FakeTask $old
            $script:Tasks.Remove((script:Get-FakeKey $old.TaskName))
            $script:Tasks[(script:Get-FakeKey $old.TaskName '\Win11Forge\')] = $task

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*earlier version*'

            $script:Registrations | Should -Be 0
        }

        It 'names the applications the running catalogue does not have, parents included' {
            $old = script:New-OldSchedule
            '{"Applications":{"AppC":{}}}' | Set-Content (Join-Path $script:SourceRoot 'Apps\Database\applications.json')

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*does not have: AppA, AppB.*'

            script:Assert-NothingChanged -Old $old
        }

        It 'refuses a profile file that others could have written' {
            $old = script:New-OldSchedule
            Mock Get-Acl {
                $security = [System.Security.AccessControl.FileSecurity]::new()
                $security.SetSecurityDescriptorSddlForm('O:BAD:(A;;FA;;;BA)(A;;FA;;;BU)')
                $security
            } -ModuleName ScheduledDeployment -ParameterFilter { $LiteralPath -like '*\Base.json' }

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*cannot be trusted*'

            script:Assert-NothingChanged -Old $old
        }

        It 'refuses without administrator rights, and changes nothing with -WhatIf' {
            $old = script:New-OldSchedule

            Update-ScheduledDeployment -Id $old.Id -WhatIf | Should -BeNullOrEmpty
            Mock Test-AdministratorPrivileges { $false } -ModuleName ScheduledDeployment
            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*Administrator*'

            $script:Registrations | Should -Be 0
            script:Assert-NothingChanged -Old $old
        }

        It 'keeps the previous schedule when the new one cannot be registered' {
            $old = script:New-OldSchedule
            Mock Register-ScheduledTask { throw 'registration refused' } -ModuleName ScheduledDeployment

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*registration refused*'

            script:Assert-NothingChanged -Old $old
        }

        It 'removes the new schedule when the previous one cannot be disabled' {
            $old = script:New-OldSchedule
            Mock Disable-ScheduledTask { throw 'disable refused' } -ModuleName ScheduledDeployment

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*which was kept: disable refused*'

            script:Assert-NothingChanged -Old $old
        }

        It 'restores the previous schedule when the new one cannot be enabled' {
            $old = script:New-OldSchedule
            $script:OldName = $old.TaskName
            Mock Enable-ScheduledTask { throw 'enable refused' } -ModuleName ScheduledDeployment -ParameterFilter { $TaskName -ne $script:OldName }

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*enable refused*'

            script:Assert-NothingChanged -Old $old
        }

        It 'keeps the new schedule and leaves the previous one disabled when that one cannot be removed' {
            $old = script:New-OldSchedule
            $script:OldName = $old.TaskName
            Mock Unregister-ScheduledTask { throw 'removal refused' } -ModuleName ScheduledDeployment -ParameterFilter { $TaskName -eq $script:OldName }

            $new = Update-ScheduledDeployment -Id $old.Id

            (script:Get-FakeTask $new).State | Should -Be 'Ready'
            (script:Get-FakeTask $old).State | Should -Be 'Disabled'
            Join-Path $script:SnapshotRoot $old.Id | Should -Exist
            Should -Invoke Write-Status -ModuleName ScheduledDeployment -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*removal refused*' }
        }

        It 'keeps the previous schedule when it ran during the update' {
            $old = script:New-OldSchedule
            Mock Disable-ScheduledTask {
                $script:Tasks["$TaskPath$TaskName"].State = 'Disabled'
                $script:LastRun["$TaskName"] = Get-Date
            } -ModuleName ScheduledDeployment

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*ran while it was being updated*'

            script:Assert-NothingChanged -Old $old
        }
    }

    Context 'what an update reports' {
        It 'sees a run that starts between its first readings' {
            $old = script:New-OldSchedule
            $script:OldName = $old.TaskName
            $script:Reads = 0
            Mock Get-ScheduledTask {
                # The second reading of the old task is the one that gives its state
                if ($TaskName -eq $script:OldName) {
                    $script:Reads++
                    if ($script:Reads -eq 2) { $script:LastRun["$TaskName"] = Get-Date }
                }
                $script:Tasks["$TaskPath$TaskName"]
            } -ModuleName ScheduledDeployment -ParameterFilter { $PesterBoundParameters.ContainsKey('TaskName') -and $script:Tasks.ContainsKey("$TaskPath$TaskName") }

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*ran while it was being updated*'

            script:Assert-NothingChanged -Old $old
        }

        It 'says the task was changed when the old catalogue is missing' {
            $old = script:New-OldSchedule
            Remove-Item -LiteralPath (Join-Path $script:SnapshotRoot "$($old.Id)\Engine\Apps\Database\applications.json")

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*changed outside*'

            script:Assert-NothingChanged -Old $old
        }

        It 'has no warning after a complete update' {
            $old = script:New-OldSchedule

            (Update-ScheduledDeployment -Id $old.Id).UpdateWarning | Should -BeExactly ''
        }

        It 'returns a warning when the previous schedule cannot be removed' {
            $old = script:New-OldSchedule
            $script:OldName = $old.TaskName
            Mock Unregister-ScheduledTask { throw 'removal refused' } -ModuleName ScheduledDeployment -ParameterFilter { $TaskName -eq $script:OldName }

            $new = Update-ScheduledDeployment -Id $old.Id

            $new.UpdateWarning | Should -BeLike "*$($new.Id) replaces $($old.Id)*removal refused*"
        }

        It 'adds to the refusal that the previous schedule could not be enabled again' {
            $old = script:New-OldSchedule
            Mock Enable-ScheduledTask { throw 'enable refused' } -ModuleName ScheduledDeployment

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw "*which was kept*Could not enable scheduled deployment $($old.Id) again*"
        }

        It 'adds to the refusal that the unfinished schedule could not be removed' {
            $old = script:New-OldSchedule
            Mock Disable-ScheduledTask { throw 'disable refused' } -ModuleName ScheduledDeployment
            Mock Unregister-ScheduledTask { throw 'removal refused' } -ModuleName ScheduledDeployment

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw '*disable refused*Could not remove the unfinished schedule*removal refused*'
        }
    }

    Context 'the profile the new schedule would run' {
        It 'refuses a kept <Label> that does not match its schema, and names it' -ForEach @(
            @{ Label = 'profile'; File = 'Child'; Content = '{"Name":"Child","Inherits":["Base"],"Applications":["AppB"],"Colour":"red"}' }
            @{ Label = 'parent'; File = 'Base'; Content = '{"Name":"Base","Applications":["AppA"],"Colour":"red"}' }
        ) {
            $old = script:New-OldSchedule
            $Content | Set-Content (Join-Path $script:SnapshotRoot "$($old.Id)\$File.json")

            { Update-ScheduledDeployment -Id $old.Id } | Should -Throw "The profile $File of scheduled deployment $($old.Id) is refused*Colour*The schedule was kept*"

            $script:Registrations | Should -Be 0
            script:Assert-NothingChanged -Old $old
        }

        It 'accepts a profile as the application saves it, <Label>' -ForEach @(
            @{ Label = 'with a parent'; Content = '{"Name":"Child","Description":"","Version":"2026122403","Inherits":["Base"],"Applications":["AppB"]}' }
            @{ Label = 'without parent or application'; Content = '{"Name":"Child","Description":"d","Version":"2.6.0","Inherits":[],"Applications":[]}' }
        ) {
            $old = script:New-OldSchedule
            $Content | Set-Content (Join-Path $script:SnapshotRoot "$($old.Id)\Child.json")

            (Update-ScheduledDeployment -Id $old.Id).Id | Should -Not -Be $old.Id
        }

        It 'accepts every profile supplied with this version' {
            $supplied = Join-Path $PSScriptRoot '..\Profiles'
            $names = @(Get-ChildItem -LiteralPath $supplied -Filter '*.json' | ForEach-Object BaseName)
            $names.Count | Should -BeGreaterThan 0

            foreach ($name in $names) {
                { InModuleScope ScheduledDeployment -Parameters @{ Name = $name; Folder = (Resolve-Path $supplied).Path; All = $names } {
                        param($Name, $Folder, $All)
                        Assert-ScheduledProfileRunnable -Id 'abcd1234' -ProfileName $Name -Directory $Folder -Names $All
                    } } | Should -Not -Throw
            }
        }
    }

    Context 'the next start of a recurring schedule' {
        It 'keeps the wall clock across a daylight saving change, on a selected day for a weekly one' {
            InModuleScope ScheduledDeployment {
                $start = [datetime]'2026-03-01T09:00:00'
                $now = [datetime]'2026-04-15T10:00:00'
                Get-ScheduledNextStart -Start $start -TriggerType Daily -Now $now | Should -Be ([datetime]'2026-04-16T09:00:00')
                # 2026-04-17 is a Friday: a week added to the first Sunday would skip it
                Get-ScheduledNextStart -Start $start -TriggerType Weekly -DaysOfWeek Sunday, Friday -Now $now | Should -Be ([datetime]'2026-04-17T09:00:00')
                Get-ScheduledNextStart -Start $start -TriggerType OneTime -Now $now | Should -Be $start
            }
        }
    }
}
