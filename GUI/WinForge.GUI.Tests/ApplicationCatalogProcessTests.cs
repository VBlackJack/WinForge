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
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The catalogue service against a real PowerShell process, on a copy of the product tree.
/// </summary>
[Collection("WpfApplication")]
public sealed class ApplicationCatalogProcessTests : IDisposable
{
    private const string Catalogue = """
        { "DatabaseVersion": "3.7.2", "LastUpdated": "2026-01-01", "TotalApplications": 0,
          "Categories": {}, "Tags": {}, "Applications": {} }
        """;

    private const string CatalogueWithUnshownFields = """
        { "DatabaseVersion": "3.7.2", "LastUpdated": "2026-01-01", "TotalApplications": 1,
          "Categories": {}, "Tags": {}, "Applications": { "Full": {
            "Name": "Full", "Category": "Utility", "InstallMethod": "WindowsFeature",
            "Dependencies": [ "Other.App" ],
            "Sources": { "Winget": null, "Chocolatey": null, "Store": null, "DirectUrl": null },
            "Detection": { "Method": "WindowsFeature", "Feature": "Feature-Name" } } } }
        """;

    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly PowerShellBridgeFacade _facade;
    private readonly ApplicationDatabaseService _service;

    public ApplicationCatalogProcessTests()
    {
        RepositoryPathService source = new RepositoryPathService();
        foreach (string folder in new[] { "Core", "Modules", "Config" })
        {
            CopyDirectory(source.GetPath(folder), Path.Combine(_workspace.RepositoryRoot, folder));
        }

        WriteCatalogue(Catalogue);
        RepositoryPathService repository = new RepositoryPathService(_workspace.RepositoryRoot, [_workspace.UserDataBasePath]);
        _facade = new PowerShellBridgeFacade(
            repository,
            new PowerShellExecutionService(repository),
            Mock.Of<IVersionService>(),
            Mock.Of<IProfileManagementService>(),
            Mock.Of<IApplicationManagementService>(),
            Mock.Of<ISystemInfoService>(),
            Mock.Of<IPrerequisitesService>(),
            Mock.Of<IApplicationDetectionService>());

        // The module writes its backups under LOCALAPPDATA: never the one of the user running the tests
        string isolation = $"$env:LOCALAPPDATA = '{PowerShellValidation.EscapeSingleQuoted(_workspace.UserDataBasePath)}'\n";
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(b => b.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        bridge.Setup(b => b.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Returns((string command, CancellationToken token) => _facade.ExecuteCommandAsync(isolation + command, token));
        _service = new ApplicationDatabaseService(bridge.Object);
    }

    [Fact]
    public async Task AddEditDuplicateDelete_WithAWinGetSourceOnly_AllReachTheCatalogue()
    {
        EditableApplicationModel added = new EditableApplicationModel
        {
            AppId = "OnlyWinget",
            Name = "Only",
            Category = "Utility",
            Sources = new ApplicationSourcesModel { Winget = "Vendor.Only" }
        };

        ApplicationSaveResult saved = await _service.SaveApplicationAsync(added, isNew: true);
        Assert.True(saved.Success, string.Join("; ", saved.ValidationErrors ?? []));

        EditableApplicationModel edited = (await _service.LoadApplicationsAsync()).Single();
        edited.Name = "Edited";
        Assert.True((await _service.SaveApplicationAsync(edited, isNew: false)).Success);

        EditableApplicationModel duplicate = edited.Clone();
        duplicate.AppId = "OnlyWingetCopy";
        Assert.True((await _service.SaveApplicationAsync(duplicate, isNew: true)).Success);
        Assert.Equal(
            ["Edited", "Edited"],
            (await _service.LoadApplicationsAsync()).Select(application => application.Name));

        Assert.True(await _service.DeleteApplicationAsync("OnlyWinget"));
        Assert.Equal("OnlyWingetCopy", (await _service.LoadApplicationsAsync()).Single().AppId);
    }

    [Fact]
    public async Task Import_ASkippedEntry_ReturnsItsReason()
    {
        string file = WriteImportFile("""
            { "Applications": {
              "Bare": {},
              "Good": { "Name": "Good", "Category": "Utility", "Sources": { "Winget": "Vendor.Good" } } } }
            """);

        ApplicationImportResult result = await _service.ImportApplicationsAsync(file, ImportMode.Merge);

        Assert.True(result.Success);
        Assert.Equal(1, result.AddedCount);
        Assert.Equal(1, result.SkippedCount);
        Assert.Contains("Bare", Assert.Single(result.Errors));
    }

    [Fact]
    public async Task Import_UnreadableCatalogue_ReturnsTheReasonAndWritesNothing()
    {
        WriteCatalogue("{ broken");
        // Holds every field the previous validation read, so that it cannot fail for another reason
        string file = WriteImportFile("""
            { "Applications": { "Good": { "Name": "Good", "Category": "Utility", "Homepage": "", "DefaultPriority": 50,
              "Sources": { "Winget": "Vendor.Good", "Chocolatey": null, "Store": null, "DirectUrl": null } } } }
            """);

        ApplicationImportResult result = await _service.ImportApplicationsAsync(file, ImportMode.Replace);

        Assert.False(result.Success);
        Assert.NotEmpty(result.Errors);
        Assert.Equal("{ broken", await File.ReadAllTextAsync(_service.DatabasePath));
    }

    [Fact]
    public void UndoOfADeletion_PutsBackEveryStoredField()
        => RunInWpfApplication(async () =>
    {
        WriteCatalogue(CatalogueWithUnshownFields);
        string stored = ReadEntry("Full");
        UndoService undoService = new UndoService();
        using AppCatalogViewModel viewModel = CreateViewModel(undoService);
        EditableApplicationModel application = (await _service.LoadApplicationsAsync()).Single();

        Assert.True(await viewModel.DeleteApplicationWithUndoAsync(application));
        Assert.True(await undoService.UndoAsync());

        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(stored), JsonNode.Parse(ReadEntry("Full"))), ReadEntry("Full"));
    });

    [Fact]
    public void UndoOfADeletion_WhoseIdIsTakenAgain_ReportsAFailure()
        => RunInWpfApplication(async () =>
    {
        WriteCatalogue(CatalogueWithUnshownFields);
        UndoService undoService = new UndoService();
        using AppCatalogViewModel viewModel = CreateViewModel(undoService);
        EditableApplicationModel application = (await _service.LoadApplicationsAsync()).Single();
        Assert.True(await viewModel.DeleteApplicationWithUndoAsync(application));
        Assert.True((await _service.SaveApplicationAsync(application, isNew: true)).Success);

        Assert.False(await undoService.UndoAsync());
    });

    [Fact]
    public void Duplicate_KeepsTheFieldsTheEditorDoesNotShow_AndCanBeUndone()
        => RunInWpfApplication(async () =>
    {
        WriteCatalogue(CatalogueWithUnshownFields);
        UndoService undoService = new UndoService();
        using AppCatalogViewModel viewModel = CreateViewModel(undoService);
        viewModel.SelectedApplication = (await _service.LoadApplicationsAsync()).Single();

        await viewModel.DuplicateCommand.ExecuteAsync(null);

        EditableApplicationModel copy = (await _service.LoadApplicationsAsync()).Single(app => app.AppId != "Full");
        JsonNode entry = JsonNode.Parse(ReadEntry(copy.AppId))!;
        Assert.Equal("WindowsFeature", (string?)entry["InstallMethod"]);
        Assert.Equal("Feature-Name", (string?)entry["Detection"]!["Feature"]);
        Assert.Equal("Other.App", (string?)entry["Dependencies"]![0]);
        Assert.Equal(Loc.AppCatalog_Added, viewModel.StatusMessage);

        Assert.True(await undoService.UndoAsync());
        Assert.Equal("Full", (await _service.LoadApplicationsAsync()).Single().AppId);
        Assert.True(await undoService.RedoAsync());
        Assert.True(JsonNode.DeepEquals(entry, JsonNode.Parse(ReadEntry(copy.AppId))), ReadEntry(copy.AppId));
    });

    private const string CatalogueWithDownload = """
        { "DatabaseVersion": "3.7.2", "LastUpdated": "2026-01-01", "TotalApplications": 1,
          "Categories": {}, "Tags": {}, "Applications": { "Tool": {
            "Name": "Tool", "Category": "Utility", "Dependencies": [ "Other.App" ],
            "Sources": { "Winget": null, "Chocolatey": null, "Store": null,
              "DirectUrl": "https://example.test/old.exe",
              "ExpectedSHA256": "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF" } } } }
        """;

    private const string NewUrl = "https://example.test/new.exe";

    [Fact]
    public void EditOfTheUrl_LeavesNoStaleChecksum_AndUndoAndRedoWriteTheStoredEntries()
        => RunInWpfApplication(async () =>
    {
        WriteCatalogue(CatalogueWithDownload);
        string before = ReadEntry("Tool");
        UndoService undoService = new UndoService();
        using AppCatalogViewModel viewModel = CreateViewModel(undoService);
        viewModel.SelectedApplication = (await _service.LoadApplicationsAsync()).Single();

        await viewModel.EditCommand.ExecuteAsync(null);

        string edited = ReadEntry("Tool");
        JsonNode sources = JsonNode.Parse(edited)!["Sources"]!;
        Assert.Equal(NewUrl, (string?)sources["DirectUrl"]);
        Assert.Null(sources["ExpectedSHA256"]);
        Assert.Equal(Loc.AppCatalog_Updated, viewModel.StatusMessage);

        await viewModel.UndoCommand.ExecuteAsync(null);
        AssertSameEntry(before, ReadEntry("Tool"));
        await viewModel.RedoCommand.ExecuteAsync(null);
        AssertSameEntry(edited, ReadEntry("Tool"));
    });

    [Fact]
    public void UndoAndRedoOfAnEdit_ThatCannotWrite_FailAndSayWhy()
        => RunInWpfApplication(async () =>
    {
        WriteCatalogue(CatalogueWithDownload);
        UndoService undoService = new UndoService();
        using AppCatalogViewModel viewModel = CreateViewModel(undoService);
        viewModel.SelectedApplication = (await _service.LoadApplicationsAsync()).Single();
        await viewModel.EditCommand.ExecuteAsync(null);
        string edited = await File.ReadAllTextAsync(_service.DatabasePath);

        WriteCatalogue("{ broken");
        await viewModel.UndoCommand.ExecuteAsync(null);

        AssertFailureWithReason(Loc.Undo_UndoFailed, undoService.NextUndoDescription!, viewModel.StatusMessage);
        Assert.True(undoService.CanUndo);
        Assert.False(undoService.CanRedo);

        await File.WriteAllTextAsync(_service.DatabasePath, edited);
        await viewModel.UndoCommand.ExecuteAsync(null);
        WriteCatalogue("{ broken");
        await viewModel.RedoCommand.ExecuteAsync(null);

        AssertFailureWithReason(Loc.Undo_RedoFailed, undoService.NextRedoDescription!, viewModel.StatusMessage);
        Assert.True(undoService.CanRedo);
    });

    [Fact]
    public void Save_ThatFails_ShowsTheReasons()
        => RunInWpfApplication(async () =>
    {
        TestDialogService dialogs = new TestDialogService();
        using AppCatalogViewModel viewModel = CreateViewModel(new UndoService(), dialogs);
        EditableApplicationModel withoutSource = new EditableApplicationModel { AppId = "Bare", Name = "Bare", Category = "Utility" };

        Assert.False(await viewModel.SaveApplicationAsync(withoutSource, isNew: true));

        Assert.Contains(Loc.Validation_AtLeastOneSource, viewModel.StatusMessage);
        Assert.Equal(viewModel.StatusMessage, Assert.Single(dialogs.ErrorRequests).Message);
    });

    private static void AssertSameEntry(string expected, string actual)
        => Assert.True(JsonNode.DeepEquals(JsonNode.Parse(expected), JsonNode.Parse(actual)), actual);

    private static void AssertFailureWithReason(string format, string description, string status)
    {
        string[] lines = status.Split(Environment.NewLine);
        Assert.Equal(string.Format(format, description), lines[0]);
        Assert.Equal(Loc.Apps_SaveFailed, lines[1]);
        Assert.True(lines.Length > 2 && lines[2].Length > 0, status);
    }

    // The view model reaches Application.Current when the catalogue or the undo stack changes.
    private static void RunInWpfApplication(Func<Task> test)
        => WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            test().GetAwaiter().GetResult();
        });

    // The editor dialog saves the application before it returns it.
    private AppCatalogViewModel CreateViewModel(IUndoService undoService, IDialogService? dialogService = null)
    {
        Mock<IApplicationEditorDialogService> editor = new Mock<IApplicationEditorDialogService>();
        editor.Setup(dialog => dialog.SavesApplication).Returns(true);
        editor.Setup(dialog => dialog.ShowAddDialogAsync(It.IsAny<EditableApplicationModel?>()))
            .Returns(async (EditableApplicationModel? initial) =>
            {
                ApplicationSaveResult saved = await _service.SaveApplicationAsync(initial!, isNew: true);
                Assert.True(saved.Success, string.Join("; ", saved.ValidationErrors ?? []));
                return initial;
            });
        editor.Setup(dialog => dialog.ShowEditDialogAsync(It.IsAny<EditableApplicationModel>()))
            .Returns(async (EditableApplicationModel application) =>
            {
                application.Sources.DirectUrl = NewUrl;
                ApplicationSaveResult saved = await _service.SaveApplicationAsync(application, isNew: false);
                Assert.True(saved.Success, string.Join("; ", saved.ValidationErrors ?? []));
                return application;
            });

        return new AppCatalogViewModel(
            _service,
            undoService,
            Mock.Of<IPackageVerificationService>(),
            editor.Object,
            dialogService ?? new TestDialogService(),
            Mock.Of<IFileDialogService>());
    }

    private string ReadEntry(string appId)
        => JsonNode.Parse(File.ReadAllText(_service.DatabasePath))!["Applications"]![appId]!.ToJsonString();

    public void Dispose()
    {
        _facade.Dispose();
        _workspace.Dispose();
    }

    private void WriteCatalogue(string content)
    {
        string folder = Path.Combine(_workspace.RepositoryRoot, "Apps", "Database");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "applications.json"), content);
    }

    private string WriteImportFile(string content)
    {
        string path = Path.Combine(_workspace.RootPath, "import.json");
        File.WriteAllText(path, content);
        return path;
    }

    private static void CopyDirectory(string source, string destination)
    {
        Directory.CreateDirectory(destination);
        foreach (string file in Directory.GetFiles(source))
        {
            File.Copy(file, Path.Combine(destination, Path.GetFileName(file)));
        }

        foreach (string child in Directory.GetDirectories(source))
        {
            CopyDirectory(child, Path.Combine(destination, Path.GetFileName(child)));
        }
    }
}
