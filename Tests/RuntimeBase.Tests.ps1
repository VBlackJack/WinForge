<#
.SYNOPSIS
    Pester tests for the runtime base: which runtimes are installed, and when.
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
    $script:RepositoryRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:RepositoryRoot 'Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    $databasePath = Join-Path $script:RepositoryRoot 'Apps\Database\applications.json'
    $script:Catalogue = Get-Content -LiteralPath $databasePath -Raw -Encoding UTF8 | ConvertFrom-Json
}

Describe 'Runtime base in the catalogue' {
    BeforeAll {
        $script:Runtimes = @($script:Catalogue.Applications.PSObject.Properties |
            Where-Object { @($_.Value.Tags) -contains 'runtime-base' })
    }

    It 'holds the runtimes a fresh PC may need' {
        @($script:Runtimes.Name | Sort-Object) -join ',' | Should -Be (@(
                'DotNetDesktopRuntime10', 'DotNetDesktopRuntime11', 'DotNetDesktopRuntime8',
                'DotNetDesktopRuntime9', 'TemurinJRE21', 'VCRedist', 'VCRedist2015x86') -join ',')
    }

    It 'ticks .NET Desktop 10 and both Visual C++ packages by default' {
        @($script:Runtimes | Where-Object { $_.Value.DefaultRequired } | ForEach-Object { $_.Name } | Sort-Object) -join ',' |
            Should -Be 'DotNetDesktopRuntime10,VCRedist,VCRedist2015x86'
    }

    It 'dates the end of support of every .NET entry' {
        $expected = @{
            DotNetDesktopRuntime8  = '2026-11-10'
            DotNetDesktopRuntime9  = '2026-11-10'
            DotNetDesktopRuntime10 = '2028-11-14'
            DotNetDesktopRuntime11 = '2028-11-14'
        }
        foreach ($id in $expected.Keys) {
            $script:Catalogue.Applications.$id.EndOfSupport | Should -Be $expected[$id] -Because $id
        }
    }

    It 'gives every entry a WinGet id and a detection rule' {
        foreach ($runtime in $script:Runtimes) {
            $runtime.Value.Sources.Winget | Should -Not -BeNullOrEmpty -Because $runtime.Name
            $runtime.Value.Detection.Method | Should -Not -BeNullOrEmpty -Because $runtime.Name
        }
    }

    It 'does not take a Java runtime for the development kit' {
        # A JRE ships java but no compiler: only javac proves the JDK. -J-version prints the JVM banner.
        $jdk = $script:Catalogue.Applications.AdoptOpenJDK.Detection
        $jre = $script:Catalogue.Applications.TemurinJRE21.Detection
        $jdk.Command | Should -Be 'javac -J-version'
        $jre.Command | Should -Be 'java -version'
        $allowlist = Get-Content -LiteralPath (Join-Path $script:RepositoryRoot 'Config\detection-allowlist.json') -Raw |
            ConvertFrom-Json
        $allowlist.allowedExecutables | Should -Contain 'javac'
        $allowlist.allowedArguments | Should -Contain '-J-version'
    }

    It 'declares EndOfSupport in the database schema' {
        $schemaPath = Join-Path $script:RepositoryRoot 'Schemas\applications-database.schema.json'
        $schema = Get-Content -LiteralPath $schemaPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $schema.'$defs'.Application.properties.PSObject.Properties.Name | Should -Contain 'EndOfSupport'
    }
}

Describe 'Install-DotNetRuntime' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
        # The Chocolatey of the machine must not decide what these tests see.
        Mock Get-RunnableChocolatey {
            [pscustomobject]@{ Program = 'C:\FixedChocolatey\bin\choco.exe'; Refusal = $null }
        } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess {
            [void]$script:Calls.Add("$FilePath $($ArgumentList -join ' ')")
            $true
        } -ModuleName Prerequisites
    }

    It 'installs only the supported default .NET runtime' {
        Install-DotNetRuntime -Today ([datetime]'2027-01-01') | Should -BeTrue

        $script:Calls.Count | Should -Be 1
        $script:Calls[0] | Should -BeLike 'winget install --id Microsoft.DotNet.DesktopRuntime.10 *'
    }

    It 'falls back to the Chocolatey id of the catalogue' {
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites

        Install-DotNetRuntime -Today ([datetime]'2027-01-01') | Should -BeTrue

        $script:Calls.Count | Should -Be 1
        $script:Calls[0] | Should -BeLike 'C:\FixedChocolatey\bin\choco.exe install dotnet-10.0-desktopruntime *'
    }

    It 'calls no Chocolatey that may not be run and reports the runtime as failed' {
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey {
            [pscustomobject]@{ Program = $null; Refusal = 'refused' }
        } -ModuleName Prerequisites

        Install-DotNetRuntime -Today ([datetime]'2027-01-01') | Should -BeFalse

        $script:Calls.Count | Should -Be 0
        Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' }
    }

    It 'keeps a runtime on its last day of support' {
        Install-DotNetRuntime -Today ([datetime]'2028-11-14T18:00:00') | Should -BeTrue
        $script:Calls.Count | Should -Be 1
    }

    It 'installs nothing and says so once support has ended' {
        Install-DotNetRuntime -Today ([datetime]'2028-11-15') | Should -BeFalse
        $script:Calls.Count | Should -Be 0
    }

    It 'reports a runtime that no package manager installed' {
        Mock Invoke-ExternalProcess { $false } -ModuleName Prerequisites
        Install-DotNetRuntime -Today ([datetime]'2027-01-01') | Should -BeFalse
    }
}

Describe 'Tools only' {
    BeforeEach {
        Mock Write-Status { } -ModuleName Prerequisites
        Mock Write-Host { } -ModuleName Prerequisites
        Mock Invoke-EnvironmentRefresh { } -ModuleName Prerequisites
        Mock Test-Prerequisites { [ordered]@{ PowerShell7 = @{ Installed = $true; Version = '7' } } } -ModuleName Prerequisites
        foreach ($name in 'Install-Chocolatey', 'Install-PowerShell7', 'Install-DotNetRuntime', 'Install-VCRedist', 'Install-JavaRuntime') {
            Mock $name { $true } -ModuleName Prerequisites
        }
    }

    It 'installs Chocolatey and PowerShell 7 and no runtime' {
        $result = Start-PrerequisitesInstallation -ToolsOnly

        @($result.FailedSteps).Count | Should -Be 0
        Should -Invoke Install-Chocolatey -ModuleName Prerequisites -Times 1 -Exactly
        Should -Invoke Install-PowerShell7 -ModuleName Prerequisites -Times 1 -Exactly
        foreach ($name in 'Install-DotNetRuntime', 'Install-VCRedist', 'Install-JavaRuntime') {
            Should -Invoke $name -ModuleName Prerequisites -Times 0 -Exactly
        }
    }

    It 'keeps installing the runtimes in an unattended run' {
        $null = Start-PrerequisitesInstallation

        foreach ($name in 'Install-DotNetRuntime', 'Install-VCRedist', 'Install-JavaRuntime') {
            Should -Invoke $name -ModuleName Prerequisites -Times 1 -Exactly
        }
    }
}

Describe 'End of support in the catalogue lint' {
    BeforeAll {
        . (Join-Path $script:RepositoryRoot 'Tools\Test-CatalogFreshness.ps1')

        function Get-EndOfSupportFinding {
            param([string]$EndOfSupport, [datetime]$Today, [bool]$Default = $true)

            $entry = [pscustomobject]@{
                AppId           = 'Runtime'
                Sources         = [pscustomobject]@{ Winget = 'Vendor.Runtime' }
                DefaultRequired = $Default
                EndOfSupport    = $EndOfSupport
            }
            @(Invoke-SchemaLint -Applications @($entry) -Today $Today |
                    Where-Object { $_.Reason -like 'end-of-support*' })
        }
    }

    It 'is silent more than 90 days before the end' {
        Get-EndOfSupportFinding -EndOfSupport '2027-06-30' -Today ([datetime]'2027-03-31') | Should -BeNullOrEmpty
    }

    It 'warns within 90 days of the end' {
        (Get-EndOfSupportFinding -EndOfSupport '2027-06-30' -Today ([datetime]'2027-04-01')).Reason |
            Should -Be 'end-of-support-near'
    }

    It 'warns past the end' {
        (Get-EndOfSupportFinding -EndOfSupport '2027-06-30' -Today ([datetime]'2027-07-01')).Reason |
            Should -Be 'end-of-support-passed'
    }

    It 'says nothing of an entry that is not installed by default' {
        Get-EndOfSupportFinding -EndOfSupport '2026-01-01' -Today ([datetime]'2027-01-01') -Default $false |
            Should -BeNullOrEmpty
    }
}
