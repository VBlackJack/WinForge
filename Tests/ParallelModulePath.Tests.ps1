#
# Tests for the module path around the parallel parts of a deployment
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
    $script:Repository = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:HostPath = (Get-Process -Id $PID).Path

    # Runs the parallel installation in its own process, with a stand-in installation
    function Invoke-ParallelRun {
        param(
            [Parameter(Mandatory)][string[]]$Names,
            [Parameter(Mandatory)][int]$MaxParallel
        )

        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $fixture 'Modules')

        # Workers import this file in place of the orchestrator
        Set-Content -LiteralPath (Join-Path $fixture 'Modules\InstallationOrchestrator.psm1') -Value @'
function Install-Application {
    param($Application, [switch]$Force, [switch]$ForceUpdate)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        # No sleep: another path may last only a few milliseconds
        $null = $seen.Add($env:PSModulePath)
    } while ($watch.ElapsedMilliseconds -lt 100)
    if ($Application.Name -like 'Broken*') {
        $env:PSModulePath = 'ChangedByTheInstallation'
        throw "stand-in failure of $($Application.Name)"
    }
    @{ ApplicationName = $Application.Name; Success = $true; Seen = @($seen) }
}
'@

        Set-Content -LiteralPath (Join-Path $fixture 'run.ps1') -Value @'
param($Repository, $Fixture, $Names, [int]$MaxParallel)
$ErrorActionPreference = 'Stop'
Import-Module -Name (Join-Path $Repository 'Modules\InstallationOrchestrator.psm1')
$module = (Get-Command -Name Install-ApplicationsParallel).Module
& $module { param($Path) $script:RepositoryRoot = $Path } $Fixture

$machinePath = [string]::Join(';', [string[]]@(
        (Join-Path $PSHOME 'Modules')
        (Join-Path $env:ProgramFiles 'PowerShell\Modules')
    ))
$env:PSModulePath = $machinePath
$null = 1 | ForEach-Object -Parallel { $_ }
$openingChangesPath = $env:PSModulePath -cne $machinePath
$env:PSModulePath = $machinePath

$applications = @($Names -split ',' | ForEach-Object { [pscustomobject]@{ Name = $_; Priority = 1 } })
$watch = [System.Diagnostics.Stopwatch]::StartNew()
$results = @(Install-ApplicationsParallel -Applications $applications -MaxParallel $MaxParallel)
$watch.Stop()

[pscustomobject]@{
    OpeningChangesPath = $openingChangesPath
    Before             = $machinePath
    After              = $env:PSModulePath
    Milliseconds       = $watch.ElapsedMilliseconds
    LimitMilliseconds  = & $module { $script:ParallelWorkerOpenTimeoutMs }
    Results            = $results
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Fixture 'report.json') -Encoding UTF8
'@

        $output = & $script:HostPath -NoProfile -NonInteractive -File (Join-Path $fixture 'run.ps1') `
            -Repository $script:Repository -Fixture $fixture -Names ($Names -join ',') -MaxParallel $MaxParallel 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output | Out-String)
        Get-Content -LiteralPath (Join-Path $fixture 'report.json') -Raw | ConvertFrom-Json
    }

    # Every module path that an installation saw, other than the one of the caller
    function Get-OtherPath {
        param([Parameter(Mandatory)]$Report)

        @($Report.Results | Where-Object { $_.Success } | ForEach-Object { $_.Seen }) |
            Where-Object { $_ -cne $Report.Before }
    }
}

Describe 'Module path during a parallel installation' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
    It 'keeps the path of the caller in every worker and after the call' {
        # Enough workers for the last ones to open while the first ones already install
        $names = 1..20 | ForEach-Object { "App$_" }

        $report = Invoke-ParallelRun -Names $names -MaxParallel 10

        $report.OpeningChangesPath | Should -BeTrue -Because 'the test needs a host that rewrites the path'
        @($report.Results).Count | Should -Be 20
        @($report.Results | Where-Object { $_.Success }).Count | Should -Be 20
        Get-OtherPath -Report $report | Should -BeNullOrEmpty
        $report.After | Should -BeExactly $report.Before
    }

    It 'does not wait for workers that will never open (<Count> applications, <Workers> workers)' -ForEach @(
        @{ Count = 1; Workers = 5 }
        @{ Count = 2; Workers = 6 }
    ) {
        $names = 1..$Count | ForEach-Object { "App$_" }

        $report = Invoke-ParallelRun -Names $names -MaxParallel $Workers

        @($report.Results | Where-Object { $_.Success }).Count | Should -Be $Count
        Get-OtherPath -Report $report | Should -BeNullOrEmpty
        $report.After | Should -BeExactly $report.Before
        $report.Milliseconds | Should -BeLessThan $report.LimitMilliseconds
    }

    It 'gives the path back when an installation fails after changing it' {
        $report = Invoke-ParallelRun -Names 'App1', 'Broken', 'App2', 'App3' -MaxParallel 4

        @($report.Results).Count | Should -Be 4
        $failed = @($report.Results | Where-Object { -not $_.Success })
        $failed.Count | Should -Be 1
        $failed[0].ApplicationName | Should -BeExactly 'Broken'
        $failed[0].Message | Should -BeLike '*stand-in failure of Broken*'
        $report.After | Should -BeExactly $report.Before
    }
}

Describe 'Module path and the list of installed programs' {
    BeforeAll {
        Import-Module -Name (Join-Path $script:Repository 'Modules\ApplicationDetection.psm1') -Force

        $script:FixtureKey = "HKCU:\Software\WinForgeTests-$([guid]::NewGuid().ToString('N'))"
        $script:Folders = @{
            UninstallX64         = "$script:FixtureKey\X64"
            UninstallX86         = "$script:FixtureKey\X86"
            UninstallCurrentUser = "$script:FixtureKey\Absent"
        }
        $entries = @(
            @{ Folder = 'X64'; Key = 'a-nameless'; Values = @{ DisplayVersion = '0.1' } }
            @{ Folder = 'X64'; Key = 'b-first'; Values = @{ DisplayName = 'Twice'; DisplayVersion = '1.0'; Publisher = 'One' } }
            @{ Folder = 'X64'; Key = 'c-second'; Values = @{ DisplayName = 'twice'; DisplayVersion = '2.0' } }
            @{ Folder = 'X64'; Key = 'd-versionless'; Values = @{ DisplayName = 'No Version'; InstallLocation = 'C:\Fixture' } }
            @{ Folder = 'X86'; Key = 'e-again'; Values = @{ DisplayName = 'Twice'; DisplayVersion = '3.0' } }
            @{ Folder = 'X86'; Key = 'f-other'; Values = @{ DisplayName = 'Other'; Publisher = 'Two' } }
        )
        foreach ($entry in $entries) {
            $path = "$script:FixtureKey\$($entry.Folder)\$($entry.Key)"
            $null = New-Item -Path $path -Force
            foreach ($value in $entry.Values.GetEnumerator()) {
                $null = New-ItemProperty -LiteralPath $path -Name $value.Key -Value $value.Value
            }
        }

        Mock Get-RegistryPath { $script:Folders[$PathKey] } -ModuleName ApplicationDetection
    }

    AfterAll {
        if ($script:FixtureKey -and (Test-Path -LiteralPath $script:FixtureKey)) {
            Remove-Item -LiteralPath $script:FixtureKey -Recurse -Force
        }
    }

    It 'leaves the module path as it was' {
        $former = $env:PSModulePath
        try {
            $env:PSModulePath = Join-Path $PSHOME 'Modules'
            Clear-RegistryAppsCache

            $null = Get-RegistryInstalledApp -AppName 'Other'

            $env:PSModulePath | Should -BeExactly (Join-Path $PSHOME 'Modules')
        } finally {
            $env:PSModulePath = $former
        }
    }

    It 'gives the same entries as a plain reading of the registry' {
        $expected = @{}
        foreach ($pathKey in 'UninstallX64', 'UninstallX86', 'UninstallCurrentUser') {
            foreach ($entry in Get-ItemProperty -Path "$($script:Folders[$pathKey])\*" -ErrorAction SilentlyContinue) {
                $values = @{}
                foreach ($property in $entry.PSObject.Properties) { $values[$property.Name] = $property.Value }
                if (-not $values['DisplayName']) { continue }
                $key = $values['DisplayName'].ToLowerInvariant()
                if (-not $expected.ContainsKey($key)) {
                    $expected[$key] = @($values['DisplayName'], $values['DisplayVersion'], $values['Publisher'], $values['InstallLocation'])
                }
            }
        }
        Clear-RegistryAppsCache
        $null = Get-RegistryInstalledApp -AppName 'Other'

        $actual = InModuleScope ApplicationDetection { $script:RegistryAppsCache }

        @($actual.Keys | Sort-Object) | Should -Be @('no version', 'other', 'twice')
        @($expected.Keys | Sort-Object) | Should -Be @('no version', 'other', 'twice')
        foreach ($key in $expected.Keys) {
            $entry = $actual[$key]
            @($entry.PSObject.Properties.Name) | Should -Be @('DisplayName', 'Version', 'Publisher', 'InstallLocation')
            $read = @($entry.DisplayName, $entry.Version, $entry.Publisher, $entry.InstallLocation)
            for ($index = 0; $index -lt $read.Count; $index++) {
                $read[$index] | Should -BeExactly $expected[$key][$index]
            }
        }
        $actual['twice'].Version | Should -BeExactly '1.0'
        $actual['no version'].Version | Should -BeNullOrEmpty
    }
}

Describe 'Places of a deployment that open a runspace' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
    It 'has no other place than the known ones' {
        $files = @(
            Get-ChildItem -LiteralPath (Join-Path $script:Repository 'Core'), (Join-Path $script:Repository 'Modules') -Recurse -File |
                Where-Object { $_.Extension -in '.ps1', '.psm1' }
            Get-Item -LiteralPath (Join-Path $script:Repository 'Deploy-Win11Environment.ps1')
        )

        $places = foreach ($file in $files) {
            $tree = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $nodes = $tree.FindAll({ param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -or
                    $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]
                }, $true)
            foreach ($node in $nodes) {
                $kind = $null
                if ($node -is [System.Management.Automation.Language.CommandAst]) {
                    $parallel = @($node.CommandElements | Where-Object {
                            $_ -is [System.Management.Automation.Language.CommandParameterAst] -and
                            $_.ParameterName -like 'Pa*' -and 'Parallel' -like "$($_.ParameterName)*"
                        })
                    if ($node.GetCommandName() -in 'ForEach-Object', 'foreach', '%' -and $parallel.Count -gt 0) {
                        $kind = '-Parallel'
                    }
                } elseif ($node.Member.Extent.Text -like 'CreateRunspace*') {
                    $kind = 'CreateRunspace'
                } elseif ($node.Member.Extent.Text -eq 'Create' -and
                    $node.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                    $node.Expression.TypeName.FullName -in 'powershell', 'System.Management.Automation.PowerShell') {
                    $kind = '[powershell]::Create'
                }
                if ($kind) { "$($file.Name): $kind" }
            }
        }

        @($places | Sort-Object) | Should -Be @(
            'InstallationOrchestrator.psm1: -Parallel'
            'PluginSandbox.psm1: [powershell]::Create'
            'PluginSandbox.psm1: CreateRunspace'
        ) -Because ('opening a runspace rewrites the module path of the whole process: ' +
            'a new place a deployment reaches must give the path of the caller back, then be listed here')
    }
}
