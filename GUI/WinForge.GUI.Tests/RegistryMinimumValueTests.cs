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
using System.Text.Json.Nodes;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// A Registry rule may ask for a whole number at least equal to a minimum.
/// </summary>
public class RegistryMinimumValueTests
{
    // Read only. CurrentMajorVersionNumber is 10 on every supported Windows.
    private const string Path = @"HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion";

    [Theory]
    [InlineData("CurrentMajorVersionNumber", "10", DetectionOutcome.Found)]
    [InlineData("CurrentMajorVersionNumber", "9", DetectionOutcome.Found)]
    [InlineData("CurrentMajorVersionNumber", "11", DetectionOutcome.NotFound)]
    [InlineData("ProductName", "1", DetectionOutcome.NotFound)]
    [InlineData("CurrentMajorVersionNumber", "\"ten\"", DetectionOutcome.NotFound)]
    [InlineData("WinforgeAbsent", "1", DetectionOutcome.NotFound)]
    public async Task ProbeAsync_ComparesTheRegistryValueWithTheMinimum(
        string value,
        string minimum,
        DetectionOutcome expected)
    {
        // A VersionKey must not hide the comparison, as in the .NET Framework rule.
        DetectionConfiguration rule = JsonSerializer.Deserialize<DetectionConfiguration>($$"""
            { "Method": "Registry", "Path": {{JsonSerializer.Serialize(Path)}},
              "RegistryValue": "{{value}}", "MinimumValue": {{minimum}}, "VersionKey": "CurrentBuildNumber" }
            """)!;
        DetectionProbe probe = new DetectionProbe(null, new RepositoryPathService());

        DetectionProbeResult result = await probe.ProbeAsync(rule, PathValidationPolicy.Strict);

        Assert.Equal(expected, result.Outcome);
    }

    [Fact]
    public async Task SaveApplicationAsync_EditedRule_KeepsTheMinimumValue()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string directory = System.IO.Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(directory);
        File.WriteAllText(System.IO.Path.Join(directory, WinForgePathNames.ApplicationsDatabaseFileName), """
            { "Applications": { "Tool": { "Name": "Tool", "Category": "Utility",
              "Sources": { "Winget": "Vendor.Tool" },
              "Detection": { "Method": "Registry", "Path": "HKLM:\\SOFTWARE\\Vendor",
                "RegistryValue": "Release", "MinimumValue": 533320 } } } }
            """);
        List<string> captured = [];
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.SetupGet(x => x.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge
            .Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => captured.Add(script))
            .ReturnsAsync("""{"Success":true}""");
        ApplicationDatabaseService service = new ApplicationDatabaseService(bridge.Object);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        application.Detection!.Path = @"HKLM:\SOFTWARE\Vendor\Changed";

        await service.SaveApplicationAsync(application, isNew: false);

        int start = captured[0].IndexOf("@'", StringComparison.Ordinal) + 2;
        int end = captured[0].IndexOf("'@ | ConvertFrom-Json", StringComparison.Ordinal);
        JsonNode rule = JsonNode.Parse(captured[0][start..end])!["Detection"]!;
        Assert.Equal(533320, rule["MinimumValue"]!.GetValue<int>());
        Assert.Equal("Release", rule["RegistryValue"]!.ToString());
    }
}
