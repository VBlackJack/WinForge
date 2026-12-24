#Requires -Version 5.1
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

<#
.SYNOPSIS
    Generates the application list used by the profile creator wizard.
.DESCRIPTION
    Writes Tools/applications-data.js from the Applications object of
    Apps/Database/applications.json. The JSON text is minified as is, so the
    output does not depend on the PowerShell edition that runs the script.
    The list of removed applications follows it, so that the wizard can say why an
    imported profile names one.
.PARAMETER DatabasePath
    Application database to read.
.PARAMETER RemovedPath
    List of removed applications; skipped when the file is absent.
.PARAMETER OutputPath
    JavaScript file to write.
.EXAMPLE
    .\Tools\Update-WizardCatalogue.ps1
.NOTES
    Exit codes: 0 success, 1 failure (terminating error).
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [string]$DatabasePath,

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [string]$RemovedPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Variable name that Tools/ProfileCreator.html reads.
$wizardVariable = 'WINFORGE_APPS'
$removedVariable = 'WINFORGE_REMOVED'

# $PSScriptRoot is empty in parameter defaults under Windows PowerShell 5.1.
if (-not $DatabasePath) {
    $DatabasePath = Join-Path $PSScriptRoot '..\Apps\Database\applications.json'
}
if (-not $RemovedPath) {
    $RemovedPath = Join-Path $PSScriptRoot '..\Config\removed-applications.json'
}
if (-not $OutputPath) {
    $OutputPath = Join-Path $PSScriptRoot 'applications-data.js'
}

# Written by hand: ConvertTo-Json does not escape alike in both PowerShell editions
function ConvertTo-JsonString {
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Value)

    $escaped = [regex]::Replace($Value, '[\x00-\x1F"\\<>&]', { param($match) '\u{0:x4}' -f [int][char]$match.Value })
    return '"' + $escaped + '"'
}

# Serialises the removed list again from its data; throws when it is not the expected one
function ConvertTo-RemovedJson {
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $text = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).ProviderPath, [System.Text.Encoding]::UTF8)
    $applications = ($text | ConvertFrom-Json).applications
    if ($applications -isnot [System.Management.Automation.PSCustomObject]) {
        throw 'No applications object'
    }

    $entries = foreach ($property in $applications.PSObject.Properties) {
        $fields = foreach ($field in 'name', 'reason', 'replacement') {
            $value = $property.Value.PSObject.Properties[$field]
            if ($value -and $value.Value) {
                "$(ConvertTo-JsonString $field):$(ConvertTo-JsonString $value.Value)"
            }
            elseif ($field -ne 'replacement') {
                throw "No $field for $($property.Name)"
            }
        }
        "$(ConvertTo-JsonString $property.Name):{$($fields -join ',')}"
    }
    return '{"applications":{' + (@($entries) -join ',') + '}}'
}

$json = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $DatabasePath).ProviderPath, [System.Text.Encoding]::UTF8)

# Strings are matched first so that braces and blanks inside them are left alone.
$tokens = [regex]::Matches($json, '"(?:[^"\\]|\\.)*"|[{}]|[^"{}\s]+')

$builder = New-Object System.Text.StringBuilder
$depth = 0
$found = $false
$complete = $false
$objectDepth = 0

foreach ($match in $tokens) {
    $token = $match.Value
    if ($token -ceq '{') {
        $depth++
    }

    if ($found) {
        if ($objectDepth -eq 0 -and $token -ceq '{') {
            $objectDepth = $depth
        }
        if ($objectDepth -gt 0) {
            [void]$builder.Append($token)
            if ($token -ceq '}' -and $depth -eq $objectDepth) {
                $complete = $true
                break
            }
        }
    }
    elseif ($depth -eq 1 -and $token -ceq '"Applications"') {
        $found = $true
    }

    if ($token -ceq '}') {
        $depth--
    }
}

if (-not $complete) {
    throw "No complete Applications object in $DatabasePath"
}

$content = "const $wizardVariable = $($builder.ToString());`n"

# A list that cannot be read must not break the script, and with it the application list
if (Test-Path -LiteralPath $RemovedPath -PathType Leaf) {
    try {
        $content += "const $removedVariable = $(ConvertTo-RemovedJson -Path $RemovedPath);`n"
    }
    catch {
        Write-Warning "$removedVariable left out, $RemovedPath cannot be read: $($_.Exception.Message)"
    }
}

if ($PSCmdlet.ShouldProcess($OutputPath, 'Write the wizard application list')) {
    $fullOutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    [System.IO.File]::WriteAllText($fullOutputPath, $content, (New-Object System.Text.UTF8Encoding($false)))
}
