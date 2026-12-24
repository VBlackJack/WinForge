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
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

[Collection("WpfApplication")]
public sealed class ScheduleUpdateTests
{
    private const string Engine = """
        function Get-ScheduledDeployment {
            [pscustomobject]@{
                Id = '0a1b2c3d'; ProfileName = 'Base'; ScheduledTime = [datetime]'2027-01-01T09:00:00'
                TriggerType = 'Daily'; Status = 'Pending'; CreatedBy = 'me'; CreatedAt = [datetime]'2026-01-01'
                LastRunTime = $null; LastRunResult = $null; NeedsRecreation = $false; Options = @{}
                EngineOutdated = $true
            }
        }
        function Update-ScheduledDeployment {
            param($Id)
            Write-Host 'Copying the engine'
            if ($Id -ne "o'k'") { throw [System.InvalidOperationException]::new("Changed by hand: $Id") }
            [pscustomobject]@{ Id = "new-$Id" }
        }
        """;

    [Fact]
    public async Task Updating_QuotesTheIdAndGivesTheNewOne()
    {
        using TestWorkspace workspace = new();

        ScheduleUpdateResult result = await Service(workspace).UpdateScheduledDeploymentAsync("o'k'");

        Assert.Equal(new ScheduleUpdateResult("new-o'k'"), result);
    }

    [Fact]
    public async Task Updating_PassesTheWarningOfTheEngineOn()
    {
        using TestWorkspace workspace = new();
        ScheduledDeploymentService service = Service(workspace, Engine.Replace(
            "Id = \"new-$Id\"", "Id = \"new-$Id\"; UpdateWarning = 'The old one is left: é.'", StringComparison.Ordinal));

        ScheduleUpdateResult result = await service.UpdateScheduledDeploymentAsync("o'k'");

        Assert.Equal("The old one is left: é.", result.Warning);
    }

    [Fact]
    public async Task Update_WithAWarning_ShowsItInPlaceOfTheSuccess()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        scheduler.Setup(service => service.UpdateScheduledDeploymentAsync("old", It.IsAny<CancellationToken>()))
            .ReturnsAsync(new ScheduleUpdateResult("old", "The old one is left."));
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        await page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.Equal("The old one is left.", page.StatusMessage);
        Assert.True(page.IsStatusWarning);
        Assert.False(page.IsStatusSuccess);
        page.StatusMessage = "Another";
        Assert.False(page.IsStatusWarning);
    }

    [Fact]
    public async Task Updating_PassesTheRefusalOfTheEngineOn()
    {
        using TestWorkspace workspace = new();

        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => Service(workspace).UpdateScheduledDeploymentAsync("abc"));

        Assert.Equal("Changed by hand: abc", refusal.Message);
    }

    [Fact]
    public async Task Listing_ReadsThatTheEngineIsOutdated()
    {
        using TestWorkspace workspace = new();

        ScheduledDeploymentModel schedule = Assert.Single(await Service(workspace).GetScheduledDeploymentsAsync());

        Assert.True(schedule.EngineOutdated);
        Assert.True(schedule.CanUpdate);
    }

    [Fact]
    public async Task Listing_WithoutTheProperty_IsNotOutdated()
    {
        using TestWorkspace workspace = new();
        ScheduledDeploymentService service = Service(
            workspace, Engine.Replace("EngineOutdated = $true", string.Empty, StringComparison.Ordinal));

        ScheduledDeploymentModel schedule = Assert.Single(await service.GetScheduledDeploymentsAsync());

        Assert.False(schedule.EngineOutdated);
        Assert.False(schedule.CanUpdate);
        Assert.Empty(schedule.RecreationNotice);
    }

    [Theory]
    [InlineData(false, "", false, false, "")]
    [InlineData(false, "", true, true, "ScheduledDeployment_UsesOldEngine")]
    [InlineData(true, "MissingProgram", false, true, "ScheduledDeployment_MissingPowerShell")]
    [InlineData(true, "MissingProgram", true, true, "ScheduledDeployment_MissingPowerShell")]
    [InlineData(true, "Unprotected", true, false, "ScheduledDeployment_NeedsRecreation")]
    public void Model_SaysWhatCanBeUpdated(
        bool recreation, string reason, bool outdated, bool canUpdate, string notice)
    {
        ScheduledDeploymentModel schedule = new()
        {
            NeedsRecreation = recreation,
            RecreationReason = reason,
            EngineOutdated = outdated
        };

        Assert.Equal(canUpdate, schedule.CanUpdate);
        Assert.Equal(notice.Length == 0 ? string.Empty : Loc.ResourceManager.GetString(notice, Loc.Culture), schedule.RecreationNotice);
    }

    [Theory]
    [InlineData(true, "MissingProgram", "ScheduledDeployment_MissingPowerShellPast")]
    [InlineData(false, "", "")]
    public void Model_AOneTimeScheduleWhoseDateHasPassed_IsNotUpdated(bool recreation, string reason, string notice)
    {
        ScheduledDeploymentModel schedule = new()
        {
            TriggerType = ScheduledTriggerType.OneTime,
            ScheduledTime = DateTime.Now.AddDays(-1),
            NeedsRecreation = recreation,
            RecreationReason = reason,
            EngineOutdated = !recreation
        };

        Assert.False(schedule.CanUpdate);
        Assert.Equal(notice.Length == 0 ? string.Empty : Loc.ResourceManager.GetString(notice, Loc.Culture), schedule.RecreationNotice);
    }

    [Fact]
    public async Task OverlappingLoads_DoNotDoubleTheRows()
    {
        TaskCompletionSource<IReadOnlyList<ScheduledDeploymentModel>> first = new();
        TaskCompletionSource<IReadOnlyList<ScheduledDeploymentModel>> second = new();
        Mock<IScheduledDeploymentService> scheduler = Scheduler();
        scheduler.SetupSequence(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .Returns(first.Task)
            .Returns(second.Task);
        SettingsViewModel page = Page(scheduler.Object);

        Task one = page.LoadScheduledDeploymentsCommand.ExecuteAsync(null);
        Task two = page.LoadScheduledDeploymentsCommand.ExecuteAsync(null);
        first.SetResult([Sound("a")]);
        second.SetResult([Sound("a")]);
        await Task.WhenAll(one, two);

        Assert.Single(page.ScheduledDeployments);
    }

    [Fact]
    public void ALiveRegion_IsQueuedOnceUntilItIsRaised()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            TextBlock text = new();

            Assert.True(AppsView.QueueLiveRegion(text, bringIntoView: false));
            Assert.False(AppsView.QueueLiveRegion(text, bringIntoView: false));
            Pump();
            Assert.True(AppsView.QueueLiveRegion(text, bringIntoView: false));
        });
    }

    [Theory]
    [InlineData("ScheduledDeployment_MissingPowerShellPast")]
    [InlineData("ScheduledDeployment_Update")]
    [InlineData("ScheduledDeployment_UsesOldEngine")]
    [InlineData("ScheduledDeployment_MissingPowerShell")]
    [InlineData("ScheduledDeployment_ConfirmUpdateTitle")]
    [InlineData("ScheduledDeployment_ConfirmUpdate")]
    [InlineData("ScheduledDeployment_Updated")]
    [InlineData("ScheduledDeployment_UpdateError")]
    [InlineData("ScheduledDeployment_Warning_Single")]
    [InlineData("ScheduledDeployment_Warning_Multiple")]
    [InlineData("ScheduledDeployment_Warning_More")]
    public void NewTexts_ExistInBothLanguages(string name)
    {
        string? english = Loc.ResourceManager.GetString(name, CultureInfo.InvariantCulture);
        string? french = Loc.ResourceManager.GetString(name, CultureInfo.GetCultureInfo("fr"));

        Assert.False(string.IsNullOrWhiteSpace(english));
        Assert.False(string.IsNullOrWhiteSpace(french));
        Assert.NotEqual(english, french);
        Assert.Equal(english!.Contains("{0}", StringComparison.Ordinal), french!.Contains("{0}", StringComparison.Ordinal));
        Assert.NotNull(typeof(Loc).GetProperty(name));
    }

    [Fact]
    public async Task Update_ReloadsAndSelectsTheNewSchedule()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        scheduler.Setup(service => service.UpdateScheduledDeploymentAsync("old", It.IsAny<CancellationToken>()))
            .Callback(() => Listed(scheduler, Sound("other"), Sound("new")))
            .ReturnsAsync(new ScheduleUpdateResult("new"));
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        await page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.Equal("new", page.SelectedScheduledDeployment?.Id);
        Assert.Equal(Loc.ScheduledDeployment_Updated, page.StatusMessage);
        Assert.True(page.IsStatusSuccess);
        Assert.False(page.IsScheduleActionRunning);
        (string title, string message, string? confirm, string? _) = Assert.Single(dialogs.ConfirmRequests);
        Assert.Equal(Loc.ScheduledDeployment_ConfirmUpdateTitle, title);
        Assert.Equal(Loc.ScheduledDeployment_ConfirmUpdate, message);
        Assert.Equal(Loc.ScheduledDeployment_Update, confirm);
    }

    [Fact]
    public async Task Update_Refused_SaysWhyAndKeepsTheSelection()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        scheduler.Setup(service => service.UpdateScheduledDeploymentAsync("old", It.IsAny<CancellationToken>()))
            .ThrowsAsync(new InvalidOperationException("It starts in 3 minutes."));
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        await page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.Equal($"{Loc.ScheduledDeployment_UpdateError}: It starts in 3 minutes.", page.StatusMessage);
        Assert.False(page.IsStatusSuccess);
        Assert.Equal("old", page.SelectedScheduledDeployment?.Id);
        Assert.False(page.IsScheduleActionRunning);
    }

    [Fact]
    public async Task Update_Cancelled_RunsNothing()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(false);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        await page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        scheduler.Verify(
            service => service.UpdateScheduledDeploymentAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()),
            Times.Never);
        Assert.Null(page.StatusMessage);
        Assert.False(page.IsScheduleActionRunning);
    }

    [Fact]
    public async Task Update_IsOfferedOnlyForAScheduleThatCanBeUpdated()
    {
        SettingsViewModel page = Page(Scheduler(Outdated("old"), Sound("sound")).Object);
        await page.InitializeAsync();

        Assert.False(page.UpdateScheduledDeploymentCommand.CanExecute(null));
        page.SelectedScheduledDeployment = page.ScheduledDeployments[1];
        Assert.False(page.UpdateScheduledDeploymentCommand.CanExecute(null));
        Assert.True(page.RunScheduledDeploymentNowCommand.CanExecute(null));
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];
        Assert.True(page.UpdateScheduledDeploymentCommand.CanExecute(null));
    }

    [Fact]
    public async Task WhileOneCommandRuns_NoOtherStarts()
    {
        TaskCompletionSource<ScheduleUpdateResult> running = new();
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        scheduler.Setup(service => service.UpdateScheduledDeploymentAsync("old", It.IsAny<CancellationToken>()))
            .Returns(running.Task);
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        Task update = page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.True(page.IsScheduleActionRunning);
        Assert.False(page.UpdateScheduledDeploymentCommand.CanExecute(null));
        Assert.False(page.RunScheduledDeploymentNowCommand.CanExecute(null));
        Assert.False(page.RemoveScheduledDeploymentCommand.CanExecute(null));
        await page.RunScheduledDeploymentNowCommand.ExecuteAsync(null);
        await page.RemoveScheduledDeploymentCommand.ExecuteAsync(null);
        scheduler.Verify(
            service => service.StartScheduledDeploymentAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()),
            Times.Never);
        scheduler.Verify(
            service => service.RemoveScheduledDeploymentAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()),
            Times.Never);
        Assert.Single(dialogs.ConfirmRequests);

        running.SetResult(new ScheduleUpdateResult("old"));
        await update;
        Assert.True(page.RunScheduledDeploymentNowCommand.CanExecute(null));
    }

    [Fact]
    public async Task Warning_NamesWhatTheProfileCannotGet_ParentsIncluded()
    {
        Mock<IPowerShellBridge> bridge = CatalogueBridge(
            App("QuickAssist", "Store"), App("Ollama", "Winget"), App("Git", "Winget, Chocolatey"), App("Poe", "Winget, Direct"));
        bridge.Setup(value => value.GetResolvedProfileAsync("Child"))
            .ReturnsAsync(Profile("Child", "Git", "QuickAssist", "Ollama", "Poe"));
        Mock<IScheduledDeploymentService> scheduler = new();
        SettingsViewModel page = Page(scheduler.Object, bridge: bridge.Object);

        page.NewScheduledProfile = "Child";
        await page.ScheduleWarningTask;

        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.ScheduledDeployment_Warning_Multiple, 2, "QuickAssist, Ollama"),
            page.ScheduleWarning);
        scheduler.VerifyNoOtherCalls();
    }

    [Fact]
    public async Task Warning_CountsTheApplicationsItDoesNotName()
    {
        string[] ids = Enumerable.Range(1, SettingsViewModel.MaxNamedOutOfReach + 3)
            .Select(index => "App" + index.ToString(CultureInfo.InvariantCulture)).ToArray();
        Mock<IPowerShellBridge> bridge = CatalogueBridge(ids.Select(id => App(id, "Store")).ToArray());
        bridge.Setup(value => value.GetResolvedProfileAsync("Big")).ReturnsAsync(Profile("Big", ids));
        SettingsViewModel page = Page(bridge: bridge.Object);

        page.NewScheduledProfile = "Big";
        await page.ScheduleWarningTask;

        string named = string.Format(
            CultureInfo.CurrentCulture,
            Loc.ScheduledDeployment_Warning_More,
            string.Join(", ", ids.Take(SettingsViewModel.MaxNamedOutOfReach)),
            3);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.ScheduledDeployment_Warning_Multiple, ids.Length, named),
            page.ScheduleWarning);
    }

    [Theory]
    [InlineData("Git")]
    [InlineData(null)]
    public async Task Warning_SaysNothingWhenThereIsNothing(string? appId)
    {
        Mock<IPowerShellBridge> bridge = CatalogueBridge(App("Git", "Winget"));
        bridge.Setup(value => value.GetResolvedProfileAsync("Office"))
            .ReturnsAsync(Profile("Office", appId is null ? [] : [appId]));
        SettingsViewModel page = Page(bridge: bridge.Object);

        page.NewScheduledProfile = "Office";
        await page.ScheduleWarningTask;

        Assert.Null(page.ScheduleWarning);
    }

    [Fact]
    public async Task Warning_IgnoresALateAnswer()
    {
        TaskCompletionSource<DeploymentProfileModel> slow = new();
        Mock<IPowerShellBridge> bridge = CatalogueBridge(App("Old", "Store"), App("New", "Store"));
        bridge.Setup(value => value.GetResolvedProfileAsync("Slow")).Returns(slow.Task);
        bridge.Setup(value => value.GetResolvedProfileAsync("Fast")).ReturnsAsync(Profile("Fast", "New"));
        SettingsViewModel page = Page(bridge: bridge.Object);

        page.NewScheduledProfile = "Slow";
        Task late = page.ScheduleWarningTask;
        page.NewScheduledProfile = "Fast";
        await page.ScheduleWarningTask;
        slow.SetResult(Profile("Slow", "Old"));
        await late;

        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.ScheduledDeployment_Warning_Single, "New"),
            page.ScheduleWarning);
    }

    [Theory]
    [InlineData(typeof(IOException))]
    [InlineData(typeof(FileNotFoundException))]
    [InlineData(typeof(UnauthorizedAccessException))]
    [InlineData(typeof(SecurityException))]
    [InlineData(typeof(ArgumentException))]
    [InlineData(typeof(NotSupportedException))]
    [InlineData(typeof(InvalidOperationException))]
    [InlineData(typeof(JsonException))]
    [InlineData(typeof(KeyNotFoundException))]
    public async Task Warning_AnyReadFailure_ShowsNothing(Type failure)
    {
        Mock<IPowerShellBridge> bridge = CatalogueBridge(App("Old", "Store"));
        bridge.Setup(value => value.GetResolvedProfileAsync("Broken"))
            .ThrowsAsync((Exception)Activator.CreateInstance(failure)!);
        SettingsViewModel page = Page(bridge: bridge.Object);

        page.NewScheduledProfile = "Broken";
        await page.ScheduleWarningTask;

        Assert.Null(page.ScheduleWarning);
    }

    [Theory]
    [InlineData("{}")]
    [InlineData("[]")]
    [InlineData("not json")]
    [InlineData(null)]
    public async Task Warning_UnreadableList_ShowsNothing(string? content)
    {
        using TestWorkspace workspace = new();
        if (content is not null)
        {
            string config = Path.Join(workspace.RepositoryRoot, "Config");
            Directory.CreateDirectory(config);
            File.WriteAllText(Path.Join(config, ScheduleCoverage.ListFileName), content);
        }

        Mock<IPowerShellBridge> bridge = CatalogueBridge(App("Old", "Store"));
        bridge.SetupGet(value => value.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge.Setup(value => value.GetResolvedProfileAsync("Office")).ReturnsAsync(Profile("Office", "Old"));
        SettingsViewModel page = Page(bridge: bridge.Object);

        page.NewScheduledProfile = "Office";
        await page.ScheduleWarningTask;

        Assert.Null(page.ScheduleWarning);
    }

    [Theory]
    [InlineData(typeof(InvalidOperationException))]
    [InlineData(typeof(Win32Exception))]
    [InlineData(typeof(TimeoutException))]
    [InlineData(typeof(OperationCanceledException))]
    [InlineData(typeof(TaskCanceledException))]
    [InlineData(typeof(JsonException))]
    [InlineData(typeof(IOException))]
    [InlineData(typeof(UnauthorizedAccessException))]
    [InlineData(typeof(SecurityException))]
    [InlineData(typeof(ArgumentException))]
    [InlineData(typeof(NotSupportedException))]
    public async Task Update_AnyFailureOfTheCall_EndsInTheStatusText(Type failure)
    {
        Exception thrown = (Exception)Activator.CreateInstance(failure)!;
        Mock<IScheduledDeploymentService> scheduler = Scheduler(Outdated("old"));
        scheduler.Setup(service => service.UpdateScheduledDeploymentAsync("old", It.IsAny<CancellationToken>()))
            .ThrowsAsync(thrown);
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel page = Page(scheduler.Object, dialogs);
        await page.InitializeAsync();
        page.SelectedScheduledDeployment = page.ScheduledDeployments[0];

        await page.UpdateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.Equal($"{Loc.ScheduledDeployment_UpdateError}: {thrown.Message}", page.StatusMessage);
        Assert.False(page.IsScheduleActionRunning);
    }

    [Fact]
    public async Task Warning_UnreadableProfile_ShowsNothingAndLogs()
    {
        Mock<IPowerShellBridge> bridge = CatalogueBridge(App("Old", "Store"));
        bridge.Setup(value => value.GetResolvedProfileAsync("Broken"))
            .ThrowsAsync(new FileNotFoundException("gone"));
        Mock<ILoggingService> logger = new();
        Mock<ILoggerFactory> loggers = new();
        loggers.Setup(value => value.CreateLogger<SettingsViewModel>()).Returns(logger.Object);
        SettingsViewModel page = new(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            bridge.Object,
            themeService: new MockThemeService(),
            scheduledDeploymentService: new Mock<IScheduledDeploymentService>().Object,
            loggerFactory: loggers.Object);

        page.NewScheduledProfile = "Broken";
        await page.ScheduleWarningTask;

        Assert.Null(page.ScheduleWarning);
        logger.Verify(value => value.LogWarning(It.Is<string>(text => text.Contains("gone")), It.IsAny<string>()));
    }

    [Fact]
    public async Task List_NamesOnlyApplicationsOfTheCatalogue()
    {
        (List<ApplicationModel> catalogue, IReadOnlySet<string> listed) = await ShippedCatalogue();

        Assert.NotEmpty(listed);
        Assert.Empty(listed.Except(catalogue.Select(app => app.AppId), StringComparer.OrdinalIgnoreCase));
    }

    [Fact]
    public async Task List_AndTheStore_GiveTheTwentyFiveOfTheGuide()
    {
        (List<ApplicationModel> catalogue, IReadOnlySet<string> listed) = await ShippedCatalogue();

        Assert.Equal(25, catalogue.Count(app => ScheduleCoverage.IsOutOfReach(app, listed)));
    }

    [Theory]
    [InlineData("Winget", true)]
    [InlineData("Winget, Chocolatey", false)]
    [InlineData("Winget, Direct", false)]
    public void AListedApplication_CountsOnlyWithoutAnotherWay(string sources, bool outOfReach)
    {
        HashSet<string> listed = ["Poe"];

        Assert.Equal(outOfReach, ScheduleCoverage.IsOutOfReach(App("Poe", sources), listed));
    }

    [Fact]
    public void Reloading_KeepsTheChosenProfileInTheForm()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
            MockPowerShellBridge bridge = new() { AvailableProfiles = ["Base", "Office"] };
            SettingsViewModel page = Page(Scheduler().Object, bridge: bridge);
            page.InitializeAsync().GetAwaiter().GetResult();
            SettingsView view = Realize(page, 900);
            page.NewScheduledProfile = "Office";
            Pump();
            List<string?> chosen = [];
            page.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName == nameof(SettingsViewModel.NewScheduledProfile))
                {
                    chosen.Add(page.NewScheduledProfile);
                }
            };

            page.LoadScheduledDeploymentsCommand.ExecuteAsync(null).GetAwaiter().GetResult();
            Pump();

            Assert.Equal("Office", page.NewScheduledProfile);
            Assert.Empty(chosen);

            // A list that did change keeps the choice as well
            bridge.AvailableProfiles = ["Base", "Lab", "Office"];
            page.LoadScheduledDeploymentsCommand.ExecuteAsync(null).GetAwaiter().GetResult();
            Pump();

            Assert.Equal("Office", page.NewScheduledProfile);
            GC.KeepAlive(view);
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void Buttons_FitInANarrowWindow(string language)
    {
        const double width = 900;
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
            CultureInfo? previous = Loc.Culture;
            Loc.Culture = CultureInfo.GetCultureInfo(language);
            try
            {
                SettingsViewModel page = Page(Scheduler(Outdated("old")).Object);
                page.InitializeAsync().GetAwaiter().GetResult();
                SettingsView view = Realize(page, width);

                StackPanel actions = Assert.IsType<StackPanel>(view.FindName("ScheduleActions"));
                Button[] buttons = actions.Children.OfType<Button>().ToArray();
                Assert.Equal(3, buttons.Length);
                Assert.Same(view.FindName("ScheduleUpdateButton"), buttons[1]);
                Assert.All(buttons, button =>
                {
                    Rect bounds = button.TransformToAncestor((Visual)view)
                        .TransformBounds(new Rect(button.RenderSize));
                    Assert.True(bounds.Width > 0 && bounds.Left >= 0 && bounds.Right <= width, $"{bounds}");
                });
            }
            finally
            {
                Loc.Culture = previous;
            }
        });
    }

    private static SettingsView Realize(SettingsViewModel page, double width)
    {
        const double height = 900;
        const int scheduleTab = 3;
        SettingsView view = new() { DataContext = page };
        for (int pass = 0; pass < 3; pass++)
        {
            view.Measure(new Size(width, height));
            view.Arrange(new Rect(0, 0, width, height));
            view.UpdateLayout();
            Pump();
            Assert.IsType<TabControl>(((Grid)view.Content).Children[1]).SelectedIndex = scheduleTab;
        }

        return view;
    }

    private static void Pump() => Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);

    private static async Task<(List<ApplicationModel>, IReadOnlySet<string>)> ShippedCatalogue()
    {
        string root = Path.GetDirectoryName(RepositoryPathHelper.FindDirectory("Config"))!;
        Mock<IRepositoryPathService> paths = new();
        paths.SetupGet(value => value.RepositoryRoot).Returns(root);
        paths.Setup(value => value.GetPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([root, .. parts]));
        using ApplicationCacheService cache = new(paths.Object);
        ApplicationManagementServiceImpl applications = new(
            paths.Object,
            new Mock<IPowerShellExecutionService>().Object,
            cache,
            new Mock<IApplicationDetectionService>().Object,
            new Mock<IApplicationLauncher>().Object);

        return (await applications.GetAllApplicationsAsync(), await ScheduleCoverage.ReadListedAsync(root));
    }

    private static Mock<IPowerShellBridge> CatalogueBridge(params ApplicationModel[] catalogue)
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.SetupGet(value => value.RepositoryRoot)
            .Returns(Path.GetDirectoryName(RepositoryPathHelper.FindDirectory("Config"))!);
        bridge.Setup(value => value.GetAllApplicationsAsync()).ReturnsAsync([.. catalogue]);
        return bridge;
    }

    private static ApplicationModel App(string id, string sources) => new() { AppId = id, Name = id, Sources = sources };

    private static DeploymentProfileModel Profile(string name, params string[] ids) => new()
    {
        Name = name,
        Applications = new ObservableCollection<ApplicationModel>(ids.Select(id => new ApplicationModel { AppId = id }))
    };

    private static ScheduledDeploymentModel Outdated(string id) => new() { Id = id, ProfileName = "Base", EngineOutdated = true };

    private static ScheduledDeploymentModel Sound(string id) => new() { Id = id, ProfileName = "Base" };

    private static Mock<IScheduledDeploymentService> Scheduler(params ScheduledDeploymentModel[] schedules)
    {
        Mock<IScheduledDeploymentService> scheduler = new();
        scheduler.Setup(service => service.GetAvailabilityAsync(It.IsAny<CancellationToken>()))
            .ReturnsAsync(new ScheduledDeploymentAvailability(true, true));
        Listed(scheduler, schedules);
        return scheduler;
    }

    private static void Listed(Mock<IScheduledDeploymentService> scheduler, params ScheduledDeploymentModel[] schedules) =>
        scheduler.Setup(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .ReturnsAsync(schedules);

    private static SettingsViewModel Page(
        IScheduledDeploymentService? scheduler = null,
        TestDialogService? dialogs = null,
        IPowerShellBridge? bridge = null) => new(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            bridge ?? new MockPowerShellBridge(),
            themeService: new MockThemeService(),
            dialogService: dialogs ?? new TestDialogService(),
            scheduledDeploymentService: scheduler ?? new Mock<IScheduledDeploymentService>().Object);

    private static ScheduledDeploymentService Service(TestWorkspace workspace, string engine = Engine)
    {
        string modules = Path.Join(workspace.RepositoryRoot, "Modules");
        Directory.CreateDirectory(modules);
        File.WriteAllText(
            Path.Join(modules, "ScheduledDeployment.psm1"), engine, new System.Text.UTF8Encoding(true));
        PowerShellExecutionService execution = new(
            new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]));
        Mock<IPowerShellBridge> bridge = new();
        bridge.Setup(value => value.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge.Setup(value => value.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Returns<string, CancellationToken>(execution.ExecutePowerShellScriptAsync);
        return new ScheduledDeploymentService(bridge.Object);
    }
}
