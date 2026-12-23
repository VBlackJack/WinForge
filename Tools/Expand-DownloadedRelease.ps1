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
<#
.SYNOPSIS
    Extracts a release archive the way a user receives it from a browser.
.DESCRIPTION
    Checks the archive against its .sha256 file, extracts it, and marks every extracted
    file as downloaded from the Internet, as the Windows extractor does with a
    downloaded archive. Installs and runs nothing.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactDirectory,
    [Parameter(Mandatory)][string]$Destination
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$InternetZoneMark = "[ZoneTransfer]`r`nZoneId=3"

$archives = @(Get-ChildItem -LiteralPath $ArtifactDirectory -Filter '*.zip' -File)
if ($archives.Count -ne 1) { throw "Expected exactly one archive in $ArtifactDirectory, found $($archives.Count)." }
$archive = $archives[0]

$checksumFile = "$($archive.FullName).sha256"
if (-not (Test-Path -LiteralPath $checksumFile)) { throw "Checksum file is missing: $checksumFile" }
$expected = ((Get-Content -LiteralPath $checksumFile -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash
if ($expected -ne $actual) { throw "Checksum mismatch for $($archive.Name): expected $expected, got $actual." }

if (Test-Path -LiteralPath $Destination) { throw "Destination already exists: $Destination" }
Expand-Archive -LiteralPath $archive.FullName -DestinationPath $Destination

$files = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -Force)
foreach ($file in $files) {
    Set-Content -LiteralPath $file.FullName -Stream 'Zone.Identifier' -Value $InternetZoneMark
}
Write-Output "Extracted and marked $($files.Count) files from $($archive.Name) (SHA256 $actual)."
