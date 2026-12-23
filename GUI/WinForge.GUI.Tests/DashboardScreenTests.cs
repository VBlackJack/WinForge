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

using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;

namespace WinForge.GUI.Tests;

/// <summary>
/// What the dashboard shows: the Windows name, the age of the last check and a narrow hero.
/// </summary>
[Collection("WpfApplication")]
public sealed class DashboardScreenTests
{
    [Theory]
    [InlineData("Windows 10 Pro", 19045, "Windows 10 Pro")]
    [InlineData("Windows 10 Pro", 22000, "Windows 11 Pro")]
    [InlineData("Windows 10 Enterprise", 26300, "Windows 11 Enterprise")]
    [InlineData("Windows Server 2025 Standard", 26300, "Windows Server 2025 Standard")]
    public void WindowsName_FollowsTheBuild(string productName, int build, string expected)
    {
        Assert.Equal(expected, SystemInfoServiceImpl.CorrectProductName(productName, build));
    }

    [Theory]
    [InlineData("Windows 10 Pro", "26300", "25H2", "Windows 11 Pro (25H2)")]
    [InlineData("Windows 10 Pro", "19045", null, "Windows 10 Pro")]
    [InlineData("Windows 10 Pro", null, "22H2", "Windows 10 Pro (22H2)")]
    [InlineData(null, "26300", null, "Windows")]
    public void WindowsName_IsComposedFromTheRegistryTexts(
        string? productName, string? build, string? displayVersion, string expected)
    {
        Assert.Equal(expected, SystemInfoServiceImpl.ComposeWindowsName(productName, build, displayVersion));
    }

    [Fact]
    public void HeroTitles_Wrap()
    {
        RunWithView((view, _) =>
        {
            view.Measure(new Size(1460, 2000));
            view.Arrange(new Rect(0, 0, 1460, 2000));
            view.UpdateLayout();
            TextBlock[] titles = Descendants(view).OfType<TextBlock>()
                .Where(text => AutomationProperties.GetAutomationId(text) == "PageDashboard")
                .ToArray();

            Assert.NotEmpty(titles);
            Assert.All(titles, title => Assert.Equal(TextWrapping.Wrap, title.TextWrapping));
        });
    }

    [Fact]
    public void LastCheck_IsReadAgainWhileThePageIsShownOnly()
    {
        RunWithView((view, viewModel) =>
        {
            int reads = 0;
            viewModel.PropertyChanged += (_, e) =>
                reads += e.PropertyName == nameof(DashboardViewModel.LastScanDisplay) ? 1 : 0;
            Assert.False(view.LastCheckTimer.IsEnabled);
            Assert.Equal(TimeSpan.FromMinutes(1), view.LastCheckTimer.Interval);

            view.RaiseEvent(new RoutedEventArgs(FrameworkElement.LoadedEvent));

            Assert.Equal(1, reads);
            Assert.True(view.LastCheckTimer.IsEnabled);

            DispatcherFrame frame = new();
            view.LastCheckTimer.Interval = TimeSpan.FromMilliseconds(10);
            view.LastCheckTimer.Tick += (_, _) => frame.Continue = false;
            Dispatcher.PushFrame(frame);
            Assert.True(reads > 1);

            view.RaiseEvent(new RoutedEventArgs(FrameworkElement.UnloadedEvent));

            Assert.False(view.LastCheckTimer.IsEnabled);
        });
    }

    [Theory]
    [InlineData(500, false)]
    [InlineData(1460, true)]
    public void HeroButtons_StayInsideTheCard(int width, bool onOneLine)
    {
        RunWithView((view, viewModel) =>
        {
            viewModel.UpdateCount = 3;
            viewModel.CurrentState = DashboardState.HasUpdates;

            view.Measure(new Size(width, 2000));
            view.Arrange(new Rect(0, 0, width, 2000));
            view.UpdateLayout();

            Wpf.Ui.Controls.Button start = Find(view, viewModel.StartDeploymentCommand);
            Wpf.Ui.Controls.Button updates = Find(view, viewModel.ViewUpdatesCommand);
            foreach (Wpf.Ui.Controls.Button button in new[] { start, updates })
            {
                Rect bounds = button.TransformToAncestor(view)
                    .TransformBounds(new Rect(button.RenderSize));
                Assert.True(bounds.Right <= width, $"Button ends at {bounds.Right} of {width}");
            }

            double startTop = start.TranslatePoint(default, view).Y;
            double updatesTop = updates.TranslatePoint(default, view).Y;
            Assert.Equal(onOneLine, Math.Abs(startTop - updatesTop) < start.ActualHeight);
        });
    }

    private static Wpf.Ui.Controls.Button Find(DependencyObject parent, object command) =>
        Descendants(parent).OfType<Wpf.Ui.Controls.Button>().Single(button => button.Command == command);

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

    private static void RunWithView(Action<DashboardView, DashboardViewModel> test)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
            DashboardViewModel viewModel = new(
                new Mock<IPowerShellBridge>().Object,
                new MockDashboardHistoryService(),
                new MockDashboardAppSettingsService());

            test(new DashboardView { DataContext = viewModel }, viewModel);
        });
    }
}
