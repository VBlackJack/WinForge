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

# A second definition of a function replaces the first one without a word, as a merge can leave it.
# The files are only parsed, never run.

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent

    function script:Get-CheckedScript {
        <# Returns every module below Core and Modules, and the deployment script. #>
        param([Parameter(Mandatory)][string]$Root)

        foreach ($folder in 'Core', 'Modules') {
            Get-ChildItem -Path (Join-Path $Root $folder) -Filter '*.psm1' -File -Recurse | ForEach-Object FullName
        }
        Join-Path $Root 'Deploy-Win11Environment.ps1'
    }

    function script:Get-DuplicateFunction {
        <# Returns 'file: function' for each name that the script itself defines more than once. #>
        param([Parameter(Mandatory)][string[]]$Path)

        foreach ($file in $Path) {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
            # A file that does not parse would pass unread
            if ($errors) { throw "$file does not parse: $($errors[0].Message)" }

            $names = foreach ($block in $ast.BeginBlock, $ast.ProcessBlock, $ast.EndBlock) {
                if ($null -eq $block) { continue }
                foreach ($statement in $block.Statements) {
                    if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        $statement.Name -replace '^(global|local|private|script):', ''
                    }
                }
            }

            # Group-Object ignores the case, as PowerShell does for function names
            $names | Group-Object | Where-Object Count -gt 1 | ForEach-Object { "${file}: $($_.Name)" }
        }
    }
}

Describe 'Function definitions' {
    It 'defines no function twice at the top level of a script' {
        $files = @(script:Get-CheckedScript -Root $script:Root)

        $files.Count | Should -BeGreaterThan 1
        @(script:Get-DuplicateFunction -Path $files) -join [Environment]::NewLine | Should -BeNullOrEmpty
    }

    It 'sees a function defined twice in a file of a subfolder' {
        $root = Join-Path $TestDrive 'planted'
        $folder = Join-Path $root 'Modules\Nested'
        $null = New-Item -ItemType Directory -Path $folder, (Join-Path $root 'Core') -Force
        $planted = Join-Path $folder 'Planted.psm1'
        Set-Content -LiteralPath $planted -Encoding Ascii -Value @(
            'function Get-Twice { 1 }'
            'function script:get-twice { 2 }'
            'function Get-Once { function Get-Once { 3 } }'
        )
        Set-Content -LiteralPath (Join-Path $root 'Deploy-Win11Environment.ps1') -Encoding Ascii -Value 'function Get-Once { 4 }'

        $duplicates = @(script:Get-DuplicateFunction -Path @(script:Get-CheckedScript -Root $root))

        $duplicates.Count | Should -Be 1
        $duplicates[0] | Should -BeLike '*Planted.psm1: Get-Twice'
    }
}
