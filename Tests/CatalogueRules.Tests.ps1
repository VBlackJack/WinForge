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

BeforeAll {
    $script:RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:DatabasePath = Join-Path $script:RepositoryRoot 'Apps\Database\applications.json'
    $script:Database = Get-Content -LiteralPath $script:DatabasePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:Applications = @($script:Database.Applications.PSObject.Properties)

    function Get-RuleValue {
        param([object]$Rule, [string]$Name)
        $property = $Rule.PSObject.Properties[$Name]
        if ($property) { return $property.Value }
        return $null
    }

    $script:RequiredFields = @{
        File           = 'Path'
        Registry       = 'Path'
        Command        = 'Command'
        StoreApp       = 'PackageName'
        WindowsFeature = 'Feature'
    }
}

Describe 'Catalogue detection rules' {
    It 'Gives every rule the field its method requires' {
        $invalid = @(foreach ($entry in $script:Applications) {
            $rule = $entry.Value.Detection
            $field = $script:RequiredFields[[string]$rule.Method]
            if (-not $field -or [string]::IsNullOrWhiteSpace([string](Get-RuleValue $rule $field))) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Never names a literal system drive' {
        # AnyDesk still names the Chocolatey shim: the replacement rule needs a measurement.
        $unmeasured = @('AnyDesk')
        $invalid = @(foreach ($entry in $script:Applications) {
            $rule = $entry.Value.Detection
            $paths = @(Get-RuleValue $rule 'Path') + @(Get-RuleValue $rule 'AlternatePaths')
            if (@($paths | Where-Object { $_ -match '^[A-Za-z]:\\' }).Count -gt 0 -and $unmeasured -notcontains $entry.Name) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Uses wildcards only for versioned folder names' {
        $versionedFolders = @('Blender', 'CrealityPrint', 'UltimakerCura')
        $invalid = @(foreach ($entry in $script:Applications) {
            $rule = $entry.Value.Detection
            $paths = @(Get-RuleValue $rule 'Path') + @(Get-RuleValue $rule 'AlternatePaths')
            if (@($paths | Where-Object { $_ -match '\*' }).Count -gt 0 -and $versionedFolders -notcontains $entry.Name) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Keeps Microsoft Store identifiers out of the Winget field' {
        $invalid = @($script:Applications | Where-Object {
            [string]$_.Value.Sources.Winget -cmatch '^(9[A-Z0-9]{11}|XP[A-Z0-9]{10,12})$'
        } | ForEach-Object { $_.Name })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Declares AlternatePaths only on File and Registry rules, with non-empty values' {
        $invalid = @(foreach ($entry in $script:Applications) {
            $rule = $entry.Value.Detection
            if (-not $rule.PSObject.Properties['AlternatePaths']) { continue }
            $alternates = @($rule.AlternatePaths)
            if (@('File', 'Registry') -notcontains $rule.Method -or $alternates.Count -eq 0 -or
                @($alternates | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Asks a Command rule only for arguments that the allowlist permits' {
        $allowlistPath = Join-Path $script:RepositoryRoot 'Config\detection-allowlist.json'
        $allowed = @((Get-Content -LiteralPath $allowlistPath -Raw -Encoding UTF8 | ConvertFrom-Json).allowedArguments)
        $invalid = @(foreach ($entry in $script:Applications) {
            if ($entry.Value.Detection.Method -ne 'Command') { continue }
            $arguments = @(($entry.Value.Detection.Command -split '\s+') | Select-Object -Skip 1)
            if (@($arguments | Where-Object { $allowed -cnotcontains $_ }).Count -gt 0) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }
    It 'Passes every Command rule through the argument check of the engine' {
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\DetectionArgumentGuard.psm1') -Force
        $invalid = @(foreach ($entry in $script:Applications) {
            if ($entry.Value.Detection.Method -ne 'Command') { continue }
            # The engine compares the whole argument string, not one argument at a time.
            $parts = @($entry.Value.Detection.Command -split '\s+', 2)
            if ($parts.Count -gt 1 -and -not (Test-DetectionArgumentAllowed -Arguments $parts[1])) { $entry.Name }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Reads a first Temurin release, whose version has no dot' {
        $rule = $script:Database.Applications.AdoptOpenJDK.Detection
        $output = 'OpenJDK Runtime Environment Temurin-21+35 (build 21+35-LTS)'
        $output | Should -Match ([regex]::Escape($rule.Arguments))
        $output -match $rule.VersionRegex | Should -BeTrue
        $Matches[1] | Should -Be '21'
    }

    It 'Keeps removed and discontinued applications out of the shipped profiles' {
        $known = @($script:Applications | ForEach-Object { $_.Name })
        $discontinued = @($script:Applications | Where-Object {
            [string](Get-RuleValue $_.Value 'KnownIssues') -like 'Discontinued:*'
        } | ForEach-Object { $_.Name })
        $discontinued.Count | Should -BeGreaterThan 0
        $invalid = @(foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepositoryRoot 'Profiles') -Filter '*.json') {
            $deployment = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($appId in @($deployment.Applications | Where-Object { $_ -is [string] })) {
                if ($known -cnotcontains $appId -or $discontinued -ccontains $appId) { "$($file.BaseName):$appId" }
            }
        })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Declares AlternatePaths in the database schema' {
        $schemaPath = Join-Path $script:RepositoryRoot 'Schemas\applications-database.schema.json'
        $schema = Get-Content -LiteralPath $schemaPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $schema.'$defs'.Detection.properties.PSObject.Properties.Name | Should -Contain 'AlternatePaths'
    }

    It 'Has intact category display names' {
        $invalid = @($script:Database.Categories.PSObject.Properties | Where-Object {
            [string]$_.Value.DisplayName -cmatch '[\u00C2\u00C3\u00E2\u00F0][\u0080-\u00BF\u0152-\u2122]'
        } | ForEach-Object { $_.Name })
        $invalid -join ', ' | Should -BeNullOrEmpty
    }

    It 'Counts each category as the applications do' {
        foreach ($category in $script:Database.Categories.PSObject.Properties) {
            $actual = @($script:Applications | Where-Object { $_.Value.Category -eq $category.Name }).Count
            $category.Value.Count | Should -Be $actual -Because $category.Name
        }
    }
}

Describe 'Wizard catalogue' {
    It 'Matches the application database' {
        $generated = Join-Path $TestDrive 'applications-data.js'
        & (Join-Path $script:RepositoryRoot 'Tools\Update-WizardCatalogue.ps1') -OutputPath $generated

        $expected = [System.IO.File]::ReadAllText($generated, [System.Text.Encoding]::UTF8)
        $shipped = [System.IO.File]::ReadAllText((Join-Path $script:RepositoryRoot 'Tools\applications-data.js'), [System.Text.Encoding]::UTF8)

        ($shipped.Replace("`r`n", "`n") -ceq $expected) | Should -BeTrue -Because 'Tools\Update-WizardCatalogue.ps1 must be run after a catalogue change'
    }
}

Describe 'Catalogue .NET Framework rule' {
    It 'Accepts the 4.8.1 release number or a higher one' {
        $rule = $script:Database.Applications.DotNetFramework48.Detection
        $rule.MinimumValue | Should -Be 533320
        $rule.PSObject.Properties['ExpectedValue'] | Should -BeNullOrEmpty
    }
}

Describe 'Catalogue rules that survive another drive or a per-user install' {
    It '<Id> reads its uninstall key in the machine, 32-bit and user views' -ForEach @(
        @{ Id = 'BattleNet'; Key = 'Battle.net' }
        @{ Id = 'FileZilla'; Key = 'FileZilla Client' }
        @{ Id = 'ProcessHacker'; Key = 'Process_Hacker2_is1' }
        @{ Id = 'MusicBee'; Key = 'MusicBee' }
    ) {
        $rule = $script:Database.Applications.$Id.Detection
        $rule.Method | Should -Be 'Registry'
        $paths = @($rule.Path) + @($rule.AlternatePaths)
        foreach ($root in @('HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE')) {
            $paths | Should -Contain "$root\Microsoft\Windows\CurrentVersion\Uninstall\$Key"
        }
    }
}

Describe 'Catalogue rule of an uninstall key without a version' {
    It 'does not require a DisplayVersion that <Id> does not write' -ForEach @(
        @{ Id = 'BattleNet' }
        @{ Id = 'MusicBee' }
    ) {
        $script:Database.Applications.$Id.Detection.PSObject.Properties['VersionKey'] | Should -BeNullOrEmpty
    }
}

Describe 'Catalogue entries that could not work' {
    It '<Id> reads an uninstall key an installer writes' -ForEach @(
        @{ Id = 'GoogleDrive'; Key = '{6BBAE539-2232-434A-A4E5-9A33560C6283}' }
        @{ Id = 'AnyDesk'; Key = 'AnyDesk' }
        @{ Id = 'ProtonPass'; Key = 'ProtonPass' }
    ) {
        $rule = $script:Database.Applications.$Id.Detection
        $rule.Method | Should -Be 'Registry'
        $paths = @($rule.Path) + @($rule.AlternatePaths)
        @($paths | Where-Object { $_.EndsWith("\Uninstall\$Key") }).Count | Should -BeGreaterThan 1
    }

    It 'keeps the Store package of Proton Pass' {
        $script:Database.Applications.ProtonPass.Detection.StorePackageNames | Should -Contain 'ProtonPass'
    }

    It 'installs mpv.net, not another player, with Chocolatey' {
        $script:Database.Applications.mpv.Sources.Chocolatey | Should -Be 'mpv.net'
    }

    It 'declares Sources.SHA256 in the schema' {
        $schema = Get-Content -Path (Join-Path $PSScriptRoot '..\Schemas\applications-database.schema.json') -Raw |
            ConvertFrom-Json
        $schema.'$defs'.Sources.properties.SHA256.description | Should -Match 'ExpectedSHA256'
    }
}
