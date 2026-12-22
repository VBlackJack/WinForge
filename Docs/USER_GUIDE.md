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

Current framework display version: `2026090801`.

## Quick Start
1. Extract the release archive.
2. Run `WinForge.cmd` or start the GUI executable.
3. Select a profile or adjust the application selection manually.
4. Start deployment and monitor progress.

## Runtimes and tools

WinForge starts on a new PC without any runtime already installed. On the **Prerequisites** page:

- **Runtimes**: one line per runtime, with its state and, for .NET, the end of support. The runtimes that are needed by default, still supported and not found are ticked: .NET Desktop Runtime 10 and the Visual C++ redistributables. Tick or untick, then **Install selected runtimes**.
- A line marked **Could not be checked** means the detection failed or was refused, not that the runtime is absent. **Check Status** looks again at the PC itself, so a runtime installed or removed outside WinForge is seen.
- **Tools**: **Install tools** installs Chocolatey and PowerShell 7. Only WinGet is required. It comes with "App Installer" from the Microsoft Store; WinForge does not install it.

The command-line deployment installs the default runtimes and Java without asking. It no longer installs .NET 6, 8 or 9: add `DotNetDesktopRuntime8` to a profile to get .NET 8.

## Profiles
- `Base`: Core apps and utilities.
- `Office`: Productivity-focused setup.
- `Gaming`: Games and communication tools.
- `Personnel`: Developer-oriented stack.
- `Enterprise`: Security and IT management tools. Its privacy and firewall settings apply only with `-ApplySystemConfig`.
  It does not apply hardening, password, audit or compliance policies.

Profiles can inherit from other profiles. For example, `Gaming` builds on
`Office`, and `Office` builds on `Base`.

System settings are merged key by key: a child profile overrides only the keys it
declares, and lists such as `DnsServers` are replaced as a whole.

### Command-Line Options

A deployment installs applications only, unless you ask for more.

`Deploy-Win11Environment.ps1` accepts, among others:

- `-ApplySystemConfig`: applies the Windows settings of the profile, organizes
  the Start menu and pins it (which rewrites the layout of the default user). The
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

The deployment log records each value before it is changed. To undo, use the log
of the **first** run: a later one records the values set by WinForge itself. In
an elevated PowerShell, keeping the single quotes (a key can contain `{...}`):

- Registry value: `Set-ItemProperty -Path '<key>' -Name '<name>' -Value <data>`; if
  the log says it did not exist,
  `Remove-ItemProperty -Path '<key>' -Name '<name>'`.
- DNS of an adapter on DHCP:
  `Set-DnsClientServerAddress -InterfaceIndex <index> -ResetServerAddresses`;
  otherwise `-ServerAddresses <addresses>` instead of the last switch.
- Service: `Set-Service -Name <name> -StartupType <type>`; for a delayed start,
  `sc.exe config <name> start= delayed-auto`.
- Firewall: `Set-NetFirewallProfile -Profile <profile> -Enabled False`.
- Power plan: `powercfg.exe /setactive <guid>`.
- Start menu layout: copy the file back from
  `%LOCALAPPDATA%\WinForge\Backups\StartMenu`.
### Edit an Existing Profile

1. Open `Applications`.
2. Select the profile in the `Profile` selector.
3. Check or uncheck applications in the grid.
4. Click `Update profile`.

The profile file is updated with the current checked applications. If the
profile inherits from another profile, inherited applications remain selected
because they are owned by the parent profile. Edit the parent profile to remove
those inherited applications, or save a new profile without that parent.

### Create a New Profile

1. Select the applications you want.
2. Click `Save Profile`.
3. Choose a new profile name and optional parent profile.
4. Save.

## Typical Workflow
1. Install the runtimes you need on the Prerequisites page.
2. Review selected apps.
3. Launch deployment.
4. Check logs if any step fails.
5. Use rollback if needed.

## Scheduled Deployments

Open the scheduled deployments tab in Settings with administrator privileges. Select a profile, a trigger and a date/time, then create the deployment.

Scheduling captures the selected user profile and all inherited profiles. User profiles take precedence over packaged defaults. Later profile edits do not change an existing schedule; recreate the schedule to use those edits.

The task runs as SYSTEM, so it does not run the installation folder. Scheduling copies the engine and the profiles into `%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`, which only administrators and SYSTEM can access, and checks every copied file against its source. A schedule therefore keeps the WinForge version it was created with: recreate it after an update. The installation folder can then be moved or removed. Removing a schedule deletes its folder, and is refused while the task is running. A one-time schedule that has already run stays until you remove it. During a scheduled run, the temporary folder is inside the deployment folder.

Scheduling is refused when a folder under `%ProgramData%\WinForgeProtected` is owned by another account, or can be changed by anybody other than administrators and SYSTEM. The message names the folder: an administrator must delete it, then create the schedules again. Schedules made by an earlier version used `%ProgramData%\WinForge\ScheduledProfiles`. That folder is no longer used and is never changed, even when such a schedule is removed: you may delete it by hand.

A schedule created by an earlier version still runs from the installation folder, which a standard user may be able to modify. It is reported as needing to be recreated (`NeedsRecreation`); remove it and create it again. It is never changed automatically.

New Start menu layout backups are written to `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts`, or to `%ProgramData%\WinForge\Backups\StartMenuLayouts` for a SYSTEM deployment. Backups in the `Backups` folder of the installation are still listed.

## Rollback and Recovery

New successful installations are recorded as they finish, including parallel installations. Applications detected before installation are excluded, even when a forced reinstall is requested. The journal persists across worker processes and remains available until entries are rolled back or explicitly cleared.

Automatic rollback supports Winget and Chocolatey. Other installation methods remain listed for manual recovery. A partial failure keeps the failed entries for a later attempt and reports the number actually removed. An unreadable or unwritable recovery file raises an error; preserve the file and resolve the storage problem before retrying.

## Application Catalog
- Browse and edit the application database from the GUI.
- Edits preserve verification metadata when the application payload does not change.
- Use `Tools/Validate-AppDatabase.ps1` after database changes.

## Troubleshooting
- Verify admin rights for system-level operations.
- Ensure internet connectivity for package sources.
- Re-run checks with `Run-All-Checks.ps1`.
- Validate the app database with `Tools/Validate-AppDatabase.ps1`.
- Run the opt-in GUI smoke with `Tools/Invoke-WinsightSmoke.ps1` when changing desktop UI workflows.

## Additional References
- API documentation: `Docs/API_DOCUMENTATION.md`
- Project README: `README.md`

## Deployment preparation and recovery

See [deployment previews, execution history and the PowerShell workbench](DEPLOYMENT_WORKBENCH.md).


## Virtualization applications and VM acceptance

The 2026-09-08 VMware campaign does not validate operation of a hypervisor or emulator requiring hardware virtualization inside the guest. Installing and detecting a package does not prove that its engine can start. This environment boundary alone is not a WinForge defect.

Runtime acceptance requires suitable physical hardware or a nested-virtualization configuration explicitly supported by the vendor. No nested-virtualization change or new trial of these applications was performed for this release. See [Microsoft's requirements for nested Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Historical installation statuses remain unchanged; this exclusion does not imply success.
