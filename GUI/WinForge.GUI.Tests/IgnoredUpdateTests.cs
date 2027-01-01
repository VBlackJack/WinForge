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

using System.IO;
using System.Text.Json;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>
/// An ignored update is held: every path that could bring it back into a count, a tick or
/// a grouped update is exercised here.
/// </summary>
[Collection("Messenger")]
public class IgnoredUpdateTests
{
    private const string Held = "App.Held";
    private const string Free = "App.Free";

    [Fact]
    public void Settings_ShouldKeepTheChoicesOnDiskAndDropBadEntriesOneByOne()
    {
        string directory = Directory.CreateTempSubdirectory().FullName;
        try
        {
            string path = Path.Join(directory, "settings.json");
            IgnoredUpdateStore store = new(new AppSettingsService(path));
            Assert.True(store.Ignore("App.One", "2.0"));
            Assert.True(store.Ignore("app.one", "3.0"));
            Assert.True(store.Ignore("Left.TheCatalogue", UpdateHoldPolicy.AllVersions));

            IReadOnlyDictionary<string, string> read = new IgnoredUpdateStore(new AppSettingsService(path)).Entries;
            Assert.Equal(2, read.Count);
            Assert.Equal("3.0", read["APP.ONE"]);
            Assert.Equal("*", read["Left.TheCatalogue"]);

            File.WriteAllText(path, """
                { "languageCode": "fr", "ignoredUpdates":
                  { "": "1.0", "  ": "1.0", "App.Blank": "", "App.Null": null, "App.Good": "1.0", "app.good": "9.0" } }
                """);
            AppSettingsService reread = new(path);

            KeyValuePair<string, string> only = Assert.Single(new IgnoredUpdateStore(reread).Entries);
            Assert.Equal(("App.Good", "1.0"), (only.Key, only.Value));
            Assert.Equal("fr", reread.LoadSettings().LanguageCode);

            File.WriteAllText(path, """{ "ignoredUpdates": null }""");
            Assert.Empty(new IgnoredUpdateStore(new AppSettingsService(path)).Entries);
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public void Store_ShouldReplaceTheCollectionAndReportAFailedSave()
    {
        MockAppSettingsService settings = new() { SaveShouldSucceed = false };
        Dictionary<string, string> original = settings.SettingsToReturn.IgnoredUpdates;
        IgnoredUpdateStore store = new(settings);

        Assert.False(store.Ignore(Held, "2.0"));

        Assert.Empty(original);
        Assert.NotSame(original, settings.SettingsToReturn.IgnoredUpdates);
        Assert.Single(store.Entries);
    }

    [Fact]
    public void Tracking_ShouldFollowTheApplicationAndDropAReachedVersion()
    {
        MockAppSettingsService settings = Ignoring((Held, "2.0"), (Free, "*"));
        IgnoredUpdateStore store = new(settings);
        ApplicationModel app = Updatable(Held, "1.0", "2.0");
        ApplicationModel all = Updatable(Free, "1.0", "2.0");
        store.Track(app);
        store.Track(all);
        Assert.False(InstalledState.IsUpdatable(app));

        app.AvailableVersion = "2.1";
        Assert.True(InstalledState.IsUpdatable(app));
        app.AvailableVersion = "2.0";
        Assert.False(InstalledState.IsUpdatable(app));

        app.CurrentVersion = "2.0";
        all.Status = ApplicationStatus.Uninstalled;
        all.CurrentVersion = string.Empty;

        Assert.Equal([Free], settings.SettingsToReturn.IgnoredUpdates.Keys);
        Assert.False(app.IsUpdateHeld);
        Assert.True(all.IsUpdateHeld);
    }

    [Fact]
    public void HeldRow_ShouldLookInstalledAndSayWhy()
    {
        IgnoredUpdateStore store = new(Ignoring((Held, "1.2.3")));
        ApplicationModel app = Updatable(Held, "1.0", "1.2.3");
        app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
        List<string?> raised = [];
        app.PropertyChanged += (_, e) => raised.Add(e.PropertyName);

        store.Track(app);

        Assert.True(app.ShowsHeldUpdate);
        Assert.False(app.CanIgnoreUpdate);
        Assert.Equal(ApplicationStatus.UpdateAvailable, app.Status);
        Assert.Equal(ApplicationStatus.Installed, app.DisplayStatus);
        Assert.Equal(Resources.Resources.Status_Installed, app.DisplayStatusMessage);
        Assert.Contains("1.2.3", app.HeldUpdateText, StringComparison.Ordinal);
        Assert.Contains(nameof(ApplicationModel.ShowsHeldUpdate), raised);
        Assert.Equal("1.2.3", app.AvailableVersion);
    }

    [Fact]
    public async Task BatchScan_ShouldLeaveTheHeldUpdateOutOfItsCount()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        AppScanCoordinator coordinator = ScanCoordinator(bridge, Ignoring((Held, "2.0")));
        List<ApplicationModel> apps = Catalogue();

        AppScanResult result = await coordinator.ScanAsync(apps);

        Assert.Equal(2, result.InstalledCount);
        Assert.Equal(1, result.UpdatesAvailableCount);
        Assert.Equal(ApplicationStatus.UpdateAvailable, apps[0].Status);
        Assert.False(InstalledState.IsUpdatable(apps[0]));
        Assert.True(InstalledState.IsUpdatable(apps[1]));
    }

    [Fact]
    public async Task IndividualScan_ShouldLeaveTheHeldUpdateOutOfItsCount()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync((Dictionary<string, BatchAppStatus>?)null);
        bridge.Setup(x => x.GetApplicationStatusAsync(It.IsAny<string>()))
            .ReturnsAsync(ApplicationStatus.Installed);
        MockAppSettingsService settings = Ignoring((Held, "*"));

        AppScanResult scan = await ScanCoordinator(bridge, settings).ScanAsync(Catalogue());
        List<ApplicationModel> installed = Catalogue();
        installed.ForEach(app => app.Status = ApplicationStatus.Installed);
        AppUpdateScanResult updates = await UpdateCoordinator(bridge, settings).ScanForUpdatesAsync(installed);

        Assert.Equal(1, scan.UpdatesAvailableCount);
        Assert.Equal(1, updates.UpdatesAvailableCount);
    }

    [Fact]
    public async Task Page_ScanCommands_ShouldNeverCountTheHeldUpdate()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        MockAppSettingsService settings = Ignoring((Held, "2.0"));
        IgnoredUpdateStore store = new(settings);
        AppsViewModel viewModel = await PageAsync(
            bridge, settings, store, ScanCoordinator(bridge, settings, store), UpdateCoordinator(bridge, settings, store));

        await viewModel.ScanCommand.ExecuteAsync(null);
        AssertOneHeldOneOffered(viewModel);

        await viewModel.ScanAppCommand.ExecuteAsync(Row(viewModel, Held));
        AssertOneHeldOneOffered(viewModel);

        await viewModel.ScanUpdatesCommand.ExecuteAsync(null);
        AssertOneHeldOneOffered(viewModel);
    }

    [Fact]
    public async Task ResultsFromTheDashboard_ShouldArriveHeld()
    {
        UpdateScanStateService published = new();
        AppsViewModel viewModel = await PageAsync(
            ScanningBridge(), Ignoring((Held, "2.0")), updateScanState: published);
        List<ApplicationModel> scanned = Catalogue();
        foreach (ApplicationModel app in scanned)
        {
            app.Status = ApplicationStatus.UpdateAvailable;
            app.CurrentVersion = "1.0";
            app.AvailableVersion = "2.0";
        }

        published.PublishUpdateScanCompleted(scanned, 2);

        AssertOneHeldOneOffered(viewModel);
    }

    [Fact]
    public async Task CancelledScan_ShouldRestoreTheUpdateStillHeld()
    {
        TestAppScanCoordinator scan = new() { Result = new(0, 0, 0, WasCancelled: true) };
        AppsViewModel viewModel = await PageAsync(ScanningBridge(), Ignoring((Held, "2.0")), scan: scan);
        Offer(viewModel);

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(ApplicationStatus.UpdateAvailable, Row(viewModel, Held).Status);
        AssertOneHeldOneOffered(viewModel);
    }

    [Fact]
    public async Task HeldUpdate_ShouldBeLeftOutOfFilterTicksAndGroupedUpdates()
    {
        TestAppUpdateCoordinator update = new();
        TestAppInstallationCoordinator install = new();
        AppsViewModel viewModel = await PageAsync(
            ScanningBridge(), Ignoring((Held, "2.0")), update: update, install: install);
        Offer(viewModel);

        viewModel.SelectedStatusFilter = StatusFilterOption.HasUpdates;
        Assert.Equal([Free], Shown(viewModel).Select(app => app.AppId));
        viewModel.SelectedStatusFilter = StatusFilterOption.All;

        viewModel.SelectWithUpdatesCommand.Execute(null);
        Assert.Equal([Free], Shown(viewModel).Where(app => app.IsSelected).Select(app => app.AppId));

        viewModel.SelectAllCommand.Execute(null);
        await viewModel.UpdateOutdatedInSelectionCommand.ExecuteAsync(null);
        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);
        viewModel.SelectNoneCommand.Execute(null);
        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);
        viewModel.SelectAllCommand.Execute(null);
        await viewModel.InstallSelectedCommand.ExecuteAsync(null);

        Assert.Equal(4, update.UpdateCalls.Count);
        Assert.All(update.UpdateCalls, call => Assert.Equal([Free], call.Select(app => app.AppId)));
        Assert.Empty(install.Calls);
    }

    [Fact]
    public async Task ExplicitUpdateThatFails_ShouldStayHeld()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        bridge.Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult { Success = false, Message = "no" });
        MockAppSettingsService settings = Ignoring((Held, "2.0"));
        IgnoredUpdateStore store = new(settings);
        TestAppInstallationCoordinator install = new();
        AppsViewModel viewModel = await PageAsync(
            bridge, settings, store, update: UpdateCoordinator(bridge, settings, store), install: install);
        Offer(viewModel);
        ApplicationModel app = Row(viewModel, Held);
        Assert.True(viewModel.UpdateAppCommand.CanExecute(app));

        await viewModel.UpdateAppCommand.ExecuteAsync(app);

        Assert.Equal(ApplicationStatus.Failed, app.Status);
        Assert.True(app.IsPresentAfterFailedUpdate);
        AssertOneHeldOneOffered(viewModel);
        Assert.True(viewModel.UpdateAppCommand.CanExecute(app));
        viewModel.SelectWithUpdatesCommand.Execute(null);
        Assert.False(app.IsSelected);

        // Selected by hand, the failed row is neither installed again nor updated
        viewModel.SelectNoneCommand.Execute(null);
        app.IsSelected = true;
        viewModel.UpdateSelectedCount();
        Assert.False(viewModel.InstallSelectedCommand.CanExecute(null));
        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);
        Assert.Empty(install.Calls);
        bridge.Verify(
            x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()),
            Times.Once);
    }

    [Fact]
    public async Task ExplicitUpdateThatSucceeds_ShouldNotTakeAnotherUpdateOffTheCount()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        bridge.Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult { Success = true });
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>(), It.IsAny<bool>()))
            .ReturnsAsync(UpdateCheckResult.UpToDate("2.0"));
        MockAppSettingsService settings = Ignoring((Held, "2.0"));
        IgnoredUpdateStore store = new(settings);
        AppsViewModel viewModel = await PageAsync(
            bridge, settings, store, update: UpdateCoordinator(bridge, settings, store));
        Offer(viewModel);

        await viewModel.UpdateAppCommand.ExecuteAsync(Row(viewModel, Held));

        Assert.Equal(1, viewModel.UpdatesAvailableCount);
        Assert.Equal(string.Empty, viewModel.HeldUpdatesNotice);
        Assert.Empty(store.Entries);
    }

    [Fact]
    public async Task EndOfABatch_ShouldKeepTheHeldUpdateOut()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        bridge.Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult { Success = true });
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>(), It.IsAny<bool>()))
            .ReturnsAsync(UpdateCheckResult.UpToDate("2.0"));
        MockAppSettingsService settings = Ignoring((Held, "2.0"));
        IgnoredUpdateStore store = new(settings);
        AppsViewModel viewModel = await PageAsync(
            bridge, settings, store, update: UpdateCoordinator(bridge, settings, store));
        Offer(viewModel);

        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        Assert.Equal(0, viewModel.UpdatesAvailableCount);
        Assert.False(viewModel.UpdateSelectedCommand.CanExecute(null));
        Assert.True(Row(viewModel, Held).ShowsHeldUpdate);
        Assert.NotEqual(string.Empty, viewModel.HeldUpdatesNotice);
    }

    [Fact]
    public async Task ResumedBatch_ShouldStillRunTheIgnoredUpdate()
    {
        TestAppUpdateCoordinator update = new();
        AppsViewModel viewModel = await PageAsync(ScanningBridge(), Ignoring((Held, "*")), update: update);
        BatchCheckpoint checkpoint = new(
            SchemaVersion: BatchCheckpoint.CurrentSchemaVersion,
            BatchId: Guid.NewGuid(),
            OperationKind: BatchOperationKind.Update,
            State: BatchState.InProgress,
            StartedAt: DateTimeOffset.UtcNow,
            LastCheckpointAt: DateTimeOffset.UtcNow,
            Plan: [Held],
            Completed: [],
            Options: new BatchOptions(ForceUpdate: false));

        await viewModel.ResumeBatchAsync(checkpoint);

        Assert.Equal(Held, Assert.Single(Assert.Single(update.UpdateCalls)).AppId);
    }

    [Fact]
    public async Task Commands_ShouldIgnoreAndGiveBackWithoutAnotherScan()
    {
        TestAppScanCoordinator scan = new();
        TestAppUpdateCoordinator update = new();
        MockAppSettingsService settings = new();
        AppsViewModel viewModel = await PageAsync(ScanningBridge(), settings, scan: scan, update: update);
        Offer(viewModel);
        ApplicationModel app = Row(viewModel, Held);
        Assert.Equal(2, viewModel.UpdatesAvailableCount);

        viewModel.IgnoreVersionCommand.Execute(app);
        Assert.Equal("2.0", settings.SettingsToReturn.IgnoredUpdates[Held]);
        AssertOneHeldOneOffered(viewModel);

        viewModel.StopIgnoringUpdatesCommand.Execute(app);
        Assert.Equal(2, viewModel.UpdatesAvailableCount);
        Assert.Equal(string.Empty, viewModel.HeldUpdatesNotice);
        Assert.True(InstalledState.IsUpdatable(app));
        Assert.True(viewModel.UpdateSelectedCommand.CanExecute(null));

        viewModel.IgnoreAllVersionsCommand.Execute(app);
        Assert.Equal("*", settings.SettingsToReturn.IgnoredUpdates[Held]);
        AssertOneHeldOneOffered(viewModel);
        Assert.Empty(scan.Calls);
        Assert.Empty(update.ScanCalls);
    }

    [Fact]
    public async Task Dashboard_ShouldFollowAChoiceWithoutScanningAgain()
    {
        Mock<IPowerShellBridge> bridge = ScanningBridge();
        MockAppSettingsService settings = new();
        IgnoredUpdateStore store = new(settings);
        DashboardViewModel dashboard = new(
            bridge.Object,
            new MockDeploymentHistoryService(),
            settings,
            ScanCoordinator(bridge, settings, store),
            ignoredUpdates: store);
        dashboard.CurrentState = DashboardState.Ready;
        await dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        Assert.Equal(2, dashboard.UpdateCount);

        store.Ignore(Held, "*");
        store.Ignore(Free, "*");
        Assert.Equal(0, dashboard.UpdateCount);
        Assert.Equal(DashboardState.Ready, dashboard.CurrentState);

        store.StopIgnoring(Held);
        Assert.Equal(1, dashboard.UpdateCount);
        Assert.Equal(DashboardState.HasUpdates, dashboard.CurrentState);
    }

    [Fact]
    public async Task SettingsPage_ShouldListTheChoicesAndRemoveThem()
    {
        MockAppSettingsService settings = Ignoring(("git.git", "2.0"), ("Gone.App", "*"));
        SettingsViewModel viewModel = new(settings, new MockDeploymentHistoryService(), new MockPowerShellBridge());

        await viewModel.InitializeAsync();

        Assert.Equal(["Git", "Gone.App"], viewModel.IgnoredUpdateItems.Select(item => item.Name));
        Assert.Equal(
            ["2.0", Resources.Resources.Settings_IgnoredUpdates_AllVersions],
            viewModel.IgnoredUpdateItems.Select(item => item.VersionText));
        Assert.Contains("Git", viewModel.IgnoredUpdateItems[0].StopActionName, StringComparison.Ordinal);
        Assert.False(viewModel.HasNoIgnoredUpdates);

        viewModel.StopIgnoringCommand.Execute(viewModel.IgnoredUpdateItems[0]);
        viewModel.StopIgnoringCommand.Execute(viewModel.IgnoredUpdateItems[0]);

        Assert.True(viewModel.HasNoIgnoredUpdates);
        Assert.Empty(settings.SettingsToReturn.IgnoredUpdates);
    }

    [Fact]
    public async Task ImportAndReset_ShouldKeepTheIgnoredUpdates()
    {
        string path = Path.GetTempFileName();
        try
        {
            MockAppSettingsService settings = Ignoring((Held, "2.0"));
            TestFileDialogService files = new();
            TestDialogService dialogs = new();
            SettingsViewModel viewModel = new(
                settings,
                new MockDeploymentHistoryService(),
                new MockPowerShellBridge(),
                fileDialogService: files,
                dialogService: dialogs);

            await File.WriteAllTextAsync(path, JsonSerializer.Serialize(new AppSettings()));
            files.QueueOpenResult(path);
            await viewModel.ImportSettingsCommand.ExecuteAsync(null);
            Assert.Equal("2.0", settings.LastSavedSettings!.IgnoredUpdates[Held]);

            settings.SettingsToReturn = settings.LastSavedSettings;
            dialogs.QueueConfirmResult(true);
            await viewModel.ResetToDefaultsCommand.ExecuteAsync(null);
            Assert.Equal("2.0", settings.LastSavedSettings!.IgnoredUpdates[Held]);

            // An imported list takes the place of the current one, on the page too
            AppSettings imported = new() { IgnoredUpdates = new() { [Free] = "*" } };
            await File.WriteAllTextAsync(path, JsonSerializer.Serialize(imported));
            settings.SettingsToReturn = imported;
            files.QueueOpenResult(path);
            await viewModel.ImportSettingsCommand.ExecuteAsync(null);
            Assert.Equal(Free, Assert.Single(viewModel.IgnoredUpdateItems).AppId);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData("""{ "Number": 5, "Null": null, "Nested": { "a": [ 1 ] }, "Array": [ "2.0" ], "Good.App": "2.0" }""", 1)]
    [InlineData("5", 0)]
    [InlineData("[]", 0)]
    [InlineData("[ { \"Good.App\": \"2.0\" } ]", 0)]
    [InlineData("\"2.0\"", 0)]
    public void Settings_ShouldSurviveAnyShapeOfIgnoredUpdates(string written, int kept)
    {
        string path = Path.GetTempFileName();
        try
        {
            File.WriteAllText(path, $$"""{ "ignoredUpdates": {{written}}, "languageCode": "fr" }""");
            AppSettingsService service = new(path);

            AppSettings settings = service.LoadSettings();

            Assert.Equal("fr", settings.LanguageCode);
            Assert.Equal(kept, settings.IgnoredUpdates.Count);
            Assert.True(service.SaveSettings(settings));
            Assert.Equal(kept, new AppSettingsService(path).LoadSettings().IgnoredUpdates.Count);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task SettingsPage_ShouldNameAnApplicationIgnoredAfterItWasFirstShown()
    {
        MockAppSettingsService settings = new();
        IgnoredUpdateStore store = new(settings);
        SettingsViewModel viewModel = new(
            settings, new MockDeploymentHistoryService(), new MockPowerShellBridge(), ignoredUpdates: store);
        await viewModel.InitializeAsync();
        Assert.True(viewModel.HasNoIgnoredUpdates);

        store.Ignore("git.git", "2.0");

        IgnoredUpdateItem item = Assert.Single(viewModel.IgnoredUpdateItems);
        Assert.Equal("Git", item.Name);
        Assert.Contains("Git", item.StopActionName, StringComparison.Ordinal);
    }

    [Fact]
    public async Task SettingsPage_ShownAgain_ShouldDropAnEntryWhoseVersionWasInstalled()
    {
        MockAppSettingsService settings = Ignoring((Held, "2.0"));
        IgnoredUpdateStore store = new(settings);
        SettingsViewModel viewModel = new(
            settings, new MockDeploymentHistoryService(), new MockPowerShellBridge(), ignoredUpdates: store);
        await viewModel.InitializeAsync();
        ApplicationModel app = Updatable(Held, "1.0", "2.0");
        store.Track(app);

        app.CurrentVersion = "2.0";
        await viewModel.RefreshIgnoredUpdatesAsync();

        Assert.True(viewModel.HasNoIgnoredUpdates);
    }

    [Fact]
    public void HeldUpdateMention_ShouldWrapAndRepeatItselfInATooltip()
    {
        // The name column is narrow in a small window: a cut mention loses its date.
        System.Xml.Linq.XElement mention = Assert.Single(
            AppsListHonestyTests.AppsViewXaml().Descendants(),
            element => element.Attributes().Any(attribute => attribute.Value == "HeldUpdateMention"));

        Assert.Equal("Wrap", (string?)mention.Attribute("TextWrapping"));
        Assert.Equal((string?)mention.Attribute("Text"), (string?)mention.Attribute("ToolTip"));
    }

    private static void AssertOneHeldOneOffered(AppsViewModel viewModel)
    {
        Assert.Equal(1, viewModel.UpdatesAvailableCount);
        Assert.True(Row(viewModel, Held).ShowsHeldUpdate);
        Assert.False(InstalledState.IsUpdatable(Row(viewModel, Held)));
        Assert.Equal(
            string.Format(System.Globalization.CultureInfo.CurrentCulture, Resources.Resources.Apps_HeldUpdatesCount, 1),
            viewModel.HeldUpdatesNotice);
    }

    private static MockAppSettingsService Ignoring(params (string Id, string Version)[] entries)
    {
        MockAppSettingsService settings = new();
        settings.SettingsToReturn.IgnoredUpdates = entries.ToDictionary(entry => entry.Id, entry => entry.Version);
        return settings;
    }

    private static List<ApplicationModel> Catalogue() =>
    [
        new() { AppId = Held, Name = "Held" },
        new() { AppId = Free, Name = "Free" }
    ];

    private static ApplicationModel Updatable(string appId, string current, string available) => new()
    {
        AppId = appId,
        Name = appId,
        CurrentVersion = current,
        AvailableVersion = available,
        Status = ApplicationStatus.UpdateAvailable
    };

    // Both applications installed in 1.0, with 2.0 offered
    private static Mock<IPowerShellBridge> ScanningBridge()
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
        Mock<IPowerShellBridge> bridge,
        IAppSettingsService settings,
        IgnoredUpdateStore? store = null)
    {
        Mock<IApplicationDetectionService> detection = new();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(Catalogue()
            .Select(app => new UpdateInfo { Id = app.AppId, CurrentVersion = "1.0", NewVersion = "2.0" })
            .ToList());
        return new AppScanCoordinator(bridge.Object, detection.Object, settings, ignoredUpdates: store);
    }

    private static AppUpdateCoordinator UpdateCoordinator(
        Mock<IPowerShellBridge> bridge,
        IAppSettingsService settings,
        IgnoredUpdateStore? store = null)
    {
        Mock<IApplicationDetectionService> detection = new();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(Catalogue()
            .Select(app => new UpdateInfo { Id = app.AppId, CurrentVersion = "1.0", NewVersion = "2.0" })
            .ToList());
        return new(bridge.Object, detection.Object, settings, new Mock<IBatchResumeService>().Object, ignoredUpdates: store);
    }

    private static async Task<AppsViewModel> PageAsync(
        Mock<IPowerShellBridge> bridge,
        MockAppSettingsService settings,
        IgnoredUpdateStore? store = null,
        IAppScanCoordinator? scan = null,
        IAppUpdateCoordinator? update = null,
        IAppInstallationCoordinator? install = null,
        IUpdateScanStateService? updateScanState = null)
    {
        AppsViewModel viewModel = new(
            bridge.Object,
            settings,
            new MockDeploymentStateService(),
            scan ?? new TestAppScanCoordinator(),
            install ?? new TestAppInstallationCoordinator(),
            update ?? new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            new TestDialogService(),
            updateScanStateService: updateScanState,
            ignoredUpdates: store);
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        await viewModel.InitializeAsync();
        return viewModel;
    }

    private static void Offer(AppsViewModel viewModel)
    {
        foreach (ApplicationModel app in Shown(viewModel))
        {
            app.Status = ApplicationStatus.UpdateAvailable;
            app.CurrentVersion = "1.0";
            app.AvailableVersion = "2.0";
            app.IsSelected = false;
        }

        viewModel.UpdatesAvailableCount = Shown(viewModel).Count(InstalledState.IsUpdatable);
        viewModel.UpdateSelectedCount();
    }

    private static List<ApplicationModel> Shown(AppsViewModel viewModel) =>
        viewModel.FilteredApplications.Cast<ApplicationModel>().ToList();

    private static ApplicationModel Row(AppsViewModel viewModel, string appId) =>
        Shown(viewModel).Single(app => app.AppId == appId);
}
