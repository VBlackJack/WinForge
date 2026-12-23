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
using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// An installation that is resumed installs only what the catalogue says today.
/// </summary>
[Collection("WpfApplication")]
public sealed class ResumedDefinitionTests : IDisposable
{
    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly Mock<IPowerShellBridge> _bridge = new Mock<IPowerShellBridge>();
    private readonly List<(string AppId, string? Definition)> _installed = [];

    public ResumedDefinitionTests()
    {
        _bridge.Setup(x => x.InstallApplicationAsync(
                It.IsAny<ApplicationModel>(), It.IsAny<bool>(), It.IsAny<bool>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync((ApplicationModel app, bool _, bool _, Action<string>? _) =>
            {
                lock (_installed)
                {
                    _installed.Add((app.AppId, app.FrozenDefinitionJson));
                }

                return InstallResult.Successful("Installed", "log");
            });
    }

    public void Dispose() => _workspace.Dispose();

    [Fact]
    public async Task AnEqualDefinition_InstallsTheEntryOfTheCatalogue()
    {
        const string Entry = """{"Name":"Tool","Sources":{"Winget":"Contoso.Tool","Chocolatey":"tool"}}""";
        WriteCatalog("""{"Applications":{"Tool":""" + Entry + "}}");
        ApplicationModel app = Stored("Tool", """
            {
              "Sources": { "Chocolatey": "tool", "Winget": "Contoso.Tool" },
              "Name": "Tool"
            }
            """);

        AppInstallationResult result = await Coordinator(Paths()).InstallAsync([app], new AppInstallationOptions(false));

        Assert.Equal(1, result.InstalledCount);
        Assert.Equal(("Tool", Entry), Assert.Single(_installed));
    }

    [Fact]
    public async Task AResumedBatch_RefusesOnlyTheApplicationThatChanged()
    {
        const string Before = """
            {"Applications":{"Changed":{"Name":"Changed","Sources":{"Winget":"Contoso.Old"}},
              "Same":{"Name":"Same","Sources":{"Winget":"Contoso.Same"}}}}
            """;
        string state = Path.Join(_workspace.RootPath, "state");
        BatchResumeService service = new BatchResumeService(state, TimeSpan.FromDays(1), () => DateTimeOffset.UtcNow);
        Guid interrupted = await BeginInterrupted(service, Before, "Changed", "Same");
        WriteCatalog(Before.Replace("Contoso.Old", "Contoso.New", StringComparison.Ordinal));
        BatchResumeService afterRestart = new BatchResumeService(state, TimeSpan.FromDays(1), () => DateTimeOffset.UtcNow);
        AppsViewModel viewModel = Page(afterRestart);

        BatchCheckpoint saved = Assert.IsType<BatchCheckpoint>(await afterRestart.LoadCheckpointAsync(interrupted));
        await viewModel.ResumeBatchAsync(saved);

        Assert.Equal("Same", Assert.Single(_installed).AppId);
        BatchFailure failure = Assert.Single(viewModel.BatchFailures);
        Assert.Equal(("Changed", Loc.InstallResult_DefinitionChanged), (failure.Name, failure.Reason));

        // The record of the resumed batch keeps the reason, and a retry of it is refused again.
        BatchCheckpoint resumed = await OtherCheckpoint(afterRestart, state, interrupted);
        Assert.Equal(Loc.InstallResult_DefinitionChanged, resumed.Observations!["Changed"].Message);
        Assert.Equal(["Changed"], resumed.GetRetryAppIds());
        _installed.Clear();

        await viewModel.ResumeBatchAsync(resumed with { Plan = resumed.GetRetryAppIds(), Completed = [] });

        Assert.Empty(_installed);
        Assert.Equal(Loc.InstallResult_DefinitionChanged, Assert.Single(viewModel.BatchFailures).Reason);
    }

    [Fact]
    public async Task ARemovedApplication_SaysSo_EvenWithAStoredDefinition()
    {
        WriteCatalog("""{"Applications":{}}""");
        ApplicationModel app = Stored("Gone", """{"Name":"Gone"}""");
        Mock<IBatchResumeService> resume = new Mock<IBatchResumeService>();
        BatchOptions? recorded = null;
        resume.Setup(x => x.BeginBatchAsync(
                It.IsAny<BatchOperationKind>(), It.IsAny<IReadOnlyList<string>>(), It.IsAny<BatchOptions>(),
                It.IsAny<CancellationToken>()))
            .Callback((BatchOperationKind _, IReadOnlyList<string> _, BatchOptions options, CancellationToken _) =>
                recorded = options)
            .ReturnsAsync(Guid.NewGuid());

        await Coordinator(Paths(), resume.Object).InstallAsync([app], new AppInstallationOptions(false));

        Assert.Equal(Loc.InstallResult_NotInCatalog, app.ErrorMessage);
        Assert.Empty(_installed);
        // Kept, or the retry of this batch could not be prepared at all.
        Assert.True(recorded!.Definitions!.ContainsKey("Gone"));
    }

    [Fact]
    public async Task AnUnreadableStoredText_FailsAlone()
    {
        WriteCatalog("""{"Applications":{"Broken":{"Name":"Broken"},"Fine":{"Name":"Fine"}}}""");
        ApplicationModel broken = Stored("Broken", "{ not json");
        ApplicationModel fine = new ApplicationModel { AppId = "Fine", Name = "Fine" };

        AppInstallationResult result = await Coordinator(Paths())
            .InstallAsync([broken, fine], new AppInstallationOptions(false));

        Assert.Equal((1, 1), (result.InstalledCount, result.FailedCount));
        Assert.Equal(Loc.InstallResult_DefinitionChanged, broken.ErrorMessage);
        Assert.Equal("Fine", Assert.Single(_installed).AppId);
    }

    [Fact]
    public async Task WithoutACatalogue_AStoredDefinitionDoesNotRun()
    {
        ApplicationModel app = Stored("Tool", """{"Name":"Tool"}""");

        await Coordinator(paths: null).InstallAsync([app], new AppInstallationOptions(false));

        Assert.Equal(Loc.InstallResult_DefinitionChanged, app.ErrorMessage);
        Assert.Empty(_installed);
    }

    private static ApplicationModel Stored(string id, string definition) =>
        new ApplicationModel { AppId = id, Name = id, FrozenDefinitionJson = definition };

    private static async Task<Guid> BeginInterrupted(BatchResumeService service, string catalog, params string[] ids)
    {
        using JsonDocument document = JsonDocument.Parse(catalog);
        BatchOptions options = new(false)
        {
            Definitions = ids.ToDictionary(
                id => id, id => document.RootElement.GetProperty("Applications").GetProperty(id).Clone())
        };
        return await service.BeginBatchAsync(BatchOperationKind.Install, ids, options);
    }

    private static async Task<BatchCheckpoint> OtherCheckpoint(BatchResumeService service, string state, Guid known)
    {
        string other = Assert.Single(
            Directory.GetFiles(state, "batch-*.json"),
            file => !file.Contains(known.ToString("N"), StringComparison.OrdinalIgnoreCase)
                && !file.Contains(known.ToString("D"), StringComparison.OrdinalIgnoreCase));
        Guid id = Guid.Parse(Path.GetFileNameWithoutExtension(other)["batch-".Length..]);
        return Assert.IsType<BatchCheckpoint>(await service.LoadCheckpointAsync(id));
    }

    private AppInstallationCoordinator Coordinator(IRepositoryPathService? paths, IBatchResumeService? resume = null) =>
        new AppInstallationCoordinator(
            _bridge.Object, new MockAppSettingsService(), new TestPauseGate(),
            resume ?? new Mock<IBatchResumeService>().Object, paths);

    private AppsViewModel Page(IBatchResumeService resume)
    {
        _bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync([]);
        _bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        AppsViewModel viewModel = new AppsViewModel(
            _bridge.Object,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            Coordinator(Paths(), resume),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            new TestDialogService());
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    private void WriteCatalog(string json)
    {
        string folder = Path.Join(_workspace.RepositoryRoot, "Apps", "Database");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Join(folder, "applications.json"), json);
    }

    private IRepositoryPathService Paths()
    {
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.Setup(x => x.GetPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([_workspace.RepositoryRoot, .. parts]));
        return paths.Object;
    }
}
