<#
.SYNOPSIS
    Pester tests for the decision on which choco program may be run

.DESCRIPTION
    Real folders and access lists under TestDrive, the lookup and the elevation mocked. No
    Chocolatey is needed or run. A last group guards every script against running choco by name.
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
    Get-Module ChocolateyTrust -All | Remove-Module -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1') -Force

    $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $script:Users = 'S-1-5-32-545'
    $script:SavedInstall = $env:ChocolateyInstall

    # Accounts this machine already grants on the folders above TestDrive
    $ambient = @()
    $folder = (Get-Item -LiteralPath $TestDrive).FullName
    while ($folder) {
        $bytes = (Get-Acl -LiteralPath $folder).GetSecurityDescriptorBinaryForm()
        $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
        $ambient += @(& (Get-Module ChocolateyTrust) {
                param($Descriptor) Get-DirectoryTrustViolation -Descriptor $Descriptor -TrustedSid $script:ChocolateyTrustedSids
            } $descriptor)
        $folder = Split-Path $folder -Parent
    }
    $ambient = @($ambient | Where-Object { @('S-1-1-0', 'S-1-5-11', $script:Users, $script:Me) -notcontains $_ } | Select-Object -Unique)
    InModuleScope ChocolateyTrust -Parameters @{ Extra = @($ambient) + $script:Me } {
        param($Extra)
        $script:ChocolateyTrustedSids += $Extra
    }

    # Owned by the current user, with a protected list, then what the test adds
    function script:New-TestFolder {
        param([string[]]$Grant = @(), [string]$Path)
        if (-not $Path) { $Path = Join-Path $TestDrive "t $([guid]::NewGuid().ToString('N'))" }
        $null = New-Item -ItemType Directory -Path $Path -Force
        $null = & icacls.exe $Path /setowner "*$($script:Me)"
        $rules = @("*$($script:Me):(OI)(CI)F", '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F') + $Grant
        $null = & icacls.exe $Path /inheritance:r /grant:r $rules
        if ($LASTEXITCODE -ne 0) { throw "icacls failed on $Path" }
        return $Path
    }

    function script:New-Program {
        param([string]$Folder, [string]$Name = 'choco.exe')
        $path = Join-Path $Folder $Name
        'program' | Set-Content -LiteralPath $path
        return $path
    }

    function script:Get-Answer {
        InModuleScope ChocolateyTrust { Get-RunnableChocolatey }
    }
}

AfterAll {
    $env:ChocolateyInstall = $script:SavedInstall
    Get-Module ChocolateyTrust -All | Remove-Module -Force
}

Describe 'Get-RunnableChocolatey' {
    BeforeEach {
        $env:ChocolateyInstall = 'C:\chosen by the user'
        InModuleScope ChocolateyTrust { $script:ReportedRefusals.Clear() }
        Mock Get-AdministratorSid {} -ModuleName DirectoryTrust
        Mock Write-Status {} -ModuleName ChocolateyTrust
        Mock Test-ElevatedProcess { $true } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyMachineInstall { 'C:\machine value' } -ModuleName ChocolateyTrust
        Mock Get-ChocolateyCommandPath { $script:Found } -ModuleName ChocolateyTrust
    }

    It 'says nothing is there when no program is found' {
        $script:Found = $null

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -BeNullOrEmpty
        $env:ChocolateyInstall | Should -Be 'C:\chosen by the user'
    }

    It 'gives the program as is, and judges nothing, when not elevated' {
        $script:Found = '\\server\share\choco.exe'
        Mock Test-ElevatedProcess { $false } -ModuleName ChocolateyTrust

        $answer = script:Get-Answer

        $answer.Program | Should -Be '\\server\share\choco.exe'
        $answer.Refusal | Should -BeNullOrEmpty
        $env:ChocolateyInstall | Should -Be 'C:\chosen by the user'
    }

    It 'gives the full path of a program only trusted accounts can change' {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)

        $answer = script:Get-Answer

        $answer.Refusal | Should -BeNullOrEmpty
        $answer.Program | Should -Be $script:Found
    }

    It 'gives ChocolateyInstall the machine value before an elevated run' {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)

        $null = script:Get-Answer

        $env:ChocolateyInstall | Should -Be 'C:\machine value'
    }

    It 'removes ChocolateyInstall when the machine has none' {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)
        Mock Get-ChocolateyMachineInstall {} -ModuleName ChocolateyTrust

        $null = script:Get-Answer

        Test-Path -LiteralPath 'Env:\ChocolateyInstall' | Should -BeFalse
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a relative path'; Path = 'tools\choco.exe' }
        @{ Name = 'a share'; Path = '\\server\share\choco.exe' }
    ) {
        $script:Found = $Path

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -BeLike "Chocolatey was found but is not run: $Path is not a program on a fixed drive*"
    }

    It 'refuses a program on a <Type> drive' -ForEach @(
        @{ Type = 'Network' }
        @{ Type = 'Removable' }
    ) {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)
        $script:DriveType = [System.IO.DriveType]$Type
        Mock Get-ChocolateyDriveType { $script:DriveType } -ModuleName ChocolateyTrust

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -BeLike '*not a program on a fixed drive*'
    }

    It 'says who could replace the program of a folder others can change' {
        $folder = script:New-TestFolder -Grant "*$($script:Users):(OI)(CI)M"
        $script:Found = script:New-Program -Folder $folder

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -BeLike "*$folder can be changed by *, who could replace the program*take $folder out of PATH."
    }

    It 'names the parent that lets others replace the folder' {
        $parent = script:New-TestFolder -Grant "*$($script:Users):(OI)(CI)M"
        $folder = script:New-TestFolder -Path (Join-Path $parent 'tools')
        $script:Found = script:New-Program -Folder $folder

        (script:Get-Answer).Refusal | Should -BeLike "*$parent, above $folder, can be changed by *who could replace this folder*"
    }

    It 'refuses a folder reached through a junction' {
        $target = script:New-TestFolder
        $null = script:New-Program -Folder $target
        $link = Join-Path $TestDrive "link $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Junction -Path $link -Target $target
        try {
            $script:Found = Join-Path $link 'choco.exe'

            (script:Get-Answer).Refusal | Should -BeLike "*$link is a link or junction, so what it leads to can change*"
        }
        finally {
            [System.IO.Directory]::Delete($link)
        }
    }

    It 'accepts a shim whose target only trusted accounts can change' {
        $parent = script:New-TestFolder
        $null = script:New-Program -Folder $parent
        $script:Found = script:New-Program -Folder (script:New-TestFolder -Path (Join-Path $parent 'bin'))

        (script:Get-Answer).Program | Should -Be $script:Found
    }

    It 'refuses a shim whose target others can change' {
        $parent = script:New-TestFolder
        $target = script:New-Program -Folder $parent
        $null = & icacls.exe $target /grant "*$($script:Users):M"
        $script:Found = script:New-Program -Folder (script:New-TestFolder -Path (Join-Path $parent 'bin'))

        (script:Get-Answer).Refusal | Should -BeLike "*$target can be changed by *"
    }

    It 'judges the folder of the shim target as a program folder, not only as a parent' {
        # Adding files is allowed above a program folder, never in one
        $parent = script:New-TestFolder -Grant "*$($script:Users):(CI)(WD,AD)"
        $folder = script:New-TestFolder -Path (Join-Path $parent 'bin')
        $script:Found = script:New-Program -Folder $folder
        (script:Get-Answer).Program | Should -Be $script:Found

        $null = script:New-Program -Folder $parent

        (script:Get-Answer).Refusal | Should -BeLike "*$parent can be changed by *who could replace the program*"
    }

    It 'judges ..\choco.exe for a program in <Name>' -ForEach @(
        @{ Name = 'bin' }
        @{ Name = 'Redirects' }
    ) {
        $parent = script:New-TestFolder -Grant '*S-1-1-0:(CI)(WD,AD)'
        $script:Found = script:New-Program -Folder (script:New-TestFolder -Path (Join-Path $parent $Name))
        $null = script:New-Program -Folder $parent

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -BeLike "*$parent can be changed by *"
    }

    It 'does not judge ..\choco.exe for a program in another folder' {
        $parent = script:New-TestFolder -Grant '*S-1-1-0:(CI)(WD,AD)'
        $script:Found = script:New-Program -Folder (script:New-TestFolder -Path (Join-Path $parent 'other'))
        $null = script:New-Program -Folder $parent

        (script:Get-Answer).Program | Should -Be $script:Found
    }

    It 'still refuses when the text of the refusal cannot be read' {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)
        Mock Assert-ChocolateyProgramTrusted { throw 'fixture reason' } -ModuleName ChocolateyTrust
        Mock Get-LogString { throw 'no texts' } -ModuleName ChocolateyTrust

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -Be 'Chocolatey was found but is not run: fixture reason'
    }

    It 'still refuses, and warns, when the report throws' {
        $script:Found = '\\server\share\choco.exe'
        Mock Write-Status { throw 'no logger' } -ModuleName ChocolateyTrust

        $first = @(script:Get-Answer 3>&1)
        $second = @(script:Get-Answer 3>&1)

        $warnings = @($first | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        $warnings.Count | Should -Be 1
        $warnings[0].Message | Should -BeLike '*not a program on a fixed drive*'
        $answer = $first | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] }
        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -Be $warnings[0].Message
        @($second | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should -Be 0
        Should -Invoke Write-Status -ModuleName ChocolateyTrust -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' }
        Should -Invoke Write-Status -ModuleName ChocolateyTrust -Times 1 -Exactly -ParameterFilter { $Level -eq 'Verbose' }
    }

    It 'turns an error while judging into a refusal with its text' {
        $script:Found = script:New-Program -Folder (script:New-TestFolder)
        Mock Assert-ChocolateyDirectoryTrusted { throw 'the access list cannot be read' } -ModuleName ChocolateyTrust

        $answer = script:Get-Answer

        $answer.Program | Should -BeNullOrEmpty
        $answer.Refusal | Should -Be 'Chocolatey was found but is not run: the access list cannot be read'
    }

    It 'warns once for each reason' {
        $script:Found = '\\server\share\choco.exe'
        $null = script:Get-Answer
        $null = script:Get-Answer
        $script:Found = '\\server\other\choco.exe'
        $null = script:Get-Answer

        Should -Invoke Write-Status -ModuleName ChocolateyTrust -Times 2 -Exactly -ParameterFilter { $Level -eq 'Warning' }
        Should -Invoke Write-Status -ModuleName ChocolateyTrust -Times 1 -Exactly -ParameterFilter { $Level -eq 'Verbose' }
    }

    It 'accepts a repaired folder at the next check' {
        $folder = script:New-TestFolder -Grant "*$($script:Users):(OI)(CI)M"
        $script:Found = script:New-Program -Folder $folder
        (script:Get-Answer).Refusal | Should -Not -BeNullOrEmpty

        $null = & icacls.exe $folder /remove "*$($script:Users)"

        (script:Get-Answer).Program | Should -Be $script:Found
    }
}

Describe 'Lookup of choco through PATH' {
    BeforeAll {
        $script:SavedPath = $env:PATH
        $script:SavedExtensions = $env:PATHEXT

        function script:Find-Program {
            param([string[]]$Entry)
            $env:PATH = $Entry -join ';'
            InModuleScope ChocolateyTrust { Get-ChocolateyCommandPath }
        }
    }

    BeforeEach {
        $script:Base = Join-Path $TestDrive "l $([guid]::NewGuid().ToString('N'))"
        $script:Folder = Join-Path $script:Base 'a'
        $null = New-Item -ItemType Directory -Path $script:Folder -Force
        $script:Exe = Join-Path $script:Folder 'choco.exe'
        'program' | Set-Content -LiteralPath $script:Exe
        Push-Location -LiteralPath $script:Base
    }

    AfterEach {
        Pop-Location
        $env:PATH = $script:SavedPath
        $env:PATHEXT = $script:SavedExtensions
    }

    It 'does not follow <Name>' -ForEach @(
        @{ Name = 'a leading space'; Entry = { " $($script:Folder)" } }
        @{ Name = 'a trailing space'; Entry = { "$($script:Folder) " } }
        @{ Name = 'a quoted entry'; Entry = { "`"$($script:Folder)`"" } }
        @{ Name = 'a relative entry'; Entry = { 'a' } }
        @{ Name = 'the current folder'; Entry = { '.' } }
        @{ Name = 'a folder without a drive'; Entry = { $script:Folder.Substring(2) } }
        @{ Name = 'a drive-relative entry'; Entry = { "$($script:Folder.Substring(0, 2))a" } }
    ) {
        if ($Name -eq 'the current folder') { Set-Location -LiteralPath $script:Folder }

        script:Find-Program -Entry (& $Entry) | Should -BeNullOrEmpty
    }

    It 'goes on to a full path entry after entries it skips' {
        script:Find-Program -Entry '', 'a', " $($script:Folder)", 'C:\inva|id<>', $script:Folder | Should -BeExactly $script:Exe
    }

    It 'takes the first folder of PATH' {
        $second = Join-Path $script:Base 'b'
        $null = New-Item -ItemType Directory -Path $second
        'program' | Set-Content -LiteralPath (Join-Path $second 'choco.exe')

        script:Find-Program -Entry $script:Folder, $second | Should -BeExactly $script:Exe
    }

    It 'does not read PATHEXT, whatever it holds' {
        $env:PATHEXT = '\..\cmd.exe;.COM;.EXE'
        $system = [Environment]::SystemDirectory

        script:Find-Program -Entry $system, $script:Folder | Should -BeExactly $script:Exe

        Remove-Item -LiteralPath $script:Exe

        script:Find-Program -Entry $system, $script:Folder | Should -BeNullOrEmpty
    }

    It 'passes over <Name>, and finds a later choco.exe' -ForEach @(
        @{ Name = 'choco.cmd' }
        @{ Name = 'choco.bat' }
        @{ Name = 'choco.com' }
        @{ Name = 'choco.ps1' }
        @{ Name = 'choco' }
        @{ Name = 'a folder named choco.exe' }
    ) {
        $first = Join-Path $script:Base 'first'
        $null = New-Item -ItemType Directory -Path $first
        if ($Name -eq 'a folder named choco.exe') {
            $null = New-Item -ItemType Directory -Path (Join-Path $first 'choco.exe')
        }
        else {
            'other' | Set-Content -LiteralPath (Join-Path $first $Name)
        }

        script:Find-Program -Entry $first | Should -BeNullOrEmpty
        script:Find-Program -Entry $first, $script:Folder | Should -BeExactly $script:Exe
    }

    Context 'a path Windows would read as another one' {
        BeforeAll {
            # Only the \\?\ prefix creates, and removes, names that end in a space or a dot
            function script:New-LiteralProgram {
                param([string]$Folder)
                $path = "\\?\$($script:Base)\$Folder"
                $null = [System.IO.Directory]::CreateDirectory($path)
                [System.IO.File]::WriteAllText("$path\choco.exe", 'program')
            }
        }

        AfterEach {
            [System.IO.Directory]::Delete("\\?\$($script:Base)", $true)
        }

        It "skips '<Entry>', and finds a later choco.exe" -ForEach @(
            @{ Entry = 'good \'; Folder = 'good ' }
            @{ Entry = 'good..\'; Folder = 'good..' }
            @{ Entry = 'base \inner'; Folder = 'base \inner' }
            @{ Entry = 'good::$INDEX_ALLOCATION'; Folder = 'good' }
        ) {
            script:New-LiteralProgram -Folder $Folder
            $ambiguous = "$($script:Base)\$Entry"

            script:Find-Program -Entry $ambiguous | Should -BeNullOrEmpty
            script:Find-Program -Entry $ambiguous, $script:Folder | Should -BeExactly $script:Exe
        }

        It "follows '<Folder>'" -ForEach @(
            @{ Folder = '.tools' }
            @{ Folder = 'my.tools v1.2' }
        ) {
            script:New-LiteralProgram -Folder $Folder

            script:Find-Program -Entry "$($script:Base)\$Folder", $script:Folder |
                Should -BeExactly "$($script:Base)\$Folder\choco.exe"
        }
    }
}

Describe 'Get-ChocolateyLibraryPath' {
    BeforeAll {
        $script:SavedPath = $env:PATH

        function script:New-Install {
            param([string]$ProgramFolder)
            $root = Join-Path $TestDrive "i $([guid]::NewGuid().ToString('N'))"
            $null = New-Item -ItemType Directory -Path (Join-Path $root 'lib') -Force
            if ($ProgramFolder) {
                $folder = Join-Path $root $ProgramFolder
                $null = New-Item -ItemType Directory -Path $folder -Force
                'program' | Set-Content -LiteralPath (Join-Path $folder 'choco.exe')
            }
            return $root
        }

        function script:Get-Library {
            InModuleScope ChocolateyTrust { Get-ChocolateyLibraryPath }
        }
    }

    BeforeEach {
        $script:Machine = $null
        Mock Get-ChocolateyMachineInstall { $script:Machine } -ModuleName ChocolateyTrust
        Remove-Item -LiteralPath 'Env:\ChocolateyInstall' -ErrorAction SilentlyContinue
        $env:PATH = Join-Path $TestDrive 'nothing'
    }

    AfterEach {
        $env:PATH = $script:SavedPath
    }

    It 'takes ChocolateyInstall of the process, then of the machine, then of PATH' {
        $process = script:New-Install
        $script:Machine = script:New-Install
        $found = script:New-Install -ProgramFolder 'bin'
        $env:PATH = Join-Path $found 'bin'
        $env:ChocolateyInstall = $process

        script:Get-Library | Should -Be (Join-Path $process 'lib')
        $env:ChocolateyInstall = Join-Path $TestDrive 'gone'
        script:Get-Library | Should -Be (Join-Path $script:Machine 'lib')
        $script:Machine = $null
        script:Get-Library | Should -Be (Join-Path $found 'lib')
    }

    It 'finds it next to a program in <Name>' -ForEach @(
        @{ Name = 'bin' }
        @{ Name = 'redirects' }
        @{ Name = '.' }
    ) {
        $root = script:New-Install -ProgramFolder $Name
        $env:PATH = [System.IO.Path]::GetFullPath((Join-Path $root $Name))

        script:Get-Library | Should -Be (Join-Path $root 'lib')
    }

    It 'does not look above another folder' {
        $env:PATH = Join-Path (script:New-Install -ProgramFolder 'other') 'other'

        script:Get-Library | Should -BeNullOrEmpty
    }

    It 'searches PATH again only when PATH changes' {
        $root = script:New-Install -ProgramFolder 'bin'
        $env:PATH = Join-Path $root 'bin'
        Mock Get-ChocolateyCommandPath { Join-Path $env:PATH 'choco.exe' } -ModuleName ChocolateyTrust

        script:Get-Library | Should -Be (Join-Path $root 'lib')
        script:Get-Library | Should -Be (Join-Path $root 'lib')
        Should -Invoke Get-ChocolateyCommandPath -ModuleName ChocolateyTrust -Times 1 -Exactly

        $env:PATH = "$($env:PATH);"
        $null = script:Get-Library
        Should -Invoke Get-ChocolateyCommandPath -ModuleName ChocolateyTrust -Times 2 -Exactly
    }
}

Describe 'A refusal after SourceHealthCheck is loaded' {
    It 'comes back with its reason in <Engine>' -ForEach @(
        @{ Engine = 'pwsh.exe' }
        @{ Engine = 'powershell.exe' }
    ) {
        $bin = Join-Path $TestDrive "s $([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $bin
        'program' | Set-Content -LiteralPath (Join-Path $bin 'choco.exe')
        $script = Join-Path $TestDrive 'refusal after health check.ps1'
        # SourceHealthCheck imports the texts again with -Force, which removes them for the others
        @'
$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$env:LOCALAPPDATA = '{2}'
foreach ($name in 'Core\Localization', 'Core\ChocolateyTrust', 'Modules\SourceHealthCheck') {{ Import-Module "{0}\$name.psm1" }}
$env:PATH = '{1}'
& (Get-Module ChocolateyTrust -All | Select-Object -First 1) {{
    function script:Test-ElevatedProcess {{ $true }}
    function script:Get-ChocolateyDriveType {{ [System.IO.DriveType]::Network }}
    $answer = Get-RunnableChocolatey
    "program=[$($answer.Program)] refusal=$($answer.Refusal)"
}}
'@ -f $script:RepositoryRoot, $bin, $TestDrive | Set-Content -LiteralPath $script -Encoding UTF8

        $savedModulePath = $env:PSModulePath
        try {
            # Windows PowerShell started by pwsh would load the modules of pwsh
            if ($Engine -eq 'powershell.exe') { Remove-Item -LiteralPath 'Env:\PSModulePath' -ErrorAction SilentlyContinue }
            $output = (& $Engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script 2>&1 | Out-String) -replace '\s+', ' '
        }
        finally {
            $env:PSModulePath = $savedModulePath
        }

        $output | Should -BeLike '*program=`[`] refusal=Chocolatey was found but is not run: *not a program on a fixed drive*'
    }
}

Describe 'Resolve-DetectionProgram' {
    BeforeEach {
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = 'C:\judged\choco.exe'; Refusal = $null } } -ModuleName ChocolateyTrust
    }

    It 'gives the judged program to a rule that names <Command>' -ForEach @(
        @{ Command = 'choco' }
        @{ Command = 'CHOCO.EXE' }
        @{ Command = 'C:\elsewhere\choco.exe' }
    ) {
        (Resolve-DetectionProgram -FilePath $Command).Program | Should -Be 'C:\judged\choco.exe'
    }

    It 'returns another command as given' {
        $answer = Resolve-DetectionProgram -FilePath 'git'

        $answer.Program | Should -Be 'git'
        $answer.Refusal | Should -BeNullOrEmpty
        Should -Invoke Get-RunnableChocolatey -ModuleName ChocolateyTrust -Times 0 -Exactly
    }
}

Describe 'Texts of a refused run' {
    It 'has <Key> in English and in French' -ForEach @(
        @{ Key = 'refused' }
        @{ Key = 'run_untrusted' }
        @{ Key = 'run_untrusted_parent' }
        @{ Key = 'run_link' }
        @{ Key = 'run_not_local' }
    ) {
        $texts = foreach ($locale in 'en', 'fr') {
            $path = Join-Path $script:RepositoryRoot "Config\Locales\$locale.json"
            (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json).prerequisites.chocolatey.$Key
        }

        $texts[0] | Should -Not -BeNullOrEmpty
        $texts[1] | Should -Not -BeNullOrEmpty
        $texts[1] | Should -Not -Be $texts[0]
    }
}

Describe 'No script runs choco by its name' {
    BeforeAll {
        $script:ChocoNames = @('choco', 'choco.exe')

        function script:Get-GuardedScript {
            param([string]$Root)
            Get-ChildItem -LiteralPath $Root -File | Where-Object { $_.Extension -in '.ps1', '.psm1' }
            foreach ($folder in 'Core', 'Modules', 'Tools') {
                $path = Join-Path $Root $folder
                if (Test-Path -LiteralPath $path) {
                    Get-ChildItem -LiteralPath $path -File -Recurse | Where-Object { $_.Extension -in '.ps1', '.psm1' }
                }
            }
        }

        function script:Test-ChocoLiteral {
            param($Ast)
            $Ast -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $script:ChocoNames -contains ($Ast.Value -split '[\\/]')[-1]
        }

        # Line of every command that starts choco without a path the trust check gave
        function script:Find-ChocoByName {
            param([System.IO.FileInfo]$File)
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$tokens, [ref]$errors)
            $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($command in $commands) {
                $elements = $command.CommandElements
                $name = $command.GetCommandName()
                $found = $name -and $script:ChocoNames -contains ($name -split '[\\/]')[-1]
                for ($i = 1; $i -lt $elements.Count; $i++) {
                    $element = $elements[$i]
                    if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -eq 'FilePath') {
                        $value = if ($element.Argument) { $element.Argument } elseif ($i + 1 -lt $elements.Count) { $elements[$i + 1] }
                        if ($value -and (script:Test-ChocoLiteral -Ast $value)) { $found = $true }
                    }
                }
                if ($name -eq 'Start-Process' -and $elements.Count -gt 1 -and (script:Test-ChocoLiteral -Ast $elements[1])) { $found = $true }
                if ($found) { "$($File.Name):$($command.Extent.StartLineNumber)" }
            }
        }
    }

    It 'holds no such command' {
        $found = @(script:Get-GuardedScript -Root $script:RepositoryRoot | ForEach-Object { script:Find-ChocoByName -File $_ })

        $found | Should -BeNullOrEmpty
    }

    It 'reaches the files of the subfolders' {
        $scanned = @(script:Get-GuardedScript -Root $script:RepositoryRoot | ForEach-Object { $_.FullName })

        foreach ($relative in 'Core\ChocolateyTrust.psm1', 'Modules\InstallationMethods.psm1', 'Tools\Test-CatalogFreshness.ps1') {
            $scanned | Should -Contain (Join-Path $script:RepositoryRoot $relative)
        }
    }

    It 'finds a planted example, in a nested folder too' {
        $root = Join-Path $TestDrive 'planted'
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'Modules\deep') -Force
        @'
choco list
& 'C:\tools\choco.exe' --version
Invoke-NativeCommandUtf8 -FilePath 'choco' -ArgumentList @('list')
Invoke-ExternalProcess -FilePath:'choco.exe'
Start-Process choco
& $choco.Program list
Get-Command -Name 'choco'
'@ | Set-Content -LiteralPath (Join-Path $root 'Modules\deep\planted.ps1')

        $found = @(script:Get-GuardedScript -Root $root | ForEach-Object { script:Find-ChocoByName -File $_ })

        $found | Should -Be @(1..5 | ForEach-Object { "planted.ps1:$_" })
    }
}
