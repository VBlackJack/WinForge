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
using System.Windows.Threading;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A catalogue change reaches the Applications page and the detection without a restart,
/// and one bad or missing entry stays alone.
/// </summary>
/// <remarks>Alone: the identities are shared by the process, and the page asks Application.Current.</remarks>
[Collection("WpfApplication")]
public sealed class CatalogChangeTests : IDisposable
{
    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly Mock<IApplicationDatabaseService> _database = new Mock<IApplicationDatabaseService>();
    private readonly Mock<IApplicationCacheService> _cache = new Mock<IApplicationCacheService>();
    private readonly Mock<IApplicationDetectionService> _detection = new Mock<IApplicationDetectionService>();
    private readonly Mock<IPowerShellBridge> _bridge = new Mock<IPowerShellBridge>();
    private List<string> _catalog = ["Keep", "Gone"];

    public void Dispose()
    {
        PackageMatcher.InvalidateIdentities();
        _workspace.Dispose();
    }

    [Fact]
    public async Task AChange_ReloadsTheList_AndKeepsTheRowsStillThere()
    {
        AppsViewModel viewModel = Page(new TestAppScanCoordinator(), new TestAppInstallationCoordinator());
        await viewModel.InitializeAsync();
        ApplicationModel kept = Shown(viewModel).Single(app => app.AppId == "Keep");
        kept.IsSelected = true;
        kept.Status = ApplicationStatus.Installed;

        _catalog = ["Keep", "New"];
        RaiseChange();

        Assert.Equal(["Keep", "New"], Shown(viewModel).Select(app => app.AppId));
        ApplicationModel row = Shown(viewModel).First();
        Assert.Same(kept, row);
        Assert.True(row.IsSelected);
        Assert.Equal(ApplicationStatus.Installed, row.Status);
        Assert.Equal("Keep 2", row.Name);
        Assert.False(Shown(viewModel).Last().IsSelected);
        Assert.Equal(1, viewModel.SelectedCount);
        _cache.Verify(x => x.ClearCache(), Times.Once);
        _detection.Verify(x => x.ClearCache(), Times.Once);
    }

    [Fact]
    public async Task AChangeDuringAScan_WaitsForItsEnd()
    {
        using IDisposable thread = StayOnThisThread();
        TaskCompletionSource<AppScanResult> running = new TaskCompletionSource<AppScanResult>();
        Mock<IAppScanCoordinator> scan = new Mock<IAppScanCoordinator>();
        scan.Setup(x => x.ScanAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<IProgress<AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Returns(running.Task);
        AppsViewModel viewModel = Page(scan.Object, new TestAppInstallationCoordinator());
        await viewModel.InitializeAsync();
        Task scanning = viewModel.ScanCommand.ExecuteAsync(null);

        ChangeAndCheckItWaits(viewModel);
        running.SetResult(new AppScanResult(2, 0, 0, WasCancelled: false));
        await scanning;

        Assert.Equal(["Keep", "New"], Shown(viewModel).Select(app => app.AppId));
        _cache.Verify(x => x.ClearCache(), Times.Once);
    }

    [Fact]
    public async Task AChangeDuringAnInstallation_WaitsForItsEnd()
    {
        using IDisposable thread = StayOnThisThread();
        TaskCompletionSource<AppInstallationResult> running = new TaskCompletionSource<AppInstallationResult>();
        Mock<IAppInstallationCoordinator> installation = new Mock<IAppInstallationCoordinator>();
        installation.Setup(x => x.InstallAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<AppInstallationOptions>(),
                It.IsAny<IProgress<AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Returns(running.Task);
        AppsViewModel viewModel = Page(new TestAppScanCoordinator(), installation.Object);
        await viewModel.InitializeAsync();
        Shown(viewModel).Last().IsSelected = true;
        viewModel.UpdateSelectedCount();
        Task installing = viewModel.InstallSelectedCommand.ExecuteAsync(null);

        ChangeAndCheckItWaits(viewModel);
        running.SetResult(new AppInstallationResult(1, 1, 0, 0, 0, WasCancelled: false));
        await installing;

        Assert.Equal(["Keep", "New"], Shown(viewModel).Select(app => app.AppId));
        _cache.Verify(x => x.ClearCache(), Times.Once);
    }

    [Fact]
    public async Task AnApplicationNoLongerInTheCatalogue_FailsAlone()
    {
        WriteCatalog("""{ "Applications": { "Keep": { "Name": "Keep" } } }""");
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.InstallApplicationAsync(
                It.IsAny<ApplicationModel>(), It.IsAny<bool>(), It.IsAny<bool>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(InstallResult.Successful("Installed", "log"));
        Mock<IAppSettingsService> settings = new Mock<IAppSettingsService>();
        settings.Setup(x => x.LoadSettings()).Returns(new AppSettings());
        AppInstallationCoordinator coordinator = new AppInstallationCoordinator(
            bridge.Object, settings.Object, new TestPauseGate(), new Mock<IBatchResumeService>().Object, Paths());
        ApplicationModel gone = new ApplicationModel { AppId = "Gone", Name = "Gone" };
        ApplicationModel keep = new ApplicationModel { AppId = "Keep", Name = "Keep" };

        AppInstallationResult result = await coordinator.InstallAsync(
            [gone, keep], new AppInstallationOptions(ForceUpdate: false));

        Assert.Equal(1, result.InstalledCount);
        Assert.Equal(1, result.FailedCount);
        Assert.Equal(Loc.InstallResult_NotInCatalog, gone.ErrorMessage);
        Assert.Equal(ApplicationStatus.Installed, keep.Status);
        bridge.Verify(x => x.InstallApplicationAsync(
            gone, It.IsAny<bool>(), It.IsAny<bool>(), It.IsAny<Action<string>?>()), Times.Never);
    }

    [Fact]
    public void Reload_ReadsTheRulesAgain_AndABadEntryStaysAlone()
    {
        WriteCatalog("""{ "Applications": {} }""");
        JsonApplicationDetectionService rules = new JsonApplicationDetectionService(Paths());
        Assert.Empty(rules.GetApplicationsWithDetection());

        WriteCatalog("""
            { "Applications": {
              "Bad": { "Name": 5, "Detection": { "Method": "File", "Path": "C:\\a.exe" } },
              "Tagged": { "Name": "Tagged", "Tags": ["office", 365], "DefaultPriority": 12.5,
                          "Detection": { "Method": "File", "Path": "C:\\b.exe" } } } }
            """);
        rules.ReloadDatabase();

        Assert.Equal(["Tagged"], rules.GetApplicationsWithDetection().Keys);
    }

    [Fact]
    public async Task AChange_ReachesTheUpdatePartOfAScan()
    {
        WriteCatalog("""{ "Applications": { "ContosoTool": { "Sources": { "Winget": "Contoso.Old" } } } }""");
        CatalogRefresher refresher = Refresher(new JsonApplicationDetectionService(Paths()));
        refresher.Invalidate();
        ApplicationModel app = new ApplicationModel { AppId = "ContosoTool", Name = "Contoso Tool" };
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                ["ContosoTool"] = new(ApplicationStatus.Installed, "1.0")
            });
        _detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(
            [new UpdateInfo { Id = "Contoso.Tool", CurrentVersion = "1.0", NewVersion = "2.0" }]);
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .ReturnsAsync(UpdateCheckResult.UpToDate("1.0"));
        AppScanCoordinator scan = new AppScanCoordinator(bridge.Object, _detection.Object, new MockAppSettingsService
        {
            SettingsToReturn = new AppSettings { MaxParallelScans = 1 }
        });
        Assert.Equal(0, (await scan.ScanAsync([app])).UpdatesAvailableCount);

        WriteCatalog("""{ "Applications": { "ContosoTool": { "Sources": { "Winget": "Contoso.Tool" } } } }""");
        refresher.Invalidate();

        Assert.Equal(1, (await scan.ScanAsync([app])).UpdatesAvailableCount);
        Assert.Equal(ApplicationStatus.UpdateAvailable, app.Status);
    }

    [Fact]
    public async Task AChange_ReachesTheDashboard_OnceTheOldCatalogueIsDropped()
    {
        WriteCatalog("""{ "Applications": {} }""");
        List<string> served = _catalog;
        _bridge.Setup(x => x.GetAllApplicationsAsync())
            .ReturnsAsync(() => served.Select(id => new ApplicationModel { AppId = id }).ToList());
        _bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        _cache.Setup(x => x.ClearCache()).Callback(() => served = _catalog);
        CatalogRefresher refresher = Refresher(new JsonApplicationDetectionService(Paths()));
        DashboardViewModel dashboard = new DashboardViewModel(
            _bridge.Object, new MockDashboardHistoryService(), new MockDashboardAppSettingsService(),
            catalogRefresher: refresher);
        await dashboard.RefreshAsync();
        Assert.Equal(2, dashboard.AppCount);

        _catalog = ["Keep"];
        RaiseChange();
        Assert.Equal(2, dashboard.AppCount);

        refresher.Invalidate();

        Assert.Equal(1, dashboard.AppCount);
    }

    [Fact]
    public void AFailedReload_KeepsTheEarlierRules_AndReadsAgainLater()
    {
        WriteCatalog("""
            { "Applications": { "Old": { "Sources": { "Winget": "Contoso.Old" },
              "Detection": { "Method": "File", "Path": "C:\\a.exe" } } } }
            """);
        JsonApplicationDetectionService rules = new JsonApplicationDetectionService(Paths());
        CatalogRefresher refresher = Refresher(rules);
        refresher.Invalidate();
        Assert.Equal(["Old"], PackageMatcher.Identities.Keys);
        WriteCatalog("""
            { "Applications": { "New": { "Detection": { "Method": "File", "Path": "C:\\b.exe" } } } }
            """);

        using (new FileStream(CatalogPath(), FileMode.Open, FileAccess.Read, FileShare.None))
        {
            refresher.Invalidate();

            Assert.Equal(["Old"], rules.GetApplicationsWithDetection().Keys);
            Assert.Equal(["Old"], PackageMatcher.Identities.Keys);
        }

        Assert.Equal(["New"], rules.GetApplicationsWithDetection().Keys);
        Assert.Equal(["New"], PackageMatcher.Identities.Keys);
    }

    [Theory]
    [InlineData("12", 12)]
    [InlineData("12.0", 12)]
    [InlineData("12.5", 50)]
    [InlineData("\"12\"", 50)]
    public async Task WrongTypes_NeverHideTheCatalogue(string priority, int expected)
    {
        WriteCatalog($$"""
            { "Applications": { "Odd": { "Name": "Odd", "Tags": ["office", 365, null],
              "EnvironmentRestrictions": [1], "DefaultPriority": {{priority}} },
              "Fine": { "Name": "Fine" }, "Broken": 5 } }
            """);
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        ApplicationDatabaseService editor = new ApplicationDatabaseService(bridge.Object);
        using ApplicationCacheService cache = new ApplicationCacheService(Paths());
        ApplicationManagementServiceImpl page = new ApplicationManagementServiceImpl(
            Paths(), new Mock<IPowerShellExecutionService>().Object, cache, _detection.Object,
            new Mock<IApplicationLauncher>().Object);

        List<EditableApplicationModel> edited = (await editor.LoadApplicationsAsync()).ToList();
        List<ApplicationModel> listed = await page.GetAllApplicationsAsync();

        EditableApplicationModel odd = edited.Single(app => app.AppId == "Odd");
        Assert.Equal(["office"], odd.Tags);
        Assert.Empty(odd.EnvironmentRestrictions);
        Assert.Equal(expected, odd.DefaultPriority);
        Assert.Equal(["Fine", "Odd"], listed.Select(app => app.AppId));
        // The page keeps its own default, none, when the priority cannot be read.
        Assert.Equal(expected == 50 ? 0 : expected, listed.Last().Priority);
    }

    [Fact]
    public async Task AFailedExport_SaysWhy()
    {
        _bridge.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        _bridge.Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync("Could not find a part of the path.\r\n");
        Mock<IDialogService> dialogs = new Mock<IDialogService>();
        AppCatalogViewModel viewModel = new AppCatalogViewModel(
            new ApplicationDatabaseService(_bridge.Object), new MockUndoService(),
            new Mock<IPackageVerificationService>().Object, new TestApplicationEditorDialogService(),
            dialogs.Object, new TestFileDialogService());

        bool success = await viewModel.ExportApplicationsAsync(["Keep"], "Z:\\export.json");

        string expected = string.Format(Loc.AppCatalog_ExportError, "Could not find a part of the path.");
        Assert.False(success);
        Assert.Equal(expected, viewModel.StatusMessage);
        dialogs.Verify(x => x.ShowErrorAsync(Loc.Common_Error, expected), Times.Once);
    }

    [Fact]
    public async Task ASystemMessage_KeepsItsAccents()
    {
        RepositoryPathService paths = new RepositoryPathService();
        using PowerShellBridgeFacade bridge = new PowerShellBridgeFacade(
            paths,
            new PowerShellExecutionService(paths),
            Mock.Of<IVersionService>(),
            Mock.Of<IProfileManagementService>(),
            Mock.Of<IApplicationManagementService>(),
            Mock.Of<ISystemInfoService>(),
            Mock.Of<IPrerequisitesService>(),
            _detection.Object);

        string output = await bridge.ExecuteCommandAsync("'Acc' + [char]0x00E8 + 's refus' + [char]0x00E9");

        Assert.Equal("Acc\u00E8s refus\u00E9", output.Trim());
    }

    [Fact]
    public async Task OneValidSourceAndOneNotFound_IsNotAllVerified()
    {
        Mock<IPackageVerificationService> verification = new Mock<IPackageVerificationService>();
        verification.Setup(x => x.VerifyAllSourcesAsync(
                It.IsAny<ApplicationSourcesForVerification>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync(new ApplicationSourcesVerificationResult(
                PackageVerificationResult.Found("Vendor.Acme", PackageSource.Winget),
                PackageVerificationResult.NotFound("acme", PackageSource.Chocolatey), null, null));
        EditableApplicationModel app = new EditableApplicationModel
        {
            AppId = "Acme",
            Name = "Acme",
            Sources = new ApplicationSourcesModel { Winget = "Vendor.Acme", Chocolatey = "acme" }
        };
        AppCatalogViewModel catalog = new AppCatalogViewModel(
            new MockApplicationDatabaseService(), new MockUndoService(), verification.Object,
            new TestApplicationEditorDialogService(), new TestDialogService(), new TestFileDialogService())
        {
            SelectedApplication = app
        };
        ApplicationEditorViewModel editor = new ApplicationEditorViewModel(
            new MockApplicationDatabaseService(), verification.Object, new MockPackageSearchService())
        {
            Application = app,
            WingetEnabled = true,
            ChocolateyEnabled = true
        };

        await catalog.VerifySelectedCommand.ExecuteAsync(null);
        await editor.VerifySourcesCommand.ExecuteAsync(null);

        string expected = string.Format(Loc.Verify_SomeSourcesInvalid, 1, 2);
        Assert.Equal(expected, catalog.StatusMessage);
        Assert.Equal(expected, editor.VerificationResult);
    }

    [Fact]
    public void ADeletionThenItsUndo_GivesTheRowBack_AndTheProfileKeepsIt() => OnOneThread(async () =>
    {
            Mock<IDialogService> dialogs = new Mock<IDialogService>();
            dialogs.Setup(x => x.ShowConfirmAsync(
                    It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()))
                .ReturnsAsync(true);
            AppsViewModel viewModel = await OfficePage(dialogs, "Keep", "Gone");
            ApplicationModel gone = Shown(viewModel).Single(app => app.AppId == "Gone");
            gone.Status = ApplicationStatus.Installed;

            _catalog = ["Keep"];
            RaiseChange();
            _catalog = ["Keep", "Gone"];
            RaiseChange();

            ApplicationModel row = Shown(viewModel).Single(app => app.AppId == "Gone");
            Assert.Same(gone, row);
            Assert.True(row.IsSelected);
            Assert.Equal("Office", row.ProfileTier);
            Assert.Equal(ApplicationStatus.Installed, row.Status);
            Assert.Equal(2, viewModel.SelectedCount);

            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Null(viewModel.ErrorMessage);
            Assert.Equal(["Keep", "Gone"], SavedIds("Office"));
    });

    [Fact]
    public void AnImportedApplicationOfTheAppliedProfile_IsTicked_AndManualTicksStay() => OnOneThread(async () =>
    {
            _catalog = ["Keep", "Extra"];
            Mock<IDialogService> dialogs = new Mock<IDialogService>();
            dialogs.Setup(x => x.ShowConfirmAsync(
                    It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()))
                .ReturnsAsync(true);
            AppsViewModel viewModel = await OfficePage(dialogs, "Keep", "New");
            Shown(viewModel).Single(app => app.AppId == "Keep").IsSelected = false;
            Shown(viewModel).Single(app => app.AppId == "Extra").IsSelected = true;

            _catalog = ["Keep", "Extra", "New"];
            RaiseChange();

            ApplicationModel imported = Shown(viewModel).Single(app => app.AppId == "New");
            Assert.True(imported.IsSelected);
            Assert.Equal("Office", imported.ProfileTier);
            Assert.False(Shown(viewModel).Single(app => app.AppId == "Keep").IsSelected);
            Assert.True(Shown(viewModel).Single(app => app.AppId == "Extra").IsSelected);
            Assert.Equal(2, viewModel.SelectedCount);

            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Null(viewModel.ErrorMessage);
            Assert.Equal(["New", "Extra"], SavedIds("Office"));
    });

    [Fact]
    public void APlainDeletion_IsNotAManualSelection() => OnOneThread(async () =>
    {
            Mock<IDialogService> dialogs = new Mock<IDialogService>();
            AppsViewModel viewModel = await OfficePage(dialogs, "Keep", "Gone");

            _catalog = ["Keep"];
            RaiseChange();
            viewModel.SelectedProfile = "Other";

            dialogs.Verify(x => x.ShowYesNoCancelAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()),
                Times.Never);
            Assert.Equal(0, viewModel.SelectedCount);
    });

    [Fact]
    public void ARowComingBackUnderAnotherProfile_FollowsThatProfile() => OnOneThread(async () =>
    {
            Mock<IDialogService> dialogs = new Mock<IDialogService>();
            AppsViewModel viewModel = await OfficePage(dialogs, "Keep", "Gone");

            _catalog = ["Keep"];
            RaiseChange();
            viewModel.SelectedProfile = "Other";
            _catalog = ["Keep", "Gone"];
            RaiseChange();

            ApplicationModel row = Shown(viewModel).Single(app => app.AppId == "Gone");
            Assert.False(row.IsSelected);
            Assert.Equal(string.Empty, row.ProfileTier);
            Assert.Equal(0, viewModel.SelectedCount);
    });

    [Fact]
    public void ARowComingBackAfterSelectNone_IsNotTicked() => OnOneThread(async () =>
    {
            AppsViewModel viewModel = await OfficePage(new Mock<IDialogService>(), "Keep", "Gone");

            Shown(viewModel).Single(app => app.AppId == "Gone").Status = ApplicationStatus.Installed;

            _catalog = ["Keep"];
            RaiseChange();
            viewModel.SelectNoneCommand.Execute(null);
            _catalog = ["Keep", "Gone"];
            RaiseChange();

            ApplicationModel row = Shown(viewModel).Single(app => app.AppId == "Gone");
            Assert.False(row.IsSelected);
            Assert.Equal(ApplicationStatus.Installed, row.Status);
            Assert.Equal(0, viewModel.SelectedCount);
    });

    [Fact]
    public void ARowComingBackAfterItsProfileWasAppliedAgain_IsTicked_AndTheProfileKeepsIt() => OnOneThread(async () =>
    {
            Mock<IDialogService> dialogs = new Mock<IDialogService>();
            dialogs.Setup(x => x.ShowConfirmAsync(
                    It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()))
                .ReturnsAsync(true);
            AppsViewModel viewModel = await OfficePage(dialogs, "Keep", "Gone");
            Shown(viewModel).Single(app => app.AppId == "Gone").IsSelected = false;

            _catalog = ["Keep"];
            RaiseChange();
            viewModel.SelectedProfile = "Other";
            viewModel.SelectedProfile = "Office";
            _catalog = ["Keep", "Gone"];
            RaiseChange();

            ApplicationModel row = Shown(viewModel).Single(app => app.AppId == "Gone");
            Assert.True(row.IsSelected);
            Assert.Equal("Office", row.ProfileTier);

            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Null(viewModel.ErrorMessage);
            Assert.Equal(["Keep", "Gone"], SavedIds("Office"));
    });

    // The profiles are read from files: the awaits have to come back to the thread of the list.
    private static void OnOneThread(Func<Task> test) => WpfApplicationScope.RunOnStaThread(() =>
    {
        SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext());
        DispatcherFrame frame = new DispatcherFrame();
        Task running = test();
        running.ContinueWith(_ => frame.Continue = false, TaskScheduler.Default);
        Dispatcher.PushFrame(frame);
        Dispatcher.CurrentDispatcher.InvokeShutdown();
        running.GetAwaiter().GetResult();
    });

    /// <summary>A loaded page with the profile Office applied, and a profile Other naming none of them.</summary>
    private async Task<AppsViewModel> OfficePage(Mock<IDialogService> dialogs, params string[] officeIds)
    {
        Directory.CreateDirectory(ProfilesPath());
        WriteProfile("Office", officeIds);
        WriteProfile("Other", ["Elsewhere"]);
        Mock<IRepositoryPathService> profiles = new Mock<IRepositoryPathService>();
        profiles.SetupGet(x => x.UserProfilesDirectory).Returns(ProfilesPath());
        profiles.SetupGet(x => x.DefaultProfilesDirectory).Returns(ProfilesPath());
        AppsViewModel viewModel = Page(
            new TestAppScanCoordinator(), new TestAppInstallationCoordinator(), profiles.Object, dialogs.Object);
        _bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync(["Office", "Other"]);
        await viewModel.InitializeAsync();
        viewModel.SelectedProfile = "Office";
        return viewModel;
    }

    private string ProfilesPath() => Path.Join(_workspace.RepositoryRoot, "Profiles");

    private void WriteProfile(string name, IReadOnlyList<string> ids) => File.WriteAllText(
        Path.Join(ProfilesPath(), $"{name}.json"),
        JsonSerializer.Serialize(new { Name = name, Applications = ids }));

    private List<string> SavedIds(string name)
    {
        using JsonDocument document = JsonDocument.Parse(File.ReadAllText(Path.Join(ProfilesPath(), $"{name}.json")));
        return document.RootElement.GetProperty("Applications").EnumerateArray()
            .Select(element => element.GetString()!)
            .ToList();
    }

    private void ChangeAndCheckItWaits(AppsViewModel viewModel)
    {
        _catalog = ["Keep", "New"];
        RaiseChange();

        Assert.Equal(["Keep", "Gone"], Shown(viewModel).Select(app => app.AppId));
        _cache.Verify(x => x.ClearCache(), Times.Never);
    }

    // The list's view accepts changes from the thread that made it only, as in the application.
    private static ThreadHold StayOnThisThread() => new ThreadHold();

    private sealed class ThreadHold : IDisposable
    {
        private readonly SynchronizationContext? _previous = SynchronizationContext.Current;

        public ThreadHold() => SynchronizationContext.SetSynchronizationContext(null);

        public void Dispose() => SynchronizationContext.SetSynchronizationContext(_previous);
    }

    private void RaiseChange() =>
        _database.Raise(x => x.DatabaseChanged += null, _database.Object, DatabaseChangedEventArgs.Reloaded());

    private static List<ApplicationModel> Shown(AppsViewModel viewModel) =>
        viewModel.FilteredApplications.Cast<ApplicationModel>().ToList();

    private AppsViewModel Page(
        IAppScanCoordinator scan,
        IAppInstallationCoordinator installation,
        IRepositoryPathService? profiles = null,
        IDialogService? dialogs = null)
    {
        int loads = 0;
        _bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(() =>
        {
            loads++;
            return _catalog
                .Select(id => new ApplicationModel
                {
                    AppId = id,
                    Name = $"{id} {loads}",
                    Category = "Utility",
                    IsSelected = false
                })
                .ToList();
        });
        _bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        WriteCatalog("""{ "Applications": {} }""");
        CatalogRefresher refresher = Refresher(new JsonApplicationDetectionService(Paths()));
        AppsViewModel viewModel = new AppsViewModel(
            _bridge.Object,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            scan,
            installation,
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            dialogs ?? new TestDialogService(),
            pathService: profiles,
            catalogRefresher: refresher);
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    private CatalogRefresher Refresher(JsonApplicationDetectionService rules) =>
        new CatalogRefresher(_database.Object, _cache.Object, rules, _detection.Object, Paths());

    private void WriteCatalog(string json)
    {
        Directory.CreateDirectory(Path.Join(_workspace.RepositoryRoot, "Apps", "Database"));
        File.WriteAllText(CatalogPath(), json);
    }

    private string CatalogPath() => Path.Join(_workspace.RepositoryRoot, "Apps", "Database", "applications.json");

    private IRepositoryPathService Paths()
    {
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        paths.Setup(x => x.GetPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([_workspace.RepositoryRoot, .. parts]));
        return paths.Object;
    }
}
