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

using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Windows.Input;
using System.Xml.Linq;
using CommunityToolkit.Mvvm.Input;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Messages;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>
/// The application list shows what is known and never loses the user's work.
/// </summary>
[Collection("Messenger")]
public sealed class AppsListHonestyTests
{
    private const string Git = "Git.Git";
    private const string Firefox = "Mozilla.Firefox";

    [Fact]
    public async Task UpdatesFoundBeforeThePageLoaded_AreShownOnArrivalWithoutANewScan()
    {
        UpdateScanStateService state = new UpdateScanStateService();
        state.PublishUpdateScanCompleted([Outdated(Git)], 1);
        TestAppScanCoordinator scans = new TestAppScanCoordinator();
        MockAppSettingsService settings = SavedView(StatusFilterOption.All, "Browsers", "Chrome");
        AppsViewModel viewModel = Create(settings: settings, scans: scans, state: state, listen: true);

        // "View updates" navigates and filters before the page has loaded its list.
        WeakReferenceMessenger.Default.Send(new ApplyFilterMessage(StatusFilterOption.HasUpdates, triggerScan: true));
        await viewModel.InitializeAsync();
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);

        Assert.Empty(scans.Calls);
        Assert.Equal(1, viewModel.UpdatesAvailableCount);
        Assert.Equal(Git, Assert.Single(viewModel.FilteredApplications.Cast<ApplicationModel>()).AppId);
    }

    [Fact]
    public async Task FirstVisitWithTheUpdatesFilterSaved_IgnoresTheSavedCategory()
    {
        UpdateScanStateService state = new UpdateScanStateService();
        state.PublishUpdateScanCompleted([Outdated(Git)], 1);
        AppsViewModel viewModel = Create(
            settings: SavedView(StatusFilterOption.HasUpdates, "Browsers", string.Empty), state: state);

        await viewModel.InitializeAsync();

        Assert.Equal(StatusFilterOption.HasUpdates, viewModel.SelectedStatusFilter);
        Assert.Equal(Git, Assert.Single(viewModel.FilteredApplications.Cast<ApplicationModel>()).AppId);
    }

    [Fact]
    public async Task CancelDialog_OffersToStopOrContinue()
    {
        TestDialogService dialogs = new TestDialogService();
        AppsViewModel viewModel = Create(dialogs: dialogs);

        await viewModel.CancelBatchCommand.ExecuteAsync(null);

        (string _, string _, string? confirm, string? cancel) = Assert.Single(dialogs.ConfirmRequests);
        Assert.Equal(Resources.Resources.Dialog_StopOperation, confirm);
        Assert.Equal(Resources.Resources.Dialog_ContinueOperation, cancel);
    }

    [Fact]
    public async Task FailedInstall_ShowsItsReasonAndRetriesOnlyTheFailedOne()
    {
        FailingInstaller installer = new FailingInstaller(Firefox);
        AppsViewModel viewModel = Create(installer: installer);
        await viewModel.InitializeAsync();
        Select(viewModel, Git, Firefox);

        await viewModel.InstallSelectedCommand.ExecuteAsync(null);

        BatchFailure failure = Assert.Single(viewModel.BatchFailures);
        Assert.Equal("Firefox", failure.Name);
        Assert.Equal("disk full", failure.Reason);
        viewModel.SelectedStatusFilter = StatusFilterOption.Failed;
        Assert.Equal(Firefox, Assert.Single(viewModel.FilteredApplications.Cast<ApplicationModel>()).AppId);

        await viewModel.RetryFailedCommand.ExecuteAsync(null);

        Assert.Equal(2, installer.Calls.Count);
        Assert.Equal([Firefox], installer.Calls[1]);
    }

    [Fact]
    public void FailedFilter_IsPersistedAfterTheExistingValues()
    {
        Assert.Equal(6, (int)StatusFilterOption.Failed);
        MockAppSettingsService settings = new MockAppSettingsService();
        AppSettings stored = settings.LoadSettings();
        stored.AppsLastStatusFilter = (int)StatusFilterOption.Failed;
        settings.SaveSettings(stored);

        AppsViewModel viewModel = Create(settings: settings);

        Assert.Equal(StatusFilterOption.Failed, viewModel.SelectedStatusFilter);
    }

    [Fact]
    public async Task TryAgainWithNothingToRetry_KeepsTheListAndTheSelection()
    {
        MockPowerShellBridge bridge = new MockPowerShellBridge();
        AppsViewModel viewModel = Create(bridge);
        await viewModel.InitializeAsync();
        Select(viewModel, Git);
        viewModel.ErrorMessage = "launch failed";

        await viewModel.RetryLastOperationCommand.ExecuteAsync(null);

        Assert.Null(viewModel.ErrorMessage);
        Assert.Equal(1, bridge.GetAllApplicationsCallCount);
        Assert.Equal(1, viewModel.SelectedCount);
    }

    [Fact]
    public async Task FailedUpdateCheck_OnScanUpdates_IsSaidOnThePage()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator
        {
            ScanResult = new AppUpdateScanResult(1, 0, WasCancelled: false) { FailedCount = 1 }
        };
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;

        await viewModel.ScanUpdatesCommand.ExecuteAsync(null);

        Assert.Equal(Resources.Resources.Apps_UpdateCheckFailed, viewModel.UpdateCheckNotice);
    }

    [Theory]
    [InlineData(new[] { Firefox }, "Firefox", 0)]
    [InlineData(new[] { Git, Firefox, "7zip.7zip" }, "7-Zip, Firefox, Git", 0)]
    [InlineData(new[] { Git, Firefox, "7zip.7zip", "Google.Chrome" }, "7-Zip, Chrome, Firefox", 1)]
    public async Task FailedUpdateCheck_NamesTheUncheckedApplications(string[] ids, string names, int more)
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator
        {
            ScanResult = new AppUpdateScanResult(1, 0, WasCancelled: false)
            {
                FailedCount = ids.Length,
                UncheckedIds = ids
            }
        };
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;

        await viewModel.ScanUpdatesCommand.ExecuteAsync(null);

        Assert.Equal(
            more == 0
                ? string.Format(CultureInfo.CurrentCulture, Resources.Resources.Apps_UpdateCheckFailedFor, names)
                : string.Format(CultureInfo.CurrentCulture, Resources.Resources.Apps_UpdateCheckFailedForMore, names, more),
            viewModel.UpdateCheckNotice);
    }

    [Theory]
    [InlineData(new object[] { new string[0] })]
    [InlineData(new object[] { new[] { "Not.Listed" } })]
    public async Task FailedUpdateCheck_WithoutAKnownName_IsSaidInGeneral(string[] ids)
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator
        {
            ScanResult = new AppUpdateScanResult(1, 0, WasCancelled: false) { FailedCount = 1, UncheckedIds = ids }
        };
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;

        await viewModel.ScanUpdatesCommand.ExecuteAsync(null);

        Assert.Equal(Resources.Resources.Apps_UpdateCheckFailed, viewModel.UpdateCheckNotice);
    }

    [Theory]
    [InlineData("1.0", "")]
    [InlineData("", "")]
    public async Task UpdateCheck_WhenWingetAnswersNoVersion_FailsAndKeepsTheBadge(string installed, string available)
    {
        WingetAnswers service = new WingetAnswers(installed, available);
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .Returns<ApplicationModel>(service.CheckApplicationUpdateAsync);
        AppUpdateCoordinator coordinator = new AppUpdateCoordinator(
            bridge.Object, EmptyBatch(), new MockAppSettingsService(), Mock.Of<IBatchResumeService>());
        ApplicationModel app = Outdated(Git);

        AppUpdateScanResult result = await coordinator.ScanForUpdatesAsync([app]);

        Assert.NotNull((await service.CheckApplicationUpdateAsync(app)).ErrorMessage);
        Assert.Equal(ApplicationStatus.UpdateAvailable, app.Status);
        Assert.Equal("2.0", app.AvailableVersion);
        Assert.Equal(1, result.UpdatesAvailableCount);
        Assert.Equal(1, result.FailedCount);
    }

    [Fact]
    public async Task ScanCoordinator_ReportsABatchCheckThatFailed()
    {
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync([]);
        detection.As<IUpdateCheckStatus>().Setup(x => x.LastUpdateCheckFailed).Returns(true);
        AppScanCoordinator coordinator = new AppScanCoordinator(
            InstalledGit().Object, detection.Object, new MockAppSettingsService());

        AppScanResult result = await coordinator.ScanAsync([new ApplicationModel { AppId = Git, Name = "Git" }]);

        Assert.True(result.UpdateCheckFailed);
        Assert.True(coordinator.LastUpdateCheckFailed);
    }

    [Fact]
    public async Task ScanCoordinator_KeepsTheFirstOfTwoUpdatesWithOneId()
    {
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(
        [
            new UpdateInfo { Id = Git, Name = "Git", CurrentVersion = "1.0", NewVersion = "2.0" },
            new UpdateInfo { Id = Git, Name = "Git", CurrentVersion = "1.0", NewVersion = "3.0" }
        ]);
        AppScanCoordinator coordinator = new AppScanCoordinator(
            InstalledGit().Object, detection.Object, new MockAppSettingsService());
        ApplicationModel app = new ApplicationModel { AppId = Git, Name = "Git" };

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(1, result.UpdatesAvailableCount);
        Assert.Equal("2.0", app.AvailableVersion);
    }

    [Fact]
    public async Task FullScanWithAFailedCheck_KeepsTheKnownUpdates()
    {
        AppsViewModel viewModel = Create(scans: new InstalledButUncheckedScan());
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Git).Status);
        Assert.Equal("2.0", App(viewModel, Git).AvailableVersion);
        Assert.Equal(1, viewModel.UpdatesAvailableCount);
        Assert.Equal(Resources.Resources.Apps_UpdateCheckFailed, viewModel.UpdateCheckNotice);
    }

    [Fact]
    public async Task DashboardScanWithAFailedCheck_KeepsTheKnownUpdates()
    {
        UpdateScanStateService state = new UpdateScanStateService();
        AppsViewModel viewModel = Create(scans: new InstalledButUncheckedScan(), state: state);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        state.PublishUpdateScanCompleted([new ApplicationModel { AppId = Git, Status = ApplicationStatus.Installed }], 0);

        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Git).Status);
        Assert.Equal(1, viewModel.UpdatesAvailableCount);
        Assert.Equal(Resources.Resources.Apps_UpdateCheckFailed, viewModel.UpdateCheckNotice);
    }

    [Fact]
    public async Task ResumedBatch_CanBeCancelledAndIsRecordedAsAnUpdate()
    {
        HeldUpdater updates = new HeldUpdater();
        RecordingDeploymentState state = new RecordingDeploymentState();
        AppsViewModel viewModel = Create(updates: updates, deployment: state);
        await viewModel.InitializeAsync();

        Task resume = viewModel.ResumeBatchAsync(Checkpoint(BatchOperationKind.Update, Git));
        Assert.True(viewModel.IsInstalling);
        state.RequestCancel();
        Assert.True(updates.Token.IsCancellationRequested);
        updates.Release.SetResult();
        await resume;

        Assert.False(viewModel.IsInstalling);
        Assert.Equal(DeploymentResult.Cancelled, viewModel.LastDeploymentResult);
        Assert.Equal(1, state.CancelledCount);
        Assert.Equal([ApplicationStatus.UpdateAvailable], Assert.Single(state.StartedStatuses));
        Assert.Equal(1, state.EndDeploymentCallCount);
    }

    [Fact]
    public async Task ApplicationWithAnUpdate_IsInstalledEverywhere()
    {
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        TestAppUninstallCoordinator uninstaller = new TestAppUninstallCoordinator();
        AppsViewModel viewModel = Create(uninstaller: uninstaller, dialogs: dialogs);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        viewModel.SelectedStatusFilter = StatusFilterOption.NotInstalled;
        Assert.DoesNotContain(viewModel.FilteredApplications.Cast<ApplicationModel>(), app => app.AppId == Git);
        viewModel.SelectedStatusFilter = StatusFilterOption.Installed;
        Assert.Equal(Git, Assert.Single(viewModel.FilteredApplications.Cast<ApplicationModel>()).AppId);

        viewModel.SelectedStatusFilter = StatusFilterOption.All;
        viewModel.SelectNotInstalledCommand.Execute(null);
        Assert.False(App(viewModel, Git).IsSelected);

        Select(viewModel, Git);
        await viewModel.UninstallSelectedCommand.ExecuteAsync(null);
        Assert.Equal(Git, Assert.Single(Assert.Single(uninstaller.Calls)).AppId);
    }

    [Fact]
    public async Task UpdateProfile_KeepsObjectEntriesAndRefreshesTheChildProfiles()
    {
        string root = Path.Join(Path.GetTempPath(), "WinForge.Tests", Guid.NewGuid().ToString("N"));
        try
        {
            RepositoryPathService paths = new RepositoryPathService(root, [Path.Join(root, "UserData")]);
            Directory.CreateDirectory(paths.LegacyInstallProfilesDirectory);
            await File.WriteAllTextAsync(
                Path.Join(paths.LegacyInstallProfilesDirectory, "Work" + WinForgePathNames.JsonFileExtension),
                """{"Name":"Work","Inherits":[],"Applications":[{"AppId":"Git.Git","Priority":7}]}""");
            await File.WriteAllTextAsync(
                Path.Join(paths.LegacyInstallProfilesDirectory, "Child" + WinForgePathNames.JsonFileExtension),
                """{"Name":"Child","Inherits":["Work"],"Applications":[]}""");
            MockPowerShellBridge bridge = new MockPowerShellBridge { AvailableProfiles = ["Work", "Child"] };
            TestDialogService dialogs = new TestDialogService();
            dialogs.QueueConfirmResult(true);
            AppsViewModel viewModel = Create(bridge, dialogs: dialogs, paths: paths);
            await viewModel.InitializeAsync();
            // The child is read once before the parent changes.
            Select(viewModel);
            viewModel.SelectedProfile = "Child";
            await WaitAsync(() => App(viewModel, Git).IsSelected);
            viewModel.SelectedProfile = null;
            Select(viewModel);
            viewModel.SelectedProfile = "Work";
            await WaitAsync(() => App(viewModel, Git).IsSelected);
            Select(viewModel, Git, Firefox);

            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            using JsonDocument saved = JsonDocument.Parse(await File.ReadAllTextAsync(
                Path.Join(paths.UserProfilesDirectory, "Work" + WinForgePathNames.JsonFileExtension)));
            JsonElement[] entries = saved.RootElement.GetProperty("Applications").EnumerateArray().ToArray();
            Assert.Equal(2, entries.Length);
            Assert.Equal(7, entries.Single(entry => entry.ValueKind == JsonValueKind.Object).GetProperty("Priority").GetInt32());

            viewModel.SelectedProfile = null;
            Select(viewModel);
            viewModel.SelectedProfile = "Child";
            await WaitAsync(() => App(viewModel, Git).IsSelected);
            Assert.True(App(viewModel, Firefox).IsSelected);
        }
        finally
        {
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }

    [Theory]
    [InlineData("SelectWithUpdatesCommand")]
    [InlineData("UpdateOutdatedInSelectionCommand")]
    [InlineData("ExportSelectionCommand")]
    [InlineData("ImportSelectionCommand")]
    public async Task FinishedFeature_HasAControlBoundToACommandThatCanRun(string command)
    {
        AppsViewModel viewModel = Create();
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        Select(viewModel, Git);
        XElement control = Assert.Single(
            AppsViewXaml().Descendants(),
            element => (string?)element.Attribute("Command") == $"{{Binding {command}}}");

        ICommand bound = Assert.IsAssignableFrom<ICommand>(
            typeof(AppsViewModel).GetProperty(command)?.GetValue(viewModel));

        Assert.True(bound.CanExecute(null));
        Assert.Null(control.Attribute("IsEnabled"));
        Assert.NotNull(control.Attribute("ToolTip"));
        Assert.NotNull(control.Attribute("AutomationProperties.Name"));
    }

    [Theory]
    [InlineData("{Binding RetryFailedCommand}")]
    [InlineData("{Binding BatchFailures}")]
    [InlineData("{Binding ErrorMessage}")]
    [InlineData("{Binding UpdateCheckNotice}")]
    public void Page_ShowsFailures(string binding)
    {
        Assert.Contains(AppsViewXaml().Descendants().Attributes(), attribute => attribute.Value == binding);
    }

    [Fact]
    public async Task DuplicateApplicationId_KeepsTheFirstAndScansWithoutThrowing()
    {
        MockPowerShellBridge bridge = new MockPowerShellBridge();
        bridge.AddApplication(new ApplicationModel { AppId = "git.git", Name = "Second" });
        UpdateScanStateService state = new UpdateScanStateService();
        AppsViewModel viewModel = Create(bridge, state: state);
        await viewModel.InitializeAsync();

        state.PublishUpdateScanCompleted([Outdated(Git)], 1);
        await viewModel.ResumeBatchAsync(Checkpoint(BatchOperationKind.Uninstall, Git));

        Assert.Equal("Git", App(viewModel, Git).Name);
        Assert.DoesNotContain(viewModel.FilteredApplications.Cast<ApplicationModel>(), app => app.Name == "Second");
    }

    [Theory]
    [InlineData("1.99999999999999999999", "1.100000000000000000000", -1)]
    [InlineData("1.20260101123456", "1.2", 1)]
    [InlineData("1.007", "1.7", 0)]
    [InlineData("1.0", "1", 0)]
    public void CompareVersions_HandlesComponentsOfAnyLength(string first, string second, int expected)
    {
        Assert.Equal(expected, VersionServiceImpl.CompareVersions(first, second));
    }

    [Fact]
    public async Task UninstallBatch_WritesOneHistoryEntry()
    {
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        TestAppUninstallCoordinator uninstaller = new TestAppUninstallCoordinator
        {
            Result = new AppUninstallResult(0, 1, 1, 0, WasCancelled: false)
        };
        RecordingDeploymentState state = new RecordingDeploymentState();
        AppsViewModel viewModel = Create(uninstaller: uninstaller, dialogs: dialogs, deployment: state);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;
        App(viewModel, Firefox).Status = ApplicationStatus.Installed;
        Select(viewModel, Git, Firefox);

        await viewModel.UninstallSelectedCommand.ExecuteAsync(null);

        BatchSummary batch = Assert.Single(state.Batches);
        Assert.Equal(BatchOperationKind.Uninstall, batch.Operation);
        Assert.Equal((2, 1, 1), (batch.Total, batch.Succeeded, batch.Failed));
    }

    [Fact]
    public async Task SingleUpdate_WritesAHistoryEntry()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator
        {
            UpdateResult = new AppUpdateResult(1, 1, 0, 0, WasCancelled: false)
        };
        RecordingDeploymentState state = new RecordingDeploymentState();
        AppsViewModel viewModel = Create(updates: updates, deployment: state);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        await viewModel.UpdateAppCommand.ExecuteAsync(App(viewModel, Git));

        BatchSummary batch = Assert.Single(state.Batches);
        Assert.Equal(BatchOperationKind.Update, batch.Operation);
        Assert.Equal((1, 1, 0), (batch.Total, batch.Succeeded, batch.Failed));
    }

    [Fact]
    public async Task UpdateSelected_IncludesAFailedUpdateOfAPresentApplication()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        app.Status = ApplicationStatus.Failed;
        app.IsPresentAfterFailedUpdate = true;
        Select(viewModel, Git);

        Assert.True(viewModel.UpdateSelectedCommand.CanExecute(null));
        Assert.Equal(Resources.Resources.Btn_UpdateSelected, viewModel.SelectedPrimaryActionText);
        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        Assert.Equal(Git, Assert.Single(Assert.Single(updates.UpdateCalls)).AppId);
    }

    [Fact]
    public async Task WhileABatchRuns_OneApplicationCannotBeInstalledUpdatedOrRemoved()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator { UpdateBlocker = new TaskCompletionSource<bool>() };
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        AppsViewModel viewModel = Create(updates: updates, installer: installer);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        Select(viewModel, Git);
        ApplicationModel other = App(viewModel, Firefox);
        other.Status = ApplicationStatus.Installed;
        Assert.True(viewModel.InstallAppCommand.CanExecute(other));

        Task batch = viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        Assert.False(viewModel.InstallAppCommand.CanExecute(other));
        Assert.False(viewModel.UninstallAppCommand.CanExecute(other));
        Assert.False(viewModel.UpdateAppCommand.CanExecute(other));
        await viewModel.InstallAppCommand.ExecuteAsync(other);
        Assert.Empty(installer.Calls);

        updates.UpdateBlocker.SetResult(true);
        await batch;
        Assert.True(viewModel.InstallAppCommand.CanExecute(other));
    }

    [Fact]
    public async Task WhileOneApplicationRuns_NoBatchStarts()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator { UpdateBlocker = new TaskCompletionSource<bool>() };
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        App(viewModel, Firefox).Status = ApplicationStatus.Installed;
        Select(viewModel, Git, Firefox);

        Task single = viewModel.UpdateAppCommand.ExecuteAsync(App(viewModel, Git));

        Assert.Equal(RunningOperation.Update, viewModel.CurrentOperation);
        Assert.False(viewModel.InstallSelectedCommand.CanExecute(null));
        Assert.False(viewModel.UpdateSelectedCommand.CanExecute(null));
        Assert.False(viewModel.UninstallSelectedCommand.CanExecute(null));

        updates.UpdateBlocker.SetResult(true);
        await single;
        Assert.Equal(RunningOperation.None, viewModel.CurrentOperation);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task UnansweredConfirmation_IsNotARunningOperation(bool single)
    {
        TaskCompletionSource<bool> answer = new TaskCompletionSource<bool>();
        Mock<IDialogService> dialogs = new Mock<IDialogService>();
        dialogs.Setup(x => x.ShowConfirmAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()))
            .Returns(answer.Task);
        AppsViewModel viewModel = Create(dialogs: dialogs.Object);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;
        Select(viewModel, Git);

        Task uninstall = single
            ? viewModel.UninstallAppCommand.ExecuteAsync(App(viewModel, Git))
            : viewModel.UninstallSelectedCommand.ExecuteAsync(null);

        Assert.Equal(RunningOperation.None, viewModel.CurrentOperation);
        answer.SetResult(false);
        await uninstall;
    }

    [Theory]
    [InlineData("batch")]
    [InlineData("single")]
    [InlineData("update")]
    public async Task WhileAnotherOperationRuns_NothingStartsAndThePageSaysWhy(string start)
    {
        using DeploymentStateService deployment = new DeploymentStateService();
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        AppsViewModel viewModel = Create(deployment: deployment, installer: installer, updates: updates);
        await viewModel.InitializeAsync();
        deployment.StartDeployment([new ApplicationModel { AppId = "Other.App", Name = "Other" }]);
        ApplicationModel app = App(viewModel, Git);
        if (start == "update")
        {
            app.Status = ApplicationStatus.Failed;
            app.IsPresentAfterFailedUpdate = true;
        }

        Select(viewModel, Git);

        await (start switch
        {
            "single" => viewModel.InstallAppCommand.ExecuteAsync(app),
            "update" => viewModel.UpdateSelectedCommand.ExecuteAsync(null),
            _ => viewModel.InstallSelectedCommand.ExecuteAsync(null)
        });

        Assert.Empty(installer.Calls);
        Assert.Empty(updates.UpdateCalls);
        Assert.Equal(OperationRunningText(), viewModel.ErrorMessage);
        Assert.True(deployment.IsDeploying);
        Assert.False(viewModel.IsInstalling);
        Assert.Equal(RunningOperation.None, viewModel.CurrentOperation);
        Assert.Equal(start == "update", app.IsPresentAfterFailedUpdate);
    }

    [Theory]
    [InlineData(BatchOperationKind.Install)]
    [InlineData(BatchOperationKind.Update)]
    public async Task ResumeWhileAnotherOperationRuns_KeepsTheCheckpoint(BatchOperationKind kind)
    {
        using DeploymentStateService deployment = new DeploymentStateService();
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        AppsViewModel viewModel = Create(deployment: deployment, installer: installer, updates: updates);
        await viewModel.InitializeAsync();
        deployment.StartDeployment([new ApplicationModel { AppId = "Other.App", Name = "Other" }]);

        // The caller deletes the checkpoint only when the resume returns normally.
        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => viewModel.ResumeBatchAsync(Checkpoint(kind, Git)));

        Assert.Equal(OperationRunningText(), refusal.Message);
        Assert.Empty(installer.Calls);
        Assert.Empty(updates.UpdateCalls);
        Assert.True(deployment.IsDeploying);
    }

    [Fact]
    public async Task UpdateProfile_KeepsThePreviousVersionBesideIt()
    {
        string root = Path.Join(Path.GetTempPath(), "WinForge.Tests", Guid.NewGuid().ToString("N"));
        try
        {
            RepositoryPathService paths = new RepositoryPathService(root, [Path.Join(root, "UserData")]);
            Directory.CreateDirectory(paths.UserProfilesDirectory);
            string profile = Path.Join(paths.UserProfilesDirectory, "Work" + WinForgePathNames.JsonFileExtension);
            const string original = """{"Name":"Work","Inherits":[],"Applications":["Git.Git"]}""";
            await File.WriteAllTextAsync(profile, original);
            MockPowerShellBridge bridge = new MockPowerShellBridge { AvailableProfiles = ["Work"] };
            TestDialogService dialogs = new TestDialogService();
            dialogs.QueueConfirmResult(true);
            dialogs.QueueConfirmResult(true);
            AppsViewModel viewModel = Create(bridge, dialogs: dialogs, paths: paths);
            await viewModel.InitializeAsync();
            Select(viewModel);
            viewModel.SelectedProfile = "Work";
            await WaitAsync(() => App(viewModel, Git).IsSelected);

            Select(viewModel, Git, Firefox);
            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Equal(original, await File.ReadAllTextAsync(profile + ".bak"));
            Assert.Contains(".bak", viewModel.StatusMessage, StringComparison.Ordinal);
            string second = await File.ReadAllTextAsync(profile);

            Select(viewModel, Git);
            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Equal(second, await File.ReadAllTextAsync(profile + ".bak"));
            Assert.Equal(2, Directory.GetFiles(paths.UserProfilesDirectory).Length);
            ProfileManagementServiceImpl profiles = new ProfileManagementServiceImpl(
                paths,
                Mock.Of<IPowerShellExecutionService>(),
                Mock.Of<IApplicationCacheService>(),
                Mock.Of<IVersionService>());
            Assert.Equal("Work", Assert.Single(await profiles.GetAvailableProfilesAsync()));
        }
        finally
        {
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }

    private static string OperationRunningText()
    {
        string? text = Resources.Resources.ResourceManager.GetString(
            "Apps_Error_OperationRunning", Resources.Resources.Culture);
        Assert.False(string.IsNullOrEmpty(text));
        return text;
    }

    [Fact]
    public async Task UpdateSelected_WithASelectionThatHoldsNothingToUpdate_RunsNothingAndSaysSo()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        TestToastService toasts = new TestToastService();
        AppsViewModel viewModel = Create(updates: updates, toasts: toasts);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        App(viewModel, Firefox).Status = ApplicationStatus.Installed;
        Select(viewModel, Firefox);

        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        Assert.Empty(updates.UpdateCalls);
        Assert.Equal(Resources.Resources.Apps_NothingToUpdateInSelection, Assert.Single(toasts.Toasts).Message);
    }

    [Fact]
    public async Task WhileABatchRuns_NoScanStarts()
    {
        HeldUpdater updates = new HeldUpdater();
        TestAppScanCoordinator scans = new TestAppScanCoordinator();
        AppsViewModel viewModel = Create(updates: updates, scans: scans);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        App(viewModel, Firefox).Status = ApplicationStatus.Installed;
        Select(viewModel, Git);

        Task batch = viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        Assert.False(viewModel.ScanCommand.CanExecute(null));
        Assert.False(viewModel.ScanAppCommand.CanExecute(App(viewModel, Firefox)));
        Assert.False(viewModel.ScanSelectedCommand.CanExecute(null));
        Assert.False(viewModel.ScanUpdatesCommand.CanExecute(null));
        await viewModel.ScanCommand.ExecuteAsync(null);
        await viewModel.ScanAppCommand.ExecuteAsync(App(viewModel, Firefox));
        await viewModel.ScanSelectedCommand.ExecuteAsync(null);
        await viewModel.ScanUpdatesCommand.ExecuteAsync(null);
        Assert.Empty(scans.Calls);
        Assert.Equal(ApplicationStatus.Installed, App(viewModel, Firefox).Status);

        updates.Release.SetResult();
        await batch;
        Assert.True(viewModel.ScanCommand.CanExecute(null));
    }

    [Fact]
    public async Task DashboardScanEndingDuringABatch_IsAppliedAfterWithoutUndoingIt()
    {
        HeldUpdater updates = new HeldUpdater { Outcome = ApplicationStatus.Failed };
        UpdateScanStateService state = new UpdateScanStateService();
        AppsViewModel viewModel = Create(updates: updates, state: state);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        App(viewModel, Firefox).Status = ApplicationStatus.Installed;
        Select(viewModel, Git);
        Task batch = viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        state.PublishUpdateScanCompleted([Outdated(Git), Outdated(Firefox)], 2);
        Assert.Equal(ApplicationStatus.Installed, App(viewModel, Firefox).Status);
        updates.Release.SetResult();
        await batch;

        Assert.Equal(ApplicationStatus.Failed, App(viewModel, Git).Status);
        Assert.Single(viewModel.BatchFailures);
        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Firefox).Status);
    }

    [Fact]
    public async Task UpdateProfile_KeepsChildOverridesAndLegacyEntries()
    {
        string root = Path.Join(Path.GetTempPath(), "WinForge.Tests", Guid.NewGuid().ToString("N"));
        try
        {
            RepositoryPathService paths = new RepositoryPathService(root, [Path.Join(root, "UserData")]);
            Directory.CreateDirectory(paths.UserProfilesDirectory);
            await File.WriteAllTextAsync(
                Path.Join(paths.UserProfilesDirectory, "Work" + WinForgePathNames.JsonFileExtension),
                """{"Name":"Work","Inherits":[],"Applications":["Git.Git"]}""");
            string child = Path.Join(paths.UserProfilesDirectory, "Child" + WinForgePathNames.JsonFileExtension);
            await File.WriteAllTextAsync(
                child,
                """{"Name":"Child","Inherits":["Work"],"Applications":[{"AppId":"Git.Git","Priority":1},{"Name":"Old","Sources":{"Winget":"a.b"}}]}""");
            MockPowerShellBridge bridge = new MockPowerShellBridge { AvailableProfiles = ["Work", "Child"] };
            TestDialogService dialogs = new TestDialogService();
            dialogs.QueueConfirmResult(true);
            dialogs.QueueConfirmResult(true);
            AppsViewModel viewModel = Create(bridge, dialogs: dialogs, paths: paths);
            await viewModel.InitializeAsync();
            Select(viewModel);
            viewModel.SelectedProfile = "Child";
            await WaitAsync(() => App(viewModel, Git).IsSelected);

            Select(viewModel, Git, Firefox);
            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Equal(
                """[{"AppId":"Git.Git","Priority":1},{"Name":"Old","Sources":{"Winget":"a.b"}},"Mozilla.Firefox"]""",
                await ApplicationsOfAsync(child));

            Select(viewModel, Firefox);
            await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

            Assert.Equal(
                """[{"Name":"Old","Sources":{"Winget":"a.b"}},"Mozilla.Firefox"]""",
                await ApplicationsOfAsync(child));
        }
        finally
        {
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }

    [Fact]
    public async Task ViewUpdatesAfterAFailedUpdate_ListsIt()
    {
        TestAppScanCoordinator scans = new TestAppScanCoordinator();
        HeldUpdater updates = new HeldUpdater { Outcome = ApplicationStatus.Failed };
        updates.Release.SetResult();
        AppsViewModel viewModel = Create(updates: updates, scans: scans, listen: true);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        Select(viewModel, Git);
        await viewModel.UpdateSelectedCommand.ExecuteAsync(null);

        WeakReferenceMessenger.Default.Send(new ApplyFilterMessage(StatusFilterOption.HasUpdates, triggerScan: true));
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);

        Assert.Empty(scans.Calls);
        Assert.Equal(Git, Assert.Single(viewModel.FilteredApplications.Cast<ApplicationModel>()).AppId);
    }

    [Theory]
    [InlineData("2.0", ApplicationStatus.Installed)]
    [InlineData("1.0", ApplicationStatus.UpdateAvailable)]
    public async Task FailedCheck_RestoresAKnownUpdateOnlyWhenTheVersionIsStillOlder(
        string found, ApplicationStatus expected)
    {
        ScriptedScan scans = new ScriptedScan(
            apps => SetInstalled(apps, found), new AppScanResult(1, 1, 0, WasCancelled: false) { UpdateCheckFailed = true });
        AppsViewModel viewModel = Create(scans: scans);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(expected, App(viewModel, Git).Status);
    }

    [Fact]
    public async Task FailedCheck_TheWordInstalledDoesNotReplaceTheKnownVersion()
    {
        ScriptedScan scans = new ScriptedScan(
            apps => SetInstalled(apps, Resources.Resources.Status_Installed),
            new AppScanResult(1, 1, 0, WasCancelled: false) { UpdateCheckFailed = true });
        AppsViewModel viewModel = Create(scans: scans);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Git).Status);
        Assert.Equal("1.0", App(viewModel, Git).CurrentVersion);
    }

    [Fact]
    public async Task OneFailedCheck_RestoresOnlyItsOwnApplication()
    {
        ScriptedScan scans = new ScriptedScan(
            apps => SetInstalled(apps, "1.0"),
            new AppScanResult(2, 2, 0, WasCancelled: false) { UpdateCheckFailed = true, UncheckedIds = [Git] });
        AppsViewModel viewModel = Create(scans: scans);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        MakeOutdated(App(viewModel, Firefox));

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Git).Status);
        Assert.Equal(ApplicationStatus.Installed, App(viewModel, Firefox).Status);
    }

    [Fact]
    public async Task ScanCoordinator_NamesTheApplicationsItCouldNotCheck()
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                [Git] = new BatchAppStatus(ApplicationStatus.Installed, string.Empty),
                [Firefox] = new BatchAppStatus(ApplicationStatus.Installed, string.Empty)
            });
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .Returns<ApplicationModel>(app => Task.FromResult(
                app.AppId == Git ? UpdateCheckResult.Failed("offline") : UpdateCheckResult.UpToDate("1.0")));
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync([]);
        AppScanCoordinator coordinator = new AppScanCoordinator(
            bridge.Object, detection.Object, new MockAppSettingsService());

        AppScanResult result = await coordinator.ScanAsync(
            [new ApplicationModel { AppId = Git }, new ApplicationModel { AppId = Firefox }]);

        Assert.Equal([Git], result.UncheckedIds);
    }

    [Fact]
    public async Task CancelledScan_KeepsTheUpdatesItDidNotCheck()
    {
        ScriptedScan scans = new ScriptedScan(_ => { }, new AppScanResult(1, 0, 0, WasCancelled: true));
        AppsViewModel viewModel = Create(scans: scans);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));

        await viewModel.ScanCommand.ExecuteAsync(null);

        Assert.Equal(ApplicationStatus.UpdateAvailable, App(viewModel, Git).Status);
        Assert.Equal("2.0", App(viewModel, Git).AvailableVersion);
        Assert.Equal(1, viewModel.UpdatesAvailableCount);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task UninstallSelection_IncludesAnApplicationWhoseOperationFailed(bool failedUpdate)
    {
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        dialogs.QueueConfirmResult(true);
        List<string[]> calls = [];
        Mock<IAppUninstallCoordinator> uninstaller = Uninstaller(apps =>
        {
            calls.Add(apps.Select(app => app.AppId).ToArray());
            foreach (ApplicationModel app in apps)
            {
                app.Status = ApplicationStatus.Uninstalling;
                app.Status = ApplicationStatus.Failed;
            }

            return new AppUninstallResult(apps.Count, 0, apps.Count, 0, WasCancelled: false);
        });
        AppsViewModel viewModel = Create(uninstaller: uninstaller.Object, dialogs: dialogs);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        if (failedUpdate)
        {
            app.Status = ApplicationStatus.Failed;
            app.IsPresentAfterFailedUpdate = true;
        }
        else
        {
            app.Status = ApplicationStatus.Installed;
            Select(viewModel, Git);
            await viewModel.UninstallSelectedCommand.ExecuteAsync(null);
        }

        calls.Clear();
        Select(viewModel, Git);
        await viewModel.UninstallSelectedCommand.ExecuteAsync(null);

        Assert.Equal([Git], Assert.Single(calls));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task UninstallThatThrows_IsRecordedAsFailedNotCancelled(bool single)
    {
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        Mock<IAppUninstallCoordinator> uninstaller = Uninstaller(_ => throw new InvalidOperationException("boom"));
        RecordingDeploymentState state = new RecordingDeploymentState();
        AppsViewModel viewModel = Create(uninstaller: uninstaller.Object, dialogs: dialogs, deployment: state);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Installed;
        Select(viewModel, Git);

        if (single)
        {
            await viewModel.UninstallAppCommand.ExecuteAsync(App(viewModel, Git));
        }
        else
        {
            await Assert.ThrowsAsync<InvalidOperationException>(
                () => viewModel.UninstallSelectedCommand.ExecuteAsync(null));
        }

        BatchSummary batch = Assert.Single(state.Batches);
        Assert.False(batch.WasCancelled);
        Assert.Equal((1, 0, 1), (batch.Total, batch.Succeeded, batch.Failed));
    }

    [Fact]
    public async Task ImportSelectionOfUnknownIds_IsReportedOnScreen()
    {
        string file = Path.Join(Path.GetTempPath(), "WinForge.Tests." + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            await File.WriteAllTextAsync(file, """["No.Such.App"]""");
            Mock<IFileDialogService> files = new Mock<IFileDialogService>();
            files.Setup(x => x.ShowOpenAsync(It.IsAny<FileDialogOptions>())).ReturnsAsync(file);
            TestDialogService dialogs = new TestDialogService();
            TestToastService toasts = new TestToastService();
            AppsViewModel viewModel = Create(dialogs: dialogs, toasts: toasts, files: files.Object);
            await viewModel.InitializeAsync();
            Select(viewModel);

            await viewModel.ImportSelectionCommand.ExecuteAsync(null);

            (string message, ToastLevel level) = Assert.Single(toasts.Toasts);
            Assert.Equal(ToastLevel.Warning, level);
            Assert.Equal(viewModel.StatusMessage, message);
            Assert.Contains("1", message, StringComparison.Ordinal);
        }
        finally
        {
            File.Delete(file);
        }
    }

    [Fact]
    public async Task WhilePrerequisitesInstall_TheApplicationPageStartsNothing()
    {
        OperationGate gate = new OperationGate();
        TaskCompletionSource<bool> installing = new TaskCompletionSource<bool>();
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        AppsViewModel viewModel = Create(installer: installer, gate: gate);
        await viewModel.InitializeAsync();
        Select(viewModel, Git);
        PrerequisitesViewModel prerequisites = Prerequisites(installing.Task, gate);

        Task running = prerequisites.InstallPrerequisitesCommand.ExecuteAsync(null);

        Assert.False(viewModel.InstallSelectedCommand.CanExecute(null));
        Assert.False(viewModel.ScanCommand.CanExecute(null));
        await Assert.ThrowsAsync<InvalidOperationException>(
            () => viewModel.ResumeBatchAsync(Checkpoint(BatchOperationKind.Uninstall, Git)));
        await viewModel.InstallSelectedCommand.ExecuteAsync(null);
        Assert.Empty(installer.Calls);

        installing.SetResult(false);
        await running;
        Assert.True(viewModel.InstallSelectedCommand.CanExecute(null));
    }

    [Fact]
    public async Task WhileTheApplicationPageWorks_PrerequisitesDoNotInstall()
    {
        OperationGate gate = new OperationGate();
        HeldUpdater updates = new HeldUpdater();
        AppsViewModel viewModel = Create(updates: updates, gate: gate);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        Select(viewModel, Git);
        Task batch = viewModel.UpdateSelectedCommand.ExecuteAsync(null);
        List<string> refusals = [];
        Mock<IDialogService> dialogs = new Mock<IDialogService>();
        dialogs.Setup(x => x.ShowInfoAsync(It.IsAny<string>(), It.IsAny<string>()))
            .Callback<string, string>((_, message) => refusals.Add(message))
            .Returns(Task.CompletedTask);
        PrerequisitesViewModel prerequisites = Prerequisites(Task.FromResult(false), gate, dialogs.Object);

        await prerequisites.InstallPrerequisitesCommand.ExecuteAsync(null);

        Assert.Equal(Resources.Resources.Apps_Error_OperationRunning, Assert.Single(refusals));
        updates.Release.SetResult();
        await batch;
        await prerequisites.InstallPrerequisitesCommand.ExecuteAsync(null);
        Assert.Single(refusals);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task MenuUpdateSelected_NeverWidensASelectionWithNothingOutdated(bool scannedAsMissing)
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        TestToastService toasts = new TestToastService();
        AppsViewModel viewModel = Create(updates: updates, toasts: toasts);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        ApplicationModel chosen = App(viewModel, Firefox);
        chosen.Status = ApplicationStatus.Pending;
        chosen.StatusMessage = scannedAsMissing ? Resources.Resources.Status_Missing : string.Empty;
        Select(viewModel, Firefox);

        await MenuUpdateSelected(viewModel).ExecuteAsync(null);

        Assert.Empty(updates.UpdateCalls);
        Assert.Equal(Resources.Resources.Apps_NothingToUpdateInSelection, Assert.Single(toasts.Toasts).Message);
    }

    [Fact]
    public async Task MenuUpdateSelected_UpdatesTheOutdatedOnesOfTheSelection()
    {
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        AppsViewModel viewModel = Create(updates: updates);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        MakeOutdated(App(viewModel, "Google.Chrome"));
        Select(viewModel, Git, Firefox);

        await MenuUpdateSelected(viewModel).ExecuteAsync(null);

        Assert.Equal(Git, Assert.Single(Assert.Single(updates.UpdateCalls)).AppId);
    }

    [Theory]
    [InlineData("install", false)]
    [InlineData("installSelected", true)]
    [InlineData("update", false)]
    [InlineData("updateSelected", true)]
    [InlineData("updateMenu", false)]
    [InlineData("uninstall", true)]
    [InlineData("uninstallSelected", false)]
    public async Task WhileAScanRuns_NoCommandStarts(string command, bool updateScan)
    {
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        TestAppUninstallCoordinator uninstaller = new TestAppUninstallCoordinator();
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        AppsViewModel viewModel = Create(
            installer: installer, updates: updates, uninstaller: uninstaller, dialogs: dialogs);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        if (command is "install" or "installSelected")
        {
            app.Status = ApplicationStatus.Pending;
        }
        else
        {
            MakeOutdated(app);
        }

        Select(viewModel, Git);
        viewModel.IsScanning = !updateScan;
        viewModel.IsScanningUpdates = updateScan;

        await (command switch
        {
            "install" => viewModel.InstallAppCommand.ExecuteAsync(app),
            "installSelected" => viewModel.InstallSelectedCommand.ExecuteAsync(null),
            "update" => viewModel.UpdateAppCommand.ExecuteAsync(app),
            "updateSelected" => viewModel.UpdateSelectedCommand.ExecuteAsync(null),
            "updateMenu" => MenuUpdateSelected(viewModel).ExecuteAsync(null),
            "uninstall" => viewModel.UninstallAppCommand.ExecuteAsync(app),
            _ => viewModel.UninstallSelectedCommand.ExecuteAsync(null)
        });

        Assert.Empty(installer.Calls);
        Assert.Empty(updates.UpdateCalls);
        Assert.Empty(uninstaller.Calls);
        Assert.Equal(Resources.Resources.Apps_Error_OperationRunning, viewModel.ErrorMessage);
    }

    [Fact]
    public async Task WhileAScanRuns_RetryKeepsTheFailuresAndRunsNothing()
    {
        FailingInstaller installer = new FailingInstaller(Git);
        AppsViewModel viewModel = Create(installer: installer);
        await viewModel.InitializeAsync();
        App(viewModel, Git).Status = ApplicationStatus.Pending;
        Select(viewModel, Git);
        await viewModel.InstallSelectedCommand.ExecuteAsync(null);
        viewModel.IsScanning = true;

        await viewModel.RetryFailedCommand.ExecuteAsync(null);

        Assert.Single(installer.Calls);
        Assert.Single(viewModel.BatchFailures);
        Assert.Equal(Resources.Resources.Apps_Error_OperationRunning, viewModel.ErrorMessage);
    }

    [Theory]
    [InlineData(BatchOperationKind.Install)]
    [InlineData(BatchOperationKind.Update)]
    [InlineData(BatchOperationKind.Uninstall)]
    public async Task WhileAScanRuns_NoResumeStarts(BatchOperationKind kind)
    {
        TestAppInstallationCoordinator installer = new TestAppInstallationCoordinator();
        TestAppUpdateCoordinator updates = new TestAppUpdateCoordinator();
        TestAppUninstallCoordinator uninstaller = new TestAppUninstallCoordinator();
        AppsViewModel viewModel = Create(installer: installer, updates: updates, uninstaller: uninstaller);
        await viewModel.InitializeAsync();
        viewModel.IsScanningUpdates = true;

        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => viewModel.ResumeBatchAsync(Checkpoint(kind, Git)));

        Assert.Equal(Resources.Resources.Apps_Error_OperationRunning, refusal.Message);
        Assert.Empty(installer.Calls);
        Assert.Empty(updates.UpdateCalls);
        Assert.Empty(uninstaller.Calls);
    }

    [Fact]
    public async Task ResumedUninstall_WaitsForAnOperationOfThisPage()
    {
        HeldUpdater updates = new HeldUpdater();
        TestAppUninstallCoordinator uninstaller = new TestAppUninstallCoordinator();
        AppsViewModel viewModel = Create(updates: updates, uninstaller: uninstaller);
        await viewModel.InitializeAsync();
        MakeOutdated(App(viewModel, Git));
        Task running = viewModel.UpdateAppCommand.ExecuteAsync(App(viewModel, Git));

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => viewModel.ResumeBatchAsync(Checkpoint(BatchOperationKind.Uninstall, Firefox)));

        Assert.Empty(uninstaller.Calls);
        updates.Release.SetResult();
        await running;
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task RemovingAnApplicationWhoseUpdateFailed_LowersTheUpdateCounter(bool single)
    {
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        Mock<IAppUninstallCoordinator> uninstaller = Uninstaller(apps =>
        {
            foreach (ApplicationModel removed in apps)
            {
                removed.Status = ApplicationStatus.Uninstalled;
            }

            return new AppUninstallResult(apps.Count, apps.Count, 0, 0, WasCancelled: false);
        });
        AppsViewModel viewModel = Create(uninstaller: uninstaller.Object, dialogs: dialogs);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        app.Status = ApplicationStatus.Failed;
        app.IsPresentAfterFailedUpdate = true;
        viewModel.UpdatesAvailableCount = 1;
        Select(viewModel, Git);

        await (single
            ? viewModel.UninstallAppCommand.ExecuteAsync(app)
            : viewModel.UninstallSelectedCommand.ExecuteAsync(null));

        Assert.Equal(0, viewModel.UpdatesAvailableCount);
    }

    private static IAsyncRelayCommand MenuUpdateSelected(AppsViewModel viewModel)
    {
        XElement menu = Assert.Single(
            AppsViewXaml().Descendants(),
            element => element.Attributes().Any(attribute => attribute.Value == "MenuUpdateSelected"));
        string command = ((string)menu.Attribute("Command")!)["{Binding ".Length..^1];
        return Assert.IsAssignableFrom<IAsyncRelayCommand>(
            typeof(AppsViewModel).GetProperty(command)!.GetValue(viewModel));
    }

    private static PrerequisitesViewModel Prerequisites(
        Task<bool> installation,
        OperationGate gate,
        IDialogService? dialogs = null)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.InstallPrerequisitesAsync(It.IsAny<Action<string>?>(), It.IsAny<CancellationToken>()))
            .Returns(installation);
        return new PrerequisitesViewModel(bridge.Object, dialogs ?? new TestDialogService(), operationGate: gate);
    }

    private static Mock<IAppUninstallCoordinator> Uninstaller(
        Func<IReadOnlyCollection<ApplicationModel>, AppUninstallResult> run)
    {
        Mock<IAppUninstallCoordinator> uninstaller = new Mock<IAppUninstallCoordinator>();
        uninstaller.Setup(x => x.UninstallAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<IProgress<AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Returns<IReadOnlyCollection<ApplicationModel>, IProgress<AppOperationProgress>?, CancellationToken>(
                (apps, _, _) => Task.FromResult(run(apps)));
        return uninstaller;
    }

    private static MockAppSettingsService SavedView(StatusFilterOption filter, string category, string search)
    {
        MockAppSettingsService settings = new MockAppSettingsService();
        AppSettings stored = settings.LoadSettings();
        stored.AppsLastStatusFilter = (int)filter;
        stored.AppsLastSelectedCategory = category;
        stored.AppsLastSearchText = search;
        settings.SaveSettings(stored);
        return settings;
    }

    private static void SetInstalled(IReadOnlyCollection<ApplicationModel> apps, string version)
    {
        foreach (ApplicationModel app in apps.Where(app => app.AppId is Git or Firefox))
        {
            app.Status = ApplicationStatus.Installed;
            app.CurrentVersion = version;
        }
    }

    private static async Task<string> ApplicationsOfAsync(string profilePath)
    {
        using JsonDocument saved = JsonDocument.Parse(await File.ReadAllTextAsync(profilePath));
        return JsonSerializer.Serialize(saved.RootElement.GetProperty("Applications"));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ASuccessfulRemovalThatHasMoreToSay_SaysItAndStaysASuccess(bool single)
    {
        const string Notice = "Still listed: choco uninstall git";
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.UninstallApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(InstallResult.Successful(Notice, string.Empty, "Winget", notice: Notice));
        Mock<IBatchResumeService> resume = new Mock<IBatchResumeService>();
        AppUninstallCoordinator coordinator = new AppUninstallCoordinator(
            bridge.Object, new MockAppSettingsService(), new TestPauseGate(), resume.Object);
        List<string> shown = [];
        Mock<IDialogService> dialogs = new Mock<IDialogService>();
        dialogs.Setup(x => x.ShowConfirmAsync(It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string>()))
            .ReturnsAsync(true);
        dialogs.Setup(x => x.ShowConfirmAsync(It.IsAny<string>(), It.IsAny<string>())).ReturnsAsync(true);
        dialogs.Setup(x => x.ShowInfoAsync(It.IsAny<string>(), It.IsAny<string>()))
            .Callback<string, string>((_, message) => shown.Add(message))
            .Returns(Task.CompletedTask);
        AppsViewModel viewModel = Create(uninstaller: coordinator, dialogs: dialogs.Object);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        app.Status = ApplicationStatus.Installed;
        Select(viewModel, Git);

        await (single
            ? viewModel.UninstallAppCommand.ExecuteAsync(app)
            : viewModel.UninstallSelectedCommand.ExecuteAsync(null));

        Assert.Equal(ApplicationStatus.Uninstalled, app.Status);
        Assert.Equal(Notice, app.StatusMessage);
        Assert.Null(app.ErrorMessage);
        if (single)
        {
            Assert.Equal(Notice, Assert.Single(shown));
        }
        else
        {
            Assert.Equal(Notice, viewModel.BatchNotice);
            Assert.Equal(1, viewModel.SuccessCount);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task DashboardScanStartedBeforeAnInstallation_DoesNotUndoIt(bool installedBeforeTheScan)
    {
        UpdateScanStateService state = new UpdateScanStateService();
        Mock<IAppInstallationCoordinator> installer = new Mock<IAppInstallationCoordinator>();
        installer.Setup(x => x.InstallAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<AppInstallationOptions>(),
                It.IsAny<IProgress<AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Callback<IReadOnlyCollection<ApplicationModel>, AppInstallationOptions,
                IProgress<AppOperationProgress>?, CancellationToken>((apps, _, _, _) =>
                {
                    foreach (ApplicationModel installed in apps)
                    {
                        installed.Status = ApplicationStatus.Installed;
                    }
                })
            .ReturnsAsync(new AppInstallationResult(1, 1, 0, 0, 0, WasCancelled: false));
        AppsViewModel viewModel = Create(installer: installer.Object, state: state);
        await viewModel.InitializeAsync();
        ApplicationModel app = App(viewModel, Git);
        app.Status = ApplicationStatus.Pending;

        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.GetAllApplicationsAsync())
            .ReturnsAsync([new ApplicationModel { AppId = Git, Name = "Git", Status = ApplicationStatus.Pending }]);
        TaskCompletionSource<AppScanResult> held = new TaskCompletionSource<AppScanResult>();
        Mock<IAppScanCoordinator> scans = new Mock<IAppScanCoordinator>();
        scans.Setup(x => x.ScanAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<IProgress<AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Returns(held.Task);
        DashboardViewModel dashboard = new DashboardViewModel(
            bridge.Object,
            new Mock<IDeploymentHistoryService>().Object,
            new MockAppSettingsService(),
            scans.Object,
            state);

        if (installedBeforeTheScan)
        {
            // What happened before the scan started is older than what the scan sees.
            await viewModel.InstallAppCommand.ExecuteAsync(app);
        }

        Task scan = dashboard.ScanUpdatesCommand.ExecuteAsync(null);
        if (!installedBeforeTheScan)
        {
            await viewModel.InstallAppCommand.ExecuteAsync(app);
        }

        held.SetResult(new AppScanResult(1, 0, 0, WasCancelled: false));
        await scan;

        Assert.Equal(
            installedBeforeTheScan ? ApplicationStatus.Pending : ApplicationStatus.Installed,
            app.Status);
    }

    private static AppsViewModel Create(
        MockPowerShellBridge? bridge = null,
        MockAppSettingsService? settings = null,
        IDeploymentStateService? deployment = null,
        IAppScanCoordinator? scans = null,
        IAppInstallationCoordinator? installer = null,
        IAppUpdateCoordinator? updates = null,
        IAppUninstallCoordinator? uninstaller = null,
        IDialogService? dialogs = null,
        IRepositoryPathService? paths = null,
        IUpdateScanStateService? state = null,
        bool listen = false,
        IToastService? toasts = null,
        IFileDialogService? files = null,
        OperationGate? gate = null)
    {
        AppsViewModel viewModel = new AppsViewModel(
            bridge ?? new MockPowerShellBridge(),
            settings ?? new MockAppSettingsService(),
            deployment ?? new MockDeploymentStateService(),
            scans ?? new TestAppScanCoordinator(),
            installer ?? new TestAppInstallationCoordinator(),
            updates ?? new TestAppUpdateCoordinator(),
            uninstaller ?? new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            dialogs ?? new TestDialogService(),
            fileDialogService: files,
            toastService: toasts,
            pathService: paths,
            updateScanStateService: state,
            operationGate: gate);
        if (!listen)
        {
            WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        }

        return viewModel;
    }

    internal static AppsViewModel PreviewPage(IPowerShellBridge bridge, IRepositoryPathService paths)
    {
        AppsViewModel viewModel = new AppsViewModel(
            bridge,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new TestAppInstallationCoordinator(),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            new TestDialogService(),
            pathService: paths);
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    internal static XDocument AppsViewXaml() =>
        XDocument.Load(RepositoryPathHelper.FindFile("GUI", "WinForge.GUI", "Views", "AppsView.xaml"));

    private static IApplicationDetectionService EmptyBatch()
    {
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync([]);
        return detection.Object;
    }

    private static Mock<IPowerShellBridge> InstalledGit()
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                [Git] = new BatchAppStatus(ApplicationStatus.Installed, "1.0")
            });
        return bridge;
    }

    private static ApplicationModel App(AppsViewModel viewModel, string appId) =>
        viewModel.FilteredApplications.SourceCollection.Cast<ApplicationModel>().Single(app => app.AppId == appId);

    private static void Select(AppsViewModel viewModel, params string[] appIds)
    {
        foreach (ApplicationModel app in viewModel.FilteredApplications.SourceCollection.Cast<ApplicationModel>())
        {
            app.IsSelected = appIds.Contains(app.AppId);
        }

        viewModel.UpdateSelectedCount();
    }

    private static ApplicationModel Outdated(string appId)
    {
        ApplicationModel app = new ApplicationModel { AppId = appId, Name = appId };
        MakeOutdated(app);
        return app;
    }

    private static void MakeOutdated(ApplicationModel app)
    {
        app.Status = ApplicationStatus.UpdateAvailable;
        app.CurrentVersion = "1.0";
        app.AvailableVersion = "2.0";
    }

    private static BatchCheckpoint Checkpoint(BatchOperationKind kind, params string[] plan) => new BatchCheckpoint(
        SchemaVersion: BatchCheckpoint.CurrentSchemaVersion,
        BatchId: Guid.NewGuid(),
        OperationKind: kind,
        State: BatchState.InProgress,
        StartedAt: DateTimeOffset.UtcNow,
        LastCheckpointAt: DateTimeOffset.UtcNow,
        Plan: plan,
        Completed: [],
        Options: new BatchOptions(ForceUpdate: false));

    private static async Task WaitAsync(Func<bool> condition)
    {
        for (int attempt = 0; attempt < 100 && !condition(); attempt++)
        {
            await Task.Delay(20);
        }

        Assert.True(condition());
    }

    private sealed class FailingInstaller(string failingId) : IAppInstallationCoordinator
    {
        public List<string[]> Calls { get; } = [];

        public Task<AppInstallationResult> InstallAsync(
            IReadOnlyCollection<ApplicationModel> applications,
            AppInstallationOptions options,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default)
        {
            Calls.Add(applications.Select(app => app.AppId).ToArray());
            foreach (ApplicationModel app in applications)
            {
                bool fails = app.AppId == failingId;
                app.Status = fails ? ApplicationStatus.Failed : ApplicationStatus.Installed;
                app.ErrorMessage = fails ? "disk full" : null;
            }

            int failed = applications.Count(app => app.Status == ApplicationStatus.Failed);
            return Task.FromResult(new AppInstallationResult(
                applications.Count, applications.Count - failed, 0, failed, 0, WasCancelled: false));
        }
    }

    /// <summary>An update that waits to be released, then reports like the real coordinator.</summary>
    private sealed class HeldUpdater : IAppUpdateCoordinator
    {
        public TaskCompletionSource Release { get; } = new TaskCompletionSource();

        public ApplicationStatus Outcome { get; set; } = ApplicationStatus.Installed;

        public CancellationToken Token { get; private set; }

        public Task<AppUpdateScanResult> ScanForUpdatesAsync(
            IReadOnlyCollection<ApplicationModel> installedApps,
            bool forceRefresh = false,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default) =>
            Task.FromResult(new AppUpdateScanResult(installedApps.Count, 0, WasCancelled: false));

        public async Task<AppUpdateResult> UpdateAsync(
            IReadOnlyCollection<ApplicationModel> applications,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default)
        {
            Token = cancellationToken;
            await Release.Task;
            if (cancellationToken.IsCancellationRequested)
            {
                return new AppUpdateResult(applications.Count, 0, 0, applications.Count, WasCancelled: true);
            }

            foreach (ApplicationModel app in applications)
            {
                app.IsPresentAfterFailedUpdate = Outcome == ApplicationStatus.Failed;
                app.Status = Outcome;
            }

            int failed = Outcome == ApplicationStatus.Failed ? applications.Count : 0;
            return new AppUpdateResult(applications.Count, applications.Count - failed, failed, 0, WasCancelled: false);
        }
    }

    private sealed class ScriptedScan(
        Action<IReadOnlyCollection<ApplicationModel>> scan,
        AppScanResult result) : IAppScanCoordinator
    {
        public Task<AppScanResult> ScanAsync(
            IReadOnlyCollection<ApplicationModel> applications,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default)
        {
            scan(applications);
            return Task.FromResult(result);
        }
    }

    private sealed class WingetAnswers(string installed, string available) : ApplicationManagementServiceImpl(
        Mock.Of<IRepositoryPathService>(),
        Mock.Of<IPowerShellExecutionService>(),
        Cache(),
        Mock.Of<IApplicationDetectionService>(),
        Mock.Of<IApplicationLauncher>())
    {
        private protected override Task<WingetVersionAnswer> GetInstalledVersionAsync(string wingetId) =>
            Task.FromResult(new WingetVersionAnswer(installed, 0));

        private protected override Task<WingetVersionAnswer> GetRepositoryVersionAsync(string wingetId) =>
            Task.FromResult(new WingetVersionAnswer(available, 0));

        private static IApplicationCacheService Cache()
        {
            JsonElement data = JsonDocument.Parse("""{"Sources":{"Winget":"Git.Git"}}""").RootElement.Clone();
            Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
            cache.Setup(x => x.EnsureApplicationsCacheAsync()).Returns(Task.CompletedTask);
            cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out data)).Returns(true);
            return cache.Object;
        }
    }

    private sealed class InstalledButUncheckedScan : IAppScanCoordinator
    {
        public bool LastUpdateCheckFailed => true;

        public Task<AppScanResult> ScanAsync(
            IReadOnlyCollection<ApplicationModel> applications,
            IProgress<AppOperationProgress>? progress = null,
            CancellationToken cancellationToken = default)
        {
            foreach (ApplicationModel app in applications.Where(app => app.AppId == Git))
            {
                app.Status = ApplicationStatus.Installed;
            }

            return Task.FromResult(new AppScanResult(applications.Count, 1, 0, WasCancelled: false)
            {
                UpdateCheckFailed = true
            });
        }
    }

    private sealed class RecordingDeploymentState : MockDeploymentStateService, IDeploymentStateService
    {
        public List<BatchSummary> Batches { get; } = [];

        public List<ApplicationStatus[]> StartedStatuses { get; } = [];

        public int CancelledCount { get; private set; }

        public new void StartDeployment(IEnumerable<ApplicationModel> apps)
        {
            List<ApplicationModel> list = apps.ToList();
            StartedStatuses.Add(list.Select(app => app.Status).ToArray());
            base.StartDeployment(list);
        }

        public void NotifyCancelled() => CancelledCount++;

        public void RecordBatch(BatchSummary summary) => Batches.Add(summary);
    }
}
