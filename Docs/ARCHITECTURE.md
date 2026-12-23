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

# WinForge Architecture

[Français](ARCHITECTURE.fr.md)

WinForge combines a PowerShell automation framework with a WPF desktop GUI.
The repository keeps the installation engine, application catalogue, profiles,
GUI, tests, and maintenance tooling together so a release can be built and
validated from one checkout.

## Runtime Layout

- `Core/`: shared PowerShell framework modules, logging, secure storage, REST API support, and module loading.
- `Modules/`: install, update, rollback, profile, prerequisite, scheduled deployment, and system-configuration modules.
- `Apps/Database/applications.json`: canonical application catalogue consumed by both PowerShell and the GUI.
- `Profiles/`: built-in deployment profile definitions.
- `Config/`: version, feature flags, API settings, timeouts, localization, and source configuration.
- `GUI/WinForge.GUI/`: WPF .NET 10 application.
- `GUI/WinForge.GUI.Tests/`: unit and static-analysis tests for GUI behavior, accessibility, localization, and services.
- `GUI/WinForge.GUI.UITests/`: opt-in desktop smoke tests.
- `Tools/`: validation and maintenance scripts.
- `Schemas/`: JSON schemas for configuration files, profiles, the catalogue and API requests.
- `Plugins/`: plugins discovered at run time. The repository holds a template only, and the release package does not contain this folder.

## GUI Architecture

The GUI follows MVVM with service-backed ViewModels:

- ViewModels expose commands and observable state.
- Services own filesystem, PowerShell, dialogs, settings, profile, catalogue, and deployment concerns.
- Batch app operations are delegated to coordinators for scanning, installation, update, and uninstall workflows.
- `OperationGate` allows one operation on the PC at a time, across all pages. Take it before starting one, and release it afterwards.
- WinForge opens once per Windows session: a second start shows the window of the first one. Applications started from WinForge go through the desktop shell and do not run as administrator.
- User-facing strings are localized through `Resources.resx` and `Resources.fr.resx`.
- Visual tokens live in `App.xaml` and theme bridge resources rather than inline view literals.

## Profiles

Profiles are JSON documents with:

- `Name`
- `Description`
- optional `Version`
- `Inherits`
- `Applications`
- optional `SystemConfig`

The loader checks the root level of each profile against `Schemas/deployment-profile.schema.json`. A profile that fails is refused, and so is a profile that inherits from it. A missing parent, or a schema that cannot be read, gives a warning. The refusal is an `InvalidDataException`: no code may decide on the text of a message.

A deployment installs the applications only. `SystemConfig` is applied only with `-ApplySystemConfig` of `Deploy-Win11Environment.ps1`, which also organizes the Start menu. A setting that a child inherits is merged key by key.

The GUI migrates bundled profiles into the user data profile directory on first run. The Applications page can:

- apply a profile to the app selection,
- save the current selection as a new profile,
- update the selected profile from the current checked apps.

When a profile inherits from a parent, inherited applications remain owned by the parent. Updating the child profile writes only the direct application delta for that child. The JSON writer preserves other properties, including SystemConfig, and replaces the completed file atomically.

## Theming

`Resources/FluentThemeBridge.xaml` provides design-time fallback brushes. At runtime, `ThemeService` applies the selected ThemeForge palette and bridges semantic WinForge brushes from the active palette. This keeps status colors, row backgrounds, text, borders, icons, and selection states aligned with the current theme and accent.

## Public API

The PowerShell REST API is configured through `Config/api-settings.json` and implemented in `Core/RestApiServer.psm1`. It is local-first by default and supports API-key authentication, CSRF protection for mutating requests, rate limiting, version checks, profile discovery, application discovery, deployment, rollback, and cache status endpoints.

## Plugin isolation

Plugins are PowerShell modules discovered under `Plugins/`. Two independent controls bound
what they can do when sandboxing is enabled:

- **Static validation** (`Core/PluginSandbox.psm1`) parses the plugin AST and enforces
  allowlists: an allowlist of cmdlets, and an allowlist of .NET types. Any type reference or
  static member access outside that list is rejected. This is an allowlist rather than a
  denylist because every unlisted type is a potential execution primitive.
- **Runtime isolation** runs hook handlers and load probes inside a background job, in a
  runspace whose `InitialSessionState` declares ConstrainedLanguage. The language mode must
  be declared on the session state rather than assigned afterwards: a scriptblock carries
  the language mode it was compiled under.

`Import-Plugin` stores the validated source snapshot and exported function names as data.
It never imports that source into the main session while sandboxing is enabled. Each hook
imports the same snapshot in the constrained worker, preserving module variables and helpers.
Later changes to the original file do not change the registered handler. When
`trustedPublishers` is non-empty in `Config/plugins-settings.json`, entry points must also
carry a valid Authenticode signature from one of those publishers.

## Command detection

A catalog entry may declare `Detection.Command`, which launches a program to decide whether
an application is installed. Catalogs can be imported, so that input is untrusted and the
same two allowlists gate every execution path - the GUI detection probe, the post-update
verification in the application-management service, and the PowerShell detection modules:

- **`allowedExecutables`** restricts which programs may run.
- **`allowedArguments`** restricts what they may be asked to do.

Both live in `Config/detection-allowlist.json` and load fail-closed: a missing, unreadable
or malformed file denies every Command detection rather than permitting arbitrary ones.
The failure is logged loudly, because the PowerShell engine then reports these applications as
not installed, unless winget lists them. The GUI keeps them apart: a rule that was refused,
failed or ran out of time leaves the state undetermined.

The second list is not redundant. The executable list has to permit interpreters
(`python`, `node`, `pwsh`, `ruby`, `perl`, `php`) because they are what several entries
probe, and an interpreter takes code as an argument. Filtering shell metacharacters does
not help there - `pwsh -Command Start-Process calc` contains none. Detection only ever
needs to ask a program for its version, so the arguments are allowlisted as well.

Registry rules follow `Config/detection-registry-policy.json` in the same way: a key is read
only when it matches `allowedPatterns` and no entry of `blockedPatterns`. These two detection
files have no schema and are not covered by the check described below.

## Trust in folders and in Chocolatey

WinForge runs as administrator, and a scheduled deployment runs as SYSTEM. What they run must
not come from a place that a standard user can change.

- `Core/DirectoryTrust.psm1` tells who can change a folder. `Get-DirectoryTrustViolation`
  returns the accounts, other than the trusted ones, that own or can change it.
  `Find-ReparsePointInPath` returns the first junction or symbolic link of a path.
- `New-ProtectedStagingDirectory`, in the same module, creates the folder where a downloaded
  installer is prepared: direct downloads, the Chocolatey package and the PowerShell 7 MSI.
  In an elevated session it is a new folder
  `<Program Files>\WinForge-staging\WinForge-staging-<guid>` that only Administrators and SYSTEM
  can change, and nothing is run when it cannot be created. It is not below ProgramData, where
  every user can create folders. For a direct download, the installer also gets its `TEMP`
  folder there. `Remove-ProtectedStagingDirectory` deletes the folder afterwards.
  In an elevated session, the `TEMP` folder of an EXE or ZIP installer is a second staging
  folder, which is not deleted: a program left running may still use it. Only Administrators,
  SYSTEM and the account that ran the installer can read it. A later run that prepares a
  download removes the folders that are more than a day old, including those that an
  interrupted run left. An existing `WinForge-staging` root is accepted when only the accounts
  trusted on Program Files can change it.
  In a session that is not elevated, the folder is in the temporary folder of the user.
- `Core/ChocolateyTrust.psm1` is the only way the engine and the tools run Chocolatey.
  `Get-RunnableChocolatey` looks for `choco.exe` through PATH. In an elevated session it judges,
  before each run, the program, its folder, the parents of that folder, and the main `choco.exe`
  that `bin\choco.exe` starts. It returns `Program`, the path to run, or `Refusal`, the reason
  why a program that is there is not run. Both are empty when Chocolatey is absent.
- `Resolve-DetectionProgram` applies the same rule to a detection command that names `choco`.
  A refused Chocolatey counts as installed, with an unknown version.
- `Resolve-ElevatedCommand`, in the same module, applies that judgement to the other commands of
  the detection rules, and to `dotnet` and `java` in the prerequisites. In an elevated session it
  reads PATH itself, without PATHEXT, and looks for `.exe`, `.cmd`, `.bat` and `.ps1`. Only a
  trusted `.exe` is run, by its full path. Unlike for Chocolatey, an administrator account that
  owns the program, its folder or a parent is not enough: a program of that account could change
  it without elevation. A program whose path holds a square bracket or a backtick is not run
  either: PowerShell can read that path as another one. A script is not run even in a trusted
  folder: it starts programs that nobody judged.
  A trusted program can do the same, as the version manager Volta does: that second program is
  not judged.
- A program that is not run is described from its file; a script, from the program of the same
  name one folder above, when there is one.
- When that description does not prove the application, or when a trusted program answers no
  after another one was passed over, the rule is undecided, and the identifiers, the WinGet list
  and the registry are asked. If they show nothing, the application counts as not installed, and
  the engine logs a warning. A rule without an expected text asks only whether the command is
  there: a program that is not run then proves the application.
- `winget` does not go through that function. `Modules/ParallelDetection.psm1`, which nothing
  calls, does not use it either.
- `Core/PackagedProgramTrust.psm1` judges a program of a Microsoft package before an account
  without a profile runs it. `Get-RunnableWinGet` is how the engine finds WinGet. A session that
  is not SYSTEM runs `winget` by name. A schedule never uses that name: its prerequisites use
  Chocolatey, or a direct download for PowerShell 7, and the engine takes `winget.exe` from
  the package folder of App Installer below `Program Files\WindowsApps`, and runs it only after a
  check of the version, the owner and rights of the folder and its parents, the Microsoft
  signature, the Visual C++ runtime and the temporary folder. The path holds the version and
  changes with each update of the package: it is asked for each time and never stored.
- For SYSTEM, the sources of an application are tried in this order: Chocolatey, direct download,
  WinGet, Store. What a schedule installed before WinGet was reachable keeps being installed the
  same way, and Microsoft does not support the WinGet command line for SYSTEM.
- `GUI/WinForge.GUI/Services/DirectoryTrustRules.cs`, `ChocolateyProgramService.cs` and
  `ElevatedCommandResolver.cs` apply the same rules in the GUI. Change both sides together:
  `Tests/ElevatedCommands.Tests.ps1` and `ElevatedCommandTests.cs` hold the same main cases.
- `GUI/WinForge.GUI/Services/PowerShell/PowerShellHost.cs` holds the one rule that picks the
  PowerShell the application starts: the `pwsh.exe` of `%ProgramFiles%\PowerShell\7`, else the
  Windows PowerShell of the Windows folder. The application runs elevated, so PATH, the Store
  alias and the folders of the account are not used. The restart of a command-line deployment in
  PowerShell 7 uses the same file of Program Files.
- The module path statement keeps the module folders of the PC in an elevated session. It is
  written in three places that must stay identical: `PowerShellHost.cs`, which puts it before
  every script of the application, `Deploy-Win11Environment.ps1` and
  `Tools/Deployment-Workbench.ps1`. `Tests/ElevatedModulePath.Tests.ps1` compares them. It uses
  only language and .NET calls, because a cmdlet would already look for a module. Opening a
  parallel runspace rewrites the module path of the process: the parallel installation sets it
  back, and the registry scan of detection opens no runspace.
- `GUI/WinForge.GUI/Services/DesktopOpener.cs` opens the links, logs and folders. It accepts an
  http or https address, or an existing full path. The shell of the desktop user opens it
  without administrator rights. When the shell belongs to another account, the application opens
  it itself. When the account cannot be told, it is refused rather than opened elevated.
- A resumed or retried installation uses its stored definition only while it equals the entry of
  the catalog (`AppInstallationCoordinator`). For such an installation the catalog decides; the
  stored record only confirms it.

`Modules/ScheduledDeployment.psm1` copies the engine, the application catalog and the profiles into
`%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`. Only Administrators and SYSTEM may
own or change that folder. A folder that does not meet this rule is refused, never repaired.
The PowerShell of the task is chosen when the schedule is created: the PowerShell 7 of Program
Files, else the Windows PowerShell of the system folder. PATH is not used. A run started in Windows
PowerShell continues in PowerShell 7 in the same way as a command-line deployment.

A profile is read with `Read-ProfileText` (`Core/Core.psm1`) everywhere in the engine: UTF-8 first,
then the ANSI code page of Windows when the bytes are not valid UTF-8. The two shells do not read
a file without a byte order mark in the same way, so no other reader may be added. The application
follows the same rule with `ProfileTextReader` (`GUI/WinForge.GUI/Helpers`).

## Configuration validation

`Schemas/` describes the configuration surface. `Test-AllConfigurationFiles`
(`Modules/JsonSchemaValidation.psm1`) pairs each `Config/*.json` with its schema by
convention and validates it. This matters because the runtime loaders read configuration
field by field with fallbacks: without schema validation a misspelled key is silently
ignored and the setting simply never applies. The check runs through
`Invoke-JsonSchemaValidation` and as a section of `Tools/Validate-Framework.ps1`.
A required schema that is missing is a failure. A configuration file for which no schema is
required is skipped when it has none.

## Reproducible dependency

`Config/build-dependencies.json` pins the ThemeForge commit for CI and `Tools/Resolve-ThemeForge.ps1`.
Run the resolver before building locally. Explicit MSBuild source overrides are intended for development and change the dependency baseline.

## Validation

These commands need the source repository: the release package does not contain the `GUI/`
sources, `Tests/` or most of `Tools/`.

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI/WinForge.slnx -c Release
dotnet test GUI/WinForge.GUI.Tests/WinForge.GUI.Tests.csproj -c Release --no-build
dotnet test GUI/WinForge.GUI.UITests/WinForge.GUI.UITests.csproj -c Release --no-build
```

Additional PowerShell and catalogue validation tools are documented in [`Tools/README.md`](https://github.com/VBlackJack/WinForge/blob/main/Tools/README.md) and [`Tests/README.md`](https://github.com/VBlackJack/WinForge/blob/main/Tests/README.md).
