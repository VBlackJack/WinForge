<#
.SYNOPSIS
    Pester tests for what an elevated session does with the command of a detection rule

.DESCRIPTION
    Only a program that no standard user can change is run. Real folders and access lists under
    TestDrive, PATH limited to them; elevation and the trusted accounts are said by the test.
    A stand-in script that runs writes a witness file. The application has the same cases.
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
    Import-Module (Join-Path $script:RepositoryRoot 'Core\Core.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Core\Localization.psm1') -Force
    Initialize-Localization -Locale 'en'
    Get-Module ChocolateyTrust, ApplicationDetection, Prerequisites -All | Remove-Module -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ApplicationDetection.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\Prerequisites.psm1') -Force

    $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $script:Everyone = 'S-1-1-0'
    $script:Icacls = Join-Path ([Environment]::SystemDirectory) 'icacls.exe'
    $script:SavedPath = $env:PATH
    $script:SavedJavaHome = $env:JAVA_HOME

    # Accounts this machine already grants on the folders above TestDrive
    $ambient = @()
    $folder = (Get-Item -LiteralPath $TestDrive).FullName
    while ($folder) {
        $bytes = (Get-Acl -LiteralPath $folder).GetSecurityDescriptorBinaryForm()
        $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
        $ambient += @(& (Get-Module ChocolateyTrust -All) {
                param($Descriptor) Get-DirectoryTrustViolation -Descriptor $Descriptor -TrustedSid $script:ChocolateyTrustedSids
            } $descriptor)
        $folder = Split-Path $folder -Parent
    }
    $ambient = @($ambient | Where-Object { @($script:Everyone, 'S-1-5-11', 'S-1-5-32-545', $script:Me) -notcontains $_ } | Select-Object -Unique)
    InModuleScope ChocolateyTrust -Parameters @{ Extra = @($ambient) + $script:Me } {
        param($Extra)
        $script:ChocolateyTrustedSids += $Extra
    }

    # A folder of one test: only trusted accounts change it, or everyone does
    function script:New-CommandFolder {
        param([string]$Name, [switch]$Changeable)
        $path = Join-Path $script:Root $Name
        $null = New-Item -ItemType Directory -Path $path -Force
        $rules = @("*$($script:Me):(OI)(CI)F", '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F')
        if ($Changeable) { $rules += "*$($script:Everyone):(OI)(CI)M" }
        $null = & $script:Icacls $path /setowner "*$($script:Me)"
        $null = & $script:Icacls $path /inheritance:r /grant:r $rules
        if ($LASTEXITCODE -ne 0) { throw "icacls failed on $path" }
        return $path
    }

    # A file that is never started
    function script:New-Program {
        param([string]$Folder, [string]$Name)
        $path = Join-Path $Folder $Name
        'stand-in' | Set-Content -LiteralPath $path
        return $path
    }

    # A real program with a version resource; it is never started
    function script:New-VersionedProgram {
        param([string]$Folder, [string]$Name)
        $path = Join-Path $Folder $Name
        Copy-Item -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'cmd.exe') -Destination $path
        return $path
    }

    function script:New-Script {
        param([string]$Folder, [string]$Name)
        $path = Join-Path $Folder $Name
        Set-Content -LiteralPath $path -Encoding Ascii -Value '@echo off', "echo ran> `"$($script:Witness)`"", 'echo 1.0'
        return $path
    }

    function script:Resolve-Command {
        param([string]$Command)
        InModuleScope ChocolateyTrust -Parameters @{ Command = $Command } {
            param($Command)
            Resolve-ElevatedCommand -Command $Command
        }
    }

    function script:New-RuleApp {
        param([string]$Command, [string]$Expected, [string]$VersionRegex)
        $rule = @{ Method = 'Command'; Command = "$Command --version" }
        if ($Expected) { $rule.Arguments = $Expected }
        if ($VersionRegex) { $rule.VersionRegex = $VersionRegex }
        [PSCustomObject]@{ Name = 'Winforge Elevated Fixture'; Sources = $null; Detection = [PSCustomObject]$rule }
    }

    # An installed program of the name of the fixture: found only when the rule cannot decide
    function script:New-Cache {
        param([switch]$Registered)
        $apps = @{}
        if ($Registered) {
            $apps['winforge elevated fixture'] = [PSCustomObject]@{ DisplayName = 'Winforge Elevated Fixture'; Version = '7.7' }
        }
        [PSCustomObject]@{ RegistryApps = $apps; WingetOutput = ''; AppxPackages = @{}; CommandOutputs = @{} }
    }
}

AfterAll {
    $env:PATH = $script:SavedPath
    $env:JAVA_HOME = $script:SavedJavaHome
    Get-Module ChocolateyTrust, ApplicationDetection, Prerequisites -All | Remove-Module -Force
}

Describe 'What an elevated session does with a command' {
    BeforeEach {
        $script:Root = Join-Path $TestDrive "t$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $script:Root
        $script:Witness = Join-Path $script:Root 'witness.txt'
        $script:Programs = [System.Collections.Generic.List[string]]::new()
        $script:ExitCode = 0
        InModuleScope ChocolateyTrust { $script:ReportedPrograms.Clear() }
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        Mock Write-Status {} -ModuleName ChocolateyTrust
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-CachedWingetList { '' } -ModuleName ApplicationDetection
        Mock Get-AppxPackage {} -ModuleName ApplicationDetection
        Mock Get-RegistryInstalledApp {} -ModuleName ApplicationDetection
        Mock Test-ApplicationByName { $false } -ModuleName ApplicationDetection
    }

    AfterEach {
        $env:PATH = $script:SavedPath
    }

    Context 'the program that is run' {
        BeforeEach {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'go 1.0'; ExitCode = $script:ExitCode }
            }
        }

        It 'a trusted program is run by its full path' {
            $folder = script:New-CommandFolder 'tools'
            $program = script:New-Program $folder 'go.exe'
            $env:PATH = $folder

            $answer = script:Resolve-Command 'go'
            $installed = Test-ApplicationInstalled -Application (script:New-RuleApp 'go')
            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp 'go') -Cache (script:New-Cache)

            $answer.State | Should -Be 'Trusted'
            $answer.Refusal | Should -BeNullOrEmpty
            $installed | Should -BeTrue
            $fast.IsInstalled | Should -BeTrue
            $script:Programs | Should -Be @($program, $program)
        }

        It 'an untrusted folder before a trusted one does not hide it' {
            $first = script:New-CommandFolder 'first' -Changeable
            $null = script:New-Program $first 'go.exe'
            $null = script:New-Script $first 'go.cmd'
            $second = script:New-CommandFolder 'second'
            $program = script:New-Program $second 'go.exe'
            $env:PATH = "$first;$second"

            $answer = script:Resolve-Command 'go'

            $answer.State | Should -Be 'Trusted'
            $answer.Program | Should -Be $program
            $answer.Refusal | Should -Not -BeNullOrEmpty
        }

        It 'a no is an absence only when nothing was passed over (passed over: <PassedOver>)' -ForEach @(
            @{ PassedOver = $true }
            @{ PassedOver = $false }
        ) {
            $first = script:New-CommandFolder 'first' -Changeable
            if ($PassedOver) { $null = script:New-Program $first 'go.exe' }
            $second = script:New-CommandFolder 'second'
            $null = script:New-Program $second 'go.exe'
            $env:PATH = "$first;$second"
            $script:ExitCode = 1
            $app = script:New-RuleApp 'go'

            $installed = Test-ApplicationInstalled -Application $app
            $fast = Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache -Registered)

            $installed | Should -BeFalse
            Should -Invoke Test-ApplicationByName -ModuleName ApplicationDetection -Times ([int]$PassedOver) -Exactly
            $fast.IsInstalled | Should -Be $PassedOver
        }

        It 'an expected text that a trusted program does not print is a no only when nothing was passed over' {
            $first = script:New-CommandFolder 'first' -Changeable
            $null = script:New-Program $first 'go.exe'
            $second = script:New-CommandFolder 'second'
            $null = script:New-Program $second 'go.exe'
            $env:PATH = "$first;$second"
            $app = script:New-RuleApp 'go' -Expected 'not printed'

            $null = Test-ApplicationInstalled -Application $app
            $fast = Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache -Registered)

            Should -Invoke Test-ApplicationByName -ModuleName ApplicationDetection -Times 1 -Exactly
            $fast.IsInstalled | Should -BeTrue
        }
    }

    Context 'a program that is not run' {
        BeforeEach {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'go 1.0'; ExitCode = 0 }
            }
        }

        It 'an untrusted program is not run and its file answers' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $program = script:New-VersionedProgram $folder 'go.exe'
            $env:PATH = $folder
            $expected = [regex]::Match((Get-Item -LiteralPath $program).VersionInfo.ProductVersion, '^[0-9]+(\.[0-9]+)*').Value

            $installed = Test-ApplicationInstalled -Application (script:New-RuleApp 'go')
            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp 'go' -VersionRegex 'go version (\d+)') -Cache (script:New-Cache)

            $installed | Should -BeTrue
            $fast.IsInstalled | Should -BeTrue
            $fast.Version | Should -Be $expected
            $script:Programs | Should -BeNullOrEmpty
        }

        It 'the VersionRegex of the rule reads the product text' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $program = script:New-VersionedProgram $folder 'go.exe'
            $env:PATH = $folder
            $major = (Get-Item -LiteralPath $program).VersionInfo.ProductVersion.Split('.')[0]

            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp 'go' -VersionRegex 'System (\d+)') -Cache (script:New-Cache)

            $fast.Version | Should -Be $major
        }

        It 'the expected text must begin the product text' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $program = script:New-VersionedProgram $folder 'go.exe'
            $env:PATH = $folder
            $information = (Get-Item -LiteralPath $program).VersionInfo
            $numbers = $information.ProductVersion.Split('.')
            $begins = script:New-RuleApp 'go' -Expected "$($information.ProductName) " -VersionRegex '(\d+\.\d+\.\d+)'
            # Held by the text, but not at its start: ".NET 10.0.16" is no answer to "10.0."
            $holds = script:New-RuleApp 'go' -Expected "$($numbers[0]).$($numbers[1])."

            $beginsFast = Test-ApplicationInstalledFast -Application $begins -Cache (script:New-Cache)
            $beginsInstalled = Test-ApplicationInstalled -Application $begins
            Should -Invoke Test-ApplicationByName -ModuleName ApplicationDetection -Times 0 -Exactly
            $holdsAlone = Test-ApplicationInstalledFast -Application $holds -Cache (script:New-Cache)
            $holdsRegistered = Test-ApplicationInstalledFast -Application $holds -Cache (script:New-Cache -Registered)
            $null = Test-ApplicationInstalled -Application $holds

            $beginsInstalled | Should -BeTrue
            $beginsFast.IsInstalled | Should -BeTrue
            $beginsFast.Version | Should -BeLike "$($numbers[0]).$($numbers[1]).*"
            $holdsAlone.IsInstalled | Should -BeFalse
            $holdsRegistered.IsInstalled | Should -BeTrue
            Should -Invoke Test-ApplicationByName -ModuleName ApplicationDetection -Times 1 -Exactly
            $script:Programs | Should -BeNullOrEmpty
        }
    }

    Context 'a script' {
        It 'a script is never run, even in a trusted folder (trusted: <Trusted>)' -ForEach @(
            @{ Trusted = $true }
            @{ Trusted = $false }
        ) {
            $editor = script:New-CommandFolder 'editor' -Changeable:(-not $Trusted)
            $program = script:New-VersionedProgram $editor 'code.exe'
            $bin = script:New-CommandFolder 'editor\bin' -Changeable:(-not $Trusted)
            $null = script:New-Script $bin 'code.cmd'
            $env:PATH = $bin
            $expected = [regex]::Match((Get-Item -LiteralPath $program).VersionInfo.ProductVersion, '^[0-9]+(\.[0-9]+)*').Value

            $installed = Test-ApplicationInstalled -Application (script:New-RuleApp 'code')
            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp 'code') -Cache (script:New-Cache)

            Test-Path -LiteralPath $script:Witness | Should -BeFalse
            $installed | Should -BeTrue
            $fast.IsInstalled | Should -BeTrue
            $fast.Version | Should -Be $expected
        }

        It 'a <Extension> script is found by its name and not run' -ForEach @(
            @{ Extension = '.cmd' }
            @{ Extension = '.bat' }
            @{ Extension = '.ps1' }
        ) {
            $folder = script:New-CommandFolder 'tools'
            $path = script:New-Script $folder "go$Extension"
            $env:PATH = $folder

            $answer = script:Resolve-Command 'go'

            $answer.State | Should -Be 'Present'
            $answer.Refusal | Should -BeLike "$path is not run*a script starts*"
        }

        It 'a full path without extension is tried as it is, then with each (<File>)' -ForEach @(
            @{ File = 'go' }
            @{ File = 'go.cmd' }
            @{ File = 'go.bat' }
            @{ File = 'go.ps1' }
        ) {
            $folder = script:New-CommandFolder 'tools'
            $path = script:New-Script $folder $File
            $env:PATH = $script:Root

            $answer = script:Resolve-Command (Join-Path $folder 'go')

            $answer.State | Should -Be 'Present'
            $answer.Refusal | Should -BeLike "$path is not run*"
        }

        It 'a full path without extension runs the trusted program of that name' {
            $folder = script:New-CommandFolder 'tools'
            $program = script:New-Program $folder 'go.exe'
            $env:PATH = $script:Root

            $answer = script:Resolve-Command (Join-Path $folder 'go')

            $answer.State | Should -Be 'Trusted'
            $answer.Program | Should -Be $program
        }

        It 'a full path in a rule is judged as it is' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $path = script:New-Script $folder 'code.cmd'
            $env:PATH = $script:Root

            $answer = script:Resolve-Command $path
            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp $path) -Cache (script:New-Cache)

            $answer.State | Should -Be 'Present'
            Test-Path -LiteralPath $script:Witness | Should -BeFalse
            $fast.IsInstalled | Should -BeTrue
            $fast.Version | Should -BeNullOrEmpty
        }

        It 'a relative path in a rule is neither run nor taken for absent' {
            $answer = script:Resolve-Command 'open\code.cmd'

            $answer.State | Should -Be 'Undecided'
            $answer.Program | Should -BeNullOrEmpty
        }

        It 'without elevation the program is run as before' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $path = script:New-Script $folder 'code.cmd'
            Mock Test-ElevatedProcess { $false } -ModuleName ChocolateyTrust
            Mock Get-CommandCandidate {} -ModuleName ChocolateyTrust

            $answer = script:Resolve-Command 'code'
            $installed = Test-ApplicationInstalled -Application (script:New-RuleApp $path)

            $answer.State | Should -Be 'Trusted'
            $answer.Program | Should -Be 'code'
            Should -Invoke Get-CommandCandidate -ModuleName ChocolateyTrust -Times 0 -Exactly
            Test-Path -LiteralPath $script:Witness | Should -BeTrue
            $installed | Should -BeTrue
        }

        It 'a program not run is logged once with its path' {
            $folder = script:New-CommandFolder 'open'
            $path = script:New-Script $folder 'code.cmd'

            $null = script:Resolve-Command $path
            $null = script:Resolve-Command $path

            Should -Invoke Write-Status -ModuleName ChocolateyTrust -Times 1 -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq "$path is not run in an elevated session: a script starts programs that are not checked."
            }
        }
    }

    Context 'the lookup' {
        It 'spaces and one pair of quotes around an entry are not part of the folder (<Entry>)' -ForEach @(
            @{ Entry = '"{0}"' }
            @{ Entry = ' {0}' }
            @{ Entry = '{0} ' }
            @{ Entry = ' "{0}" ' }
        ) {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'go 1.0'; ExitCode = 0 }
            }
            $folder = script:New-CommandFolder 'tools'
            $program = script:New-Program $folder 'go.exe'
            $env:PATH = $Entry -f $folder

            $installed = Test-ApplicationInstalled -Application (script:New-RuleApp 'go')

            $installed | Should -BeTrue
            $script:Programs | Should -Be @($program)
        }

        It 'a relative entry is not read (<Entry>)' -ForEach @(
            @{ Entry = 'tools' }
            @{ Entry = '"tools"' }
        ) {
            $folder = script:New-CommandFolder 'tools'
            $null = script:New-Program $folder 'go.exe'
            $env:PATH = $Entry

            # File.Exists follows the folder of the process, not the location of PowerShell
            $current = [Environment]::CurrentDirectory
            try {
                [Environment]::CurrentDirectory = $script:Root
                $answer = script:Resolve-Command 'go'
            } finally {
                [Environment]::CurrentDirectory = $current
            }

            $answer.State | Should -Be 'Absent'
        }

        It 'a name is looked for with each extension, in this order' {
            $env:PATH = $script:Root

            $names = InModuleScope ChocolateyTrust { Get-CommandCandidate -Name 'go' }
            $named = InModuleScope ChocolateyTrust { Get-CommandCandidate -Name 'go.ps1' }

            $names | Should -Be @('go.exe', 'go.cmd', 'go.bat', 'go.ps1' | ForEach-Object { Join-Path $script:Root $_ })
            $named | Should -Be (Join-Path $script:Root 'go.ps1')
        }

        It 'the module loader knows where <Name> is' -ForEach @(
            @{ Name = 'Resolve-ElevatedCommand' }
            @{ Name = 'Test-ProgramJudgementRequired' }
        ) {
            Import-Module (Join-Path $script:RepositoryRoot 'Core\ModuleLoader.psm1')

            InModuleScope ModuleLoader -Parameters @{ Name = $Name } {
                param($Name)
                $script:CommandToModuleMap[$Name]
            } | Should -Be 'Core\ChocolateyTrust.psm1'
        }

        It 'an alias is undecided unless it is the placeholder of the App Installer (<Package>: <State>)' -ForEach @(
            @{ Package = ''; State = 'Undecided' }
            @{ Package = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'; State = 'Absent' }
            @{ Package = 'Vendor.Tool_1234567890abc'; State = 'Undecided' }
        ) {
            $folder = script:New-CommandFolder 'apps'
            $null = New-Item -ItemType File -Path (Join-Path $folder 'go.exe')
            if ($Package) {
                $null = New-Item -ItemType Directory -Path (Join-Path $folder $Package)
                $null = script:New-Program (Join-Path $folder $Package) 'go.exe'
            }
            $env:PATH = $folder

            (script:Resolve-Command 'go').State | Should -Be $State
        }

        It 'nothing is absent' {
            $env:PATH = $script:Root

            $answer = script:Resolve-Command 'go'

            $answer.State | Should -Be 'Absent'
            $answer.Refusal | Should -BeNullOrEmpty
        }

        It 'a refused Chocolatey stays installed whatever the rule expects' {
            Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = 'refused' } } -ModuleName ChocolateyTrust
            $app = script:New-RuleApp 'choco' -Expected '2.'

            (Test-ApplicationInstalled -Application $app) | Should -BeTrue
            (Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache)).IsInstalled | Should -BeTrue
        }
    }

    Context 'who owns a program' {
        It 'an administrator account is not enough for another command than choco (owned: <Owned>)' -ForEach @(
            @{ Owned = 'program' }
            @{ Owned = 'folder' }
        ) {
            # The account that runs the tests cannot give a file to another one: its list is said
            $script:Administrator = 'S-1-5-21-1-2-3-500'
            $folder = script:New-CommandFolder 'tools'
            $go = script:New-Program $folder 'go.exe'
            $choco = script:New-Program $folder 'choco.exe'
            $script:OwnedPaths = if ($Owned -eq 'program') { @($go, $choco) } else { @($folder) }
            Mock Get-AdministratorSid { $script:Administrator } -ModuleName DirectoryTrust
            Mock Get-Acl -ModuleName ChocolateyTrust -ParameterFilter { $script:OwnedPaths -contains $LiteralPath } {
                $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new("O:$($script:Administrator)D:(A;;FA;;;SY)(A;;FA;;;BA)")
                $bytes = [byte[]]::new($descriptor.BinaryLength)
                $descriptor.GetBinaryForm($bytes, 0)
                $acl = [pscustomobject]@{ Bytes = $bytes }
                $acl | Add-Member -MemberType ScriptMethod -Name GetSecurityDescriptorBinaryForm -Value { , $this.Bytes } -PassThru
            }
            Mock Set-ChocolateyProcessInstall {} -ModuleName ChocolateyTrust
            $env:PATH = $folder

            $answer = script:Resolve-Command 'go'
            $chocolatey = script:Resolve-Command 'choco'

            $answer.State | Should -Be 'Present'
            $chocolatey.State | Should -Be 'Trusted'
            $chocolatey.Program | Should -Be $choco
        }
    }

    Context 'the reason of a program that is not run' {
        It 'only states that others can change it' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $program = script:New-Program $folder 'go.exe'
            $env:PATH = $folder

            $refusal = (script:Resolve-Command 'go').Refusal

            $refusal | Should -BeLike "$program is not run in an elevated session: $folder can be changed by *, who could replace the program."
            $refusal | Should -Not -Match 'must|out of PATH'
        }

        It 'only states that a folder is a link' {
            $target = script:New-CommandFolder 'target'
            $null = script:New-Program $target 'go.exe'
            $link = Join-Path $script:Root 'link'
            $null = New-Item -ItemType Junction -Path $link -Value $target
            $env:PATH = $link

            $refusal = (script:Resolve-Command 'go').Refusal

            $refusal | Should -Be "$(Join-Path $link 'go.exe') is not run in an elevated session: $link is a link or junction, so what it leads to can change."
        }

        It 'only states that the drive is not a fixed one' {
            Mock Get-ChocolateyDriveType { [System.IO.DriveType]::Removable } -ModuleName ChocolateyTrust
            $folder = script:New-CommandFolder 'tools'
            $program = script:New-Program $folder 'go.exe'
            $env:PATH = $folder

            $refusal = (script:Resolve-Command 'go').Refusal

            $refusal | Should -Be "$program is not run in an elevated session: $program is not on a fixed drive of this PC."
        }

        It 'a path that PowerShell can read as another is not run (<Folder>)' -ForEach @(
            @{ Folder = 'a[' }
            @{ Folder = 'a]' }
            @{ Folder = 'a`b' }
        ) {
            $path = Join-Path $script:Root $Folder
            $null = [System.IO.Directory]::CreateDirectory($path)
            $program = Join-Path $path 'go.exe'
            [System.IO.File]::WriteAllText($program, 'stand-in')
            $env:PATH = $path

            $answer = script:Resolve-Command 'go'

            $answer.State | Should -Be 'Present'
            $answer.Refusal | Should -Be "$program is not run in an elevated session: its path holds a square bracket or a backtick, which PowerShell can read as another path."
        }
    }

    Context 'the Python of the Store' {
        BeforeEach {
            $script:Python = (Get-Content -LiteralPath (Join-Path $script:RepositoryRoot 'Apps\Database\applications.json') -Raw -Encoding UTF8 |
                    ConvertFrom-Json).Applications.Python3
            Mock Get-AppxPackage { [pscustomobject]@{ Name = 'PythonSoftwareFoundation.Python.3.13'; Version = '3.13.1.0' } } -ModuleName ApplicationDetection -ParameterFilter { $Name -eq 'PythonSoftwareFoundation.Python.3.13' }
            Mock Get-RunnableWinGet { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName ApplicationDetection
            Mock Test-ChocolateyPackageInstalled { $false } -ModuleName ApplicationDetection
            Mock Write-Status {} -ModuleName ApplicationDetection
        }

        It 'counts as installed when its alias proves nothing' {
            $folder = script:New-CommandFolder 'apps'
            $null = New-Item -ItemType File -Path (Join-Path $folder 'python.exe')
            $env:PATH = $folder
            $cache = script:New-Cache
            $cache.AppxPackages = @{ 'PythonSoftwareFoundation.Python.3.13' = [pscustomobject]@{ Version = '3.13.1.0' } }

            Test-ApplicationInstalled -Application $script:Python | Should -BeTrue
            (Test-ApplicationInstalledFast -Application $script:Python -Cache $cache).IsInstalled | Should -BeTrue
        }

        It 'is not asked for when the rule decides (answer: <Answer>)' -ForEach @(
            @{ Answer = 'Python 3.12.1'; Installed = $true }
            @{ Answer = 'nothing'; Installed = $false }
        ) {
            $script:Answer = $Answer
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection { [PSCustomObject]@{ Output = $script:Answer; ExitCode = 0 } }
            $folder = script:New-CommandFolder 'tools'
            $null = script:New-Program $folder 'python.exe'
            $env:PATH = $folder

            Test-ApplicationInstalled -Application $script:Python | Should -Be $Installed

            Should -Invoke Get-AppxPackage -ModuleName ApplicationDetection -Times 0 -Exactly
        }
    }

    Context 'an application left without a proof' {
        BeforeEach {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                [PSCustomObject]@{ Output = 'no'; ExitCode = 1 }
            }
            Mock Write-Status {} -ModuleName ApplicationDetection
            InModuleScope ApplicationDetection { $script:ReportedUnproved.Clear() }
            $script:Unproved = 'Winforge Elevated Fixture counts as not installed: a program found for it is not run in an elevated session, and nothing else shows the application.'
            $first = script:New-CommandFolder 'first' -Changeable
            $null = script:New-Program $first 'go.exe'
            $second = script:New-CommandFolder 'second'
            $null = script:New-Program $second 'go.exe'
            $script:Paths = @{ 'passed over' = "$first;$second"; 'not run' = $first; 'nothing unrun' = $second }
        }

        It 'is said once, by the sequential detection (<Case>: <Times>)' -ForEach @(
            @{ Case = 'passed over'; Times = 1 }
            @{ Case = 'not run'; Times = 1 }
            @{ Case = 'nothing unrun'; Times = 0 }
        ) {
            $env:PATH = $script:Paths[$Case]
            $app = script:New-RuleApp 'go' -Expected 'not printed'

            Test-ApplicationInstalled -Application $app | Should -BeFalse
            Test-ApplicationInstalled -Application $app | Should -BeFalse

            Should -Invoke Write-Status -ModuleName ApplicationDetection -Times $Times -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq $script:Unproved
            }
        }

        It 'is said once, by the fast detection (<Case>: <Times>)' -ForEach @(
            @{ Case = 'passed over'; Times = 1 }
            @{ Case = 'not run'; Times = 1 }
            @{ Case = 'nothing unrun'; Times = 0 }
        ) {
            $env:PATH = $script:Paths[$Case]
            $app = script:New-RuleApp 'go' -Expected 'not printed'

            (Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache)).IsInstalled | Should -BeFalse
            (Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache)).IsInstalled | Should -BeFalse

            Should -Invoke Write-Status -ModuleName ApplicationDetection -Times $Times -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq $script:Unproved
            }
        }

        It 'is not said when something else shows the application' {
            $env:PATH = $script:Paths['not run']
            $app = script:New-RuleApp 'go' -Expected 'not printed'
            Mock Test-ApplicationByName { $true } -ModuleName ApplicationDetection

            Test-ApplicationInstalled -Application $app | Should -BeTrue
            (Test-ApplicationInstalledFast -Application $app -Cache (script:New-Cache -Registered)).IsInstalled | Should -BeTrue

            Should -Invoke Write-Status -ModuleName ApplicationDetection -Times 0 -Exactly -ParameterFilter {
                $Message -eq $script:Unproved
            }
        }
    }

    Context 'the command cache' {
        It 'runs no program that was not judged' {
            $folder = script:New-CommandFolder 'open'
            $null = script:New-Script $folder 'git.cmd'
            $env:PATH = $folder

            $cache = Get-InstalledApplicationsCache

            Test-Path -LiteralPath $script:Witness | Should -BeFalse
            $cache.CommandOutputs.Count | Should -Be 0
        }

        It 'runs the judged program by its full path and keeps that another was passed over' {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'error'; ExitCode = 1 }
            }
            $first = script:New-CommandFolder 'first' -Changeable
            $null = script:New-Program $first 'git.exe'
            $second = script:New-CommandFolder 'second'
            $program = script:New-Program $second 'git.exe'
            $env:PATH = "$first;$second"

            $cache = Get-InstalledApplicationsCache
            $cache.RegistryApps = (script:New-Cache -Registered).RegistryApps
            $fast = Test-ApplicationInstalledFast -Application (script:New-RuleApp 'git') -Cache $cache

            $script:Programs | Should -Be @($program)
            $fast.IsInstalled | Should -BeTrue
        }

        It 'does not ask dotnet for a version that no rule reads' {
            Mock Invoke-NativeCommandUtf8 -ModuleName ApplicationDetection {
                [PSCustomObject]@{ Output = 'x'; ExitCode = 0 }
            }
            $folder = script:New-CommandFolder 'tools'
            $null = script:New-Program $folder 'dotnet.exe'
            $env:PATH = $folder

            $cache = Get-InstalledApplicationsCache

            @($cache.CommandOutputs.Keys) | Should -Be @('dotnet --list-runtimes')
        }
    }

    Context 'the prerequisites' {
        BeforeEach {
            Mock Write-Status {} -ModuleName Prerequisites
            Mock Invoke-EnvironmentRefresh {} -ModuleName Prerequisites
            Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
            Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
            Mock Invoke-ExternalProcess { throw 'nothing may be installed' } -ModuleName Prerequisites
        }

        It 'runs no java.cmd of a folder that the user can change' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $null = script:New-Script $folder 'java.cmd'
            $env:PATH = $folder

            $installed = Install-JavaRuntime
            $status = Test-Prerequisites

            Test-Path -LiteralPath $script:Witness | Should -BeFalse
            $installed | Should -BeTrue
            $status.Java.Installed | Should -BeTrue
            $status.Java.NotRun | Should -BeTrue
            $status.Java.Version | Should -Be 'Unknown'
        }

        It 'says that Java was not installed because a java there is not run' {
            $folder = script:New-CommandFolder 'open' -Changeable
            $path = script:New-Script $folder 'java.cmd'
            $env:PATH = $folder

            $installed = Install-JavaRuntime

            $installed | Should -BeTrue
            Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly
            Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq "Java was not installed: a java was found through PATH, and this session does not run it. $path is not run in an elevated session: a script starts programs that are not checked. If you need Java, install it from the Prerequisites page of the application."
            }
        }

        It 'says the same of an empty java.exe, and installs nothing' {
            $folder = script:New-CommandFolder 'tools'
            $path = Join-Path $folder 'java.exe'
            $null = New-Item -ItemType File -Path $path
            $env:PATH = $folder

            $installed = Install-JavaRuntime

            $installed | Should -BeTrue
            Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq "Java was not installed: a java was found through PATH, and this session does not run it. $path is not run in an elevated session: it is an alias or an empty file. If you need Java, install it from the Prerequisites page of the application."
            }
        }

        It 'says installed and verified after an installation only when a java was run (run: <Run>)' -ForEach @(
            @{ Run = $true }
            @{ Run = $false }
        ) {
            Mock Test-WinGetByNameAllowed { $true } -ModuleName Prerequisites
            Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
            Mock Get-JavaHomeValue {} -ModuleName Prerequisites
            Mock Invoke-NativeCommandUtf8 -ModuleName Prerequisites { [PSCustomObject]@{ Output = 'openjdk'; ExitCode = 0 } }
            $folder = script:New-CommandFolder 'tools' -Changeable:(-not $Run)
            $java = script:New-Program $folder 'java.exe'
            $env:PATH = $folder

            $installed = Install-JavaRuntime -Force

            $installed | Should -BeTrue
            Should -Invoke Write-Status -ModuleName Prerequisites -Times ([int]$Run) -Exactly -ParameterFilter {
                $Level -eq 'Success' -and $Message -eq 'Java runtime installed and verified successfully'
            }
            Should -Invoke Write-Status -ModuleName Prerequisites -Times ([int](-not $Run)) -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -like "Java was installed, but the java found through PATH is not run in this session, so its version is not checked. $java is not run*"
            }
        }

        It 'reports <Key> there and not run in the summary' -ForEach @(
            @{ Key = 'Java'; File = 'java.cmd' }
            @{ Key = 'DotNet'; File = 'dotnet.cmd' }
        ) {
            foreach ($name in 'Install-Chocolatey', 'Install-PowerShell7', 'Install-DotNetRuntime', 'Install-VCRedist', 'Install-JavaRuntime') {
                Mock $name { $true } -ModuleName Prerequisites
            }
            $folder = script:New-CommandFolder 'open' -Changeable
            $null = script:New-Script $folder $File
            $env:PATH = $folder

            $results = Start-PrerequisitesInstallation

            $results[$Key].NotRun | Should -BeTrue
            $results[$Key].Version | Should -Be 'Unknown'
            Should -Invoke Write-Status -ModuleName Prerequisites -Times 1 -Exactly -ParameterFilter {
                $Level -eq 'Warning' -and $Message -eq "[NOT RUN] $Key : Unknown"
            }
        }

        It 'runs no java.exe nor dotnet.exe of a folder that the user can change' {
            Mock Invoke-NativeCommandUtf8 -ModuleName Prerequisites {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'run'; ExitCode = 0 }
            }
            $folder = script:New-CommandFolder 'open' -Changeable
            $java = script:New-VersionedProgram $folder 'java.exe'
            $null = script:New-VersionedProgram $folder 'dotnet.exe'
            $env:PATH = $folder
            $information = (Get-Item -LiteralPath $java).VersionInfo

            $installed = Install-JavaRuntime
            $status = Test-Prerequisites

            $script:Programs | Should -BeNullOrEmpty
            $installed | Should -BeTrue
            $status.Java.Version | Should -Be "$($information.ProductName) $($information.ProductVersion)"
            $status.Java.NotRun | Should -BeTrue
            $status.DotNet.NotRun | Should -BeTrue
            $status.DotNet.Installed | Should -BeTrue
            $status.DotNet.Version | Should -Be ([regex]::Match($information.ProductVersion, '^[0-9]+(\.[0-9]+)*').Value)
        }

        It 'runs the judged program and keeps a no only with nothing passed over (passed over: <PassedOver>)' -ForEach @(
            @{ PassedOver = $true }
            @{ PassedOver = $false }
        ) {
            Mock Invoke-NativeCommandUtf8 -ModuleName Prerequisites {
                $script:Programs.Add($FilePath)
                [PSCustomObject]@{ Output = 'no'; ExitCode = 1 }
            }
            $first = script:New-CommandFolder 'first' -Changeable
            if ($PassedOver) { $null = script:New-Script $first 'java.cmd' }
            $second = script:New-CommandFolder 'second'
            $java = script:New-Program $second 'java.exe'
            $dotnet = script:New-Program $second 'dotnet.exe'
            $env:PATH = "$first;$second"

            $status = Test-Prerequisites

            $script:Programs | Should -Be @($dotnet, $java)
            $status.Java.Installed | Should -Be $PassedOver
            $status.Java.NotRun | Should -Be $PassedOver
            $status.Java.Version | Should -Be @{ $true = 'Unknown'; $false = 'Not found' }[$PassedOver]
            $status.DotNet.Installed | Should -BeFalse
        }

        It 'completes PATH after an installation of Java with the value of the user only without elevation (elevated: <Elevated>)' -ForEach @(
            @{ Elevated = $true }
            @{ Elevated = $false }
        ) {
            Mock Test-ElevatedProcess { $Elevated } -ModuleName ChocolateyTrust
            Mock Test-CommandAvailable { $true } -ModuleName Prerequisites
            Mock Invoke-ExternalProcess { $true } -ModuleName Prerequisites
            Mock Get-RuntimeVersionText { [pscustomobject]@{ Installed = $false; NotRun = $false; Text = $null; Refusal = $null } } -ModuleName Prerequisites
            $folder = script:New-CommandFolder 'jdk'
            $bin = script:New-CommandFolder 'jdk\bin'
            $script:UserJavaHome = $folder
            Mock Get-JavaHomeValue { if ($Scope -eq 'User') { $script:UserJavaHome } } -ModuleName Prerequisites
            $env:PATH = $script:Root

            $null = Install-JavaRuntime

            ($env:PATH -split ';') -contains $bin | Should -Be (-not $Elevated)
        }
    }
}
