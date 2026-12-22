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
using System.Windows;
using System.Windows.Controls;
using System.Windows.Markup;
using System.Xml.Linq;
using WinForge.GUI.Models;
using WinForge.GUI.Tests.TestInfrastructure;
using Xunit;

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

    [Fact]
    public void EditorDialogXaml_Loads_WithThePriorityRangeOfTheModel()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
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

            Window window = (Window)XamlReader.Parse(dialog.ToString(SaveOptions.DisableFormatting));

            Slider slider = Assert.Single(FindSliders(window));
            Assert.Equal(EditableApplicationModel.MinimumPriority, slider.Minimum);
            Assert.Equal(EditableApplicationModel.MaximumPriority, slider.Maximum);
        });
    }

    private static ResourceDictionary LoadApplicationResources()
    {
        XElement application = LoadMarkup("App.xaml");
        XElement dictionary = application
            .Element(XName.Get("Application.Resources", PresentationNamespace))!
            .Element(XName.Get("ResourceDictionary", PresentationNamespace))!;

        // The namespaces are declared on the root, which is left behind.
        foreach (XAttribute declaration in application.Attributes().Where(attribute => attribute.IsNamespaceDeclaration))
        {
            if (dictionary.Attribute(declaration.Name) == null)
            {
                dictionary.Add(new XAttribute(declaration));
            }
        }

        foreach (XElement element in dictionary.Descendants())
        {
            XAttribute? source = element.Attribute("Source");
            if (source != null && source.Value.StartsWith("Resources/", StringComparison.Ordinal))
            {
                source.Value = "pack://application:,,,/WinForge.GUI;component/" + source.Value;
            }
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

    private static IEnumerable<Slider> FindSliders(DependencyObject parent)
    {
        foreach (object child in LogicalTreeHelper.GetChildren(parent))
        {
            if (child is Slider slider)
            {
                yield return slider;
            }
            else if (child is DependencyObject node)
            {
                foreach (Slider nested in FindSliders(node))
                {
                    yield return nested;
                }
            }
        }
    }
}
