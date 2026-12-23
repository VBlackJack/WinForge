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
    With -RunId, it also stops unless the archive comes from a successful push run of ci.yml
    on main or on a v* tag, its version is the one of the artifact name and that version is
    not published yet. It then records the run, commit, version and SHA256. Needs gh.
#>
[CmdletBinding(DefaultParameterSetName = 'Extract')]
param(
    [Parameter(Mandatory)][string]$ArtifactDirectory,
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory, ParameterSetName = 'Run')][ValidatePattern('^[0-9]+$')][string]$RunId,
    [Parameter(Mandatory, ParameterSetName = 'Run')][ValidatePattern('^[A-Za-z0-9._-]+$')][string]$ArtifactName,
    [Parameter(Mandatory, ParameterSetName = 'Run')][ValidatePattern('^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$')][string]$Repository,
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$IdentityPath
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$InternetZoneMark = "[ZoneTransfer]`r`nZoneId=3"
$PackageWorkflowPath = '.github/workflows/ci.yml'
$PackageNamePrefix = 'WinForge_v'

function Get-PackageRunProblem {
    # $Run is the answer of the "workflow run" endpoint of GitHub
    param(
        [Parameter(Mandatory)]$Run,
        [Parameter(Mandatory)][string]$Repository
    )
    if ($Run.repository.full_name -ne $Repository -or $Run.head_repository.full_name -ne $Repository) { "not a run of $Repository" }
    if ($Run.path -cne $PackageWorkflowPath) { "workflow $($Run.path), not $PackageWorkflowPath" }
    if ($Run.event -cne 'push') { "event $($Run.event), not push" }
    if ($Run.status -cne 'completed' -or $Run.conclusion -cne 'success') { "not successful: $($Run.status) $($Run.conclusion)" }
    if ($Run.head_branch -cne 'main' -and $Run.head_branch -cnotlike 'v*') { "ref $($Run.head_branch), not main or a v* tag" }
}

function Invoke-GitHubApi {
    param([Parameter(Mandatory)][string[]]$ArgumentList)
    $output = & gh api @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "gh api $($ArgumentList[0]) ended with $LASTEXITCODE." }
    $output
}

if ($RunId) {
    $run = (Invoke-GitHubApi "repos/$Repository/actions/runs/$RunId") -join "`n" | ConvertFrom-Json
    $problems = @(Get-PackageRunProblem -Run $run -Repository $Repository)
    if ($problems.Count) { throw "Run $RunId is refused: $($problems -join '; ')." }
}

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

if ($RunId) {
    $version = [string](Get-Content -LiteralPath (Join-Path $Destination 'Config\version.json') -Raw | ConvertFrom-Json).Version
    if ($ArtifactName -cne "$PackageNamePrefix$version") { throw "The package has version '$version', the artifact is named $ArtifactName." }
    # Drafts are left out: a prepared release is accepted
    $published = @(Invoke-GitHubApi "repos/$Repository/releases", '--paginate', '--jq', '.[] | select(.draft | not) | .tag_name')
    if ($published -contains "v$version") { throw "Release v$version is already published." }

    $identity = [ordered]@{ RunId = $RunId; Commit = [string]$run.head_sha; PackageVersion = $version; ZipSha256 = $actual }
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $IdentityPath -Parent)
    $identity | ConvertTo-Json | Set-Content -LiteralPath $IdentityPath -Encoding utf8
    if ($env:GITHUB_STEP_SUMMARY) {
        @('## Accepted package', '', "- Run: $RunId", "- Commit: $($identity.Commit)", "- Package version: $version", "- ZIP SHA256: $actual", '') |
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    }
}
