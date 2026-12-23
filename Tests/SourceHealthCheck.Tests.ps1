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

# Regression tests for Modules/SourceHealthCheck.psm1.

BeforeAll {
    $repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'Modules\SourceHealthCheck.psm1') -Force
    Import-Module (Join-Path $repoRoot 'Core\FeatureFlags.psm1') -Global
}

Describe 'Repair-AppSources' {
    It 'never turns on the Winget hash mismatch override' {
        $before = Test-FeatureEnabled -FeatureName 'wingetForceOnHashMismatch'
        $before | Should -BeFalse
        $health = @([pscustomobject]@{
            AppName = 'Contoso'; HealthySourceCount = 0; TotalSourceCount = 1
            Sources = @{ Winget = @{ Status = 'FAIL'; Message = 'not found' } }
        })

        $report = Repair-AppSources -HealthResults $health

        Test-FeatureEnabled -FeatureName 'wingetForceOnHashMismatch' | Should -BeFalse
        $report.PSObject.Properties['ForceEnabled'] | Should -BeNullOrEmpty
        @($report.VerifiedUpdated).Count | Should -Be 0
    }
}

Describe 'Source health with a refused choco' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\SourceHealthCheck.psm1') -Force
    }

    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = 'refused: fixture' } } -ModuleName SourceHealthCheck
        Mock Invoke-NativeCommandUtf8 { throw 'nothing may run' } -ModuleName SourceHealthCheck
    }

    It 'skips every Chocolatey source with the refusal, asking once' {
        $apps = 'first', 'second' | ForEach-Object {
            [pscustomobject]@{ Name = $_; Sources = [pscustomobject]@{ Winget = $null; Chocolatey = $_; Store = $null; DirectUrl = $null } }
        }

        $results = @(Test-SourceHealth -Applications $apps -CheckChocolatey)

        foreach ($result in $results) {
            $result.Sources['Chocolatey'].Status | Should -Be 'SKIP'
            $result.Sources['Chocolatey'].Message | Should -Be 'refused: fixture'
        }
        $results.Count | Should -Be 2
        Should -Invoke Get-RunnableChocolatey -ModuleName SourceHealthCheck -Times 1 -Exactly
    }

    It 'does the same for one package checked alone' {
        $result = InModuleScope SourceHealthCheck { Test-ChocolateySource -PackageName 'fixture' }

        $result.Status | Should -Be 'SKIP'
        $result.Message | Should -Be 'refused: fixture'
    }
}
