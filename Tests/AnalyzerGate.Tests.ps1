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

# Guards the exit code of the static analysis step.

BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent
}

Describe 'Static analysis gate' {
    BeforeAll {
        # Run a copy of the script against a throwaway tree holding one analyzer error.
        $script:Tree = Join-Path $TestDrive 'tree'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Tree 'Tools') -Force
        Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'Tools\Invoke-PSScriptAnalyzer.ps1') -Destination (Join-Path $script:Tree 'Tools')
    }

    It 'exits non-zero on an error-severity finding at the default severity' -Skip:(-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
        Set-Content -LiteralPath (Join-Path $script:Tree 'bad.ps1') -Value '$secret = ConvertTo-SecureString ''x'' -AsPlainText -Force' -Encoding ASCII
        $shell = (Get-Process -Id $PID).Path
        $null = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $script:Tree 'Tools\Invoke-PSScriptAnalyzer.ps1')
        $LASTEXITCODE | Should -Be 1
    }

    It 'exits non-zero when a file cannot be analyzed' {
        # A stand-in module makes every analysis throw, whatever version is installed.
        $modulePath = Join-Path $TestDrive 'modules'
        $moduleRoot = Join-Path $modulePath 'PSScriptAnalyzer'
        $null = New-Item -ItemType Directory -Path $moduleRoot -Force
        Set-Content -LiteralPath (Join-Path $moduleRoot 'PSScriptAnalyzer.psm1') -Value 'function Invoke-ScriptAnalyzer { throw ''stand-in failure'' }' -Encoding ASCII
        New-ModuleManifest -Path (Join-Path $moduleRoot 'PSScriptAnalyzer.psd1') -RootModule 'PSScriptAnalyzer.psm1' -ModuleVersion '99.0.0' -FunctionsToExport 'Invoke-ScriptAnalyzer'
        Set-Content -LiteralPath (Join-Path $script:Tree 'good.ps1') -Value '''fine''' -Encoding ASCII
        $shell = (Get-Process -Id $PID).Path
        $previousModulePath = $env:PSModulePath
        try {
            $env:PSModulePath = $modulePath + [IO.Path]::PathSeparator + $previousModulePath
            $output = (& $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $script:Tree 'Tools\Invoke-PSScriptAnalyzer.ps1') -RequiredVersion '99.0.0') -join "`n"
        } finally {
            $env:PSModulePath = $previousModulePath
        }
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'not analyzed: .*good\.ps1'
    }

    It 'makes Run-All-Checks count an analyzer failure' {
        $runner = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Run-All-Checks.ps1') -Raw -Encoding UTF8
        $runner | Should -Match '& \$analyze; if \(\$LASTEXITCODE -ne 0\) \{ throw'
    }
}
