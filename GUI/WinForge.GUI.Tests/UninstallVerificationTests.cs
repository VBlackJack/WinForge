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
using System.Text;
using System.Text.Json;
using CommunityToolkit.Mvvm.Messaging;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A command that returned success has not removed what the rule of the application still sees.
/// </summary>
[Collection("WpfApplication")]
public sealed class UninstallVerificationTests : IDisposable
{
    private const int MostWaits = 20;

    private const string Catalogue = """
        { "Applications": {
          "Stuck": { "Name": "Stuck", "Sources": { "Winget": "Contoso.Stuck" },
                     "Detection": { "Method": "File", "Path": "Stuck" } },
          "Healthy": { "Name": "Healthy", "Sources": { "Winget": "Contoso.Healthy" },
                       "Detection": { "Method": "Registry", "Path": "Healthy" } },
          "Shared": { "Name": "Shared", "Tags": ["runtime"], "Sources": { "Winget": "Contoso.Shared" },
                      "Detection": { "Method": "Registry", "Path": "Shared" } },
          "Choco": { "Name": "Choco", "Sources": { "Chocolatey": "choco-tool" },
                     "Detection": { "Method": "File", "Path": "Choco" } },
          "Asked": { "Name": "Asked", "Sources": { "Winget": "Contoso.Asked" },
                     "Detection": { "Method": "Command", "Command": "git --version" } } } }
        """;

    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly Probe _probe = new Probe();
    private readonly Mock<IApplicationDetectionService> _detection = new Mock<IApplicationDetectionService>();
    private readonly Service _service;

    public UninstallVerificationTests()
    {
        string folder = Path.Join(_workspace.RepositoryRoot, "Apps", "Database");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Join(folder, "applications.json"), Catalogue);

        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.SetupGet(x => x.RepositoryRoot).Returns(_workspace.RepositoryRoot);
        paths.Setup(x => x.GetPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([_workspace.RepositoryRoot, .. parts]));

        using JsonDocument document = JsonDocument.Parse(Catalogue);
        Dictionary<string, JsonElement> entries = document.RootElement.GetProperty("Applications")
            .EnumerateObject().ToDictionary(entry => entry.Name, entry => entry.Value.Clone());
        Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
        cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out It.Ref<JsonElement>.IsAny))
            .Returns((string id, out JsonElement entry) => entries.TryGetValue(id, out entry));

        _service = new Service(
            paths.Object, cache.Object, _detection.Object,
            new JsonApplicationDetectionService(paths.Object, detectionProbe: _probe));
    }

    public void Dispose() => _workspace.Dispose();

    [Fact]
    public async Task GoneAtOnce_IsASuccessWithoutWaiting()
    {
        _probe.GoneAfter("Stuck", 1);

        InstallResult result = await Uninstall("Stuck");

        Assert.True(result.Success);
        Assert.False(result.StillPresent);
        Assert.Equal(0, _service.Waits);
    }

    [Fact]
    public async Task GoneAfterAFewLooks_IsASuccess()
    {
        _probe.GoneAfter("Stuck", 4);

        InstallResult result = await Uninstall("Stuck");

        Assert.True(result.Success);
        Assert.Equal(3, _service.Waits);
    }

    [Theory]
    [InlineData("Stuck", "winget")]
    [InlineData("Healthy", "winget")]
    [InlineData("Choco", "choco")]
    public async Task NeverGone_IsNeitherASuccessNorAFailure(string appId, string command)
    {
        InstallResult result = await Uninstall(appId);

        Assert.False(result.Success);
        Assert.True(result.StillPresent);
        Assert.Equal(string.Format(Loc.UninstallResult_StillDetected, appId), result.Notice);
        Assert.Equal(MostWaits, _service.Waits);
        Assert.Equal([command], _service.Commands);
        _detection.Verify(x => x.InvalidateCacheForApp(appId, CacheInvalidationReason.ApplicationUninstalled));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    public async Task ARuleThatCannotTell_ChangesNothing(int look)
    {
        _probe.Answer = (_, count) => count < look ? Probe.Found : DetectionProbeResult.Error("denied");

        InstallResult result = await Uninstall("Stuck");

        Assert.True(result.Success);
        Assert.Equal(0, _service.Waits);
    }

    [Fact]
    public async Task ARuleThatThrows_ChangesNothing()
    {
        _probe.Answer = (_, _) => throw new UnauthorizedAccessException("denied");

        Assert.True((await Uninstall("Stuck")).Success);
        Assert.Equal(0, _service.Waits);
    }

    [Fact]
    public async Task AbsentBeforeTheCommand_IsNotLookedAtAgain()
    {
        _probe.GoneAfter("Stuck", 0);

        Assert.True((await Uninstall("Stuck")).Success);
        Assert.Equal(1, _probe.Count("Stuck"));
    }

    [Fact]
    public async Task TheRuleOfARuntime_IsNotLookedAt()
    {
        Assert.True((await Uninstall("Shared")).Success);
        Assert.Equal(0, _probe.Count("Shared"));
    }

    [Theory]
    [InlineData(false, false, ApplicationStatus.Installed)]
    [InlineData(true, false, ApplicationStatus.UpdateAvailable)]
    [InlineData(false, true, ApplicationStatus.Installed)]
    [InlineData(true, true, ApplicationStatus.UpdateAvailable)]
    public async Task ARetryThatIsStillThere_IsNoLongerFailedAndCountsOnce(
        bool updatable, bool cancelled, ApplicationStatus restored)
    {
        using CancellationTokenSource cancellation = new CancellationTokenSource();
        if (cancelled)
        {
            _service.Waiting = cancellation.Cancel;
        }

        ApplicationModel app = Row("Stuck");
        app.Status = ApplicationStatus.Failed;
        app.IsPresentAfterFailedUninstall = true;
        app.IsPresentAfterFailedUpdate = updatable;
        app.ErrorMessage = "old";
        Mock<IPowerShellBridge> bridge = Bridge();
        ApplicationModel[] apps = cancelled ? [app, Row("Healthy")] : [app];

        AppUninstallResult result = await Coordinator(bridge.Object)
            .UninstallAsync(apps, cancellationToken: cancellation.Token);

        Assert.Equal(cancelled, result.WasCancelled);
        Assert.Equal((0, 1, 1), (result.FailedCount, result.SkippedCount, result.StillPresentCount));
        Assert.Equal(restored, app.Status);
        Assert.Null(app.ErrorMessage);
    }

    [Fact]
    public async Task ACommandRule_IsNotLookedAt()
    {
        Assert.True((await Uninstall("Asked")).Success);
        Assert.Equal(0, _probe.Count("git --version"));
        Assert.Equal(0, _service.Waits);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ALongWinGetRun_SaysThatAWindowMayBeWaiting(bool isLong)
    {
        _probe.GoneAfter("Stuck", 1);
        TaskCompletionSource ran = new TaskCompletionSource();
        _service.Running = isLong ? ran.Task : null;
        _service.HintDue = isLong;
        List<string> progress = [];
        string hint = string.Format(Loc.UninstallProgress_WaitingForClick, "Contoso.Stuck");

        await _service.UninstallApplicationAsync(Row("Stuck"), text =>
        {
            progress.Add(text);
            if (text == hint)
            {
                ran.SetResult();
            }
        });

        Assert.Equal(isLong, progress.Contains(hint));
    }

    [Fact]
    public async Task ABatchWithOneStuck_CountsItAsSkippedAndGivesItsStatusBack()
    {
        _probe.GoneAfter("Healthy", 1);
        List<ApplicationModel> rows = [Row("Stuck"), Row("Healthy")];
        List<BatchSummary> history = [];
        Mock<IDeploymentStateService> state = new Mock<IDeploymentStateService>();
        state.Setup(x => x.RecordBatch(It.IsAny<BatchSummary>())).Callback<BatchSummary>(history.Add);
        Mock<IPowerShellBridge> bridge = Bridge();
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync(rows);
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        TestDialogService dialogs = new TestDialogService();
        dialogs.QueueConfirmResult(true);
        AppsViewModel page = new AppsViewModel(
            bridge.Object,
            new MockAppSettingsService(),
            state.Object,
            new TestAppScanCoordinator(),
            new Mock<IAppInstallationCoordinator>().Object,
            new TestAppUpdateCoordinator(),
            Coordinator(bridge.Object),
            new TestPauseGate(),
            dialogs);
        WeakReferenceMessenger.Default.UnregisterAll(page);
        await page.InitializeAsync();
        rows[0].Status = ApplicationStatus.Installed;
        rows[0].IsFavorite = true;
        rows[1].Status = ApplicationStatus.Installed;
        page.UpdateSelectedCount();

        await page.UninstallSelectedCommand.ExecuteAsync(null);

        Assert.Equal((1, 0, 1), (page.SuccessCount, page.FailedCount, page.SkippedCount));
        Assert.Equal(ApplicationStatus.Installed, rows[0].Status);
        Assert.True(rows[0].IsFavorite);
        Assert.Equal(ApplicationStatus.Uninstalled, rows[1].Status);
        Assert.Equal(DeploymentResult.PartialSuccess, page.LastDeploymentResult);
        Assert.Equal(string.Format(Loc.UninstallResult_StillDetected, "Stuck"), page.BatchNotice);
        BatchSummary summary = Assert.Single(history);
        Assert.Equal((2, 1, 0, 1), (summary.Total, summary.Succeeded, summary.Failed, summary.Skipped));
        Assert.Equal(DeploymentResult.PartialSuccess, summary.Result);
    }

    [Fact]
    public async Task CancellingDuringTheWait_StillJudgesTheCurrentOne()
    {
        using CancellationTokenSource cancellation = new CancellationTokenSource();
        _service.Waiting = cancellation.Cancel;
        ApplicationModel stuck = Row("Stuck");
        ApplicationModel next = Row("Healthy");
        Mock<IPowerShellBridge> bridge = Bridge();

        AppUninstallResult result = await Coordinator(bridge.Object)
            .UninstallAsync([stuck, next], cancellationToken: cancellation.Token);

        Assert.True(result.WasCancelled);
        Assert.Equal((0, 0, 1, 1),
            (result.UninstalledCount, result.FailedCount, result.SkippedCount, result.StillPresentCount));
        Assert.Single(result.Notices!);
        Assert.Equal(ApplicationStatus.Installed, stuck.Status);
        Assert.Equal(["winget"], _service.Commands);
    }

    private static ApplicationModel Row(string id) =>
        new ApplicationModel { AppId = id, Name = id, Status = ApplicationStatus.Installed, IsSelected = true };

    private Task<InstallResult> Uninstall(string appId) => _service.UninstallApplicationAsync(Row(appId));

    private Mock<IPowerShellBridge> Bridge()
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.UninstallApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .Returns((ApplicationModel app, Action<string>? progress) => _service.UninstallApplicationAsync(app, progress));
        return bridge;
    }

    private static AppUninstallCoordinator Coordinator(IPowerShellBridge bridge)
    {
        MockAppSettingsService settings = new MockAppSettingsService();
        settings.LoadSettings().MaxParallelInstalls = 1;
        return new AppUninstallCoordinator(
            bridge, settings, new TestPauseGate(), new Mock<IBatchResumeService>().Object);
    }

    private sealed class Probe : IDetectionProbe
    {
        private readonly Dictionary<string, int> _looks = [];

        public static DetectionProbeResult Found => DetectionProbeResult.Found(default);

        /// <summary>What the look of that rank, from 1, answers. Present by default.</summary>
        public Func<string, int, DetectionProbeResult> Answer { get; set; } = (_, _) => Found;

        /// <summary>Present for that many looks at that application, then absent.</summary>
        public void GoneAfter(string appId, int looks)
        {
            Func<string, int, DetectionProbeResult> previous = Answer;
            Answer = (key, count) => key != appId ? previous(key, count)
                : count <= looks ? Found : DetectionProbeResult.NotFound();
        }

        public int Count(string key) => _looks.GetValueOrDefault(key);

        public Task<DetectionProbeResult> ProbeAsync(
            DetectionConfiguration config, PathValidationPolicy pathPolicy, CancellationToken cancellationToken = default)
        {
            string key = config.Path ?? config.Command ?? string.Empty;
            int count = _looks[key] = Count(key) + 1;
            return Task.FromResult(Answer(key, count));
        }
    }

    private sealed class Service(
        IRepositoryPathService paths,
        IApplicationCacheService cache,
        IApplicationDetectionService detection,
        JsonApplicationDetectionService rules)
        : ApplicationManagementServiceImpl(
            paths, Mock.Of<IPowerShellExecutionService>(), cache, detection, Mock.Of<IApplicationLauncher>(),
            ruleDetection: rules)
    {
        public int Waits { get; private set; }

        public Action? Waiting { get; set; }

        public List<string> Commands { get; } = [];

        /// <summary>What the command waits for; null returns at once.</summary>
        public Task? Running { get; set; }

        public bool HintDue { get; set; }

        protected override async Task<(bool Success, int ExitCode, string Output)> ExecuteUninstallCommandAsync(
            string command, string arguments, StringBuilder logBuilder)
        {
            Commands.Add(command);
            if (Running is not null)
            {
                await Running.WaitAsync(TimeSpan.FromSeconds(10));
            }

            return (true, 0, string.Empty);
        }

        protected override Task WaitBeforeHintAsync(TimeSpan delay, CancellationToken cancellationToken)
        {
            Assert.Equal(TimeSpan.FromSeconds(60), delay);
            return HintDue ? Task.CompletedTask : Task.Delay(Timeout.InfiniteTimeSpan, cancellationToken);
        }

        protected override Task DelayAsync(TimeSpan delay)
        {
            Assert.Equal(TimeSpan.FromSeconds(1), delay);
            Waits++;
            Waiting?.Invoke();
            return Task.CompletedTask;
        }
    }
}
