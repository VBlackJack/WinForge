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

using System.ComponentModel.DataAnnotations;
using System.IO;
using System.Text.Json.Nodes;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// Saving an application in the editor must not erase what the editor does not show.
/// </summary>
public class ApplicationDatabaseRoundTripTests
{
    private const string StoredHash = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF";
    private const string OtherHash = "FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210";

    [Fact]
    public async Task SaveApplicationAsync_EveryCatalogueEntryUnchanged_KeepsTheWholeEntry()
    {
        RepositoryPathService repository = new RepositoryPathService();
        string catalogue = await File.ReadAllTextAsync(repository.GetPath(
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName,
            WinForgePathNames.ApplicationsDatabaseFileName));
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, catalogue, captured);
        JsonObject entries = (JsonObject)JsonNode.Parse(catalogue)!["Applications"]!;
        List<string> failures = [];

        foreach (EditableApplicationModel application in (await service.LoadApplicationsAsync()).ToList())
        {
            captured.Clear();
            ApplicationSaveResult saved = await service.SaveApplicationAsync(application, isNew: false);
            if (!saved.Success)
            {
                failures.Add($"{application.AppId}: not saved ({string.Join("; ", saved.ValidationErrors ?? [])})");
                continue;
            }

            JsonObject written = ReadSavedEntry(captured[0]);
            written.Remove("AppId");

            // A save repeats the enforced hash under its second name; nothing else may differ.
            if (written["Sources"] is JsonObject sources && sources["SHA256"] != null)
            {
                Assert.Equal(sources["ExpectedSHA256"]?.ToString(), sources["SHA256"]!.ToString());
                sources.Remove("SHA256");
            }

            if (!JsonNode.DeepEquals(entries[application.AppId], written))
            {
                failures.Add($"{application.AppId}: {written.ToJsonString()}");
            }
        }

        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
    }

    [Fact]
    public async Task SaveApplicationAsync_EditedFields_ReplaceStoredValuesAndKeepTheRest()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, """
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility", "Notes": "keep",
              "Sources": { "Winget": "Vendor.Tool", "Chocolatey": "tool", "Extra": "keep" },
              "Detection": { "Method": "File", "Path": "C:\\tool.exe", "AlternatePaths": ["C:\\b.exe"] } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.Sources.Chocolatey = null;
        application.Detection!.Path = "C:\\new.exe";

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject written = ReadSavedEntry(captured[0]);
        Assert.Equal("keep", written["Notes"]!.ToString());
        Assert.Equal("keep", written["Sources"]!["Extra"]!.ToString());
        Assert.False(((JsonObject)written["Sources"]!).ContainsKey("Chocolatey"));
        Assert.Equal("C:\\new.exe", written["Detection"]!["Path"]!.ToString());
        Assert.Equal("C:\\b.exe", written["Detection"]!["AlternatePaths"]![0]!.ToString());
    }

    [Theory]
    [InlineData("Winget")]
    [InlineData("Chocolatey")]
    [InlineData("Store")]
    [InlineData("DirectUrl")]
    public async Task SaveApplicationAsync_EmptiedSourceField_DropsThatSourceOnly(string emptied)
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        string other = emptied == "Winget" ? "Chocolatey" : "Winget";
        ApplicationDatabaseService service = CreateService(workspace, $$"""
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "{{emptied}}": "{{SourceValue(emptied)}}", "{{other}}": "{{SourceValue(other)}}" } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        // An emptied text box writes an empty text, not null.
        ClearSource(application.Sources, emptied);

        Assert.True((await service.SaveApplicationAsync(application, isNew: false)).Success);

        JsonObject sources = (JsonObject)ReadSavedEntry(captured[0])["Sources"]!;
        Assert.False(sources.ContainsKey(emptied));
        Assert.Equal(SourceValue(other), sources[other]!.ToString());
    }

    [Fact]
    public async Task SaveApplicationAsync_EverySourceFieldEmptied_IsRefused()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, """
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool" } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        foreach (string name in new[] { "Winget", "Chocolatey", "Store", "DirectUrl" })
        {
            ClearSource(application.Sources, name);
        }

        Assert.False((await service.SaveApplicationAsync(application, isNew: false)).Success);
        Assert.Empty(captured);
    }

    [Fact]
    public async Task SaveApplicationAsync_StoredSourceOptions_AreKeptAsStored()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        const string Winget = """{ "Version": "3.11.9", "Source": "msstore", "AdditionalArgs": "--x" }""";
        const string Chocolatey = """{ "Version": "1.2", "AdditionalArgs": "--y" }""";
        ApplicationDatabaseService service = CreateService(workspace, $$"""
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool", "WingetConfig": {{Winget}}, "ChocolateyConfig": {{Chocolatey}} } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.Name = "Renamed";

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject sources = (JsonObject)ReadSavedEntry(captured[0])["Sources"]!;
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(Winget), sources["WingetConfig"]), sources.ToJsonString());
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(Chocolatey), sources["ChocolateyConfig"]), sources.ToJsonString());
    }

    private static string SourceValue(string source) => source switch
    {
        "Store" => "9WZDNCRFJBMP",
        "DirectUrl" => "https://example.com/tool.exe",
        _ => "Vendor.Tool"
    };

    private static void ClearSource(ApplicationSourcesModel sources, string source)
        => typeof(ApplicationSourcesModel).GetProperty(source)!.SetValue(sources, string.Empty);

    [Fact]
    public async Task SaveApplicationAsync_ChangedMethod_DropsTheOldMethodFields()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, """
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool" },
              "Detection": { "Method": "Command", "Command": "tool --version" } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.Detection!.Method = "File";
        application.Detection.Path = "C:\\tool.exe";

        await service.SaveApplicationAsync(application, isNew: false);

        Assert.False(((JsonObject)ReadSavedEntry(captured[0])["Detection"]!).ContainsKey("Command"));
    }

    [Fact]
    public async Task LoadApplicationsAsync_EveryCatalogueEntry_PassesEditorValidation()
    {
        RepositoryPathService repository = new RepositoryPathService();
        using TestWorkspace workspace = new TestWorkspace();
        ApplicationDatabaseService service = CreateService(
            workspace,
            await File.ReadAllTextAsync(repository.GetPath(
                WinForgePathNames.AppsDirectoryName,
                WinForgePathNames.DatabaseDirectoryName,
                WinForgePathNames.ApplicationsDatabaseFileName)),
            []);
        List<string> failures = [];

        foreach (EditableApplicationModel application in (await service.LoadApplicationsAsync()).ToList())
        {
            ApplicationValidationResult result = await service.ValidateApplicationAsync(application, isNew: false);
            failures.AddRange(result.Errors.Select(error => $"{application.AppId}: {error.Field}: {error.Message}"));

            List<System.ComponentModel.DataAnnotations.ValidationResult> sourceResults = [];
            Validator.TryValidateObject(
                application.Sources,
                new ValidationContext(application.Sources),
                sourceResults,
                validateAllProperties: true);
            failures.AddRange(sourceResults.Select(error => $"{application.AppId}: {error.ErrorMessage}"));
        }

        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
    }

    [Theory]
    [InlineData("Command", "Command", "tool --version")]
    [InlineData("StoreApp", "PackageName", "Vendor.Tool")]
    [InlineData("WindowsFeature", "Feature", "Containers")]
    public async Task SaveApplicationAsync_DetectionTarget_IsReadAndWrittenUnderItsOwnField(
        string method,
        string field,
        string value)
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, $$"""
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool" },
              "Detection": { "Method": "{{method}}", "{{field}}": "{{value}}" } } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        Assert.Equal(value, application.Detection!.Path);
        application.Detection.Path = value + "2";

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject detection = (JsonObject)ReadSavedEntry(captured[0])["Detection"]!;
        Assert.Equal(value + "2", detection[field]!.ToString());
        Assert.False(detection.ContainsKey("Path"));
    }

    [Fact]
    public async Task SaveApplicationAsync_ClearedUpdateSource_IsSentAsNull()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, """
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool" }, "PreferredUpdateSource": "Winget" } } }
            """, captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.PreferredUpdateSource = string.Empty;

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject written = ReadSavedEntry(captured[0]);
        Assert.True(written.TryGetPropertyValue("PreferredUpdateSource", out JsonNode? preferred));
        Assert.Null(preferred);
    }

    [Theory]
    [InlineData("ExpectedSHA256", null, null)]
    [InlineData("SHA256", null, null)]
    [InlineData("ExpectedSHA256", "sha256:" + OtherHash, OtherHash)]
    public async Task SaveApplicationAsync_ChangedDirectUrl_DropsTheHashUnlessANewOneIsTyped(
        string storedField, string? typed, string? expected)
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, DirectEntry(storedField, StoredHash), captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.Sources.DirectUrl = "https://example.com/new.exe";
        if (typed != null)
        {
            application.Sources.DirectDownloadConfig!.Checksum = typed;
        }

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject sources = (JsonObject)ReadSavedEntry(captured[0])["Sources"]!;
        Assert.Equal(expected, sources["SHA256"]?.ToString(), ignoreCase: true);
        Assert.Equal(expected, sources["ExpectedSHA256"]?.ToString(), ignoreCase: true);
        Assert.DoesNotContain(StoredHash, sources.ToJsonString(), StringComparison.OrdinalIgnoreCase);
    }

    [Theory]
    [InlineData("ExpectedSHA256")]
    [InlineData("SHA256")]
    public async Task SaveApplicationAsync_TypedChecksum_IsStoredAsExpectedSha256(string storedField)
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(workspace, DirectEntry(storedField, StoredHash), captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        Assert.Equal("sha256:" + StoredHash, application.Sources.DirectDownloadConfig!.Checksum, ignoreCase: true);
        application.Sources.DirectDownloadConfig.Checksum = "sha256:" + OtherHash;

        await service.SaveApplicationAsync(application, isNew: false);

        JsonObject sources = (JsonObject)ReadSavedEntry(captured[0])["Sources"]!;
        Assert.Equal(OtherHash, sources["ExpectedSHA256"]!.ToString(), ignoreCase: true);
        Assert.Equal(sources["ExpectedSHA256"]!.ToString(), sources["SHA256"]?.ToString());
    }

    [Fact]
    public async Task SaveApplicationAsync_ValidationOptOut_IsKeptWhileTheUrlStays()
    {
        using TestWorkspace workspace = new TestWorkspace();
        List<string> captured = [];
        ApplicationDatabaseService service = CreateService(
            workspace, DirectEntry("ExpectedSHA256", "SKIP_VALIDATION"), captured);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();

        await service.SaveApplicationAsync(application, isNew: false);

        Assert.Equal("SKIP_VALIDATION", ReadSavedEntry(captured[0])["Sources"]!["ExpectedSHA256"]!.ToString());
    }

    private static string DirectEntry(string hashField, string hash)
    {
        return $$"""
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "DirectUrl": "https://example.com/old.exe", "{{hashField}}": "{{hash}}" } } } }
            """;
    }

    private static ApplicationDatabaseService CreateService(
        TestWorkspace workspace,
        string database,
        List<string> captured)
    {
        string directory = Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(directory);
        File.WriteAllText(Path.Join(directory, WinForgePathNames.ApplicationsDatabaseFileName), database);

        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.SetupGet(x => x.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge
            .Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => captured.Add(script))
            .ReturnsAsync("""{"Success":true}""");
        return new ApplicationDatabaseService(bridge.Object);
    }

    private static JsonObject ReadSavedEntry(string script)
    {
        int start = script.IndexOf("@'", StringComparison.Ordinal) + 2;
        int end = script.IndexOf("'@ | ConvertFrom-Json", StringComparison.Ordinal);
        return (JsonObject)JsonNode.Parse(script[start..end])!;
    }
}
