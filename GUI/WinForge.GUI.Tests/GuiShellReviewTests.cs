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
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Text.Json;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

[Collection("WpfApplication")]
public sealed class GuiShellReviewTests
{
    private static PrerequisitesViewModel CreatePrerequisites(
        IDialogService dialog,
        MockProcessLauncher launcher,
        ICloseGuard? guard = null) =>
        new(new MockPowerShellBridge(), dialog, new MockApplicationLifetimeService(), launcher, guard);

    private static AppsViewModel CreateApps(
        IDialogService dialog,
        Services.Coordinators.IAppUninstallCoordinator? uninstaller = null,
        IDeploymentStateService? state = null)
    {
        AppsViewModel viewModel = new(
            new MockPowerShellBridge(),
            new MockAppSettingsService(),
            state ?? new DeploymentStateService(),
            new Mock<Services.Coordinators.IAppScanCoordinator>().Object,
            new Mock<Services.Coordinators.IAppInstallationCoordinator>().Object,
            new Mock<Services.Coordinators.IAppUpdateCoordinator>().Object,
            uninstaller ?? new Mock<Services.Coordinators.IAppUninstallCoordinator>().Object,
            new Mock<IPauseGate>().Object,
            dialog);
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    private static List<ApplicationModel> Apps(params ApplicationStatus[] statuses) =>
        statuses.Select((status, index) => new ApplicationModel
        {
            AppId = $"App.{index}",
            Name = $"App {index}",
            Status = status
        }).ToList();

    private static (DeploymentStateService Service, List<DeploymentHistoryEntry> Written) CreateStateService()
    {
        List<DeploymentHistoryEntry> written = [];
        Mock<IDeploymentHistoryService> history = new();
        history.Setup(service => service.AddEntryAsync(It.IsAny<DeploymentHistoryEntry>()))
            .Callback<DeploymentHistoryEntry>(written.Add)
            .Returns(Task.CompletedTask);
        return (new DeploymentStateService(history.Object), written);
    }

    // 1. One restart path

    [Fact]
    public async Task PrerequisitesRestart_PassesTheRestartArgument()
    {
        MockProcessLauncher launcher = new();
        PrerequisitesViewModel viewModel = CreatePrerequisites(new MockDialogServiceForPrerequisites(), launcher);

        await viewModel.InstallPrerequisitesCommand.ExecuteAsync(null);

        Assert.Equal(SingleInstanceStartup.RestartArgument, launcher.LastStartInfo?.Arguments);
    }

    [Fact]
    public async Task PrerequisitesRestart_AsksTheCloseGuard()
    {
        MockProcessLauncher launcher = new();
        CloseGuard guard = new((_, _) => false) { Probe = () => RunningOperation.Update };

        await CreatePrerequisites(new MockDialogServiceForPrerequisites(), launcher, guard)
            .InstallPrerequisitesCommand.ExecuteAsync(null);

        Assert.Equal(0, launcher.StartCallCount);
    }

    [Fact]
    public async Task PrerequisitesRestart_ForgetsTheAgreementWhenTheStartFails()
    {
        Mock<IProcessLauncher> launcher = new();
        launcher.Setup(value => value.Start(It.IsAny<ProcessStartInfo>())).Throws<InvalidOperationException>();
        int asked = 0;
        CloseGuard guard = new((_, _) => ++asked > 0) { Probe = () => RunningOperation.Update };
        PrerequisitesViewModel viewModel = new(
            new MockPowerShellBridge(),
            new MockDialogServiceForPrerequisites(),
            new MockApplicationLifetimeService(),
            launcher.Object,
            guard);

        await viewModel.InstallPrerequisitesCommand.ExecuteAsync(null);
        guard.ConfirmClose();

        Assert.Equal(2, asked);
        Assert.False(string.IsNullOrEmpty(viewModel.ErrorMessage));
    }

    // 2. Applications installed before the batch

    [Fact]
    public void History_CountsApplicationsAlreadyInstalledAsSkipped()
    {
        (DeploymentStateService service, List<DeploymentHistoryEntry> written) = CreateStateService();
        using DeploymentStateService owned = service;
        List<ApplicationModel> apps = Apps(ApplicationStatus.Installed, ApplicationStatus.Pending);
        service.StartDeployment(apps);
        apps[1].Status = ApplicationStatus.Failed;

        service.EndDeployment();

        DeploymentHistoryEntry entry = Assert.Single(written);
        Assert.Equal(DeploymentResult.Failed, entry.Result);
        Assert.Equal((2, 0, 1, 1), (entry.TotalApps, entry.SuccessfulApps, entry.FailedApps, entry.SkippedApps));
    }

    // 3. One handle per start

    [Fact]
    public void RefusedStart_DoesNotHoldTheBatchOpen()
    {
        (DeploymentStateService service, List<DeploymentHistoryEntry> written) = CreateStateService();
        using DeploymentStateService owned = service;
        IDeploymentStateService state = service;
        List<ApplicationModel> batch = Apps(ApplicationStatus.Pending, ApplicationStatus.Pending);
        using IDisposable running = Assert.IsAssignableFrom<IDisposable>(state.TryStartDeployment(batch));

        Assert.Null(state.TryStartDeployment(Apps(ApplicationStatus.Pending)));
        state.StartDeployment(Apps(ApplicationStatus.Pending));
        Assert.Equal(batch, state.Applications);

        // The batch ends before the refused caller does
        batch.ForEach(app => app.Status = ApplicationStatus.Installed);
        running.Dispose();

        Assert.False(state.IsDeploying);
        state.EndDeployment();
        Assert.Equal(2, Assert.Single(written).SuccessfulApps);
        Assert.NotNull(state.TryStartDeployment(Apps(ApplicationStatus.Pending)));
    }

    [Fact]
    public void EndWithoutTheHandle_DoesNothing()
    {
        using DeploymentStateService service = new();
        IDeploymentStateService state = service;
        using IDisposable? running = state.TryStartDeployment(Apps(ApplicationStatus.Pending));

        state.EndDeployment();

        Assert.True(state.IsDeploying);
    }

    [Fact]
    public void OldHandle_DoesNotEndTheNextBatch()
    {
        using DeploymentStateService service = new();
        IDeploymentStateService state = service;
        using IDisposable first = state.TryStartDeployment(Apps(ApplicationStatus.Pending))!;
        first.Dispose();
        state.StartDeployment(Apps(ApplicationStatus.Pending));

        first.Dispose();

        Assert.True(state.IsDeploying);
        state.EndDeployment();
        Assert.False(state.IsDeploying);
    }

    [Fact]
    public void StartThatThrows_LeavesNothingRunning()
    {
        using DeploymentStateService service = new();
        IDeploymentStateService state = service;
        bool thrown = false;
        service.StateChanged += (_, _) =>
        {
            if (!thrown)
            {
                thrown = true;
                throw new InvalidOperationException();
            }
        };

        Assert.Throws<InvalidOperationException>(() => state.TryStartDeployment(Apps(ApplicationStatus.Pending)));

        Assert.False(state.IsDeploying);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ErrorRightAfterTheStart_EndsTheDeployment(bool batch)
    {
        using DeploymentStateService service = new();
        AppsViewModel apps = CreateApps(new Mock<IDialogService>().Object, state: service);
        await apps.InitializeAsync();
        ApplicationModel app = apps.FilteredApplications.SourceCollection.Cast<ApplicationModel>().First();
        app.Status = ApplicationStatus.Pending;
        app.IsSelected = true;
        bool thrown = false;
        void ThrowOnce()
        {
            if (!thrown)
            {
                thrown = true;
                throw new InvalidOperationException();
            }
        }

        if (batch)
        {
            apps.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName == nameof(AppsViewModel.IsInstalling)) ThrowOnce();
            };
        }
        else
        {
            service.StateChanged += (_, _) =>
            {
                if (service.CurrentAppName != null) ThrowOnce();
            };
        }

        try
        {
            await (batch
                ? apps.InstallSelectedCommand.ExecuteAsync(null)
                : apps.InstallAppCommand.ExecuteAsync(app));
        }
        catch (InvalidOperationException)
        {
            // How it surfaces is not the point here
        }

        Assert.True(thrown);
        Assert.False(service.IsDeploying);
        Assert.Equal(RunningOperation.None, apps.CurrentOperation);
    }

    [Fact]
    public async Task Monitor_CountsLikeTheHistory()
    {
        using DeploymentStateService service = new();
        List<ApplicationModel> apps = Apps(ApplicationStatus.Installed, ApplicationStatus.Pending);
        service.StartDeployment(apps);
        using DeploymentViewModel monitor = new(service, new Mock<IDialogService>().Object);
        apps[1].Status = ApplicationStatus.Failed;

        service.EndDeployment();
        await monitor.InitializeAsync();
        for (int attempt = 0; attempt < 100 && !monitor.IsDeploymentComplete; attempt++)
        {
            await Task.Delay(20);
        }

        Assert.Equal((0, 1, 1), (monitor.SuccessCount, monitor.FailureCount, monitor.SkippedCount));
    }

    // 4. A settings file that cannot be read for a moment

    [Fact]
    public async Task LockedSettingsFile_IsNeitherSetAsideNorOverwritten()
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        const string content = """{ "languageCode": "fr", "maxParallelInstalls": 7 }""";
        await File.WriteAllTextAsync(path, content);
        AppSettingsService service = new(path);
        AppSettings fallback;
        AppSettings asyncFallback;
        using (new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            fallback = service.LoadSettings();
            asyncFallback = await service.LoadSettingsAsync();
            Assert.False(service.SaveSettings(fallback));
        }

        Assert.False(await service.SaveSettingsAsync(asyncFallback));
        Assert.Equal(content, await File.ReadAllTextAsync(path));
        Assert.Single(Directory.GetFiles(workspace.RootPath));
        AppSettings real = service.LoadSettings();
        Assert.Equal(7, real.MaxParallelInstalls);
        Assert.True(service.SaveSettings(real));
    }

    [Fact]
    public async Task CorruptSettingsFile_SetAsideLater_IsAnnouncedOnce()
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        await File.WriteAllTextAsync(path, "{ broken");
        AppSettingsService service = new(path);
        int announced = 0;
        service.CorruptSettingsPreserved += (_, _) => announced++;
        AppSettings defaults;
        using (new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            defaults = service.LoadSettings();
            Assert.False(service.SaveSettings(defaults));
            Assert.Equal(0, announced);
        }

        Assert.True(service.SaveSettings(defaults));
        Assert.True(service.SaveSettings(defaults));

        Assert.Equal(1, announced);
        Assert.Equal("{ broken", await File.ReadAllTextAsync(service.CorruptSettingsBackupPath!));
    }

    [Fact]
    public async Task SettingsPageLoadedFromAnUnreadableFile_ReloadsInsteadOfSaving()
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        const string content = """{ "languageCode": "fr", "maxParallelInstalls": 7 }""";
        await File.WriteAllTextAsync(path, content);
        AppSettingsService service = new(path);
        SettingsViewModel page;
        using (new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            page = new(service, new MockDeploymentHistoryService(), new MockPowerShellBridge());
        }

        page.MaxParallelScans = 3;

        // The file may be rewritten by the theme migration of the reload, never with stand-ins
        using (JsonDocument kept = JsonDocument.Parse(await File.ReadAllTextAsync(path)))
        {
            Assert.Equal(7, kept.RootElement.GetProperty("maxParallelInstalls").GetInt32());
            Assert.Equal("fr", kept.RootElement.GetProperty("languageCode").GetString());
        }

        Assert.Equal(7, page.MaxParallelInstalls);
        Assert.Equal(Loc.Settings_Reloaded, page.StatusMessage);
        page.MaxParallelScans = 3;
        Assert.Equal(7, service.LoadSettings().MaxParallelInstalls);
        Assert.Equal(3, service.LoadSettings().MaxParallelScans);
    }

    // Favourites and a locked file

    [Fact]
    public void Favourites_ReadTheSettingsOnceForTheList()
    {
        MockAppSettingsService settings = new();
        ObservableCollection<ApplicationModel> list = [];
        using FavoritesKeeper keeper = new(settings, list);

        for (int index = 0; index < 201; index++)
        {
            list.Add(new ApplicationModel { AppId = $"App.{index}" });
        }

        Assert.Equal(1, settings.LoadSettingsCallCount);
        list.Clear();
        list.Add(new ApplicationModel { AppId = "App.0" });
        Assert.Equal(2, settings.LoadSettingsCallCount);
    }

    [Fact]
    public async Task LockedSettingsFile_IsNotRetriedOnceTheReadHasFailed()
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        await File.WriteAllTextAsync(path, "{}");
        AppSettingsService service = new(path);
        using FileStream locked = new(path, FileMode.Open, FileAccess.Read, FileShare.None);
        service.LoadSettings();
        Stopwatch watch = Stopwatch.StartNew();

        for (int index = 0; index < 10; index++)
        {
            service.LoadSettings();
        }

        // Three retries of 100 ms each would make 3 s
        Assert.InRange(watch.ElapsedMilliseconds, 0, 1500);
    }

    // 5. The day of a weekly schedule

    [Fact]
    public async Task WeeklySchedule_SendsTheDayOfTheChosenDate()
    {
        List<string> scripts = [];
        Mock<IPowerShellBridge> bridge = new();
        bridge.SetupGet(value => value.RepositoryRoot).Returns("C:\\Repo");
        bridge.Setup(value => value.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => scripts.Add(script))
            .ReturnsAsync(string.Empty);
        ScheduledDeploymentService service = new(bridge.Object);
        DateTime friday = new(2030, 1, 4, 9, 0, 0);

        await service.CreateScheduledDeploymentAsync("Office", friday, ScheduledTriggerType.Weekly);
        await service.CreateScheduledDeploymentAsync("Office", friday, ScheduledTriggerType.Daily);

        Assert.Contains("-DaysOfWeek 'Friday'", scripts[0], StringComparison.Ordinal);
        Assert.DoesNotContain("-DaysOfWeek", scripts[1], StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("""["Friday"]""", DayOfWeek.Friday)]
    [InlineData("[]", DayOfWeek.Monday)]
    public async Task WeeklySchedule_ShowsItsDay(string days, DayOfWeek expected)
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.SetupGet(value => value.RepositoryRoot).Returns("C:\\Repo");
        bridge.Setup(value => value.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync($$"""{"Id":"a","TriggerType":"Weekly","ScheduledTime":"2030-01-02T09:00:00","DaysOfWeek":{{days}}}""");

        ScheduledDeploymentModel model = Assert.Single(
            await new ScheduledDeploymentService(bridge.Object).GetScheduledDeploymentsAsync());

        Assert.Contains(
            System.Globalization.CultureInfo.CurrentCulture.DateTimeFormat.GetDayName(expected),
            model.ScheduledTimeDisplay,
            StringComparison.Ordinal);
        bridge.Verify(value => value.ExecuteCommandAsync(
            It.Is<string>(script => script.Contains("Options.DaysOfWeek")), It.IsAny<CancellationToken>()));
    }

    // 6. A recurring schedule whose time is past today

    [Theory]
    [InlineData(ScheduledTriggerType.Daily, 1)]
    [InlineData(ScheduledTriggerType.Weekly, 7)]
    public async Task RecurringSchedule_MovesToTheNextOccurrence(ScheduledTriggerType trigger, int step)
    {
        Mock<IScheduledDeploymentService> scheduler = new();
        SettingsViewModel viewModel = new(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            new MockPowerShellBridge(),
            scheduledDeploymentService: scheduler.Object);
        DateTime yesterday = DateTime.Today.AddDays(-1);
        viewModel.NewScheduledProfile = "Office";
        viewModel.NewScheduledTriggerType = trigger;
        viewModel.NewScheduledTime = yesterday;
        viewModel.NewScheduledTimeText = "00:00";
        viewModel.CommitScheduledTime();
        DateTime next = yesterday.AddDays(step == 1 ? 2 : 7);

        Assert.Null(viewModel.ScheduledTimeError);
        Assert.Equal(next, viewModel.NewScheduledTime.Date);

        // Back to "once": the date the user chose is shown again, and refused
        viewModel.NewScheduledTriggerType = ScheduledTriggerType.OneTime;
        Assert.Equal(yesterday, viewModel.NewScheduledTime.Date);
        Assert.Equal(Loc.ScheduledDeployment_PastTime, viewModel.ScheduledTimeError);

        viewModel.NewScheduledTriggerType = trigger;
        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        scheduler.Verify(service => service.CreateScheduledDeploymentAsync(
            "Office", next, trigger, It.IsAny<CancellationToken>()));
    }

    [Fact]
    public void RecurringSchedule_MovesTheOfferedDateOnlyWhenTheTimeIsLeftOrSaved()
    {
        SettingsViewModel page = new(
            new MockAppSettingsService(), new MockDeploymentHistoryService(), new MockPowerShellBridge());
        page.NewScheduledTriggerType = ScheduledTriggerType.Daily;
        DateTime offered = page.NewScheduledTime.Date;

        page.NewScheduledTimeText = "0:00";

        Assert.Equal(offered, page.NewScheduledTime.Date);
        Assert.Null(page.ScheduledTimeError);
        page.CommitScheduledTime();
        DateTime moved = page.NewScheduledTime.Date;
        Assert.True(moved > DateTime.Today);
        // A later time typed afterwards starts again from the offered date
        page.NewScheduledTimeText = "23:59";
        page.CommitScheduledTime();
        Assert.Equal(offered > DateTime.Today ? offered : DateTime.Today, page.NewScheduledTime.Date);
    }

    // 6. A refused elevation

    [Fact]
    public void RestartRefused_IsShownOnTheSettingsPage()
    {
        Mock<IProcessLauncher> launcher = new();
        launcher.Setup(value => value.Start(It.IsAny<ProcessStartInfo>()))
            .Throws(new System.ComponentModel.Win32Exception(1223));
        SettingsViewModel page = new(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            new MockPowerShellBridge(),
            applicationLifetimeService: new MockApplicationLifetimeService(),
            processLauncher: launcher.Object);

        page.RestartApplicationCommand.Execute(null);

        Assert.Contains(new System.ComponentModel.Win32Exception(1223).Message, page.StatusMessage, StringComparison.Ordinal);
    }

    // 7. The desktop shell

    [Theory]
    [InlineData("S-1-5-21-1", "S-1-5-21-1", "S-1-5-21-1", true)]
    [InlineData("S-1-12-1-2", "S-1-12-1-2", "S-1-5-21-1", false)]
    [InlineData("S-1-5-21-2", "S-1-5-21-1", "S-1-5-21-2", false)]
    [InlineData(null, "S-1-5-21-1", "S-1-5-21-1", false)]
    [InlineData("S-1-5-21-1", null, "S-1-5-21-1", false)]
    public void DesktopShell_ComparesIdentifiers(string? shell, string? session, string? current, bool expected)
    {
        static SecurityIdentifier? Sid(string? value) => value is null ? null : new SecurityIdentifier(value);

        Assert.Equal(expected, DesktopShell.IsDesktopUserShell(Sid(shell), Sid(session), Sid(current)));
    }

    [Fact]
    public void DesktopShell_ResolvesTheSessionUser()
    {
        using WindowsIdentity current = WindowsIdentity.GetCurrent();
        string[] name = current.Name.Split('\\');

        Assert.Equal("S-1-12-1-2", DesktopShell.ResolveSessionUser("S-1-12-1-2", null, null)?.Value);
        Assert.Equal(current.User, DesktopShell.ResolveSessionUser(null, name[0], name[1]));
        Assert.Null(DesktopShell.ResolveSessionUser(null, "zqNoDomain", "zqNoUser"));
        Assert.Null(DesktopShell.ResolveSessionUser(null, null, null));
    }

    // 7 and 10. What is running

    [Fact]
    public async Task RunningOperation_IgnoresAnUnansweredUninstallConfirmation()
    {
        TaskCompletionSource<bool> answer = new();
        Mock<IDialogService> dialog = new();
        dialog.Setup(value => value.ShowConfirmAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>()))
            .Returns(answer.Task);
        AppsViewModel apps = CreateApps(dialog.Object);
        PrerequisitesViewModel prerequisites = CreatePrerequisites(dialog.Object, new MockProcessLauncher());

        Task uninstall = apps.UninstallAppCommand.ExecuteAsync(Apps(ApplicationStatus.Installed)[0]);
        RunningOperation whileAsked = MainWindowViewModel.ResolveRunningOperation(
            apps, prerequisites, false, RunningOperation.None);
        answer.SetResult(false);
        await uninstall;

        dialog.Verify(value => value.ShowConfirmAsync(
            It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>()), Times.Once);
        Assert.Equal(RunningOperation.None, whileAsked);
    }

    [Fact]
    public async Task RunningOperation_ReportsEachKindOfWork()
    {
        Mock<IDialogService> confirming = new();
        confirming.Setup(value => value.ShowConfirmAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>()))
            .ReturnsAsync(true);
        TaskCompletionSource<Services.Coordinators.AppUninstallResult> removal = new();
        Mock<Services.Coordinators.IAppUninstallCoordinator> uninstaller = new();
        uninstaller.Setup(value => value.UninstallAsync(
                It.IsAny<IReadOnlyCollection<ApplicationModel>>(),
                It.IsAny<IProgress<Services.Coordinators.AppOperationProgress>?>(),
                It.IsAny<CancellationToken>()))
            .Returns(removal.Task);
        AppsViewModel apps = CreateApps(confirming.Object, uninstaller.Object);
        PrerequisitesViewModel prerequisites = CreatePrerequisites(
            new Mock<IDialogService>().Object, new MockProcessLauncher());
        RunningOperation Resolve(bool deploying = false, RunningOperation resumed = RunningOperation.None) =>
            MainWindowViewModel.ResolveRunningOperation(apps, prerequisites, deploying, resumed);

        Assert.Equal(RunningOperation.None, Resolve());
        Assert.Equal(RunningOperation.Install, Resolve(deploying: true));
        Assert.Equal(RunningOperation.Update, Resolve(resumed: RunningOperation.Update));
        prerequisites.IsInstalling = true;
        Assert.Equal(RunningOperation.Install, Resolve());
        apps.IsUpdating = true;
        Assert.Equal(RunningOperation.Update, Resolve());
        apps.IsUninstalling = true;
        Assert.Equal(RunningOperation.Uninstall, Resolve());

        apps.IsUninstalling = false;
        apps.IsUpdating = false;
        prerequisites.IsInstalling = false;
        // A single uninstall raises none of the batch flags
        Task uninstall = apps.UninstallAppCommand.ExecuteAsync(Apps(ApplicationStatus.Installed)[0]);
        Assert.Equal(RunningOperation.Uninstall, Resolve());
        removal.SetResult(new Services.Coordinators.AppUninstallResult(1, 1, 0, 0, WasCancelled: false));
        await uninstall;
        Assert.Equal(RunningOperation.None, Resolve());
    }

    [Fact]
    public async Task RunningOperation_IsOverWhenTheRestartIsOffered()
    {
        PrerequisitesViewModel? viewModel = null;
        bool? installingWhileAsked = null;
        Mock<IDialogService> dialog = new();
        dialog.Setup(value => value.ShowConfirmAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>()))
            .Callback(() => installingWhileAsked = viewModel!.IsInstalling)
            .ReturnsAsync(false);
        viewModel = CreatePrerequisites(dialog.Object, new MockProcessLauncher());

        await viewModel.InstallPrerequisitesCommand.ExecuteAsync(null);

        Assert.False(installingWhileAsked);
    }

    // 8. The close dialog

    [Fact]
    public void CloseGuard_DoesNotAskTwiceWhileTheDialogIsOpen()
    {
        CloseGuard? guard = null;
        int asked = 0;
        bool? second = null;
        guard = new((_, _) =>
        {
            if (++asked == 1)
            {
                second = guard!.ConfirmClose();
            }

            return true;
        })
        { Probe = () => RunningOperation.Install };

        Assert.True(guard.ConfirmClose());
        Assert.Equal(1, asked);
        Assert.False(second);
    }

    [Fact]
    public void CloseGuard_GivesTheDialogItsOwner()
    {
        object window = new();
        object? owner = null;
        CloseGuard guard = new(() => window, (found, _, _) =>
        {
            owner = found;
            return true;
        })
        { Probe = () => RunningOperation.Install };

        guard.ConfirmClose();

        Assert.Same(window, owner);
    }

    // 9 and 10. Launching

    [Fact]
    public async Task Launcher_RefusesTheShellOfAnotherAccountAndSaysWhy()
    {
        MockProcessLauncher processes = new();
        ApplicationLauncher launcher = new(
            new Mock<IApplicationCacheService>().Object, processes, () => true, () => false);
        ApplicationModel app = new() { AppId = "Vendor.Tool", Name = "zq" + Guid.NewGuid().ToString("N") };

        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => launcher.LaunchApplicationAsync(app));

        Assert.Equal(Loc.Launch_DesktopShellRefused, refusal.Message);
        Assert.Equal(0, processes.StartCallCount);
    }

    [Fact]
    public async Task Launcher_StartsAStartMenuShortcut()
    {
        using TestWorkspace workspace = new();
        ApplicationModel app = new() { AppId = "Vendor.Tool", Name = "zq" + Guid.NewGuid().ToString("N") };
        string folder = Path.Join(workspace.RootPath, "Programs", "Vendor");
        Directory.CreateDirectory(folder);
        string shortcut = Path.Join(folder, app.Name + ".lnk");
        await File.WriteAllTextAsync(shortcut, string.Empty);
        await File.WriteAllTextAsync(Path.Join(folder, "Uninstall " + app.Name + ".lnk"), string.Empty);
        MockProcessLauncher processes = new();
        ApplicationLauncher launcher = new(
            new Mock<IApplicationCacheService>().Object, processes, () => true, () => true, [workspace.RootPath]);

        Assert.True(await launcher.LaunchApplicationAsync(app));
        Assert.Equal($"\"{shortcut}\"", processes.LastStartInfo!.Arguments);
    }

    // 10. Favourites wiring

    [Fact]
    public void Favourites_RefuseACollectionTheyCannotWatch()
    {
        AppsViewModel apps = CreateApps(new Mock<IDialogService>().Object);

        Assert.NotNull(MainWindowViewModel.RequireApplicationCollection(apps.FilteredApplications.SourceCollection));
        Assert.Throws<InvalidOperationException>(
            () => MainWindowViewModel.RequireApplicationCollection(new List<ApplicationModel>()));
    }
}
