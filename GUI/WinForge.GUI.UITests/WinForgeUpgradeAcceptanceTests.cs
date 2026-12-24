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

using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using Xunit.Abstractions;

namespace WinForge.GUI.UITests;

/// <summary>
/// Upgrade from the latest published release: that release writes the data through its own
/// screens, then the package under test starts on it. Only names and automation ids that
/// both versions have are used.
/// </summary>
public sealed class WinForgeUpgradeAcceptanceTests
{
    private const string ProcessName = "WinForge.GUI";
    private const string ProfileName = "AcceptanceCustom";
    // Saved from the selection of the upgraded application, to read what it selected
    private const string CheckProfileName = "AcceptanceUpgradeCheck";
    private const int SelectedApplications = 3;
    private const double SavedWidth = 960;
    private const double SavedHeight = 660;
    private const double SavedLeft = 60;
    private const double SavedTop = 60;
    private const double SizeTolerance = 4;
    private static readonly TimeSpan PageTimeout = TimeSpan.FromSeconds(30);
    // The applications and the profiles are read by the engine after the page is shown
    private static readonly TimeSpan LoadTimeout = TimeSpan.FromSeconds(90);

    // Buttons and titles of the first-run, error and notice dialogs, in both languages
    private static readonly string[] DialogNames =
    [
        "OK",
        "Get started",
        "Commencer",
        "Try Again",
        "R\u00e9essayer",
        "Initialization Error",
        "Erreur d'initialisation",
        "Settings could not be read",
        "Param\u00e8tres illisibles"
    ];

    private readonly ITestOutputHelper _output;

    public WinForgeUpgradeAcceptanceTests(ITestOutputHelper output)
    {
        _output = output;
    }

    [UiaUpgradeFact]
    public void Upgrade_FromThePreviousReleaseKeepsWhatItWrote()
    {
        string? previousExe = PackageMode.PreviousExecutablePath;
        Assert.True(previousExe is not null, $"{PackageMode.PreviousExecutableVariable} is not set: the upgrade is not tested.");
        Assert.True(File.Exists(previousExe), $"The previous release is not there: {previousExe}");
        Assert.NotEqual(PackageMode.ExecutablePath, previousExe, StringComparer.OrdinalIgnoreCase);
        AssertNoApplicationRuns();

        using IDisposable userData = AppUserData.SetAside(
            Path.Join(WinForgeAppSession.ResolveArtifactDirectory(), "upgrade-userdata"));

        string[] saved = WriteDataWithThePreviousVersion(previousExe!);
        AssertSavedSettings();

        string profilePath = ProfilePath(ProfileName);
        string profileBefore = File.ReadAllText(profilePath);

        CheckDataWithTheNewVersion(saved);
        AssertSavedSettings();
        Assert.Equal(profileBefore, File.ReadAllText(profilePath));
    }

    // Returns the application ids of the profile the previous version saved
    private string[] WriteDataWithThePreviousVersion(string executable)
    {
        using WinForgeAppSession app = WinForgeAppSession.Launch(
            writeSettings: false, openDashboard: false, executablePath: executable);

        // First run, in English: the default of the previous version
        AutomationElement start = app.WaitForElementByName("Get started", ControlType.Button, LoadTimeout);
        AutomationElement dontShow = app.WaitForElementByName("Do not show again", ControlType.CheckBox, PageTimeout);
        _output.WriteLine(app.CaptureWindow("upgrade-previous-first-run"));
        ((TogglePattern)dontShow.GetCurrentPattern(TogglePattern.Pattern)).Toggle();
        Invoke(app, start);
        app.WaitForElementByAutomationId("PageDashboard", PageTimeout);

        app.NavigateByAutomationId("NavSettings");
        app.WaitForElementByAutomationId("PageSettings", PageTimeout);
        ChangeItem(app, () => app.WaitForElementByAutomationId("ThemePicker", PageTimeout), "Drakul", "Folio");
        WaitForSetting("themeName", "Folio");

        SelectTab(app, "Performance");
        ChangeItem(app, () => app.WaitForElementByName("Parallel Installations", ControlType.ComboBox, PageTimeout), "5", "3");
        WaitForSetting("maxParallelInstalls", "3");

        app.NavigateByAutomationId("NavApplications");
        app.WaitForElementByAutomationId("PageApplications", PageTimeout);
        int selected = SelectFirstApplications(app);
        SaveProfile(app, "Save Profile", ProfileName);
        string[] saved = WaitForProfile(ProfileName);
        Assert.Equal(selected, saved.Length);
        _output.WriteLine($"Profile of the previous version: {string.Join(", ", saved)}");
        _output.WriteLine(app.CaptureWindow("upgrade-previous-applications"));

        PlaceWindow(app);

        // The language comes last: the names used above are the English ones
        app.NavigateByAutomationId("NavSettings");
        app.WaitForElementByAutomationId("PageSettings", PageTimeout);
        SelectTab(app, "Appearance");
        AutomationElement language = app.WaitForElementByName("Select language", ControlType.ComboBox, PageTimeout);
        SelectItem(app, language, "Fran\u00e7ais");
        Invoke(app, app.WaitForElementByName("Apply", ControlType.Button, PageTimeout));
        WaitForSetting("languageCode", "fr");
        _output.WriteLine(app.CaptureWindow("upgrade-previous-settings"));

        // The next start opens the last page used, and the check of the new version begins on the dashboard
        app.NavigateByAutomationId("NavDashboard");
        app.WaitForElementByAutomationId("PageDashboard", PageTimeout);

        app.Close();
        AssertNoApplicationRuns();
        return saved;
    }

    private void CheckDataWithTheNewVersion(string[] saved)
    {
        using WinForgeAppSession app = WinForgeAppSession.Launch(writeSettings: false, openDashboard: false);

        // The dashboard is only shown once no first-run or startup dialog is waiting
        app.WaitForElementByAutomationId("PageDashboard", LoadTimeout);
        app.WaitForIdle();
        AssertNoDialog(app);
        Assert.Equal("Tableau de bord", app.WaitForElementByAutomationId("NavDashboard", PageTimeout).Current.Name);
        AssertWindowPlacement(app.MainWindow.Current.BoundingRectangle);

        app.NavigateByAutomationId("NavSettings");
        app.WaitForElementByAutomationId("PageSettings", PageTimeout);
        WaitForItem(() => app.WaitForElementByAutomationId("ThemePicker", PageTimeout), "Folio");
        WaitForItem(() => app.WaitForElementByName("S\u00e9lectionner la langue", ControlType.ComboBox, PageTimeout), "Fran\u00e7ais");
        _output.WriteLine(app.CaptureWindow("upgrade-new-settings"));
        SelectTab(app, "Performance");
        WaitForItem(() => app.WaitForElementByName("Installations parall\u00e8les", ControlType.ComboBox, PageTimeout), "3");

        app.NavigateByAutomationId("NavApplications");
        app.WaitForElementByAutomationId("PageApplications", PageTimeout);
        SelectProfile(app, ProfileName);
        _output.WriteLine(app.CaptureWindow("upgrade-new-applications"));
        AssertNoDialog(app);

        // The list only holds the visible rows: saving the selection tells all of it
        SaveProfile(app, "Sauvegarder le profil", CheckProfileName);
        string[] selected = WaitForProfile(CheckProfileName);
        string[] expected = saved.Intersect(ReadCatalogueIds(), StringComparer.OrdinalIgnoreCase).ToArray();
        _output.WriteLine($"Selected by the new version: {string.Join(", ", selected)}");
        Assert.NotEmpty(expected);
        Assert.Equal(expected.Order(StringComparer.OrdinalIgnoreCase), selected.Order(StringComparer.OrdinalIgnoreCase));

        app.Close();
        AssertNoApplicationRuns();
    }

    private static void AssertSavedSettings()
    {
        JsonObject settings = AppUserData.ReadSettings();
        Assert.Equal("Folio", settings["themeName"]!.GetValue<string>());
        Assert.Equal("fr", settings["languageCode"]!.GetValue<string>());
        Assert.Equal(3, settings["maxParallelInstalls"]!.GetValue<int>());
        Assert.False(settings["isFirstRun"]!.GetValue<bool>());
        JsonObject placement = settings["mainWindowPlacement"]!.AsObject();
        AssertWindowPlacement(new Rect(
            placement["left"]!.GetValue<double>(),
            placement["top"]!.GetValue<double>(),
            placement["width"]!.GetValue<double>(),
            placement["height"]!.GetValue<double>()));
    }

    private static void AssertWindowPlacement(Rect window)
    {
        Assert.InRange(window.Width, SavedWidth - SizeTolerance, SavedWidth + SizeTolerance);
        Assert.InRange(window.Height, SavedHeight - SizeTolerance, SavedHeight + SizeTolerance);
        Assert.InRange(window.Left, SavedLeft - SizeTolerance, SavedLeft + SizeTolerance);
        Assert.InRange(window.Top, SavedTop - SizeTolerance, SavedTop + SizeTolerance);
    }

    private static void PlaceWindow(WinForgeAppSession app)
    {
        ((WindowPattern)app.MainWindow.GetCurrentPattern(WindowPattern.Pattern)).SetWindowVisualState(WindowVisualState.Normal);
        app.WaitForIdle();
        TransformPattern transform = (TransformPattern)app.MainWindow.GetCurrentPattern(TransformPattern.Pattern);
        transform.Resize(SavedWidth, SavedHeight);
        transform.Move(SavedLeft, SavedTop);
        app.WaitForIdle();
        AssertWindowPlacement(app.MainWindow.Current.BoundingRectangle);
    }

    private static void Invoke(WinForgeAppSession app, AutomationElement button)
    {
        ((InvokePattern)button.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
        app.WaitForIdle();
    }

    private static void SelectTab(WinForgeAppSession app, string name)
    {
        AutomationElement tab = app.WaitForElementByName(name, ControlType.TabItem, PageTimeout);
        ((SelectionItemPattern)tab.GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
        app.WaitForIdle();
    }

    private static void WaitForItem(Func<AutomationElement> comboBox, string name)
    {
        string shown = string.Empty;
        bool found = WaitUntilTrue(
            () => (shown = WinForgeReleaseAcceptanceTests.SelectedItemName(comboBox())) == name,
            PageTimeout);
        Assert.True(found, $"The list shows '{shown}', not '{name}'.");
    }

    // A change made before the page has loaded its values would be overwritten by them
    private static void ChangeItem(WinForgeAppSession app, Func<AutomationElement> comboBox, string current, string wanted)
    {
        WaitForItem(comboBox, current);
        SelectItem(app, comboBox(), wanted);
    }

    // The name can be on the item itself or on a text inside it
    private static void SelectItem(WinForgeAppSession app, AutomationElement comboBox, string name)
    {
        ExpandCollapsePattern list = (ExpandCollapsePattern)comboBox.GetCurrentPattern(ExpandCollapsePattern.Pattern);
        list.Expand();
        Thread.Sleep(300);
        AutomationElement? element = comboBox.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, name));
        object? item = null;
        // Never above the list: a tab around it can be selected too
        while (element is not null && !Automation.Compare(element, comboBox) &&
               !element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out item))
        {
            element = TreeWalker.RawViewWalker.GetParent(element);
        }

        Assert.True(item is not null, $"The list does not offer '{name}'.");
        ((SelectionItemPattern)item!).Select();
        list.Collapse();
        app.WaitForIdle();
    }

    // The profile list is the one that offers the name; it is filled some time after the page
    private static void SelectProfile(WinForgeAppSession app, string name)
    {
        PropertyCondition isComboBox = new(AutomationElement.ControlTypeProperty, ControlType.ComboBox);
        PropertyCondition isProfile = new(AutomationElement.NameProperty, name);
        bool selected = WaitUntilTrue(
            () =>
            {
                try
                {
                    foreach (AutomationElement comboBox in app.MainWindow.FindAll(TreeScope.Descendants, isComboBox))
                    {
                        if (!comboBox.Current.IsEnabled ||
                            !comboBox.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out object? pattern))
                        {
                            continue;
                        }

                        ExpandCollapsePattern list = (ExpandCollapsePattern)pattern;
                        list.Expand();
                        Thread.Sleep(300);
                        bool offered = comboBox.FindFirst(TreeScope.Descendants, isProfile) is not null;
                        list.Collapse();
                        if (offered)
                        {
                            SelectItem(app, comboBox, name);
                            return true;
                        }
                    }
                }
                catch (Exception ex) when (ex is ElementNotAvailableException or ElementNotEnabledException)
                {
                    // The page replaces its lists while it loads: look again
                }

                return false;
            },
            LoadTimeout);
        Assert.True(selected, $"The profile list does not offer {name}.");
        app.WaitForIdle();
    }

    // The list is rebuilt when a scan ends, and a box found before that no longer acts:
    // each row is found again, by its position, for every read and every toggle
    private static int SelectFirstApplications(WinForgeAppSession app)
    {
        int shown = 0;
        bool listed = WaitUntilTrue(
            () => (shown = FindFirstRowBoxes(app).Length) == SelectedApplications,
            LoadTimeout);
        Assert.True(listed, $"The application list shows {shown} rows, not {SelectedApplications}.");

        for (int row = 0; row < SelectedApplications; row++)
        {
            bool confirmed = WaitUntilTrue(() => CheckRow(app, row), PageTimeout);
            Assert.True(confirmed, $"The application of row {row + 1} does not stay checked.");
        }

        int kept = 0;
        bool allKept = WaitUntilTrue(
            () => (kept = FindFirstRowBoxes(app).Count(IsChecked)) == SelectedApplications,
            PageTimeout);
        Assert.True(allKept, $"{kept} of the first {SelectedApplications} rows are checked.");
        return kept;
    }

    // True once a box found now is checked: a toggle is confirmed by the next look
    private static bool CheckRow(WinForgeAppSession app, int row)
    {
        AutomationElement[] boxes = FindFirstRowBoxes(app);
        if (boxes.Length != SelectedApplications)
        {
            return false;
        }

        if (IsChecked(boxes[row]))
        {
            return true;
        }

        ((TogglePattern)boxes[row].GetCurrentPattern(TogglePattern.Pattern)).Toggle();
        app.WaitForIdle();
        return false;
    }

    private static bool IsChecked(AutomationElement box) =>
        ((TogglePattern)box.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On;

    // A row without its box yet leaves the answer short, never shifted to the next row
    private static AutomationElement[] FindFirstRowBoxes(WinForgeAppSession app)
    {
        PropertyCondition isGrid = new(AutomationElement.ControlTypeProperty, ControlType.DataGrid);
        PropertyCondition isRow = new(AutomationElement.ControlTypeProperty, ControlType.DataItem);
        PropertyCondition isCheckBox = new(AutomationElement.ControlTypeProperty, ControlType.CheckBox);
        AutomationElement? grid = app.MainWindow.FindFirst(TreeScope.Descendants, isGrid);
        return grid?.FindAll(TreeScope.Descendants, isRow)
            .Cast<AutomationElement>()
            .Take(SelectedApplications)
            .Select(row => row.FindFirst(TreeScope.Descendants, isCheckBox))
            .OfType<AutomationElement>()
            .ToArray() ?? [];
    }

    private static void SaveProfile(WinForgeAppSession app, string buttonName, string profileName)
    {
        Invoke(app, app.WaitForElementByName(buttonName, ControlType.Button, PageTimeout));

        // With a profile applied the dialog would overwrite it: ask for a new one
        AutomationElement createNew = app.WaitForElementByAutomationId("CreateNewRadio", PageTimeout);
        ((SelectionItemPattern)createNew.GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
        app.WaitForIdle();
        AutomationElement name = app.WaitForElementByAutomationId("SaveProfileName", PageTimeout);
        ((ValuePattern)name.GetCurrentPattern(ValuePattern.Pattern)).SetValue(profileName);
        app.WaitForIdle();
        Invoke(app, app.WaitForElementByAutomationId("SaveProfileSave", PageTimeout));
    }

    private static string ProfilePath(string name) => Path.Join(AppUserData.ProfilesDirectory, name + ".json");

    private static string[] WaitForProfile(string name)
    {
        string[] ids = [];
        bool written = WaitUntilTrue(
            () =>
            {
                ids = JsonNode.Parse(File.ReadAllText(ProfilePath(name)))!["Applications"]!.AsArray()
                    .Select(id => id!.GetValue<string>())
                    .ToArray();
                return true;
            },
            PageTimeout);
        Assert.True(written, $"The profile {name} was not written.");
        return ids;
    }

    private static void WaitForSetting(string property, string value)
    {
        bool written = WaitUntilTrue(
            () => AppUserData.ReadSettings()[property]?.ToString() == value,
            PageTimeout);
        Assert.True(written, $"settings.json does not hold {property} = {value}.");
    }

    // The catalogue of the package under test, next to its GUI folder
    private static IEnumerable<string> ReadCatalogueIds()
    {
        string path = Path.Join(
            Path.GetDirectoryName(PackageMode.ExecutablePath)!, "..", "Apps", "Database", "applications.json");
        using JsonDocument database = JsonDocument.Parse(File.ReadAllText(path));
        return database.RootElement.GetProperty("Applications").EnumerateObject()
            .Select(application => application.Name)
            .ToArray();
    }

    private static void AssertNoDialog(WinForgeAppSession app)
    {
        PropertyCondition isMessageBox = new(AutomationElement.ClassNameProperty, "#32770");
        AndCondition isOwnMessageBox = new(
            new PropertyCondition(AutomationElement.ProcessIdProperty, app.ProcessId),
            isMessageBox);
        Assert.Null(app.MainWindow.FindFirst(TreeScope.Descendants, isMessageBox));
        Assert.Null(AutomationElement.RootElement.FindFirst(TreeScope.Children, isOwnMessageBox));

        string[] shown = DialogNames
            .Where(name => app.HasElement(AutomationElement.NameProperty, name))
            .ToArray();
        if (shown.Length > 0)
        {
            app.CaptureWindow("upgrade-unexpected-dialog");
        }

        Assert.True(shown.Length == 0, $"A dialog is shown: {string.Join(", ", shown)}");
    }

    private static void AssertNoApplicationRuns()
    {
        bool gone = WaitUntilTrue(() => Process.GetProcessesByName(ProcessName).Length == 0, PageTimeout);
        Assert.True(gone, $"A {ProcessName} process is still running.");
    }

    // A file being written, or a control being replaced, is read again
    private static bool WaitUntilTrue(Func<bool> condition, TimeSpan timeout)
    {
        Stopwatch stopwatch = Stopwatch.StartNew();
        while (true)
        {
            try
            {
                if (condition())
                {
                    return true;
                }
            }
            catch (Exception ex) when (ex is IOException or JsonException or ElementNotAvailableException or ElementNotEnabledException)
            {
                Trace.TraceWarning($"Not ready yet: {ex.Message}");
            }

            if (stopwatch.Elapsed >= timeout)
            {
                return false;
            }

            Thread.Sleep(200);
        }
    }
}
