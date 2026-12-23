<#
.SYNOPSIS
    Pester tests for what the deployment script keeps once it has loaded its modules.

.DESCRIPTION
    A module that imports a shared module with -Force takes it away from the session. Each
    scenario loads, in a child process, what Deploy-Win11Environment.ps1 loads, in its order,
    then runs its source validation block. Nothing is installed and no request leaves the PC:
    Invoke-WebRequest is replaced, and the applications only have a direct URL.

.NOTES
    Author: Julien Bombled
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

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    $script:Engine = (Get-Process -Id $PID).Path

    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $script:Root 'Deploy-Win11Environment.ps1'), [ref]$null, [ref]$null)

    # The modules the script loads, in its order
    $script:Required = @([regex]::Matches($ast.Extent.Text, "@\{ Name = '\w+'; Path = '([^']+)' \}") |
            ForEach-Object { $_.Groups[1].Value })
    $script:Block = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
            $node.Clauses[0].Item1.Extent.Text -eq '$ValidateSources -or $RepairSources'
        }, $true).Extent.Text

    function script:Invoke-AfterDeploymentLoad {
        param([string]$Scenario)

        $imports = @($script:Required | ForEach-Object {
                "Import-Module -Name '$script:Root\$_' -Force -Global -WarningAction SilentlyContinue"
            }) -join "`n"
        $header = @"
`$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
`$env:LOCALAPPDATA = '$TestDrive'
Import-Module -Name '$script:Root\Core\Localization.psm1' -Force
$imports

function Get-LoadedFunctionName {
    foreach (`$module in Get-Module) {
        foreach (`$name in `$module.ExportedFunctions.Keys) { if (Test-Path "function:`$name") { `$name } }
    }
}
"@
        $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).ps1"
        Set-Content -LiteralPath $path -Value "$header`n$Scenario" -Encoding UTF8
        $output = & $script:Engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $path 2>&1
        return ($output | Out-String).Trim()
    }
}

Describe 'What the deployment script keeps after loading the source health check' {
    It 'reads the modules and the block from the script' {
        $script:Required.Count | Should -BeGreaterThan 3
        $script:Block | Should -BeLike '*Test-SourceHealth*'
    }

    It 'loses no function, neither the script nor the loaded modules' {
        $scenario = @"
`$before = @(Get-LoadedFunctionName)
Import-Module -Name '$script:Root\Modules\SourceHealthCheck.psm1' -Force -Global
'lost=' + (@(`$before | Where-Object { -not (Test-Path "function:`$_") }) -join ',')
'strings=' + [bool]((Get-Command Get-LocalizedString, Get-LogString -ErrorAction SilentlyContinue).Count -eq 2)
'profile=' + (& (Get-Module ProfileManager) { [bool](Get-Command Get-ApplicationById -ErrorAction SilentlyContinue) })
"@

        $output = script:Invoke-AfterDeploymentLoad $scenario

        $output | Should -Match '(?m)^lost=\r?$'
        $output | Should -Match 'strings=True'
        $output | Should -Match 'profile=True'
    }

    It 'runs the source validation block of -ValidateSources to its end' {
        $scenario = @"
function global:Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200 } }
function Write-Log { param([string]`$Message, [string]`$Level) "log[`$Level] `$Message" }
`$script:ScriptRoot = '$script:Root'
`$ValidateSources = `$true
`$RepairSources = `$false
`$applications = @([pscustomobject]@{ Name = 'Fixture'; Sources = [pscustomobject]@{ Winget = `$null; Chocolatey = `$null; Store = `$null; DirectUrl = 'https://example.invalid/setup.exe' } }, [pscustomobject]@{ Name = 'Partial'; Sources = [pscustomobject]@{ DirectUrl = 'https://example.invalid/other.exe' } })
$script:Block
'completed=' + (Get-LocalizedString -Key 'deploy.validation_complete')
'@@' + @(`$healthResults)[0].Sources['DirectUrl'].Status
'partial=' + @(`$healthResults)[1].TotalSourceCount
"@

        $output = script:Invoke-AfterDeploymentLoad $scenario

        $output | Should -Match 'completed=\S'
        $output | Should -Match '@@OK'
        $output | Should -Match 'partial=1'
    }
}
