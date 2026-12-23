#
# Tests for the module folders of an elevated deployment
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
    $script:Repository = Join-Path $PSScriptRoot '..'
    $source = Get-Content -LiteralPath (Join-Path $script:Repository 'GUI\WinForge.GUI\Services\PowerShell\PowerShellHost.cs') -Raw
    $match = [regex]::Match($source, 'ModulePathStatement =\s*@"((?:[^"]|"")*)";')
    $match.Success | Should -BeTrue
    $script:Statement = $match.Groups[1].Value.Replace('""', '"')

    # The tests replace the question "is this process elevated" by its answer
    $script:Elevation = '([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
    $script:Statement.Contains($script:Elevation) | Should -BeTrue
    $script:HostPath = (Get-Process -Id $PID).Path

    # A module in a folder of the user, first in the module path
    $script:UserModules = Join-Path $TestDrive 'UserModules'
    $module = Join-Path $script:UserModules 'WinForgeProbeModule'
    New-Item -ItemType Directory -Path $module -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $module 'WinForgeProbeModule.psm1') -Value 'function Get-WinForgeProbe { }'

    function Invoke-Statement {
        param([string]$Statement)

        $child = Join-Path $TestDrive 'statement.ps1'
        Set-Content -LiteralPath $child -Encoding UTF8 -Value @(
            'param($UserModules)'
            'Set-StrictMode -Version Latest'
            '$ErrorActionPreference = ''Stop'''
            '$env:PSModulePath = "$UserModules;$env:PSModulePath"'
            '$before = $env:PSModulePath'
            $Statement
            '"BEFORE=$before"'
            '"AFTER=$env:PSModulePath"'
            '"PROBE=$([bool](Get-Command Get-WinForgeProbe -ErrorAction SilentlyContinue))"'
            '"WINDOWS=$([bool](Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue))"'
        )
        $output = & $script:HostPath -NoProfile -ExecutionPolicy Bypass -File $child $script:UserModules
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
        $result = @{}
        foreach ($line in $output) {
            $name, $value = $line -split '=', 2
            $result[$name] = $value
        }
        $result
    }

    function Get-ExpectedFolder {
        param([switch]$WindowsOnly)

        $programFiles = $env:ProgramW6432
        $windows = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\Modules'
        $own = Join-Path (Split-Path -Parent $script:HostPath) 'Modules'
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            if (-not $WindowsOnly) { Join-Path $programFiles 'PowerShell\Modules' }
            $own
            if (-not $WindowsOnly) { Join-Path $programFiles 'WindowsPowerShell\Modules' }
            $windows
        } else {
            if (-not $WindowsOnly) { Join-Path $programFiles 'WindowsPowerShell\Modules' }
            $own
        }
    }
}

Describe 'Module folders of an elevated session' {
    It 'Keeps the module folders of this PC only, in their order' {
        $result = Invoke-Statement -Statement $script:Statement.Replace($script:Elevation, '$true')

        $result.AFTER | Should -Be (@(Get-ExpectedFolder) -join ';')
        $result.PROBE | Should -Be 'False'
        $result.WINDOWS | Should -Be 'True'
    }

    It 'Leaves the module path of a session that is not elevated' {
        $result = Invoke-Statement -Statement $script:Statement.Replace($script:Elevation, '$false')

        $result.AFTER | Should -Be $result.BEFORE
        $result.PROBE | Should -Be 'True'
    }

    It 'Keeps the modules of PowerShell itself alone when the folders cannot be listed' {
        $result = Invoke-Statement -Statement $script:Statement.Replace($script:Elevation, "`$(throw 'no answer')")

        $result.AFTER | Should -Be (Join-Path (Split-Path -Parent $script:HostPath) 'Modules')
        $result.PROBE | Should -Be 'False'
    }

    It 'Asks whether this very process is elevated' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $elevated = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

        $result = Invoke-Statement -Statement $script:Statement

        $result.PROBE | Should -Be ([string](-not $elevated))
    }

    It 'Does not take Program Files from the environment' {
        $result = Invoke-Statement -Statement ('$env:ProgramFiles = $UserModules; $env:ProgramW6432 = $UserModules; ' +
            $script:Statement.Replace($script:Elevation, '$true'))

        $result.AFTER | Should -Be (@(Get-ExpectedFolder) -join ';')
    }

    It 'Keeps the folders of Windows alone when Program Files cannot be read' {
        $result = Invoke-Statement -Statement $script:Statement.Replace($script:Elevation, '$true').Replace("'ProgramFilesDir'", "'WinForgeNoSuchValue'")

        $result.AFTER | Should -Be (@(Get-ExpectedFolder -WindowsOnly) -join ';')
        $result.PROBE | Should -Be 'False'
    }
}

Describe 'Scripts an administrator runs' {
    BeforeAll {
        function Get-Statement {
            param([string]$Path)

            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
            @($errors).Count | Should -Be 0
            $ast.EndBlock.Statements
        }

        # Runs a copy of a script from a console that has a module folder of the user
        function Invoke-FromConsole {
            param([string]$Script, [string]$Arguments = '')

            $runner = Join-Path $TestDrive 'console.ps1'
            Set-Content -LiteralPath $runner -Encoding UTF8 -Value @(
                'param($UserModules)'
                '$env:PSModulePath = "$UserModules;$env:PSModulePath"'
                '$before = $env:PSModulePath'
                "try { `$output = & '$Script' $Arguments; `"OUTPUT=`$output`" } catch { `"THROWN=`$(`$_.Exception.Message)`" }"
                '"RESTORED=$($env:PSModulePath -ceq $before)"'
            )
            $previousData = $env:LOCALAPPDATA
            $env:LOCALAPPDATA = Join-Path $TestDrive 'appdata'
            try {
                (& $script:HostPath -NoProfile -ExecutionPolicy Bypass -File $runner $script:UserModules) -join "`n"
            } finally {
                $env:LOCALAPPDATA = $previousData
            }
        }

        function New-DeploymentFixture {
            param([string]$Name, [string]$AdministratorAnswer)

            $fixture = Join-Path $TestDrive $Name
            foreach ($folder in 'Core', 'Config\Locales') {
                New-Item -ItemType Directory -Path (Join-Path $fixture $folder) -Force | Out-Null
            }
            Copy-Item (Join-Path $script:Repository 'Core\Localization.psm1') (Join-Path $fixture 'Core')
            Copy-Item (Join-Path $script:Repository 'Config\Locales\*.json') (Join-Path $fixture 'Config\Locales')
            $source = Get-Content -LiteralPath (Join-Path $script:Repository 'Deploy-Win11Environment.ps1') -Raw
            $realData = '[Environment]::GetFolderPath(''LocalApplicationData'')'
            $administrator = 'if (-not (Test-IsAdministrator)) {'
            foreach ($text in $realData, $administrator, $script:Elevation) {
                $source.Contains($text) | Should -BeTrue
            }
            $path = Join-Path $fixture 'Deploy-Win11Environment.ps1'
            Set-Content -LiteralPath $path -Encoding UTF8 -Value $source.Replace($script:Elevation, '$true').Replace($realData, '$env:LOCALAPPDATA').Replace($administrator, $AdministratorAnswer)
            $path
        }

        $script:Workbench = Join-Path $TestDrive 'workbench\Tools\Deployment-Workbench.ps1'
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:Workbench), (Join-Path $TestDrive 'workbench\Modules') -Force | Out-Null
        $source = Get-Content -LiteralPath (Join-Path $script:Repository 'Tools\Deployment-Workbench.ps1') -Raw
        $source.Contains($script:Elevation) | Should -BeTrue
        Set-Content -LiteralPath $script:Workbench -Encoding UTF8 -Value $source.Replace($script:Elevation, '$true')
        Set-Content -LiteralPath (Join-Path $TestDrive 'workbench\Modules\DeploymentPlanning.psm1') -Value @(
            'function Read-DeploymentPlan { param($Path) $Path }'
            'function Get-DeploymentRecovery { param($Plan) if ($Plan -eq ''dotnet-error'') { $null = [int]::Parse(''x''); return ''WENT-ON'' }; "probe-folder-kept=$($env:PSModulePath -like ''*UserModules*'')" }'
        )
    }

    It 'Begins <Name> with the statement of the application, after keeping the module path' -ForEach @(
        @{ Name = 'Deploy-Win11Environment.ps1' }
        @{ Name = 'Tools\Deployment-Workbench.ps1' }
    ) {
        $statements = @(Get-Statement -Path (Join-Path $script:Repository $Name))

        $statements[0].Extent.Text | Should -BeExactly '$formerModulePath = $env:PSModulePath'
        $statements[1].Extent.Text | Should -BeExactly $script:Statement
    }

    It 'Gives the console its module path back when the deployment stops itself' {
        $path = New-DeploymentFixture -Name 'stopped' -AdministratorAnswer 'if ($true) {'

        Invoke-FromConsole -Script $path | Should -Match '(?m)^RESTORED=True$'
    }

    It 'Runs the workbench without the folders of the user, then gives them back' {
        $output = Invoke-FromConsole -Script $script:Workbench -Arguments '-Action History -Path fine'

        $output | Should -Match '(?m)^OUTPUT=probe-folder-kept=False$'
        $output | Should -Match '(?m)^RESTORED=True$'
    }

    It 'Goes on after a .NET error in a module function of <Name> started from a console' -ForEach @(
        @{ Name = 'Deploy-Win11Environment.ps1' }
        @{ Name = 'Tools\Deployment-Workbench.ps1' }
    ) {
        if ($Name -like 'Deploy*') {
            $path = New-DeploymentFixture -Name 'goes-on' -AdministratorAnswer 'if ($true) {'
            Set-Content -LiteralPath (Join-Path $TestDrive 'goes-on\Core\Localization.psm1') -Value (
                'function Get-LocalizedString { param($Key, $Parameters) $null = [int]::Parse(''x''); ''WENT-ON'' }')
            $call = "& '$path'"
        } else {
            $call = "& '$script:Workbench' -Action History -Path dotnet-error"
        }

        # No try around the call, as at a console
        $runner = Join-Path $TestDrive 'open-console.ps1'
        Set-Content -LiteralPath $runner -Encoding UTF8 -Value @(
            'param($UserModules)'
            '$env:PSModulePath = "$UserModules;$env:PSModulePath"'
            '$before = $env:PSModulePath'
            $call
            '"RESTORED=$($env:PSModulePath -ceq $before)"'
        )
        $previousData = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'appdata'
        try {
            $output = (& $script:HostPath -NoProfile -ExecutionPolicy Bypass -File $runner $script:UserModules) -join "`n"
        } finally {
            $env:LOCALAPPDATA = $previousData
        }

        $output | Should -Match 'WENT-ON'
        $output | Should -Match '(?m)^RESTORED=True$'
    }
}
