# Copyright 2026 Julien Bombled
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing, software distributed
# under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
# CONDITIONS OF ANY KIND, either express or implied. See the License for the
# specific language governing permissions and limitations under the License.

# A rollback keeps the runtimes that the catalogue marks "runtime-base"

Describe 'Rollback of a shared runtime by the workbench' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Core\Core.psm1')
        Import-Module (Join-Path $root 'Core\Localization.psm1')
        Import-Module (Join-Path $root 'Modules\ApplicationDatabase.psm1') -Force
        Import-Module (Join-Path $root 'Modules\ApplicationDetection.psm1')
        Import-Module (Join-Path $root 'Modules\DeploymentPlanning.psm1') -Force

        function New-RollbackFixture {
            $apps = @('DotNetDesktopRuntime10', 'Fixture' | ForEach-Object {
                [pscustomobject]@{ AppId = $_; Name = "$_ name"; Sources = [pscustomobject]@{ Winget = "$_.package" } }
            })
            $absent = @{ DotNetDesktopRuntime10 = @{ IsInstalled = $false }; Fixture = @{ IsInstalled = $false } }
            $plan = New-DeploymentPlan -Applications $apps -InstalledState $absent
            $plan.Results = @($apps | ForEach-Object {
                [pscustomobject]@{ AppId = $_.AppId; Status = 'Succeeded'; WasInstalled = $false; Method = 'Winget'; Identifier = "$($_.AppId).package"; Message = '' }
            })
            $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).json"
            Save-DeploymentPlan $plan $path
            $path
        }
    }

    BeforeEach {
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 0 } } -ModuleName DeploymentPlanning
        Mock Get-ApplicationsInstallationStatus {
            @{ DotNetDesktopRuntime10 = @{ IsInstalled = $false }; Fixture = @{ IsInstalled = $false } }
        } -ModuleName DeploymentPlanning
    }

    It 'keeps the runtime, says so, and still removes the other application' {
        $path = New-RollbackFixture

        $undone = Undo-DeploymentPlan $path -Confirm:$false

        $runtime = @($undone.Results)[0]
        $runtime.Status | Should -Be 'Succeeded'
        $runtime.Message | Should -Be 'Kept: DotNetDesktopRuntime10 name (other programs may use this runtime)'
        @($undone.Results)[1].Status | Should -Be 'RolledBack'
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName DeploymentPlanning -Times 1 -Exactly
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName DeploymentPlanning -Times 0 -Exactly -ParameterFilter {
            $ArgumentList -contains 'DotNetDesktopRuntime10.package'
        }
    }

    It 'announces in the preview that the runtime is kept, with a text in both languages' {
        $plan = Read-DeploymentPlan (New-RollbackFixture)

        @($plan.Items.Rollback) | Should -Be @('KeptSharedRuntime', 'UninstallIfInstalledBySupportedSource')
        foreach ($file in 'Resources.resx', 'Resources.fr.resx') {
            $resources = [xml][IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) "GUI\WinForge.GUI\Resources\$file"))
            @($resources.root.data | Where-Object name -eq 'Preflight_KeptSharedRuntime').Count | Should -Be 1
        }
    }

    It 'still keeps the runtime of a plan saved by an earlier version' {
        $path = New-RollbackFixture
        $old = [IO.File]::ReadAllText($path).Replace('KeptSharedRuntime', 'UninstallIfInstalledBySupportedSource')
        [IO.File]::WriteAllText($path, $old)

        $undone = Undo-DeploymentPlan $path -Confirm:$false

        @($undone.Results).Status | Should -Be @('Succeeded', 'RolledBack')
    }

    It 'does not offer the runtime for rollback' {
        $recovery = @(Get-DeploymentRecovery (Read-DeploymentPlan (New-RollbackFixture)))

        $recovery[0].CanRollback | Should -BeFalse
        $recovery[0].Kept | Should -BeTrue
        $recovery[1].CanRollback | Should -BeTrue
    }

    It 'leaves the receipt unchanged under WhatIf' {
        $path = New-RollbackFixture
        $before = [IO.File]::ReadAllText($path)

        $null = Undo-DeploymentPlan $path -WhatIf

        [IO.File]::ReadAllText($path) | Should -BeExactly $before
    }

    It 'keeps what the saved plan says is kept when the catalogue cannot be read' {
        $path = New-RollbackFixture
        Mock Get-ApplicationDatabase { $null } -ModuleName ApplicationDatabase

        $undone = Undo-DeploymentPlan $path -Confirm:$false

        @($undone.Results).Status | Should -Be @('Succeeded', 'RolledBack')
    }

    It 'behaves as before for an earlier plan when the catalogue cannot be read' {
        $path = New-RollbackFixture
        $old = [IO.File]::ReadAllText($path).Replace('KeptSharedRuntime', 'UninstallIfInstalledBySupportedSource')
        [IO.File]::WriteAllText($path, $old)
        Mock Get-ApplicationDatabase { $null } -ModuleName ApplicationDatabase

        $undone = Undo-DeploymentPlan $path -Confirm:$false

        @($undone.Results).Status | Should -Be @('RolledBack', 'RolledBack')
    }
}

Describe 'Forced rollback of a shared runtime' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Modules\ApplicationDatabase.psm1') -Force
        Import-Module (Join-Path $root 'Modules\InstallationOrchestrator.psm1') -Force
    }

    BeforeEach {
        # Records as an earlier version wrote them: no application ID
        Mock Get-RollbackState {
            @{ InstalledApps = @(
                    @{ AppName = '.NET Desktop Runtime 10'; Method = 'Winget'; Identifier = $null }
                    @{ AppName = 'Renamed since'; Method = 'Chocolatey'; Identifier = 'vcredist140' }
                    @{ AppName = 'Ordinary'; Method = 'Winget'; Identifier = 'Ordinary.Package' }
                )
            }
        } -ModuleName InstallationOrchestrator
        Mock Remove-RollbackEntry {} -ModuleName InstallationOrchestrator
        Mock Get-RunnableWinGet {
            [pscustomobject]@{ Program = 'winget'; Refusal = $null; ScopeArguments = @() }
        } -ModuleName InstallationOrchestrator
        Mock Get-RunnableChocolatey { throw 'the runtime must not reach choco' } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 0 } } -ModuleName InstallationOrchestrator
    }

    It 'keeps runtimes recorded by name or package identifier and removes the rest' {
        $result = Invoke-Rollback -Force

        $result.Success | Should -BeTrue
        $result.Kept | Should -Be @('.NET Desktop Runtime 10', 'Renamed since')
        $result.RolledBack | Should -Be @('Ordinary')
        $result.Failed | Should -BeNullOrEmpty
        Should -Invoke Invoke-NativeCommandUtf8 -ModuleName InstallationOrchestrator -Times 1 -Exactly
        # Kept or removed, none of the three records stays
        Should -Invoke Remove-RollbackEntry -ModuleName InstallationOrchestrator -Times 3 -Exactly
    }

    It 'behaves as before when the catalogue cannot be read' {
        Mock Get-ApplicationDatabase { $null } -ModuleName ApplicationDatabase
        Mock Get-RunnableChocolatey {
            [pscustomobject]@{ Program = 'choco'; Refusal = $null }
        } -ModuleName InstallationOrchestrator

        $result = Invoke-Rollback -Force

        $result.Kept | Should -BeNullOrEmpty
        $result.RolledBack | Should -Be @('Renamed since', 'Ordinary')
        # No identifier was recorded, so this one cannot be uninstalled, as before
        $result.Failed | Should -Be @('.NET Desktop Runtime 10')
    }
}

Describe 'Rollback records after a kept runtime' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Modules\InstallationOrchestrator.psm1') -Force
        Import-Module (Join-Path $root 'Modules\StateManager.psm1')
    }

    It 'drops the kept record and keeps the failed one for a later attempt' {
        Mock Get-RunnableWinGet {
            [pscustomobject]@{ Program = 'winget'; Refusal = $null; ScopeArguments = @() }
        } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 1 } } -ModuleName InstallationOrchestrator
        $null = Initialize-RollbackSession
        Add-RollbackEntry -AppName '.NET Desktop Runtime 10' -Method Winget -Identifier 'Microsoft.DotNet.DesktopRuntime.10'
        Add-RollbackEntry -AppName 'Ordinary' -Method Winget -Identifier 'Ordinary.Package'

        $null = Invoke-Rollback -Force

        @(Get-RollbackEntries).AppName | Should -Be @('Ordinary')
        Clear-RollbackState
    }
}

Describe 'Rollback without the catalogue module' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Core\Core.psm1')
        Import-Module (Join-Path $root 'Modules\InstallationOrchestrator.psm1') -Force
        Import-Module (Join-Path $root 'Modules\RollbackManager.psm1') -Force
        Import-Module (Join-Path $root 'Modules\StateManager.psm1')
    }

    BeforeEach {
        Get-Module ApplicationDatabase, DeploymentPlanning -All | Remove-Module -Force
    }

    It 'still makes, keeps as saved and undoes a plan' {
        $root = Split-Path $PSScriptRoot -Parent
        $null = New-Item -ItemType Directory -Force -Path "$TestDrive/bare/Modules", "$TestDrive/bare/Core"
        Copy-Item (Join-Path $root 'Modules\DeploymentPlanning.psm1') "$TestDrive/bare/Modules"
        Copy-Item (Join-Path $root 'Core\*') "$TestDrive/bare/Core" -Recurse
        'function Get-ApplicationsInstallationStatus { param($Applications, [switch]$Refresh) @{ Fixture = @{ IsInstalled = $false } } }' |
            Set-Content "$TestDrive/bare/Modules/ApplicationDetection.psm1"
        Get-Module ApplicationDetection -All | Remove-Module -Force
        Import-Module "$TestDrive/bare/Modules/DeploymentPlanning.psm1" -Force
        try {
            Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 0 } } -ModuleName DeploymentPlanning
            $app = [pscustomobject]@{ AppId = 'Fixture'; Name = 'Fixture'; Sources = [pscustomobject]@{ Winget = 'fixture' } }
            $plan = New-DeploymentPlan -Applications @($app) -InstalledState @{ Fixture = @{ IsInstalled = $false } }
            $plan.Items[0].Rollback | Should -Be 'UninstallIfInstalledBySupportedSource'
            $plan.Results = @([pscustomobject]@{ AppId = 'Fixture'; Status = 'Succeeded'; WasInstalled = $false; Method = 'Winget'; Identifier = 'fixture'; Message = '' })
            (Get-DeploymentRecovery $plan).CanRollback | Should -BeTrue
            $plan.Items[0].Rollback = 'KeptSharedRuntime'
            (Get-DeploymentRecovery $plan).Kept | Should -BeTrue
            $plan.Items[0].Rollback = 'UninstallIfInstalledBySupportedSource'
            Save-DeploymentPlan $plan "$TestDrive/bare/plan.json"

            $undone = Undo-DeploymentPlan "$TestDrive/bare/plan.json" -Confirm:$false

            $undone.Results[0].Status | Should -Be 'RolledBack'
        } finally {
            Get-Module DeploymentPlanning, ApplicationDetection -All | Remove-Module -Force
        }
    }

    It 'does not stop a forced rollback or its summary' {
        foreach ($module in 'InstallationOrchestrator', 'RollbackManager') {
            Mock Import-Module { throw 'no catalogue module' } -ModuleName $module -ParameterFilter { "$Name" -like '*ApplicationDatabase.psm1' }
        }
        Mock Import-Module {} -ModuleName RollbackManager -ParameterFilter { "$Name" -like '*InstallationEngine.psm1' }
        $state = {
            @{ SessionId = 'fixture'; StartTime = $null; InstalledApps = @(
                    @{ AppName = '.NET Desktop Runtime 10'; Method = 'Winget'; Identifier = 'Microsoft.DotNet.DesktopRuntime.10'; InstalledAt = $null }
                )
            }
        }
        Mock Get-RollbackState $state -ModuleName InstallationOrchestrator
        Mock Get-RollbackState $state -ModuleName RollbackManager
        Mock Remove-RollbackEntry {} -ModuleName InstallationOrchestrator
        Mock Get-RunnableWinGet {
            [pscustomobject]@{ Program = 'winget'; Refusal = $null; ScopeArguments = @() }
        } -ModuleName InstallationOrchestrator
        Mock Invoke-NativeCommandUtf8 { [pscustomobject]@{ ExitCode = 0 } } -ModuleName InstallationOrchestrator

        (Get-RollbackSummary).RollbackableCount | Should -Be 1
        (Invoke-Rollback -Force).RolledBack | Should -Be @('.NET Desktop Runtime 10')
    }
}

Describe 'Rollback result of a kept runtime' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Modules\RollbackManager.psm1') -Force
        Import-Module (Join-Path $root 'Modules\StateManager.psm1')
        Import-Module (Join-Path $root 'Core\ApiEndpoints.psm1') -Force
    }

    It 'is named by the rollback manager, which counts no failure' {
        Mock Get-RollbackSummary {
            [pscustomobject]@{ TotalApps = 1; Applications = @([pscustomobject]@{ AppName = 'Runtime'; Method = 'Winget'; CanRollback = $false; Kept = $true }) }
        } -ModuleName RollbackManager
        Mock Invoke-Rollback { @{ Success = $true; RolledBack = @(); Failed = @(); Kept = @('Runtime') } } -ModuleName RollbackManager

        $result = Invoke-RollbackWithConfirmation -Force

        $result.Success | Should -BeTrue
        $result.AppsKept | Should -Be @('Runtime')
        $result.Message | Should -BeLike '*Kept: Runtime (other programs may use this runtime)'
    }

    It 'is not counted by the confirmation, which marks it as kept' {
        Mock Get-RollbackState {
            @{ SessionId = 'fixture'; StartTime = $null; InstalledApps = @(
                    @{ AppName = '.NET Desktop Runtime 10'; Method = 'Winget'; Identifier = $null; InstalledAt = $null }
                    @{ AppName = 'Ordinary'; Method = 'Winget'; Identifier = 'Ordinary.Package'; InstalledAt = $null }
                )
            }
        } -ModuleName RollbackManager
        Mock Invoke-Rollback { @{ Success = $true; RolledBack = @(); Failed = @(); Kept = @() } } -ModuleName RollbackManager
        Mock Write-Host {} -ModuleName RollbackManager

        $null = Invoke-RollbackWithConfirmation -Force

        foreach ($line in 'Applications to rollback: 1', '  - Ordinary (Winget)',
            '  - .NET Desktop Runtime 10 (Winget): kept, other programs may use this runtime') {
            Should -Invoke Write-Host -ModuleName RollbackManager -Times 1 -Exactly -ParameterFilter { $Object -eq $line }
        }
    }

    It 'is passed on by the API' {
        InModuleScope ApiEndpoints {
            function script:Get-RollbackSummary { }
            function script:Invoke-RollbackWithConfirmation { param([switch]$Force) }
        }
        Mock Import-Module {} -ModuleName ApiEndpoints
        Mock Test-ApiRequestBody { [pscustomobject]@{ IsValid = $true } } -ModuleName ApiEndpoints
        Mock Get-RollbackSummary { [pscustomobject]@{ TotalApps = 1 } } -ModuleName ApiEndpoints
        Mock Invoke-RollbackWithConfirmation {
            [pscustomobject]@{ Success = $true; Message = ''; AppsRolledBack = 0; AppsKept = @('Runtime'); Errors = @() }
        } -ModuleName ApiEndpoints

        $result = Start-RollbackHandler -Context @{ Body = [pscustomobject]@{ force = $true } }

        $result.success | Should -BeTrue
        $result.appsKept | Should -Be @('Runtime')
    }
}
