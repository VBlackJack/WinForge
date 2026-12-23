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

# Which programs an elevated run starts, and how the machine PATH is written for Chocolatey.
# No test touches the registry or the variables of the machine.

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:Root 'Core\Localization.psm1') -Force -ErrorAction Stop
    Initialize-Localization -Locale 'en'
    Import-Module (Join-Path $script:Root 'Core\Core.psm1') -Force -ErrorAction Stop
}

Describe 'The machine PATH and Chocolatey' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop

        function script:Open-TestKey {
            return [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:KeyName, $true)
        }

        function script:Set-TestPath {
            param([string]$Value, [Microsoft.Win32.RegistryValueKind]$Kind = 'ExpandString')
            $key = script:Open-TestKey
            try { $key.SetValue('Path', $Value, $Kind) } finally { $key.Dispose() }
        }

        function script:Get-TestPath {
            $key = script:Open-TestKey
            try {
                return [pscustomobject]@{
                    Value = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    Kind = $key.GetValueKind('Path')
                }
            } finally { $key.Dispose() }
        }

        function script:Add-TestEntry {
            $key = script:Open-TestKey
            try {
                return InModuleScope Prerequisites -Parameters @{ Key = $key; Folder = $script:Bin } {
                    param($Key, $Folder)
                    Add-ChocolateyPathEntry -Key $Key -Folder $Folder
                }
            } finally { $key.Dispose() }
        }
    }

    BeforeEach {
        $script:KeyName = "Software\WinForgeTests-$([guid]::NewGuid().ToString('N'))"
        [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:KeyName).Dispose()
        $script:Install = Join-Path $TestDrive "choco $([guid]::NewGuid().ToString('N'))"
        $script:Bin = Join-Path $script:Install 'bin'
        $null = New-Item -ItemType Directory -Path $script:Bin -Force
        'program' | Set-Content -LiteralPath (Join-Path $script:Bin 'choco.exe')
    }

    AfterEach {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:KeyName, $false)
    }

    It 'adds the clean entry once beside <Case>' -ForEach @(
        @{ Case = 'an entry with a leading space'; Format = ' {0}' }
        @{ Case = 'an entry with a trailing space'; Format = '{0} ' }
        @{ Case = 'a folder whose name only starts the same'; Format = '{0}-old' }
    ) {
        $other = $Format -f $script:Bin
        script:Set-TestPath -Value "C:\other;$other"

        script:Add-TestEntry | Should -BeTrue
        script:Add-TestEntry | Should -BeFalse

        $stored = (script:Get-TestPath).Value
        $stored | Should -BeExactly "C:\other;$other;$($script:Bin)"
        InModuleScope ChocolateyTrust -Parameters @{ Path = $stored } {
            param($Path)
            Get-ChocolateyCommandPath -SearchPath $Path
        } | Should -Be (Join-Path $script:Bin 'choco.exe')
    }

    It 'writes nothing when the entry is there <Case>' -ForEach @(
        @{ Case = 'as it is'; Change = { param($Folder) $Folder } }
        @{ Case = 'with a final backslash'; Change = { param($Folder) "$Folder\" } }
        @{ Case = 'in another case'; Change = { param($Folder) $Folder.ToUpperInvariant() } }
    ) {
        $value = "C:\other;$(& $Change $script:Bin)"
        script:Set-TestPath -Value $value

        script:Add-TestEntry | Should -BeFalse

        (script:Get-TestPath).Value | Should -BeExactly $value
    }

    It 'appends a folder without a program once, beside <Case>' -ForEach @(
        @{ Case = 'another folder'; Format = 'C:\other' }
        @{ Case = 'an entry with a leading space'; Format = ' {0}' }
    ) {
        Remove-Item -LiteralPath (Join-Path $script:Bin 'choco.exe')
        $other = $Format -f $script:Bin
        script:Set-TestPath -Value $other

        script:Add-TestEntry | Should -BeTrue
        script:Add-TestEntry | Should -BeFalse

        (script:Get-TestPath).Value | Should -BeExactly "$other;$($script:Bin)"
    }

    It 'writes nothing for a folder without a program that is there with a final backslash' {
        Remove-Item -LiteralPath (Join-Path $script:Bin 'choco.exe')
        $value = "C:\other;$($script:Bin.ToUpperInvariant())\"
        script:Set-TestPath -Value $value

        script:Add-TestEntry | Should -BeFalse

        (script:Get-TestPath).Value | Should -BeExactly $value
    }

    It 'keeps a variable unexpanded and the kind <Kind>' -ForEach @(
        @{ Kind = 'ExpandString' }
        @{ Kind = 'String' }
    ) {
        script:Set-TestPath -Value '%SystemRoot%\x;' -Kind $Kind

        script:Add-TestEntry | Should -BeTrue

        $stored = script:Get-TestPath
        $stored.Value | Should -BeExactly "%SystemRoot%\x;$($script:Bin)"
        $stored.Kind | Should -Be $Kind
    }

    It 'follows an entry written with a variable' {
        $saved = $env:WINFORGE_TEST_CHOCO
        $env:WINFORGE_TEST_CHOCO = $script:Install
        try {
            script:Set-TestPath -Value '%WINFORGE_TEST_CHOCO%\bin'

            script:Add-TestEntry | Should -BeFalse
        } finally {
            $env:WINFORGE_TEST_CHOCO = $saved
        }
    }

    It 'is written by Install-Chocolatey after its setup script, and programs are told' {
        $savedPath = $env:Path
        $savedInstall = $env:ChocolateyInstall
        try {
            # The setup script of this run puts the program there
            Remove-Item -LiteralPath (Join-Path $script:Bin 'choco.exe')
            script:Set-TestPath -Value " $($script:Bin)"
            $script:Staging = Join-Path $TestDrive "staging $([guid]::NewGuid().ToString('N'))"
            $null = New-Item -ItemType Directory -Path $script:Staging

            Mock Write-Status {} -ModuleName Prerequisites
            Mock Set-ExecutionPolicy {} -ModuleName Prerequisites
            Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
            Mock Invoke-EnvironmentRefresh {} -ModuleName Prerequisites
            Mock Get-ChocolateyInstallFolder { $script:Install } -ModuleName Prerequisites
            Mock Assert-ChocolateyDirectoryTrusted {} -ModuleName Prerequisites
            Mock New-ProtectedStagingDirectory { $script:Staging } -ModuleName Prerequisites
            Mock Remove-ProtectedStagingDirectory {} -ModuleName Prerequisites
            Mock Test-InstallerSignature { $true } -ModuleName Prerequisites
            Mock Get-DownloadSources {
                [pscustomobject]@{ prerequisites = [pscustomobject]@{ chocolatey = [pscustomobject]@{
                            downloadUrl = 'http://localhost.invalid/choco'; expectedPublisher = 'test' } } }
            } -ModuleName Prerequisites
            Mock Invoke-WebRequest {
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $zip = [System.IO.Compression.ZipFile]::Open($OutFile, 'Create')
                try {
                    $writer = [System.IO.StreamWriter]::new($zip.CreateEntry('tools/chocolateyInstall.ps1').Open())
                    $writer.Write('''program'' | Set-Content -LiteralPath (Join-Path $env:ChocolateyInstall ''bin\choco.exe'')')
                    $writer.Dispose()
                } finally { $zip.Dispose() }
            } -ModuleName Prerequisites
            Mock Open-MachineEnvironmentKey { script:Open-TestKey } -ModuleName Prerequisites
            Mock Send-EnvironmentChangeNotice {} -ModuleName Prerequisites

            Install-Chocolatey -Force | Should -BeTrue

            (script:Get-TestPath).Value | Should -BeExactly " $($script:Bin);$($script:Bin)"
            Should -Invoke Send-EnvironmentChangeNotice -ModuleName Prerequisites -Times 1 -Exactly
        } finally {
            $env:Path = $savedPath
            $env:ChocolateyInstall = $savedInstall
        }
    }
}

Describe 'The module path of a run' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    It 'is left as it is by a refresh of the environment' {
        $names = 'Path', 'PSModulePath', 'ChocolateyInstall', 'JAVA_HOME', 'DOTNET_ROOT',
            'ProgramFiles', 'ProgramFiles(x86)', 'CommonProgramFiles'
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        Mock Write-Status {} -ModuleName Prerequisites
        try {
            $expected = "$(Join-Path $TestDrive 'modules');$env:PSModulePath"
            $env:PSModulePath = $expected

            Invoke-EnvironmentRefresh

            $env:PSModulePath | Should -BeExactly $expected
        } finally {
            foreach ($name in $names) {
                if ($null -eq $saved[$name]) {
                    Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
                } else {
                    [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
                }
            }
        }
    }
}

Describe 'The PowerShell 7 a deployment may restart in' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        $script:SavedPath = $env:Path
        $script:ProgramFiles = Join-Path $TestDrive "pf $([guid]::NewGuid().ToString('N'))"
        $elsewhere = Join-Path $TestDrive "elsewhere $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $script:ProgramFiles, $elsewhere
        # A real program, so that it has a version to read
        Copy-Item -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'cmd.exe') -Destination (Join-Path $elsewhere 'pwsh.exe')
        $env:Path = $elsewhere

        Mock Invoke-EnvironmentRefresh {} -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName Prerequisites
    }

    AfterEach {
        $env:Path = $script:SavedPath
    }

    It 'gives no path for one found only through PATH, which still counts as installed' {
        $result = Test-Prerequisites

        $result.PowerShell7.ExecutablePath | Should -BeNullOrEmpty
        $result.PowerShell7.Installed | Should -BeTrue
        $result.PowerShell7.Version | Should -Match '^\d+\.\d+'
    }

    It 'gives the path of the one of Program Files' {
        $program = Join-Path $script:ProgramFiles 'PowerShell\7\pwsh.exe'
        $null = New-Item -ItemType File -Path $program -Force

        (Test-Prerequisites).PowerShell7.ExecutablePath | Should -Be $program
    }
}

Describe 'Importing UpdateManager' {
    It 'starts no program found through PATH' {
        $folder = Join-Path $TestDrive 'stub'
        $null = New-Item -ItemType Directory -Path $folder
        $marker = Join-Path $folder 'ran.txt'
        Set-Content -LiteralPath (Join-Path $folder 'git.cmd') -Encoding Ascii -Value '@echo off', '>"%~dp0ran.txt" echo ran'
        $savedPath = $env:Path
        $savedModule = $env:WINFORGE_TEST_MODULE
        try {
            $env:Path = "$folder;$savedPath"
            $env:WINFORGE_TEST_MODULE = Join-Path $script:Root 'Modules\UpdateManager.psm1'
            $command = 'Import-Module $env:WINFORGE_TEST_MODULE -ErrorAction Stop; ''FOUND:'' + (Get-Command git).Source'

            $output = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -Command $command
        } finally {
            $env:Path = $savedPath
            $env:WINFORGE_TEST_MODULE = $savedModule
        }

        $output | Should -Contain "FOUND:$(Join-Path $folder 'git.cmd')"
        $marker | Should -Not -Exist
    }
}

Describe 'Programs of Windows are started by their full path' {
    Context 'powercfg' {
        BeforeAll {
            Import-Module (Join-Path $script:Root 'Modules\SystemConfig.psm1') -Force -ErrorAction Stop
            # Stands for whatever a bare name would reach first
            & (Get-Module SystemConfig) { function script:powercfg.exe { 'another program' } }
        }

        AfterAll {
            Import-Module (Join-Path $script:Root 'Modules\SystemConfig.psm1') -Force
        }

        It 'reads the active plan from the powercfg of Windows' {
            InModuleScope SystemConfig { Get-ActivePowerPlan } | Should -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
        }

        It 'still reports the exit code of a refused activation' {
            # No plan has this identifier: nothing changes
            { InModuleScope SystemConfig { Invoke-PowerPlanActivation -Guid '00000000-0000-0000-0000-000000000000' } } |
                Should -Throw '*powercfg.exe exit code*'
        }
    }

    It 'restarts the Explorer of the Windows folder' {
        Import-Module (Join-Path $script:Root 'Modules\StartMenuLayout.psm1') -Force -ErrorAction Stop
        Mock Write-Status {} -ModuleName StartMenuLayout
        Mock Backup-StartMenuLayout {} -ModuleName StartMenuLayout
        Mock Stop-Process {} -ModuleName StartMenuLayout
        Mock Start-Sleep {} -ModuleName StartMenuLayout
        Mock Start-Process {} -ModuleName StartMenuLayout

        InModuleScope StartMenuLayout -Parameters @{ Target = (Join-Path $TestDrive 'layout\LayoutModification.json') } {
            param($Target)
            $script:LayoutPath = $Target
            Set-StartMenuLayout -JsonContent '{}'
        } | Should -BeTrue

        $expected = Join-Path ([Environment]::GetFolderPath('Windows')) 'explorer.exe'
        Should -Invoke Start-Process -ModuleName StartMenuLayout -Times 1 -Exactly -ParameterFilter { $FilePath -eq $expected }
    }

    # PowerShell 7 ends the process tree itself
    It 'ends a command that runs too long with the taskkill of Windows' -Skip:($PSVersionTable.PSVersion.Major -ge 7) {
        $ping = Join-Path ([Environment]::SystemDirectory) 'PING.EXE'
        $savedRoot = $env:SystemRoot
        try {
            $env:SystemRoot = Join-Path $TestDrive 'not Windows'
            $records = Invoke-NativeCommandUtf8 -FilePath $ping -ArgumentList '-n', '20', '127.0.0.1' -TimeoutSeconds 1 -Verbose 4>&1
        } finally {
            $env:SystemRoot = $savedRoot
        }

        $result = $records | Where-Object { $_ -isnot [System.Management.Automation.VerboseRecord] }
        $result.TimedOut | Should -BeTrue
        @($records | Where-Object { "$_" -like 'Process kill failed*' }) | Should -BeNullOrEmpty
    }
}
