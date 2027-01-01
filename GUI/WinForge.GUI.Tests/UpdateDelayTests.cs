/*
 * Copyright 2026 Julien Bombled
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text.Json;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.ReleaseAges;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A very recent version is held for the delay the user chose, and not for ever.
/// </summary>
[Collection("Messenger")]
public sealed class UpdateDelayTests : IDisposable
{
    private const string First = "App.First";
    private const string Second = "App.Second";

    private static readonly DateTimeOffset Start = new(2026, 3, 10, 12, 0, 0, TimeSpan.Zero);

    private readonly string _directory = Directory.CreateTempSubdirectory().FullName;
    private readonly FakeSource _source = new();
    private DateTimeOffset _now = Start;

    private string AgesPath => Path.Join(_directory, "update-ages.json");

    public void Dispose() => Directory.Delete(_directory, recursive: true);

    [Theory]
    [InlineData(-5, 0)]
    [InlineData(0, 0)]
    [InlineData(90, 90)]
    [InlineData(91, 90)]
    [InlineData(int.MaxValue, 90)]
    public void Delay_ShouldBeClamped(int stored, int expected) =>
        Assert.Equal(expected, UpdateHoldPolicy.ClampDelayDays(stored));

    [Theory]
    [InlineData("7", 7)]
    [InlineData("500", 90)]
    [InlineData("-1", 0)]
    [InlineData("1e300", 90)]
    [InlineData("\"7\"", 0)]
    [InlineData("null", 0)]
    [InlineData("{ \"days\": [1] }", 0)]
    public void Settings_ShouldReadAnyDelayWithoutLosingTheRest(string written, int expected)
    {
        string path = Path.Join(_directory, "settings.json");
        File.WriteAllText(path, $$"""{ "updateDelayDays": {{written}}, "languageCode": "fr" }""");

        AppSettings settings = new AppSettingsService(path).LoadSettings();

        Assert.Equal(expected, settings.UpdateDelayDays);
        Assert.Equal("fr", settings.LanguageCode);
    }

    [Fact]
    public async Task DefaultSettings_ShouldAskNothingAndHoldNothing()
    {
        Assert.Equal(0, new AppSettings().UpdateDelayDays);
        MockAppSettingsService settings = new();
        List<ApplicationModel> apps = Catalogue();

        AppScanResult result = await ScanCoordinator(settings, Holds(settings)).ScanAsync(apps);

        Assert.Equal(2, result.UpdatesAvailableCount);
        Assert.Empty(_source.Asked);
        Assert.False(File.Exists(AgesPath));
        Assert.All(apps, app => Assert.False(app.IsUpdateHeld));
    }

    // Start is 10 March at noon; a release date counts from its midnight.
    [Theory]
    [InlineData("2026-03-10", true)]
    [InlineData("2026-03-04", true)]
    [InlineData("2026-03-03", false)]
    [InlineData("2020-01-01", false)]
    [InlineData("2027-01-01", true)]
    public void Policy_ShouldTakeTheAgeFromTheReleaseDate(string released, bool held)
    {
        VersionAge age = new(DateOnly.Parse(released, CultureInfo.InvariantCulture), Start.AddYears(-1), HeldSince: null);

        Assert.Equal(held ? UpdateHoldReason.TooRecent : UpdateHoldReason.None, Evaluate(age, Start));
    }

    [Fact]
    public void Policy_ShouldOfferAtExactlyTheDelayAfterTheFirstSight()
    {
        VersionAge age = new(ReleaseDate: null, Start, HeldSince: null);

        Assert.Equal(UpdateHoldReason.TooRecent, Evaluate(age, Start.AddDays(7).AddTicks(-1)));
        Assert.Equal(UpdateHoldReason.None, Evaluate(age, Start.AddDays(7)));
    }

    [Fact]
    public void Policy_ShouldOfferOnceHeldTwiceTheDelay()
    {
        VersionAge age = new(ReleaseDate: new DateOnly(2027, 1, 1), Start, HeldSince: Start);

        Assert.Equal(UpdateHoldReason.TooRecent, Evaluate(age, Start.AddDays(14).AddTicks(-1)));
        Assert.Equal(UpdateHoldReason.None, Evaluate(age, Start.AddDays(14)));
    }

    [Fact]
    public void Policy_ShouldCountADateAheadOfTheClockAsNow()
    {
        VersionAge age = new(ReleaseDate: null, Start.AddDays(100), Start.AddDays(100));

        Assert.Equal(Start.AddDays(7).DateTime, UpdateHoldPolicy.OfferedFrom(age, 7, Start));
    }

    [Theory]
    [InlineData("*", UpdateHoldReason.IgnoredAllVersions)]
    [InlineData("2.0", UpdateHoldReason.IgnoredVersion)]
    [InlineData("1.5", UpdateHoldReason.TooRecent)]
    public void Policy_ShouldGiveTheIgnoreReasonFirst(string ignored, UpdateHoldReason expected) =>
        Assert.Equal(expected, UpdateHoldPolicy.Evaluate(
            First, "2.0", "1.0", new IgnoredUpdate(First, ignored),
            new VersionAge(ReleaseDate: null, Start, HeldSince: null), 7, Start));

    [Fact]
    public async Task ReleaseApplication_ShouldBeOfferedAfterTwiceTheDelayAcrossVersions()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);

        // A new version every five days, each younger than the delay
        foreach ((int day, string version, bool held) in new[]
        {
            (0, "2.0", true), (5, "2.1", true), (10, "2.2", true), (14, "2.3", false), (15, "2.4", false)
        })
        {
            _now = Start.AddDays(day);
            List<ApplicationModel> apps = Catalogue();
            await ScanCoordinator(settings, holds, version).ScanAsync(apps);
            Assert.Equal(held, apps[0].IsUpdateHeld);
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Hold_ShouldStartOverOnceUpdatedOrWithoutUpdate(bool updatedByHand)
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        List<ApplicationModel> apps = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(apps);

        _now = Start.AddDays(20);
        if (updatedByHand)
        {
            apps[0].CurrentVersion = "2.0";
            apps[1].CurrentVersion = "2.0";
        }
        else
        {
            await ScanCoordinator(settings, holds, "1.0").ScanAsync(Catalogue());
        }

        Assert.Equal("{}", File.ReadAllText(AgesPath));
        List<ApplicationModel> later = Catalogue();
        await ScanCoordinator(settings, holds, "2.1").ScanAsync(later);
        Assert.True(later[0].IsUpdateHeld);
    }

    [Fact]
    public async Task Clock_MovedBack_ShouldCountTheFirstSightAsNow()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        await ScanCoordinator(settings, holds).ScanAsync(Catalogue());

        _now = Start.AddDays(-30);
        await ScanCoordinator(settings, holds).ScanAsync(Catalogue());
        _now = Start.AddDays(-23);
        List<ApplicationModel> apps = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(apps);

        Assert.False(apps[0].IsUpdateHeld);
    }

    [Fact]
    public async Task Answers_ShouldBeKeptAndOnlyFailedCallsAskedAgain()
    {
        _source.Answers[First] = new ReleaseDateAnswer(Answered: true, ReleaseDate: null);
        _source.Answers[Second] = default;
        MockAppSettingsService settings = Delayed(7);

        await ScanCoordinator(settings, Holds(settings)).ScanAsync(Catalogue());
        await ScanCoordinator(settings, Holds(settings)).ScanAsync(Catalogue());
        Assert.Equal(1, _source.Asked.Count(call => call == $"{First} 2.0"));
        Assert.Equal(2, _source.Asked.Count(call => call == $"{Second} 2.0"));

        await ScanCoordinator(settings, Holds(settings), "3.0").ScanAsync(Catalogue());
        Assert.Contains($"{First} 3.0", _source.Asked);
    }

    [Fact]
    public async Task IgnoredUpdate_ShouldNotBeAskedFor()
    {
        MockAppSettingsService settings = Delayed(7);
        settings.SettingsToReturn.IgnoredUpdates = new() { [First] = "*" };
        List<ApplicationModel> apps = Catalogue();

        await ScanCoordinator(settings, Holds(settings)).ScanAsync(apps);

        Assert.Equal([$"{Second} 2.0"], _source.Asked);
        Assert.Equal(UpdateHoldReason.IgnoredAllVersions, apps[0].UpdateHold);
        Assert.Equal(UpdateHoldReason.TooRecent, apps[1].UpdateHold);
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("[1, 2]")]
    [InlineData("""{ "App.First": null, "App.Second": { "Version": "" } }""")]
    [InlineData("""{ "App.First": { "Version": "2.0", "FirstSeen": "yesterday" } }""")]
    public async Task CorruptFile_ShouldMeanThatNothingIsKnown(string content)
    {
        File.WriteAllText(AgesPath, content);
        MockAppSettingsService settings = Delayed(7);

        AppScanResult result = await ScanCoordinator(settings, Holds(settings)).ScanAsync(Catalogue());

        Assert.False(result.WasCancelled);
        Assert.Equal(0, result.UpdatesAvailableCount);
        Assert.Contains(First, File.ReadAllText(AgesPath), StringComparison.Ordinal);
        Assert.Empty(Directory.GetFiles(_directory, "*.tmp"));
    }

    [Fact]
    public async Task Calls_ShouldBeLimitedInNumberAtOnce()
    {
        _source.Delay = TimeSpan.FromMilliseconds(50);
        ReleaseAgeCheck check = Check();

        await check.RunAsync(Enumerable.Range(0, 12).Select(i => ($"App.{i}", "1.0")).ToList(), CancellationToken.None);

        Assert.Equal(12, _source.Asked.Count);
        Assert.Equal(4, _source.MostAtOnce);
    }

    [Fact]
    public async Task WholeStep_ShouldStopAtItsTimeLimitWithoutError()
    {
        _source.Delay = Timeout.InfiniteTimeSpan;
        ReleaseAgeCheck check = Check(TimeSpan.FromMilliseconds(100));
        Stopwatch elapsed = Stopwatch.StartNew();

        await check.RunAsync([(First, "2.0")], CancellationToken.None);

        Assert.True(elapsed.Elapsed < TimeSpan.FromSeconds(30), elapsed.Elapsed.ToString());
        Assert.True(check.Ages.NoteOffered(First, "2.0"));
    }

    [Fact]
    public async Task CancellingTheScan_ShouldCancelTheCalls()
    {
        _source.Delay = Timeout.InfiniteTimeSpan;
        MockAppSettingsService settings = Delayed(7);
        using CancellationTokenSource cancel = new(TimeSpan.FromMilliseconds(100));

        AppScanResult result = await ScanCoordinator(settings, Holds(settings))
            .ScanAsync(Catalogue(), cancellationToken: cancel.Token)
            .WaitAsync(TimeSpan.FromSeconds(30));

        Assert.True(result.WasCancelled);
        Assert.Equal(2, _source.Cancelled);
    }

    [Theory]
    [InlineData("Installer:\r\n  Release Date: 2026-11-12\r\n", "2026-11-12")]
    [InlineData("Programme d'installation\u00a0:\r\n  Date de version : 2026-11-12\r\n  Autre : true\r\n", "2026-11-12")]
    [InlineData("Installer:\n  Installer Type: wix\n", null)]
    [InlineData("Description:\n  Released on 2026-01-01 with fixes\n  Changes since: 2026-01-01 (beta)\n", null)]
    [InlineData("Version: 2026-01-01\n", null)]
    [InlineData("  Release Date: 2026-13-45\n", null)]
    [InlineData("Release Notes:\n  Since: 2020-01-01\nInstaller:\n  Release Date: 2026-11-12\n", "2026-11-12")]
    public void Parsing_ShouldTakeOnlyAnIndentedValueThatIsADate(string output, string? expected) =>
        Assert.Equal(
            expected,
            WingetReleaseDateSource.ParseReleaseDate(output)?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));

    [Theory]
    [InlineData(0, false, true)]
    [InlineData(PackageManagerExitCodesValues.NoPackageFound, false, true)]
    [InlineData(PackageManagerExitCodesValues.NoManifestFound, false, true)]
    [InlineData(1, false, false)]
    [InlineData(0, true, false)]
    public async Task Source_ShouldTellAnAnswerFromAFailedCall(int exitCode, bool timedOut, bool answered)
    {
        FakeRunner runner = new(new DetectionProcessResult(exitCode, "  Release Date: 2026-11-12", string.Empty, timedOut));
        WingetReleaseDateSource source = new(runner, _ => "Example.Package");

        ReleaseDateAnswer answer = await source.AskAsync(First, "2.0 beta", TimeSpan.FromSeconds(15), default);

        Assert.Equal(answered, answer.Answered);
        Assert.Equal(exitCode == 0 && !timedOut, answer.ReleaseDate is not null);
        Assert.Equal(15000, runner.TimeoutMs);
        ProcessStartInfo started = Assert.Single(runner.Started);
        Assert.Equal("winget", started.FileName);
        Assert.Equal(
            ["show", "--id", "Example.Package", "--exact", "--version", "2.0 beta",
                "--accept-source-agreements", "--disable-interactivity"],
            started.ArgumentList);
    }

    [Fact]
    public async Task Source_WithoutAWingetId_ShouldStartNothing()
    {
        FakeRunner runner = new(default!);

        ReleaseDateAnswer answer = await new WingetReleaseDateSource(runner, _ => null)
            .AskAsync(First, "2.0", TimeSpan.FromSeconds(1), default);

        Assert.True(answer.Answered);
        Assert.Null(answer.ReleaseDate);
        Assert.Empty(runner.Started);
    }

    [Fact]
    public async Task PageAndDashboard_ShouldAgreeAndCountTheTwoKindsApart()
    {
        _source.Answers[Second] = new ReleaseDateAnswer(Answered: true, new DateOnly(2020, 1, 1));
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        TestAppUpdateCoordinator update = new();
        AppsViewModel page = await PageAsync(bridge, settings, holds, ScanCoordinator(settings, holds, bridge: bridge), update);
        DashboardViewModel dashboard = new(
            bridge.Object, new MockDeploymentHistoryService(), settings,
            ScanCoordinator(settings, holds, bridge: bridge), ignoredUpdates: holds);

        await dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        await page.ScanCommand.ExecuteAsync(null);

        Assert.Equal(1, dashboard.UpdateCount);
        Assert.Equal(1, page.UpdatesAvailableCount);
        ApplicationModel held = Row(page, First);
        Assert.Equal(UpdateHoldReason.TooRecent, held.UpdateHold);
        Assert.Equal(new DateOnly(2026, 3, 17), held.OfferedFrom);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.Apps_UpdateTooRecent, "2.0", new DateOnly(2026, 3, 17)),
            held.HeldUpdateText);
        Assert.True(held.CanIgnoreUpdate);
        Assert.False(held.IsUpdateIgnored);
        Assert.Equal(Count(Loc.Apps_TooRecentUpdatesCount, 1), page.HeldUpdatesNotice);

        page.SelectedStatusFilter = StatusFilterOption.HasUpdates;
        Assert.Equal([Second], Shown(page).Select(app => app.AppId));
        page.SelectedStatusFilter = StatusFilterOption.All;
        page.SelectWithUpdatesCommand.Execute(null);
        Assert.Equal([Second], Shown(page).Where(app => app.IsSelected).Select(app => app.AppId));
        page.SelectAllCommand.Execute(null);
        await page.UpdateSelectedCommand.ExecuteAsync(null);
        Assert.Equal([Second], Assert.Single(update.UpdateCalls).Select(app => app.AppId));
        Assert.True(page.UpdateAppCommand.CanExecute(held));

        page.IgnoreVersionCommand.Execute(held);
        Assert.Equal(UpdateHoldReason.IgnoredVersion, held.UpdateHold);
        Assert.Equal(Count(Loc.Apps_HeldUpdatesCount, 1), page.HeldUpdatesNotice);
        page.IgnoreVersionCommand.Execute(Row(page, Second));
        page.StopIgnoringUpdatesCommand.Execute(held);
        Assert.Equal(
            string.Format(
                CultureInfo.CurrentCulture, Loc.Apps_HeldUpdatesBoth,
                Count(Loc.Apps_HeldUpdatesCount, 1), Count(Loc.Apps_TooRecentUpdatesCount, 1)),
            page.HeldUpdatesNotice);
        Assert.Equal(0, page.UpdatesAvailableCount);
        Assert.Equal(0, dashboard.UpdateCount);
    }

    [Fact]
    public async Task MenuUpdate_ShouldStillInstallATooRecentVersion()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        bridge.Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult { Success = true });
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>(), It.IsAny<bool>()))
            .ReturnsAsync(UpdateCheckResult.UpToDate("2.0"));
        AppsViewModel page = await PageAsync(
            bridge, settings, holds, ScanCoordinator(settings, holds, bridge: bridge),
            new AppUpdateCoordinator(bridge.Object, Mock.Of<IApplicationDetectionService>(), settings, new Mock<IBatchResumeService>().Object, ignoredUpdates: holds));
        await page.ScanCommand.ExecuteAsync(null);
        ApplicationModel app = Row(page, First);
        Assert.True(app.IsUpdateHeld);

        await page.UpdateAppCommand.ExecuteAsync(app);

        bridge.Verify(x => x.UpdateApplicationAsync(app, It.IsAny<Action<string>?>()), Times.Once);
        Assert.Equal("2.0", app.CurrentVersion);
        Assert.False(app.ShowsHeldUpdate);
    }

    [Fact]
    public async Task UpdateScan_ShouldHoldTheRecentVersionToo()
    {
        MockAppSettingsService settings = Delayed(7);
        Mock<IPowerShellBridge> bridge = Bridge();
        Mock<IApplicationDetectionService> detection = new();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(Catalogue()
            .Select(app => new UpdateInfo { Id = app.AppId, CurrentVersion = "1.0", NewVersion = "2.0" })
            .ToList());
        AppUpdateCoordinator coordinator = new(
            bridge.Object, detection.Object, settings, new Mock<IBatchResumeService>().Object,
            ignoredUpdates: Holds(settings));
        List<ApplicationModel> apps = Catalogue();
        apps.ForEach(app => app.Status = ApplicationStatus.Installed);

        AppUpdateScanResult result = await coordinator.ScanForUpdatesAsync(apps);

        Assert.Equal(0, result.UpdatesAvailableCount);
        Assert.Equal(2, _source.Asked.Count);
    }

    [Fact]
    public async Task ChangingTheSetting_ShouldFollowWithoutAnotherScan()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        TestAppScanCoordinator unused = new();
        AppsViewModel page = await PageAsync(bridge, settings, holds, unused);
        DashboardViewModel dashboard = new(
            bridge.Object, new MockDeploymentHistoryService(), settings,
            ScanCoordinator(settings, holds, bridge: bridge), ignoredUpdates: holds);
        SettingsViewModel options = new(
            settings, new MockDeploymentHistoryService(), new MockPowerShellBridge(), ignoredUpdates: holds);
        await dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        foreach (ApplicationModel app in Shown(page))
        {
            app.Status = ApplicationStatus.UpdateAvailable;
            app.CurrentVersion = "1.0";
            app.AvailableVersion = "2.0";
        }

        int asked = _source.Asked.Count;
        _now = Start.AddDays(3);
        options.UpdateDelayDays = 2;
        Assert.Equal(2, dashboard.UpdateCount);
        Assert.Equal(2, page.UpdatesAvailableCount);

        options.UpdateDelayDays = 14;
        Assert.Equal(14, settings.SettingsToReturn.UpdateDelayDays);
        Assert.Equal(0, dashboard.UpdateCount);
        Assert.Equal(0, page.UpdatesAvailableCount);

        options.UpdateDelayDays = 0;
        Assert.Equal(2, dashboard.UpdateCount);
        Assert.Equal(2, page.UpdatesAvailableCount);
        Assert.Equal(string.Empty, page.HeldUpdatesNotice);
        Assert.DoesNotContain("\"HeldSince\": \"", File.ReadAllText(AgesPath), StringComparison.Ordinal);
        Assert.Equal(asked, _source.Asked.Count);
        Assert.Empty(unused.Calls);
    }

    [Fact]
    public async Task TurningTheDelayOn_ShouldHoldWhatIsOfferedWithoutAnotherScan()
    {
        MockAppSettingsService settings = new();
        IgnoredUpdateStore holds = Holds(settings);
        List<ApplicationModel> apps = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(apps);

        SetDelay(settings, holds, 7);

        Assert.All(apps, app => Assert.Equal(UpdateHoldReason.TooRecent, app.UpdateHold));
        Assert.All(apps, app => Assert.Equal(new DateOnly(2026, 3, 17), app.OfferedFrom));
        Assert.False(File.Exists(AgesPath));
        Assert.Empty(_source.Asked);

        SetDelay(settings, holds, 0);
        Assert.All(apps, app => Assert.False(app.IsUpdateHeld));
    }

    [Fact]
    public void VersionFoundByAScanThatStoppedBeforeTheAges_ShouldBeHeld()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        ApplicationModel app = Offered(holds, "1.0", "2.0");

        Assert.Equal(UpdateHoldReason.TooRecent, app.UpdateHold);
        Assert.False(File.Exists(AgesPath));
    }

    [Fact]
    public async Task NewerVersionFoundAfterAnUpdate_ShouldBeHeld()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        List<ApplicationModel> apps = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(apps);

        _now = Start.AddDays(20);
        apps[0].CurrentVersion = "2.0";
        Assert.False(apps[0].IsUpdateHeld);
        apps[0].AvailableVersion = "2.1";

        Assert.Equal(UpdateHoldReason.TooRecent, apps[0].UpdateHold);
        Assert.Equal(new DateOnly(2026, 4, 6), apps[0].OfferedFrom);
    }

    [Fact]
    public async Task TwoListsWithDifferentVersions_ShouldAgreeAfterTheSettingChanges()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        List<ApplicationModel> older = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(older);
        SetDelay(settings, holds, 0);
        ApplicationModel newer = Offered(holds, "1.0", "2.1");

        SetDelay(settings, holds, 7);

        Assert.Equal(UpdateHoldReason.TooRecent, older[0].UpdateHold);
        Assert.Equal(UpdateHoldReason.TooRecent, newer.UpdateHold);
        // Only the entry of the recorded version is dated, and it stays that version
        using JsonDocument ages = JsonDocument.Parse(File.ReadAllText(AgesPath));
        Assert.Equal("2.0", ages.RootElement.GetProperty(First).GetProperty("Version").GetString());
    }

    [Fact]
    public void HoldingAnUnrecordedVersion_ShouldNotDateAnotherOne()
    {
        ReleaseAgeStore ages = new(AgesPath, () => _now);
        ages.NoteOffered(First, "2.0");

        ages.NoteHeld(First, "2.1");

        Assert.Null(ages.Find(First, "2.0")!.HeldSince);
    }

    [Fact]
    public async Task MatureVersionLeftAside_ShouldNotShortenTheNextDelay()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);

        foreach ((int day, string version, bool held) in new[]
        {
            (0, "2.0", true), (8, "2.0", false), (20, "2.1", true), (26, "2.1", true), (27, "2.1", false)
        })
        {
            _now = Start.AddDays(day);
            List<ApplicationModel> apps = Catalogue();
            await ScanCoordinator(settings, holds, version).ScanAsync(apps);
            Assert.Equal(held, apps[0].IsUpdateHeld);
        }
    }

    [Fact]
    public async Task DaysOfAnIgnoredUpdate_ShouldNotCountAsHold()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        List<ApplicationModel> apps = Catalogue();
        await ScanCoordinator(settings, holds).ScanAsync(apps);
        holds.Ignore(First, "2.0");

        _now = Start.AddDays(20);
        List<ApplicationModel> later = Catalogue();
        await ScanCoordinator(settings, holds, "2.1").ScanAsync(later);

        Assert.Equal(UpdateHoldReason.TooRecent, later[0].UpdateHold);
    }

    [Theory]
    [InlineData(-5)]
    [InlineData(5)]
    public async Task ExtremeOrMissingDates_ShouldBeDroppedWhenRead(int offsetHours)
    {
        File.WriteAllText(AgesPath, """
            {
              "App.First": { "Version": "2.0" },
              "App.Second": { "Version": "2.0", "FirstSeen": "9999-12-31T23:00:00+00:00" },
              "App.Third": { "Version": "2.0", "FirstSeen": "2026-03-01T00:00:00+00:00", "HeldSince": "0001-01-01T00:00:00+00:00" },
              "App.Fourth": { "Version": "2.0", "FirstSeen": "2026-03-01T00:00:00+00:00" }
            }
            """);
        _now = Start.ToOffset(TimeSpan.FromHours(offsetHours));
        MockAppSettingsService settings = Delayed(7);
        ReleaseAgeStore ages = new(AgesPath, () => _now);

        Assert.All(new[] { First, Second, "App.Third" }, id => Assert.Null(ages.Find(id, "2.0")));
        Assert.NotNull(ages.Find("App.Fourth", "2.0"));
        AppScanResult result = await ScanCoordinator(settings, Holds(settings)).ScanAsync(Catalogue());

        Assert.False(result.WasCancelled);
        Assert.Equal(0, result.UpdatesAvailableCount);
    }

    [Fact]
    public async Task AnnouncedDay_ShouldOfferTheUpdateWhenAPageIsShownAgain()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        AppsViewModel page = await PageAsync(bridge, settings, holds, ScanCoordinator(settings, holds, bridge: bridge));
        DashboardViewModel dashboard = new(
            bridge.Object, new MockDeploymentHistoryService(), settings,
            ScanCoordinator(settings, holds, bridge: bridge), ignoredUpdates: holds);
        await dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        await page.ScanCommand.ExecuteAsync(null);
        Assert.Equal(new DateOnly(2026, 3, 17), Row(page, First).OfferedFrom);

        _now = new DateTimeOffset(2026, 3, 16, 23, 59, 0, TimeSpan.Zero);
        page.RefreshHeldUpdates();
        Assert.Equal(0, page.UpdatesAvailableCount);

        _now = new DateTimeOffset(2026, 3, 17, 0, 0, 0, TimeSpan.Zero);
        page.RefreshHeldUpdates();
        Assert.Equal(2, page.UpdatesAvailableCount);
        Assert.Equal(2, dashboard.UpdateCount);
        Assert.Equal(string.Empty, page.HeldUpdatesNotice);
    }

    [Fact]
    public async Task DashboardShownAgain_ShouldOfferWhatMaturedMeanwhile()
    {
        MockAppSettingsService settings = Delayed(7);
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        DashboardViewModel dashboard = new(
            bridge.Object, new MockDeploymentHistoryService(), settings,
            ScanCoordinator(settings, holds, bridge: bridge), ignoredUpdates: holds);
        await dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        Assert.Equal(0, dashboard.UpdateCount);

        _now = new DateTimeOffset(2026, 3, 17, 0, 0, 0, TimeSpan.Zero);
        await dashboard.RefreshAsync();

        Assert.Equal(2, dashboard.UpdateCount);
    }

    // The choice changes while the removal runs: taking off the number noted before would be wrong
    [Theory]
    [InlineData(false, false, 1)]
    [InlineData(true, false, 1)]
    [InlineData(false, true, 1)]
    [InlineData(true, true, 1)]
    public async Task ChoiceChangedDuringARemoval_ShouldLeaveTheRightCount(bool ignoredBefore, bool batch, int expected)
    {
        MockAppSettingsService settings = new();
        IgnoredUpdateStore holds = Holds(settings);
        Mock<IPowerShellBridge> bridge = Bridge();
        HookedUninstallCoordinator uninstall = new();
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        AppsViewModel page = await PageAsync(
            bridge, settings, holds, ScanCoordinator(settings, holds, bridge: bridge),
            uninstall: uninstall, dialogs: dialogs);
        await page.ScanCommand.ExecuteAsync(null);
        ApplicationModel app = Row(page, First);
        if (ignoredBefore)
        {
            holds.Ignore(First, "*");
        }

        uninstall.During = () =>
        {
            if (ignoredBefore)
            {
                holds.StopIgnoring(First);
            }
            else
            {
                holds.Ignore(First, "*");
            }
        };

        if (batch)
        {
            Row(page, Second).IsSelected = false;
            app.IsSelected = true;
            await page.UninstallSelectedCommand.ExecuteAsync(null);
        }
        else
        {
            await page.UninstallAppCommand.ExecuteAsync(app);
        }

        Assert.Equal(ApplicationStatus.UpdateAvailable, Row(page, Second).Status);
        Assert.Equal(expected, page.UpdatesAvailableCount);
    }

    [Fact]
    public async Task ImportAndReset_ShouldApplyToTheDelay()
    {
        string path = Path.Join(_directory, "imported.json");
        MockAppSettingsService settings = Delayed(7);
        TestFileDialogService files = new();
        TestDialogService dialogs = new();
        SettingsViewModel options = new(
            settings, new MockDeploymentHistoryService(), new MockPowerShellBridge(),
            fileDialogService: files, dialogService: dialogs);
        Assert.Equal(7, options.UpdateDelayDays);

        await File.WriteAllTextAsync(path, """{ "UpdateDelayDays": 400 }""");
        files.QueueOpenResult(path);
        await options.ImportSettingsCommand.ExecuteAsync(null);
        Assert.Equal(90, settings.LastSavedSettings!.UpdateDelayDays);

        settings.SettingsToReturn = new AppSettings { UpdateDelayDays = 10 };
        await File.WriteAllTextAsync(path, JsonSerializer.Serialize(settings.SettingsToReturn));
        files.QueueOpenResult(path);
        await options.ImportSettingsCommand.ExecuteAsync(null);
        Assert.Contains(options.UpdateDelayOptions, choice => choice.Days == 10);

        settings.SettingsToReturn = settings.LastSavedSettings;
        dialogs.QueueConfirmResult(true);
        await options.ResetToDefaultsCommand.ExecuteAsync(null);
        Assert.Equal(0, settings.LastSavedSettings!.UpdateDelayDays);
    }

    private static UpdateHoldReason Evaluate(VersionAge age, DateTimeOffset now) =>
        UpdateHoldPolicy.Evaluate(First, "2.0", "1.0", entry: null, age, 7, now);

    private static void SetDelay(MockAppSettingsService settings, IgnoredUpdateStore holds, int days)
    {
        settings.SettingsToReturn.UpdateDelayDays = days;
        holds.Reload(settings.SettingsToReturn);
    }

    // A row as a scan leaves it before it reads the ages
    private static ApplicationModel Offered(IgnoredUpdateStore holds, string installed, string offered)
    {
        ApplicationModel app = new() { AppId = First, Name = "First" };
        holds.Track(app);
        app.CurrentVersion = installed;
        app.AvailableVersion = offered;
        app.Status = ApplicationStatus.UpdateAvailable;
        return app;
    }

    private static string Count(string format, int count) =>
        string.Format(CultureInfo.CurrentCulture, format, count);

    private static MockAppSettingsService Delayed(int days)
    {
        MockAppSettingsService settings = new();
        settings.SettingsToReturn.UpdateDelayDays = days;
        return settings;
    }

    private ReleaseAgeCheck Check(TimeSpan? total = null)
    {
        ReleaseAgeStore ages = new(AgesPath, () => _now);
        return total is TimeSpan limit
            ? new ReleaseAgeCheck(ages, _source) { TotalTimeout = limit }
            : new ReleaseAgeCheck(ages, _source);
    }

    // Each store reads the file again, as a new session does
    private IgnoredUpdateStore Holds(IAppSettingsService settings) => new(settings, releaseAges: Check());

    private static List<ApplicationModel> Catalogue() =>
    [
        new() { AppId = First, Name = "First" },
        new() { AppId = Second, Name = "Second" }
    ];

    // Both applications installed in 1.0, with 2.0 offered
    private static Mock<IPowerShellBridge> Bridge()
    {
        Mock<IPowerShellBridge> bridge = new();
        List<ApplicationModel> catalogue = Catalogue();
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(() => catalogue.ToList());
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(() => catalogue.ToDictionary(
                app => app.AppId, _ => new BatchAppStatus(ApplicationStatus.Installed, "1.0")));
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .ReturnsAsync(UpdateCheckResult.UpdateAvailable("1.0", "2.0"));
        return bridge;
    }

    private static AppScanCoordinator ScanCoordinator(
        IAppSettingsService settings,
        IgnoredUpdateStore holds,
        string offered = "2.0",
        Mock<IPowerShellBridge>? bridge = null)
    {
        Mock<IApplicationDetectionService> detection = new();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(Catalogue()
            .Select(app => new UpdateInfo { Id = app.AppId, CurrentVersion = "1.0", NewVersion = offered })
            .ToList());
        return new AppScanCoordinator((bridge ?? Bridge()).Object, detection.Object, settings, ignoredUpdates: holds);
    }

    private static async Task<AppsViewModel> PageAsync(
        Mock<IPowerShellBridge> bridge,
        MockAppSettingsService settings,
        IgnoredUpdateStore holds,
        IAppScanCoordinator scan,
        IAppUpdateCoordinator? update = null,
        IAppUninstallCoordinator? uninstall = null,
        TestDialogService? dialogs = null)
    {
        AppsViewModel viewModel = new(
            bridge.Object,
            settings,
            new MockDeploymentStateService(),
            scan,
            new TestAppInstallationCoordinator(),
            update ?? new TestAppUpdateCoordinator(),
            uninstall ?? new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            dialogs ?? new TestDialogService(),
            ignoredUpdates: holds);
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        await viewModel.InitializeAsync();
        return viewModel;
    }

    private static List<ApplicationModel> Shown(AppsViewModel viewModel) =>
        viewModel.FilteredApplications.Cast<ApplicationModel>().ToList();

    private static ApplicationModel Row(AppsViewModel viewModel, string appId) =>
        Shown(viewModel).Single(app => app.AppId == appId);

    private static class PackageManagerExitCodesValues
    {
        public const int NoPackageFound = Services.Implementations.PackageManagerExitCodes.Winget.NoPackageFound;
        public const int NoManifestFound = -1978335209;
    }

    // Removes what it is given, after letting the test act in the middle
    private sealed class HookedUninstallCoordinator : IAppUninstallCoordinator
    {
        public Action? During { get; set; }

        public Task<AppUninstallResult> UninstallAsync(
            IReadOnlyCollection<ApplicationModel> applications,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default)
        {
            During?.Invoke();
            foreach (ApplicationModel app in applications)
            {
                app.Status = ApplicationStatus.Uninstalled;
            }

            return Task.FromResult(new AppUninstallResult(applications.Count, applications.Count, 0, 0, WasCancelled: false));
        }
    }

    private sealed class FakeRunner(DetectionProcessResult result) : IDetectionProcessRunner
    {
        public List<ProcessStartInfo> Started { get; } = [];

        public int TimeoutMs { get; private set; }

        public Task<DetectionProcessResult> RunAsync(
            ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken)
        {
            Started.Add(startInfo);
            TimeoutMs = timeoutMs;
            return Task.FromResult(result);
        }
    }

    private sealed class FakeSource : IReleaseDateSource
    {
        private readonly object _sync = new();
        private int _running;

        public Dictionary<string, ReleaseDateAnswer> Answers { get; } = [];

        public List<string> Asked { get; } = [];

        public TimeSpan Delay { get; set; }

        public int MostAtOnce { get; private set; }

        public int Cancelled { get; private set; }

        public async Task<ReleaseDateAnswer> AskAsync(
            string appId, string version, TimeSpan timeout, CancellationToken cancellationToken)
        {
            lock (_sync)
            {
                Asked.Add($"{appId} {version}");
                MostAtOnce = Math.Max(MostAtOnce, ++_running);
            }

            try
            {
                await Task.Delay(Delay, cancellationToken);
                return Answers.GetValueOrDefault(appId, new ReleaseDateAnswer(Answered: true, ReleaseDate: null));
            }
            catch (OperationCanceledException)
            {
                lock (_sync)
                {
                    Cancelled++;
                }

                throw;
            }
            finally
            {
                lock (_sync)
                {
                    _running--;
                }
            }
        }
    }
}
