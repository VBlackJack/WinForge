<#
.SYNOPSIS
    Pester tests for the decision on which packaged program SYSTEM may run

.DESCRIPTION
    A fake WindowsApps folder under TestDrive; the access lists, the signature, the drive type
    and the account are mocked. No winget is needed or run. The access lists of a real App
    Installer package, read as SYSTEM, are part of the tests.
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
    Get-Module PackagedProgramTrust -All | Remove-Module -Force

    $script:SavedTmp = $env:TMP
    $script:SavedTemp = $env:TEMP

    $script:Base = (Get-Item -LiteralPath $TestDrive).FullName
    $script:Name = 'Microsoft.DesktopAppInstaller'
    $script:Trusted = 'O:SYG:SYD:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)'
    $script:UserSid = 'S-1-5-21-1111111111-2222222222-3333333333-1001'

    # Read as SYSTEM on an x64 machine with App Installer 1.26.510.0
    $script:RealWindowsApps = 'O:S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464G:S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464D:PAI(A;OICI;0x1200a9;;;RC)(A;OICI;FA;;;SY)(A;OICI;0x1200a9;;;LS)(A;OICI;0x1200a9;;;NS)(A;CI;0x1200a9;;;BA)(XA;;0x1200a9;;;BU;(Exists WIN://SYSAPPID))(A;OICI;FA;;;S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464)(A;OICI;0x1200a9;;;S-1-15-3-1024-3635283841-2530182609-996808640-1887759898-3848208603-3313616867-983405619-2501854204)'
    $script:RealPackage = 'O:BAG:S-1-5-21-3475284457-548427281-1584204427-513D:AI(XA;OICI;0x1200a9;;;BU;(WIN://SYSAPPID Contains "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe"))(A;OICI;FR;;;BU)(A;OICI;0x1200a9;;;S-1-15-3-2473817148-3930944034-1235795307-187980641-3967865409-1804095407-1113801530)(A;OICIID;FA;;;S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464)(A;OICIID;0x1200a9;;;S-1-15-3-1024-3635283841-2530182609-996808640-1887759898-3848208603-3313616867-983405619-2501854204)(A;OICIID;FA;;;SY)(A;CIID;0x1200a9;;;BA)(A;OICIID;0x1200a9;;;LS)(A;OICIID;0x1200a9;;;NS)(A;OICIID;0x1200a9;;;RC)'
    $script:RealProgram = 'O:BAG:S-1-5-21-3475284457-548427281-1584204427-513D:AI(XA;ID;0x1200a9;;;BU;(WIN://SYSAPPID Contains "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe"))(A;ID;0x1200a9;;;S-1-15-3-2473817148-3930944034-1235795307-187980641-3967865409-1804095407-1113801530)(A;ID;FR;;;BU)(A;ID;FA;;;S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464)(A;ID;0x1200a9;;;S-1-15-3-1024-3635283841-2530182609-996808640-1887759898-3848208603-3313616867-983405619-2501854204)(A;ID;FA;;;SY)(A;ID;0x1200a9;;;LS)(A;ID;0x1200a9;;;NS)(A;ID;0x1200a9;;;RC)'

    function script:New-Package {
        param([string]$Version, [string]$Arch = 'x64', [switch]$Empty)

        $folder = Join-Path $script:Apps "$($script:Name)_${Version}_${Arch}__8wekyb3d8bbwe"
        $null = New-Item -ItemType Directory -Path $folder -Force
        if (-not $Empty) {
            foreach ($file in 'winget.exe', 'WindowsPackageManager.dll') { Set-Content -LiteralPath (Join-Path $folder $file) -Value 'x' }
        }
        return $folder
    }

    function script:Get-Answer {
        Get-TrustedPackagedProgram -PackageName $script:Name -Executable 'winget.exe' -MinimumVersion '1.26.510.0' `
            -SignedFile 'winget.exe', 'WindowsPackageManager.dll' -RuntimeFile 'MSVCP140.dll'
    }
}

AfterAll {
    $env:TMP = $script:SavedTmp
    $env:TEMP = $script:SavedTemp
    Get-Module PackagedProgramTrust -All | Remove-Module -Force
}

Describe 'PackagedProgramTrust' {
    BeforeEach {
        # A new module for each test: accepted programs and refusals are kept for the session
        Import-Module (Join-Path $script:RepositoryRoot 'Core\PackagedProgramTrust.psm1') -Force

        $script:Case = Join-Path $script:Base ([guid]::NewGuid().ToString('N'))
        $script:ProgramFiles = Join-Path $script:Case 'pf'
        $script:Apps = Join-Path $script:ProgramFiles 'WindowsApps'
        $script:System32 = Join-Path $script:Case 'system32'
        # Its own parent, which is not one of the package
        $script:TmpParent = Join-Path $script:Case 'holder'
        $script:Tmp = Join-Path $script:TmpParent 'tmp'
        foreach ($folder in $script:Apps, $script:System32, $script:Tmp) { $null = New-Item -ItemType Directory -Path $folder -Force }
        foreach ($file in 'MSVCP140.dll', 'VCRUNTIME140.dll', 'VCRUNTIME140_1.dll', 'CONCRT140.dll') {
            Set-Content -LiteralPath (Join-Path $script:System32 $file) -Value 'x'
        }
        $env:TMP = $script:Tmp
        $env:TEMP = $script:Tmp

        $script:Sddl = @{}
        $script:Status = 'Valid'
        $script:Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, C=US'
        $script:IsSystem = $true
        $script:VersionExit = 0
        $script:VersionTimedOut = $false

        Mock Write-Status { } -ModuleName PackagedProgramTrust
        Mock Get-ProgramFilesDirectory { $script:ProgramFiles } -ModuleName PackagedProgramTrust
        Mock Get-PackagedProgramSystemDirectory { $script:System32 } -ModuleName PackagedProgramTrust
        Mock Get-PackagedProgramDriveType { [System.IO.DriveType]::Fixed } -ModuleName PackagedProgramTrust
        Mock Get-PackagedProgramDescriptor {
            $text = if ($script:Sddl.ContainsKey($Path)) { $script:Sddl[$Path] } else { $script:Trusted }
            [System.Security.AccessControl.RawSecurityDescriptor]::new($text)
        } -ModuleName PackagedProgramTrust
        Mock Get-PackagedProgramSignature {
            [pscustomobject]@{
                Status            = $script:Status
                SignerCertificate = [pscustomobject]@{
                    SubjectName = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($script:Subject)
                }
            }
        } -ModuleName PackagedProgramTrust
        Mock Test-SystemAccount { $script:IsSystem } -ModuleName PackagedProgramTrust
        Mock Invoke-NativeCommandUtf8 {
            [pscustomobject]@{ Output = 'v1.26.510'; ExitCode = $script:VersionExit; TimedOut = $script:VersionTimedOut }
        } -ModuleName PackagedProgramTrust
    }

    Context 'Exported commands' {
        It 'lets the other modules ask whether the session is SYSTEM' {
            (Get-Module PackagedProgramTrust).ExportedFunctions.Keys | Should -Contain 'Test-SystemAccount'
        }
    }

    Context 'Get-TrustedPackagedProgram' {
        It 'gives the program of a package only trusted accounts control' {
            $package = New-Package '1.26.510.0'

            $answer = Get-Answer

            $answer.Program | Should -Be (Join-Path $package 'winget.exe')
            $answer.Refusal | Should -BeNullOrEmpty
        }

        It 'finds nothing without a WindowsApps folder' {
            $script:ProgramFiles = Join-Path $script:Case 'elsewhere'

            $answer = Get-Answer

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeNullOrEmpty
        }

        It 'refuses a WindowsApps folder it cannot list' {
            Mock Get-ChildItem { throw 'Access is denied.' } -ModuleName PackagedProgramTrust

            $answer = Get-Answer

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike '*Access is denied*'
        }

        It 'counts no bundle folder, even with a higher version' {
            $package = New-Package '1.26.510.0'
            $null = New-Package '9.0.0.0' -Arch 'neutral_~'

            (Get-Answer).Program | Should -Be (Join-Path $package 'winget.exe')
        }

        It 'compares versions as versions, not as text' {
            $null = New-Package '1.9.0.0'
            $newer = New-Package '1.27.0.0' -Arch 'arm64'

            (Get-Answer).Program | Should -Be (Join-Path $newer 'winget.exe')
        }

        It 'takes the highest folder that holds the program' {
            $package = New-Package '1.26.510.0'
            $null = New-Package '2.0.0.0' -Empty

            (Get-Answer).Program | Should -Be (Join-Path $package 'winget.exe')
        }

        It 'tries no older version when the highest is refused' {
            $null = New-Package '1.26.510.0'
            $newer = New-Package '1.27.0.0'
            $script:Sddl[$newer] = 'O:SYG:SYD:(A;;FA;;;BU)'

            $answer = Get-Answer

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike "*$newer*can be changed by*"
        }

        It 'refuses a version older than the minimum' {
            $null = New-Package '1.25.390.0'

            (Get-Answer).Refusal | Should -BeLike '*is too old: version 1.26.510.0 or later*'
        }

        It 'refuses a program that is not on a fixed drive' {
            $null = New-Package '1.26.510.0'
            Mock Get-PackagedProgramDriveType { [System.IO.DriveType]::Network } -ModuleName PackagedProgramTrust

            (Get-Answer).Refusal | Should -BeLike '*is not on a fixed drive*'
        }

        It 'refuses a junction above the program' {
            $real = Join-Path $script:Case 'real'
            $script:Apps = Join-Path $real 'WindowsApps'
            $null = New-Package '1.26.510.0'
            $link = Join-Path $script:Case 'link'
            $null = New-Item -ItemType Junction -Path $link -Target $real
            $script:ProgramFiles = $link

            (Get-Answer).Refusal | Should -BeLike "*$link is a link or junction*"
        }

        It 'refuses a junction inside the package' {
            $package = New-Package '1.26.510.0'
            $inside = Join-Path $package 'inside'
            $null = New-Item -ItemType Junction -Path $inside -Target $script:Tmp

            (Get-Answer).Refusal | Should -BeLike "*$inside is a link or junction*"
        }

        It 'refuses a file deep in the package, hidden or not, that users can change' {
            $package = New-Package '1.26.510.0'
            $deep = Join-Path $package 'a\b'
            $null = New-Item -ItemType Directory -Path $deep -Force
            $file = Join-Path $deep 'helper.dll'
            Set-Content -LiteralPath $file -Value 'x'
            (Get-Item -LiteralPath $file).Attributes = 'Hidden'
            $script:Sddl[$file] = 'O:SYG:SYD:(A;;FA;;;SY)(A;;0x2;;;BU)'

            (Get-Answer).Refusal | Should -BeLike "*$file can be changed by*"
        }

        It 'refuses a signature that is not valid' {
            $null = New-Package '1.26.510.0'
            $script:Status = 'HashMismatch'

            (Get-Answer).Refusal | Should -BeLike '*no valid signature of Microsoft Corporation (HashMismatch)*'
        }

        It 'is not fooled by a signer whose name holds the organization' {
            $null = New-Package '1.26.510.0'
            $script:Subject = 'CN="Evil, O=Microsoft Corporation", O=Contoso'

            (Get-Answer).Refusal | Should -BeLike '*no valid signature of Microsoft Corporation*'
        }

        It 'refuses a missing signed file' {
            $package = New-Package '1.26.510.0'
            Remove-Item -LiteralPath (Join-Path $package 'WindowsPackageManager.dll')

            (Get-Answer).Refusal | Should -BeLike '*WindowsPackageManager.dll has no valid signature*'
        }

        It 'refuses an incomplete Visual C++ runtime' {
            $null = New-Package '1.26.510.0'
            Remove-Item -LiteralPath (Join-Path $script:System32 'MSVCP140.dll')

            (Get-Answer).Refusal | Should -BeLike '*runtime is not complete*MSVCP140.dll*'
        }

        It 'refuses when judging fails, instead of finding nothing' {
            $null = New-Package '1.26.510.0'
            Mock Get-PackagedProgramDescriptor { throw 'cannot read' } -ModuleName PackagedProgramTrust

            $answer = Get-Answer

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike '*cannot read*'
        }

        It 'keeps an accepted program and does not judge it again' {
            $package = New-Package '1.26.510.0'
            (Get-Answer).Program | Should -Not -BeNullOrEmpty
            $script:Sddl[$package] = 'O:SYG:SYD:(A;;FA;;;BU)'

            (Get-Answer).Program | Should -Be (Join-Path $package 'winget.exe')
        }

        It 'judges again after a refusal' {
            $package = New-Package '1.26.510.0'
            $script:Sddl[$package] = 'O:SYG:SYD:(A;;FA;;;BU)'
            (Get-Answer).Program | Should -BeNullOrEmpty
            $script:Sddl = @{}

            (Get-Answer).Program | Should -Be (Join-Path $package 'winget.exe')
        }
    }

    Context 'The access lists of a real package' {
        BeforeEach {
            $script:Package = New-Package '1.26.510.0'
            $script:Sddl[$script:Apps] = $script:RealWindowsApps
            $script:Sddl[$script:Package] = $script:RealPackage
            $script:Sddl[(Join-Path $script:Package 'winget.exe')] = $script:RealProgram
        }

        It 'are accepted' {
            $answer = Get-Answer

            $answer.Refusal | Should -BeNullOrEmpty
            $answer.Program | Should -Not -BeNullOrEmpty
        }

        It 'are refused once <Case>' -ForEach @(
            @{ Case = 'users may write in the package'; Folder = 'package'; Add = '(A;;FA;;;BU)' }
            @{ Case = 'a creator owner entry allows writing'; Folder = 'package'; Add = '(A;;FA;;;CO)' }
            @{ Case = 'users may delete below WindowsApps'; Folder = 'apps'; Add = '(A;;0x40;;;BU)' }
        ) {
            $target = if ($Folder -eq 'apps') { $script:Apps } else { $script:Package }
            $script:Sddl[$target] = $script:Sddl[$target] + $Add

            (Get-Answer).Refusal | Should -BeLike "*$target can be changed by*"
        }

        It 'are refused once a user owns the package' {
            $script:Sddl[$script:Package] = $script:RealPackage.Replace('O:BA', "O:$($script:UserSid)")

            (Get-Answer).Refusal | Should -BeLike '*can be changed by*'
        }

        It 'accept users who only add files to a parent' {
            $script:Sddl[$script:ProgramFiles] = $script:Trusted + '(A;;0x2;;;BU)'

            (Get-Answer).Refusal | Should -BeNullOrEmpty
        }
    }

    Context 'Get-RunnableWinGet outside SYSTEM' {
        BeforeEach {
            $script:IsSystem = $false
        }

        It 'runs winget by name, as before, when the command is there' {
            Mock Get-Command { [pscustomobject]@{ Name = 'winget' } } -ModuleName PackagedProgramTrust -ParameterFilter { $Name -eq 'winget' }

            $answer = Get-RunnableWinGet

            $answer.Program | Should -Be 'winget'
            $answer.Refusal | Should -BeNullOrEmpty
            $answer.MachineScope | Should -BeFalse
            @($answer.ScopeArguments).Count | Should -Be 0
            $answer.QueryTimeoutSeconds | Should -Be 0
            Should -Invoke Get-PackagedProgramDescriptor -ModuleName PackagedProgramTrust -Times 0 -Exactly
        }

        It 'has no program when the command is not there' {
            Mock Get-Command { } -ModuleName PackagedProgramTrust -ParameterFilter { $Name -eq 'winget' }

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeNullOrEmpty
        }

        It 'ignores Stop-WinGetUse' {
            Mock Get-Command { [pscustomobject]@{ Name = 'winget' } } -ModuleName PackagedProgramTrust -ParameterFilter { $Name -eq 'winget' }

            Stop-WinGetUse -Seconds 180

            (Get-RunnableWinGet).Program | Should -Be 'winget'
        }
    }

    Context 'Get-RunnableWinGet as SYSTEM' {
        It 'runs the judged program for all accounts, with a time limit' {
            $package = New-Package '1.26.510.0'

            $answer = Get-RunnableWinGet

            $answer.Program | Should -Be (Join-Path $package 'winget.exe')
            $answer.MachineScope | Should -BeTrue
            $answer.ScopeArguments | Should -Be @('--scope', 'machine')
            $answer.QueryTimeoutSeconds | Should -Be 180
        }

        It 'is for all accounts even without a program, and never looks in PATH' {
            Mock Get-Command { [pscustomobject]@{ Name = 'winget' } } -ModuleName PackagedProgramTrust -ParameterFilter { $Name -eq 'winget' }

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeNullOrEmpty
            $answer.MachineScope | Should -BeTrue
            Should -Invoke Get-Command -ModuleName PackagedProgramTrust -Times 0 -Exactly -ParameterFilter { $Name -eq 'winget' }
        }

        It 'refuses without a temporary folder' {
            $null = New-Package '1.26.510.0'
            Remove-Item -LiteralPath 'Env:\TMP', 'Env:\TEMP'

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike 'WinGet was found but is not run: no temporary folder*'
        }

        It 'refuses a temporary folder others can change, TMP before TEMP' {
            $null = New-Package '1.26.510.0'
            $env:TEMP = $script:Case
            $script:Sddl[$script:Tmp] = 'O:SYG:SYD:(A;;FA;;;BU)'

            (Get-RunnableWinGet).Refusal | Should -BeLike "*would run what it downloads to $($script:Tmp), which*"
        }

        It 'uses TEMP when TMP is empty' {
            $null = New-Package '1.26.510.0'
            Remove-Item -LiteralPath 'Env:\TMP'
            $script:Sddl[$script:Tmp] = 'O:SYG:SYD:(A;;FA;;;BU)'

            (Get-RunnableWinGet).Refusal | Should -BeLike "*downloads to $($script:Tmp)*"
        }

        It 'refuses a temporary folder whose parent others can replace' {
            $null = New-Package '1.26.510.0'
            $script:Sddl[$script:TmpParent] = 'O:SYG:SYD:(A;;0x40;;;BU)'

            (Get-RunnableWinGet).Refusal | Should -BeLike "*downloads to $($script:TmpParent), which*"
        }

        It 'judges the temporary folder again after an acceptance' {
            $null = New-Package '1.26.510.0'
            (Get-RunnableWinGet).Program | Should -Not -BeNullOrEmpty
            $script:Sddl[$script:Tmp] = 'O:SYG:SYD:(A;;FA;;;BU)'

            (Get-RunnableWinGet).Program | Should -BeNullOrEmpty
        }

        It 'refuses a program that does not start, and asks again the next time' {
            $null = New-Package '1.26.510.0'
            $script:VersionExit = -1073741515

            (Get-RunnableWinGet).Refusal | Should -BeLike '*does not start (code -1073741515)*'

            $script:VersionExit = 0
            (Get-RunnableWinGet).Program | Should -Not -BeNullOrEmpty
            (Get-RunnableWinGet).Program | Should -Not -BeNullOrEmpty
            Should -Invoke Invoke-NativeCommandUtf8 -ModuleName PackagedProgramTrust -Times 2 -Exactly -ParameterFilter {
                $ArgumentList -contains '--version' -and $TimeoutSeconds -eq 60
            }
        }

        It 'refuses a program that <Case>' -ForEach @(
            @{ Case = 'does not answer its version' }
            @{ Case = 'cannot be started' }
        ) {
            $null = New-Package '1.26.510.0'
            if ($Case -eq 'cannot be started') {
                Mock Invoke-NativeCommandUtf8 { throw 'not a valid application' } -ModuleName PackagedProgramTrust
            } else {
                $script:VersionTimedOut = $true
            }

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike 'WinGet was found but is not run: *'
        }

        It 'waits only once for a program that does not answer' {
            $null = New-Package '1.26.510.0'
            $script:VersionTimedOut = $true

            (Get-RunnableWinGet).Refusal | Should -BeLike '*does not start (code *'
            $second = Get-RunnableWinGet

            $second.Program | Should -BeNullOrEmpty
            $second.Refusal | Should -Be 'WinGet gave no answer in 60 seconds and is not used any more in this run.'
            Should -Invoke Invoke-NativeCommandUtf8 -ModuleName PackagedProgramTrust -Times 1 -Exactly
        }

        It 'refuses without <Dll> in System32' -ForEach @(
            @{ Dll = 'MSVCP140.dll' }
            @{ Dll = 'VCRUNTIME140.dll' }
            @{ Dll = 'VCRUNTIME140_1.dll' }
            @{ Dll = 'CONCRT140.dll' }
        ) {
            $null = New-Package '1.26.510.0'
            Remove-Item -LiteralPath (Join-Path $script:System32 $Dll)

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike "*runtime is not complete*$Dll*"
        }

        It 'refuses a package without WindowsPackageManager.dll' {
            $package = New-Package '1.26.510.0'
            Remove-Item -LiteralPath (Join-Path $package 'WindowsPackageManager.dll')

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike '*WindowsPackageManager.dll has no valid signature*'
        }

        It 'refuses an unsigned WindowsPackageManager.dll beside a signed winget.exe' {
            $null = New-Package '1.26.510.0'
            Mock Get-PackagedProgramSignature {
                [pscustomobject]@{
                    Status            = if ($Path -like '*WindowsPackageManager.dll') { 'NotSigned' } else { 'Valid' }
                    SignerCertificate = [pscustomobject]@{
                        SubjectName = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($script:Subject)
                    }
                }
            } -ModuleName PackagedProgramTrust

            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.Refusal | Should -BeLike '*WindowsPackageManager.dll has no valid signature of Microsoft Corporation (NotSigned)*'
        }

        It 'warns once for each refusal' {
            $null = New-Package '1.25.0.0'

            $first = (Get-RunnableWinGet).Refusal
            $second = (Get-RunnableWinGet).Refusal

            $second | Should -Be $first
            Should -Invoke Write-Status -ModuleName PackagedProgramTrust -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' }
            Should -Invoke Write-Status -ModuleName PackagedProgramTrust -Times 1 -Exactly -ParameterFilter { $Level -eq 'Verbose' }
        }

        It 'is not used any more after it gave no answer' {
            $null = New-Package '1.26.510.0'

            Stop-WinGetUse -Seconds 180
            $answer = Get-RunnableWinGet

            $answer.Program | Should -BeNullOrEmpty
            $answer.MachineScope | Should -BeTrue
            $answer.Refusal | Should -Be 'WinGet gave no answer in 180 seconds and is not used any more in this run.'
        }

        It 'still refuses when the module of the texts was removed' {
            $null = New-Package '1.25.0.0'
            Get-Module Localization -All | Remove-Module -Force

            try {
                (Get-RunnableWinGet).Refusal | Should -BeLike 'WinGet was found but is not run: *is too old*'
            } finally {
                Import-Module (Join-Path $script:RepositoryRoot 'Core\Localization.psm1') -Force
                Initialize-Localization -Locale 'en'
            }
        }
    }
}
