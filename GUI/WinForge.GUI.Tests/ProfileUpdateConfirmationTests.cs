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
using System.Text.Json;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>
/// Updating a profile says what will change and writes only what was agreed to.
/// </summary>
[Collection("Messenger")]
public sealed class ProfileUpdateConfirmationTests : IDisposable
{
    private const string Git = "Git.Git";
    private const string Firefox = "Mozilla.Firefox";
    private const string Chrome = "Google.Chrome";
    private const string Work = "Work";
    private const string Parent = "Base";

    private readonly string _root = Path.Join(Path.GetTempPath(), "WinForge.Tests", Guid.NewGuid().ToString("N"));
    private readonly TestToastService _toasts = new TestToastService();
    private readonly Mock<IDialogService> _dialogs = new Mock<IDialogService>();
    private readonly List<(string Title, string Message, string? Confirm, string? Cancel)> _questions = [];
    private readonly RepositoryPathService _paths;
    private Action _whileAsked = () => { };
    private bool _answer = true;

    public ProfileUpdateConfirmationTests()
    {
        _paths = new RepositoryPathService(_root, [Path.Join(_root, "UserData")]);
        Directory.CreateDirectory(_paths.UserProfilesDirectory);
        _dialogs
            .Setup(x => x.ShowConfirmAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>()))
            .Returns<string, string, string?, string?>((title, message, confirm, cancel) =>
            {
                _questions.Add((title, message, confirm, cancel));
                _whileAsked();
                return Task.FromResult(_answer);
            });
    }

    private string WorkPath => ProfilePath(Work);

    private string BackupPath => WorkPath + ".bak";

    public void Dispose()
    {
        if (Directory.Exists(_root))
        {
            Directory.Delete(_root, recursive: true);
        }
    }

    [Fact]
    public async Task Cancel_WritesNothingAndKeepsTheSelection()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox, Chrome);
        byte[] original = await File.ReadAllBytesAsync(WorkPath);
        _answer = false;

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Single(_questions);
        Assert.Equal(original, await File.ReadAllBytesAsync(WorkPath));
        Assert.False(File.Exists(BackupPath));
        Assert.Equal([Chrome, Firefox], Ticked(viewModel));
        Assert.Equal(Work, viewModel.SelectedProfile);
        Assert.Null(viewModel.ErrorMessage);
        Assert.Empty(_toasts.Toasts);
    }

    [Fact]
    public async Task Yes_SavesAfterAskingWithTheProfileAndTheCounts()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox, Chrome);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        (string title, string message, string? confirm, string? cancel) = Assert.Single(_questions);
        Assert.Equal(Resources.Resources.Profile_Update_Confirm_Title, title);
        Assert.Equal(Format(Resources.Resources.Profile_Update_Confirm_Message, Work, 2, 1), message);
        Assert.Equal(Resources.Resources.Apps_UpdateProfile, confirm);
        Assert.Equal(Resources.Resources.Common_Cancel, cancel);
        Assert.Equal([Firefox, Chrome], SavedIds());
        Assert.True(File.Exists(BackupPath));
        Assert.Equal(ToastLevel.Success, Assert.Single(_toasts.Toasts).Level);
    }

    [Fact]
    public async Task Unchanged_AsksNothingAndLeavesTheEarlierCopy()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        await File.WriteAllTextAsync(BackupPath, "earlier copy");
        AppsViewModel viewModel = await OpenAsync(Work);
        byte[] original = await File.ReadAllBytesAsync(WorkPath);
        byte[] backup = await File.ReadAllBytesAsync(BackupPath);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Empty(_questions);
        Assert.Equal(original, await File.ReadAllBytesAsync(WorkPath));
        Assert.Equal(backup, await File.ReadAllBytesAsync(BackupPath));
        string expected = Format(Resources.Resources.Profile_Update_Unchanged, Work);
        Assert.Equal(expected, viewModel.StatusMessage);
        Assert.Equal((expected, ToastLevel.Info), Assert.Single(_toasts.Toasts));
    }

    [Fact]
    public async Task UnchangedWithAnUntickedInheritedApplication_SaysSoAndTicksItAgain()
    {
        WriteProfile(Parent, [], $"\"{Git}\"");
        WriteProfile(Work, [Parent], $"\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Empty(_questions);
        Assert.False(File.Exists(BackupPath));
        Assert.Equal([Git, Firefox], Ticked(viewModel));
        Assert.Equal(
            Format(Resources.Resources.Profile_Update_Unchanged, Work) + " " +
                Format(Resources.Resources.Profile_Update_InheritedNote, 1),
            viewModel.StatusMessage);
    }

    [Fact]
    public async Task OwnEntryThatAParentAlsoHas_IsAnnouncedAsStayingSelected()
    {
        WriteProfile(Parent, [], $"\"{Git}\"");
        WriteProfile(Work, [Parent], $"\"{Git}\",\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        string message = Assert.Single(_questions).Message;
        Assert.StartsWith(
            Format(Resources.Resources.Profile_Update_Confirm_Message, Work, 0, 1), message, StringComparison.Ordinal);
        Assert.EndsWith(
            Format(Resources.Resources.Profile_Update_InheritedNote, 1), message, StringComparison.Ordinal);
        Assert.Equal([Firefox], SavedIds());
        Assert.Equal([Git, Firefox], Ticked(viewModel));
        Assert.Equal(ToastLevel.Warning, Assert.Single(_toasts.Toasts).Level);
    }

    [Fact]
    public async Task IdOutsideTheCatalogAndLegacyEntry_AreNotCountedAndStay()
    {
        WriteProfile(Work, [], $"\"{Git}\",\"Gone.App\",{{\"Name\":\"Old tool\"}}");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal(
            Format(Resources.Resources.Profile_Update_Confirm_Message, Work, 1, 1),
            Assert.Single(_questions).Message);
        using JsonDocument saved = JsonDocument.Parse(await File.ReadAllTextAsync(WorkPath));
        JsonElement[] entries = saved.RootElement.GetProperty("Applications").EnumerateArray().ToArray();
        Assert.Equal(3, entries.Length);
        Assert.Equal("Gone.App", entries[0].GetString());
        Assert.Equal("Old tool", entries[1].GetProperty("Name").GetString());
        Assert.Equal(Firefox, entries[2].GetString());
    }

    [Fact]
    public async Task ProfileEditedWhileAsked_IsNotOverwritten()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);
        _whileAsked = () => WriteProfile(Work, [], $"\"{Chrome}\"");

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal([Chrome], SavedIds());
        AssertStopped(viewModel);
    }

    [Fact]
    public async Task OperationStartedWhileAsked_WritesNothing()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);
        _whileAsked = () => viewModel.IsInstalling = true;

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal([Git], SavedIds());
        AssertStopped(viewModel);
    }

    [Fact]
    public async Task ProfileDeselectedWhileAsked_WritesNothing()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);
        _whileAsked = () => viewModel.SelectedProfile = null;

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal([Git], SavedIds());
        AssertStopped(viewModel);
    }

    [Fact]
    public async Task InheritedIdOutsideTheCatalog_AddsNoNoteWhenNothingChanged()
    {
        WriteProfile(Parent, [], "\"Gone.App\"");
        WriteProfile(Work, [Parent], $"\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Empty(_questions);
        Assert.Equal(Format(Resources.Resources.Profile_Update_Unchanged, Work), viewModel.StatusMessage);
    }

    [Fact]
    public async Task InheritedIdOutsideTheCatalog_AddsNoNoteToTheQuestion()
    {
        WriteProfile(Parent, [], "\"Gone.App\"");
        WriteProfile(Work, [Parent], $"\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox, Chrome);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal(
            Format(Resources.Resources.Profile_Update_Confirm_Message, Work, 1, 0),
            Assert.Single(_questions).Message);
    }

    [Fact]
    public async Task UnchangedAfterAnOutsideEdit_RemembersWhatTheProfileNowHolds()
    {
        WriteProfile(Parent, [], $"\"{Chrome}\"");
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        WriteProfile(Work, [], $"\"{Git}\",\"{Firefox}\"");
        Select(viewModel, Git, Firefox);
        byte[] edited = await File.ReadAllBytesAsync(WorkPath);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal(Format(Resources.Resources.Profile_Update_Unchanged, Work), viewModel.StatusMessage);
        Assert.Equal(edited, await File.ReadAllBytesAsync(WorkPath));
        Assert.False(File.Exists(BackupPath));

        await ApplyAsync(viewModel, Parent);
        await ApplyAsync(viewModel, Work);

        Assert.Equal([Git, Firefox], Ticked(viewModel));
        VerifyNoManualSelectionQuestion();
    }

    [Fact]
    public async Task ParentEditedBeforeTheUpdate_KeepsTheApplicationItNoLongerGives()
    {
        WriteProfile(Parent, [], $"\"{Git}\"");
        WriteProfile(Work, [Parent], $"\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        WriteProfile(Parent, [], string.Empty);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal(
            Format(Resources.Resources.Profile_Update_Confirm_Message, Work, 1, 0),
            Assert.Single(_questions).Message);
        Assert.Equal([Firefox, Git], SavedIds());
    }

    [Fact]
    public async Task ParentEditedWhileAsked_WritesNothing()
    {
        WriteProfile(Parent, [], $"\"{Git}\"");
        WriteProfile(Work, [Parent], $"\"{Firefox}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Git, Firefox, Chrome);
        _whileAsked = () => WriteProfile(Parent, [], string.Empty);

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal([Firefox], SavedIds());
        AssertStopped(viewModel);
    }

    [Fact]
    public async Task AnotherProfileSelectedWhileAsked_WritesNothing()
    {
        WriteProfile(Parent, [], $"\"{Chrome}\"");
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);
        _dialogs
            .Setup(x => x.ShowYesNoCancelAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>(),
                It.IsAny<string?>()))
            .ReturnsAsync(true);
        _whileAsked = () => viewModel.SelectedProfile = Parent;

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Equal(Parent, viewModel.SelectedProfile);
        Assert.Equal([Git], SavedIds());
        AssertStopped(viewModel);
    }

    [Fact]
    public async Task UnreadableProfile_ShowsTheErrorAndAsksNothing()
    {
        WriteProfile(Work, [], $"\"{Git}\"");
        AppsViewModel viewModel = await OpenAsync(Work);
        Select(viewModel, Firefox);
        await File.WriteAllTextAsync(WorkPath, "{ not json");

        await viewModel.UpdateCurrentProfileCommand.ExecuteAsync(null);

        Assert.Empty(_questions);
        Assert.False(File.Exists(BackupPath));
        Assert.NotNull(viewModel.ErrorMessage);
        Assert.Equal((viewModel.ErrorMessage, ToastLevel.Error), Assert.Single(_toasts.Toasts));
    }

    private static string Format(string format, params object[] args) =>
        string.Format(CultureInfo.CurrentCulture, format, args);

    private static IEnumerable<ApplicationModel> Rows(AppsViewModel viewModel) =>
        viewModel.FilteredApplications.SourceCollection.Cast<ApplicationModel>();

    private static void Select(AppsViewModel viewModel, params string[] appIds)
    {
        foreach (ApplicationModel app in Rows(viewModel))
        {
            app.IsSelected = appIds.Contains(app.AppId);
        }

        viewModel.UpdateSelectedCount();
    }

    private static string[] Ticked(AppsViewModel viewModel) => Rows(viewModel)
        .Where(app => app.IsSelected)
        .Select(app => app.AppId)
        .Order(StringComparer.Ordinal)
        .ToArray();

    private static async Task ApplyAsync(AppsViewModel viewModel, string profile)
    {
        viewModel.SelectedProfile = profile;
        await viewModel.ProfileApplicationTask;
    }

    private void VerifyNoManualSelectionQuestion() =>
        _dialogs.Verify(
            x => x.ShowYesNoCancelAsync(
                It.IsAny<string>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<string?>(),
                It.IsAny<string?>()),
            Times.Never);

    private void AssertStopped(AppsViewModel viewModel)
    {
        string expected = Format(Resources.Resources.Profile_Update_Stopped, Work);
        Assert.Single(_questions);
        Assert.False(File.Exists(BackupPath));
        Assert.Equal(expected, viewModel.ErrorMessage);
        Assert.Equal((expected, ToastLevel.Error), Assert.Single(_toasts.Toasts));
    }

    private string ProfilePath(string name) =>
        Path.Join(_paths.UserProfilesDirectory, name + WinForgePathNames.JsonFileExtension);

    private void WriteProfile(string name, string[] parents, string entries) =>
        File.WriteAllText(
            ProfilePath(name),
            $"{{\"Name\":\"{name}\",\"Inherits\":{JsonSerializer.Serialize(parents)},\"Applications\":[{entries}]}}");

    private string[] SavedIds()
    {
        using JsonDocument saved = JsonDocument.Parse(File.ReadAllText(WorkPath));
        return saved.RootElement.GetProperty("Applications").EnumerateArray()
            .Select(entry => entry.GetString()!)
            .ToArray();
    }

    private async Task<AppsViewModel> OpenAsync(string profile)
    {
        MockPowerShellBridge bridge = new MockPowerShellBridge { AvailableProfiles = [Parent, Work] };
        AppsViewModel viewModel = new AppsViewModel(
            bridge,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new TestAppInstallationCoordinator(),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            _dialogs.Object,
            toastService: _toasts,
            pathService: _paths);
        WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        await viewModel.InitializeAsync();
        Select(viewModel);
        viewModel.SelectedProfile = profile;
        await viewModel.ProfileApplicationTask;
        return viewModel;
    }
}
