<#
.SYNOPSIS
    Pester tests for the profile name rule shared by the engine

.DESCRIPTION
    One table of names, run against ProfileManager, the console creator, the
    scheduler and the API request schema: a dot is allowed between two other
    allowed characters. Also covers the exact <name>.json lookup.

.NOTES
    Author: Julien Bombled
    Requires: Pester v5+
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

BeforeDiscovery {
    $script:AcceptedNames = @(
        'Base', 'Dev 1.2', 'my.profile', 'a.b.c', 'x.json', 'a_b-c 1',
        "Poste d$([char]0x00E9)veloppeur 2.0", ('a' * 64), (('a' * 62) + '.b')
    ) | ForEach-Object { @{ Name = $_ } }
    $script:RefusedNames = @(
        '', '.', '..', '.a', 'a.', 'a..b', 'a/b', 'a\b', '..\Base', 'a:b', 'a*', ('a' * 65), (('a' * 63) + '.b')
    ) | ForEach-Object { @{ Name = $_ } }
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\Core\Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot '..\Core\Localization.psm1') -Force -ErrorAction Stop
    Initialize-Localization -Locale 'en'
    foreach ($module in @('ProfileManager', 'WinForgeGUI', 'ScheduledDeployment', 'JsonSchemaValidation')) {
        Import-Module (Join-Path $PSScriptRoot "..\Modules\$module.psm1") -Force -ErrorAction Stop
    }
    $script:ApiSchema = Join-Path $PSScriptRoot '..\Schemas\api-deploy-request.schema.json'
    $script:ScheduleSchema = Join-Path $PSScriptRoot '..\Schemas\scheduled-deployments.schema.json'

    function New-ProfileFile {
        param([string]$Directory, [string]$Name, [string[]]$Applications = @(), [string[]]$Inherits = @(), [string]$ProfileName = $Name)
        $content = @{ Name = $ProfileName; Version = '1.0.0'; Applications = @($Applications); Inherits = @($Inherits) }
        $path = Join-Path $Directory "$Name.json"
        ConvertTo-Json -InputObject $content | Set-Content -LiteralPath $path -Encoding UTF8
        $path
    }

    function Test-ApiProfileName {
        param([string]$Name)
        (Test-JsonAgainstSchema -JsonContent (ConvertTo-Json -InputObject @{ profile = $Name }) -SchemaPath $script:ApiSchema).IsValid
    }

    function Test-ConsoleProfileName {
        param([string]$Name)
        & (Get-Module WinForgeGUI) {
            param($value)
            $value -match $script:ProfileNamePattern -and $value.Length -le $script:MaxProfileNameLength
        } $Name
    }

    function Get-ScheduledBundle {
        param([string]$Name, [string]$Directory)
        & (Get-Module ScheduledDeployment) {
            param($value, $folder)
            Get-ScheduledProfileBundle -ProfileName $value -Directories @($folder)
        } $Name $Directory
    }
}

Describe 'Profile name rule' {
    BeforeEach {
        $script:Directory = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
    }

    It 'accepts "<Name>" everywhere' -ForEach $script:AcceptedNames {
        $file = New-ProfileFile -Directory $script:Directory -Name $Name

        Get-ProfilePath -ProfileName $Name -ProfilesDirectory $script:Directory | Should -Be $file
        Test-ConsoleProfileName -Name $Name | Should -BeTrue
        (Get-ScheduledBundle -Name $Name -Directory $script:Directory).ContainsKey($Name) | Should -BeTrue
        Test-ApiProfileName -Name $Name | Should -BeTrue
    }

    It 'refuses "<Name>" everywhere' -ForEach $script:RefusedNames {
        Test-ConsoleProfileName -Name $Name | Should -BeFalse
        { New-ScheduledDeployment -ProfileName $Name -ScheduledTime (Get-Date).AddHours(1) } |
            Should -Throw -ErrorId 'ParameterArgumentValidationError*'
        # The API keeps its own, longer limit
        if ($Name.Length -le 64) { Test-ApiProfileName -Name $Name | Should -BeFalse }
    }

    # No file exists for these names: only the reason tells a refusal from a missing file
    It 'refuses "<Name>" for its name, not for a missing file' -ForEach @($script:RefusedNames | Where-Object { $_.Name }) {
        $key = if ($Name.Length -gt 64 -and $Name -notmatch '\.\.') { 'profile.validation.name_too_long' } else { 'profile.validation.invalid_name' }
        $expected = Get-LogString -Key $key -Parameters @{ Name = $Name }

        $refusal = { Get-ProfilePath -ProfileName $Name -ProfilesDirectory $script:Directory } | Should -Throw -PassThru
        $refusal.Exception.Message | Should -BeExactly $expected
        { Get-ScheduledBundle -Name $Name -Directory $script:Directory } |
            Should -Throw -ExceptionType ([System.IO.InvalidDataException])
    }

    It 'accepts an API name of 100 characters and refuses one of 101' {
        Test-ApiProfileName -Name ('a' * 100) | Should -BeTrue
        Test-ApiProfileName -Name ('a' * 101) | Should -BeFalse
    }

    It 'does not load the shorter name when the file of a too long name is there' {
        $name = ('a' * 60) + '.json'
        $null = New-ProfileFile -Directory $script:Directory -Name ('a' * 60)
        $null = New-ProfileFile -Directory $script:Directory -Name $name
        $expected = Get-LogString -Key 'profile.validation.name_too_long'

        { Get-ProfilePath -ProfileName $name -ProfilesDirectory $script:Directory } | Should -Throw -ExpectedMessage $expected
        { Get-ScheduledBundle -Name $name -Directory $script:Directory } |
            Should -Throw -ExceptionType ([System.IO.InvalidDataException])
    }

    It 'captures a parent written "Base" and "Base.json" once, as Base' {
        $null = New-ProfileFile -Directory $script:Directory -Name 'Base'
        $null = New-ProfileFile -Directory $script:Directory -Name 'Heir' -Inherits 'Base.json', 'Base'

        $bundle = Get-ScheduledBundle -Name 'Heir' -Directory $script:Directory

        (@($bundle.Keys) | Sort-Object) -join ',' | Should -BeExactly 'Base,Heir'
    }

    It 'sees the cycle of a profile that inherits itself with the extension' {
        $null = New-ProfileFile -Directory $script:Directory -Name 'Loop' -Inherits 'Loop.json'

        { Get-ScheduledBundle -Name 'Loop' -Directory $script:Directory } |
            Should -Throw -ExceptionType ([System.IO.InvalidDataException])
    }

    It 'prefers the exact file of a later directory to the stripped name of an earlier one' {
        $later = (New-Item -ItemType Directory -Path (Join-Path $script:Directory 'later')).FullName
        $null = New-ProfileFile -Directory $script:Directory -Name 'x' -ProfileName 'WrongParent'
        $null = New-ProfileFile -Directory $later -Name 'x.json' -ProfileName 'RightParent'

        $bundle = & (Get-Module ScheduledDeployment) {
            param($first, $second)
            Get-ScheduledProfileBundle -ProfileName 'x.json' -Directories @($first, $second)
        } $script:Directory $later

        $bundle['x.json'] | Should -Match 'RightParent'
    }

    It 'refuses a trailing line feed or a surrounding space in an API request: <Label>' -ForEach @(
        @{ Label = 'line feed'; Name = "Base`n" }
        @{ Label = 'leading space'; Name = ' Base' }
        @{ Label = 'trailing space'; Name = 'Base ' }
    ) {
        Test-ApiProfileName -Name $Name | Should -BeFalse
    }

    It 'gives the schedule file schema the same rule for "<Name>": <Valid>' -ForEach @(
        @{ Name = 'Dev 1.2'; Valid = $true }
        @{ Name = 'a..b'; Valid = $false }
    ) {
        $settings = Get-Content -LiteralPath $script:ScheduleSchema -Raw | ConvertFrom-Json
        $rule = $settings.'$defs'.deployment.properties.profileName.pattern

        $Name -match $rule | Should -Be $Valid
    }

    It 'gives a child of "Dev 1.2" its applications' {
        $null = New-ProfileFile -Directory $script:Directory -Name 'Dev 1.2' -Applications 'VSCode'
        $null = New-ProfileFile -Directory $script:Directory -Name 'Heir' -Inherits 'Dev 1.2' -Applications 'Git'

        $result = Get-DeploymentProfile -ProfileName 'Heir' -ProfilesDirectory $script:Directory

        @($result.Applications).Count | Should -Be 2
    }

    It 'loads x.json.json, not x.json, for the name "x.json"' {
        $null = New-ProfileFile -Directory $script:Directory -Name 'x'
        $dotted = New-ProfileFile -Directory $script:Directory -Name 'x.json'

        Get-ProfilePath -ProfileName 'x.json' -ProfilesDirectory $script:Directory | Should -Be $dotted
    }

    It 'still strips the extension of "Base.json"' {
        $file = New-ProfileFile -Directory $script:Directory -Name 'Base'

        Get-ProfilePath -ProfileName 'Base.json' -ProfilesDirectory $script:Directory | Should -Be $file
    }

    It 'captures x.json.json for a scheduled parent named "x.json"' {
        $null = New-ProfileFile -Directory $script:Directory -Name 'x' -ProfileName 'WrongParent'
        $null = New-ProfileFile -Directory $script:Directory -Name 'x.json' -ProfileName 'RightParent'
        $null = New-ProfileFile -Directory $script:Directory -Name 'Heir' -Inherits 'x.json'

        $bundle = Get-ScheduledBundle -Name 'Heir' -Directory $script:Directory

        $bundle['x.json'] | Should -Match 'RightParent'
    }
}
