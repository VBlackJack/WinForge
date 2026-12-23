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
