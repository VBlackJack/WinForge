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
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// Cleaning up after an uninstall must never delete a program, an edit must not lose what
/// the editor does not show, and a timeout is not an absence.
/// </summary>
[Collection("ChocolateyRoot")]
public class ReviewSafetyTests
{
    private const string Cleanup = "choco uninstall acme -y --skip-autouninstaller --skip-powershell";
    private const string Hash = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF";

    [Fact]
    public async Task Uninstall_RegistrationOnlyLeftover_IsRemoved()
    {
        using UninstallFixture fixture = new UninstallFixture();
        fixture.AddFile("acme", "tools", "chocolateyInstall.ps1");
        fixture.AddFile("acme", "tools", "LICENSE.txt");
        fixture.AddFile("acme", "legal", "readme.md");

        InstallResult result = await fixture.UninstallAsync();

        Assert.True(result.Success);
        Assert.Equal([Cleanup], fixture.ChocolateyCalls);
        Assert.DoesNotContain("choco uninstall", result.Message, StringComparison.Ordinal);
        Assert.Null(result.Notice);
    }

    [Theory]
    [InlineData("registry")]
    [InlineData("winget list")]
    [InlineData("rule")]
    [InlineData("rule undecided")]
    [InlineData("incomplete scan")]
    [InlineData("program in the package")]
    [InlineData("dependent package")]
    [InlineData("unreadable package")]
    public async Task Uninstall_AnyDoubt_LeavesChocolateyAloneAndSaysSo(string doubt)
    {
        using UninstallFixture fixture = new UninstallFixture();
        switch (doubt)
        {
            case "registry":
                fixture.Packages["Acme"] = new InstalledPackageInfo { Id = "Acme", Name = "Acme 2.0", Source = DetectionSource.Registry };
                break;
            case "winget list":
                fixture.WingetList = "Acme  Vendor.Acme  2.0  winget";
                break;
            case "rule":
                fixture.RuleAnswer = new InstalledPackageInfo { Id = "Acme", Name = "Acme", Source = DetectionSource.File };
                break;
            case "rule undecided":
                fixture.RuleDecided = false;
                break;
            case "incomplete scan":
                fixture.Complete = false;
                break;
            case "program in the package":
                fixture.AddFile("acme", "tools", "acme.exe");
                break;
            case "dependent package":
                fixture.AddDependent("acme.plugin", "Acme");
                break;
            default:
                fixture.AddFile("broken", "broken.nupkg");
                break;
        }

        InstallResult result = await fixture.UninstallAsync();

        Assert.True(result.Success);
        Assert.Empty(fixture.ChocolateyCalls);
        Assert.Equal(
            string.Format(System.Globalization.CultureInfo.CurrentCulture, Loc.UninstallResult_ChocolateyStillListed, "Acme", "acme"),
            result.Message);
        Assert.Equal(result.Message, result.Notice);
    }

    [Fact]
    public async Task Uninstall_UnreadableChocolatey_StaysASuccess()
    {
        using UninstallFixture fixture = new UninstallFixture();
        fixture.RegistrationThrows = true;

        InstallResult result = await fixture.UninstallAsync();

        Assert.True(result.Success);
        Assert.Empty(fixture.ChocolateyCalls);
    }

    [Fact]
    public async Task Uninstall_FailedCleanup_SaysChocolateyStillListsIt()
    {
        using UninstallFixture fixture = new UninstallFixture();
        fixture.ChocolateySucceeds = false;

        InstallResult result = await fixture.UninstallAsync();

        Assert.True(result.Success);
        Assert.Contains("choco uninstall acme", result.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Editor_ChangedDetectionMethod_KeepsAliasesAndStorePackageNames()
    {
        JsonNode saved = await SaveAsync("""
            "Sources": { "Winget": "Vendor.Tool" },
            "Detection": { "Method": "Command", "Command": "tool --version",
              "Aliases": ["Vendor.Tool.Beta"], "StorePackageNames": ["Vendor.Tool"] }
            """, application =>
        {
            application.Detection!.Method = "File";
            application.Detection.Path = "C:\\tool.exe";
        });

        Assert.Equal("Vendor.Tool.Beta", saved["Detection"]!["Aliases"]![0]!.ToString());
        Assert.Equal("Vendor.Tool", saved["Detection"]!["StorePackageNames"]![0]!.ToString());
        Assert.Null(saved["Detection"]!["Command"]);
    }

    [Fact]
    public async Task Editor_ChangedUrl_DropsAHashHeldOnlyByTheDownloadConfiguration()
    {
        JsonNode saved = await SaveAsync($$"""
            "Sources": { "DirectUrl": "https://example.com/old.exe",
              "DirectDownloadConfig": { "InstallerType": "exe", "Checksum": "sha256:{{Hash}}" } }
            """, application => application.Sources.DirectUrl = "https://example.com/new.exe");

        Assert.DoesNotContain(Hash, saved["Sources"]!.ToJsonString(), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task Probe_CommandStoppedByItsTimeLimit_IsUndetermined()
    {
        DetectionProbe probe = new DetectionProbe(null, new RepositoryPathService(), null, new TimedOutRunner());

        DetectionProbeResult result = await probe.ProbeAsync(
            new DetectionConfiguration { Method = "Command", Command = "git --version" },
            PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Error, result.Outcome);
    }

    private static async Task<JsonNode> SaveAsync(string entry, Action<EditableApplicationModel> edit)
    {
        using TestWorkspace workspace = new TestWorkspace();
        WriteDatabase(workspace, """{ "Applications": { "Tool": { "Name": "Tool", "Category": "Utility", """ + entry + " } } }");
        List<string> captured = [];
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.SetupGet(x => x.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge
            .Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => captured.Add(script))
            .ReturnsAsync("""{"Success":true}""");
        ApplicationDatabaseService service = new ApplicationDatabaseService(bridge.Object);
        EditableApplicationModel application = (await service.LoadApplicationsAsync()).Single();
        edit(application);

        await service.SaveApplicationAsync(application, isNew: false);

        int start = captured[0].IndexOf("@'", StringComparison.Ordinal) + 2;
        int end = captured[0].IndexOf("'@ | ConvertFrom-Json", StringComparison.Ordinal);
        return JsonNode.Parse(captured[0][start..end])!;
    }

    private static void WriteDatabase(TestWorkspace workspace, string database)
    {
        string directory = Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(directory);
        File.WriteAllText(Path.Join(directory, WinForgePathNames.ApplicationsDatabaseFileName), database);
    }

    private sealed class TimedOutRunner : IDetectionProcessRunner
    {
        public Task<DetectionProcessResult> RunAsync(ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken)
        {
            return Task.FromResult(new DetectionProcessResult(0, string.Empty, string.Empty, TimedOut: true));
        }
    }

    /// <summary>A fake Chocolatey library, scan and command runner: choco is never run.</summary>
    private sealed class UninstallFixture : IDisposable
    {
        private const string RootVariable = "ChocolateyInstall";
        private readonly string? _saved = Environment.GetEnvironmentVariable(RootVariable);
        private readonly TestWorkspace _workspace = new TestWorkspace();
        private readonly string _library;

        public UninstallFixture()
        {
            string root = Path.Join(_workspace.RepositoryRoot, "choco");
            _library = Path.Join(root, "lib");
            Environment.SetEnvironmentVariable(RootVariable, root);
            AddFile("acme", "acme.nupkg");
            AddFile("acme", "acme.nuspec");
        }

        public Dictionary<string, InstalledPackageInfo> Packages { get; } = new(StringComparer.OrdinalIgnoreCase)
        {
            // The registration being cleaned is not a sign that the application is there.
            [@"chocolatey\acme"] = new InstalledPackageInfo { Id = "acme", Name = "acme", Source = DetectionSource.Chocolatey }
        };

        public string WingetList { get; set; } = string.Empty;

        public InstalledPackageInfo? RuleAnswer { get; set; }

        public bool RuleDecided { get; set; } = true;

        public bool Complete { get; set; } = true;

        public bool RegistrationThrows { get; set; }

        public bool ChocolateySucceeds { get; set; } = true;

        public List<string> ChocolateyCalls { get; } = [];

        public void AddFile(string package, params string[] parts)
        {
            string path = Path.Join([_library, package, .. parts]);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, string.Empty);
        }

        public void AddDependent(string package, string dependency)
        {
            AddFile(package, package + ".nupkg");
            File.WriteAllText(Path.Join(_library, package, package + ".nuspec"), $$"""
                <?xml version="1.0"?>
                <package xmlns="http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd">
                  <metadata><id>{{package}}</id><dependencies><dependency id="{{dependency}}" /></dependencies></metadata>
                </package>
                """);
        }

        public async Task<InstallResult> UninstallAsync()
        {
            using JsonDocument document = JsonDocument.Parse(
                """{ "Name": "Acme", "Sources": { "Winget": "Vendor.Acme", "Chocolatey": "acme" } }""");
            JsonElement entry = document.RootElement.Clone();
            Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
            cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out It.Ref<JsonElement>.IsAny))
                .Returns((string id, out JsonElement data) =>
                {
                    data = entry;
                    return true;
                });
            Dictionary<string, InstalledPackageInfo?> rules = new(StringComparer.OrdinalIgnoreCase);
            if (RuleDecided)
            {
                rules["Acme"] = RuleAnswer;
            }

            Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
            detection.Setup(x => x.GetInstalledPackagesAsync(true)).ReturnsAsync(new BatchDetectionResult
            {
                Packages = Packages,
                RuleResults = rules,
                WingetList = WingetList,
                IsComplete = Complete
            });
            Service service = new Service(
                this,
                new RepositoryPathService(_workspace.RepositoryRoot, [_workspace.UserDataBasePath]),
                cache.Object,
                detection.Object);

            return await service.UninstallApplicationAsync(new ApplicationModel { AppId = "Acme", Name = "Acme" });
        }

        public void Dispose()
        {
            Environment.SetEnvironmentVariable(RootVariable, _saved);
            _workspace.Dispose();
        }

        private sealed class Service : ApplicationManagementServiceImpl
        {
            private readonly UninstallFixture _fixture;

            public Service(
                UninstallFixture fixture,
                IRepositoryPathService pathService,
                IApplicationCacheService cacheService,
                IApplicationDetectionService detectionService)
                : base(
                    pathService,
                    new Mock<IPowerShellExecutionService>().Object,
                    cacheService,
                    detectionService,
                    new ApplicationLauncher(cacheService),
                    // Never the Chocolatey of the machine: judging it rewrites ChocolateyInstall.
                    chocolatey: FakeChocolatey.At(@"C:\judged\choco.exe"))
            {
                _fixture = fixture;
            }

            internal override bool IsChocolateyPackageRegistered(string package)
            {
                return _fixture.RegistrationThrows
                    ? throw new UnauthorizedAccessException("denied")
                    : base.IsChocolateyPackageRegistered(package);
            }

            protected override Task<(bool Success, int ExitCode, string Output)> ExecuteUninstallCommandAsync(
                string command,
                string arguments,
                StringBuilder logBuilder)
            {
                if (command != "choco")
                {
                    return Task.FromResult((true, 0, string.Empty));
                }

                _fixture.ChocolateyCalls.Add($"{command} {arguments}");
                return Task.FromResult((_fixture.ChocolateySucceeds, _fixture.ChocolateySucceeds ? 0 : 1, string.Empty));
            }
        }
    }
}
