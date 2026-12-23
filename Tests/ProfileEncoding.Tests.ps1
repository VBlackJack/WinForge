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

# A profile gives the same text to every reader in both shells, however it was saved.
# This file stays ASCII: accented letters are built from their code.

BeforeDiscovery {
    $script:EncodingCases = @(
        @{ Encoding = 'UTF-8 without BOM'; Kind = 'Utf8' }
        @{ Encoding = 'UTF-8 with BOM'; Kind = 'Utf8Bom' }
        @{ Encoding = 'ANSI'; Kind = 'Ansi' }
    )
}

BeforeAll {
    $root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'Core\Localization.psm1') -Force
    Initialize-Localization -Locale 'en'
    Import-Module (Join-Path $root 'Modules\ApplicationDatabase.psm1') -Force
    Import-Module (Join-Path $root 'Modules\ProfileManager.psm1') -Force
    # After the loader, which would take the schema check away from the test
    Import-Module (Join-Path $root 'Modules\JsonSchemaValidation.psm1') -Force
    # Last: the modules above import Core again for themselves
    Import-Module (Join-Path $root 'Core\Core.psm1')

    $script:Accent = [string][char]0xE9
    $script:Ansi = [System.Text.Encoding]::GetEncoding(0)
    # Code page 65001 is UTF-8: an ANSI file would test nothing
    $script:AnsiUnusable = $script:Ansi.CodePage -eq 65001 -or
        $script:Ansi.GetString($script:Ansi.GetBytes($script:Accent)) -cne $script:Accent

    function Test-CaseUnusable {
        param([string]$Kind)

        if ($Kind -eq 'Ansi' -and $script:AnsiUnusable) {
            Set-ItResult -Skipped -Because "the ANSI code page $($script:Ansi.CodePage) of this PC cannot make an ANSI file"
            return $true
        }
        return $false
    }

    function Write-EncodedFile {
        param([string]$Path, [string]$Text, [string]$Kind)

        $encoding = switch ($Kind) {
            'Utf8' { [System.Text.UTF8Encoding]::new($false) }
            'Utf8Bom' { [System.Text.UTF8Encoding]::new($true) }
            'Ansi' { $script:Ansi }
        }
        [System.IO.File]::WriteAllText($Path, $Text, $encoding)
    }

    function New-CaseDirectory {
        $directory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $directory
        return $directory
    }
}

Describe 'Read-ProfileText' {
    It 'returns the same text from a file saved as <Encoding>' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $path = Join-Path (New-CaseDirectory) 'text.json'
        $text = "{ `"Name`": `"Caf$($script:Accent)`" }"
        Write-EncodedFile -Path $path -Text $text -Kind $Kind

        Read-ProfileText -Path $path | Should -BeExactly $text
    }

    It 'reads a relative path from the location of PowerShell, brackets included' {
        $directory = New-CaseDirectory
        [System.IO.File]::WriteAllText((Join-Path $directory 'profile [1].json'), 'here')

        Push-Location -LiteralPath $directory
        try {
            Read-ProfileText -Path '.\profile [1].json' | Should -BeExactly 'here'
        } finally {
            Pop-Location
        }
    }

    It 'returns an empty text for an empty file' {
        $path = Join-Path (New-CaseDirectory) 'empty.json'
        [System.IO.File]::WriteAllBytes($path, [byte[]]@())

        Read-ProfileText -Path $path | Should -BeExactly ''
    }

    It 'leaves any other error to the caller' {
        $path = Join-Path (New-CaseDirectory) 'missing.json'
        $failure = $null
        try { $null = Read-ProfileText -Path $path } catch { $failure = $_.Exception }

        $failure.GetBaseException() | Should -BeOfType ([System.IO.FileNotFoundException])
    }
}

Describe 'Readers of a profile file' {
    It 'loads the accented texts of a file saved as <Encoding>' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $path = Join-Path (New-CaseDirectory) 'loaded.json'
        $name = "Caf$($script:Accent)"
        Write-EncodedFile -Path $path -Kind $Kind -Text "{ `"Name`": `"$name`", `"Description`": `"$name`", `"Applications`": [ `"App`" ] }"

        $loaded = Import-ProfileJson -Path $path -NoCache

        $loaded.Name | Should -BeExactly $name
        $loaded.Description | Should -BeExactly $name
    }

    It 'checks the accented texts of a file saved as <Encoding> against the schema' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $path = Join-Path (New-CaseDirectory) 'checked.json'
        # An unknown property is named in the error: it shows the text the check has read
        $property = "Caf$($script:Accent)"
        Write-EncodedFile -Path $path -Kind $Kind -Text "{ `"Name`": `"Checked`", `"$property`": 1, `"Applications`": [ `"App`" ] }"

        $result = Test-DeploymentProfile -ProfilePath $path

        $result.SchemaUnavailable | Should -BeFalse
        ($result.Errors -join '; ') | Should -Match $property
    }

    It 'finds the accented parent of a child saved as <Encoding>' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $directory = New-CaseDirectory
        $parent = "Base$($script:Accent)"
        Write-EncodedFile -Path (Join-Path $directory "$parent.json") -Kind $Kind -Text "{ `"Name`": `"$parent`", `"Applications`": [ `"App`" ] }"
        $childPath = Join-Path $directory 'Child.json'
        Write-EncodedFile -Path $childPath -Kind $Kind -Text "{ `"Name`": `"Child`", `"Inherits`": [ `"$parent`" ], `"Applications`": [ `"Other`" ] }"

        $child = Import-ProfileJson -Path $childPath -NoCache
        $chain = Resolve-ProfileInheritance -InputProfile $child -ProfilesDirectory $directory

        @($chain | ForEach-Object Name) | Should -Be @($parent, 'Child')
    }
}

Describe 'Console menus reading a profile' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Modules\WinForgeGUI.psm1') -Force
        # Initialize-GUIModules gives the menus a global Core
        Import-Module (Join-Path $root 'Core\Core.psm1') -Global
        $script:RealRoot = & (Get-Module WinForgeGUI) { $script:RepositoryRoot }

        Mock Show-Header -ModuleName WinForgeGUI { }
        Mock Show-Footer -ModuleName WinForgeGUI { }
        Mock Read-Choice -ModuleName WinForgeGUI { '0' }
        Mock Read-Host -ModuleName WinForgeGUI { '' }

        function New-MenuRoot {
            param([string]$Kind)

            $menuRoot = New-CaseDirectory
            $null = New-Item -ItemType Directory -Path (Join-Path $menuRoot 'Profiles')
            # Two files: the menus count them
            foreach ($file in 'First', 'Second') {
                $text = "{ `"Name`": `"$file Caf$($script:Accent)`", `"Version`": `"1.0`", `"Inherits`": [], `"Description`": `"About $file`", `"Applications`": [ `"App`" ] }"
                Write-EncodedFile -Path (Join-Path $menuRoot "Profiles\$file.json") -Kind $Kind -Text $text
            }
            & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $menuRoot
            return $menuRoot
        }
    }

    AfterAll {
        & (Get-Module WinForgeGUI) { param($p) $script:RepositoryRoot = $p } $script:RealRoot
    }

    It '<Menu> shows the accented names of files saved as <Encoding>' -ForEach @(
        foreach ($menu in 'Show-DeployProfileMenu', 'Show-ProfileBrowser', 'Show-ProfileDetails') {
            foreach ($case in $EncodingCases) { @{ Menu = $menu; Encoding = $case.Encoding; Kind = $case.Kind } }
        }
    ) {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $menuRoot = New-MenuRoot -Kind $Kind
        $parameters = @{}
        if ($Menu -eq 'Show-ProfileDetails') { $parameters.ProfilePath = Join-Path $menuRoot 'Profiles\First.json' }

        $shown = InModuleScope WinForgeGUI -Parameters @{ Menu = $Menu; Arguments = $parameters } {
            param($Menu, $Arguments)
            & $Menu @Arguments 6>&1
        } | Out-String

        $shown | Should -Match "First Caf$($script:Accent)"
    }
}

Describe 'Profile list of the API' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        # The server job has no global Core: the handlers must find the reader themselves
        Get-Module Core -All | Remove-Module -Force
        Import-Module (Join-Path $root 'Core\ApiEndpoints.psm1') -Force
    }

    It 'lists the accented texts of a file saved as <Encoding>' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $directory = New-CaseDirectory
        $name = "Caf$($script:Accent)"
        Write-EncodedFile -Path (Join-Path $directory 'listed.json') -Kind $Kind -Text "{ `"Name`": `"$name`", `"Description`": `"$name`", `"Applications`": [ `"App`" ] }"
        & (Get-Module ApiEndpoints) { param($p) $script:ProfilesPath = $p } $directory

        $listed = @((Get-ProfilesHandler -Context @{}).profiles)[0]

        $listed.name | Should -BeExactly $name
        $listed.description | Should -BeExactly $name
    }
}

Describe 'User profiles imported from a file' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $root 'Modules\UserProfileManager.psm1') -Force
        $script:RealProfiles = & (Get-Module UserProfileManager) { $script:UserProfilesDir }
    }

    AfterAll {
        & (Get-Module UserProfileManager) { param($p) $script:UserProfilesDir = $p } $script:RealProfiles
    }

    BeforeEach {
        # Never the profile folder of this PC
        $script:UserFolder = New-CaseDirectory
        & (Get-Module UserProfileManager) { param($p) $script:UserProfilesDir = $p } $script:UserFolder
        $script:Name = "Caf$($script:Accent)"
        # Every field: the module reads the optional ones without looking for them
        $script:Text = "{ `"Name`": `"Shared`", `"Description`": `"$($script:Name)`", `"Applications`": [ `"$($script:Name)`" ], " +
            "`"Author`": `"Someone`", `"Tags`": [ `"shared`" ], `"Settings`": {}, `"CreatedAt`": `"2026`", `"ModifiedAt`": `"2026`" }"
    }

    It 'keeps the accents of a file saved as <Encoding> in the profile it saves' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        $path = Join-Path (New-CaseDirectory) 'shared.json'
        Write-EncodedFile -Path $path -Text $script:Text -Kind $Kind

        $saved = Import-UserProfile -Path $path

        Split-Path $saved -Parent | Should -BeExactly $script:UserFolder
        $stored = [System.IO.File]::ReadAllText($saved, [System.Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
        $stored.Description | Should -BeExactly $script:Name
        @($stored.Applications) | Should -BeExactly @($script:Name)
    }

    It 'gives back the accents of a user profile saved as <Encoding>' -ForEach $EncodingCases {
        if (Test-CaseUnusable -Kind $Kind) { return }
        Write-EncodedFile -Path (Join-Path $script:UserFolder 'Shared.json') -Text $script:Text -Kind $Kind

        $one = Get-UserProfile -Name 'Shared'
        $listed = @(Get-UserProfiles)[0]

        $one.Description | Should -BeExactly $script:Name
        $listed.Description | Should -BeExactly $script:Name
        @($listed.Applications) | Should -BeExactly @($script:Name)
    }
}
