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
using CommunityToolkit.Mvvm.Messaging;
using Microsoft.Extensions.DependencyInjection;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>
/// What the window leaves on disk once an accepted resume ends.
/// </summary>
[Collection("WpfApplication")]
public sealed class MainWindowResumeTests : IDisposable
{
    private readonly TestWorkspace _workspace = new TestWorkspace();

    public void Dispose() => _workspace.Dispose();

    [Fact]
    public async Task AnAcceptedResume_KeepsOnlyTheUnknownId()
    {
        BatchCheckpoint kept = Assert.Single(await Resume("Mine", "Git"));

        Assert.Equal(["Mine"], kept.Plan);
        Assert.Empty(kept.Completed);
    }

    [Fact]
    public async Task AnAcceptedResume_OfARemovedIdAlone_LeavesNoCheckpoint()
        => Assert.Empty(await Resume("Hyper"));

    private async Task<IReadOnlyList<BatchCheckpoint>> Resume(params string[] ids)
    {
        string config = Path.Join(_workspace.RepositoryRoot, "Config");
        Directory.CreateDirectory(config);
        File.WriteAllText(
            Path.Join(config, RemovedApplications.ListFileName),
            """{ "applications": { "Hyper": { "name": "Hyper", "reason": "discontinued" } } }""");
        BatchResumeService resume = new BatchResumeService(
            Path.Join(_workspace.RootPath, "state"), TimeSpan.FromDays(1), () => DateTimeOffset.UtcNow);
        await resume.BeginBatchAsync(BatchOperationKind.Uninstall, ids, new BatchOptions(false));
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        bridge.Setup(x => x.GetAllApplicationsAsync())
            .ReturnsAsync([new ApplicationModel { AppId = "Git", Name = "Git", IsSelected = false }]);
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueYesNoCancelResult(true);
        // Not disposed: the list of the Applications page only lets the thread that made it empty it.
        ServiceProvider provider = new ServiceCollection()
            .AddWinForgeServices()
            .AddSingleton<IBatchResumeService>(resume)
            .AddSingleton(bridge.Object)
            .AddSingleton<IAppSettingsService>(new MockAppSettingsService())
            .AddSingleton<IDeploymentStateService>(new MockDeploymentStateService())
            .AddSingleton<IAppUninstallCoordinator>(new TestAppUninstallCoordinator())
            .AddSingleton<IDialogService>(dialogs)
            .AddSingleton<IToastService>(new TestToastService())
            .BuildServiceProvider();
        MainWindowViewModel window = provider.GetRequiredService<MainWindowViewModel>();
        try
        {
            await window.PromptBatchResumeIfPendingAsync(dialogs);
        }
        finally
        {
            WeakReferenceMessenger.Default.UnregisterAll(window.AppsViewModel);
        }

        // A resume that failed would say so, and would keep the original checkpoint.
        Assert.Empty(dialogs.InfoRequests);
        return await resume.ListPendingAsync();
    }
}
