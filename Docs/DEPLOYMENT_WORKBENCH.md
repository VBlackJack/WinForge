# Deployment preparation and recovery

[Français](DEPLOYMENT_WORKBENCH.fr.md)

The Applications page offers **Preview plan** and **Execution history**. A preview
detects current installations and records the selected catalog definitions without
installing packages. It lists the proposed action, detected version, source order,
available evidence, possible elevation or reboot, and supported rollback behavior.
Windows feature detection may require elevation. Detection failures stop the preview
instead of being interpreted as missing software.
The preview is saved as a plan under `%LocalAppData%\WinForge\plans`, and its path
is shown in the report. The PowerShell workbench can read this file.

Execution history opens a GUI batch receipt from `%LocalAppData%\WinForge\state`.
It shows outcomes and recorded version observations, then offers to retry only
failed, skipped or unattempted items. A retry installs an application only while its
catalog entry equals the recorded one. Otherwise the message asks to select it again.
An application that left the catalog is not installed. Old receipts without
definitions require the application to remain in the catalog. Incomplete and
unreadable receipts are retained for recovery; completed receipts remain subject
to the existing retention period.

Right after a batch, the summary also lists what failed and why, and **Retry failed**
runs the same operation again on those applications only.

## PowerShell workbench

1. Open PowerShell as administrator.
2. Go to the repository root, or to the extracted release folder that contains `WinForge.cmd`.
3. If Windows refuses scripts that come from a download, allow them for this window only.
   A group policy can still refuse them:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
```

`Plan` finds the packaged profiles by name. For a profile saved in the application,
give its name and its folder, for example
`-ProfileName MyProfile -ProfilesDirectory "$env:LOCALAPPDATA\WinForge\Profiles"`.
Its parent profiles are read from that folder too. A full path alone is not enough:
the parents would be read from the packaged `Profiles` folder.
Use a new destination for every plan:

```powershell
.\Tools\Deployment-Workbench.ps1 -Action Plan -ProfileName Base -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Plan -ProfileName Office -Path .\new-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Compare -ReferencePath .\base-plan.json -Path .\new-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Apply -Path .\base-plan.json -WhatIf
.\Tools\Deployment-Workbench.ps1 -Action Apply -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action History -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Retry -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Rollback -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Compliance -Path .\base-plan.json
```

By default, a plan skips the applications that are already installed. Add
`-ForceUpdate` to the `Plan` action to update them.

Apply and rollback change installed packages and request confirmation. The plan
must be executed on its original machine and account. An exclusive lease prevents
two processes from applying the same receipt concurrently. Each attempt is saved
atomically before installation and after its outcome. A killed worker leaves an
interrupted entry; retry reconciles the current installation before proceeding.
An installation discovered after interruption is not claimed as rollback-owned.

Rollback removes only new Winget or Chocolatey packages identified in that plan's
successful receipts. Existing software is preserved, and so are shared runtimes (Visual C++, .NET
Desktop Runtime, Java JRE), which other programs may use by then. Unsupported installation
methods require manual recovery. A failed uninstall retains its receipt for retry.
Rollback does not restore old versions or reverse Windows configuration changes.
GUI batch receipts and workbench plans have different schemas: open each through
its corresponding interface.

In an administrator session, WinForge does not run a Chocolatey that it cannot trust,
for example one that a standard user could change: the rollback of its packages then
fails with that reason and can be tried again. In a plan created with `-ForceUpdate`,
the status `UpdateUnavailable` means that no package manager could offer an update for
an installed application: it is not a failure, and Retry skips it.

## Reproducibility and evidence

Plans capture inherited application origins, resolved definitions, profile version
and system configuration. Comparison reports definition, observed version and
configuration changes. The workbench applies packages only; captured system
configuration is for comparison. Compliance compares current detection with the
observed baseline and reports unknown versions explicitly.

Remote package versions remain floating unless an application definition includes:

```json
"SourceLock": {
  "Method": "Winget",
  "Identifier": "7zip.7zip",
  "Version": "24.09"
}
```

Winget and Chocolatey locks require an exact matching source identifier and disable
fallback. They cannot be combined with custom installation methods. An already
installed, different or unknown version requires reconciliation; it is not silently
upgraded or downgraded. A lock cannot guarantee that a publisher keeps an old package
available or that external installers remain byte-identical.

`SourceEvidence` is specific to a source identifier. Package discovery, download
verification and installation testing are separate dated observations. Missing
observations display **Not measured**. The historical `Verified` flag is not
installation evidence. Changing a source identifier invalidates its old evidence.
An explicitly unavailable source remains distinguishable from an untested source.

## Disposable guest acceptance

`Tools/Test-GuestAcceptance.ps1` runs only elevated inside a VMware guest or a
GitHub-hosted machine whose name exactly matches `ExpectedComputerName`. Start from a
clean state with WinGet and the machine-wide PowerShell 7 MSI installed, without 7-Zip
and with Telnet Client disabled. The harness installs a specified older 7-Zip version,
exercises update and partial rollback, and verifies that a real scheduled task runs as
SYSTEM from the protected copy of the engine, with its profile snapshot. It leaves
Telnet enabled as the unsupported rollback case. The run passes when `Passed` is true
in the report, with four scenarios.

```powershell
.\Tools\Test-GuestAcceptance.ps1 -ExpectedComputerName WINFORGE-LAB `
    -ReportPath C:\WinForgeReports\run-01\acceptance.json
```

`-RootPath` names the folder of the WinForge under test; without it, the script tests the
folder above its own. An empty value is refused. The "Release acceptance" workflow runs the
script on a GitHub-hosted runner, with `-RootPath` set to the extracted release package.

Run this only on a disposable machine. The script does not create or restore the
VM checkpoint. The supplied Windows installation media determines the baseline;
results from modified media do not establish behavior on clean Microsoft media.
`Tests/DeploymentExecution.Tests.ps1` separately kills and restarts a real worker
against inert installers, proving receipt recovery without modifying host software.

To test a release package on a disposable GitHub machine, start the `Release acceptance`
workflow by hand with the run id of the CI run and the name of its artifact.

## Limited WinGet configuration prototype

`Tools/Test-WinGetConfiguration.ps1` executes `winget configure test` against a
reviewed configuration and records the configuration hash, native exit code and
output. It never applies configuration. WinGet may download resource modules and
execute their Test implementations. Review resource publishers first. This is an
opt-in prototype, not a replacement for the deployment engine.

```powershell
.\Tools\Test-WinGetConfiguration.ps1 -ConfigurationPath .\Config\Examples\developer-mode-disabled.winget -ReportPath .\winget-test.json
```

## Runtime requirements

A scheduled SYSTEM deployment uses the PowerShell 7 of Program Files when it is there at
the creation of the schedule, else the Windows PowerShell of the system folder. A user
MSIX installation of PowerShell 7 is never used. The task holds the absolute path of the
executable. Native
commands with timeouts also support Windows PowerShell 5.1, including quoted arguments.

Use `Get-ApplicationsInstallationStatus -Refresh` when comparing state immediately
after a package change. A cached version must not be used as update evidence.
`Tools/Test-WinGetConfiguration.ps1` requires WinGet configuration features to be
enabled explicitly with `winget configure --enable`; it only runs resource tests.

GUI history and CLI plans remain separate formats. Restore of old application
versions, system configuration rollback and exhaustive screen-reader/DPI acceptance
are outside the verified package rollback contract. Process interruption/retry is
covered with disposable installer fixtures; arbitrary third-party installers may
leave partial system changes that require their own repair procedures.

## Historical validation: v2026090703

These results were measured on v2026090703. Later versions are covered by the
[release validation](RELEASE_VALIDATION.md).

The disposable Windows 11 Pro acceptance run on 2026-09-07 passed installation of
7-Zip 24.09, upgrade to independently observed 26.02.00.0, partial rollback, and
execution of a protected profile snapshot under SYSTEM. The scheduled task returned
exit code 0. The test removes 7-Zip; the unsupported Telnet feature is retained by
rollback and can then be disabled during laboratory cleanup. This is evidence for
these scenarios and this package, not certification of the entire catalog.

The actual deployment worker was interrupted while its child winget.exe was running. Resume completed the second item with two attempts while the first successful Windows feature retained one attempt. This does not imply transactional rollback of arbitrary third-party installer internals.
