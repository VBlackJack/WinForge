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
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A saved profile may name an application the catalogue no longer has.
/// </summary>
public class ProfileMissingApplicationTests
{
    [Fact]
    public async Task LoadProfileAsync_UnknownApplication_IsLabelledAndNotSelected()
    {
        using TestWorkspace workspace = new TestWorkspace();
        RepositoryPathService pathService = new RepositoryPathService(
            workspace.RepositoryRoot, [workspace.UserDataBasePath]);
        Directory.CreateDirectory(pathService.UserProfilesDirectory);
        string profilePath = Path.Join(pathService.UserProfilesDirectory, "Work.json");
        const string profileJson = """{ "Name": "Work", "Applications": ["Gone.App"] }""";
        File.WriteAllText(profilePath, profileJson);
        ProfileManagementServiceImpl service = new ProfileManagementServiceImpl(
            pathService,
            Mock.Of<IPowerShellExecutionService>(),
            Mock.Of<IApplicationCacheService>(),
            Mock.Of<IVersionService>());

        DeploymentProfileModel profile = await service.LoadProfileAsync("Work");

        ApplicationModel application = Assert.Single(profile.Applications);
        Assert.False(application.IsSelected);
        Assert.Equal(Loc.Profile_App_NotInCatalog, application.Category);
        Assert.NotEmpty(application.Category);
        Assert.Equal(profileJson, File.ReadAllText(profilePath));
    }
}

/// <summary>
/// The update cache only keeps successful answers.
/// </summary>
public class UpdateCacheTests
{
    [Fact]
    public async Task GetAvailableUpdatesAsync_FailedCheck_IsRetried()
    {
        using ScriptedDetectionService service = Create(new UpdateQueryResult(false, []));

        await service.GetAvailableUpdatesAsync();
        await service.GetAvailableUpdatesAsync();

        Assert.Equal(2, service.CliCalls);
    }

    [Fact]
    public async Task GetAvailableUpdatesAsync_SuccessfulEmptyAnswer_IsCached()
    {
        using ScriptedDetectionService service = Create(new UpdateQueryResult(true, []));

        await service.GetAvailableUpdatesAsync();
        await service.GetAvailableUpdatesAsync();

        Assert.Equal(1, service.CliCalls);
    }

    private static ScriptedDetectionService Create(UpdateQueryResult cliAnswer)
    {
        RepositoryPathService pathService = new RepositoryPathService();
        LoggerFactory loggerFactory = new LoggerFactory();
        return new ScriptedDetectionService(
            loggerFactory,
            new RegistryDetectionService(loggerFactory),
            new JsonApplicationDetectionService(pathService, loggerFactory),
            cliAnswer);
    }

    private sealed class ScriptedDetectionService : HybridDetectionService
    {
        private readonly UpdateQueryResult _cliAnswer;

        public ScriptedDetectionService(
            ILoggerFactory loggerFactory,
            RegistryDetectionService registryService,
            JsonApplicationDetectionService jsonDetectionService,
            UpdateQueryResult cliAnswer)
            : base(loggerFactory, registryService, jsonDetectionService)
        {
            _cliAnswer = cliAnswer;
        }

        public int CliCalls { get; private set; }

        internal override Task<UpdateQueryResult?> QueryModuleUpdatesAsync()
        {
            return Task.FromResult<UpdateQueryResult?>(null);
        }

        internal override Task<UpdateQueryResult> QueryCliUpdatesAsync()
        {
            CliCalls++;
            return Task.FromResult(_cliAnswer);
        }
    }
}
