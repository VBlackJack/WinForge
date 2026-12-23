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
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Moq;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>Runs only where the ANSI code page of Windows differs from UTF-8.</summary>
internal sealed class AnsiFactAttribute : FactAttribute
{
    private const int Utf8CodePage = 65001;

    public AnsiFactAttribute()
    {
        Encoding? ansi = CodePagesEncodingProvider.Instance.GetEncoding(0);
        if (ansi is null || ansi.CodePage == Utf8CodePage)
        {
            Skip = "The ANSI code page of this computer is UTF-8.";
        }
    }
}

public sealed class ProfileTextReaderTests : IDisposable
{
    // Letters shared by the western, central European and Baltic ANSI code pages.
    private const string Name = "Poste \u00E9quip\u00E9";
    private const string Description = "R\u00E9glages du d\u00E9veloppeur";
    private const string AccentedId = "Vendor.\u00C9diteur";

    private const string Source =
        "{\"Name\":\"" + Name + "\",\"Description\":\"" + Description + "\",\"Version\":\"1\"," +
        "\"Inherits\":[],\"Applications\":[\"" + AccentedId + "\"],\"Custom\":\"" + Description + "\"}";

    private readonly TestWorkspace _workspace = new();
    private readonly Mock<IRepositoryPathService> _paths = new();

    public ProfileTextReaderTests()
    {
        Directory.CreateDirectory(_workspace.UserProfilesDirectory);
        _paths.SetupGet(service => service.UserProfilesDirectory).Returns(_workspace.UserProfilesDirectory);
        _paths.SetupGet(service => service.DefaultProfilesDirectory).Returns(_workspace.UserProfilesDirectory);
    }

    private string ProfilePath => Path.Combine(_workspace.UserProfilesDirectory, "Probe.json");

    public void Dispose() => _workspace.Dispose();

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Utf8IsReadWithOrWithoutByteOrderMark(bool byteOrderMark)
    {
        File.WriteAllText(ProfilePath, Source, new UTF8Encoding(byteOrderMark));

        Assert.Equal(Source, ProfileTextReader.Read(ProfilePath));
        Assert.Equal(Source, await ProfileTextReader.ReadAsync(ProfilePath));
    }

    [AnsiFact]
    public async Task BytesThatAreNotUtf8AreReadWithTheAnsiCodePage()
    {
        WriteAnsi(Source);

        Assert.Equal(Source, ProfileTextReader.Read(ProfilePath));
        Assert.Equal(Source, await ProfileTextReader.ReadAsync(ProfilePath));
    }

    [Fact]
    public async Task AnEmptyFileIsAnEmptyText()
    {
        File.WriteAllBytes(ProfilePath, []);

        Assert.Equal(string.Empty, ProfileTextReader.Read(ProfilePath));
        Assert.Equal(string.Empty, await ProfileTextReader.ReadAsync(ProfilePath));
    }

    [Fact]
    public async Task AMissingFileFailsAsItDidBefore()
    {
        Assert.Throws<FileNotFoundException>(() => ProfileTextReader.Read(ProfilePath));
        await Assert.ThrowsAsync<FileNotFoundException>(() => ProfileTextReader.ReadAsync(ProfilePath));
    }

    [AnsiFact]
    public async Task AnAnsiProfileIsLoadedWithItsAccents()
    {
        WriteAnsi(Source);
        ProfileManagementServiceImpl service = CreateService();

        foreach (DeploymentProfileModel profile in new[]
        {
            await service.GetRawProfileAsync("Probe"),
            await service.LoadProfileAsync("Probe")
        })
        {
            Assert.Equal(Name, profile.Name);
            Assert.Equal(Description, profile.Description);
        }
    }

    [AnsiFact]
    public async Task SavingAnAnsiProfileWritesUtf8WithItsAccents()
    {
        WriteAnsi(Source);

        await CreateService().SaveProfileAsync("Probe", Description + " modifi\u00E9s", null, [AccentedId]);

        using JsonDocument saved = ReadSavedAsStrictUtf8();
        Assert.Equal(Description + " modifi\u00E9s", saved.RootElement.GetProperty("Description").GetString());
        Assert.Equal(Description, saved.RootElement.GetProperty("Custom").GetString());
    }

    [AnsiFact]
    public void WritingOverAnAnsiProfileKeepsTheAccentsOfUneditedProperties()
    {
        WriteAnsi(Source);

        ProfileJsonWriter.Write(ProfilePath, new Dictionary<string, object> { ["Version"] = "2" });

        using JsonDocument saved = ReadSavedAsStrictUtf8();
        Assert.Equal(Name, saved.RootElement.GetProperty("Name").GetString());
        Assert.Equal(Description, saved.RootElement.GetProperty("Custom").GetString());
    }

    [AnsiFact]
    public async Task AnAnsiExportedProfileIsImportedWithItsAccents()
    {
        WriteAnsi("{\"name\":\"" + Name + "\",\"description\":\"" + Description + "\",\"applications\":[]}");

        ExportedProfile? profile = await new ProfileExportService().ImportFromFileAsync(ProfilePath);

        Assert.NotNull(profile);
        Assert.Equal(Name, profile.Name);
        Assert.Equal(Description, profile.Description);
    }

    [AnsiFact]
    public async Task TheApplicationsEditorKeepsTheAccentsOfAnAnsiProfile()
    {
        WriteAnsi(Source);
        AppsViewModel model = CreateAppsViewModel();

        object snapshot = await InvokeAsync(model, "ReadProfileEditSnapshotAsync", "Probe");
        await (Task)Method("WriteProfileEditSnapshotAsync").Invoke(model, [snapshot, new List<string> { AccentedId }])!;

        Assert.Equal(Description, snapshot.GetType().GetProperty("Description")!.GetValue(snapshot));
        using JsonDocument saved = ReadSavedAsStrictUtf8();
        Assert.Equal(Name, saved.RootElement.GetProperty("Name").GetString());
        Assert.Equal(Description, saved.RootElement.GetProperty("Custom").GetString());
        Assert.Equal(
            new UTF8Encoding(false).GetBytes(Source),
            File.ReadAllBytes(ProfilePath + ".bak"));
    }

    [AnsiFact]
    public async Task TheApplicationIdsOfAnAnsiProfileAreReadWithTheirAccents()
    {
        WriteAnsi(Source);
        IReadOnlyList<string> directories = [_workspace.UserProfilesDirectory];

        object direct = await InvokeAsync(null, "ReadProfileAppIdsFromJsonAsync", directories, "Probe");
        object resolved = await InvokeAsync(
            CreateAppsViewModel(), "ResolveProfileInheritanceAsync", directories, "Probe");

        Assert.Equal([AccentedId], Assert.IsType<List<string>>(direct));
        Assert.Equal([AccentedId], Assert.IsType<HashSet<string>>(resolved));
    }

    private void WriteAnsi(string text) =>
        File.WriteAllBytes(ProfilePath, CodePagesEncodingProvider.Instance.GetEncoding(0)!.GetBytes(text));

    private JsonDocument ReadSavedAsStrictUtf8()
    {
        byte[] bytes = File.ReadAllBytes(ProfilePath);
        Assert.NotEqual((byte)0xEF, bytes[0]);
        return JsonDocument.Parse(new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes));
    }

    private ProfileManagementServiceImpl CreateService()
    {
        Mock<IVersionService> versions = new();
        versions.Setup(service => service.GetWinForgeVersionAsync()).ReturnsAsync("2026081201");
        return new ProfileManagementServiceImpl(_paths.Object,
            Mock.Of<IPowerShellExecutionService>(), Mock.Of<IApplicationCacheService>(), versions.Object);
    }

    private AppsViewModel CreateAppsViewModel()
    {
        AppsViewModel model = (AppsViewModel)RuntimeHelpers.GetUninitializedObject(typeof(AppsViewModel));
        SetField(model, "_pathService", _paths.Object);
        SetField(model, "_profileInheritanceCache", new Dictionary<string, List<string>>());
        SetField(model, "_rawProfileAppIdsCache", new Dictionary<string, List<string>>());
        return model;
    }

    private static void SetField(AppsViewModel model, string name, object value) =>
        typeof(AppsViewModel).GetField(name, BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(model, value);

    private static MethodInfo Method(string name) => typeof(AppsViewModel).GetMethod(
        name, BindingFlags.Instance | BindingFlags.Static | BindingFlags.NonPublic)!;

    private static async Task<object> InvokeAsync(AppsViewModel? model, string name, params object[] arguments)
    {
        Task task = (Task)Method(name).Invoke(model, arguments)!;
        await task;
        return task.GetType().GetProperty("Result")!.GetValue(task)!;
    }
}
