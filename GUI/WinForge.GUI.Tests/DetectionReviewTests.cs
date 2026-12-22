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
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// An installed application must stay visible: Store editions, package ids, truncated
/// or failed winget answers, and Chocolatey leftovers.
/// </summary>
[Collection("ChocolateyRoot")]
public class DetectionReviewTests
{
    private const string Ellipsis = "\u2026";
    private const string ChocolateyRootVariable = "ChocolateyInstall";

    [Theory]
    [InlineData("Spotify", "SpotifyAB.SpotifyMusic")]
    [InlineData("iTunes", "AppleInc.iTunes")]
    [InlineData("Slack", "91750D7E.Slack")]
    [InlineData("Telegram", "TelegramMessengerLLP.TelegramDesktop")]
    [InlineData("VLC", "VideoLAN.VLC")]
    [InlineData("PaintNET", "dotPDNLLC.paint.net")]
    [InlineData("ShareX", "19568ShareX.ShareX")]
    [InlineData("Blender", "BlenderFoundation.Blender")]
    [InlineData("Kodi", "XBMCFoundation.Kodi")]
    [InlineData("Ditto", "60145ScottBrogden.ditto-cp")]
    [InlineData("MusicBee", "50072StevenMayall.MusicBee")]
    public void StoreEdition_IsRecognisedThoughTheRuleSaysAbsent(string appId, string package)
    {
        BatchDetectionResult result = new BatchDetectionResult
        {
            Packages = new Dictionary<string, InstalledPackageInfo>
            {
                [package] = new InstalledPackageInfo { Id = package, Name = package, Source = DetectionSource.AppX }
            },
            RuleResults = new Dictionary<string, InstalledPackageInfo?> { [appId] = null }
        };

        Assert.NotNull(PackageMatcher.FindDetectedPackage(new ApplicationModel { AppId = appId, Name = appId }, result));
    }

    [Theory]
    [InlineData("Python3", "Python.Python.3.13")]
    [InlineData("Python3", "Python.Python.3.14")]
    [InlineData("AdobeAcrobatReader", "Adobe.Acrobat.Reader.32-bit")]
    [InlineData("GoogleChrome", "Google.Chrome.EXE")]
    public void PackageIdAlias_ListedByWinget_ProvesPresence(string appId, string id)
    {
        BatchDetectionResult result = new BatchDetectionResult
        {
            WingetList = $"Something  {id}  3.13.9  winget",
            RuleResults = new Dictionary<string, InstalledPackageInfo?> { [appId] = null }
        };

        InstalledPackageInfo? found = PackageMatcher.FindDetectedPackage(
            new ApplicationModel { AppId = appId, Name = appId }, result);

        Assert.Equal("3.13.9", found?.InstalledVersion);
    }

    [Fact]
    public async Task Scan_ChocolateyFolderWithoutItsPackage_IsNotInstalled()
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ChocolateyRoot chocolatey = new ChocolateyRoot(workspace);
        chocolatey.AddPackage("kept");
        chocolatey.AddFolder("leftover");
        using ScriptedDetectionService service = ScriptedDetectionService.Create(workspace);

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.Contains(result.Packages.Values, package => package.Id == "kept");
        Assert.DoesNotContain(result.Packages.Values, package => package.Id == "leftover");
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Scan_ModulePresentButUseless_FallsBackToTheCli(bool throws)
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ScriptedDetectionService service = ScriptedDetectionService.Create(workspace);
        service.ModuleAvailable = true;
        service.ModuleThrows = throws;
        service.List = "Acme  Acme.Tool  1.0";

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.Equal("Acme  Acme.Tool  1.0", result.WingetList);
    }

    [Fact]
    public async Task Scan_FailedList_IsNotCachedAsNothingListed()
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ScriptedDetectionService service = ScriptedDetectionService.Create(workspace);
        service.List = null;

        await service.GetInstalledPackagesAsync();
        service.List = "Acme  Acme.Tool  1.0";
        BatchDetectionResult second = await service.GetInstalledPackagesAsync();

        Assert.Equal("Acme  Acme.Tool  1.0", second.WingetList);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Scan_TruncatedId_IsSettledByOneExactQuery(bool installed)
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ScriptedDetectionService service = ScriptedDetectionService.Create(workspace);
        service.List = $"Epic Games Launch{Ellipsis}  EpicGames.EpicGamesLaun{Ellipsis}  1.0";
        service.ExactAnswer = installed ? "Epic  EpicGames.EpicGamesLauncher  1.3" : null;

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.Equal(["EpicGames.EpicGamesLauncher"], service.ExactQueries);
        Assert.Equal(installed, result.WingetList.Contains("EpicGames.EpicGamesLauncher", StringComparison.Ordinal));
    }

    [Theory]
    [InlineData("Python.Python.3.12", true)]
    [InlineData("Python.Python.3.13", false)]
    [InlineData("Python.Python.3.1", false)]
    public async Task Updates_OnlyTheIdTheCommandTargetsIsOffered(string updatedId, bool offered)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        Mock<IAppSettingsService> settings = new Mock<IAppSettingsService>();
        ApplicationModel app = new ApplicationModel { AppId = "Python3", Name = "Python 3", CurrentVersion = "3.12.1" };
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                ["Python3"] = new BatchAppStatus(ApplicationStatus.Installed, "3.12.1")
            });
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(
        [
            new UpdateInfo { Id = updatedId, Name = "Python 3", CurrentVersion = "3.12.1", NewVersion = "3.99.0", Source = "winget" }
        ]);
        AppScanCoordinator coordinator = new AppScanCoordinator(bridge.Object, detection.Object, settings.Object);

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(offered ? 1 : 0, result.UpdatesAvailableCount);
    }

    [Fact]
    public async Task Updates_CutId_IsAskedForAlone()
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        Mock<IApplicationDetectionService> detection = new Mock<IApplicationDetectionService>();
        ApplicationModel app = new ApplicationModel { AppId = "EpicGamesLauncher", Name = "Epic", CurrentVersion = "1.0" };
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                [app.AppId] = new BatchAppStatus(ApplicationStatus.Installed, "1.0")
            });
        bridge.Setup(x => x.CheckApplicationUpdateAsync(app))
            .ReturnsAsync(UpdateCheckResult.UpdateAvailable("1.0", "2.0"));
        detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(
        [
            new UpdateInfo { Id = $"EpicGames.EpicGamesLaun{Ellipsis}", Name = "Epic", CurrentVersion = "1.0", NewVersion = "2.0", Source = "winget" }
        ]);
        AppScanCoordinator coordinator = new AppScanCoordinator(
            bridge.Object, detection.Object, new Mock<IAppSettingsService>().Object);

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(1, result.UpdatesAvailableCount);
    }

    private sealed class ChocolateyRoot : IDisposable
    {
        private readonly string? _saved = Environment.GetEnvironmentVariable(ChocolateyRootVariable);
        private readonly string _library;

        public ChocolateyRoot(TestWorkspace workspace)
        {
            string root = Path.Join(workspace.RepositoryRoot, "choco");
            _library = Path.Join(root, "lib");
            Directory.CreateDirectory(_library);
            Environment.SetEnvironmentVariable(ChocolateyRootVariable, root);
        }

        public void AddFolder(string id)
        {
            Directory.CreateDirectory(Path.Join(_library, id));
        }

        public void AddPackage(string id)
        {
            AddFolder(id);
            File.WriteAllText(Path.Join(_library, id, id + ".nupkg"), string.Empty);
        }

        public void Dispose()
        {
            Environment.SetEnvironmentVariable(ChocolateyRootVariable, _saved);
        }
    }

    private sealed class NoPackageProvider : IAppxPackageProvider
    {
        public Task<IReadOnlyList<AppxPackageEntry>> GetPackagesAsync(CancellationToken cancellationToken = default)
        {
            return Task.FromResult<IReadOnlyList<AppxPackageEntry>>([]);
        }

        public void Invalidate()
        {
        }
    }

    private sealed class ScriptedDetectionService : HybridDetectionService
    {
        private ScriptedDetectionService(ILoggerFactory loggerFactory, JsonApplicationDetectionService rules)
            : base(loggerFactory, new RegistryDetectionService(loggerFactory), rules, new NoPackageProvider())
        {
        }

        public bool ModuleAvailable { get; set; }

        public bool ModuleThrows { get; set; }

        public string? List { get; set; } = string.Empty;

        public string? ExactAnswer { get; set; }

        public List<string> ExactQueries { get; } = [];

        public static ScriptedDetectionService Create(TestWorkspace workspace)
        {
            string directory = Path.Join(
                workspace.RepositoryRoot,
                WinForgePathNames.AppsDirectoryName,
                WinForgePathNames.DatabaseDirectoryName);
            Directory.CreateDirectory(directory);
            File.WriteAllText(
                Path.Join(directory, WinForgePathNames.ApplicationsDatabaseFileName),
                """{ "Applications": {} }""");
            LoggerFactory loggerFactory = new LoggerFactory();
            return new ScriptedDetectionService(loggerFactory, new JsonApplicationDetectionService(
                new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]),
                null,
                new DetectionProbe(null, null, new NoPackageProvider())));
        }

        internal override Task<bool> IsWinGetModuleAvailableAsync()
        {
            return Task.FromResult(ModuleAvailable);
        }

        internal override Task<List<InstalledPackageInfo>> GetWinGetPackagesAsync()
        {
            return ModuleThrows
                ? Task.FromException<List<InstalledPackageInfo>>(new InvalidOperationException("module failure"))
                : Task.FromResult(new List<InstalledPackageInfo>());
        }

        internal override Task<string?> QueryCliInstalledListAsync()
        {
            return Task.FromResult(List);
        }

        internal override Task<string?> QueryCliExactAsync(string id)
        {
            ExactQueries.Add(id);
            return Task.FromResult(ExactAnswer);
        }
    }
}
