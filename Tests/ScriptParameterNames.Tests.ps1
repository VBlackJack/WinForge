<#
.SYNOPSIS
    Checks that the scripts only pass parameters that the product functions declare.
.DESCRIPTION
    An unknown parameter name is a run-time error that no syntax check reports. It
    stopped Deploy-Win11Environment.ps1 on its first localized message.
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
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent

    function script:Get-ScriptAst {
        param([string]$Path)
        $tokens = $null
        $errors = $null
        return [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }

    # Function name -> parameter names of every definition found in the product.
    $script:Declared = @{}
    $script:Sources = @(
        Get-ChildItem -LiteralPath $script:RepoRoot -Filter '*.ps1' -File
        foreach ($folder in 'Core', 'Modules', 'Tools') {
            Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot $folder) -Include '*.ps1', '*.psm1' -File -Recurse
        }
    )
    $script:Asts = @{}
    foreach ($source in $script:Sources) {
        $ast = script:Get-ScriptAst -Path $source.FullName
        $script:Asts[$source.FullName] = $ast
        $definitions = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
        foreach ($definition in $definitions) {
            $name = $definition.Name -replace '^(script|global|local|private):', ''
            if (-not $script:Declared.ContainsKey($name)) { $script:Declared[$name] = @() }
            $parameters = @($definition.Parameters) + @(if ($definition.Body.ParamBlock) { $definition.Body.ParamBlock.Parameters })
            foreach ($parameter in $parameters | Where-Object { $_ }) {
                $script:Declared[$name] += $parameter.Name.VariablePath.UserPath
                foreach ($attribute in $parameter.Attributes) {
                    if ($attribute -is [System.Management.Automation.Language.AttributeAst] -and $attribute.TypeName.Name -eq 'Alias') {
                        $script:Declared[$name] += @($attribute.PositionalArguments | ForEach-Object { $_.Value })
                    }
                }
            }
        }
    }
    $script:CommonParameters = @([System.Management.Automation.PSCmdlet]::CommonParameters) +
        @([System.Management.Automation.PSCmdlet]::OptionalCommonParameters)

    function script:Get-UnknownParameter {
        param($Ast)
        $commands = $Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($command in $commands) {
            $name = $command.GetCommandName()
            if (-not $name -or -not $script:Declared.ContainsKey($name)) { continue }
            $known = @($script:Declared[$name]) + $script:CommonParameters
            foreach ($element in $command.CommandElements) {
                if ($element -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                # PowerShell accepts any unambiguous beginning of a parameter name.
                $used = $element.ParameterName
                if (@($known | Where-Object { $_ -like "$used*" }).Count -eq 0) {
                    "line $($element.Extent.StartLineNumber): $name -$used"
                }
            }
        }
    }
}

Describe 'Parameter names passed to product functions' {
    It 'reports an unknown name and accepts a declared or shortened one' {
        $tokens = $null
        $errors = $null
        $text = "Get-LocalizedString -Key 'a' -Params @{}`nGet-LocalizedString -Key 'a' -Param @{}`nGet-LocalizedString -Key 'a' -Parameters @{} -Verbose"
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
        @(script:Get-UnknownParameter -Ast $ast) | Should -Be @('line 1: Get-LocalizedString -Params')
    }

    It 'covers the deployment script' {
        @($script:Sources | Where-Object { $_.Name -eq 'Deploy-Win11Environment.ps1' }).Count | Should -Be 1
    }

    It 'finds no unknown parameter in any script or module' {
        $findings = foreach ($path in $script:Asts.Keys) {
            foreach ($finding in @(script:Get-UnknownParameter -Ast $script:Asts[$path])) {
                "$(Split-Path $path -Leaf) $finding"
            }
        }
        @($findings) -join "`n" | Should -BeNullOrEmpty
    }
}
