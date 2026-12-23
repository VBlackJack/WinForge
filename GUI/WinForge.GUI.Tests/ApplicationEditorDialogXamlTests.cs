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
using System.Windows.Markup;
using System.Windows.Threading;
using System.Xml.Linq;
using WinForge.GUI.Models;
using WinForge.GUI.Tests.TestInfrastructure;
using Xunit;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// Loads the real editor dialog markup: values the compiler accepts can still be
/// rejected when WPF applies them.
/// </summary>
[Collection("WpfApplication")]
public sealed class ApplicationEditorDialogXamlTests
{
    private const string PresentationNamespace = "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
    private const string XamlNamespace = "http://schemas.microsoft.com/winfx/2006/xaml";

    // What the window frame takes from the size of the window.
    private const double FrameWidth = 16;
    private const double FrameHeight = 39;

    // Enough for the tab headers and a few fields.
    private const double UsefulTabHeight = 100;

    [Theory]
    [InlineData(680, 560)]
    [InlineData(500, 440)]
    public void ALongVerificationResult_WrapsAndLeavesTheButtons(double windowWidth, double windowHeight)
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            CultureInfo previous = CultureInfo.CurrentUICulture;
            CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("fr-FR");
            try
            {
                Window window = LoadDialog(scope);
                string result = LongestResult();
                FrameworkElement root = (FrameworkElement)window.Content;
                window.Content = null;
                // Every bar that a binding without value would leave shown is set as in the dialog.
                root.DataContext = new
                {
                    VerificationResult = result,
                    VerificationSuccess = true,
                    ValidationMessage = string.Empty,
                    IsDirty = true,
                    IsSaving = false
                };

                Size size = new(windowWidth - FrameWidth, windowHeight - FrameHeight);
                Layout(root, size);

                TextBlock text = Assert.Single(Find<TextBlock>(root), block => block.Text == result);
                TextBlock line = new() { Text = "x", FontSize = text.FontSize, FontFamily = text.FontFamily };
                line.Measure(size);
                Assert.True(text.ActualHeight > 1.5 * line.DesiredSize.Height, $"One line: {text.ActualHeight}");
                Assert.True(Right(text, root) <= size.Width + 0.5, $"Text ends at {Right(text, root)}");

                foreach (string name in new[] { Loc.AppEditor_Save, Loc.AppEditor_Cancel })
                {
                    Button button = Assert.Single(
                        Find<Button>(root), candidate => AutomationProperties.GetName(candidate) == name);
                    Point end = button.TranslatePoint(new Point(button.ActualWidth, button.ActualHeight), root);
                    Assert.True(end.X <= size.Width + 0.5 && end.Y <= size.Height + 0.5, $"{name} ends at {end}");
                }

                TabControl tabs = Find<TabControl>(root).First();
                Assert.True(tabs.ActualHeight >= UsefulTabHeight, $"Tabs: {tabs.ActualHeight}");
            }
            finally
            {
                CultureInfo.CurrentUICulture = previous;
            }
        });
    }

    [Fact]
    public void EditorDialogXaml_Loads_WithThePriorityRangeOfTheModel()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Window window = LoadDialog(scope);

            Slider slider = Assert.Single(Find<Slider>(window));
            Assert.Equal(EditableApplicationModel.MinimumPriority, slider.Minimum);
            Assert.Equal(EditableApplicationModel.MaximumPriority, slider.Maximum);
        });
    }

    private static Window LoadDialog(WpfApplicationScope scope)
    {
        // The XAML reader only resolves the namespaces of assemblies already loaded.
        Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
        scope.Application.Resources = LoadApplicationResources();

        XElement dialog = LoadMarkup("Views", "Dialogs", "ApplicationEditorDialog.xaml");
        // A loose load has no code behind: drop the class and the event handlers.
        dialog.Attribute(XName.Get("Class", XamlNamespace))?.Remove();
        foreach (XElement element in dialog.DescendantsAndSelf())
        {
            element.Attribute("Click")?.Remove();
        }

        return (Window)XamlReader.Parse(dialog.ToString(SaveOptions.DisableFormatting));
    }

    // The longest refusal inside the longest "not checked" text, with a usual folder and accounts.
    private static string LongestResult()
    {
        string refusal = string.Format(Loc.Chocolatey_Refused, string.Format(
            Loc.Chocolatey_Refused_Parent,
            @"C:\Users\Administrateur\AppData\Local",
            "BUILTIN\\Utilisateurs, AUTORITE NT\\Utilisateurs authentifi\u00e9s",
            @"C:\Users\Administrateur\AppData\Local\chocolatey\bin"));
        return string.Format(Loc.Verify_NotCheckedSource, Loc.Verify_NoValidSources, refusal);
    }

    private static void Layout(FrameworkElement root, Size size)
    {
        // Twice: bindings and templates are applied by the dispatcher.
        for (int pass = 0; pass < 2; pass++)
        {
            Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ContextIdle);
            root.Measure(size);
            root.Arrange(new Rect(size));
            root.UpdateLayout();
        }
    }

    private static double Right(FrameworkElement element, UIElement root)
        => element.TranslatePoint(new Point(element.ActualWidth, 0), root).X;

    internal static ResourceDictionary LoadApplicationResources()
    {
        XElement application = LoadMarkup("App.xaml");
        XElement dictionary = application
            .Element(XName.Get("Application.Resources", PresentationNamespace))!
            .Element(XName.Get("ResourceDictionary", PresentationNamespace))!;

        // The namespaces are declared on the root, which is left behind.
        foreach (XAttribute declaration in application.Attributes()
            .Where(attribute => attribute.IsNamespaceDeclaration && dictionary.Attribute(attribute.Name) == null))
        {
            dictionary.Add(new XAttribute(declaration));
        }

        foreach (XAttribute source in dictionary.Descendants()
            .Select(element => element.Attribute("Source"))
            .OfType<XAttribute>()
            .Where(attribute => attribute.Value.StartsWith("Resources/", StringComparison.Ordinal)))
        {
            source.Value = "pack://application:,,,/WinForge.GUI;component/" + source.Value;
        }

        return (ResourceDictionary)XamlReader.Parse(Qualify(dictionary.ToString(SaveOptions.DisableFormatting)));
    }

    private static XElement LoadMarkup(params string[] relativeParts)
    {
        string path = RepositoryPathHelper.FindFile(["GUI", "WinForge.GUI", .. relativeParts]);
        return XElement.Parse(Qualify(File.ReadAllText(path)));
    }

    /// <summary>
    /// Names the application assembly in the namespaces that rely on the compiler for it.
    /// </summary>
    private static string Qualify(string markup)
    {
        return System.Text.RegularExpressions.Regex.Replace(
            markup,
            "\"clr-namespace:(WinForge\\.GUI[A-Za-z.]*)\"",
            "\"clr-namespace:$1;assembly=WinForge.GUI\"");
    }

    private static IEnumerable<T> Find<T>(DependencyObject parent) where T : DependencyObject
    {
        foreach (object child in LogicalTreeHelper.GetChildren(parent))
        {
            if (child is T found)
            {
                yield return found;
            }

            if (child is DependencyObject node)
            {
                foreach (T nested in Find<T>(node))
                {
                    yield return nested;
                }
            }
        }
    }
}
