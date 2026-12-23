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
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using System.Xml.Linq;
using Moq;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Models;
using WinForge.GUI.Resources;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;

using Button = System.Windows.Controls.Button;

namespace WinForge.GUI.Tests;

/// <summary>
/// What the application list, the logs, the schedule and the prerequisites show.
/// </summary>
[Collection("WpfApplication")]
public sealed class ListAndSettingsScreenTests
{
    private static readonly string[] OptionalColumns = ["CurrentVersion", "Sources", "LogOutput"];

    [Fact]
    public void Columns_OldFalseValuesStayShown_AndANewChoiceIsKept()
    {
        using TestWorkspace workspace = new();
        string path = Path.Combine(workspace.RootPath, "settings.json");
        File.WriteAllText(path,
            """{"appsShowVersionColumn": false, "appsShowSourcesColumn": false, "appsShowLogsColumn": false}""");

        AppsViewModel first = CreateApps(new AppSettingsService(path), Paths(workspace.RootPath));
        Assert.True(first.ShowVersionColumn);
        Assert.True(first.ShowSourcesColumn);
        Assert.True(first.ShowLogsColumn);

        first.ShowSourcesColumn = false;

        AppsViewModel second = CreateApps(new AppSettingsService(path), Paths(workspace.RootPath));
        Assert.False(second.ShowSourcesColumn);
        Assert.True(second.ShowVersionColumn);

        second.ResetColumnsToDefaultsCommand.Execute(null);

        Assert.True(CreateApps(new AppSettingsService(path), Paths(workspace.RootPath)).ShowSourcesColumn);
    }

    [Fact]
    public void Columns_DisappearFromTheRealGrid()
    {
        RunWithResources(() =>
        {
            using TestWorkspace workspace = new();
            AppsViewModel viewModel = CreateApps(new MockAppSettingsService(), Paths(workspace.RootPath));
            AppsView view = new() { DataContext = viewModel };
            DataGrid grid = (DataGrid)view.FindName("ApplicationsDataGrid");
            DataGridColumn[] columns = OptionalColumns
                .Select(name => grid.Columns.Single(column => column.SortMemberPath == name))
                .ToArray();
            Pump();
            Assert.All(columns, column => Assert.Equal(Visibility.Visible, column.Visibility));

            viewModel.ShowVersionColumn = false;
            viewModel.ShowSourcesColumn = false;
            viewModel.ShowLogsColumn = false;
            Pump();

            Assert.All(columns, column => Assert.Equal(Visibility.Collapsed, column.Visibility));
        });
    }

    [Fact]
    public void PreviewProgress_IsShownWhileThePlanIsPreparedOnly()
    {
        RunWithResources(() =>
        {
            using TestWorkspace workspace = new();
            TaskCompletionSource<string> held = new();
            TaskCompletionSource dialogClosed = new();
            Mock<IPowerShellBridge> bridge = new();
            bridge.Setup(x => x.ExecuteCommandAsync(It.IsAny<string>())).Returns(held.Task);
            bridge.Setup(x => x.GetAllApplicationsAsync())
                .Returns(new MockPowerShellBridge().GetAllApplicationsAsync());
            Mock<IDialogService> dialogs = new();
            dialogs.Setup(x => x.ShowInfoAsync(It.IsAny<string>(), It.IsAny<string>())).Returns(dialogClosed.Task);
            AppsViewModel viewModel = CreateApps(
                new MockAppSettingsService(), Paths(workspace.RootPath), dialogs.Object, bridge: bridge.Object);
            viewModel.InitializeAsync().GetAwaiter().GetResult();
            AppsView view = new() { DataContext = viewModel };
            FrameworkElement progress = (FrameworkElement)view.FindName("PreviewProgress");
            Button button = LogicalDescendants(view).OfType<Button>()
                .Single(candidate => AutomationProperties.GetAutomationId(candidate) == "PreviewSelected");
            FrameworkElement buttons = (FrameworkElement)button.Parent;
            const int NarrowContentWidth = 607;

            Rect Layout()
            {
                view.Measure(new Size(NarrowContentWidth, 2000));
                view.Arrange(new Rect(0, 0, NarrowContentWidth, 2000));
                view.UpdateLayout();
                Pump();
                return buttons.TransformToAncestor(view).TransformBounds(new Rect(buttons.RenderSize));
            }

            // Nothing is ticked: the request is refused, nothing is prepared
            viewModel.SelectNoneCommand.Execute(null);
            Task refused = viewModel.PreviewSelectedCommand.ExecuteAsync(null);
            Pump();
            Assert.False(refused.IsCompleted);
            Assert.False(viewModel.IsPreparingPreview);
            dialogClosed.SetResult();

            viewModel.SelectAllCommand.Execute(null);
            Rect before = Layout();
            Assert.Equal(Visibility.Collapsed, progress.Visibility);

            Task preview = viewModel.PreviewSelectedCommand.ExecuteAsync(null);

            Rect during = Layout();
            Assert.False(preview.IsCompleted);
            Assert.Equal(Visibility.Visible, progress.Visibility);
            Assert.Equal(before, during);
        });
    }

    [Fact]
    public void PreviewProgress_IsOverOnceTheResultIsShown()
    {
        // The result dialog builds a view: the whole run needs the UI thread
        RunWithResources(() =>
        {
            using TestWorkspace workspace = new();
            Mock<IPowerShellBridge> bridge = new();
            bridge.Setup(x => x.ExecuteCommandAsync(It.IsAny<string>())).ReturnsAsync("{\"Items\":[]}");
            bridge.Setup(x => x.GetAllApplicationsAsync())
                .Returns(new MockPowerShellBridge().GetAllApplicationsAsync());
            Mock<IDialogService> dialogs = new();
            AppsViewModel viewModel = CreateApps(
                new MockAppSettingsService(), Paths(workspace.RootPath), dialogs.Object, bridge: bridge.Object);
            viewModel.InitializeAsync().GetAwaiter().GetResult();
            viewModel.SelectAllCommand.Execute(null);
            bool? preparingWhileShown = null;
            dialogs.Setup(x => x.ShowContentAsync(It.IsAny<string>(), It.IsAny<object>(), It.IsAny<string?>()))
                .Callback(() => preparingWhileShown = viewModel.IsPreparingPreview)
                .Returns(Task.CompletedTask);

            viewModel.PreviewSelectedCommand.ExecuteAsync(null).GetAwaiter().GetResult();

            Assert.False(preparingWhileShown);
        });
    }

    [Theory]
    [InlineData(null)]
    [InlineData("notes.txt")]
    public async Task History_WithoutARecord_SaysSoAndOpensNoPicker(string? otherFile)
    {
        using TestWorkspace workspace = new();
        if (otherFile is not null)
        {
            Directory.CreateDirectory(Path.Combine(workspace.RootPath, "state"));
            File.WriteAllText(Path.Combine(workspace.RootPath, "state", otherFile), string.Empty);
        }
        Mock<IDialogService> dialogs = new();
        TestFileDialogService files = new();
        AppsViewModel viewModel = CreateApps(new MockAppSettingsService(), Paths(workspace.RootPath), dialogs.Object, files);

        await viewModel.ReviewDeploymentCommand.ExecuteAsync(null);

        Assert.Empty(files.OpenOptions);
        string expected = string.Format(CultureInfo.CurrentCulture, LocalizationProvider.Instance["Preflight_NoHistory"], 14);
        Assert.Contains("14", expected, StringComparison.Ordinal);
        dialogs.Verify(x => x.ShowInfoAsync(It.IsAny<string>(), expected));
    }

    [Fact]
    public async Task History_WithARecord_OpensThePickerThere()
    {
        using TestWorkspace workspace = new();
        string state = Path.Combine(workspace.RootPath, "state");
        Directory.CreateDirectory(state);
        File.WriteAllText(Path.Combine(state, "batch.json"), "{}");
        TestFileDialogService files = new();
        AppsViewModel viewModel = CreateApps(new MockAppSettingsService(), Paths(workspace.RootPath), files: files);

        await viewModel.ReviewDeploymentCommand.ExecuteAsync(null);

        Assert.Equal(state, Assert.Single(files.OpenOptions).InitialDirectory);
    }

    [Fact]
    public void LogDate_FollowsTheCurrentCulture()
    {
        RunWithResources(() =>
        {
            CultureInfo previous = CultureInfo.CurrentCulture;
            try
            {
                CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("fr-FR");
                LogsView view = new();
                Binding date = LogicalDescendants(view).OfType<DataGrid>()
                    .SelectMany(grid => grid.Columns).OfType<DataGridTextColumn>()
                    .Select(column => (Binding)column.Binding)
                    .Single(binding => binding.Path.Path == "LastModified");

                Assert.Equal("fr-FR", date.ConverterCulture?.Name);
            }
            finally
            {
                CultureInfo.CurrentCulture = previous;
            }
        });
    }

    [Fact]
    public void TriggerTypes_AreWordedForTheListTheKeyboardAndTheScreenReader()
    {
        RunWithResources(() =>
        {
            using TestWorkspace workspace = new();
            SettingsViewModel viewModel = new(
                new MockAppSettingsService(),
                new MockDeploymentHistoryService(),
                new MockPowerShellBridge(),
                pathService: Paths(workspace.RootPath),
                scheduledDeploymentService: new Mock<IScheduledDeploymentService>().Object);
            SettingsView view = new() { DataContext = viewModel };
            ComboBox box = (ComboBox)view.FindName("TriggerTypeBox");
            Pump();

            Assert.Equal(Enum.GetValues<ScheduledTriggerType>(), viewModel.AvailableTriggerTypes.Select(option => option.Value));
            foreach (ScheduledTriggerOption option in viewModel.AvailableTriggerTypes)
            {
                viewModel.NewScheduledTriggerType = option.Value;
                Pump();

                // Text is what letter selection searches, ToString is what a screen reader says
                Assert.Equal(option.Text, box.Text);
                Assert.Equal(option.Text, option.ToString());
                Assert.NotEqual(option.Value.ToString(), option.Text);
                Assert.False(option.Text.EndsWith(" at", StringComparison.Ordinal));
            }
        });
    }

    [Theory]
    [InlineData("en", "Daily", "Weekly")]
    [InlineData("fr", "Quotidien", "Hebdomadaire")]
    public void TriggerTypes_InTheList_AreWholeWords(string language, string daily, string weekly)
    {
        CultureInfo culture = CultureInfo.GetCultureInfo(language);
        Assert.Equal(daily, Resources.Resources.ResourceManager.GetString("ScheduledDeployment_Type_Daily", culture));
        Assert.Equal(weekly, Resources.Resources.ResourceManager.GetString("ScheduledDeployment_Type_Weekly", culture));
    }

    [Fact]
    public void DescriptionAndInstallNotes_StayUnderTheName()
    {
        RunWithResources(() =>
        {
            XElement[] texts = AppsListHonestyTests.AppsViewXaml().Descendants()
                .Where(element => (string?)element.Attribute("Text") is "{Binding Description}" or "{Binding InstallNotes}"
                    && (string?)element.Attribute("MaxWidth") == "350")
                .ToArray();

            Assert.Equal(2, texts.Length);
            Assert.All(texts, text => Assert.Equal("Left", (string?)text.Attribute("HorizontalAlignment")));
        });
    }

    [Theory]
    [InlineData("Preflight_Title", "Aper\u00e7u du plan")]
    [InlineData("ScheduledDeployment_OneTime", "Une seule fois")]
    public void FrenchText_SaysWhatTheControlDoes(string key, string expected)
    {
        Assert.Equal(expected,
            Resources.Resources.ResourceManager.GetString(key, CultureInfo.GetCultureInfo("fr")));
    }

    [Theory]
    [InlineData("2, 2, 0, 0", "2.2.0.0")]
    [InlineData("13, 791, 0, 6304", "13.791.0.6304")]
    [InlineData("1,5", "1.5")]
    [InlineData("2.2.0", "2.2.0")]
    [InlineData("1, 2 beta", "1, 2 beta")]
    [InlineData("10 1", "10 1")]
    public void CommaVersions_AreWrittenWithDots(string raw, string expected)
    {
        Assert.Equal(expected, RegistryDetectionService.NormalizeVersion(raw));
        Assert.Equal(expected, RegistryDetectionService.ChooseVersion(raw, null));
        Assert.Equal(expected, RegistryDetectionService.ChooseVersion(" ", raw));
    }

    [Fact]
    public void CommaVersions_CompareOnceNormalised()
    {
        Assert.Equal(-1, VersionServiceImpl.CompareVersions(
            RegistryDetectionService.NormalizeVersion("13, 791, 0, 6304"), "13.800"));
    }

    [Theory]
    [InlineData(true, true, false, false, false)]
    [InlineData(false, true, false, false, true)]
    [InlineData(true, false, false, false, true)]
    [InlineData(true, true, true, false, true)]
    [InlineData(true, true, false, true, true)]
    public void InstallTools_IsOffOnlyWhenBothToolsAreThere(
        bool powerShell, bool chocolatey, bool refused, bool checkFailed, bool expected)
    {
        PrerequisitesViewModel viewModel = new(new MockPowerShellBridge(), new MockDialogServiceForPrerequisites());
        Assert.True(viewModel.InstallPrerequisitesCommand.CanExecute(null));
        int changes = 0;
        viewModel.InstallPrerequisitesCommand.CanExecuteChanged += (_, _) => changes++;

        viewModel.Status = new PrerequisitesStatus
        {
            PowerShell7Installed = powerShell,
            ChocolateyInstalled = chocolatey,
            ChocolateyRefusal = refused ? "refused" : null,
            CheckFailed = checkFailed
        };

        Assert.Equal(expected, viewModel.InstallPrerequisitesCommand.CanExecute(null));
        Assert.Equal(1, changes);
    }

    // Bindings set up while the view loads stay pending until the dispatcher runs.
    private static void Pump() =>
        Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);

    private static IRepositoryPathService Paths(string root)
    {
        Mock<IRepositoryPathService> paths = new();
        paths.SetupGet(x => x.RepositoryRoot).Returns(root);
        paths.Setup(x => x.GetUserDataPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Combine([root, .. parts]));
        return paths.Object;
    }

    private static AppsViewModel CreateApps(
        IAppSettingsService settings,
        IRepositoryPathService paths,
        IDialogService? dialogs = null,
        IFileDialogService? files = null,
        IPowerShellBridge? bridge = null)
    {
        AppsViewModel viewModel = new(
            bridge ?? new MockPowerShellBridge(),
            settings,
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new TestAppInstallationCoordinator(),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            dialogs ?? new TestDialogService(),
            files ?? new TestFileDialogService(),
            pathService: paths);
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    private static IEnumerable<DependencyObject> LogicalDescendants(DependencyObject parent)
    {
        foreach (DependencyObject child in LogicalTreeHelper.GetChildren(parent).OfType<DependencyObject>())
        {
            yield return child;
            foreach (DependencyObject nested in LogicalDescendants(child))
            {
                yield return nested;
            }
        }
    }

    private static void RunWithResources(Action test)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
            test();
        });
    }
}
