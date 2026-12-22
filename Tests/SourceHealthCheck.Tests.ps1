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
