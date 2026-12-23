# WinForge vYYYYMMDDNN

WinForge now reports what an installation really did, changes Windows only when you ask for it, and protects what runs with administrator or SYSTEM rights. Command-line and scheduled deployments, which stopped at startup in v2026090801, run again.

## What changes for you

- In the application, a release downloaded with a browser installs applications without unblocking the ZIP first.
- Time limits, restarts, a busy Windows Installer and failures are named in the summary, and failed items can be retried.
- The Prerequisites page lists the .NET, Visual C++ and Java runtimes and installs the ones you tick. Only WinGet is required.
- A command-line, scheduled or API deployment installs applications only. Windows settings and the Start menu change only with `-ApplySystemConfig`, startup entries only with `-ApplyStartupBlacklist`.
- Scheduled deployments run from a protected copy. Elevated runs refuse a Chocolatey that a standard user could change, and prepare the installers they download in a folder of Program Files that only administrators can change.
- In the application, a change made in App Catalog is used without closing WinForge; during an operation, as soon as it ends. An existing schedule keeps the catalog it was created with: create it again.
- F1 and Ctrl+1 to Ctrl+7 work from the start, the columns menu hides and shows columns, and the last page is remembered.
- The catalog contains 203 applications.

## Before you update

Close WinForge, verify the SHA256 and extract the new ZIP into a separate folder. Keep the old folder until you have finished this list: your schedules, your own profiles and your catalog changes are read from it. Then:

1. Note the profile, type and time of each schedule (and the date of a one-time one) in the earlier version. A weekly schedule made in that version runs on Monday. From another folder, the new version shows each of them as a one-time schedule.
2. Remove these schedules.
3. Create them again. Do the same after each later update. Schedules need PowerShell 7.
4. Only when all the old schedules are removed and created again, an administrator can delete `%ProgramData%\WinForge\ScheduledProfiles`.

- The application still uses the shipped profiles of the earlier version. To get the new ones, close WinForge and move `Base.json`, `Office.json`, `Gaming.json`, `Enterprise.json` and `Personnel.json` out of `%LOCALAPPDATA%\WinForge\Profiles`. Your own changes stay in the files you moved.
- Copy the profiles that you had placed yourself in the `Profiles` folder of the old version to the `Profiles` folder of the new version, and carry your catalog changes over. App Catalog selects one application at a time: in the old version, export the applications that you added one by one (**Export**, **Export Selected**), each in its own file, then **Import** each file in the new version and choose **Skip duplicates**. For a supplied application that you changed, make the change again in the new version: **Replace existing** brings back the complete old entry, with its download, its checksum and its detection.
- Add `-ApplySystemConfig` or `-ApplyStartupBlacklist` to your own scripts if they must change Windows. Run them with `-TestMode` first to list the Windows settings.
- The command line returns 1 when an application or a requested Windows change failed, when the profile cannot be loaded, or without administrator rights. A needed restart does not give an error code.
- Unattended runs install .NET Desktop 10 instead of .NET 6, 8 and 9. Support of .NET 8 and .NET 9 ended on 2026-11-10; add `DotNetDesktopRuntime8` to a profile if an application still needs .NET 8.
- LDPlayer, Windsurf and Perplexity left the catalog. Remove them from your own profiles.

## Known limits

- WinForge runs as administrator and, to detect applications, starts tools found through PATH, including some in folders of your own account. A program without administrator rights that can change one of these folders, or the WinForge folder, can get its code run as administrator. Extract WinForge into a folder that only administrators can change, for example under `C:\Program Files`, and do not run it on an account where you do not trust every program.
- On a PC without Chocolatey, a folder of PATH that ordinary users can write to can make an application read as already installed, so it is skipped.
- When WinForge downloads an EXE or ZIP installer itself, not through WinGet or Chocolatey, the temporary folder of that installer stays in `%ProgramFiles%\WinForge-staging`. A later download by WinForge removes the folders more than a day old.
- App Catalog cannot install a chosen version: WinGet and Chocolatey install the latest one. A version typed in an earlier WinForge was never applied: check the version installed on your PCs.
- The breadcrumb is not visible, and the navigation menu exposes no usable action to assistive technologies.
- The visual tests of this release use screenshots of a Windows Server machine only, not of Windows 11 or Windows 10.
- The 203 applications are not all certified, and our VM campaign does not certify that virtualization software runs.
- Windows settings have no automatic rollback. The deployment log records the previous DNS servers, service start types and firewall state. Rollback does not restore older application versions.

## Verify your download

In the folder that holds both downloaded files:

```powershell
$expected = ((Get-Content .\WinForge_vYYYYMMDDNN.zip.sha256 -Raw).Trim() -split '\s+')[0]
$actual  = (Get-FileHash .\WinForge_vYYYYMMDDNN.zip -Algorithm SHA256).Hash
if ($expected -eq $actual) { 'OK' } else { 'ARCHIVE MISMATCH' }
```

Start WinForge only if the answer is `OK`.

[French release notes](https://github.com/VBlackJack/WinForge/releases/download/vYYYYMMDDNN/vYYYYMMDDNN.fr.md)
