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

# Guards the CI workflow files (read as text) and executes the coverage gate steps.

BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent
    $workflowRoot = Join-Path $script:RepoRoot '.github\workflows'
    $script:Ci = @(Get-Content -LiteralPath (Join-Path $workflowRoot 'ci.yml') -Encoding UTF8)
    $script:Weekly = @(Get-Content -LiteralPath (Join-Path $workflowRoot 'weekly-security.yml') -Encoding UTF8)
    $script:Freshness = Get-Content -LiteralPath (Join-Path $workflowRoot 'catalog-freshness.yml') -Raw -Encoding UTF8

    function script:Get-WorkflowStep {
        param([string]$Name)
        $start = -1
        for ($i = 0; $i -lt $script:Ci.Count; $i++) {
            if ($script:Ci[$i] -ceq "      - name: $Name") { $start = $i; break }
        }
        if ($start -lt 0) { throw "Step not found: $Name" }
        $lines = @($script:Ci[$start])
        for ($i = $start + 1; $i -lt $script:Ci.Count; $i++) {
            if ($script:Ci[$i] -match '^ {0,6}\S') { break }
            $lines += $script:Ci[$i]
        }
        return ,$lines
    }

    function script:Invoke-StepScript {
        param([string]$Name, [string]$WorkingDirectory)
        $step = script:Get-WorkflowStep -Name $Name
        $runIndex = [array]::IndexOf($step, '        run: |')
        $body = $step[($runIndex + 1)..($step.Count - 1)] | ForEach-Object { $_ -replace '^ {10}', '' }
        $scriptPath = Join-Path $WorkingDirectory 'step.ps1'
        Set-Content -LiteralPath $scriptPath -Value (@('$ErrorActionPreference = ''Stop''') + $body) -Encoding UTF8
        $shell = (Get-Process -Id $PID).Path
        Push-Location -LiteralPath $WorkingDirectory
        try {
            $null = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $scriptPath
            return $LASTEXITCODE
        } finally {
            Pop-Location
        }
    }

    function script:New-CoverageDirectory {
        param([string]$Counters)
        $directory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $directory
        if ($Counters) {
            Set-Content -LiteralPath (Join-Path $directory 'Coverage-Pester.xml') -Value "<report name=`"r`">$Counters</report>" -Encoding UTF8
        }
        return $directory
    }
}

Describe 'CI workflow triggers' {
    It 'keeps the schedule out of ci.yml and exposes workflow_call' {
        @($script:Ci | Where-Object { $_ -match '^\s*schedule:' }).Count | Should -Be 0
        $script:Ci | Should -Contain '  workflow_call:'
        $script:Ci | Should -Contain '  push:'
        $script:Ci | Should -Contain '  pull_request:'
    }

    It 'keeps the required check name <_>' -ForEach @(
        'PSScriptAnalyzer', 'Pester Tests', 'GUI Build & Test (.NET 10)', 'Framework Validation', 'CodeQL Security Analysis'
    ) {
        $script:Ci | Should -Contain "    name: $_"
    }

    It 'runs the weekly checks through ci.yml with the permissions CodeQL needs' {
        $text = $script:Weekly -join "`n"
        $text | Should -Match '(?m)^  schedule:'
        $text | Should -Match '(?m)^  workflow_dispatch:'
        $text | Should -Match 'uses: \./\.github/workflows/ci\.yml'
        foreach ($permission in 'actions: read', 'contents: read', 'security-events: write') {
            $text | Should -Match $permission
        }
    }

    It 'builds a release on push events only' {
        @($script:Ci | Where-Object { $_ -match "^    if: github\.event_name == 'push' && \(" }).Count | Should -Be 1
    }

    It 'never lets a scheduled freshness run reuse cached results' {
        $script:Freshness | Should -Match "(?s)GITHUB_EVENT_NAME -eq 'schedule'\) \{\s+\`$scriptArgs\.CacheTtlHours = 0"
    }

    It 'saves the freshness cache even when the probe step fails' {
        $script:Freshness | Should -Match 'actions/cache/save@'
        $script:Freshness | Should -Match 'if: always\(\) && steps\.cache\.outputs\.cache-hit'
    }
}

Describe 'CI tool versions' {
    It 'installs the pinned PSScriptAnalyzer and ReportGenerator versions' {
        $text = $script:Ci -join "`n"
        $text | Should -Match 'Install-Module -Name PSScriptAnalyzer [^\n]*-RequiredVersion \$version'
        $text | Should -Match 'dotnet-reportgenerator-globaltool --version \$version'
        $pins = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\build-dependencies.json') -Raw | ConvertFrom-Json).Tools
        $pins.PSScriptAnalyzer | Should -Match '^\d+\.\d+\.\d+$'
        $pins.ReportGenerator | Should -Match '^\d+\.\d+\.\d+$'
    }
}

Describe 'Coverage gates' {
    It 'does not let the step "<_>" swallow a failure' -ForEach @('Generate Pester Coverage Report', 'Generate Coverage Report') {
        $step = script:Get-WorkflowStep -Name $_
        ($step -join "`n") | Should -Not -Match 'continue-on-error'
    }

    It 'aligns the local test runner on the CI floor' {
        $runner = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Invoke-Tests.ps1') -Raw -Encoding UTF8
        $runner | Should -Match '\$coverageTargetPercent = 48\b'
    }

    It 'returns <Expected> for Pester coverage counters <Label>' -ForEach @(
        @{ Label = 'above the floor'; Counters = '<counter type="LINE" missed="40" covered="60"/>'; Expected = 0 }
        @{ Label = 'below the floor'; Counters = '<counter type="LINE" missed="60" covered="40"/>'; Expected = 1 }
        @{ Label = 'without a LINE counter'; Counters = '<counter type="METHOD" missed="0" covered="1"/>'; Expected = 1 }
        @{ Label = 'absent (no file)'; Counters = ''; Expected = 1 }
    ) {
        $directory = script:New-CoverageDirectory -Counters $Counters
        script:Invoke-StepScript -Name 'Generate Pester Coverage Report' -WorkingDirectory $directory | Should -Be $Expected
    }

    It 'fails the GUI gate when no coverage file exists' {
        $directory = script:New-CoverageDirectory -Counters ''
        script:Invoke-StepScript -Name 'Generate Coverage Report' -WorkingDirectory $directory | Should -Be 1
    }
}
