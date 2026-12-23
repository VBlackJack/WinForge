# WinForge Tests

[Français](README.fr.md)

## Scope

This folder contains the PowerShell/Pester test suite for the framework modules. GUI unit tests live under `GUI/WinForge.GUI.Tests`, and opt-in desktop UI smoke tests are documented in `GUI/WinForge.GUI.UITests/README.md`.

Current framework display version: `2026090801` (`Config/version.json`).

- Pester runner: `Tests/Invoke-Tests.ps1`
- Normal output artifacts: `Tests/Results/`
- Test counts: the runner prints them at the end of each run
- Measured results of each release: [release validation](../Docs/RELEASE_VALIDATION.md)

## Encoding

Files are UTF-8. PowerShell sources that contain non-ASCII characters carry a BOM, which Windows PowerShell 5.1 needs. If accents or symbols render incorrectly in the Windows console, run:

```powershell
chcp 65001
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new()
```

## Setup

Install Pester 5.7.1:

```powershell
.\Tests\Install-Pester.ps1
```

Manual fallback:

```powershell
Install-Module -Name Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser
```

## Common Commands

Run the full Pester suite. The script gives the tests a temporary data folder, so your own data in `%LOCALAPPDATA%\WinForge` is not touched:

```powershell
pwsh -NoProfile -File Tests\Invoke-Tests.ps1
```

Generate NUnit XML for CI/artifacts:

```powershell
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
```

Run with coverage. The command fails when coverage is below 48 percent:

```powershell
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -Coverage
```

Run a focused file while iterating. Give it a temporary data folder first: several tests clear the WinForge data of the current user.

```powershell
$savedLocalAppData = $env:LOCALAPPDATA
$env:LOCALAPPDATA = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP "WinForgeTests_$([guid]::NewGuid())")).FullName
try { Invoke-Pester -Path Tests\ApplicationDatabase.Tests.ps1 } finally { $env:LOCALAPPDATA = $savedLocalAppData }
```

## Repository-Level Validation

Use these commands before merging broad framework or tooling changes:

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI\WinForge.slnx -c Release
dotnet test GUI\WinForge.GUI.Tests\WinForge.GUI.Tests.csproj -c Release --no-build
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
pwsh -NoProfile -File Tools\Invoke-PSScriptAnalyzer.ps1
pwsh -NoProfile -File Tools\lint-fr-diacritics.ps1 -Path GUI\WinForge.GUI\Resources\Resources.fr.resx
pwsh -NoProfile -File Tools\Verify-VersionConsistency.ps1
pwsh -NoProfile -File Tools\Validate-Framework.ps1 -Detailed -Offline
pwsh -NoProfile -File Tools\Validate-AppDatabase.ps1
git diff --check
```

Opt-in desktop smoke through WinSight:

```powershell
pwsh -NoProfile -File Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

## What CI runs

- **Security**: CodeQL and vulnerable NuGet packages.
- **Lint**: PowerShell syntax, PSScriptAnalyzer, accents of the French interface texts.
- **Pester**: the whole suite under PowerShell 7, at least 48 percent of lines covered, then five test files again under Windows PowerShell 5.1.
- **GUI**: Release build and unit tests, at least 38 percent of lines covered.
- **Validation**: versions, framework (`-Detailed -Offline`) and catalog.
- **Package**: built on a push to `main` or on a version tag, once the jobs above have passed.

The same checks run every Sunday, and the catalog sources are checked every Monday. The workflow "Release acceptance" tests the package of a CI run on disposable GitHub machines: it is started by hand (see [Tools](../Tools/README.md#release-acceptance)).

## Structure

```text
Tests/
├── README.md
├── Install-Pester.ps1
├── Invoke-Tests.ps1
├── *.Tests.ps1
└── Results/
    ├── TestResults_*.NUnitXml
    └── Coverage_*.xml
```

## Test Authoring

Use the standard Pester shape:

```powershell
BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\Modules\Module.psm1'
    Import-Module $modulePath -Force
}

Describe 'Module Name' {
    Context 'Feature Group' {
        It 'Does the expected thing' {
            $result = Test-Function -Input 'value'
            $result | Should -Be 'expected'
        }
    }
}
```

Keep tests isolated:

- Use a unique temp directory per test when writing files.
- Avoid shared mutable fixture state across parallel-safe tests.
- Use explicit cleanup with retry when Windows file locks are plausible.
- Prefer behavioral assertions over line-count or timestamp assertions unless the timestamp is the behavior under test.
- Mock every call that changes the system: installations, registry, services, scheduled tasks. Tests run on the contributor's own PC.

The audit regressions cover the immutable copy of plugins, the asynchronous work of the API, the preservation of profile properties, and the termination of processes that exceed their time limit.

## Troubleshooting

If Pester v3 shadows v5:

```powershell
Import-Module Pester -RequiredVersion 5.7.1 -Force
Install-Module -Name Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser
```

If module imports fail, verify paths from the test file:

```powershell
$modulePath = Join-Path $PSScriptRoot '..\Modules\Module.psm1'
Test-Path $modulePath
```

If coverage fails unexpectedly, first confirm the installed Pester version:

```powershell
(Get-Module Pester -ListAvailable).Version
```
