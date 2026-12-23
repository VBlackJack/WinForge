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

using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Media;
using System.Windows.Threading;
using System.Xml.Linq;
using CommunityToolkit.Mvvm.Input;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;

namespace WinForge.GUI.Tests;

/// <summary>
/// Where the Settings page tells the result of an action, and how.
/// </summary>
[Collection("WpfApplication")]
public sealed class SettingsStatusMessageTests
{
    // The page in the smallest window.
    private const int ViewWidth = 671;
    private const int ViewHeight = 579;
    private const int MinimumTabsHeight = 250;
    private const int ScheduleTabIndex = 3;
    private const int LongMessageLength = 5000;
    private const double Tolerance = 0.5;

    [Theory]
    [InlineData("no profile")]
    [InlineData("invalid time")]
    [InlineData("service throws")]
    [InlineData("service returns nothing")]
    public async Task Schedule_Refusal_IsNotShownAsASuccess(string refusal)
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler();
        if (refusal == "service throws")
        {
            SetupCreation(scheduler).ThrowsAsync(new InvalidOperationException("why"));
        }
        else if (refusal == "service returns nothing")
        {
            string? noId = null;
            SetupCreation(scheduler).ReturnsAsync(noId);
        }

        SettingsViewModel viewModel = Page(scheduler: scheduler.Object);
        if (refusal != "no profile")
        {
            viewModel.NewScheduledProfile = "Office";
        }

        ChooseValidTime(viewModel);
        if (refusal == "invalid time")
        {
            viewModel.NewScheduledTimeText = "25:00";
        }

        ChooseAnotherTheme(viewModel);
        Assert.True(viewModel.IsStatusSuccess);

        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);

        string? expected = refusal switch
        {
            "no profile" => Resources.Resources.ScheduledDeployment_SelectProfile,
            "invalid time" => viewModel.ScheduledTimeError,
            "service throws" => $"{Resources.Resources.ScheduledDeployment_CreateError}: why",
            _ => Resources.Resources.ScheduledDeployment_CreateError
        };
        Assert.False(string.IsNullOrEmpty(expected));
        Assert.Equal(expected, viewModel.StatusMessage);
        Assert.False(viewModel.IsStatusSuccess);
    }

    [Fact]
    public async Task Schedule_Created_Removed_Started_AreSuccesses()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler();
        SetupCreation(scheduler).ReturnsAsync("id");
        TestDialogService dialogs = new();
        dialogs.QueueConfirmResult(true);
        SettingsViewModel viewModel = Page(scheduler: scheduler.Object, dialogs: dialogs);
        viewModel.NewScheduledProfile = "Office";
        ChooseValidTime(viewModel);

        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        Assert.Equal(Resources.Resources.ScheduledDeployment_Created, viewModel.StatusMessage);
        Assert.True(viewModel.IsStatusSuccess);

        viewModel.SelectedScheduledDeployment = new ScheduledDeploymentModel { Id = "id" };
        await viewModel.RemoveScheduledDeploymentCommand.ExecuteAsync(null);
        Assert.Equal(Resources.Resources.ScheduledDeployment_Removed, viewModel.StatusMessage);
        Assert.True(viewModel.IsStatusSuccess);

        viewModel.SelectedScheduledDeployment = new ScheduledDeploymentModel { Id = "id" };
        await viewModel.RunScheduledDeploymentNowCommand.ExecuteAsync(null);
        Assert.Equal(Resources.Resources.ScheduledDeployment_Started, viewModel.StatusMessage);
        Assert.True(viewModel.IsStatusSuccess);
    }

    [Fact]
    public async Task Created_StaysWhenTheListCannotBeRead()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler();
        SetupCreation(scheduler).ReturnsAsync("id");
        scheduler.Setup(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .ThrowsAsync(new InvalidOperationException("why"));
        SettingsViewModel viewModel = Page(scheduler: scheduler.Object);
        viewModel.NewScheduledProfile = "Office";
        ChooseValidTime(viewModel);

        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.Equal(Resources.Resources.ScheduledDeployment_Created, viewModel.StatusMessage);
        Assert.True(viewModel.IsStatusSuccess);
        Assert.Contains("why", viewModel.ScheduleLoadError);
    }

    [Fact]
    public async Task ScheduleLoadError_StaysUntilALoadSucceeds()
    {
        Mock<IScheduledDeploymentService> scheduler = Scheduler();
        scheduler.Setup(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .ThrowsAsync(new InvalidOperationException("why"));
        SettingsViewModel viewModel = Page(scheduler: scheduler.Object);

        await viewModel.InitializeAsync();

        Assert.Contains("why", viewModel.ScheduleLoadError);
        Assert.Null(viewModel.StatusMessage);
        viewModel.StatusMessage = null;
        Assert.Contains("why", viewModel.ScheduleLoadError);

        scheduler.Setup(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .ReturnsAsync([]);
        await viewModel.LoadScheduledDeploymentsCommand.ExecuteAsync(null);

        Assert.Null(viewModel.ScheduleLoadError);
    }

    [Fact]
    public async Task AFailureAfterASuccess_IsNotGreen()
    {
        using TestWorkspace workspace = new();
        MockAppSettingsService settings = new();
        TestFileDialogService files = new();
        SettingsViewModel viewModel = Page(settings, files: files);

        ChooseAnotherTheme(viewModel);
        Assert.True(viewModel.IsStatusSuccess);
        settings.SaveShouldSucceed = false;
        ChooseAnotherTheme(viewModel);
        Assert.NotNull(viewModel.StatusMessage);
        Assert.False(viewModel.IsStatusSuccess);

        files.QueueSaveResult(Path.Join(workspace.RootPath, "exported.json"));
        await viewModel.ExportSettingsCommand.ExecuteAsync(null);
        Assert.True(viewModel.IsStatusSuccess);
        string broken = Path.Join(workspace.RootPath, "broken.json");
        await File.WriteAllTextAsync(broken, "{");
        files.QueueOpenResult(broken);
        await viewModel.ImportSettingsCommand.ExecuteAsync(null);
        Assert.NotNull(viewModel.StatusMessage);
        Assert.False(viewModel.IsStatusSuccess);
    }

    [Fact]
    public void AMessageSetDirectly_IsNeverASuccess()
    {
        SettingsViewModel viewModel = Page();
        ChooseAnotherTheme(viewModel);
        Assert.True(viewModel.IsStatusSuccess);

        viewModel.StatusMessage = "x";

        Assert.False(viewModel.IsStatusSuccess);
    }

    [Fact]
    public async Task TheSameResultTwice_IsRaisedTwice()
    {
        MockAppSettingsService settings = new();
        SettingsViewModel viewModel = Page(settings);
        int raised = 0;
        PropertyChangedEventHandler count = (_, e) =>
        {
            if (e.PropertyName == nameof(SettingsViewModel.StatusMessage) && viewModel.StatusMessage is not null)
            {
                raised++;
            }
        };
        viewModel.PropertyChanged += count;

        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        Assert.Equal(2, raised);

        raised = 0;
        ChooseAnotherTheme(viewModel);
        ChooseAnotherTheme(viewModel);
        Assert.Equal(2, raised);

        raised = 0;
        settings.SaveShouldSucceed = false;
        ChooseAnotherTheme(viewModel);
        ChooseAnotherTheme(viewModel);
        Assert.Equal(2, raised);
    }

    [Theory]
    [InlineData("log folder")]
    [InlineData("GitHub")]
    public void AnOpening_EmptiesTheMessageAtEveryAttempt(string target)
    {
        using TestWorkspace workspace = new();
        Mock<IRepositoryPathService> paths = new();
        paths.SetupGet(service => service.LogsDirectory).Returns(Path.Join(workspace.RootPath, "logs"));
        Mock<IDesktopOpener> opener = new();
        opener.Setup(service => service.OpenPath(It.IsAny<string>())).Throws(new InvalidOperationException("why"));
        opener.Setup(service => service.OpenLink(It.IsAny<string>())).Throws(new InvalidOperationException("why"));
        SettingsViewModel viewModel = Page(paths: paths.Object, opener: opener.Object);
        IRelayCommand command = target == "GitHub" ? viewModel.OpenGitHubCommand : viewModel.OpenLogFolderCommand;
        Func<int> raised = CountMessages(viewModel);

        command.Execute(null);
        command.Execute(null);

        Assert.Equal(2, raised());
        Assert.Contains("why", viewModel.StatusMessage);
        Assert.False(viewModel.IsStatusSuccess);

        opener.Reset();
        command.Execute(null);

        Assert.Null(viewModel.StatusMessage);
    }

    [Fact]
    public void ClearingTheErrors_IsShownOnThePage()
    {
        Mock<IToastService> toast = new();
        Mock<IErrorHistoryService> errors = new();
        SettingsViewModel viewModel = Page(toast: toast.Object, errors: errors.Object);
        viewModel.StatusMessage = "Earlier failure";
        Func<int> raised = CountMessages(viewModel);

        viewModel.ClearErrorHistoryCommand.Execute(null);
        viewModel.ClearErrorHistoryCommand.Execute(null);

        Assert.Equal(2, raised());
        Assert.Equal(Resources.Resources.Settings_ErrorsCleared, viewModel.StatusMessage);
        Assert.True(viewModel.IsStatusSuccess);
        errors.Verify(service => service.ClearErrors(), Times.Exactly(2));
        toast.Verify(service => service.ShowSuccess(Resources.Resources.Settings_ErrorsCleared), Times.Exactly(2));
    }

    [Fact]
    public async Task ACorrectedRefusal_Goes()
    {
        SettingsViewModel viewModel = Page();
        viewModel.NewScheduledProfile = "Office";
        ChooseValidTime(viewModel);
        viewModel.NewScheduledTimeText = "25:00";
        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        Assert.NotNull(viewModel.StatusMessage);

        ChooseValidTime(viewModel);
        Assert.Null(viewModel.StatusMessage);

        viewModel.NewScheduledProfile = null;
        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);
        Assert.Equal(Resources.Resources.ScheduledDeployment_SelectProfile, viewModel.StatusMessage);

        viewModel.NewScheduledProfile = "Office";
        Assert.Null(viewModel.StatusMessage);

        viewModel.NewScheduledProfile = null;
        ChooseAnotherTheme(viewModel);
        string? success = viewModel.StatusMessage;
        viewModel.NewScheduledTimeText = "25:00";
        ChooseValidTime(viewModel);
        viewModel.NewScheduledProfile = "Office";

        Assert.NotNull(success);
        Assert.Equal(success, viewModel.StatusMessage);
    }

    [Fact]
    public void EveryTab_ShowsTheMessage()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            TabControl tabs = Tabs(view);
            Assert.True(tabs.Items.Count > 1);

            for (int index = 0; index < tabs.Items.Count; index++)
            {
                tabs.SelectedIndex = index;
                Layout(view);
                viewModel.StatusMessage = "Result";
                Layout(view);

                TextBlock text = Named<TextBlock>(view, "StatusMessageText");
                Assert.Equal("Result", text.Text);
                Assert.True(IsShown(text) && text.ActualHeight > 0, $"Not shown in tab {index}");
                Assert.All(SelfAndAncestors(VisualTreeHelper.GetParent(text)),
                    parent => Assert.IsNotType<TabControl>(parent));

                Rect bar = Bounds(Named<Border>(view, "StatusMessageBar"), view);
                Assert.True(bar.Height > 0 && bar.Bottom <= ViewHeight + Tolerance, $"The bar ends at {bar.Bottom}");
            }
        });
    }

    [Fact]
    public void ALongMessage_IsWholeAndLeavesRoomForTheTabs()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            viewModel.StatusMessage = "Short";
            Layout(view);
            TextBlock text = Named<TextBlock>(view, "StatusMessageText");
            ScrollViewer scroll = (ScrollViewer)text.Parent;
            double oneLine = text.ActualHeight;

            string words = string.Join(' ', Enumerable.Repeat("failure", 60));
            foreach (string message in new[] { words, new string('x', LongMessageLength) })
            {
                viewModel.StatusMessage = message;
                Layout(view);

                Assert.True(text.ActualWidth <= scroll.ActualWidth + Tolerance,
                    $"A text of {text.ActualWidth} in {scroll.ActualWidth}");
                Assert.True(text.ActualHeight > oneLine, $"A text of {text.ActualHeight}, one line is {oneLine}");
                Rect bar = Bounds(Named<Border>(view, "StatusMessageBar"), view);
                Assert.True(bar.Bottom <= ViewHeight + Tolerance, $"The bar ends at {bar.Bottom}");
                Assert.True(Tabs(view).ActualHeight >= MinimumTabsHeight, $"The tabs have {Tabs(view).ActualHeight}");
            }

            Assert.True(scroll.ScrollableHeight > 0, "The long message cannot be scrolled");
            scroll.ScrollToEnd();
            Layout(view);
            Assert.True(scroll.VerticalOffset > 0);

            viewModel.StatusMessage = null;
            viewModel.StatusMessage = new string('y', LongMessageLength);
            Layout(view);

            Assert.Equal(0, scroll.VerticalOffset);
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void TheCreateButton_StaysWholeAfterARefusal(string language)
    {
        RunInLanguage(language, _ =>
        {
            SettingsViewModel viewModel = Page();
            viewModel.InitializeAsync().GetAwaiter().GetResult();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            Tabs(view).SelectedIndex = ScheduleTabIndex;
            Layout(view);
            viewModel.NewScheduledProfile = "Office";
            viewModel.NewScheduledTimeText = "25:00";
            viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null).GetAwaiter().GetResult();
            Layout(view);

            Assert.Equal(viewModel.ScheduledTimeError, viewModel.StatusMessage);
            Assert.True(IsShown(Named<Border>(view, "StatusMessageBar")));
            Wpf.Ui.Controls.Button button = Assert.Single(
                Descendants(view).OfType<Wpf.Ui.Controls.Button>(),
                candidate => ReferenceEquals(candidate.Command, viewModel.CreateScheduledDeploymentCommand));
            ScrollContentPresenter presenter = SelfAndAncestors(VisualTreeHelper.GetParent(button))
                .OfType<ScrollContentPresenter>()
                .First();
            Rect bounds = Bounds(button, presenter);
            Assert.True(bounds.Height > 0 && bounds.Bottom <= presenter.ActualHeight + Tolerance,
                $"The button ends at {bounds.Bottom}, the tab has {presenter.ActualHeight}");
        });
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void TheScheduleDate_IsShortAndWhole(string language)
    {
        RunInLanguage(language, culture =>
        {
            // A date picker writes its date in the regional format of the thread.
            CultureInfo previous = CultureInfo.CurrentCulture;
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo(culture.Name == "fr" ? "fr-FR" : "en-US");
            try
            {
                SettingsViewModel viewModel = Page();
                viewModel.InitializeAsync().GetAwaiter().GetResult();
                SettingsView view = new() { DataContext = viewModel };
                Layout(view);
                Tabs(view).SelectedIndex = ScheduleTabIndex;
                Layout(view);
                DateTime date = new(2026, 12, 28);
                viewModel.NewScheduledTime = date;
                Layout(view);

                DatePicker picker = Assert.Single(Descendants(view).OfType<DatePicker>());
                DatePickerTextBox field = Assert.Single(Descendants(picker).OfType<DatePickerTextBox>());
                Assert.Equal(date.ToString("d", CultureInfo.CurrentCulture), field.Text);
                TextBlock line = new()
                {
                    Text = field.Text,
                    FontFamily = field.FontFamily,
                    FontSize = field.FontSize,
                    FontWeight = field.FontWeight,
                };
                line.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                Assert.True(field.ViewportWidth > 0 && line.DesiredSize.Width <= field.ViewportWidth + Tolerance,
                    $"'{field.Text}' needs {line.DesiredSize.Width}, the field shows {field.ViewportWidth}");
                double right = Bounds(field, picker).Right;
                Assert.True(right <= picker.ActualWidth + Tolerance,
                    $"The field ends at {right}, the picker has {picker.ActualWidth}");
            }
            finally
            {
                CultureInfo.CurrentCulture = previous;
            }
        });
    }

    [Fact]
    public void TheIcon_IsGreenOnlyForASuccess()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            viewModel.StatusMessage = "Error";
            Layout(view);
            Wpf.Ui.Controls.SymbolIcon icon = Named<Wpf.Ui.Controls.SymbolIcon>(view, "StatusMessageIcon");
            AssertIcon(view, icon, Wpf.Ui.Controls.SymbolRegular.ErrorCircle24, "ErrorTextBrush");

            ChooseAnotherTheme(viewModel);
            Layout(view);
            AssertIcon(view, icon, Wpf.Ui.Controls.SymbolRegular.CheckmarkCircle24, "SuccessTextBrush");

            viewModel.StatusMessage = "Another error";
            Layout(view);
            AssertIcon(view, icon, Wpf.Ui.Controls.SymbolRegular.ErrorCircle24, "ErrorTextBrush");
        });
    }

    [Fact]
    public void ChangingTab_RemovesTheMessage_ButAListInsideATabDoesNot()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            ComboBox picker = Assert.Single(
                Descendants(view).OfType<ComboBox>(),
                box => AutomationProperties.GetAutomationId(box) == "ThemePicker");

            picker.SelectedItem = viewModel.AvailableThemes.First(theme => theme != viewModel.SelectedTheme);
            Layout(view);
            Assert.Equal(Resources.Resources.Settings_ThemeApplied, viewModel.StatusMessage);

            Tabs(view).SelectedIndex = 1;
            Layout(view);
            Assert.Null(viewModel.StatusMessage);
        });
    }

    [Fact]
    public void LeavingThePage_RemovesTheMessage()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            viewModel.StatusMessage = "Result";

            view.RaiseEvent(new RoutedEventArgs(FrameworkElement.UnloadedEvent));

            Assert.Null(viewModel.StatusMessage);
        });
    }

    [Fact]
    public void TheScheduleLoadError_IsAboveTheList()
    {
        RunInLanguage("en", _ =>
        {
            SettingsViewModel viewModel = Page();
            viewModel.InitializeAsync().GetAwaiter().GetResult();
            SettingsView view = new() { DataContext = viewModel };
            Layout(view);
            Tabs(view).SelectedIndex = ScheduleTabIndex;
            Layout(view);
            viewModel.ScheduleLoadError = "Short";
            Layout(view);
            TextBlock text = Named<TextBlock>(view, "ScheduleLoadErrorText");
            double oneLine = text.ActualHeight;

            viewModel.ScheduleLoadError = string.Join(' ', Enumerable.Repeat("failure", 60));
            Layout(view);

            Assert.True(IsShown(text));
            Assert.True(text.ActualHeight > oneLine, $"A text of {text.ActualHeight}, one line is {oneLine}");
            DataGrid list = Assert.Single(Descendants(view).OfType<DataGrid>());
            Assert.True(IsShown(list));
            Assert.True(Bounds(text, view).Bottom <= Bounds(list, view).Top + Tolerance,
                $"The reason ends at {Bounds(text, view).Bottom}, the list starts at {Bounds(list, view).Top}");
        });
    }

    [Theory]
    [InlineData("StatusMessageText")]
    [InlineData("ScheduleLoadErrorText")]
    public void BothTexts_AreLiveRegions(string name)
    {
        RunInLanguage("en", _ =>
        {
            SettingsView view = new();
            TextBlock text = Named<TextBlock>(view, name);

            Assert.Equal(AutomationLiveSetting.Polite, AutomationProperties.GetLiveSetting(text));
            Assert.True(BindingOperations.GetBinding(text, TextBlock.TextProperty)!.NotifyOnTargetUpdated);
        });

        Assert.Equal("LiveText_TargetUpdated", Markup(name).Attribute("TargetUpdated")?.Value);
    }

    [Fact]
    public void TheScheduleLoadError_IsAnnouncedWhenItsTabIsOpened()
    {
        Assert.Equal(
            "LiveText_IsVisibleChanged",
            Markup("ScheduleLoadErrorText").Attribute("IsVisibleChanged")?.Value);
    }

    private static XElement Markup(string name)
    {
        XName nameAttribute = XName.Get("Name", "http://schemas.microsoft.com/winfx/2006/xaml");
        XElement markup = XElement.Load(RepositoryPathHelper.FindFile(["GUI", "WinForge.GUI", "Views", "SettingsView.xaml"]));
        return Assert.Single(
            markup.Descendants(), candidate => candidate.Attribute(nameAttribute)?.Value == name);
    }

    private static Func<int> CountMessages(SettingsViewModel viewModel)
    {
        int raised = 0;
        viewModel.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(SettingsViewModel.StatusMessage) && viewModel.StatusMessage is not null)
            {
                raised++;
            }
        };
        return () => raised;
    }

    private static SettingsViewModel Page(
        MockAppSettingsService? settings = null,
        IScheduledDeploymentService? scheduler = null,
        TestDialogService? dialogs = null,
        TestFileDialogService? files = null,
        IToastService? toast = null,
        IErrorHistoryService? errors = null,
        IRepositoryPathService? paths = null,
        IDesktopOpener? opener = null) => new(
            settings ?? new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            new MockPowerShellBridge(),
            themeService: new MockThemeService(),
            toastService: toast,
            errorHistoryService: errors,
            pathService: paths,
            desktopOpener: opener,
            dialogService: dialogs ?? new TestDialogService(),
            fileDialogService: files ?? new TestFileDialogService(),
            scheduledDeploymentService: scheduler ?? Scheduler().Object);

    private static Mock<IScheduledDeploymentService> Scheduler()
    {
        Mock<IScheduledDeploymentService> scheduler = new();
        scheduler.Setup(service => service.GetAvailabilityAsync(It.IsAny<CancellationToken>()))
            .ReturnsAsync(new ScheduledDeploymentAvailability(true, true));
        scheduler.Setup(service => service.GetScheduledDeploymentsAsync(It.IsAny<CancellationToken>()))
            .ReturnsAsync([new ScheduledDeploymentModel { Id = "id", ProfileName = "Office" }]);
        return scheduler;
    }

    private static Moq.Language.Flow.ISetup<IScheduledDeploymentService, Task<string?>> SetupCreation(
        Mock<IScheduledDeploymentService> scheduler) =>
        scheduler.Setup(service => service.CreateScheduledDeploymentAsync(
            It.IsAny<string>(),
            It.IsAny<DateTime>(),
            It.IsAny<ScheduledTriggerType>(),
            It.IsAny<CancellationToken>()));

    private static void ChooseValidTime(SettingsViewModel viewModel)
    {
        viewModel.NewScheduledTime = DateTime.Today.AddDays(2);
        viewModel.NewScheduledTimeText = "07:45";
    }

    private static void ChooseAnotherTheme(SettingsViewModel viewModel) =>
        viewModel.SelectedTheme = viewModel.AvailableThemes.First(theme => theme != viewModel.SelectedTheme);

    private static void AssertIcon(
        SettingsView view,
        Wpf.Ui.Controls.SymbolIcon icon,
        Wpf.Ui.Controls.SymbolRegular symbol,
        string brush)
    {
        Assert.Equal(symbol, icon.Symbol);
        Assert.Same(view.FindResource(brush), icon.Foreground);
    }

    private static TabControl Tabs(SettingsView view) => Assert.Single(Descendants(view).OfType<TabControl>());

    private static T Named<T>(SettingsView view, string name)
        where T : FrameworkElement => Assert.IsType<T>(view.FindName(name));

    // IsVisible stays false without a window: read the Visibility of the element and of its parents.
    private static bool IsShown(DependencyObject? element) =>
        SelfAndAncestors(element).OfType<UIElement>().All(item => item.Visibility == Visibility.Visible);

    private static IEnumerable<DependencyObject> SelfAndAncestors(DependencyObject? element)
    {
        for (DependencyObject? current = element; current is not null; current = VisualTreeHelper.GetParent(current))
        {
            yield return current;
        }
    }

    private static Rect Bounds(FrameworkElement element, Visual ancestor) =>
        element.TransformToAncestor(ancestor).TransformBounds(new Rect(element.RenderSize));

    // The first layout selects the first tab, which empties the message: set a message only after it.
    private static void Layout(FrameworkElement view)
    {
        for (int pass = 0; pass < 2; pass++)
        {
            view.Measure(new Size(ViewWidth, ViewHeight));
            view.Arrange(new Rect(0, 0, ViewWidth, ViewHeight));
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
