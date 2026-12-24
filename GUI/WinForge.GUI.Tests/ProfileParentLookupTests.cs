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
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// A parent may be written with the .json extension of its file, as the engine accepts it.
/// </summary>
public sealed class ProfileParentLookupTests : IDisposable
{
    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly RepositoryPathService _paths;
    private readonly ProfileManagementServiceImpl _service;

    public ProfileParentLookupTests()
    {
        _paths = new RepositoryPathService(_workspace.RepositoryRoot, [_workspace.UserDataBasePath]);
        Directory.CreateDirectory(_paths.UserProfilesDirectory);
        _service = new ProfileManagementServiceImpl(
            _paths,
            Mock.Of<IPowerShellExecutionService>(),
            Mock.Of<IApplicationCacheService>(),
            Mock.Of<IVersionService>());
    }

    public void Dispose() => _workspace.Dispose();

    [Theory]
    [InlineData("Base.json")]
    [InlineData("Base.JSON")]
    public async Task Parent_WrittenWithItsExtension_IsFound(string parent)
    {
        Write("Base", null, "Git.Git");
        Write("Child", parent, "Google.Chrome");

        DeploymentProfileModel child = await _service.GetResolvedProfileAsync("Child");

        Assert.Equal(["Git.Git", "Google.Chrome"], Ids(child));
    }

    [Fact]
    public async Task Parent_WithItsOwnDoubleExtensionFile_WinsOverTheShorterName()
    {
        Write("x", null, "Short.App");
        Write("x.json", null, "Long.App");
        Write("Child", "x.json", "Google.Chrome");

        DeploymentProfileModel child = await _service.GetResolvedProfileAsync("Child");

        Assert.Equal(["Google.Chrome", "Long.App"], Ids(child));
    }

    [Theory]
    [InlineData("Self.json")]
    [InlineData("self")]
    public async Task Profile_NamingItself_IsACycle(string parent)
    {
        Write("Self", parent, "Git.Git");

        DeploymentProfileModel profile = await _service.GetResolvedProfileAsync("Self");

        Assert.Empty(profile.InheritedFrom);
        Assert.Equal(["Git.Git"], Ids(profile));
    }

    [Fact]
    public async Task Save_OfANameEndingInJson_TakesNothingFromTheShorterProfile()
    {
        File.WriteAllText(FilePath("x"), """{ "Name": "x", "Owner": "kept by x" }""");

        await _service.SaveProfileAsync("x.json", "new", null, []);

        Assert.DoesNotContain("kept by x", File.ReadAllText(FilePath("x.json")), StringComparison.Ordinal);
    }

    private static IEnumerable<string> Ids(DeploymentProfileModel profile) =>
        profile.Applications.Select(app => app.AppId).Order(StringComparer.Ordinal);

    private string FilePath(string name) => Path.Join(_paths.UserProfilesDirectory, name + ".json");

    private void Write(string name, string? parent, string appId)
    {
        string inherits = parent == null ? string.Empty : $"\"{parent}\"";
        File.WriteAllText(FilePath(name), $$"""{ "Inherits": [{{inherits}}], "Applications": ["{{appId}}"] }""");
    }
}
