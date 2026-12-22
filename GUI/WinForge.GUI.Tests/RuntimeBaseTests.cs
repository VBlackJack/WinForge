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

using System.Globalization;
using System.IO;
using System.Text.Json;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The runtimes offered on the prerequisites page: what is shown, ticked and installed.
/// </summary>
public class RuntimeBaseTests
{
    private const string Desktop8 = "DotNetDesktopRuntime8";
    private const string Desktop10 = "DotNetDesktopRuntime10";
    private const string VcRedist = "VCRedist";

    private readonly List<string> _installed = [];
    private readonly Mock<IDialogService> _dialogs = new Mock<IDialogService>();

    private static List<ApplicationModel> Catalogue() =>
    [
        new ApplicationModel
        {
            AppId = Desktop8, Name = ".NET Desktop Runtime 8", IsRuntimeBase = true,
            EndOfSupport = new DateOnly(2026, 11, 10)
        },
        new ApplicationModel
        {
            AppId = Desktop10, Name = ".NET Desktop Runtime 10", IsRuntimeBase = true, IsRequired = true,
            EndOfSupport = new DateOnly(2028, 11, 14)
        },
        new ApplicationModel { AppId = VcRedist, Name = "Visual C++", IsRuntimeBase = true, IsRequired = true },
        new ApplicationModel { AppId = "Git.Git", Name = "Git", IsRequired = true }
    ];

    private Mock<IPowerShellBridge> Bridge(Func<Dictionary<string, BatchAppStatus>?> detection)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(Catalogue);
        bridge.Setup(x => x.CheckPrerequisitesAsync()).ReturnsAsync(new PrerequisitesStatus());
        bridge.Setup(x => x.GetLiveStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(detection);
        bridge.Setup(x => x.InstallApplicationAsync(
                It.IsAny<ApplicationModel>(), false, false, It.IsAny<Action<string>?>()))
            .ReturnsAsync((ApplicationModel app, bool _, bool _, Action<string>? _) =>
            {
                _installed.Add(app.AppId);
                return InstallResult.Successful("done", string.Empty);
            });
        return bridge;
    }

    private static Dictionary<string, BatchAppStatus> AllMissing() =>
        new[] { Desktop8, Desktop10, VcRedist }.ToDictionary(
            id => id, _ => new BatchAppStatus(ApplicationStatus.Pending, null));

    private PrerequisitesViewModel Create(Mock<IPowerShellBridge> bridge, OperationGate? gate = null) =>
        new PrerequisitesViewModel(
            bridge.Object,
            _dialogs.Object,
            operationGate: gate,
            timeProvider: new FixedDay(new DateOnly(2026, 12, 22)));

    private static RuntimeItemViewModel Row(PrerequisitesViewModel viewModel, string appId) =>
        viewModel.Runtimes.Single(row => row.Application.AppId == appId);

    [Fact]
    public async Task Runtimes_ListTheTaggedEntriesInNumericOrder()
    {
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));

        await viewModel.InitializeAsync();

        Assert.Equal(
            [".NET Desktop Runtime 8", ".NET Desktop Runtime 10", "Visual C++"],
            viewModel.Runtimes.Select(row => row.Name));
    }

    [Fact]
    public async Task MissingRuntimes_AreTickedOnlyWhenDefaultAndSupported()
    {
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));

        await viewModel.InitializeAsync();

        Assert.True(Row(viewModel, Desktop10).IsSelected);
        Assert.True(Row(viewModel, VcRedist).IsSelected);
        Assert.False(Row(viewModel, Desktop8).IsSelected);
        Assert.True(Row(viewModel, Desktop8).CanSelect);
        Assert.True(viewModel.InstallSelectedRuntimesCommand.CanExecute(null));
    }

    [Fact]
    public async Task SupportText_SaysUntilWhenOrSinceWhen()
    {
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));

        await viewModel.InitializeAsync();

        Assert.Equal(
            string.Format(CultureInfo.CurrentUICulture, Loc.Prerequisites_Runtime_UnsupportedSince, new DateOnly(2026, 11, 10)),
            Row(viewModel, Desktop8).SupportText);
        Assert.Equal(
            string.Format(CultureInfo.CurrentUICulture, Loc.Prerequisites_Runtime_SupportedUntil, new DateOnly(2028, 11, 14)),
            Row(viewModel, Desktop10).SupportText);
        Assert.Equal(string.Empty, Row(viewModel, VcRedist).SupportText);
    }

    [Fact]
    public async Task InstalledRuntime_IsNotTickedAndShowsItsVersion()
    {
        Dictionary<string, BatchAppStatus> detection = AllMissing();
        detection[Desktop10] = new BatchAppStatus(ApplicationStatus.Installed, "10.0.16");
        PrerequisitesViewModel viewModel = Create(Bridge(() => detection));

        await viewModel.InitializeAsync();

        RuntimeItemViewModel row = Row(viewModel, Desktop10);
        Assert.False(row.IsSelected);
        Assert.False(row.CanSelect);
        Assert.Contains("10.0.16", row.StatusText, StringComparison.Ordinal);
    }

    [Fact]
    public async Task WhileDetectionRuns_NoRuntimeIsShownAsMissing()
    {
        TaskCompletionSource<Dictionary<string, BatchAppStatus>?> detection = new();
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.GetLiveStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .Returns(detection.Task);
        PrerequisitesViewModel viewModel = Create(bridge);

        Task loading = viewModel.InitializeAsync();

        Assert.NotEmpty(viewModel.Runtimes);
        Assert.All(viewModel.Runtimes, row => Assert.Equal(RuntimeState.Checking, row.State));
        Assert.All(viewModel.Runtimes, row => Assert.False(row.IsSelected));
        Assert.False(viewModel.InstallSelectedRuntimesCommand.CanExecute(null));
        detection.SetResult(AllMissing());
        await loading;
        Assert.Equal(RuntimeState.Missing, Row(viewModel, Desktop10).State);
    }

    [Theory]
    [InlineData("none")]
    [InlineData("throws")]
    [InlineData("inconclusive")]
    public async Task FailedDetection_DoesNotShowARuntimeAsMissing(string failure)
    {
        PrerequisitesViewModel viewModel = Create(Bridge(() => failure switch
        {
            "none" => null,
            "throws" => throw new InvalidOperationException("no detection"),
            _ => AllMissing().ToDictionary(pair => pair.Key, pair => pair.Value with { IsInconclusive = true })
        }));

        await viewModel.InitializeAsync();

        Assert.All(viewModel.Runtimes, row => Assert.Equal(RuntimeState.Unknown, row.State));
        Assert.All(viewModel.Runtimes, row => Assert.False(row.IsSelected));
    }

    [Fact]
    public async Task ListThatCannotBeRead_IsReportedAndShowsNothing()
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.GetAllApplicationsAsync()).ThrowsAsync(new InvalidOperationException("broken"));
        PrerequisitesViewModel viewModel = Create(bridge);

        await viewModel.InitializeAsync();

        Assert.Empty(viewModel.Runtimes);
        Assert.True(viewModel.AreRuntimesUnavailable);
    }

    [Fact]
    public async Task UserChoice_SurvivesANewCheck()
    {
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));
        await viewModel.InitializeAsync();
        Row(viewModel, Desktop10).IsSelected = false;
        Row(viewModel, Desktop8).IsSelected = true;

        await viewModel.CheckPrerequisitesCommand.ExecuteAsync(null);

        Assert.False(Row(viewModel, Desktop10).IsSelected);
        Assert.True(Row(viewModel, Desktop8).IsSelected);
    }

    [Fact]
    public async Task InstallSelected_InstallsTheTickedRuntimesOnly()
    {
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));
        await viewModel.InitializeAsync();

        await viewModel.InstallSelectedRuntimesCommand.ExecuteAsync(null);

        Assert.Equal([Desktop10, VcRedist], _installed);
        Assert.Equal(RuntimeState.Installed, Row(viewModel, Desktop10).State);
        Assert.False(viewModel.IsInstalling);
        _dialogs.Verify(x => x.ShowInfoAsync(It.IsAny<string>(), It.IsAny<string>()), Times.Never);
    }

    [Fact]
    public async Task InstallSelected_NamesTheFailuresAndContinues()
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.InstallApplicationAsync(
                It.Is<ApplicationModel>(app => app.AppId == Desktop10), false, false, It.IsAny<Action<string>?>()))
            .ReturnsAsync(InstallResult.Failed("no source", string.Empty));
        PrerequisitesViewModel viewModel = Create(bridge);
        await viewModel.InitializeAsync();

        await viewModel.InstallSelectedRuntimesCommand.ExecuteAsync(null);

        Assert.Equal([VcRedist], _installed);
        Assert.Equal(RuntimeState.Failed, Row(viewModel, Desktop10).State);
        Assert.Contains("no source", viewModel.LogOutput, StringComparison.Ordinal);
        _dialogs.Verify(x => x.ShowInfoAsync(
            Loc.Prerequisites_Title,
            It.Is<string>(message => message.Contains(".NET Desktop Runtime 10", StringComparison.Ordinal))), Times.Once);
    }

    [Fact]
    public async Task InstallSelected_WaitsForAnotherOperation()
    {
        OperationGate gate = new OperationGate();
        PrerequisitesViewModel viewModel = Create(Bridge(AllMissing), gate);
        await viewModel.InitializeAsync();
        object other = new object();
        Assert.True(gate.TryEnter(other));

        await viewModel.InstallSelectedRuntimesCommand.ExecuteAsync(null);

        Assert.Empty(_installed);
        _dialogs.Verify(x => x.ShowInfoAsync(Loc.Prerequisites_Title, Loc.Apps_Error_OperationRunning), Times.Once);
    }

    [Fact]
    public async Task Catalogue_ExposesTheRuntimeTagAndTheEndOfSupport()
    {
        using JsonDocument document = JsonDocument.Parse("""
            { "Name": "Runtime", "Category": "System", "Tags": ["runtime-base"], "EndOfSupport": "2028-11-14" }
            """);
        ApplicationManagementServiceImpl service = Service(document.RootElement.Clone(), new BatchDetectionResult());

        ApplicationModel app = Assert.Single(await service.GetAllApplicationsAsync());

        Assert.True(app.IsRuntimeBase);
        Assert.Equal(new DateOnly(2028, 11, 14), app.EndOfSupport);
    }

    [Theory]
    [InlineData(true, false, false)]
    [InlineData(false, false, true)]
    [InlineData(true, true, false)]
    public async Task BatchStatus_AbsenceIsInconclusiveUnlessTheRuleAnswered(
        bool answered, bool incomplete, bool inconclusive)
    {
        using JsonDocument document = JsonDocument.Parse("""
            { "Name": "Runtime", "Detection": { "Method": "Command", "Command": "dotnet --list-runtimes" } }
            """);
        Dictionary<string, InstalledPackageInfo?> answers = [];
        if (answered)
        {
            answers["Runtime"] = null;
        }

        ApplicationManagementServiceImpl service = Service(
            document.RootElement.Clone(),
            new BatchDetectionResult { RuleResults = answers, IsComplete = !incomplete });

        Dictionary<string, BatchAppStatus>? statuses = await service.GetBatchApplicationStatusAsync(
            [new ApplicationModel { AppId = "Runtime", Name = "Runtime" }]);

        // A rule that answered "absent" still counts when an unrelated source stayed silent.
        Assert.Equal(inconclusive, statuses!["Runtime"].IsInconclusive);
    }

    [Fact]
    public async Task ToolsInstallation_AsksTheEngineForToolsOnly()
    {
        string root = Directory.CreateTempSubdirectory("winforge-tools-").FullName;
        try
        {
            string? script = null;
            Mock<IPowerShellExecutionService> execution = new Mock<IPowerShellExecutionService>();
            execution.Setup(x => x.ExecutePowerShellWithStreamingAsync(
                    It.IsAny<string>(), It.IsAny<Action<string>>(), It.IsAny<CancellationToken>()))
                .Callback<string, Action<string>, CancellationToken>((text, _, _) => script = text)
                .ReturnsAsync((true, string.Empty));
            Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
            paths.Setup(x => x.GetPathForPowerShell(It.IsAny<string[]>()))
                .Returns((string[] parts) => Path.Join(root, parts[^1]));
            PrerequisitesServiceImpl service = new PrerequisitesServiceImpl(
                paths.Object, execution.Object, Mock.Of<IVersionService>(), Mock.Of<ISystemInfoService>(),
                Mock.Of<IAppSettingsService>());

            await service.InstallPrerequisitesAsync();

            Assert.Contains("Start-PrerequisitesInstallation -ToolsOnly", script, StringComparison.Ordinal);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    private static ApplicationManagementServiceImpl Service(JsonElement entry, BatchDetectionResult detection)
    {
        Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
        cache.Setup(x => x.EnsureApplicationsCacheAsync()).Returns(Task.CompletedTask);
        cache.SetupGet(x => x.ApplicationsCache)
            .Returns(new Dictionary<string, JsonElement> { ["Runtime"] = entry });
        Mock<IApplicationDetectionService> detector = new Mock<IApplicationDetectionService>();
        detector.Setup(x => x.GetInstalledPackagesAsync(It.IsAny<bool>())).ReturnsAsync(detection);

        return new ApplicationManagementServiceImpl(
            Mock.Of<IRepositoryPathService>(),
            Mock.Of<IPowerShellExecutionService>(),
            cache.Object,
            detector.Object,
            Mock.Of<IApplicationLauncher>());
    }

    [Theory]
    [InlineData("en-US", "support ended on November 10, 2026", "supported until November 14, 2028")]
    [InlineData("fr-FR", "prise en charge terminée le 10 novembre 2026", "pris en charge jusqu'au 14 novembre 2028")]
    public async Task SupportDates_NameTheMonth(string language, string ended, string until)
    {
        CultureInfo previous = CultureInfo.CurrentUICulture;
        // The thread culture only: the resource culture is shared with every test running beside this one.
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
        try
        {
            PrerequisitesViewModel viewModel = Create(Bridge(AllMissing));

            await viewModel.InitializeAsync();

            Assert.Equal(ended, Row(viewModel, Desktop8).SupportText);
            Assert.Equal(until, Row(viewModel, Desktop10).SupportText);
        }
        finally
        {
            CultureInfo.CurrentUICulture = previous;
        }
    }

    [Fact]
    public async Task Runtimes_DoNotWaitForASlowStatusCheck()
    {
        TaskCompletionSource<PrerequisitesStatus> status = new();
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.CheckPrerequisitesAsync()).Returns(status.Task);
        PrerequisitesViewModel viewModel = Create(bridge);

        Task loading = viewModel.InitializeAsync();

        Assert.Equal(RuntimeState.Missing, Row(viewModel, Desktop10).State);
        status.SetResult(new PrerequisitesStatus());
        await loading;
        bridge.Verify(
            x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()), Times.Never);
    }

    [Fact]
    public async Task LiveStatus_SeesAChangeAndNeverAsksForThePackageList()
    {
        using TestWorkspace workspace = new TestWorkspace();
        Mock<IDetectionProbe> probe = new Mock<IDetectionProbe>();
        probe.SetupSequence(x => x.ProbeAsync(
                It.IsAny<DetectionConfiguration>(), It.IsAny<PathValidationPolicy>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync(DetectionProbeResult.NotFound())
            .ReturnsAsync(DetectionProbeResult.Found(DetectionSource.Command, "10.0.16"))
            .ReturnsAsync(DetectionProbeResult.NotFound());
        Mock<IApplicationDetectionService> detector = new Mock<IApplicationDetectionService>();
        detector.Setup(x => x.GetInstalledPackagesAsync(It.IsAny<bool>()))
            .Returns(new TaskCompletionSource<BatchDetectionResult>().Task);
        ILiveStatusReader service = LiveService(workspace, probe.Object, detector.Object,
            """{ "Method": "Command", "Command": "dotnet --list-runtimes" }""");
        ApplicationModel[] apps = [new ApplicationModel { AppId = "Runtime", Name = "Runtime" }];

        List<ApplicationStatus> seen = [];
        for (int look = 0; look < 3; look++)
        {
            Dictionary<string, BatchAppStatus>? statuses =
                await service.GetLiveStatusAsync(apps).WaitAsync(TimeSpan.FromSeconds(30));
            seen.Add(statuses!["Runtime"].Status);
        }

        Assert.Equal([ApplicationStatus.Pending, ApplicationStatus.Installed, ApplicationStatus.Pending], seen);
        detector.Verify(x => x.GetInstalledPackagesAsync(It.IsAny<bool>()), Times.Never);
        Assert.NotNull(typeof(PowerShellBridgeFacade).GetMethod(nameof(IPowerShellBridge.GetLiveStatusAsync)));
    }

    [Theory]
    [InlineData("""{ "Method": "Registry", "Path": "HKLM:\\SYSTEM\\CurrentControlSet" }""")]
    [InlineData("""{ "Method": "Command", "Command": "unlisted-program --version" }""")]
    [InlineData("""{ "Method": "Command", "Command": "dotnet run something" }""")]
    public async Task RefusedRule_IsUndeterminedNotAbsent(string rule)
    {
        using TestWorkspace workspace = new TestWorkspace();
        ILiveStatusReader service = LiveService(
            workspace, new DetectionProbe(null), Mock.Of<IApplicationDetectionService>(), rule);

        Dictionary<string, BatchAppStatus>? statuses = await service.GetLiveStatusAsync(
            [new ApplicationModel { AppId = "Runtime", Name = "Runtime" }]);

        Assert.True(statuses!["Runtime"].IsInconclusive);
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    public async Task MissingWinget_IsSaidOnThePage(bool installed, bool said)
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.CheckPrerequisitesAsync())
            .ReturnsAsync(new PrerequisitesStatus { WingetInstalled = installed });
        PrerequisitesViewModel viewModel = Create(bridge);

        await viewModel.InitializeAsync();

        Assert.Equal(said, viewModel.IsWingetMissing);
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    public async Task FailureDialog_SaysWhenNoPackageManagerIsThere(bool chocolatey, bool said)
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.CheckPrerequisitesAsync())
            .ReturnsAsync(new PrerequisitesStatus { ChocolateyInstalled = chocolatey });
        bridge.Setup(x => x.InstallApplicationAsync(
                It.IsAny<ApplicationModel>(), false, false, It.IsAny<Action<string>?>()))
            .ReturnsAsync(InstallResult.Failed("no source", string.Empty));
        PrerequisitesViewModel viewModel = Create(bridge);
        await viewModel.InitializeAsync();

        await viewModel.InstallSelectedRuntimesCommand.ExecuteAsync(null);

        _dialogs.Verify(x => x.ShowInfoAsync(
            Loc.Prerequisites_Title,
            It.Is<string>(message => message.Contains(Loc.Prerequisites_NoPackageManager, StringComparison.Ordinal))),
            said ? Times.Once() : Times.Never());
    }

    [Fact]
    public async Task InstallSelected_AsksForTheRestartOfWindows()
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.InstallApplicationAsync(
                It.Is<ApplicationModel>(app => app.AppId == VcRedist), false, false, It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult { Success = true, RestartRequired = true });
        PrerequisitesViewModel viewModel = Create(bridge);
        await viewModel.InitializeAsync();

        await viewModel.InstallSelectedRuntimesCommand.ExecuteAsync(null);

        _dialogs.Verify(x => x.ShowInfoAsync(
            Loc.Prerequisites_Title,
            string.Format(CultureInfo.CurrentCulture, Loc.Prerequisites_Runtime_RestartWindows, "Visual C++")),
            Times.Once);
    }

    [Fact]
    public async Task MissingPowerShell_IsSaidInTheLanguageOfThePage()
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.Setup(x => x.CheckPrerequisitesAsync())
            .ReturnsAsync(new PrerequisitesStatus { PowerShellVersion = "Not installed" });
        PrerequisitesViewModel viewModel = Create(bridge);

        await viewModel.InitializeAsync();

        Assert.Equal(Loc.Prerequisites_Runtime_NotInstalled, viewModel.PowerShellVersionText);
    }

    [Fact]
    public async Task ToolVersionTexts_AreEmptyBeforeACheckThenSayAbsentOrTheVersion()
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        bridge.SetupSequence(x => x.CheckPrerequisitesAsync())
            .ReturnsAsync(new PrerequisitesStatus())
            .ReturnsAsync(new PrerequisitesStatus
            {
                PowerShell7Installed = true, PowerShellVersion = "7.5.0",
                WingetInstalled = true, WingetVersion = "v1.12.350",
                ChocolateyInstalled = true, ChocolateyVersion = "2.4.3"
            });
        PrerequisitesViewModel viewModel = Create(bridge);
        string[] Texts() =>
            [viewModel.PowerShellVersionText, viewModel.WingetVersionText, viewModel.ChocolateyVersionText];

        Assert.Equal([string.Empty, string.Empty, string.Empty], Texts());

        await viewModel.InitializeAsync();

        string absent = Loc.Prerequisites_Runtime_NotInstalled;
        Assert.Equal([absent, absent, absent], Texts());

        await viewModel.CheckPrerequisitesCommand.ExecuteAsync(null);

        Assert.Equal(["7.5.0", "v1.12.350", "2.4.3"], Texts());
    }

    [Theory]
    [InlineData("en-US")]
    [InlineData("fr-FR")]
    public void Texts_RequireWingetOnlyAndSayWhereItComesFrom(string language)
    {
        CultureInfo culture = CultureInfo.GetCultureInfo(language);
        string Text(string key) => Loc.ResourceManager.GetString(key, culture)!;

        Assert.Contains("App Installer", Text("Dashboard_Hero_Subtitle_Prereqs"), StringComparison.Ordinal);
        foreach (string key in new[] { "Dashboard_Nav_PrereqsHint", "Onboarding_Step1_Desc", "Recovery_CheckPrerequisites" })
        {
            Assert.DoesNotContain("requis", Text(key), StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("required", Text(key), StringComparison.OrdinalIgnoreCase);
        }

        Assert.DoesNotContain("Chocolatey", Text("Recovery_CheckPrerequisites"), StringComparison.Ordinal);
    }

    [Fact]
    public void ToolsButton_HasAnAccessibleName()
    {
        string view = File.ReadAllText(RepositoryPathHelper.FindFile("GUI", "WinForge.GUI", "Views", "PrerequisitesView.xaml"));
        int start = view.IndexOf("Command=\"{Binding InstallPrerequisitesCommand}\"", StringComparison.Ordinal);
        string button = view[start..view.IndexOf('>', start)];

        Assert.Contains("AutomationProperties.Name=\"{loc:Loc Prerequisites_InstallAll}\"", button, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task UnreadableStatus_IsReportedAsFailed(bool throws)
    {
        Mock<IPowerShellExecutionService> execution = new Mock<IPowerShellExecutionService>();
        Moq.Language.Flow.ISetup<IPowerShellExecutionService, Task<string>> call = execution.Setup(x => x.ExecutePowerShellScriptAsync(It.IsAny<string>()));
        if (throws)
        {
            call.ThrowsAsync(new InvalidOperationException("no shell"));
        }
        else
        {
            call.ReturnsAsync("not a status");
        }

        PrerequisitesServiceImpl service = new PrerequisitesServiceImpl(
            Mock.Of<IRepositoryPathService>(), execution.Object, Mock.Of<IVersionService>(),
            Mock.Of<ISystemInfoService>(), Mock.Of<IAppSettingsService>());

        Assert.True((await service.CheckPrerequisitesAsync()).CheckFailed);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task FailedCheck_IsSaidInsteadOfAMissingWinget(bool throws)
    {
        Mock<IPowerShellBridge> bridge = Bridge(AllMissing);
        Moq.Language.Flow.ISetup<IPowerShellBridge, Task<PrerequisitesStatus>> check = bridge.Setup(x => x.CheckPrerequisitesAsync());
        if (throws)
        {
            check.ThrowsAsync(new InvalidOperationException("no shell"));
        }
        else
        {
            check.ReturnsAsync(new PrerequisitesStatus { CheckFailed = true });
        }

        PrerequisitesViewModel viewModel = Create(bridge);

        await viewModel.InitializeAsync();

        Assert.True(viewModel.IsStatusCheckFailed);
        Assert.False(viewModel.IsWingetMissing);
        Assert.False(viewModel.HasStatus);
    }

    [Fact]
    public void Javac_IsFoundThroughJavaHomeWhenNotOnThePath()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string bin = Path.Join(workspace.RootPath, "jdk", "bin");
        Directory.CreateDirectory(bin);
        File.WriteAllBytes(Path.Join(bin, "javac.exe"), []);

        string resolved = DetectionProbe.ResolveExecutablePath(
            "javac", name => name == "JAVA_HOME" ? Path.Join(workspace.RootPath, "jdk") : null);

        Assert.Equal(Path.Join(bin, "javac.exe"), resolved);
    }

    private static ApplicationManagementServiceImpl LiveService(
        TestWorkspace workspace, IDetectionProbe probe, IApplicationDetectionService detector, string rule)
    {
        string databaseDirectory = Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(databaseDirectory);
        File.WriteAllText(
            Path.Join(databaseDirectory, WinForgePathNames.ApplicationsDatabaseFileName),
            $$"""{ "Applications": { "Runtime": { "Name": "Runtime", "Detection": {{rule}} } } }""");
        JsonApplicationDetectionService rules = new JsonApplicationDetectionService(
            new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]), null, probe);

        return new ApplicationManagementServiceImpl(
            Mock.Of<IRepositoryPathService>(),
            Mock.Of<IPowerShellExecutionService>(),
            Mock.Of<IApplicationCacheService>(),
            detector,
            Mock.Of<IApplicationLauncher>(),
            ruleDetection: rules);
    }

    private sealed class FixedDay(DateOnly day) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() =>
            new DateTimeOffset(day.ToDateTime(new TimeOnly(12, 0)), TimeSpan.Zero);

        public override TimeZoneInfo LocalTimeZone => TimeZoneInfo.Utc;
    }
}
