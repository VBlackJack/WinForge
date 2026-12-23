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
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Threading;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;

namespace WinForge.GUI.Tests;

/// <summary>
/// What stays readable and reachable when the window is narrow.
/// </summary>
[Collection("WpfApplication")]
public sealed class NarrowWindowTests
{
    // Window width minus the 229 px of the navigation pane: a window of 900.
    private const int NarrowViewWidth = 671;
    // A window of 1680.
    private const int WideViewWidth = 1451;
    private const int PagePadding = 32;
    // What the page gets of a window of 640, its smallest height.
    private const int NarrowViewHeight = 579;
    private const int ApplicationRowHeight = 56;
    private const double Tolerance = 0.5;

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void LogFilters_StayInsideTheCard(string language)
    {
        const int CardInset = 17;
        RunInLanguage(language, _ =>
        {
            LogsView view = new();
            Layout(view);

            Wpf.Ui.Controls.TextBox search = Assert.Single(Descendants(view).OfType<Wpf.Ui.Controls.TextBox>());
            for (DependencyObject? parent = VisualTreeHelper.GetParent(search);
                parent is not null;
                parent = VisualTreeHelper.GetParent(parent))
            {
                Assert.IsNotType<ScrollViewer>(parent);
            }

            Grid bar = (Grid)VisualTreeHelper.GetParent(search);
            FrameworkElement[] controls = bar.Children.OfType<FrameworkElement>().Skip(1).ToArray();
            Assert.Equal(4, controls.Length);
            Assert.All(controls, control =>
            {
                double right = Bounds(control, view).Right;
                Assert.True(right <= NarrowViewWidth - PagePadding - CardInset + Tolerance,
                    $"{control.GetType().Name} ends at {right}");
            });
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void LogSearch_KeepsItsWidth_WithAChosenDate(string language)
    {
        const int CardInset = 17;
        RunInLanguage(language, culture =>
        {
            // A date picker writes its date in the regional format of the thread.
            CultureInfo previous = CultureInfo.CurrentCulture;
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo(culture.Name == "fr" ? "fr-FR" : "en-US");
            try
            {
                LogsView view = new();
                Layout(view);
                Wpf.Ui.Controls.TextBox search = Assert.Single(Descendants(view).OfType<Wpf.Ui.Controls.TextBox>());
                double withoutDate = search.ActualWidth;
                DatePicker picker = Assert.Single(Descendants(view).OfType<DatePicker>());

                // A long month and day name in the long format of both languages.
                picker.SelectedDate = new DateTime(2026, 9, 30);
                Layout(view);

                Assert.Equal(withoutDate, search.ActualWidth, Tolerance);
                Grid bar = (Grid)VisualTreeHelper.GetParent(search);
                Assert.All(bar.Children.OfType<FrameworkElement>().Skip(1), control =>
                {
                    double right = Bounds(control, view).Right;
                    Assert.True(right <= NarrowViewWidth - PagePadding - CardInset + Tolerance,
                        $"{control.GetType().Name} ends at {right}");
                });
            }
            finally
            {
                CultureInfo.CurrentCulture = previous;
            }
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void ApplicationList_KeepsAWholeRow_WithAProfileApplied(string language)
    {
        RunInLanguage(language, culture =>
        {
            using TestWorkspace workspace = new();
            AppsViewModel viewModel = Applications(workspace);
            AppsView view = new() { DataContext = viewModel };
            ApplyFirstProfile(view, viewModel);
            Layout(view, NarrowViewHeight);

            foreach (string key in new[] { "Apps_ClearProfile", "Apps_UpdateProfile", "Apps_SaveProfile" })
            {
                string name = Resources.Resources.ResourceManager.GetString(key, culture)!;
                Assert.True(IsShown(Assert.Single(
                    Descendants(view).OfType<Wpf.Ui.Controls.Button>(),
                    button => System.Windows.Automation.AutomationProperties.GetName(button) == name)), name);
            }

            Assert.True(IsShown(ProfileBadge(view, culture)), "The profile badge is not shown");

            DataGrid grid = (DataGrid)view.FindName("ApplicationsDataGrid");
            DataGridColumnHeadersPresenter header =
                Assert.Single(Descendants(grid).OfType<DataGridColumnHeadersPresenter>());
            Assert.True(header.ActualHeight > 0 && Bounds(header, grid).Bottom <= grid.ActualHeight + Tolerance,
                $"Header of {header.ActualHeight} in a list of {grid.ActualHeight}");

            ScrollContentPresenter rows = Assert.Single(
                Descendants(grid).OfType<ScrollContentPresenter>(),
                presenter => Descendants(presenter).OfType<DataGridRow>().Any());
            DataGridRow first = Descendants(rows).OfType<DataGridRow>().First();
            Assert.True(first.ActualHeight >= ApplicationRowHeight, $"A row of {first.ActualHeight}");
            Assert.True(Bounds(first, rows).Bottom <= rows.ActualHeight + Tolerance,
                $"The first row ends at {Bounds(first, rows).Bottom}, the rows have {rows.ActualHeight}");
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void ProfileBadge_KeepsItsWidth_WhateverTheCount(string language)
    {
        RunInLanguage(language, culture =>
        {
            using TestWorkspace workspace = new();
            AppsViewModel viewModel = Applications(workspace);
            AppsView view = new() { DataContext = viewModel };
            ApplyFirstProfile(view, viewModel);

            List<double> widths = [];
            foreach (int count in new[] { 9, 10, 99, 100 })
            {
                viewModel.SelectedCount = count;
                Layout(view, NarrowViewHeight);
                widths.Add(ProfileBadge(view, culture).ActualWidth);
            }

            Assert.True(widths[0] > 0);
            Assert.All(widths, width => Assert.Equal(widths[0], width, Tolerance));
        });
    }

    [Fact]
    public void LogSearchHint_IsNotCut()
    {
        RunInLanguage("fr", culture =>
        {
            LogsView view = new();
            Layout(view);
            Wpf.Ui.Controls.TextBox search = Assert.Single(Descendants(view).OfType<Wpf.Ui.Controls.TextBox>());
            string hint = Resources.Resources.ResourceManager.GetString("Logs_SearchPlaceholder", culture)!;
            TextBlock text = Assert.Single(
                Descendants(search).OfType<TextBlock>(), block => block.Text == hint);

            double right = Bounds(text, search).Right;

            Assert.True(right <= search.ActualWidth + Tolerance, $"Hint ends at {right} of {search.ActualWidth}");
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void ProfileActions_StayInsideTheCard(string language)
    {
        const int CardInset = 16;
        RunInLanguage(language, culture =>
        {
            AppsView view = new();
            Layout(view);

            foreach (string key in new[] { "Apps_ClearProfile", "Apps_UpdateProfile", "Apps_SaveProfile" })
            {
                string name = Resources.Resources.ResourceManager.GetString(key, culture)!;
                Wpf.Ui.Controls.Button button = Assert.Single(
                    Descendants(view).OfType<Wpf.Ui.Controls.Button>(),
                    candidate => System.Windows.Automation.AutomationProperties.GetName(candidate) == name);
                Rect bounds = Bounds(button, view);
                Assert.True(IsShown(button) && bounds.Width > 0, $"{name} is not shown");
                Assert.True(bounds.Right <= NarrowViewWidth - PagePadding - CardInset + Tolerance,
                    $"{name} ends at {bounds.Right}");
            }
        });
    }

    [Theory]
    [InlineData("Prerequisites")]
    [InlineData("Logs")]
    [InlineData("Dashboard")]
    public void Subtitles_EndBeforeTheButtons(string page)
    {
        RunInLanguage("fr", culture =>
        {
            if (page == "Dashboard")
            {
                DashboardViewModel viewModel = Dashboard();
                viewModel.CurrentState = DashboardState.NeedPrereqs;
                DashboardView dashboard = new() { DataContext = viewModel };
                Layout(dashboard);
                TextBlock sentence = Text(dashboard, viewModel.HeroSubtitle);
                double end = Bounds(sentence, dashboard).Right;
                double badge = Bounds(Text(dashboard, "WinForge"), dashboard).Left;
                Assert.True(end <= badge + Tolerance, $"The sentence ends at {end}, the badge starts at {badge}");
                return;
            }

            bool logs = page == "Logs";
            UserControl view = logs ? new LogsView() : new PrerequisitesView();
            string key = logs ? "Logs_Subtitle" : "Prerequisites_PageDescription";
            string firstButton = logs ? "Logs_Refresh" : "Prerequisites_Check";
            Layout(view);
            TextBlock subtitle = Text(view, Resources.Resources.ResourceManager.GetString(key, culture)!);
            string label = Resources.Resources.ResourceManager.GetString(firstButton, culture)!;
            Wpf.Ui.Controls.Button button = Descendants(view).OfType<Wpf.Ui.Controls.Button>()
                .First(candidate => Descendants(candidate).OfType<TextBlock>().Any(text => text.Text == label));

            double right = Bounds(subtitle, view).Right;
            double left = Bounds(button, view).Left;
            Assert.True(right <= left + Tolerance, $"{key} ends at {right}, the button starts at {left}");
        });
    }

    [Fact]
    public void SystemValues_AreNotCut()
    {
        const string Computer = "DESKTOP-ABC1234";
        const string Windows = "Windows Server 2025 Datacenter (24H2)";
        const string Shell = "PowerShell 7.6.11";
        RunInLanguage("en", _ =>
        {
            DashboardViewModel viewModel = Dashboard();
            viewModel.Hostname = Computer;
            viewModel.OSName = Windows;
            viewModel.PowerShellVersion = Shell;
            DashboardView view = new() { DataContext = viewModel };
            Layout(view);

            // A cut value keeps its full width: compare it with the room its grid cell was given.
            foreach (string value in new[] { Computer, Windows, Shell })
            {
                TextBlock text = Text(view, value);
                FrameworkElement cell = text;
                while (VisualTreeHelper.GetParent(cell) is not Grid)
                {
                    cell = (FrameworkElement)VisualTreeHelper.GetParent(cell);
                }

                Visual grid = (Visual)VisualTreeHelper.GetParent(cell);
                double room = LayoutInformation.GetLayoutSlot(cell).Right - cell.Margin.Right;
                double right = Bounds(text, grid).Right;
                Assert.True(right <= room + Tolerance, $"{value} ends at {right}, its cell at {room}");
            }
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void CatalogBar_StaysInsideThePage(string language)
    {
        const int BarInset = 16;
        RunInLanguage(language, culture =>
        {
            AppCatalogViewModel viewModel = Catalog();
            AppCatalogView view = new() { DataContext = viewModel };
            viewModel.SelectedApplication = viewModel.Applications[0];
            Layout(view);

            List<FrameworkElement> controls =
            [
                Assert.Single(Descendants(view).OfType<Wpf.Ui.Controls.TextBox>()),
                Assert.Single(Descendants(view).OfType<ComboBox>()),
            ];
            foreach (string key in new[] { "AppCatalog_Edit", "AppCatalog_Duplicate", "AppCatalog_Delete" })
            {
                string name = Resources.Resources.ResourceManager.GetString(key, culture)!;
                controls.Add(Assert.Single(
                    Descendants(view).OfType<Wpf.Ui.Controls.Button>(),
                    button => System.Windows.Automation.AutomationProperties.GetName(button) == name));
            }

            Assert.All(controls, control =>
            {
                for (DependencyObject? parent = VisualTreeHelper.GetParent(control);
                    parent is not null;
                    parent = VisualTreeHelper.GetParent(parent))
                {
                    Assert.IsNotType<ScrollViewer>(parent);
                }

                Rect bounds = Bounds(control, view);
                Assert.True(IsShown(control) && bounds.Width > 0, $"{control.GetType().Name} is not shown");
                Assert.True(bounds.Right <= NarrowViewWidth - BarInset + Tolerance,
                    $"{control.GetType().Name} ends at {bounds.Right}");
            });
        });
    }

    [Theory]
    [InlineData(NarrowViewWidth)]
    [InlineData(WideViewWidth)]
    public void CatalogSelection_DoesNotMoveTheList(int width)
    {
        RunInLanguage("en", culture =>
        {
            AppCatalogViewModel viewModel = Catalog();
            AppCatalogView view = new() { DataContext = viewModel };
            Layout(view, width: width);
            DataGrid grid = Assert.Single(Descendants(view).OfType<DataGrid>());
            double withoutSelection = Bounds(grid, view).Top;

            List<Wpf.Ui.Controls.Button> actions = [];
            foreach (string key in new[] { "AppCatalog_Edit", "AppCatalog_Duplicate", "AppCatalog_Delete" })
            {
                string name = Resources.Resources.ResourceManager.GetString(key, culture)!;
                actions.Add(Assert.Single(
                    Descendants(view).OfType<Wpf.Ui.Controls.Button>(),
                    button => System.Windows.Automation.AutomationProperties.GetName(button) == name));
            }

            Assert.All(actions, action => Assert.False(IsShown(action),
                $"{System.Windows.Automation.AutomationProperties.GetName(action)} is shown without a selection"));

            viewModel.SelectedApplication = viewModel.Applications[0];
            Layout(view, width: width);

            Assert.All(actions, action => Assert.True(IsShown(action),
                $"{System.Windows.Automation.AutomationProperties.GetName(action)} is not shown with a selection"));
            Assert.Equal(withoutSelection, Bounds(grid, view).Top, Tolerance);
        });
    }

    [Fact]
    public void CatalogSearch_DoesNotMoveTheListWhileTyping()
    {
        const int MediumViewWidth = 871;
        RunInLanguage("fr", _ =>
        {
            // Without a view model the delayed search does not start.
            AppCatalogView view = new();
            Layout(view, width: MediumViewWidth);
            DataGrid grid = Assert.Single(Descendants(view).OfType<DataGrid>());
            double empty = Bounds(grid, view).Top;

            Wpf.Ui.Controls.TextBox search = Assert.Single(Descendants(view).OfType<Wpf.Ui.Controls.TextBox>());
            search.Text = new string('W', 60);
            Layout(view, width: MediumViewWidth);

            Assert.Equal(empty, Bounds(grid, view).Top, Tolerance);
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void CatalogEmptyList_ShowsItsWholeSentence(string language)
    {
        RunInLanguage(language, _ =>
        {
            AppCatalogViewModel viewModel = Catalog();
            AppCatalogView view = new() { DataContext = viewModel };
            // A category that no application has: the list is empty with a filter on.
            viewModel.SelectedCategory = "NoSuchCategory";
            AssertWholeSentence(view, viewModel.EmptyStateMessage);

            // The sentence of a database without any application.
            viewModel.TotalCount = 0;
            AssertWholeSentence(view, viewModel.EmptyStateMessage);
        });
    }

    private static void AssertWholeSentence(AppCatalogView view, string sentence)
    {
        Layout(view, NarrowViewHeight);
        DataGrid grid = Assert.Single(Descendants(view).OfType<DataGrid>());
        TextBlock text = Text(view, sentence);
        Rect list = Bounds(grid, view);
        Rect bounds = Bounds(text, view);
        Assert.True(bounds.Left >= list.Left - Tolerance && bounds.Right <= list.Right + Tolerance,
            $"The sentence goes from {bounds.Left} to {bounds.Right}, the list from {list.Left} to {list.Right}");

        // A cut line keeps the height of one line: compare with the room the sentence needs on one line.
        TextBlock line = new()
        {
            Text = sentence,
            FontFamily = text.FontFamily,
            FontSize = text.FontSize,
            FontWeight = text.FontWeight,
        };
        line.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        Assert.True(
            line.DesiredSize.Width <= text.ActualWidth + Tolerance
                || text.ActualHeight >= (2 * line.DesiredSize.Height) - Tolerance,
            $"A sentence of {line.DesiredSize.Width} in {text.ActualWidth}, {text.ActualHeight} high");
    }

    private static AppCatalogViewModel Catalog()
    {
        AppCatalogViewModel viewModel = new(
            new MockApplicationDatabaseService(),
            new MockUndoService(),
            new MockPackageVerificationService(),
            new TestApplicationEditorDialogService(),
            new TestDialogService(),
            new TestFileDialogService());
        viewModel.LoadApplicationsCommand.ExecuteAsync(null).GetAwaiter().GetResult();
        Assert.NotEmpty(viewModel.Applications);
        return viewModel;
    }

    private static AppsViewModel Applications(TestWorkspace workspace)
    {
        Mock<IRepositoryPathService> paths = new();
        paths.SetupGet(x => x.RepositoryRoot).Returns(workspace.RootPath);
        paths.Setup(x => x.GetUserDataPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([workspace.RootPath, .. parts]));
        AppsViewModel viewModel = new(
            new MockPowerShellBridge(),
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new TestAppInstallationCoordinator(),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            new TestDialogService(),
            new TestFileDialogService(),
            pathService: paths.Object);
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        viewModel.InitializeAsync().GetAwaiter().GetResult();
        return viewModel;
    }

    // The profile list of the view binds on the first layout: a profile set before it would be dropped.
    private static void ApplyFirstProfile(AppsView view, AppsViewModel viewModel)
    {
        Layout(view, NarrowViewHeight);
        // With applications already ticked, the profile would first ask whether to replace them.
        viewModel.SelectNoneCommand.Execute(null);
        viewModel.SelectedProfile = viewModel.AvailableProfiles[0];
        Assert.True(viewModel.HasProfileApplied);
    }

    // The badge is the only border around the text that says how many applications are selected.
    private static Border ProfileBadge(AppsView view, CultureInfo culture)
    {
        string label = Resources.Resources.ResourceManager.GetString("Apps_AppsSelected", culture)!;
        WrapPanel bar = (WrapPanel)view.FindName("ProfileBar");
        return Assert.Single(
            bar.Children.OfType<Border>(),
            border => Descendants(border).OfType<TextBlock>()
                .Any(text => new System.Windows.Documents.TextRange(text.ContentStart, text.ContentEnd)
                    .Text.Contains(label, StringComparison.Ordinal)));
    }

    private static DashboardViewModel Dashboard() => new(
        new Mock<IPowerShellBridge>().Object,
        new MockDashboardHistoryService(),
        new MockDashboardAppSettingsService());

    private static TextBlock Text(DependencyObject parent, string value) => Assert.Single(
        Descendants(parent).OfType<TextBlock>(), text => text.Text == value && IsShown(text));

    // IsVisible stays false without a window: read the Visibility of the element and of its parents.
    private static bool IsShown(DependencyObject? element)
    {
        for (DependencyObject? current = element; current is not null; current = VisualTreeHelper.GetParent(current))
        {
            if (current is UIElement { Visibility: not Visibility.Visible })
            {
                return false;
            }
        }

        return true;
    }

    private static Rect Bounds(FrameworkElement element, Visual ancestor) =>
        element.TransformToAncestor(ancestor).TransformBounds(new Rect(element.RenderSize));

    private static void Layout(FrameworkElement view, int height = 2000, int width = NarrowViewWidth)
    {
        for (int pass = 0; pass < 2; pass++)
        {
            view.Measure(new Size(width, height));
            view.Arrange(new Rect(0, 0, width, height));
            view.UpdateLayout();
            Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
        }
    }

    private static IEnumerable<DependencyObject> Descendants(DependencyObject parent)
    {
        for (int index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            DependencyObject child = VisualTreeHelper.GetChild(parent, index);
            yield return child;
            foreach (DependencyObject nested in Descendants(child))
            {
                yield return nested;
            }
        }
    }

    private static void RunInLanguage(string language, Action<CultureInfo> test)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
            CultureInfo previous = CultureInfo.CurrentUICulture;
            CultureInfo culture = CultureInfo.GetCultureInfo(language);
            CultureInfo? previousResources = Resources.Resources.Culture;
            CultureInfo.CurrentUICulture = culture;
            // XAML text follows Resources.Culture, which earlier tests leave set. This collection runs alone.
            Resources.Resources.Culture = culture;
            try
            {
                test(culture);
            }
            finally
            {
                CultureInfo.CurrentUICulture = previous;
                Resources.Resources.Culture = previousResources;
            }
        });
    }
}
