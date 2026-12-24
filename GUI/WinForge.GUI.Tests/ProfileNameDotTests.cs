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
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Moq;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;
using WinForge.GUI.Views;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A dot is allowed inside a profile name. The save dialog refuses a new name the engine would
/// refuse or confuse with another profile, and never an existing one.
/// </summary>
[Collection("WpfApplication")]
public class ProfileNameDotTests
{
    private const string NameErrorKey = "Validation_ProfileNameDotOrJson";

    [Theory]
    [InlineData("Dev 1.2")]
    [InlineData("  Dev 1.2  ")]
    [InlineData("x.json.bak")]
    public void NewName_WithADotInside_IsAccepted(string name)
    {
        SaveProfileDialogViewModel dialog = new(null, [], 1) { NewProfileName = name };

        Assert.True(dialog.CanSave);
        Assert.False(dialog.HasNameError);
        Assert.Equal(name.Trim(), dialog.GetResult().ProfileName);
    }

    [Theory]
    [InlineData("Dev.", "en")]
    [InlineData(".Dev", "en")]
    [InlineData(" Dev. ", "en")]
    [InlineData("x.json", "en")]
    [InlineData("X.JSON", "en")]
    [InlineData("Dev.", "fr")]
    [InlineData(".Dev", "fr")]
    [InlineData("x.json", "fr")]
    [InlineData("X.JSON", "fr")]
    public void NewName_RefusedForItsDot_SaysWhy(string name, string language)
    {
        CultureInfo culture = CultureInfo.GetCultureInfo(language);
        CultureInfo? previous = Loc.Culture;
        Loc.Culture = culture;
        try
        {
            SaveProfileDialogViewModel dialog = new(null, [], 1) { NewProfileName = name };

            Assert.False(dialog.CanSave);
            Assert.True(dialog.HasNameError);
            Assert.Equal(Loc.ResourceManager.GetString(NameErrorKey, culture), dialog.NameError);
            Assert.Throws<InvalidOperationException>(() => dialog.GetResult());
        }
        finally
        {
            Loc.Culture = previous;
        }
    }

    [Fact]
    public void NameError_IsTranslated()
    {
        string? english = Loc.ResourceManager.GetString(NameErrorKey, CultureInfo.InvariantCulture);
        string? french = Loc.ResourceManager.GetString(NameErrorKey, CultureInfo.GetCultureInfo("fr"));

        Assert.False(string.IsNullOrEmpty(english));
        Assert.False(string.IsNullOrEmpty(french));
        Assert.NotEqual(english, french);
    }

    [Fact]
    public void NameError_FollowsTheNameAndTheSaveMode()
    {
        SaveProfileDialogViewModel dialog = new("Dev.", [], 1);
        List<string?> changed = [];
        dialog.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        Assert.True(dialog.CanSave);

        dialog.NewProfileName = ".Dev";
        Assert.False(dialog.HasNameError);
        dialog.OverwriteExisting = false;

        Assert.True(dialog.HasNameError);
        Assert.False(dialog.CanSave);
        Assert.Contains(nameof(dialog.NameError), changed);
        Assert.Contains(nameof(dialog.HasNameError), changed);
        dialog.OverwriteExisting = true;
        Assert.False(dialog.HasNameError);
        Assert.Equal("Dev.", dialog.GetResult().ProfileName);
    }

    [Fact]
    public void ExistingName_EndingWithADot_CanBeTheParent()
    {
        SaveProfileDialogViewModel dialog = new(null, ["Dev."], 1) { NewProfileName = "Child", SelectedParent = "Dev." };

        Assert.True(dialog.CanSave);
        Assert.Equal("Dev.", dialog.GetResult().ParentProfile);
    }

    [Fact]
    public void Dialog_ShowsTheReason_AsAPoliteLiveRegion()
    {
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            ResourceDictionary resources = scope.Application.Resources;
            resources["BooleanToVisibilityConverter"] = new WinForge.GUI.Resources.BooleanToVisibilityConverter();
            resources["InverseBoolConverter"] = new WinForge.GUI.Resources.InverseBoolConverter();
            resources["InverseBooleanToVisibilityConverter"] = new WinForge.GUI.Resources.InverseBooleanToVisibilityConverter();
            resources["PrimaryButton"] = new Style(typeof(Wpf.Ui.Controls.Button));
            resources["SecondaryButton"] = new Style(typeof(Wpf.Ui.Controls.Button));
            SaveProfileDialogViewModel viewModel = new(null, [], 1) { NewProfileName = "Dev 1.2" };
            SaveProfileDialog dialog = new() { DataContext = viewModel };
            Size size = new(450, 600);
            dialog.Measure(size);
            dialog.Arrange(new Rect(size));
            dialog.UpdateLayout();
            TextBlock message = Assert.Single(
                Descendants(dialog).OfType<TextBlock>(),
                block => AutomationProperties.GetAutomationId(block) == "SaveProfileNameError");
            Assert.Equal(Visibility.Collapsed, message.Visibility);

            viewModel.NewProfileName = "Dev.";
            dialog.UpdateLayout();

            Assert.Equal(Visibility.Visible, message.Visibility);
            Assert.Equal(viewModel.NameError, message.Text);
            Assert.Equal(viewModel.NameError, AutomationProperties.GetName(message));
            Assert.Equal(AutomationLiveSetting.Polite, AutomationProperties.GetLiveSetting(message));
        });
    }

    [Theory]
    [InlineData("Dev 1.2")]
    [InlineData("Dev.")]
    public async Task DottedProfile_IsSavedListedLoadedAndInherited(string name)
    {
        using TestWorkspace workspace = new TestWorkspace();
        RepositoryPathService pathService = new RepositoryPathService(
            workspace.RepositoryRoot, [workspace.UserDataBasePath]);
        Mock<IVersionService> version = new();
        version.Setup(service => service.GetWinForgeVersionAsync()).ReturnsAsync("3.0.0");
        ProfileManagementServiceImpl service = new ProfileManagementServiceImpl(
            pathService,
            Mock.Of<IPowerShellExecutionService>(),
            Mock.Of<IApplicationCacheService>(),
            version.Object);
        Mock<IPowerShellBridge> powerShell = new(MockBehavior.Strict);
        powerShell.Setup(b => b.SaveProfileAsync(It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<List<string>>()))
            .Returns((string n, string d, string? p, List<string> a) => service.SaveProfileAsync(n, d, p, a));
        powerShell.Setup(b => b.GetAvailableProfilesAsync()).Returns(service.GetAvailableProfilesAsync);
        powerShell.Setup(b => b.LoadProfileAsync(It.IsAny<string>())).Returns((string n) => service.LoadProfileAsync(n));
        ProfileBridge bridge = new ProfileBridge(powerShell.Object, Mock.Of<IProfileValidationService>(), pathService);

        await bridge.SaveProfileAsync(name, "parent", null, ["Git.Git"]);
        await bridge.SaveProfileAsync("Child of " + name, "child", name, ["Google.Chrome"]);

        Assert.Contains(name, await bridge.GetAvailableProfilesAsync());
        Assert.True(await bridge.ProfileExistsAsync(name));
        DeploymentProfileModel parent = await bridge.LoadProfileAsync(name);
        Assert.Equal(name, parent.Name);
        Assert.Equal("Git.Git", Assert.Single(parent.Applications).AppId);
        DeploymentProfileModel child = await bridge.LoadProfileAsync("Child of " + name);
        Assert.Equal(name, Assert.Single(child.InheritedFrom));
        Assert.Equal(["Git.Git", "Google.Chrome"], child.Applications.Select(app => app.AppId).Order());
    }

    private static IEnumerable<DependencyObject> Descendants(DependencyObject root)
    {
        foreach (object child in LogicalTreeHelper.GetChildren(root))
        {
            if (child is not DependencyObject element) continue;
            yield return element;
            foreach (DependencyObject descendant in Descendants(element)) yield return descendant;
        }
    }
}
