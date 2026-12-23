# WinForge GUI UIA Tests

[Français](README.fr.md)

These tests launch the real WPF application, drive it through UI Automation, and write PNG screenshots.

They are skipped by default because they require an interactive Windows desktop session.
The harness starts `WinForge.GUI.dll` through `dotnet` so the UI smoke tests can run without triggering the product executable's `requireAdministrator` UAC manifest.

Run manually from the repository root:

```powershell
$env:WINFORGE_RUN_UIA = '1'
$env:WINFORGE_UIA_ARTIFACTS = '<repo-root>\TestResults\ui-screenshots'
dotnet test GUI\WinForge.GUI.UITests\WinForge.GUI.UITests.csproj --configuration Release
```

Screenshots are written to `WINFORGE_UIA_ARTIFACTS` when set, otherwise to a timestamped folder under `%TEMP%\WinForge\UIA`.

## Package mode

Set `WINFORGE_UIA_PACKAGE_EXE` to the `GUI\WinForge.GUI.exe` of an extracted release package: the tests start that executable instead of the build output. It requires administrator rights, so run the tests from an elevated shell.

Package mode **overwrites the settings and the profiles of the current user**. It only writes on a GitHub-hosted runner, or when `WINFORGE_UIA_DISPOSABLE_COMPUTER` holds the name of the machine. Use a disposable machine.

It adds the screenshots of every page in English and French at two widths, and two upgrade tests. The first writes the data of version 2026090801 as that version writes it, then starts the package on it. The second runs the previous release itself: set `WINFORGE_UIA_PREVIOUS_EXE` to the `GUI\WinForge.GUI.exe` of its extracted package. It sets the existing user data aside, the folder of the former name `Win11Forge` included, lets the previous release write settings and a custom profile through its own screens, starts the package on them, then puts the data back. Without that variable it is skipped, except on a GitHub-hosted runner, where it fails. The keyboard shortcut test runs in both modes; outside package mode it requires that the welcome dialog was closed once.

The workflow `release-acceptance.yml` runs this mode against the package of a chosen CI run.

## Winsight smoke

WinSight is the preferred opt-in smoke harness for exploratory desktop checks.
It runs as a sibling repository and is not required for normal CI.

From the WinForge repository root:

```powershell
.\Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

The script builds the WinSight MCP server and WinForge GUI, launches `WinForge.GUI.dll` through `dotnet`, drives the app via MCP tools (`list_windows`, `inspect_ui_tree`, `click_element`, `capture_screenshot`), and writes screenshots to `TestResults\winsight`.

You can also set `WINSIGHT_ROOT` and omit the parameter:

```powershell
$env:WINSIGHT_ROOT = '<path-to-winsight>'
.\Tools\Invoke-WinsightSmoke.ps1
```

Use this in addition to the xUnit UIA tests when a change needs richer desktop inspection or screenshot capture.
