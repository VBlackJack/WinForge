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
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using Microsoft.Extensions.DependencyInjection;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Wpf.Ui.Controls;
using Button = System.Windows.Controls.Button;
using TextBox = System.Windows.Controls.TextBox;

namespace WinForge.GUI.Tests;

/// <summary>
/// Behaviour of the real main window, built but never shown.
/// </summary>
[Collection("WpfApplication")]
public sealed class MainWindowShortcutsTests
{
    [Fact]
    public void Shortcuts_HaveTheirCommandsBeforeAnyDialogWasOpened()
    {
        RunWithWindow((window, _, _) =>
        {
            KeyBinding[] bindings = window.InputBindings.OfType<KeyBinding>().ToArray();

            Assert.NotEmpty(bindings);
            Assert.All(bindings, binding => Assert.NotNull(binding.Command));
            Assert.Same(window.ShowKeyboardShortcutsCommand, Find(bindings, Key.F1, ModifierKeys.None).Command);
            Assert.Same(window.NavigateToCommand, Find(bindings, Key.D7, ModifierKeys.Control).Command);
            Assert.Same(window.UndoCommand, Find(bindings, Key.Z, ModifierKeys.Control).Command);
            Assert.Same(window.RedoCommand, Find(bindings, Key.Y, ModifierKeys.Control).Command);
        });
    }

    [Fact]
    public void Shortcuts_AreBoundOnceTheWindowIsBuilt()
    {
        // Read before the dispatcher runs: nothing may be left to resolve later
        RunWithWindow((window, _, _) =>
        {
            KeyBinding[] bindings = window.InputBindings.OfType<KeyBinding>().ToArray();

            Assert.NotEmpty(bindings);
            Assert.All(bindings, binding => Assert.NotNull(binding.Command));
            Assert.Same(window.NavigateToCommand, Find(bindings, Key.D1, ModifierKeys.Control).Command);
        }, pumpWhileBuilding: false);
    }

    [Theory]
    [InlineData(Key.Z, true)]
    [InlineData(Key.Z, false)]
    [InlineData(Key.Y, true)]
    [InlineData(Key.Y, false)]
    public void UndoKeys_InATextBoxNeverChangeTheCatalogue(Key key, bool hasTextToUndo)
    {
        RunWithWindow((window, undo, _) =>
        {
            TextBox textBox = new();
            ((Grid)window.Content).Children.Add(textBox);
            // A text box records its undo steps only once it has a template
            textBox.Measure(new Size(200, 40));
            if (hasTextToUndo)
            {
                textBox.SelectedText = "typed";
                if (key == Key.Y)
                {
                    Assert.True(textBox.Undo());
                }
            }

            PressWithControl(textBox, key);

            if (hasTextToUndo)
            {
                Assert.Equal(key == Key.Z ? string.Empty : "typed", textBox.Text);
            }

            undo.Verify(service => service.UndoAsync(), Times.Never);
            undo.Verify(service => service.RedoAsync(), Times.Never);
        });
    }

    [Fact]
    public void UndoKey_OutsideATextBoxUndoesTheCatalogueChange()
    {
        RunWithWindow((window, undo, _) =>
        {
            Button button = new();
            ((Grid)window.Content).Children.Add(button);

            PressWithControl(button, Key.Z);

            undo.Verify(service => service.UndoAsync(), Times.Once);
        });
    }

    [Fact]
    public void MenuClick_SavesTheLastPageOnce()
    {
        RunWithWindow((window, _, settings) =>
        {
            NavigationView navigation = (NavigationView)window.FindName("RootNavigation");
            NavigationViewItem logs = navigation.MenuItems.OfType<NavigationViewItem>()
                .Single(item => item.Tag is "6");

            int saves = settings.SaveSettingsCallCount;
            int navigations = 0;
            App.GetService<INavigationService>().NavigationChanged += (_, _) => navigations++;

            logs.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent, logs));
            Pump();

            Assert.Equal(1, settings.SaveSettingsCallCount - saves);
            Assert.Equal(1, navigations);
            Assert.Equal(6, settings.LastSavedSettings?.LastNavigationIndex);
            Assert.True(logs.IsActive);
            Assert.True(window.CanGoBack);
        });
    }

    [Fact]
    public void DashboardVisit_ReadsTheNumbersAgain()
    {
        RunWithWindow((window, _, _) =>
        {
            Mock<IPowerShellBridge> bridge = Mock.Get(App.GetService<IPowerShellBridge>());
            List<string> profiles = ["Office"];
            List<ApplicationModel> applications = [new ApplicationModel { AppId = "One" }];
            bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync(() => profiles);
            bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(() => applications);
            // Without WinGet no update scan starts
            bridge.Setup(x => x.CheckPrerequisitesAsync())
                .ReturnsAsync(new PrerequisitesStatus { WingetInstalled = false });
            DashboardViewModel dashboard = App.GetService<MainWindowViewModel>().DashboardViewModel;

            window.InitializeDashboardAsync().GetAwaiter().GetResult();

            Assert.Equal(1, dashboard.ProfileCount);
            Assert.Equal(1, dashboard.AppCount);

            profiles = ["Office", "Home"];
            applications = [new ApplicationModel { AppId = "One" }, new ApplicationModel { AppId = "Two" },
                new ApplicationModel { AppId = "Three" }];
            window.InitializeDashboardAsync().GetAwaiter().GetResult();

            Assert.Equal(2, dashboard.ProfileCount);
            Assert.Equal(3, dashboard.AppCount);
            bridge.Verify(x => x.CheckPrerequisitesAsync(), Times.Once);

            // A catalogue change reaches the numbers of the window without another visit
            profiles = ["Office"];
            applications = [new ApplicationModel { AppId = "One" }, new ApplicationModel { AppId = "Two" }];
            try
            {
                App.GetService<CatalogRefresher>().Invalidate();
                Pump();

                Assert.Equal(1, dashboard.ProfileCount);
                Assert.Equal(2, dashboard.AppCount);
            }
            finally
            {
                PackageMatcher.InvalidateIdentities();
            }
        });
    }

    private static KeyBinding Find(KeyBinding[] bindings, Key key, ModifierKeys modifiers) =>
        bindings.Single(binding => binding.Key == key && binding.Modifiers == modifiers);

    private static void RunWithWindow(
        Action<MainWindow, Mock<IUndoService>, MockAppSettingsService> test,
        bool pumpWhileBuilding = true)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            using TestWorkspace workspace = new();
            Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
            scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();

            Mock<IUndoService> undo = new() { DefaultValue = DefaultValue.Mock };
            undo.SetupGet(service => service.CanUndo).Returns(true);
            undo.SetupGet(service => service.CanRedo).Returns(true);
            MockAppSettingsService settings = new();
            Mock<IPowerShellBridge> bridge = new() { DefaultValue = DefaultValue.Mock };
            bridge.SetupGet(value => value.RepositoryRoot).Returns(workspace.RepositoryRoot);

            ServiceCollection services = new();
            services.AddWinForgeServices();
            // Nothing may reach the data of the person running the tests
            services.AddSingleton<IRepositoryPathService>(
                new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]));
            services.AddSingleton<IAppSettingsService>(settings);
            services.AddSingleton(new Mock<IDeploymentHistoryService> { DefaultValue = DefaultValue.Mock }.Object);
            services.AddSingleton(bridge.Object);
            services.AddSingleton<IBatchResumeService>(new BatchResumeService(
                Path.Combine(workspace.UserDataRoot, "state"),
                BatchResumeService.DefaultStaleAfter,
                () => DateTimeOffset.UtcNow));
            services.AddSingleton(undo.Object);
            services.AddSingleton(new Mock<ICloseGuard>().Object);
            // The window asks for its logger right after loading its XAML: running the
            // dispatcher there makes the bindings read the commands before they exist
            services.AddTransient(_ =>
            {
                if (pumpWhileBuilding)
                {
                    Pump();
                }

                return new Mock<ILoggingService>().Object;
            });
            using ServiceProvider provider = services.BuildServiceProvider();

            // The window answers a missing service with a message box on the desktop: fail here instead
            _ = provider.GetRequiredService<MainWindowViewModel>();
            _ = provider.GetRequiredService<ToastService>();
            _ = provider.GetRequiredService<INavigationService>();

            FieldInfo field = typeof(App).GetField("_services", BindingFlags.Static | BindingFlags.NonPublic)!;
            object? previous = field.GetValue(null);
            field.SetValue(null, provider);
            try
            {
                using MainWindow window = new();
                if (pumpWhileBuilding)
                {
                    Pump();
                }

                test(window, undo, settings);
            }
            finally
            {
                field.SetValue(null, previous);
            }
        });
    }

    private static void Pump() =>
        Dispatcher.CurrentDispatcher.Invoke(static () => { }, DispatcherPriority.ApplicationIdle);

    /// <summary>
    /// Sends a key with Control held, through the key state of this thread only.
    /// </summary>
    private static void PressWithControl(UIElement target, Key key)
    {
        const int WsPopup = unchecked((int)0x80000000);
        using HwndSource source = new(new HwndSourceParameters("shortcut-test") { WindowStyle = WsPopup });
        byte[] original = new byte[256];
        Assert.True(GetKeyboardState(original));
        byte[] pressed = (byte[])original.Clone();
        pressed[0x11] = 0x80;
        pressed[0xA2] = 0x80;
        Assert.True(SetKeyboardState(pressed));
        try
        {
            Assert.Equal(ModifierKeys.Control, Keyboard.Modifiers);
            target.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, source, 0, key)
            {
                RoutedEvent = Keyboard.KeyDownEvent
            });
            Pump();
        }
        finally
        {
            SetKeyboardState(original);
        }
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetKeyboardState(byte[] state);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetKeyboardState(byte[] state);
}
