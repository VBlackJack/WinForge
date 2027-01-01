/*
 * Copyright 2027 Julien Bombled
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
using Microsoft.Extensions.DependencyInjection;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Coordinators.Internal;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.ReleaseAges;
using WinForge.GUI.Services.Resume;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// "Scan for Updates" asks winget once for everything; what it does not answer clears nothing.
/// </summary>
public class BatchAnswerTests
{
    private const string Table =
        "Name      Id          Version  Available  Source\n" +
        "-------------------------------------------------\n" +
        "Thing     Some.Thing  1.0      2.0        winget\n";

    private const string GermanTable =
        "Name      ID          Version  Verf\u00FCgbar  Quelle\n" +
        "-------------------------------------------------\n" +
        "Thing     Some.Thing  1.0      2.0        winget\n";

    private const string UnknownTable =
        "Nom       Identifiant Fassung  Neu        Herkunft\n" +
        "-------------------------------------------------\n" +
        "Thing     Some.Thing  1.0      2.0        winget\n";

    [Theory]
    [InlineData(0, Table, true, 1)]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork, Table, false, 1)]
    [InlineData(0, "", true, 0)]
    [InlineData(PackageManagerExitCodes.Winget.NoPackageFound, "No installed package found.\n", true, 0)]
    [InlineData(PackageManagerExitCodes.Winget.UpdateNotApplicable, "No applicable update found.\n", true, 0)]
    [InlineData(0, GermanTable, true, 1)]
    [InlineData(0, UnknownTable, false, 0)]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork, "", false, 0)]
    [InlineData(PackageManagerExitCodes.Winget.InternalError, "", false, 0)]
    public void UpgradeAnswer_IsJudgedOnExitCodeAndOutput(int exitCode, string output, bool succeeded, int rows)
    {
        UpdateQueryResult result = HybridDetectionService.ReadWingetUpgradeResult(exitCode, output);

        Assert.Equal(succeeded, result.Succeeded);
        Assert.Equal(rows, result.Updates.Count);
    }

    [Fact]
    public async Task PartialAnswer_ReturnsItsRows_IsFlaggedAndNotCached()
    {
        using ScriptedWinget service = ScriptedWinget.Create(
            new WingetProcessRun(PackageManagerExitCodes.Winget.NoNetwork, Table),
            new WingetProcessRun(PackageManagerExitCodes.Winget.NoNetwork, Table));

        IReadOnlyList<UpdateInfo> first = await service.GetAvailableUpdatesAsync();
        bool failed = service.LastUpdateCheckFailed;
        await service.GetAvailableUpdatesAsync();

        Assert.Equal("Some.Thing", Assert.Single(first).Id);
        Assert.True(failed);
        Assert.Equal(2, service.Runs);
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.InternalError, 0, 2, false)]
    [InlineData(PackageManagerExitCodes.Winget.InternalError, PackageManagerExitCodes.Winget.InternalError, 2, true)]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork, 0, 1, true)]
    public async Task OnlyAnInternalError_IsAskedAgain_Once(int first, int second, int runs, bool failed)
    {
        using ScriptedWinget service = ScriptedWinget.Create(
            new WingetProcessRun(first, string.Empty),
            new WingetProcessRun(second, second == 0 ? Table : string.Empty),
            new WingetProcessRun(0, Table));

        await service.GetAvailableUpdatesAsync();

        Assert.Equal(runs, service.Runs);
        Assert.Equal(failed, service.LastUpdateCheckFailed);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task WithoutWingetOrAnExitCode_TheCheckFails(bool absent)
    {
        using ScriptedWinget service = ScriptedWinget.Create(WingetProcessRun.Stopped with { NotFound = absent });

        Assert.Empty(await service.GetAvailableUpdatesAsync());
        Assert.True(service.LastUpdateCheckFailed);
    }

    private sealed class ScriptedWinget : HybridDetectionService
    {
        private readonly Queue<WingetProcessRun> _runs;

        private ScriptedWinget(
            ILoggerFactory factory, RegistryDetectionService registry,
            JsonApplicationDetectionService rules, IEnumerable<WingetProcessRun> runs)
            : base(factory, registry, rules)
        {
            _runs = new Queue<WingetProcessRun>(runs);
        }

        public int Runs { get; private set; }

        public static ScriptedWinget Create(params WingetProcessRun[] runs)
        {
            LoggerFactory factory = new LoggerFactory();
            return new ScriptedWinget(
                factory, new RegistryDetectionService(factory),
                new JsonApplicationDetectionService(new RepositoryPathService(), factory), runs);
        }

        internal override Task<UpdateQueryResult?> QueryModuleUpdatesAsync() =>
            Task.FromResult<UpdateQueryResult?>(null);

        internal override Task<WingetProcessRun> StartWingetAsync(string arguments)
        {
            Runs++;
            return Task.FromResult(_runs.Dequeue());
        }
    }
}

public class BatchUpdateScanTests : IDisposable
{
    // Catalogue key whose winget id is Git.Git: a cut id can designate it
    private const string CatalogueGit = "Git";
    private const string Known = "App.Known";
    private const string Other = "App.Other";

    private readonly string _directory = Directory.CreateTempSubdirectory().FullName;
    private readonly Mock<IPowerShellBridge> _bridge = new();
    private readonly Mock<IApplicationDetectionService> _detection = new();
    private readonly List<string> _asked = [];

    public BatchUpdateScanTests()
    {
        Rows();
        Single(_ => UpdateCheckResult.UpToDate("1.0"));
    }

    public void Dispose() => Directory.Delete(_directory, recursive: true);

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task FailedBatch_LeavesEverythingAsItWas_AndAsksForNothing(bool thrown)
    {
        if (thrown)
        {
            _detection.Setup(x => x.GetAvailableUpdatesAsync()).ThrowsAsync(new InvalidOperationException("boom"));
        }
        else
        {
            _detection.As<IUpdateCheckStatus>().Setup(x => x.LastUpdateCheckFailed).Returns(true);
        }

        ApplicationModel known = Outdated(Known);
        ApplicationModel other = Installed(Other);

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync([known, other]);

        AssertStillOutdated(known);
        Assert.Equal(ApplicationStatus.Installed, other.Status);
        Assert.Empty(_asked);
        Assert.Equal(2, result.FailedCount);
        Assert.Null(result.UncheckedIds);
    }

    [Fact]
    public async Task PartialBatch_AppliesItsRows_AndClearsNothingElse()
    {
        _detection.As<IUpdateCheckStatus>().Setup(x => x.LastUpdateCheckFailed).Returns(true);
        Rows(Row(Other, "1.0", "3.0"), Row("Unreadable", "Unknown", "3.0"));
        ApplicationModel known = Outdated(Known);
        ApplicationModel other = Installed(Other);
        ApplicationModel unreadable = Installed("Unreadable");
        unreadable.CurrentVersion = "Installed";

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync([known, other, unreadable]);

        AssertStillOutdated(known);
        Assert.Equal("3.0", other.AvailableVersion);
        Assert.Empty(_asked);
        Assert.Equal(2, result.UpdatesAvailableCount);
    }

    [Fact]
    public async Task KnownUpdateAbsentFromAGoodBatch_IsAskedFor_BeforeItIsCleared()
    {
        Single(_ => UpdateCheckResult.UpdateAvailable("1.0", "2.0"));
        ApplicationModel known = Outdated(Known);
        ApplicationModel other = Installed(Other);
        other.AvailableVersion = "9.0";

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync([known, other]);

        Assert.Equal([Known], _asked);
        AssertStillOutdated(known);
        Assert.Equal(string.Empty, other.AvailableVersion);
        Assert.Equal("1.0", other.CurrentVersion);
        Assert.Equal(Loc.Status_Installed, other.StatusMessage);
        Assert.Equal(0, result.FailedCount);
        Assert.Empty(result.UncheckedIds!);
    }

    [Fact]
    public void RowsWithOneId_KeepTheFirst_AndTheLogNamesTheOthers()
    {
        Mock<ILoggingService> logger = new();

        Dictionary<string, UpdateInfo> byId = BatchUpdateRows.IndexById(
            [Row(Known, "1.0", "2.0"), Row(Other, "1.0", "3.0"), Row(Known.ToUpperInvariant(), "1.0", "4.0")],
            logger.Object);

        Assert.Equal(2, byId.Count);
        Assert.Equal("2.0", byId[Known].NewVersion);
        logger.Verify(x => x.LogWarning(
            It.Is<string>(message => message.Contains(Known.ToUpperInvariant())), It.IsAny<string?>()), Times.Once);
        logger.VerifyNoOtherCalls();
    }

    [Fact]
    public async Task CutId_MakesItsApplicationBeAskedFor()
    {
        Rows(Row("Git.G\u2026", "1.0", "2.0"));

        await Coordinator().ScanForUpdatesAsync([Installed(CatalogueGit), Installed(Other)]);

        Assert.Equal([CatalogueGit], _asked);
    }

    [Theory]
    [InlineData("2.0", "2.0", ApplicationStatus.Installed, "2.0")]
    [InlineData("1.5", "2.0", ApplicationStatus.UpdateAvailable, "1.5")]
    [InlineData("Unknown", "2.0", ApplicationStatus.UpdateAvailable, "1.0")]
    public async Task TheVersionOfTheRow_WinsOverTheStaleOne(
        string listed, string offered, ApplicationStatus status, string shown)
    {
        Rows(Row(Known, listed, offered));
        ApplicationModel app = Outdated(Known);

        await Coordinator().ScanForUpdatesAsync([app]);

        Assert.Equal(status, app.Status);
        Assert.Equal(shown, app.CurrentVersion);
        Assert.Equal(status == ApplicationStatus.Installed ? string.Empty : offered, app.AvailableVersion);
        Assert.Empty(_asked);
    }

    [Fact]
    public async Task RowWithoutAnyComparableVersion_IsAskedFor()
    {
        Rows(Row(Known, "Unknown", "2.0"));
        ApplicationModel app = Installed(Known);
        app.CurrentVersion = "Installed";

        await Coordinator().ScanForUpdatesAsync([app]);

        Assert.Equal([Known], _asked);
    }

    [Fact]
    public async Task NotCovered_ChangesNeitherStatusNorVersion_AndIsNoFailure()
    {
        Single(_ => UpdateCheckResult.NotCovered());
        ApplicationModel app = Outdated(Known);

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync([app]);

        AssertStillOutdated(app);
        Assert.Equal(Loc.Status_UpdateAvailable, app.StatusMessage);
        Assert.Equal(0, result.FailedCount);
    }

    [Fact]
    public async Task UncheckedApplications_AreNamed_AndProgressReachesTheTotal()
    {
        Single(_ => UpdateCheckResult.Failed("stopped"));
        List<AppOperationProgress> reports = [];
        Mock<IProgress<AppOperationProgress>> progress = new();
        progress.Setup(x => x.Report(It.IsAny<AppOperationProgress>()))
            .Callback<AppOperationProgress>(reports.Add);

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync(
            [Outdated(Known), Installed(Other)], progress: progress.Object);

        Assert.Equal([Known], result.UncheckedIds!);
        Assert.Equal(1, result.FailedCount);
        Assert.Equal([1, 2], reports.Select(report => report.Completed));
        Assert.All(reports, report => Assert.Equal(2, report.Total));
    }

    [Fact]
    public async Task CancellationDuringTheChecks_LeavesNoLoadingMessage()
    {
        using CancellationTokenSource source = new();
        Single(app =>
        {
            source.Cancel();
            return UpdateCheckResult.Failed("stopped");
        });
        List<ApplicationModel> apps = [Outdated(Known), Outdated(Other)];

        AppUpdateScanResult result = await Coordinator().ScanForUpdatesAsync(apps, cancellationToken: source.Token);

        Assert.True(result.WasCancelled);
        Assert.DoesNotContain(apps, app => app.StatusMessage == Loc.Common_Loading);
    }

    [Fact]
    public async Task ThrowingCheck_LeavesNoLoadingMessage()
    {
        Single(_ => throw new InvalidOperationException("boom"));
        ApplicationModel app = Outdated(Known);

        await Assert.ThrowsAsync<InvalidOperationException>(() => Coordinator().ScanForUpdatesAsync([app]));

        Assert.Equal(Loc.Status_UpdateAvailable, app.StatusMessage);
    }

    [Fact]
    public async Task OneUncheckedApplication_DoesNotStopTheReleaseAgesOfTheOthers()
    {
        string path = Path.Join(_directory, "ages.json");
        ReleaseAgeStore seeded = new(path);
        seeded.NoteOffered(Known, "2.0");
        seeded.NoteOffered(Other, "2.0");
        seeded.Save();
        ReleaseAgeStore ages = new(path);
        MockAppSettingsService settings = new();
        settings.SettingsToReturn.UpdateDelayDays = 7;
        IgnoredUpdateStore holds = new(settings, releaseAges: new ReleaseAgeCheck(ages, Mock.Of<IReleaseDateSource>()));
        Single(app => app.AppId == Known ? UpdateCheckResult.Failed("stopped") : UpdateCheckResult.UpToDate("2.0"));
        Rows();
        ApplicationModel failing = Installed(Known);
        failing.Status = ApplicationStatus.UpdateAvailable;
        ApplicationModel settled = Installed(Other);

        await new AppUpdateCoordinator(
            _bridge.Object, _detection.Object, settings, Mock.Of<IBatchResumeService>(), ignoredUpdates: holds)
            .ScanForUpdatesAsync([failing, settled]);

        Assert.Null(ages.Find(Other, "2.0"));
        Assert.NotNull(ages.Find(Known, "2.0"));
    }

    [Fact]
    public async Task FailedCheckAfterAnUpdate_LogsThatTheVersionIsAssumed()
    {
        Mock<ILoggingService> logger = new();
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<AppUpdateCoordinator>()).Returns(logger.Object);
        _bridge.Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(InstallResult.Successful("Updated", "log"));
        _bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>(), true))
            .ReturnsAsync(UpdateCheckResult.Failed("stopped"));
        ApplicationModel app = Outdated(Known);

        await new AppUpdateCoordinator(
            _bridge.Object, _detection.Object, new MockAppSettingsService(),
            Mock.Of<IBatchResumeService>(), factory.Object).UpdateAsync([app]);

        Assert.Equal("2.0", app.CurrentVersion);
        logger.Verify(x => x.LogWarning(
            It.Is<string>(message => message.Contains(Known) && message.Contains("assumed")), It.IsAny<string?>()));
    }

    [Fact]
    public async Task KnownUpdateWithoutAReadableInstalledVersion_IsUnchecked_AndTheLogSaysWhy()
    {
        Mock<ILoggingService> logger = new();
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<AppUpdateCoordinator>()).Returns(logger.Object);
        factory.Setup(x => x.CreateLogger<AppOperationRunner>()).Returns(Mock.Of<ILoggingService>());
        Single(_ => UpdateCheckResult.UpToDate());
        ApplicationModel known = Outdated(Known);

        AppUpdateScanResult result = await new AppUpdateCoordinator(
            _bridge.Object, _detection.Object, new MockAppSettingsService(),
            Mock.Of<IBatchResumeService>(), factory.Object).ScanForUpdatesAsync([known]);

        AssertStillOutdated(known);
        Assert.Equal([Known], result.UncheckedIds!);
        logger.Verify(x => x.LogWarning(
            It.Is<string>(message => message.Contains(Known) && message.Contains("no readable")), It.IsAny<string?>()));
    }

    [Fact]
    public void Coordinator_ResolvesFromTheContainer()
    {
        using ServiceProvider provider = new ServiceCollection().AddWinForgeServices().BuildServiceProvider();

        Assert.IsType<AppUpdateCoordinator>(provider.GetRequiredService<IAppUpdateCoordinator>());
    }

    private AppUpdateCoordinator Coordinator() => new(
        _bridge.Object, _detection.Object, new MockAppSettingsService(), Mock.Of<IBatchResumeService>());

    private void Rows(params UpdateInfo[] rows) =>
        _detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(rows);

    private void Single(Func<ApplicationModel, UpdateCheckResult> answer) =>
        _bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .ReturnsAsync((ApplicationModel app) =>
            {
                lock (_asked)
                {
                    _asked.Add(app.AppId);
                }

                return answer(app);
            });

    private static UpdateInfo Row(string id, string current, string offered) =>
        new() { Id = id, Name = id, CurrentVersion = current, NewVersion = offered };

    private static ApplicationModel Installed(string id) =>
        new() { AppId = id, Name = id, Status = ApplicationStatus.Installed, CurrentVersion = "1.0" };

    private static ApplicationModel Outdated(string id)
    {
        ApplicationModel app = Installed(id);
        app.Status = ApplicationStatus.UpdateAvailable;
        app.AvailableVersion = "2.0";
        return app;
    }

    private static void AssertStillOutdated(ApplicationModel app)
    {
        Assert.Equal(ApplicationStatus.UpdateAvailable, app.Status);
        Assert.Equal("1.0", app.CurrentVersion);
        Assert.Equal("2.0", app.AvailableVersion);
    }
}
