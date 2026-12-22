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

# The acceptance script only runs inside a VM: only its launcher generator is loaded here.
Describe 'Guest acceptance fake launcher' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\Tools\Test-GuestAcceptance.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
        $script:ParseErrorCount = @($parseErrors).Count
        $definition = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'New-AcceptanceLauncherContent'
            }, $true)
        . ([scriptblock]::Create($definition.Extent.Text))
    }

    It 'parses without error' {
        $script:ParseErrorCount | Should -Be 0
    }

    It 'writes the receipt where the script polls, even when run from a copy elsewhere' {
        $fixture = Join-Path $TestDrive "guest's fixture"
        $engine = Join-Path $TestDrive 'copy\Engine'
        $null = New-Item -ItemType Directory -Force $fixture, $engine
        $receipt = Join-Path $fixture 'system.json'
        $launcher = Join-Path $engine 'Deploy-Win11Environment.ps1'
        New-AcceptanceLauncherContent -ReceiptPath $receipt | Set-Content -LiteralPath $launcher -Encoding UTF8

        & $launcher -ProfileName $launcher

        $actual = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
        $actual.ProfileExists | Should -BeTrue
        $actual.ProfilePath | Should -Be $launcher
        $actual.LauncherDirectory | Should -Be (Get-Item -LiteralPath $engine).FullName
        Join-Path $engine 'system.json' | Should -Not -Exist
    }
}
