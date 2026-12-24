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
    $script:Root = Split-Path $PSScriptRoot -Parent
    $script:ProfilesDirectory = Join-Path $script:Root 'Profiles'
    Import-Module (Join-Path $script:Root 'Modules\ProfileManager.psm1') -Force -ErrorAction Stop

    $script:Catalogue = (Get-Content -LiteralPath (Join-Path $script:Root 'Apps\Database\applications.json') -Raw -Encoding UTF8 |
        ConvertFrom-Json).Applications
    $script:Supplied = @(Get-ChildItem -LiteralPath $script:ProfilesDirectory -Filter '*.json' |
        ForEach-Object BaseName | Sort-Object)

    function Get-SuppliedProfile {
        param([string]$Name)
        Get-Content -LiteralPath (Join-Path $script:ProfilesDirectory "$Name.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    # Returns the sorted quoted names of the first block matched by Pattern.
    function Get-ListedName {
        param([string]$File, [string]$Pattern)
        $text = Get-Content -LiteralPath (Join-Path $script:Root $File) -Raw -Encoding UTF8
        $block = [regex]::Match($text, $Pattern).Groups[1].Value
        @([regex]::Matches($block, "'([^']+?)(?:\.json)?'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    }
}

Describe 'Supplied profiles' {
    It 'Gives Base exactly its ten applications, runtimes first' {
        $expected = 'VCRedist', 'VCRedist2015x86', 'DotNetDesktopRuntime10', '7Zip', 'VLC', 'PdfCraft',
            'MozillaFirefox', 'BraveBrowser', 'NotepadPlusPlus', 'PowerToys'

        @((Get-SuppliedProfile 'Base').Applications) -join ',' | Should -BeExactly ($expected -join ',')
    }

    It 'Gives Base no Chocolatey source that installs for the SYSTEM account only' {
        # Measured on 2026-12-24: under SYSTEM these packages install into the profile of SYSTEM.
        $systemOnly = @('BraveBrowser')
        $base = @((Get-SuppliedProfile 'Base').Applications)

        foreach ($id in $systemOnly) {
            $base | Should -Contain $id
            $script:Catalogue.$id.Sources.Chocolatey | Should -BeNullOrEmpty
        }
    }

    It 'Loads Diagnostic with eight applications, no parent and no settings' {
        $loaded = Get-DeploymentProfile -ProfileName 'Diagnostic' -ProfilesDirectory $script:ProfilesDirectory
        $raw = Import-ProfileJson -Path (Join-Path $script:ProfilesDirectory 'Diagnostic.json')
        $chain = @(Resolve-ProfileInheritance -InputProfile $raw -ProfilesDirectory $script:ProfilesDirectory)
        $source = Get-SuppliedProfile 'Diagnostic'

        @($loaded.Applications).Count | Should -Be 8
        $chain.Count | Should -Be 1
        @($source.Inherits).Count | Should -Be 0
        $source.PSObject.Properties['SystemConfig'] | Should -BeNullOrEmpty
        $source.Description | Should -Match '^Installs '
        $source.Description | Should -Match 'only on request \(-ApplySystemConfig\)'
    }

    It 'Keeps <_> in the catalogue after it left Base' -ForEach @(
        'GoogleChrome', 'MPCHC', 'FastStoneViewer', 'PaintNET', 'ShareX', 'Everything', 'WizTree', 'LockHunter',
        'QuickAssist', 'WindowsSandbox', 'WindowsTerminal', 'WindowsTerminalPreview', 'HWiNFO64', 'CrystalDiskInfo',
        'SystemInformer', 'Autoruns', 'BlueScreenView', 'WindowsFirewallControl', 'KeePassXC', 'Malwarebytes',
        'WiFiAnalyzer', 'AdvancedIPScanner', 'Recuva', 'WinAeroTweaker'
    ) {
        $script:Catalogue.PSObject.Properties[$_] | Should -Not -BeNullOrEmpty
    }

    It 'Puts <_> in no supplied profile' -ForEach @('QuickAssist', 'WindowsTerminal', 'Malwarebytes', 'Autoruns') {
        $id = $_
        $holders = @($script:Supplied | Where-Object { @((Get-SuppliedProfile $_).Applications) -contains $id })

        $holders -join ',' | Should -BeNullOrEmpty
    }

    It 'Detects PdfCraft for all users and for one account' {
        $detection = $script:Catalogue.PdfCraft.Detection

        $detection.Path | Should -BeExactly '%ProgramFiles%\ArtCraft\PdfCraft\pdfcraft.exe'
        @($detection.AlternatePaths) -join ';' | Should -BeExactly '%LOCALAPPDATA%\Programs\ArtCraft\PdfCraft\pdfcraft.exe'
    }
}

Describe 'Lists of the supplied profiles written by name' {
    It 'Lists every profile of the Profiles folder in <File>' -ForEach @(
        @{ File = 'Setup-Framework.ps1'; Pattern = "(?s)'Profiles'\s*=\s*@\((.*?)\)" }
        @{ File = 'Tools\Validate-Framework.ps1'; Pattern = '(?s)\$profiles\s*=\s*@\((.*?)\)' }
        @{ File = 'Test-AllProfiles.ps1'; Pattern = '(?s)\$profiles\s*=\s*@\((.*?)\)' }
    ) {
        (Get-ListedName -File $File -Pattern $Pattern) -join ',' | Should -BeExactly ($script:Supplied -join ',')
    }

    It 'Names every profile in the help of the deployment script' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Win11Environment.ps1') -Raw -Encoding UTF8
        $names = [regex]::Match($text, 'Name of the deployment profile \(([^)]+)\)').Groups[1].Value -split ',\s*'

        @($names | Sort-Object) -join ',' | Should -BeExactly ($script:Supplied -join ',')
    }

    It 'Offers every profile in the profile creator with the count of the engine' {
        $html = Get-Content -LiteralPath (Join-Path $script:Root 'Tools\ProfileCreator.html') -Raw -Encoding UTF8
        $expected = @(foreach ($name in $script:Supplied) {
                $loaded = Get-DeploymentProfile -ProfileName $name -ProfilesDirectory $script:ProfilesDirectory
                "$name=$(@($loaded.Applications).Count)"
            }) -join ','
        $options = @([regex]::Matches($html, '<option value="(\w+)">\1 \((\d+) apps') |
            ForEach-Object { '{0}={1}' -f $_.Groups[1].Value, $_.Groups[2].Value } | Sort-Object) -join ','
        $table = [regex]::Match($html, '(?s)const inheritCounts = \{(.*?)\}').Groups[1].Value
        $counts = @([regex]::Matches($table, '"(\w+)":\s*(\d+)') |
            ForEach-Object { '{0}={1}' -f $_.Groups[1].Value, $_.Groups[2].Value } | Sort-Object) -join ','

        $options | Should -BeExactly $expected
        $counts | Should -BeExactly $expected
    }
}
