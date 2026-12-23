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
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using Xunit.Abstractions;

// One desktop, one application instance: the tests never run side by side
[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace WinForge.GUI.UITests;

public sealed class WinForgeReleaseAcceptanceTests
{
    private const string CustomProfileName = "AcceptanceCustom";
    private const double NarrowWidth = 900;
    private const double SavedWidth = 960;
    private const double SavedHeight = 660;
    private const double SizeTolerance = 4;
    private const double MovedLeft = 60;
    private const double MovedTop = 60;
    // Added by the application to every file it writes; the previous data does not hold it
    private const string AddedProperty = "favoriteApplicationIds";
    private static readonly TimeSpan PageTimeout = TimeSpan.FromSeconds(15);

    // Order of the Ctrl+digit shortcuts; the navigation item of each page
    private static readonly (string Navigation, string Page)[] Pages =
    [
        ("NavDashboard", "PageDashboard"),
        ("NavPrerequisites", "PagePrerequisites"),
        ("NavApplications", "PageApplications"),
        ("NavDeployment", "PageDeployment"),
        ("NavSettings", "PageSettings"),
        ("NavAppCatalog", "PageAppCatalog"),
        ("NavLogs", "PageLogs")
    ];

    private static readonly string[] ShortcutDialogTitles = ["Keyboard Shortcuts", "Raccourcis clavier"];

    private readonly ITestOutputHelper _output;

    public WinForgeReleaseAcceptanceTests(ITestOutputHelper output)
    {
        _output = output;
    }

    [UiaFact]
    public void KeyboardShortcuts_WorkBeforeAnyDialogWasOpened()
    {
        if (PackageMode.ExecutablePath is null)
        {
            // The welcome dialog wakes the shortcuts, and would hide a broken binding
            Assert.True(AppUserData.IsPastFirstRun(), "Close the welcome dialog of the application once before this test.");
        }

        // No click and no dialog before the first key
        using WinForgeAppSession app = WinForgeAppSession.Launch(openDashboard: false);
        app.WaitForElementByAutomationId("PageDashboard", PageTimeout);
        AssertKeysReachTheApplication(app);
        List<string> failures = [];

        // Ctrl+2 to Ctrl+7 first, then Ctrl+1: the dashboard is already shown at start
        for (int step = 1; step <= Pages.Length; step++)
        {
            int index = step % Pages.Length;
            app.SendKeys(KeyboardInput.Control, (ushort)(KeyboardInput.Digit1 + index));
            try
            {
                app.WaitForElementByAutomationId(Pages[index].Page, PageTimeout);
            }
            catch (TimeoutException)
            {
                failures.Add($"Ctrl+{index + 1} did not show {Pages[index].Page}");
            }
        }

        bool shownBefore = ShortcutDialogTitles.Any(title => app.HasElement(AutomationElement.NameProperty, title));
        app.SendKeys(KeyboardInput.F1);
        bool shownAfter = WaitUntilTrue(
            () => ShortcutDialogTitles.Any(title => app.HasElement(AutomationElement.NameProperty, title)),
            PageTimeout);
        _output.WriteLine(app.CaptureWindow("shortcuts-f1"));
        if (shownBefore || !shownAfter)
        {
            failures.Add("F1 did not open the keyboard shortcuts dialog");
        }

        Assert.True(failures.Count == 0, string.Join("; ", failures));
    }

    [UiaPackageFact]
    public void EveryPage_IsCapturedInBothLanguagesAtTwoWidths()
    {
        List<string> failures = [];
        foreach (string language in new[] { "en", "fr" })
        {
            AppUserData.WriteSettings(AppUserData.DefaultSettings(language));
            using WinForgeAppSession app = WinForgeAppSession.Launch(writeSettings: false);
            CapturePages(app, $"{language}-default-{SizeOf(app)}", failures);

            ((WindowPattern)app.MainWindow.GetCurrentPattern(WindowPattern.Pattern)).SetWindowVisualState(WindowVisualState.Normal);
            TransformPattern transform = (TransformPattern)app.MainWindow.GetCurrentPattern(TransformPattern.Pattern);
            transform.Resize(NarrowWidth, app.MainWindow.Current.BoundingRectangle.Height);
            app.WaitForIdle();
            double width = app.MainWindow.Current.BoundingRectangle.Width;
            if (Math.Abs(width - NarrowWidth) > SizeTolerance)
            {
                failures.Add($"{language}: the narrow window is {width} wide, not {NarrowWidth}");
            }

            CapturePages(app, $"{language}-narrow-{SizeOf(app)}", failures);
        }

        Assert.True(failures.Count == 0, string.Join("; ", failures));
    }

    [UiaPackageFact]
    public void Upgrade_KeepsTheSettingsAndTheCustomProfileOfThePreviousVersion()
    {
        string profilePath = WritePreviousVersionData();
        string profileBefore = File.ReadAllText(profilePath);
        string? columnFailure;

        using (WinForgeAppSession app = WinForgeAppSession.Launch(writeSettings: false))
        {
            AutomationElement dashboard = app.WaitForElementByAutomationId("NavDashboard", PageTimeout);
            Assert.Equal("Tableau de bord", dashboard.Current.Name);

            Rect window = app.MainWindow.Current.BoundingRectangle;
            _output.WriteLine($"Window: {window}");
            Assert.InRange(window.Width, SavedWidth - SizeTolerance, SavedWidth + SizeTolerance);
            Assert.InRange(window.Height, SavedHeight - SizeTolerance, SavedHeight + SizeTolerance);

            AssertSettingsPageShowsThePreviousChoices(app);
            app.NavigateByAutomationId("NavApplications");
            app.WaitForElementByAutomationId("PageApplications", PageTimeout);
            AssertProfileIsOffered(app);
            columnFailure = CheckColumns(app);
            _output.WriteLine(app.CaptureWindow("upgrade-applications"));
            // Only the save made on closing can record the new position
            ((TransformPattern)app.MainWindow.GetCurrentPattern(TransformPattern.Pattern)).Move(MovedLeft, MovedTop);
            app.WaitForIdle();
            app.Close();
        }

        JsonObject after = AppUserData.ReadSettings();
        Assert.True(after.ContainsKey(AddedProperty), "The application did not write the settings file again.");
        Assert.Equal("Folio", after["themeName"]!.GetValue<string>());
        Assert.Equal("fr", after["languageCode"]!.GetValue<string>());
        Assert.False(after["appsShowCategoryColumn"]!.GetValue<bool>());
        Assert.Equal(3, after["maxParallelInstalls"]!.GetValue<int>());
        JsonObject placement = after["mainWindowPlacement"]!.AsObject();
        Assert.InRange(placement["width"]!.GetValue<double>(), SavedWidth - SizeTolerance, SavedWidth + SizeTolerance);
        Assert.InRange(placement["height"]!.GetValue<double>(), SavedHeight - SizeTolerance, SavedHeight + SizeTolerance);
        Assert.InRange(placement["left"]!.GetValue<double>(), MovedLeft - SizeTolerance, MovedLeft + SizeTolerance);
        Assert.Equal(profileBefore, File.ReadAllText(profilePath));
        Assert.True(columnFailure is null, columnFailure);
    }

    // Tab is handled by WPF itself, not by the window's key bindings: the control of the test
    private static void AssertKeysReachTheApplication(WinForgeAppSession app)
    {
        app.SendKeys(KeyboardInput.Tab);
        AutomationElement first = AutomationElement.FocusedElement;
        app.PressKeys(KeyboardInput.Tab);
        AutomationElement second = AutomationElement.FocusedElement;
        Assert.True(
            second.Current.ProcessId == app.ProcessId && !Automation.Compare(first, second),
            "The keys do not reach the application: Tab did not move the focus. Nothing is said about the shortcuts.");
    }

    private static bool WaitUntilTrue(Func<bool> condition, TimeSpan timeout)
    {
        DateTime deadline = DateTime.UtcNow + timeout;
        while (!condition())
        {
            if (DateTime.UtcNow >= deadline)
            {
                return false;
            }

            Thread.Sleep(200);
        }

        return true;
    }

    private static string SizeOf(WinForgeAppSession app)
    {
        Rect window = app.MainWindow.Current.BoundingRectangle;
        return $"{window.Width:0}x{window.Height:0}";
    }

    // French names: the previous version saved that language
    private static void AssertSettingsPageShowsThePreviousChoices(WinForgeAppSession app)
    {
        app.NavigateByAutomationId("NavSettings");
        app.WaitForElementByAutomationId("PageSettings", PageTimeout);
        Assert.Equal("Folio", SelectedItemName(app.WaitForElementByAutomationId("ThemePicker", PageTimeout)));

        // The tab and the list share their name with a label
        AutomationElement tab = app.WaitForElementByName("Performance", ControlType.TabItem, PageTimeout);
        ((SelectionItemPattern)tab.GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
        app.WaitForIdle();
        AutomationElement list = app.WaitForElementByName("Installations parall\u00e8les", ControlType.ComboBox, PageTimeout);
        Assert.Equal("3", SelectedItemName(list));
    }

    internal static string SelectedItemName(AutomationElement comboBox)
    {
        ExpandCollapsePattern list = (ExpandCollapsePattern)comboBox.GetCurrentPattern(ExpandCollapsePattern.Pattern);
        list.Expand();
        Thread.Sleep(300);
        AutomationElement[] selected = ((SelectionPattern)comboBox.GetCurrentPattern(SelectionPattern.Pattern)).Current.GetSelection();
        string name = selected.Length == 1 ? selected[0].Current.Name : string.Empty;
        list.Collapse();
        return name;
    }

    // The previous data hides the category column and shows the version column
    private static string? CheckColumns(WinForgeAppSession app)
    {
        PropertyCondition isHeader = new(AutomationElement.ControlTypeProperty, ControlType.HeaderItem);
        HashSet<string> Headers() => app.MainWindow.FindAll(TreeScope.Descendants, isHeader)
            .Cast<AutomationElement>()
            .SelectMany(header => header.FindAll(TreeScope.Subtree, System.Windows.Automation.Condition.TrueCondition)
                .Cast<AutomationElement>())
            .Select(element => element.Current.Name)
            .ToHashSet();

        if (!WaitUntilTrue(() => Headers().Contains("Version"), PageTimeout))
        {
            return $"The Version column header is not shown. Headers: {string.Join(", ", Headers())}";
        }

        return Headers().Contains("Cat\u00e9gorie") ? "The hidden category column is shown." : null;
    }

    // The files of version 2026090801: its settings model, its profile writer and its migration
    // mark. It saved neither favourites nor hidden applications, so there is none to keep.
    private static string WritePreviousVersionData()
    {
        AppUserData.WriteSettings(new JsonObject
        {
            ["themeName"] = "Folio",
            ["accentTintName"] = "Default",
            ["isDarkTheme"] = false,
            ["isHighContrastEnabled"] = false,
            ["reducedMotionOverride"] = null,
            ["languageCode"] = "fr",
            ["maxParallelInstalls"] = 3,
            ["maxParallelScans"] = 8,
            ["updateScanTimeoutMinutes"] = 5,
            ["isFirstRun"] = false,
            ["lastNavigationIndex"] = 0,
            ["mainWindowPlacement"] = new JsonObject
            {
                ["left"] = 30,
                ["top"] = 30,
                ["width"] = SavedWidth,
                ["height"] = SavedHeight,
                ["windowState"] = "Normal"
            },
            ["maxUndoHistory"] = 50,
            ["enhancedTooltipsEnabled"] = true,
            ["appsLastSearchText"] = string.Empty,
            ["appsLastSelectedCategory"] = string.Empty,
            ["appsLastStatusFilter"] = 0,
            ["appsShowFavoritesColumn"] = true,
            ["appsShowVersionColumn"] = true,
            ["appsShowStatusColumn"] = true,
            ["appsShowCategoryColumn"] = false,
            ["appsShowSourcesColumn"] = true,
            ["appsShowLogsColumn"] = false
        });

        Directory.CreateDirectory(AppUserData.ProfilesDirectory);
        File.WriteAllText(
            Path.Combine(AppUserData.ProfilesDirectory, ".migrated"),
            """{"version":1,"migratedAt":"2026-09-10T08:00:00+00:00","sourceLegacy":false,"sourceDefaults":true}""");

        string profilePath = Path.Combine(AppUserData.ProfilesDirectory, CustomProfileName + ".json");
        File.WriteAllText(
            profilePath,
            $$"""
            {
              "Name": "{{CustomProfileName}}",
              "Description": "Kept across the upgrade",
              "Inherits": [],
              "Applications": [
                "7Zip",
                "NotepadPlusPlus"
              ],
              "Version": "1.0.0"
            }
            """);
        return profilePath;
    }

    private static void AssertProfileIsOffered(WinForgeAppSession app)
    {
        PropertyCondition isComboBox = new(AutomationElement.ControlTypeProperty, ControlType.ComboBox);
        PropertyCondition isProfile = new(AutomationElement.NameProperty, CustomProfileName);
        DateTime deadline = DateTime.UtcNow.AddSeconds(90);

        // The list is filled by the engine some time after the page is shown
        while (DateTime.UtcNow < deadline)
        {
            try
            {
                foreach (AutomationElement comboBox in app.MainWindow.FindAll(TreeScope.Descendants, isComboBox))
                {
                    if (!comboBox.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out object? pattern) || !comboBox.Current.IsEnabled)
                    {
                        continue;
                    }

                    ExpandCollapsePattern list = (ExpandCollapsePattern)pattern;
                    list.Expand();
                    Thread.Sleep(300);
                    bool found = comboBox.FindFirst(TreeScope.Descendants, isProfile) is not null;
                    list.Collapse();
                    if (found)
                    {
                        return;
                    }
                }
            }
            catch (Exception ex) when (ex is ElementNotAvailableException or ElementNotEnabledException)
            {
                // The page replaces its lists while it loads: look again
            }

            app.WaitForIdle();
        }

        Assert.Fail($"The profile list does not offer {CustomProfileName}.");
    }

    private void CapturePages(WinForgeAppSession app, string prefix, List<string> failures)
    {
        foreach ((string navigation, string page) in Pages)
        {
            try
            {
                app.NavigateByAutomationId(navigation);
                app.WaitForElementByAutomationId(page, PageTimeout);
                app.WaitForIdle();
                _output.WriteLine(app.CaptureWindow($"{prefix}-{page}"));
            }
            catch (Exception ex) when (ex is TimeoutException or InvalidOperationException or ElementNotAvailableException)
            {
                failures.Add($"{prefix} {page}: {ex.Message}");
            }
        }
    }
}
