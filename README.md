# WinForge

[Français](README.fr.md) · [Download](https://github.com/VBlackJack/WinForge/releases/latest) · [User guide](Docs/USER_GUIDE.md) · [Upgrading](#upgrading)

**Choose your applications, preview the changes, and set up your Windows PC.**

WinForge brings application installation, updates and reusable profiles into one desktop interface. Start with a ready-made profile or select just the applications you need, then follow each operation through its progress and logs.

Version **2026122502** · Windows 10/11 · English and French · Apache 2.0

## Download and start

You need 64-bit Windows 10 21H2 or later, or Windows 11, an administrator account and an Internet connection.

1. Open the [latest release](https://github.com/VBlackJack/WinForge/releases/latest).
2. Under **Assets**, download `WinForge_v2026122502.zip` and its `.zip.sha256` file. If the latest release has another number, take the ZIP and the `.zip.sha256` of that release. Do not take GitHub's **Source code** archives.
3. [Verify the download](#verify-your-download).
4. Extract the entire ZIP into a new folder that only administrators can change, for example `C:\Program Files\WinForge` ([why](Docs/USER_GUIDE.md#security-limits)).
5. Open that folder and double-click **WinForge.cmd**. Keep the included files together.
6. On a new PC, open **Prerequisites** first: it shows whether WinGet is present and installs the runtimes your applications need (**Install selected runtimes**).
7. Open **Applications** to choose your first installation.

- WinForge asks for administrator rights each time it starts.
- The package is not signed, so Windows shows an unknown publisher: check the download first.
- WinGet is required. It comes with "App Installer" from the Microsoft Store; WinForge does not install it.
- The .NET runtime of the interface is included; you do not need the .NET SDK.

## Your first installation

1. Choose a **Profile**, or select individual applications in the list.
2. Use **Scan Installed** to refresh what is already on your PC.
3. Review the checked applications. You can search and filter the list before proceeding.
4. Open **Preview plan** to review the proposed operations and their limitations.
5. Click **Install Selected** and follow the progress.
6. Open **Execution history** and choose the most recent `batch-...json` file to inspect the result. If an operation fails, read its error and logs before retrying the affected applications.

Start with a small selection if you want to try WinForge before applying a full profile.

## Choose a starting profile

| Profile | Best for |
| --- | --- |
| **Base** | The minimum after a fresh Windows: runtimes, browsers, video, PDF, archives, text editor and PowerToys |
| **Office** | Productivity, documents, PDF and collaboration |
| **Gaming** | Game platforms and communication |
| **Personnel** | Development tools and an advanced personal workstation |
| **Enterprise** | Collaboration, remote administration, network and document tools for professional workstations (no hardening policies) |
| **Diagnostic** | Hardware, disk, network and recovery tools, alone, without Base |

Profiles build on each other and install the applications of their parent too: Office includes Base, Gaming includes Office, Personnel includes Gaming, and Enterprise includes Base. Diagnostic includes no other profile. Review the complete selection before installing; a profile is a starting point, not a requirement.

To reuse your selection, click **Save Profile**. To change the selected profile, adjust its checkboxes and click **Update profile**. Inherited applications must be removed from their parent profile. [Learn about profiles](Docs/USER_GUIDE.md#profiles).

By name, the PowerShell scripts find only the profiles of the `Profiles` folder of WinForge. Profiles saved in the application are in `%LOCALAPPDATA%\WinForge\Profiles`, and their parents must be in the same folder. To use one, give `Deploy-Win11Environment.ps1` the [full path of its JSON file](Docs/USER_GUIDE.md#command-line-options), and give the [deployment workbench](Docs/DEPLOYMENT_WORKBENCH.md#powershell-workbench) its name with `-ProfilesDirectory`.

## Everyday tasks

| I want to... | Where to start |
| --- | --- |
| Install the runtimes of a new PC (.NET, Visual C++, Java) | **Prerequisites** |
| Check available updates | **Applications → Scan for Updates** |
| Find an application's installation result | **Applications → Execution history**, then **Logs** for details |
| Change the theme, language or accessibility options | **Settings** |
| Add or correct an application definition | **App Catalog** |
| Automate deployments with PowerShell | [Deployment workbench](Docs/DEPLOYMENT_WORKBENCH.md) |

## What to expect

- The catalog contains **210 applications**. Sources and installation support vary by application; the entire catalog is not certified.
- Installation and runtime validation are different. Virtualization applications are outside the runtime coverage of our disposable VM tests. Validate them on suitable physical hardware or a supported nested-virtualization setup.
- The desktop application installs what you select and does not change Windows settings.
- `Deploy-Win11Environment.ps1`, used on the command line and by scheduled deployments, first installs the missing tools and default runtimes (Chocolatey, PowerShell 7, .NET Desktop Runtime 10, Visual C++, Java 21), then the applications of the profile. `-SkipPrerequisites` skips that first step on the command line. A schedule also installs applications that only WinGet offers, with some limits ([details](Docs/USER_GUIDE.md#scheduled-deployments)). Windows settings and the Start menu change only with `-ApplySystemConfig`; `-TestMode` lists the changes and makes none. See the [command-line options](Docs/USER_GUIDE.md#command-line-options).
- By default, Windows refuses PowerShell scripts from a downloaded ZIP. Open PowerShell as administrator in the WinForge folder and start the script this way: `powershell -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Win11Environment.ps1 -ProfileName Base`. The same form works for `.\Tools\Deployment-Workbench.ps1`.
- Rollback is available from PowerShell, not from the desktop application: the [deployment workbench](Docs/DEPLOYMENT_WORKBENCH.md) can remove the new WinGet or Chocolatey packages of a plan that it applied. It does not restore an older application version or Windows configuration. In the desktop application, use **Uninstall Selected** on the **Applications** page.
- GUI execution receipts and PowerShell deployment plans are separate formats.
- The [validation report of 2026-09-08](Docs/Validation/20260908/README.md) covers an earlier version, whose catalog had 195 applications; 21 of them were installed in the tests. It records the tested display combinations, screen-reader workflows, installation results and the gaps known at that date.

## Upgrading

1. Close WinForge.
2. [Verify](#verify-your-download) the new ZIP and extract it into a separate folder.
3. Keep your previous folder until you have checked the new version.

Settings and profiles are stored in `%LOCALAPPDATA%\WinForge`, so the new version finds them. Then check three things:

- **App Catalog**: applications you added or changed stay in the old folder. App Catalog selects one application at a time: in the old version, export the applications that you added one by one (**Export**, **Export Selected**), each in its own file, then **Import** each file in the new version and choose **Skip duplicates**. For a supplied application that you changed, make the change again in the new version: **Replace existing** brings back the complete old entry, with its download, its checksum and its detection.
- **Profiles**: WinForge keeps using the copies of the supplied profiles made at its first start. To get the new ones, close WinForge and move `Base.json`, `Office.json`, `Gaming.json`, `Personnel.json` and `Enterprise.json`, all five together, out of `%LOCALAPPDATA%\WinForge\Profiles`. Make your own changes again afterwards with **Update profile**. Copy the profiles that you placed yourself in the `Profiles` folder of the old version to the same folder of the new one. A profile given by its full path on the command line needs its parents beside it: copy the new shipped ones it inherits from into its folder.
- **Scheduled deployments**: once your own applications are imported, in the new version, **Settings**, **Schedule** tab, select each schedule that uses an older version and click **Update**. If the **Attention** column says "Old, unprotected schedule", remove it and create it again.

Read the [changelog](CHANGELOG.md) for changes affecting your workflow.

## Verify your download

Open PowerShell in the folder containing both downloaded files and run:

```powershell
$expected = ((Get-Content .\WinForge_v2026122502.zip.sha256 -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash .\WinForge_v2026122502.zip -Algorithm SHA256).Hash
if ($actual -and $expected -eq $actual) { 'OK' } else { 'CHECKSUM MISMATCH' }
```

Extract and launch only when the result is **OK**. If it does not match, download both files again from the same release.

## Help and documentation

- [User guide](Docs/USER_GUIDE.md): profiles, deployment and troubleshooting.
- [Documentation index](Docs/README.md): administration, PowerShell and developer references.
- [Report a problem](https://github.com/VBlackJack/WinForge/issues): include your WinForge version, Windows version, application and error message. Remove secrets from any logs you share.
- [Contributing](https://github.com/VBlackJack/WinForge/blob/main/CONTRIBUTING.md) · [License](LICENSE)
