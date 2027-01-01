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

# Tests for Tools/Test-ReleasePackage.ps1 against synthetic archives.

BeforeAll {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $script:Verifier = Join-Path $PSScriptRoot '..\Tools\Test-ReleasePackage.ps1'
    $script:SourceRoot = Join-Path $TestDrive 'source'
    $script:Files = @('README.md', 'README.fr.md', 'CHANGELOG.md', 'CHANGELOG.fr.md',
        'THIRD-PARTY-NOTICES.txt', 'Deploy-Win11Environment.ps1', 'Modules/JsonSchemaValidation.psm1', 'Modules/DeploymentPlanning.psm1',
        'Docs/DEPLOYMENT_WORKBENCH.md', 'Docs/DEPLOYMENT_WORKBENCH.fr.md', 'Tools/Deployment-Workbench.ps1',
        'Tools/Test-WinGetConfiguration.ps1', 'Tools/Test-GuestAcceptance.ps1',
        'Schemas/sample.schema.json', 'Apps/Database/applications.json')
    foreach ($file in $script:Files) {
        $path = Join-Path $script:SourceRoot $file
        $null = New-Item -ItemType Directory -Path (Split-Path $path -Parent) -Force
        Set-Content -LiteralPath $path -Value $file -Encoding ASCII
    }

    function script:New-Package {
        param([string[]]$Without = @())
        $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.zip')
        $zip = [System.IO.Compression.ZipFile]::Open($path, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($file in @($script:Files + 'GUI/WinForge.GUI.exe')) {
                if ($Without -contains $file) { continue }
                $source = Join-Path $script:SourceRoot $file
                $content = if (Test-Path -LiteralPath $source) { [System.IO.File]::ReadAllText($source) } else { 'binary' }
                $writer = [System.IO.StreamWriter]::new($zip.CreateEntry($file).Open())
                try { $writer.Write($content) } finally { $writer.Dispose() }
            }
        } finally {
            $zip.Dispose()
        }
        return $path
    }
}

Describe 'Test-ReleasePackage' {
    It 'accepts a complete package' {
        $archive = script:New-Package
        & $script:Verifier -ArchivePath $archive -SourceRoot $script:SourceRoot | Should -Match 'verified'
    }

    It 'rejects a package without <_>' -ForEach @('GUI/WinForge.GUI.exe', 'Apps/Database/applications.json', 'THIRD-PARTY-NOTICES.txt') {
        $archive = script:New-Package -Without $_
        { & $script:Verifier -ArchivePath $archive -SourceRoot $script:SourceRoot } |
            Should -Throw "*$_*"
    }
}
