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

Describe 'Literal localization keys' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        $files = @(Get-ChildItem -Path "$root\Core", "$root\Modules", "$root\Tools" -Recurse -Include '*.ps1', '*.psm1') +
            @(Get-Item -LiteralPath "$root\Deploy-Win11Environment.ps1")
        $commands = 'Get-LogString', 'Get-LocalizedString'
        $script:Scanned = $files
        $script:Used = @{}
        foreach ($file in $files) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $calls = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($call in $calls | Where-Object { $commands -contains $_.GetCommandName() }) {
                $elements = $call.CommandElements
                $key = $null
                for ($index = 1; $index -lt $elements.Count; $index++) {
                    if ($elements[$index] -is [System.Management.Automation.Language.CommandParameterAst] -and
                        $elements[$index].ParameterName -eq 'Key') {
                        $key = $elements[$index + 1]
                    }
                }
                if (-not $key -and $elements.Count -gt 1) { $key = $elements[1] }
                if ($key -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    $script:Used[$key.Value] = "$($file.Name):$($key.Extent.StartLineNumber)"
                }
            }
        }
    }

    It 'Reaches the deploy script and files in Core, Modules and Tools' {
        foreach ($folder in 'Core', 'Modules', 'Tools') {
            @($script:Scanned | Where-Object { $_.Directory.Name -eq $folder }).Count | Should -BeGreaterThan 0 -Because $folder
        }
        @($script:Used.Values) -match '^Deploy-Win11Environment\.ps1:' | Should -Not -BeNullOrEmpty
    }

    It 'Has a text in <Language> for every key' -ForEach @(@{ Language = 'en' }, @{ Language = 'fr' }) {
        $path = Join-Path $PSScriptRoot "..\Config\Locales\$Language.json"
        $locale = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $missing = foreach ($key in $script:Used.Keys | Sort-Object) {
            $node = $locale
            foreach ($part in $key.Split('.')) {
                $node = if ($node -and $node.PSObject.Properties[$part]) { $node.$part } else { $null }
            }
            if ($node -isnot [string]) { "$key ($($script:Used[$key]))" }
        }

        @($missing) | Should -BeNullOrEmpty
    }
}
