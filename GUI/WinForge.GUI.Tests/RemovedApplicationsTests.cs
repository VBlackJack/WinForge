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

using System.Collections.ObjectModel;
using System.IO;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// An application the catalogue no longer holds is named wherever it was asked for.
/// </summary>
[Collection("WpfApplication")]
public sealed class RemovedApplicationsTests : IDisposable
{
    private const string Removed = """
        { "applications": {
          "Hyper": { "name": "Hyper terminal", "reason": "discontinued", "replacement": "Terminal" },
          "Burner": { "name": "Burner", "reason": "installer_offers" },
          "Framework": { "name": "Framework", "reason": "not_needed", "replacement": "Nowhere" } } }
        """;

    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly Mock<IPowerShellBridge> _bridge = new Mock<IPowerShellBridge>();
    private readonly Mock<ILoggingService> _logger = new Mock<ILoggingService>();
    private readonly Mock<IToastService> _toast = new Mock<IToastService>();
    private readonly TestAppUpdateCoordinator _updates = new TestAppUpdateCoordinator();
    private readonly TestAppUninstallCoordinator _uninstalls = new TestAppUninstallCoordinator();
    private readonly List<ApplicationModel> _catalogue =
    [
        new ApplicationModel { AppId = "Git", Name = "Git", Status = ApplicationStatus.Installed, IsSelected = false },
        new ApplicationModel { AppId = "Terminal", Name = "Windows Terminal", IsSelected = false }
    ];

    public RemovedApplicationsTests()
    {
        _bridge.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        _bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(() => [.. _catalogue]);
        _bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
    }

    public void Dispose() => _workspace.Dispose();

    [Fact]
    public async Task Sentences_SayTheReasonAndOnlyAReplacementOfTheCatalogue()
    {
        WriteList(Removed);

        string? text = await Describe("Git", "Hyper", "Burner", "Framework", "Other");

        Assert.Equal(
            string.Join(
                Environment.NewLine,
                string.Format(
                    Loc.RemovedApp_Replacement,
                    string.Format(Loc.RemovedApp_SentenceWithReason, "Hyper terminal", Loc.RemovedApp_Reason_Discontinued),
                    "Windows Terminal"),
                string.Format(Loc.RemovedApp_SentenceWithReason, "Burner", Loc.RemovedApp_Reason_InstallerOffers),
                string.Format(Loc.RemovedApp_SentenceWithReason, "Framework", Loc.RemovedApp_Reason_NotNeeded),
                Unknown("Other")),
            text);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("not json")]
    [InlineData("[]")]
    [InlineData("{}")]
    [InlineData("""{ "applications": [] }""")]
    public async Task AnAbsentOrUnreadableList_GivesTheGenericSentenceAndLogs(string? content)
    {
        if (content is not null)
        {
            WriteList(content);
        }

        Assert.Equal(Unknown("Hyper"), await Describe("Hyper"));
        _logger.Verify(x => x.LogWarning(It.IsAny<string>(), It.IsAny<string>()), Times.Once);
    }

    [Fact]
    public async Task ACatalogueThatHoldsEveryId_DoesNotReadTheList()
    {
        Assert.Null(await Describe("git", "Terminal"));
        _logger.Verify(x => x.LogWarning(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
    }

    [Fact]
    public async Task ALongList_IsCut()
    {
        string[] ids = Enumerable.Range(0, RemovedApplications.MaxNamed + 3).Select(i => $"Gone{i}").ToArray();

        string? text = await Describe(ids);

        Assert.Equal(
            string.Format(
                Loc.RemovedApp_More,
                string.Join(Environment.NewLine, ids.Take(RemovedApplications.MaxNamed).Select(Unknown)),
                3),
            text);
    }

    [Fact]
    public async Task ApplyingAProfile_NamesWhatIsMissingAndSelectsTheRest()
    {
        WriteList(Removed);
        AppsViewModel page = await Page(profile: """{ "Applications": ["Git", "Hyper"] }""");

        page.SelectedProfile = "Old";
        await page.ProfileApplicationTask;

        Assert.True(_catalogue.Single(app => app.AppId == "Git").IsSelected);
        Assert.StartsWith(string.Format(Loc.RemovedApp_Notice_Profile, "Old"), page.CatalogueNotice);
        Assert.Contains("Hyper terminal", page.CatalogueNotice);
        _toast.Verify(x => x.ShowWarning(page.CatalogueNotice), Times.Once);

        page.ClearProfileCommand.Execute(null);
        Assert.Empty(page.CatalogueNotice);
    }

    [Fact]
    public async Task ACatalogueTheUserStillHoldsTheIdIn_WorksAsBefore()
    {
        WriteList(Removed);
        _catalogue.Add(new ApplicationModel { AppId = "Hyper", Name = "My Hyper", IsSelected = false });
        AppsViewModel page = await Page(profile: """{ "Applications": ["Git", "Hyper"] }""");

        page.SelectedProfile = "Old";
        await page.ProfileApplicationTask;

        Assert.Equal(2, page.SelectedCount);
        Assert.Empty(page.CatalogueNotice);
    }

    [Theory]
    [InlineData(BatchOperationKind.Update)]
    [InlineData(BatchOperationKind.Uninstall)]
    public async Task AResumedBatch_SkipsAndNamesWhatIsGone(BatchOperationKind kind)
    {
        WriteList(Removed);
        AppsViewModel page = await Page();

        await page.ResumeBatchAsync(Checkpoint(kind, "Hyper", "Git"));

        IReadOnlyCollection<ApplicationModel> ran = Assert.Single(
            kind == BatchOperationKind.Update ? _updates.UpdateCalls : _uninstalls.Calls);
        Assert.Equal("Git", Assert.Single(ran).AppId);
        Assert.StartsWith(Loc.RemovedApp_Notice_Resume, page.CatalogueNotice);
        Assert.Contains("Hyper terminal", page.CatalogueNotice);
    }

    [Theory]
    [InlineData(BatchOperationKind.Update)]
    [InlineData(BatchOperationKind.Uninstall)]
    public async Task ARemovedIdAlone_LeavesNoBatch(BatchOperationKind kind)
    {
        WriteList(Removed);

        (AppsViewModel page, IReadOnlyList<BatchCheckpoint> pending) = await Settle(kind, "Hyper");

        Assert.Empty(pending);
        Assert.Empty(_updates.UpdateCalls);
        Assert.Empty(_uninstalls.Calls);
        Assert.StartsWith(Loc.RemovedApp_Notice_ResumeNothing, page.CatalogueNotice);
        Assert.DoesNotContain(Loc.RemovedApp_Notice_BatchKept, page.CatalogueNotice);
    }

    [Theory]
    [InlineData(BatchOperationKind.Update)]
    [InlineData(BatchOperationKind.Uninstall)]
    public async Task AnUnknownIdAlone_StaysInTheBatch(BatchOperationKind kind)
    {
        WriteList(Removed);

        (AppsViewModel page, IReadOnlyList<BatchCheckpoint> pending) = await Settle(kind, "Mine");

        BatchCheckpoint kept = Assert.Single(pending);
        Assert.Equal(kind, kept.OperationKind);
        Assert.Equal(["Mine"], kept.Plan);
        Assert.Empty(kept.Completed);
        Assert.Equal(
            string.Join(Environment.NewLine, Loc.RemovedApp_Notice_Resume, Unknown("Mine"), Loc.RemovedApp_Notice_BatchKept),
            page.CatalogueNotice);
    }

    [Fact]
    public async Task OfAMixedBatch_OnlyTheUnknownIdStays()
    {
        WriteList(Removed);

        (_, IReadOnlyList<BatchCheckpoint> pending) =
            await Settle(BatchOperationKind.Uninstall, "Hyper", "Mine", "Git");

        Assert.Equal("Git", Assert.Single(Assert.Single(_uninstalls.Calls)).AppId);
        Assert.Equal(["Mine"], Assert.Single(pending).Plan);
    }

    [Fact]
    public async Task WithAnUnreadableList_EveryMissingIdStays()
    {
        WriteList("not json");

        (_, IReadOnlyList<BatchCheckpoint> pending) = await Settle(BatchOperationKind.Uninstall, "Hyper", "Git");

        Assert.Equal(["Hyper"], Assert.Single(pending).Plan);
    }

    private async Task<(AppsViewModel, IReadOnlyList<BatchCheckpoint>)> Settle(
        BatchOperationKind kind, params string[] ids)
    {
        BatchResumeService service = new BatchResumeService(
            Path.Join(_workspace.RootPath, "state"), TimeSpan.FromDays(1), () => DateTimeOffset.UtcNow);
        Guid id = await service.BeginBatchAsync(kind, ids, new BatchOptions(false));
        AppsViewModel page = await Page();

        await page.ResumeAndSettleAsync(
            Assert.IsType<BatchCheckpoint>(await service.LoadCheckpointAsync(id)), service);

        return (page, await service.ListPendingAsync());
    }

    [Fact]
    public async Task AnImportedSelection_NamesWhatIsMissing()
    {
        WriteList(Removed);
        string file = Path.Join(_workspace.RootPath, "selection.json");
        File.WriteAllText(file, """["Git", "Hyper"]""");
        TestFileDialogService files = new TestFileDialogService();
        files.QueueOpenResult(file);
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueYesNoCancelResult(true);
        AppsViewModel page = await Page(files: files, dialogs: dialogs);
        _catalogue[1].IsSelected = true;

        await page.ImportSelectionCommand.ExecuteAsync(null);

        Assert.StartsWith(Loc.RemovedApp_Notice_Import, page.CatalogueNotice);
        Assert.Contains("Hyper terminal", page.CatalogueNotice);
        Assert.Contains(page.CatalogueNotice, Assert.Single(dialogs.YesNoCancelRequests).Message);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("not json")]
    public async Task TheScheduleForm_NamesWhatIsMissing_WithoutItsOwnList(string? list)
    {
        if (list is not null)
        {
            WriteList(list);
        }

        _bridge.Setup(x => x.GetResolvedProfileAsync("Old")).ReturnsAsync(new DeploymentProfileModel
        {
            Name = "Old",
            Applications = new ObservableCollection<ApplicationModel>(
                [new ApplicationModel { AppId = "Git" }, new ApplicationModel { AppId = "Hyper" }])
        });
        SettingsViewModel page = new SettingsViewModel(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            _bridge.Object,
            themeService: new MockThemeService(),
            scheduledDeploymentService: new Mock<IScheduledDeploymentService>().Object);

        page.NewScheduledProfile = "Old";
        await page.ScheduleWarningTask;

        Assert.Equal(
            Loc.RemovedApp_Notice_Schedule + Environment.NewLine + Unknown("Hyper"),
            page.ScheduleWarning);
    }

    private static string Unknown(string id) =>
        string.Format(Loc.RemovedApp_Unknown, id, Loc.Profile_App_NotInCatalog);

    private Task<string?> Describe(params string[] ids) =>
        RemovedApplications.DescribeMissingAsync(ids, _catalogue, _workspace.RepositoryRoot, _logger.Object);

    private void WriteList(string content)
    {
        string config = Path.Join(_workspace.RepositoryRoot, "Config");
        Directory.CreateDirectory(config);
        File.WriteAllText(Path.Join(config, RemovedApplications.ListFileName), content);
    }

    private static BatchCheckpoint Checkpoint(BatchOperationKind kind, params string[] ids) => new(
        BatchCheckpoint.CurrentSchemaVersion, Guid.NewGuid(), kind, BatchState.InProgress,
        DateTimeOffset.UtcNow, DateTimeOffset.UtcNow, ids, [], new BatchOptions(false));

    private async Task<AppsViewModel> Page(string? profile = null, TestFileDialogService? files = null, TestDialogService? dialogs = null)
    {
        string profiles = Path.Join(_workspace.RootPath, "profiles");
        Directory.CreateDirectory(profiles);
        if (profile is not null)
        {
            File.WriteAllText(Path.Join(profiles, "Old.json"), profile);
        }

        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.SetupGet(x => x.UserProfilesDirectory).Returns(profiles);
        paths.SetupGet(x => x.DefaultProfilesDirectory).Returns(profiles);
        AppsViewModel page = new AppsViewModel(
            _bridge.Object,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new Mock<WinForge.GUI.Services.Coordinators.IAppInstallationCoordinator>().Object,
            _updates,
            _uninstalls,
            new TestPauseGate(),
            dialogs ?? new TestDialogService(),
            files ?? new TestFileDialogService(),
            _toast.Object,
            paths.Object);
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(page);
        await page.InitializeAsync();
        return page;
    }
}
