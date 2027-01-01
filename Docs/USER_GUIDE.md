<!--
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
-->

# WinForge User Guide

[Français](USER_GUIDE.fr.md)

Current framework display version: `2026122502`.

## Quick Start
1. Extract the release archive (see [Security Limits](#security-limits) for the folder).
2. Run `WinForge.cmd` or `GUI\WinForge.GUI.exe`, and accept the administrator prompt of Windows.
3. Select a profile or adjust the application selection manually.
4. Start deployment and monitor progress.

## Runtimes and tools

WinForge starts on a new PC without any runtime already installed. On the **Prerequisites** page:

- **Runtimes**: one line per runtime, with its state and, for .NET, the end of support. The runtimes that are needed by default, still supported and not found are ticked: .NET Desktop Runtime 10 and the Visual C++ redistributables. Tick or untick, then **Install selected runtimes**.
- A line marked **Could not be checked** means the detection failed or was refused, not that the runtime is absent. **Check Status** looks again at the PC itself, so a runtime installed or removed outside WinForge is seen.
- **Tools**: **Install tools** installs Chocolatey and PowerShell 7. It is disabled when both are there. Only WinGet is required to install applications. WinGet comes with "App Installer" from the Microsoft Store; WinForge does not install it.
- WinForge uses PowerShell 7 only from `C:\Program Files\PowerShell\7`. A PowerShell 7 from the Microsoft Store, or installed for one account, is not started. Without it, applications still install and a new schedule still runs, with Windows PowerShell. `-Parallel`, the stored keys of the local API and the schedules created with PowerShell 7 need it. To get it back, click **Install tools**. If the page still says it is missing, install PowerShell 7 for all users with the MSI package from Microsoft.
- Chocolatey marked **Refused** was found but is not run: a standard user could change it, it is not on a fixed drive of the PC, or it is reached through a link. The page shows the reason and what an administrator must do, for example remove rights on a folder or take that folder out of PATH. WinGet and the other sources keep working.

The command-line deployment installs Chocolatey, PowerShell 7, the default runtimes and Java without asking. Started in Windows PowerShell, it then continues in PowerShell 7 when it is in `C:\Program Files\PowerShell\7`. Add `-SkipPrerequisites` to install none of them. It no longer installs .NET 6, 8 or 9: add `DotNetDesktopRuntime8` to a profile to get .NET 8, whose support ended on 2026-11-10.

## Profiles
- `Base`: The minimum after a fresh Windows: Visual C++ and .NET Desktop runtimes, 7-Zip, VLC, PdfCraft, Firefox, Brave, Notepad++ and PowerToys. VLC has its own codecs: no codec pack is installed. PdfCraft is an early (alpha) version: it reads, annotates, fills in and reorganizes PDF files, but its authors say that editing text already in a PDF is not reliable yet.
- `Office`: Productivity-focused setup.
- `Gaming`: Games and communication tools.
- `Personnel`: Developer-oriented stack. It builds on `Gaming`, so it also installs the game platforms and Discord.
- `Enterprise`: Security and IT management tools. Its privacy and firewall settings apply only with `-ApplySystemConfig`.
  It does not apply hardening, password, audit or compliance policies.
- `Diagnostic`: Hardware, disk, network and recovery tools. It inherits no other profile.

Profiles can inherit from other profiles. For example, `Gaming` builds on
`Office`, and `Office` builds on `Base`.

System settings are merged key by key: a child profile overrides only the keys it
declares, and lists such as `DnsServers` are replaced as a whole.

At its first start, the application copies the packaged profiles to `%LOCALAPPDATA%\WinForge\Profiles` and then uses these copies. An update of WinForge does not replace them. To get the new versions of the packaged profiles, close WinForge, then move `Base.json`, `Office.json`, `Gaming.json`, `Personnel.json` and `Enterprise.json` out of that folder: the packaged versions are used again. Move them together: they share their applications, and an application that left `Base` may now be in `Office`. Any change you made to these profiles is in the files you moved. Your own profile that inherits `Base` then installs the shorter list: add the applications you miss to it.

### Command-Line Options

A deployment installs applications only, unless you ask it to change Windows with `-ApplySystemConfig` or `-ApplyStartupBlacklist`. These applications include the missing prerequisites.

Open PowerShell as administrator in the WinForge folder, then run for example:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Win11Environment.ps1 -ProfileName Base
```

Administrator rights are needed even with `-TestMode`. Without `-ProfileName`,
the script uses `Base`.

The script reads the profiles of its own `Profiles` folder. Profiles saved or
updated in the application are in `%LOCALAPPDATA%\WinForge\Profiles` and are not
found by name. To use one, give its full path, for example
`-ProfileName "$env:LOCALAPPDATA\WinForge\Profiles\MyProfile.json"`; its parent
profiles must be in the same folder.

WinForge refuses a profile that does not match its schema, shows the reason and
returns 1. Its parent profiles are checked too. The application itself does not
make this check: it can show or schedule a profile that the command line refuses.
The schedule is then created, but its run ends with code 1 and installs no application.
To list the refused profiles of the `Profiles` folder and of the application, run
this from the WinForge folder. It prints nothing when every profile is valid:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Import-Module .\Modules\JsonSchemaValidation.psm1
'.\Profiles', "$env:LOCALAPPDATA\WinForge\Profiles" | ForEach-Object { Test-AllProfiles -ProfilesDirectory $_ } | Where-Object { -not $_.IsValid } | ForEach-Object { $_.FilePath; $_.Errors }
```

A profile that the console menu of an earlier version made with one application
is refused until you put the application in brackets, for example
`"Applications": ["VSCode"]`.

`Deploy-Win11Environment.ps1` accepts, among others:

- `-ApplySystemConfig`: applies the Windows settings of the profile, copies the
  desktop shortcuts, grouped by category, into the Start menu of all users, and
  pins the Start menu (which rewrites the layout of the default user). The
  changes are listed before they are made. There is no rollback: the deployment
  log records the previous DNS servers per adapter, service start types and
  firewall state, so that you can restore them by hand.
- `-TestMode`: lists the same changes and makes none.
- `-SkipSystemConfig`: applies no system change, even with the other switches.
- `-ApplyStartupBlacklist`: disables the startup entries listed in
  `Config/startup-blacklist.json`. Off by default. Entries under `HKLM` Run and in
  the common Startup folder affect every account of the PC.

To restore a startup entry, open its record under
`%LOCALAPPDATA%\WinForge\Backups\Startup`: recreate the registry value (key,
name, type, data), move the shortcut back to its original path, or run
`Enable-ScheduledTask -TaskName <name> -TaskPath <path>`.

With `-ApplySystemConfig`, per-user settings go to the account that runs the
deployment (named in the list, with a warning when it is not the user of the
desktop). The DNS servers of a domain-joined PC are not changed; elsewhere only
physical adapters and Hyper-V external adapters that are up and have an IPv4
default gateway are changed; no other virtual adapter, such as a VPN, is touched. Widgets are hidden for all accounts.

### Restoring Windows settings

The deployment log records each value before it is changed. It is
`%LOCALAPPDATA%\WinForge\Logs\deployment_<date>_<time>.log`, in the account that
ran the deployment; the **Logs** page lists it. When a run started in Windows
PowerShell continues in PowerShell 7, it writes two logs: the values are in the
second one. For a scheduled deployment, look in
`C:\Windows\System32\config\systemprofile\AppData\Local\WinForge\Logs` as
administrator.

To undo, use the log of the **first** run: a later one records the values set by
WinForge itself. In an elevated PowerShell, keeping the single quotes (a key can contain `{...}`):

- Registry value: `Set-ItemProperty -Path '<key>' -Name '<name>' -Value <data>`; if
  the log says it did not exist,
  `Remove-ItemProperty -Path '<key>' -Name '<name>'`.
  The log shows `<key>\<name> : <type> <data>`, for example `DWord 1`: give only
  the data, between single quotes when it is text.
- DNS of an adapter on DHCP:
  `Set-DnsClientServerAddress -InterfaceIndex <index> -ResetServerAddresses`;
  otherwise `-ServerAddresses <addresses>` instead of the last switch.
- Service: `Set-Service -Name <name> -StartupType <type>`; for a delayed start,
  `sc.exe config <name> start= delayed-auto`.
- Firewall: `Set-NetFirewallProfile -Profile <profile> -Enabled False`.
- Power plan: `powercfg.exe /setactive <guid>`.
- Start menu folders of your account: if the log of the first run says that
  `LayoutModification.json` was backed up, copy the backup it names from
  `%LOCALAPPDATA%\WinForge\Backups\StartMenu` to
  `%LOCALAPPDATA%\Microsoft\Windows\Shell\LayoutModification.json`. If it says
  nothing, the file did not exist before: delete it.
- Start menu of new accounts: if the log of the first run says that the Default
  profile layout was backed up, copy the `DefaultProfile_Backup_<date>.bin` file
  it names from `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts` to
  `C:\Users\Default\AppData\Local\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState\start2.bin`
  (`start.bin` on Windows 11 21H2). If it says nothing, delete that file.
- Shortcuts copied into the Start menu of all users: delete them from the category
  folders, for example `Browser`, in
  `C:\ProgramData\Microsoft\Windows\Start Menu\Programs`. The log lists these
  categories.

### Edit an Existing Profile

1. Open `Applications`.
2. Select the profile in the `Profile` selector.
3. Check or uncheck applications in the grid.
4. Click `Update profile`.
5. Read how many applications are added and removed, then confirm.

The profile file is updated with the current checked applications. If the
profile inherits from another profile, inherited applications remain selected
because they are owned by the parent profile. Edit the parent profile to remove
those inherited applications, or save a new profile without that parent.

### Create a New Profile

1. Select the applications you want.
2. Click `Save Profile`.
3. Choose a new profile name and optional parent profile.
4. Save.

## Updates, Selection Files and Failed Items

On the **Applications** page:

- **Scan for Updates** looks for updates. **Select updates** then ticks the applications that have one. If some applications could not be checked, the page names them and keeps the updates already known.
- To leave an update aside, right-click the application, then click **Ignore this version** or **Ignore all updates**. With **Ignore this version**, a newer version is offered again. An ignored update is not counted, the **Has Updates** filter and **Select updates** leave it out, and no grouped update takes it. The row says **Update ignored**, and the page says how many updates are ignored. **Update** in the menu of the application still installs it.
- To offer it again, right-click the application and click **Stop ignoring updates**, or click **Stop ignoring** in **Settings**, **Data** tab, which lists the ignored updates. No new scan is needed.
- The command line and the schedules do not read this choice: they can update an application whose update you ignored.
- To let a new version wait, set **Delay for new versions** in **Settings**, **Data** tab, in days (at most 90, off by default). This also holds back security updates. The age of a version comes from the release date WinGet gives or, without one, from the day WinForge first saw it offered. Release dates are read at the next search for updates: until then, a version WinForge knows nothing about counts as first seen today. A held version behaves as an ignored one, and the row says from which date it is offered. **Update** in the menu of the application still installs it.
- An application that releases often is not held for ever: once it has been held for twice the delay, the current version is offered. The command line and the schedules do not read this setting.
- When another installation is running, an update waits and tries again, after 15, 30, then 60 seconds. The row says when the next attempt is. All attempts share the time limit of the application. Stopping a batch still takes effect after the current application.
- When an update fails because files are in use, the message names the programs that use them, when WinForge can find them. It never closes or stops a program: close it, then try again.
- **Selection file** exports the selection to a file, or imports one.
- After an operation, the summary names what failed and why. **Retry failed** runs those items again. **Execution history** keeps the results.
- An installation resumed or retried runs only when the application is still the same in the catalog. Otherwise the message asks you to select it again on the **Applications** page.
- **Installed, WinForge cannot update it** means that no source of the catalog can update this copy. When the reason is known, for example a pinned package, it is shown instead. Otherwise, use the updater of the application.
- Only one operation runs at a time. Closing WinForge during work asks first. WinForge opens once per session.
- **Update profile** asks first, and keeps the previous profile file as a `.bak` file. There is only one: the next update replaces it. If the list is already the same, nothing is saved.

## Keyboard Shortcuts and Columns

Press **F1** to see the list of keyboard shortcuts. To open a page, hold `Ctrl` and press a number of the top row:

| Shortcut | Page |
|---|---|
| `Ctrl+1` | **Dashboard** |
| `Ctrl+2` | **Prerequisites** |
| `Ctrl+3` | **Applications** |
| `Ctrl+4` | **Monitoring** |
| `Ctrl+5` | **Settings** |
| `Ctrl+6` | **App Catalog** |
| `Ctrl+7` | **Logs** |

To choose the columns of the **Applications** page:

1. Click the **Columns** button (table icon).
2. Tick or untick **Favorites**, **Version**, **Status**, **Category**, **Sources** or **Logs**.

All these columns are shown by default, and your choice is kept. **Reset to defaults** shows them all again.

## Typical Workflow
1. Install the runtimes you need on the Prerequisites page.
2. Review selected apps.
3. Launch deployment.
4. Check logs if any step fails.
5. To remove what WinForge installed, see [Rollback and Recovery](#rollback-and-recovery).

## Scheduled Deployments

In **Settings**, open the **Schedule** tab. Select a profile, a schedule type and a date and time, then click **Schedule**. A weekly schedule runs on the weekday of the chosen date. **At Startup** and **At Logon** ignore the date and time. A one-time schedule in the past is refused.

Under the profile list, a sentence names the applications of the chosen profile, inherited ones included, that a schedule cannot install. It does not prevent you from scheduling. Install them from the **Applications** page. Runs can still report them as failed: a schedule usually does not see what is installed for one account only.

A schedule runs in the PowerShell 7 of `C:\Program Files\PowerShell\7` when it is there at the moment you create it. Otherwise it starts in Windows PowerShell, which comes with Windows. Each run then installs PowerShell 7 when it is missing and continues in it; when PowerShell 7 cannot be installed, the run goes on in Windows PowerShell. An installer of these prerequisites that does not end is stopped after 60 minutes (10 minutes for the Chocolatey package of PowerShell 7), and the next source is tried, if there is one. If you remove PowerShell 7 later, a schedule created with it no longer starts: the **Attention** column of the list says "The PowerShell of this schedule is no longer on the PC: click Update."

Scheduling captures the selected user profile and all inherited profiles. User profiles take precedence over packaged defaults. Later changes to profiles or to App Catalog do not change an existing schedule; remove it and create it again to use them.

The task runs as SYSTEM, so it does not run the installation folder. Scheduling copies the engine, the application catalog and the profiles into `%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`, which only administrators and SYSTEM can access, and checks every copied file against its source. A schedule therefore keeps the WinForge version it was created with until you update it. The installation folder can then be moved or removed. Removing a schedule deletes its folder, and is refused while the task is running. A one-time schedule that has already run stays until you remove it. During a scheduled run, the temporary folder is inside the deployment folder.

A scheduled deployment installs the applications of the profile and, like the command line, Chocolatey, the default runtimes and Java. It never applies Windows settings, the Start menu or the startup blacklist. A deployment started from the application does not apply them either: use the command line with `-ApplySystemConfig` or `-ApplyStartupBlacklist`. If the PC is off at the chosen time, Windows starts the deployment as soon as it can afterwards. A run is stopped after 4 hours.

A schedule can install applications that only WinGet offers, for all users of the PC. WinGet is used after Chocolatey and direct download. Microsoft does not support the WinGet command line for the SYSTEM account: WinForge uses it because it was tried on Windows 11 ARM64 and Windows Server 2025, and an application it cannot install is reported as failed. Windows 11 x64 and Windows 10 were not measured.

Of the 59 applications that have only WinGet or the Microsoft Store, SYSTEM installed 15 on both systems, Brave, PdfCraft, NAPS2, Joplin, Shotcut, Subtitle Edit, Krita, darktable, Bulk Crap Uninstaller, Cryptomator, Bruno and VSCodium on Windows Server 2025 (measured on 2026-12-24; not tried on Windows 11 ARM64), and Windows Terminal Preview on Windows 11 ARM64 only (measured on 2026-12-23). Visual C++ 2015-2022 x86 and Windows Terminal were already there on both, and SYSTEM saw them. UniGetUI, added on 2026-12-31, was not tried with a schedule. The other 28 stay out:

- Microsoft Store only (4): Quick Assist, WiFi Analyzer, WhatsApp Desktop, CUE Splitter.
- Offered for one account only (10): Proton Drive, Google Antigravity, Google Antigravity IDE, Ollama, Msty, Poe, Flow Launcher, Jan, Vibe, QuickLook.
- Delivered as a ZIP file, which WinGet cannot extract for SYSTEM (12): 12 NirSoft tools (FullEventLogView, HashMyFiles, LastActivityView, NetworkInterfacesView, SearchMyFiles, ShellExView, TurnedOnTimesView, UninstallView, USBDeview, WhatIsHang, WifiInfoView, Wireless Network Watcher).
- Codex CLI, which needs another application delivered as a ZIP file.
- Handy, which needs the Vulkan runtime, that WinGet does not offer for all users.

Ten more have other sources, but those install them for the SYSTEM account only, where nobody can start them, or never end: Signal Desktop, Discord, Telegram, Playnite, Textify, AB Download Manager, Postman, Insomnia, balenaEtcher and Spotify (measured on Windows Server 2025 on 2026-12-24). A schedule no longer uses Chocolatey or direct download for them, nor for Notion, Tabby and Obsidian, which WinGet installs for all users. This goes by the application: another address that you give one of them in the catalog is not used by a schedule either.

A schedule reports them as failed in the log, with the reason, unless Windows already has them. The run goes on and ends with code 1. Some applications finish at the next sign-in of each account: Windows packages, and GitHub Desktop, which installs itself then.

For this, the PC needs App Installer (WinGet) 1.26.510 or later, which arrives after a first sign-in to Windows, and Visual C++ x64, which the schedule installs before the applications. SYSTEM usually does not see an application installed for one account only, a Store application included, unless Windows provides it to all accounts. The schedule then tries to install it for all users. When that works, the copy of the account stays. When it does not, the application is reported as failed, at each run. The **Sources** column of App Catalog shows the sources of each application.

A schedule installs the whole `Base` profile (measured on Windows Server 2025 on 2026-12-24). The other supplied profiles have applications that it may not install:

- WhatsApp Desktop, in `Office`, so also in `Gaming` and `Personnel`.
- Signal Desktop, in `Office`, so also in `Gaming` and `Personnel`.
- Discord, in `Gaming`, so also in `Personnel`.
- Proton Drive, in `Personnel`, and Windows Terminal Preview, installed on Windows 11 ARM64 only, not on Windows Server 2025.
- Windows Sandbox, in `Personnel` and `Enterprise`: Windows Home does not have it.
- WiFi Analyzer, in `Diagnostic`: it comes only from the Store and is reported as failed on a physical PC. In a Hyper-V or VMware virtual machine or in Windows Sandbox, it is skipped.

Install them from the application or the command line, and schedule your own profile without them, so that the run does not end with code 1.

After you update WinForge, the **Attention** column says "Uses an older version of WinForge: click Update." Select the schedule and click **Update**. It keeps its profile, day and time and goes on with this version. A disabled schedule stays disabled. The profile is the one kept with the schedule: to use a profile changed since, remove the schedule and create it again. If a run was missed and is waiting, it is dropped.

**Update** is refused, and the message says why, when the schedule is running or starts in less than 10 minutes, when its one-time date has passed, when its task was changed by hand in Task Scheduler, when it is an old unprotected schedule, when this version refuses its profile, or when it installs an application that this version does not have, for example one that you added to the previous version. Other changes made in Task Scheduler, such as the time limit or the description, are not kept.

Scheduling is refused when a folder under `%ProgramData%\WinForgeProtected` is owned by another account, or can be changed by anybody other than administrators and SYSTEM. The message names the folder: an administrator must delete it, then create the schedules again. Schedules made by a version older than December 23, 2026 read their profile from `%ProgramData%\WinForge\ScheduledProfiles`. New schedules do not use that folder, and WinForge never changes it, even when such a schedule is removed. Keep it, and the old installation folder, until you have recreated these schedules; an administrator can then delete it.

A schedule created by a version older than December 23, 2026 still runs from the installation folder, which a standard user may be able to modify. In the list, the **Attention** column says "Old, unprotected schedule: delete it, then create it again." (in PowerShell, the property `NeedsRecreation` is true). Select it, click **Remove**, then create it again. It is never changed automatically. If WinForge is updated in the same folder, such a schedule, which used to stop at once, can start to install applications: check the list after an update.

New Start menu layout backups are written to `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts`, or to `%ProgramData%\WinForge\Backups\StartMenuLayouts` for a SYSTEM deployment. Backups in the `Backups` folder of the installation are still listed.

## Rollback and Recovery

New successful installations are recorded as they finish, including parallel installations. Applications detected before installation are excluded, even when a forced reinstall is requested. The journal persists across worker processes and remains available until entries are rolled back or explicitly cleared.

Automatic rollback supports Winget and Chocolatey. A rollback never uninstalls a shared runtime (Visual C++, .NET Desktop Runtime, Java JRE): other programs may use it by then. It keeps it, says so, and removes the rest. Other installation methods remain listed for manual recovery. A partial failure keeps the failed entries for a later attempt and reports the number actually removed. An unreadable or unwritable recovery file raises an error; preserve the file and resolve the storage problem before retrying.

The application has no rollback button. On the **Applications** page, select the applications you no longer want, then click **Uninstall Selected**. WinForge checks that each one is gone, except runtimes, Windows packages and some tools such as VS Code and Git. If one is still detected after 20 seconds, it says so and counts it as skipped: its uninstaller may be waiting for a click in another window, the application may be running, or another copy may be installed, one for your account and one for the PC. A plan applied with the [PowerShell workbench](DEPLOYMENT_WORKBENCH.md) can be rolled back alone, after a confirmation.

To remove at once everything the journal lists, open PowerShell as administrator in the WinForge folder, with the account that made the installations, and look at the list first:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Import-Module .\Modules\StateManager.psm1
(Get-RollbackState).InstalledApps | ForEach-Object { [pscustomobject]$_ } | Format-Table AppName, Method, InstalledAt
```

The list covers all the installations recorded so far for this account, not only the last one. Those of a scheduled deployment are in the journal of SYSTEM. The next command uninstalls every Winget and Chocolatey entry without asking, except the shared runtimes, which stay on the PC and leave the list; the other entries stay in the list and are reported as failed:

```powershell
Import-Module .\Modules\InstallationOrchestrator.psm1
Invoke-Rollback
```

## Application Catalog
- Browse and edit the application database from the GUI.
- Edits preserve verification metadata when the application payload does not change.
- Edits are saved in `Apps\Database\applications.json` of the WinForge folder. A new release extracted into another folder comes with its own catalog. To carry your changes over, keep in mind that App Catalog selects one application at a time. In the old version, export the applications that you added one by one (**Export**, **Export Selected**), each in its own file, then **Import** each file in the new version and choose **Skip duplicates**. For a supplied application that you changed, make the change again in the new version: **Replace existing** brings back the complete old entry, with its download, its checksum and its detection.
- In the source repository, run `Tools/Validate-AppDatabase.ps1` after database changes. This script is not in the release archive.

## Troubleshooting
- Verify admin rights for system-level operations.
- Ensure internet connectivity for package sources.
- Read the reason of a failure in the summary shown after the operation, then use **Retry failed**. **Execution history** on the **Applications** page keeps the results.
- Open the **Logs** page, or the folder `%LOCALAPPDATA%\WinForge\Logs`.

For contributors, the source repository (not the release archive) also contains `Run-All-Checks.ps1`, `Tools/Validate-AppDatabase.ps1` and `Tools/Invoke-WinsightSmoke.ps1`.

## Security Limits

- In an elevated session, the installers that WinForge downloads itself (direct downloads, the Chocolatey package, the PowerShell 7 MSI) are prepared in a new folder of `%ProgramFiles%\WinForge-staging` that only administrators can change, and deleted afterwards. If WinForge cannot prepare this folder, it runs nothing. After each EXE or ZIP installer that WinForge downloads itself, its temporary folder stays, in case a program it started still uses it. Only administrators and the account that ran it can read it, and a later run that downloads an installer removes it once it is more than a day old.
- To detect applications, WinForge uses tools found through PATH (git, python, node, dotnet, java, code, codex, claude and others). In an elevated session, it runs such a tool only when it is a program that only administrators can change. It does not run a program stored in a folder of your account or an alias, nor a script (`.cmd`, `.bat`, `.ps1`), even in a protected folder: it reads the product name and the version in the file of the program, when there is one. The log names the programs that were found and not run. This is normal for a program installed for your account: there is nothing to repair. A program that only administrators can change may itself start another one from a folder of your account, as the version manager Volta does. WinForge does not check that second program.
- An application detected that way can be shown as installed without a version. A missing version alone never makes WinForge offer an update or install the application again. When the file does not say enough, WinForge uses its other means: identifiers, the WinGet list and the registry. If none of them shows the application, it counts as not installed, and WinForge can install it next to the copy that is there. The log of a deployment started with the script says so. For an application that is detected by the presence of its command alone, such as Git or Node.js, a program of that name is enough to count as installed, even when it is not run. The prerequisites of a deployment do not install Java when a `java` is there and is not run: the summary shows `[NOT RUN]` and the log says why.
- Outside schedules, WinForge still starts `winget` by its name, found through PATH. The tools it runs also read the settings and the environment variables of your account. A program without administrator rights that can change them, or the WinForge folder, can therefore get its code run as administrator. Extract WinForge into a folder that only administrators can change, for example under `C:\Program Files`, and do not run it on an account where you do not trust every program.
- On a PC without Chocolatey, a folder of PATH that ordinary users can write to can make an application read as already installed, so it is skipped.
- In an elevated session, the application, the deployment script and the workbench load PowerShell modules only from the folders of the PC. A module installed for your account only is not loaded.
- Links, logs and folders are opened with the rights of the desktop. When WinForge cannot tell whose desktop it is, it opens nothing and shows the address or the path, so that you can open it yourself. When WinForge runs with another account than the one of the desktop, it opens them itself, in that account.

## Other Known Limits

- App Catalog cannot install a chosen version: WinGet and Chocolatey install the latest one. A version typed in an earlier WinForge was never applied.
- In the application editor, the installer type of a direct download and the minimum version of the detection are saved but not used. WinForge finds the installer type from the file name in the address. Clearing the silent arguments of a direct download keeps the previous ones.
- The breadcrumb is not visible.
- The navigation menu exposes no usable action to assistive technologies.
- The visual tests of this release use screenshots of a Windows Server machine only, not of Windows 11 or Windows 10.

## Additional References
- API documentation: `Docs/API_DOCUMENTATION.md`
- Project README: `README.md`

## Deployment preparation and recovery

See [deployment previews, execution history and the PowerShell workbench](DEPLOYMENT_WORKBENCH.md).


## Virtualization applications and VM acceptance

The 2026-09-08 VMware campaign does not validate operation of a hypervisor or emulator requiring hardware virtualization inside the guest. Installing and detecting a package does not prove that its engine can start. This environment boundary alone is not a WinForge defect.

Runtime acceptance requires suitable physical hardware or a nested-virtualization configuration explicitly supported by the vendor. No nested-virtualization change or new trial of these applications was performed for the release of 2026-09-08. See [Microsoft's requirements for nested Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Historical installation statuses remain unchanged; this exclusion does not imply success.
