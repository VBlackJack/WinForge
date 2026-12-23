# WinForge Tools

[Français](README.fr.md)

Run PowerShell commands from the repository root. Tool parameters are documented by `Get-Help <script> -Full`.

## Profile and startup tools

| Tool | Purpose |
|---|---|
| `ProfileCreator.html` | Local browser wizard for profile metadata, inheritance, bundled applications, custom sources, system configuration, and JSON export |
| `applications-data.js` | Application list of the wizard, generated from `Apps/Database/applications.json`. Do not edit it by hand |
| `Update-WizardCatalogue.ps1` | Generates `applications-data.js` again. Run it after every catalog change: a test compares both files |
| `Launch-StartupManager.ps1`, `StartupManager.html` | Review startup entries and export a blacklist for `Config/startup-blacklist.json`. A deployment applies it only with `-ApplyStartupBlacklist` |
| `Launch-AsTrustedInstaller.bat`, `Launch-TrustedInstallerGUI.ps1` | Launch selected administrative tools with TrustedInstaller privileges after explicit confirmation |

The TrustedInstaller launcher requires `NtObjectManager`. Review its requested operation before elevation. See the [profile wizard guide](ProfileCreator_Features.md).

## Build dependencies

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI\WinForge.slnx -c Release
```

The resolver creates `ThemeForge/` inside this checkout at the exact commit recorded in `Config/build-dependencies.json`. CI reads the same file. An existing dirty checkout or a different revision is rejected without resetting it. The sibling repository is not modified. For a deliberately different development source, pass `-p:ThemeForgeRoot=<path>` to MSBuild; that build is outside the pinned dependency baseline.

## Validation

```powershell
.\Tools\Validate-Framework.ps1 -Detailed -Offline
.\Tools\Invoke-PSScriptAnalyzer.ps1
.\Tools\Verify-VersionConsistency.ps1
.\Tools\Validate-AppDatabase.ps1
.\Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
```

Offline framework validation checks repository structure, modules, profiles, schemas, and locally detectable prerequisites. It omits live network checks and host write-permission probes. Run without `-Offline` when checking a deployment host. CI does not depend on ICMP availability.

For remote package-source checks:

```powershell
.\Tools\Validate-AppDatabase.ps1 -ValidateWinget -ValidateChocolatey -GenerateReport
```

`Search-ApplicationSources.ps1` helps find package identifiers. Consult its help for the available source filters.

## Maintenance

| Script | Purpose |
|---|---|
| `Test-CatalogFreshness.ps1` | Reports broken or suspect sources of the catalog. Run every Monday in CI |
| `lint-fr-diacritics.ps1` | Checks the accents of the French interface texts. Run in CI |
| `Test-PackagesLockRidNeutrality.ps1` | Checks that the NuGet lock files name no runtime identifier. Run in CI |
| `Generate-ModuleManifests.ps1` | Creates the missing PowerShell module manifests |
| `Get-DirectDownloadPublishers.ps1` | Reports the publisher that signs each direct download |
| `Set-DirectDownloadExpectedPublishers.ps1` | Writes to the catalog the verified publishers listed in the script. It changes nothing without `-Apply` |
| `Get-WinForgeVersion.ps1` | Reads the version from `Config/version.json` |
| `Update-CalendarVersion.ps1`, `Update-ManifestVersions.ps1` | Update the version metadata for a release |
| `Open-TelemetryDashboard.ps1` | Exports the telemetry data and opens the dashboard |
| `Deployment-Workbench.ps1`, `Test-WinGetConfiguration.ps1` | See the [deployment workbench](../Docs/DEPLOYMENT_WORKBENCH.md) |

## Package verification

```powershell
.\Tools\Test-ReleasePackage.ps1 -ArchivePath '<release.zip>'
```

The check compares the required schemas, entry documents, scripts and the application database with this checkout, and requires a GUI executable that is not empty. It does not execute the archive. `Build-Release.ps1` includes `Schemas/`, English and French README/changelog files, and runs this gate before writing the archive checksum. Package creation changes version metadata; use the release workflow deliberately.

## Release acceptance

The workflow "Release acceptance" tests the package built by a CI run, on disposable GitHub machines.

1. Note the run id of the CI run that built the package (the number at the end of its address, not the `#` number shown in the list), and the name of its package artifact (`WinForge_v<version>`).
2. In GitHub Actions, start "Release acceptance" by hand with these two values.

It refuses a run that is not a successful push run of the CI on `main` or a version tag, and a version that is already published.

It is defined in `.github/workflows/release-acceptance.yml` and runs `Test-ReleaseAcceptance.ps1`. `Test-GuestAcceptance.ps1` installs and removes software: it accepts only a VMware guest or a GitHub-hosted machine.

## Desktop checks

```powershell
.\Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot '<path-to-winsight>'
```

This opt-in check builds and launches the real GUI, drives navigation, and saves screenshots under `TestResults/winsight`. It requires an interactive Windows desktop and a WinSight checkout. See the [visual checklist](../Docs/GUI_VM_VISUAL_CHECKLIST.md) and [UIA tests](../GUI/WinForge.GUI.UITests/README.md).

## System monitoring

`Launch-SystemAudit.bat` starts the system-audit tool interactively. The PowerShell interface supports process, log, and timed observation:

```powershell
.\Tools\System-Audit.ps1 -MonitorProcessName 'msiexec' -GenerateReport -AuditName 'ManualInstall'
.\Tools\System-Audit.ps1 -MonitorLogPath "$env:LOCALAPPDATA\WinForge\Logs" -LogCompletionMarkers 'Deployment completed' -GenerateReport
.\Tools\System-Audit.ps1 -Duration 30 -SampleInterval 5 -GenerateReport
```

See the [system-audit reference](System-Audit-README.md) for stop conditions, report paths, optional monitoring, and limitations. Installation operations are separate from these monitoring commands.
