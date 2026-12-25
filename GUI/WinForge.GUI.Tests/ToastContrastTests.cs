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
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using WinForge.GUI.Services;
using WinForge.GUI.Tests.TestInfrastructure;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace WinForge.GUI.Tests;

/// <summary>
/// Guards WCAG AA contrast of the toasts as the snackbar control really draws them.
/// </summary>
[Collection("WpfApplication")]
public class ToastContrastTests
{
    private const double AaBodyText = 4.5;
    private const string Message = "toast message under test";

    [Theory]
    [InlineData(ToastLevel.Info, false)]
    [InlineData(ToastLevel.Success, false)]
    [InlineData(ToastLevel.Warning, false)]
    [InlineData(ToastLevel.Error, false)]
    [InlineData(ToastLevel.Info, true)]
    [InlineData(ToastLevel.Success, true)]
    [InlineData(ToastLevel.Warning, true)]
    [InlineData(ToastLevel.Error, true)]
    public void Toast_MeetsAAInEveryTheme(ToastLevel level, bool highContrast)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateApplicationScope();
            ThemeService themes = CreateThemeService(highContrast);
            (ToastService toasts, Snackbar snackbar, Grid host) = CreateToast();
            List<(double Ratio, string Context)> measures = [];

            foreach (string themeName in ThemeForge.Theme.ThemeNames.All)
            {
                ApplyTheme(themes, themeName, highContrast);
                Show(toasts, host, level);
                measures.AddRange(Measure(snackbar).Select(measure => (measure.Ratio, $"{themeName}: {measure.Context}")));
            }

            (double Ratio, string Context)[] failures = measures
                .Where(measure => measure.Ratio < AaBodyText)
                .OrderBy(measure => measure.Ratio)
                .ToArray();
            Assert.True(
                failures.Length == 0,
                $"{level}, high contrast {highContrast}: {failures.Length} of {measures.Count} below {AaBodyText}:1, lowest "
                + string.Join("; ", failures.Take(8).Select(failure => $"{failure.Ratio:F2} {failure.Context}")));
        });
    }

    [Fact]
    public void Info_AfterAWarning_TakesTheInfoColorsBack()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateApplicationScope();
            ThemeService themes = CreateThemeService(highContrast: false);
            (ToastService toasts, Snackbar snackbar, Grid host) = CreateToast();
            ApplyTheme(themes, ThemeForge.Theme.ThemeNames.All[0], highContrast: false);

            Show(toasts, host, ToastLevel.Info);
            (Color Foreground, Color Content, Color Background) info = Read(snackbar);
            Show(toasts, host, ToastLevel.Warning);
            Assert.NotEqual(info, Read(snackbar));
            Show(toasts, host, ToastLevel.Info);

            Assert.Equal(info, Read(snackbar));
        });
    }

    [Theory]
    [InlineData(ToastLevel.Success)]
    [InlineData(ToastLevel.Warning)]
    [InlineData(ToastLevel.Error)]
    public void ShownToast_StaysReadableAfterAThemeChange(ToastLevel level)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateApplicationScope();
            ThemeService themes = CreateThemeService(highContrast: false);
            (ToastService toasts, Snackbar snackbar, Grid host) = CreateToast();
            ApplyTheme(themes, ThemeForge.Theme.ThemeNames.All[0], highContrast: false);
            Show(toasts, host, level);

            foreach (string themeName in ThemeForge.Theme.ThemeNames.All)
            {
                ApplyTheme(themes, themeName, highContrast: false);
                Layout(host);

                Assert.All(Measure(snackbar), measure => Assert.True(
                    measure.Ratio >= AaBodyText,
                    $"{themeName}: {measure.Context} = {measure.Ratio:F2}"));
            }
        });
    }

    [Fact]
    public void HighContrastDictionary_IsFoundAgainByTheCodeThatRemovesIt()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateApplicationScope();
            ThemeService themes = CreateThemeService(highContrast: true);

            WinForge.GUI.App.ApplyHighContrastMode(true);
            WinForge.GUI.App.ApplyHighContrastMode(true);
            Assert.Equal(1, HighContrastDictionaries());
            WinForge.GUI.App.ApplyHighContrastMode(false);
            Assert.Equal(0, HighContrastDictionaries());
            WinForge.GUI.App.ApplyHighContrastMode(true);
            Assert.Equal(1, HighContrastDictionaries());

            themes.ApplyTheme(ThemeForge.Theme.ThemeNames.All[1]);
            Assert.Equal(ThemeForge.Theme.ThemeNames.All[1], themes.CurrentTheme);
            Assert.Equal(1, HighContrastDictionaries());
            WinForge.GUI.App.ApplyHighContrastMode(false);
            Assert.Equal(0, HighContrastDictionaries());
        });
    }

    private static int HighContrastDictionaries()
    {
        return Application.Current.Resources.MergedDictionaries.Count(dictionary =>
            dictionary.Source?.OriginalString.Contains("HighContrastTheme", StringComparison.Ordinal) == true);
    }

    private static WpfApplicationScope CreateApplicationScope()
    {
        WpfApplicationScope scope = WpfApplicationScope.Create();
        // The XAML reader only resolves the namespaces of assemblies already loaded.
        Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
        scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
        return scope;
    }

    private static ThemeService CreateThemeService(bool highContrast)
    {
        return new ThemeService(
            new MockAppSettingsService(),
            highContrast ? () => WinForge.GUI.App.ApplyHighContrastMode(true) : () => { });
    }

    private static void ApplyTheme(ThemeService themes, string themeName, bool highContrast)
    {
        themes.ApplyTheme(themeName);
        // The service only logs a failure: without these the previous theme would be measured.
        Assert.Equal(themeName, themes.CurrentTheme);
        Assert.NotNull(Application.Current.TryFindResource("OnSuccessBrush"));
        if (highContrast)
        {
            WinForge.GUI.App.ApplyHighContrastMode(true);
            // The application adds the dictionary and swaps this key: both prove the mode is on.
            object? swapped = Application.Current.TryFindResource("HighContrastPrimaryForegroundBrush");
            Assert.NotNull(swapped);
            Assert.Same(swapped, Application.Current.Resources["BadgeTextBrush"]);
        }
    }

    private static (ToastService Toasts, Snackbar Snackbar, Grid Host) CreateToast()
    {
        SnackbarPresenter presenter = new SnackbarPresenter();
        Grid host = new Grid();
        host.Children.Add(presenter);
        // A change of the application resources only reaches the trees of its windows.
        _ = new Window { Content = host };
        Snackbar snackbar = new Snackbar(presenter);
        ToastService toasts = new ToastService();
        toasts.SetSnackbarControl(snackbar);
        return (toasts, snackbar, host);
    }

    private static void Show(ToastService toasts, Grid host, ToastLevel level)
    {
        toasts.Show(Message, level, 60000);
        Layout(host);
    }

    private static void Layout(FrameworkElement root)
    {
        Size size = new Size(800, 600);
        for (int pass = 0; pass < 2; pass++)
        {
            Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ContextIdle);
            root.Measure(size);
            root.Arrange(new Rect(size));
            root.UpdateLayout();
        }
    }

    private static (Color Foreground, Color Content, Color Background) Read(Snackbar snackbar)
    {
        return (ColorOf(snackbar.Foreground), ColorOf(snackbar.ContentForeground), ColorOf(snackbar.Background));
    }

    private static List<(double Ratio, string Context)> Measure(Snackbar snackbar)
    {
        Color page = ColorOf((Brush)Application.Current.FindResource("ApplicationBackgroundBrush"));
        Color background = Over(ColorOf(snackbar.Background), page);
        List<(double Ratio, string Context)> measures =
        [
            (Ratio(snackbar.Foreground, background), $"title brush on {background}"),
            (Ratio(snackbar.ContentForeground, background), $"message brush on {background}")
        ];

        Wpf.Ui.Controls.Button close = Visuals(snackbar).OfType<Wpf.Ui.Controls.Button>().Single();
        (string State, Brush Background)[] states =
        [
            ("normal", close.Background),
            ("pointer over", close.MouseOverBackground),
            ("pressed", close.PressedBackground)
        ];

        // The texts really drawn: the message, the level icon and the cross of the close button.
        TextBlock[] texts = Visuals(snackbar).OfType<TextBlock>().Where(text => text.Text.Length > 0).ToArray();
        TextBlock[] crosses = Visuals(close).OfType<TextBlock>().Where(text => text.Text.Length > 0).ToArray();
        Assert.Contains(texts, text => text.Text == Message);
        Assert.Single(crosses);
        Assert.True(texts.Length >= 3, "The message, the icon and the cross must all be drawn.");

        foreach (TextBlock text in texts.Except(crosses))
        {
            string name = text.Text == Message ? "drawn message" : "drawn icon";
            measures.Add((Ratio(text.Foreground, background), $"{name} on {background}"));
        }

        foreach ((string state, Brush brush) in states)
        {
            Color under = Over(ColorOf(brush), background);
            measures.Add((Ratio(crosses[0].Foreground, under), $"close button {state} on {under}"));
        }

        return measures;
    }

    private static IEnumerable<DependencyObject> Visuals(DependencyObject parent)
    {
        for (int index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            DependencyObject child = VisualTreeHelper.GetChild(parent, index);
            yield return child;
            foreach (DependencyObject nested in Visuals(child))
            {
                yield return nested;
            }
        }
    }

    // The opacity of a brush counts like the alpha of its color.
    private static Color ColorOf(Brush brush)
    {
        SolidColorBrush solid = Assert.IsType<SolidColorBrush>(brush);
        Color color = solid.Color;
        color.A = (byte)Math.Round(color.A * solid.Opacity);
        return color;
    }

    private static Color Over(Color front, Color back)
    {
        double alpha = front.A / 255.0;
        byte Mix(byte top, byte bottom) => (byte)Math.Round((top * alpha) + (bottom * (1 - alpha)));
        return Color.FromRgb(Mix(front.R, back.R), Mix(front.G, back.G), Mix(front.B, back.B));
    }

    private static double Ratio(Brush foreground, Color background)
    {
        double first = Luminance(Over(ColorOf(foreground), background));
        double second = Luminance(background);
        return (Math.Max(first, second) + 0.05) / (Math.Min(first, second) + 0.05);
    }

    private static double Luminance(Color color)
    {
        static double Channel(byte channel)
        {
            double normalized = channel / 255.0;
            return normalized <= 0.03928
                ? normalized / 12.92
                : Math.Pow((normalized + 0.055) / 1.055, 2.4);
        }

        return (0.2126 * Channel(color.R)) + (0.7152 * Channel(color.G)) + (0.0722 * Channel(color.B));
    }
}
