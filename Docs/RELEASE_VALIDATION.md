# Release validation

[Français](RELEASE_VALIDATION.fr.md)

## v2026122502: acceptance on a disposable machine

Published on 2026-12-25. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51829277984) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51826522173) on commit `ad89a8768483bf3fa85edebca9319f75befcd34f`, and that exact file was published. SHA256: `55533965209C1317CBB95DE4B5375B5D891A8B40FAA228ADB7993F1945D55A7D`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM, with PowerShell 7 and Chocolatey | 14 checks of 14 |
| Real scheduled deployment as SYSTEM, without them | 22 checks of 22 |
| Update of schedules made with the published v2026122501, then a run as SYSTEM | 35 checks of 35 |
| Application, upgrade from the published v2026122501 included | 9 tests of 9 |

SYSTEM installed LocalSend, which only WinGet provides, for all users in both cases. The screenshots of the main pages were looked at in both languages.

The schedules of v2026122401 passed the [schedule tests](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) on Windows Server and on Windows 11 ARM64. These tests were not run again for this version.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10, Windows 11 x64. The command line was tested with `-ExecutionPolicy Bypass`.

The workflow `Release acceptance` tests the package built by a CI run. It is started by hand with the run id and the artifact name, and it is not a required check. It has two jobs, engine and application. The engine job runs twice, the second time without PowerShell 7. Each run has its own disposable GitHub machine (`windows-latest`, a Windows Server image, not Windows 11). Each job extracts the archive and marks every file as downloaded from the Internet.

Each job accepts the package only if all of this is true:

- The CI run is a successful `ci.yml` run of this repository, started by a push to `main` or to a version tag. To publish, take the run of the tag, which builds its own ZIP.
- The version inside the package is the one of the artifact name, and that version is not published yet.
- The archive matches its `.sha256` file.

Each job records the run, the commit, the version and the SHA256 of the ZIP in its results.

### Engine

`Tools/Test-ReleaseAcceptance.ps1` starts the deployment script of the package from Windows PowerShell 5.1, with `-ExecutionPolicy Bypass`. The runner's own Java is first taken out of PATH: it lies in a folder that any user can change, so WinForge does not run it. The first deployment has to install Java:

- Test mode: it lists the three applications, installs nothing and changes no setting.
- Three real installations, one per source: Notepad++ (WinGet), WinMerge (Chocolatey), WinDirStat (direct download with its SHA256). The program, its uninstall entry and its source are checked without WinForge, then with the detection of the package. The direct download must have been prepared in `%ProgramFiles%\WinForge-staging`. .NET Desktop 10, Visual C++ and Java must be present.
- Second run: it starts no installation, says that the three applications and Java are already installed, and does not bring back a file removed on purpose.
- Settings: DNS servers, the listed services and the display of file extensions stay as they were, although the test profile asks to change them without `-ApplySystemConfig`.
- Also checked: exit code 1 for a missing profile, `-ValidateSources` in test mode, where every source of each of the three applications must be healthy; no download folder left; `%ProgramFiles%\WinForge-staging` exists and Users cannot change it.

Then `Tools/Test-GuestAcceptance.ps1` runs four scenarios with the modules of the package: installation of an older 7-Zip, its update, a partial rollback (a Windows feature stays), and a scheduled task run as SYSTEM from the protected copy. In that last scenario, a stand-in script replaces the deployment script and records the account and the profile it received.

- Scheduled deployment: `Tools/Test-ScheduledAcceptance.ps1` schedules 7-Zip, LocalSend (only WinGet provides it) and FluentCleaner (direct download with its SHA256) with the package, then runs the task as SYSTEM to its end, with nothing replaced. It records what the log says, what the machine shows, whether SYSTEM finds WinGet and which WinGet the engine uses. The three applications must be installed for all users, LocalSend included, with no copy that only SYSTEM has, the task result must be 0 and no setting may change. Then it removes the schedule.
- Update of a schedule: the job downloads the latest published release, with the same checks as the upgrade below, and that version makes three schedules: one daily, one weekly that is disabled, and a disabled one for the refusals. `Tools/Test-ScheduleUpdateAcceptance.ps1` then updates the first two with the package from another folder. Each must keep its days, its time and its state, nothing may start by itself during 11 minutes, and the daily one is then run as SYSTEM to its end. Tasks changed or added by hand must be refused and left as they are.

### Engine without PowerShell 7

The second run of the engine job removes 7-Zip, PowerShell 7 and Chocolatey from the machine, then runs the same scheduled deployment with `-WindowsPowerShell`. The task must start in Windows PowerShell, install Chocolatey and PowerShell 7, and continue in PowerShell 7. The same schedule then runs a second time: it must continue in PowerShell 7 without installing it again.

### Application

`GUI/WinForge.GUI.UITests` drives `WinForge.GUI.exe` of the package:

- F1 and Ctrl+1 to Ctrl+7 before any dialog was opened.
- Upgrade, on written files: the test writes settings and a custom profile as v2026090801 writes them, then starts the package. Language, theme, window size, parallel installations, hidden column and profile are kept.
- Upgrade from the previous release: the job downloads the latest published release, checks its ZIP against its `.sha256` file and the digest GitHub gives, and records tag and hash in `previous-version.json`. On empty user data, that version runs for real: first-run dialog closed, theme, language and parallel installations changed, a custom profile saved from three applications, window moved and resized. The package then starts on the same data: those choices are kept, the profile selects the same applications (those the new catalogue still holds), its file is unchanged and no dialog appears.
- Screenshots of the seven pages, in English and French, at two widths (default and 900). The test proves that each page opens; the pictures are reviewed by a person.

## Historical baseline: v2026122501

Published on 2026-12-25. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51683388820) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51680306279) on commit `0e52eda6e582fc9bd554e2119769dba57b1d1804`, and that exact file was published. SHA256: `CA95DBCF27888030A142BE82006AC8B7D22F27A519276DA7C0BBB1705F3ED5A6`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM, with PowerShell 7 and Chocolatey | 14 checks of 14 |
| Real scheduled deployment as SYSTEM, without them | 22 checks of 22 |
| Update of schedules made with the published v2026122403, then a run as SYSTEM | 35 checks of 35 |
| Application, upgrade from the published v2026122403 included | 9 tests of 9 |

SYSTEM installed LocalSend, which only WinGet provides, for all users in both cases. The screenshots of the main pages were looked at in both languages.

The schedules of v2026122401 passed the [schedule tests](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) on Windows Server and on Windows 11 ARM64. These tests were not run again for this version.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10, Windows 11 x64. The command line was tested with `-ExecutionPolicy Bypass`.

## Historical baseline: v2026122403

Published on 2026-12-24. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51598660559) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51595386042) on commit `441251d9d1c961c48e3ea862e35085816bcb2748`, and that exact file was published. SHA256: `F0AF123DB0577D3F4B50737D7492D68D4064CAE29EDFAE2DE4BA27BCCAD01293`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM, with PowerShell 7 and Chocolatey | 14 checks of 14 |
| Real scheduled deployment as SYSTEM, without them | 22 checks of 22 |
| Update of schedules made with the published v2026122402, then a run as SYSTEM | 35 checks of 35 |
| Application, upgrade from the published v2026122402 included | 9 tests of 9 |

SYSTEM installed LocalSend, which only WinGet provides, for all users in both cases. The screenshots of the main pages were looked at in both languages.

The schedules of v2026122401 passed the [schedule tests](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) on Windows Server and on Windows 11 ARM64. These tests were not run again for this version.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10, Windows 11 x64. The command line was tested with `-ExecutionPolicy Bypass`.

## Historical baseline: v2026122402

Published on 2026-12-24. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51527635258) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51524806693) on commit `418eefc3b3bea90e00c989d1501a2f9030586b0e`, and that exact file was published. SHA256: `1B904F9D8375E933C0341A5ACD6336A952A1C4AC7361EFD163AA33CEA8ADE422`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM, with PowerShell 7 and Chocolatey | 14 checks of 14 |
| Real scheduled deployment as SYSTEM, without them | 22 checks of 22 |
| Application, upgrade from the published v2026122401 included | 9 tests of 9 |

SYSTEM installed LocalSend, which only WinGet provides, for all users in both cases. The screenshots of the main pages were looked at in both languages.

The schedules of v2026122401 passed the [schedule tests](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) on Windows Server and on Windows 11 ARM64. These tests were not run again for this version.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10, Windows 11 x64. The command line was tested with `-ExecutionPolicy Bypass`.

## Historical baseline: v2026122401

Published on 2026-12-24. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51505700067) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51503317634) on commit `7e043c909d0f1f098c2864f8968f1938716c2e4f`, and that exact file was published. SHA256: `B805C513975C43AC2225BDC36EC31D21D073E65D5A7BCE652DDBF6B7088279EE`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM, with PowerShell 7 and Chocolatey | 14 checks of 14 |
| Real scheduled deployment as SYSTEM, without them | 22 checks of 22 |
| Application, upgrade from the published v2026122301 included | 9 tests of 9 |

SYSTEM installed LocalSend, which only WinGet provides, for all users in both cases. The screenshots of the main pages were looked at in both languages.

Before the build of this ZIP, with the same schedule code, the [schedule tests](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) passed on Windows Server and on Windows 11 ARM64, including a Chocolatey that never ends and that WinForge stops after 10 minutes.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10, Windows 11 x64. The command line was tested with `-ExecutionPolicy Bypass`.

## Historical baseline: v2026122301

Published on 2026-12-23. The [acceptance run](https://github.com/VBlackJack/WinForge/actions/runs/51298558760) tested the ZIP built by the [run of the tag](https://github.com/VBlackJack/WinForge/actions/runs/51296477789) on commit `1aec43917ee8414c732066feea67934f304676cc`, and that exact file was published. SHA256: `EF7BA6067F4E877B2EDD0F78A233DF497ECB2F6383D59EE8BF9FDA4E79B39F83`.

| Part | Result |
|---|---|
| Engine | 41 checks of 41 |
| Installation, update, partial rollback, task as SYSTEM | 4 scenarios of 4 |
| Real scheduled deployment as SYSTEM | 11 checks of 11 |
| Application, upgrade from the published v2026090801 included | 9 tests of 9 |

In the scheduled deployment, SYSTEM did not find WinGet: LocalSend, which only WinGet provides, was not installed, was reported as failed, and the task ended with 1. This is the documented limit, not an accepted installation. The screenshots of the seven pages were looked at in both languages.

Not covered: an installation started from the application window, the installation of runtimes from the Prerequisites page, Windows 10 and 11. The command line was tested with `-ExecutionPolicy Bypass`.

## Historical baseline: v2026090801

Readability, DPI, spoken-label and rollback-verification fixes are included in v2026090801. The [2026-09-08 acceptance](Validation/20260908/README.md) preserves candidate identities and exact results: 40 visual combinations, 10 focused light-theme checks and recorded NVDA workflows. The final-version local suite passed 790 .NET tests; the preceding PowerShell campaign passed 2,006 with six skips. CI reruns its gates against delivery revisions.

The first catalog lot is closed with 21 trials and 20 detected versions. VLC detection remains incomplete; all 195 applications and alternate sources are not certified. Virtualization application runtime is outside VM acceptance, as detailed below.

The following sections preserve the previous release evidence and dates. Their references to main and an unpublished candidate describe that historical state.

## Historical baseline: v2026090703

The Windows 11 Pro disposable VMware acceptance passed installation of 7-Zip 24.09,
upgrade to independently observed 26.02.00.0, partial rollback, and a SYSTEM scheduled
task with exit code 0 and a protected profile snapshot. A separate real deployment
worker interruption during winget.exe execution resumed with one attempt for the
completed first item and two for the interrupted second item.

The WinGet Configuration Test prototype checked DeveloperMode=false through the
Microsoft.Windows.Settings resource and returned 0. Configuration features were
explicitly enabled in the disposable guest; no Configure apply was invoked.
An example is available in Config/Examples/developer-mode-disabled.winget.

Local gates: 2005 Pester passes, 6 skips, 53.94% coverage against a 48% floor;
787 .NET tests; 5 desktop UIA tests. Final targeted regression tests cover native
PowerShell 5.1 argument quoting/timeouts, rollback ownership and interruption.
The release CI runs the full suite against the committed revision.

## Post-release verification, 2026-09-08

Release [v2026090703](https://github.com/VBlackJack/WinForge/releases/tag/v2026090703)
is published. PR #32 is merged; main and the tag resolve to
`84cbc5d1d78698a750132499afd3c1033d49940d`. Main CI 34156567128 and tag CI
34156586036 succeeded. The final CI result is 2011 Pester passes and 1 skip;
the local counts above describe the earlier local run.

The local 2026-09-08 acceptance closes the 40-case visual matrix, qualifies the
recorded NVDA speech workflows and closes a first catalog lot of 21 trials.
The corrections belong to an unpublished candidate. Coverage of all 195
applications remains partial; the boundaries below do not promise new features.

The [2026-09-08 acceptance evidence](Validation/20260908/README.md) records the
subsequent real catalog lot, spoken NVDA output, local corrections and their
validation. It distinguishes the published package from the unpublished candidate.

## Boundaries

- Catalog source evidence is package-specific. Neither the VM results below nor the
  acceptance workflow certify all 210 applications of the catalog. LDPlayer, Windsurf
  and Perplexity left the catalog.
- Rollback uninstalls only newly installed supported packages. It does not restore
  prior versions or Windows configuration. Unsupported entries remain visible.
- GUI batch receipts and CLI deployment plans are distinct formats.
- UIA validates navigation, labels, focus and the deployment report. Full spoken
  screen-reader output and every physical monitor/DPI combination are not certified.
- Interrupting a deployment worker cannot make arbitrary vendor installers
  transactional; their own repair procedures may still be required.
- A SYSTEM schedule uses the PowerShell 7 of Program Files, or Windows PowerShell when it
  was absent at the creation of the schedule. A user MSIX registration is never used.


## Virtualization applications and VM acceptance

The 2026-09-08 VMware campaign does not validate operation of a hypervisor or emulator requiring hardware virtualization inside the guest. Installing and detecting a package does not prove that its engine can start. This environment boundary alone is not a WinForge defect.

Runtime acceptance requires suitable physical hardware or a nested-virtualization configuration explicitly supported by the vendor. No nested-virtualization change or new trial of these applications was performed for v2026090801. See [Microsoft's requirements for nested Hyper-V](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Historical installation statuses remain unchanged; this exclusion does not imply success.
