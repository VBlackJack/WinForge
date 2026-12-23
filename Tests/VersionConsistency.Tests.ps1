<#
 Copyright 2026 Julien Bombled

 Licensed under the Apache License, Version 2.0 (the "License");
 you may not use this file except in compliance with the License.
 You may obtain a copy of the License at

     http://www.apache.org/licenses/LICENSE-2.0

 Unless required by applicable law or agreed to in writing, software
 distributed under the License is distributed on an "AS IS" BASIS,
 WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 See the License for the specific language governing permissions and
 limitations under the License.
#>

BeforeAll {
    $script:ScriptSource = Join-Path (Split-Path -Parent $PSScriptRoot) 'Tools\Verify-VersionConsistency.ps1'
    $script:HostPath = (Get-Process -Id $PID).Path
    $script:Documents = @(
        'README.md', 'README.fr.md',
        'Docs\README.md', 'Docs\README.fr.md',
        'Docs\USER_GUIDE.md', 'Docs\USER_GUIDE.fr.md',
        'Tests\README.md', 'Tests\README.fr.md'
    )

    # Builds a minimal repository in which every checked file states the current version.
    function New-VersionFixture {
        $root = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        foreach ($directory in @('Tools', 'Config', 'Docs', 'Tests', 'GUI\WinForge.GUI')) {
            $null = New-Item -ItemType Directory -Path (Join-Path $root $directory) -Force
        }
        Copy-Item -LiteralPath $script:ScriptSource -Destination (Join-Path $root 'Tools')
        '{"Version":"2030010201","ReleaseDate":"2030-01-02"}' |
            Set-Content -LiteralPath (Join-Path $root 'Config\version.json') -Encoding UTF8
        @'
<Project><PropertyGroup>
<AssemblyVersion>1.0.0102.1</AssemblyVersion><FileVersion>1.0.0102.1</FileVersion>
<Version>1.0.0102.1</Version><InformationalVersion>2030010201</InformationalVersion>
</PropertyGroup></Project>
'@ | Set-Content -LiteralPath (Join-Path $root 'GUI\WinForge.GUI\WinForge.GUI.csproj') -Encoding UTF8
        foreach ($document in $script:Documents) {
            'Version 2030010201' | Set-Content -LiteralPath (Join-Path $root $document) -Encoding UTF8
        }
        return $root
    }

    function Invoke-VersionCheck {
        param([Parameter(Mandatory)][string]$Root)
        $output = & $script:HostPath -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'Tools\Verify-VersionConsistency.ps1') 2>&1
        [PSCustomObject]@{ ExitCode = $LASTEXITCODE; Output = ($output | Out-String -Width 4096) }
    }
}

Describe 'Verify-VersionConsistency documentation check' {
    It 'passes when every document states the current version' {
        $result = Invoke-VersionCheck -Root (New-VersionFixture)

        $result.ExitCode | Should -Be 0
    }

    It 'fails on a stale version written as <Text> in <Document>' -ForEach @(
        @{ Document = 'README.md'; Text = 'Download WinForge_v2029123101.zip' }
        @{ Document = 'README.fr.md'; Text = '.\WinForge_v2029123101.zip.sha256' }
        @{ Document = 'Docs\USER_GUIDE.md'; Text = 'Release v2029123101 is published' }
        @{ Document = 'Docs\README.md'; Text = 'archive_2029123101.zip' }
    ) {
        $root = New-VersionFixture
        Add-Content -LiteralPath (Join-Path $root $Document) -Value $Text -Encoding UTF8

        $result = Invoke-VersionCheck -Root $root

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'stale version\(s\): 2029123101\.'
    }

    It 'accepts the current version written with a v prefix' {
        $root = New-VersionFixture
        'WinForge_v2030010201.zip' | Set-Content -LiteralPath (Join-Path $root 'README.md') -Encoding UTF8

        $result = Invoke-VersionCheck -Root $root

        $result.ExitCode | Should -Be 0
    }

    It 'ignores ten digits inside <Text>' -ForEach @(
        @{ Text = 'checksum 9f1234567890ab' }
        @{ Text = 'CI run 34156567128' }
    ) {
        $root = New-VersionFixture
        Add-Content -LiteralPath (Join-Path $root 'README.md') -Value $Text -Encoding UTF8

        $result = Invoke-VersionCheck -Root $root

        $result.ExitCode | Should -Be 0
    }
}
