# GUI VM Visual Checklist

[Français](GUI_VM_VISUAL_CHECKLIST.fr.md)

## Scope

Manual visual/accessibility validation for the WinForge GUI. Run it again for each release
that changes a page, and record the result in the [release validation](RELEASE_VALIDATION.md).

Last complete run: the [2026-09-08 acceptance](Validation/20260908/README.md) passed the 40
combinations below on the candidates of v2026090801. It does not cover the pages changed since:
Prerequisites, Dashboard, Applications, Monitoring, Settings and Logs. Recorded NVDA speech
workflows are qualified separately, without certifying every control or assistive technology.

This checklist covers:

- theme persistence and consistency
- light/dark/high-contrast readability
- reduced-motion behavior
- responsiveness at lower resolutions and high DPI scaling
- App Catalog and Applications workflow safety states

## Test Matrix
Run the checklist on these combinations:

1. Resolution `1366x768` at `100%` scaling
2. Resolution `1366x768` at `125%` scaling
3. Resolution `1366x768` at `150%` scaling
4. Resolution `1920x1080` at `100%` scaling
5. Resolution `1920x1080` at `125%` scaling

For each combo, validate:
- Theme `Folio` (light)
- Theme `Drakul` (dark)
- High contrast `On/Off` (from Settings)
- Reduced motion `On/Off` (from Settings)

## Startup Checks
1. Launch app.
2. Confirm startup theme matches saved setting.
3. Navigate to `Settings`, confirm theme does not auto-switch unexpectedly.
4. Close/reopen app, confirm same theme remains.

Expected:
- No spontaneous switch when opening `Settings`.
- Theme, high contrast, and reduced motion persist after restart.

## Navigation + Layout Checks
Validate each page:
- `Dashboard`
- `Prerequisites`
- `Applications`
- `Monitoring`
- `Settings`
- `Logs`
- `App Catalog`

For each page:
1. Resize window to minimum width.
2. Resize back to normal.
3. Verify no clipped titles/buttons/icons.
4. Verify no overlapping controls.
5. Verify actionable controls remain reachable.

Expected:
- No truncated critical actions.
- No control overlap.
- Any horizontal scroll only where intentionally enabled; Applications and App Catalog filters and actions wrap at narrow widths.

## Page-Specific Checks

### Window
1. Minimize WinForge and start it again: the first window comes back and no second one opens.
2. Close WinForge during an installation: a question is asked.
3. Close WinForge, damage `%LocalAppData%\WinForge\settings.json`, start WinForge, and confirm the notice that names the kept file.

### Dashboard
1. When the check of the tools fails, confirm that the page says so and offers to check again.

### Prerequisites
1. Confirm that each runtime shows its state and its end of support date, and that an ended support has the error color.
2. Confirm that only the missing runtimes needed by default are ticked.
3. Make one runtime fail: the page names it and points to the log.
4. With Chocolatey and PowerShell 7 present, confirm that `Install tools` is disabled.
5. If WinForge refuses the installed Chocolatey, confirm that the reason is readable.

### Applications
1. Open filter bar at narrow width.
2. Confirm filters wrap and vertical scrolling keeps their actions reachable.
3. Confirm scan/update actions remain accessible.
4. Start an install batch and check progress row controls (pause/resume/cancel).
5. Make one application fail: the row shows the reason, complete in its tooltip, the `Failed` filter lists it, the summary names it with its reason, and `Retry failed` runs it again alone.
6. When an installation asks for a restart, confirm that the notice stays until the summary is closed.
7. Start a selected update batch (`Update Selected`) and confirm Pause/Resume are hidden while Update runs.
8. Without network, confirm that the failed update check is readable.
9. Export and import a selection with the `Selection file` menu.
10. Open `Preview plan` and confirm that it shows progress. Open `Execution history` with no history and confirm that it says so.
11. Hide and show columns with the columns menu, restart, and confirm the choice is kept. All columns are visible by default.
12. Select a profile, change app checkboxes, and confirm `Update profile` remains visible and aligned in the profile card. Repeat at the minimum window width.

Expected:
- Filter area remains usable at small width.
- Touch-size icon buttons are still properly aligned.
- Pause/Resume are visible only for pause-aware batches.
- Profile update and save actions remain distinct and readable.

### App Catalog
1. At the minimum window width, select an application: `Edit`, `Duplicate` and `Delete` are visible, and the list does not move.
2. Double-click a row and confirm that the editor opens on that application.

### Logs
1. Check filter row at narrow width.
2. Confirm that every filter stays visible without a horizontal scroll bar.
3. Verify filter-clear/delete icons remain clickable and visible.
4. Confirm that dates follow the regional format of Windows.

Expected:
- No clipped filter controls at `1366x768` + `150%`.

### Settings
1. Change the theme from the theme picker.
2. Toggle `Reduced motion`.
3. Toggle `High contrast`.
4. Restart app and confirm all 3 settings persisted.
5. Enter an invalid time, then a past date, for a scheduled deployment: each is explained.
6. With an old, unprotected schedule, confirm that the list asks to delete and recreate it.
7. At the minimum window size, create a one-time schedule in the past: the reason is at the bottom of the page with a red icon, and NVDA says it. Click again: NVDA says it again. Change tab: it goes. Then change the theme: the message has a green icon and stays until you change tab or page. Repeat in high contrast.

Expected:
- Toggles take effect immediately.
- No mismatch between toggle state and visual result.
- Theme selection persists across restart.

### Monitoring
1. Open log viewer dialog.
2. Verify dialog fits at narrow widths and buttons remain visible.

Expected:
- Dialog remains usable at minimum window size.

## Accessibility Checks
1. Navigate core actions with keyboard (`Tab`, `Shift+Tab`, `Enter`, `Space`).
2. Confirm focus indicator is visible on interactive controls.
3. Validate screen-reader labels for controls in:
   - Detection editor
   - Direct download source editor
   - Store source editor
4. In light theme, inspect source badges and status chips for text readability.
5. Right after the start, before any click, press `F1` and `Ctrl+1` to `Ctrl+7`.

Expected:
- Focus ring always visible.
- No unlabeled interactive control in the edited screens.
- Badge text remains readable in light theme.

## Regression Checklist
1. Open app directly to last visited page.
2. Edit an App Catalog entry, then use Undo and Redo on the App Catalog page. The header shows its two buttons only while there is something to undo.
3. Open the Logs and Applications pages and confirm no functional regression in filtering.
4. Apply a profile, manually change the selection, then switch profiles and confirm Replace/Merge/Cancel appears.
5. Apply a profile, change the selected applications, click `Update profile`, cancel once and confirm nothing changed, then confirm the question, reselect the same profile, and confirm the saved selection is restored.
6. Save an unchanged App Catalog entry and confirm no visible metadata reset.

## WinSight Smoke

For an opt-in desktop smoke pass with screenshots, run from the repository root:

```powershell
pwsh -NoProfile -File Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

Expected screenshots:

- `TestResults\winsight\01-dashboard.png`
- `TestResults\winsight\02-settings.png`
- `TestResults\winsight\03-app-catalog.png`

## Defect Template
Use this format for each finding:

- ID: `GUI-VM-###`
- Environment: `Resolution`, `Scaling`, `Theme`, `HighContrast`, `ReducedMotion`
- Screen: `Dashboard/Applications/...`
- Steps:
  1. ...
  2. ...
- Actual result:
- Expected result:
- Severity: `Critical/Major/Minor`
- Screenshot file:

## Exit Criteria
Validation is complete when:
1. No critical issues remain.
2. All startup/theme persistence checks pass.
3. No clipped or overlapping critical controls in target matrix.
4. Accessibility labels and focus behavior pass on edited screens.
