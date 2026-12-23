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
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// What each use of Chocolatey does with a refused, an absent and a found program.
/// The service is a stand-in: the Chocolatey of the machine is never asked.
/// </summary>
[Collection("ChocolateyRoot")]
public sealed class ChocolateyCallSiteTests : IDisposable
{
    private const string RootVariable = "ChocolateyInstall";
    private const int TimeoutMs = 60000;

    private readonly TestWorkspace _workspace = new();
    private readonly string? _savedRoot = Environment.GetEnvironmentVariable(RootVariable);
    // The prerequisites check refreshes PATH of this process from the machine and user values.
    private readonly string? _savedPath = Environment.GetEnvironmentVariable("PATH");
    private readonly string? _savedExtensions = Environment.GetEnvironmentVariable("PATHEXT");

    // Expanded: %TEMP% may be written with a short name, which the service does not return.
    private readonly string _root;

    public ChocolateyCallSiteTests()
    {
        _root = Path.GetFullPath(_workspace.RootPath);
        string package = Path.Join(_root, "chocolatey", "lib", "acme");
        Directory.CreateDirectory(package);
        File.WriteAllText(Path.Join(package, "acme.nupkg"), string.Empty);
        File.WriteAllText(Path.Join(package, "acme.nuspec"), "<package><metadata><id>acme</id></metadata></package>");
        Environment.SetEnvironmentVariable(RootVariable, Path.Join(_root, "chocolatey"));
    }

    public void Dispose()
    {
        Environment.SetEnvironmentVariable(RootVariable, _savedRoot);
        Environment.SetEnvironmentVariable("PATH", _savedPath);
        Environment.SetEnvironmentVariable("PATHEXT", _savedExtensions);
        _workspace.Dispose();
    }

    [Theory]
    [InlineData("choco")]
    [InlineData("choco.exe")]
    [InlineData(@"C:\elsewhere\choco.exe")]
    public async Task Runner_StartsNothingWhenRefused(string command)
    {
        StringBuilder log = new();

        VendorCommandResult result = await Runner(FakeChocolatey.Refused()).RunAsync(command, "--version", "Test", log);

        Assert.Equal(new VendorCommandResult(false, -1, FakeChocolatey.Reason, NotStarted: true, Refusal: FakeChocolatey.Reason), result);
        Assert.Contains(FakeChocolatey.Reason, log.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Runner_ReportsAnAbsentProgramAsNotStarted()
    {
        VendorCommandResult result = await Runner(FakeChocolatey.Absent()).RunAsync("choco", "--version", "Test", new StringBuilder());

        Assert.True(result.NotStarted);
        Assert.Null(result.Refusal);
    }

    [Fact]
    public async Task Runner_StartsTheJudgedProgram()
    {
        VendorCommandRunner runner = Runner(FakeChocolatey.At(Program("9.8.7")));

        VendorCommandResult command = await runner.RunAsync("choco", "--version", "Test", new StringBuilder());
        VendorCommandResult detection = await runner.RunDetectionAsync("choco --version", new StringBuilder());

        Assert.Equal("9.8.7", command.Output.Trim());
        Assert.Equal("9.8.7", detection.Output.Trim());
    }

    [Fact]
    public async Task Runner_DetectionSaysTheRefusal()
    {
        VendorCommandResult result = await Runner(FakeChocolatey.Refused()).RunDetectionAsync("choco --version", new StringBuilder());

        Assert.Equal(FakeChocolatey.Reason, result.Refusal);
        Assert.False(result.Success);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("Chocolatey")]
    public async Task Update_OfAHeldPackage_FailsWithTheRefusal(string? preferred)
    {
        Service service = Management(preferred, winget: null);

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.Success);
        Assert.False(result.UpdateUnavailable);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_Failed, "Chocolatey", FakeChocolatey.Reason),
            result.Message);
    }

    [Theory]
    [InlineData(null, false)]
    [InlineData("Chocolatey", false)]
    [InlineData(null, true)]
    public async Task Update_OfAPackageChocolateyDoesNotHold_IsUnavailable(string? preferred, bool wingetKnowsNothing)
    {
        Service service = Management(preferred, wingetKnowsNothing ? PackageManagerExitCodes.Winget.NoPackageFound : null);
        service.Held = false;

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.UpdateUnavailable);
        Assert.Equal(FakeChocolatey.Reason, result.UnavailableReason);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.Status_UpdateUnavailableReason, FakeChocolatey.Reason),
            result.Message);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Update_KeepsAWingetFailure(bool held)
    {
        Service service = Management(preferred: null, winget: 1);
        service.Held = held;

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.UpdateUnavailable);
        Assert.Equal(1, result.ExitCode);
        Assert.DoesNotContain(FakeChocolatey.Reason, result.Message, StringComparison.Ordinal);
        Assert.Contains("Winget", result.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Update_LeavesAWingetAnswerAlone()
    {
        Service service = Management(preferred: null, winget: PackageManagerExitCodes.Winget.PackagePinned);

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.Equal(Loc.UpdateUnavailable_Pinned, result.UnavailableReason);
        Assert.Equal(0, service.Chocolatey.Calls);
    }

    [Theory]
    [InlineData(null, false)]
    [InlineData(null, true)]
    [InlineData(1, true)]
    public async Task Uninstall_FailsWithTheRefusal(int? winget, bool held)
    {
        Service service = Management(preferred: null, winget);
        service.Held = held;

        InstallResult result = await service.UninstallApplicationAsync(App());

        Assert.False(result.Success);
        Assert.Equal(FakeChocolatey.Reason, result.Message);
    }

    [Fact]
    public async Task Uninstall_KeepsAWingetFailureWhenChocolateyDoesNotHoldThePackage()
    {
        Service service = Management(preferred: null, winget: 1);
        service.Held = false;

        InstallResult result = await service.UninstallApplicationAsync(App());

        Assert.False(result.Success);
        Assert.Equal(Loc.UninstallResult_AllMethodsFailed, result.Message);
    }

    [Fact]
    public async Task Uninstall_GivesTheRefusalWhenWingetDidNotStart()
    {
        Service service = Management(preferred: null, winget: -1);
        service.Held = false;
        service.WingetStarts = false;

        InstallResult result = await service.UninstallApplicationAsync(App());

        Assert.Equal(FakeChocolatey.Reason, result.Message);
    }

    [Theory]
    [InlineData("")]
    [InlineData("bin")]
    public async Task Update_OfAPackageBesideTheProgramFound_FailsWithTheRefusal(string shimFolder)
    {
        Service service = Management(preferred: null, winget: null);
        service.Held = null;
        service.LibraryHost = LibraryHostOf(Program(Path.Join(_root, "chocolatey"), shimFolder));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.Success);
        Assert.False(result.UpdateUnavailable);
    }

    [Fact]
    public void Library_IsFoundFromTheProcessThenTheMachineThenTheProgram()
    {
        string machine = Library("machine", "of-machine");
        string beside = Library("beside", "of-program");
        ChocolateyHost host = LibraryHostOf(Program(beside, string.Empty)) with { ReadMachineInstallFolder = () => machine };
        Func<string, string?> read = host.ReadVariable;
        string process = Path.Join(_root, "chocolatey");

        Assert.Equal(["acme"], ChocolateyLibrary.GetPackageIds(
            host with { ReadVariable = name => name == RootVariable ? process : read(name) }));
        Assert.Equal(["of-machine"], ChocolateyLibrary.GetPackageIds(host));
        Assert.Equal(["of-program"], ChocolateyLibrary.GetPackageIds(host with { ReadMachineInstallFolder = () => null }));
        Assert.True(ChocolateyLibrary.IsRegistered("OF-PROGRAM", host with { ReadMachineInstallFolder = () => null }));
        Assert.Null(ChocolateyLibrary.FindRemovalBlocker("of-machine", host));
    }

    [Fact]
    public void TheLookupForTheUi_RunsOnAPoolThread()
    {
        FakeChocolatey search = FakeChocolatey.Refused();
        FakeChocolatey verification = FakeChocolatey.Refused();
        FakeChocolatey prerequisites = FakeChocolatey.Absent();
        FakeChocolatey editor = FakeChocolatey.Absent();
        FakeChocolatey probe = FakeChocolatey.Absent();
        ApplicationEditorViewModel viewModel = new(
            new MockApplicationDatabaseService(), new MockPackageVerificationService(),
            new PackageSearchService(chocolatey: editor))
        {
            ChocolateySearchQuery = "git"
        };

        FromOwnThread(() => Assert.ThrowsAsync<InvalidOperationException>(
            () => new PackageSearchService(chocolatey: search).SearchChocolateyAsync("git")));
        FromOwnThread(() => new PackageVerificationService(chocolatey: verification).VerifyChocolateyPackageAsync("git"));
        FromOwnThread(() => CheckAsync(prerequisites));
        FromOwnThread(() => viewModel.SearchChocolateyPackagesCommand.ExecuteAsync(null));
        FromOwnThread(() => Probe(probe, new RecordingRunner()).ProbeAsync(
            Rule("choco --version"), PathValidationPolicy.Strict));

        Assert.True(search.FoundOnPoolThread);
        Assert.True(verification.FoundOnPoolThread);
        Assert.True(prerequisites.FoundOnPoolThread);
        Assert.True(editor.FoundOnPoolThread);
        Assert.True(probe.FoundOnPoolThread);
        Assert.Equal(Loc.Verify_ChocoUnavailable, viewModel.ChocolateySearchStatus);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Verification_SaysNotCheckedForARefusedOrAbsentChocolatey(bool refused)
    {
        PackageVerificationService service = new(
            chocolatey: refused ? FakeChocolatey.Refused() : FakeChocolatey.Absent());

        ApplicationSourcesVerificationResult result = await service.VerifyAllSourcesAsync(
            new ApplicationSourcesForVerification(null, "git", null, null));

        Assert.True(result.ChocolateyResult!.NotChecked);
        Assert.False(result.ChocolateyResult.Exists);
        Assert.True(result.NoSourceChecked);
        Assert.Equal(1, result.CheckedCount);
        Assert.Equal(refused ? FakeChocolatey.Reason : Loc.Verify_ChocoUnavailable, result.NotCheckedReason);
    }

    [Fact]
    public async Task Leftover_IsLeftWithTheRefusalInTheLog()
    {
        Service service = Management(preferred: null, winget: 0);

        InstallResult result = await service.UninstallApplicationAsync(App());

        Assert.True(result.Success);
        Assert.Contains("left unchanged: " + FakeChocolatey.Reason, result.Logs, StringComparison.Ordinal);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UninstallResult_ChocolateyStillListed, "Acme", "acme"),
            result.Message);
    }

    [Fact]
    public async Task Leftover_ReadsTheLibraryAsItIsAfterTheJudgement()
    {
        // The judgement gives ChocolateyInstall another value: only that library holds the package.
        string before = Library("before", "other");
        string after = Library("after", "acme");
        File.WriteAllText(Path.Join(after, "lib", "acme", "tool.exe"), "x");
        Environment.SetEnvironmentVariable(RootVariable, before);
        FakeChocolatey chocolatey = new(@"C:\judged\choco.exe")
        {
            OnFind = () => Environment.SetEnvironmentVariable(RootVariable, after)
        };
        Service service = Management(preferred: null, winget: 0, chocolatey);
        service.Held = null;

        InstallResult result = await service.UninstallApplicationAsync(App());

        Assert.True(result.Success);
        Assert.Contains("more than package files: tool.exe", result.Logs, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("choco --version")]
    [InlineData("choco.exe --version")]
    public async Task Detection_OfARefusedProgram_IsPresentWithoutVersion(string command)
    {
        RecordingRunner runner = new();

        DetectionProbeResult result = await Probe(FakeChocolatey.Refused(), runner).ProbeAsync(
            Rule(command), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal(Loc.Status_Refused, result.Version);
        Assert.Empty(runner.Programs);
        Assert.False(new InstalledPackageInfo { InstalledVersion = result.Version! }.HasUpdate);
    }

    [Fact]
    public async Task Detection_OfAnAbsentProgram_FindsNothing()
    {
        RecordingRunner runner = new();

        DetectionProbeResult result = await Probe(FakeChocolatey.Absent(), runner).ProbeAsync(
            Rule("choco --version"), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
        Assert.Empty(runner.Programs);
    }

    [Fact]
    public async Task Detection_RunsTheJudgedProgram()
    {
        RecordingRunner runner = new();

        await Probe(FakeChocolatey.At(@"C:\judged\choco.exe"), runner).ProbeAsync(
            Rule("choco --version"), PathValidationPolicy.Strict);

        Assert.Equal([@"C:\judged\choco.exe"], runner.Programs);
    }

    // Each prepares a name that a lookup through PATH and PATHEXT would take for "choco".
    [Theory]
    [InlineData(".CMD;.EXE")]
    [InlineData(@"\..\cmd.exe;.EXE")]
    public async Task Detection_DoesNotResolveChocoThroughPathExtensions(string extensions)
    {
        string folder = Path.GetDirectoryName(Program("x"))!;
        Directory.CreateDirectory(Path.Join(folder, "choco"));
        Environment.SetEnvironmentVariable(
            "PATH", string.Join(';', folder, Environment.GetFolderPath(Environment.SpecialFolder.System), _savedPath));
        Environment.SetEnvironmentVariable("PATHEXT", extensions);
        RecordingRunner runner = new();

        DetectionProbeResult found = await Probe(FakeChocolatey.At(@"C:\judged\choco.exe"), runner).ProbeAsync(
            Rule("choco --version"), PathValidationPolicy.Strict);
        DetectionProbeResult refused = await Probe(FakeChocolatey.Refused(), runner).ProbeAsync(
            Rule("choco --version"), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Found, found.Outcome);
        Assert.Equal([@"C:\judged\choco.exe"], runner.Programs);
        Assert.Equal(DetectionOutcome.Found, refused.Outcome);
        Assert.Equal(Loc.Status_Refused, refused.Version);
    }

    [Fact]
    public async Task Search_AnswersARefusalAsItsError()
    {
        PackageSearchService service = new(chocolatey: FakeChocolatey.Refused());

        Assert.True(service.IsChocolateyAvailable);
        InvalidOperationException error = await Assert.ThrowsAsync<InvalidOperationException>(
            () => service.SearchChocolateyAsync("git"));
        Assert.Equal(FakeChocolatey.Reason, error.Message);
    }

    [Fact]
    public async Task Verification_AnswersARefusalAsItsError()
    {
        PackageVerificationService service = new(chocolatey: FakeChocolatey.Refused());

        Assert.True(service.IsChocolateyAvailable);
        PackageVerificationResult result = await service.VerifyChocolateyPackageAsync("git");
        Assert.False(result.IsSuccess);
        Assert.Equal(FakeChocolatey.Reason, result.ErrorMessage);
    }

    [Fact]
    public void SearchAndVerification_AskEachTimeAndSayAbsent()
    {
        FakeChocolatey chocolatey = FakeChocolatey.Absent();
        PackageSearchService search = new(chocolatey: chocolatey);
        PackageVerificationService verification = new(chocolatey: chocolatey);

        Assert.False(search.IsChocolateyAvailable);
        Assert.False(search.IsChocolateyAvailable);
        Assert.False(verification.IsChocolateyAvailable);
        Assert.Equal(3, chocolatey.Calls);
    }

    [Fact]
    public async Task SearchAndVerification_RunTheJudgedProgram()
    {
        FakeChocolatey chocolatey = FakeChocolatey.At(Program("git|2.50.0"));

        IReadOnlyList<PackageSearchResult> found = await new PackageSearchService(chocolatey: chocolatey)
            .SearchChocolateyAsync("git");
        PackageVerificationResult verified = await new PackageVerificationService(chocolatey: chocolatey)
            .VerifyChocolateyPackageAsync("git");

        Assert.Equal("2.50.0", Assert.Single(found).Version);
        Assert.True(verified.Exists);
    }

    [Fact]
    public async Task SystemInformation_SaysRefusedAbsentOrTheVersion()
    {
        async Task<(bool, string)> Ask(FakeChocolatey chocolatey)
        {
            SystemInfoModel info = await new SystemInfoServiceImpl(Mock.Of<IRepositoryPathService>(), chocolatey)
                .GetSystemInfoAsync();
            return (info.ChocolateyAvailable, info.ChocolateyVersion);
        }

        Assert.Equal((true, Loc.Status_Refused), await Ask(FakeChocolatey.Refused()));
        Assert.Equal((false, string.Empty), await Ask(FakeChocolatey.Absent()));
        Assert.Equal((true, "9.8.7"), await Ask(FakeChocolatey.At(Program("9.8.7"))));
    }

    [Fact]
    public async Task Prerequisites_RunNothingOfARefusedChocolatey()
    {
        (PrerequisitesStatus status, string script) = await CheckAsync(FakeChocolatey.Refused());

        Assert.True(status.ChocolateyInstalled);
        Assert.False(status.ChocolateyUsable);
        Assert.Equal(FakeChocolatey.Reason, status.ChocolateyRefusal);
        Assert.Equal(string.Empty, status.ChocolateyVersion);
        Assert.DoesNotContain("$ver = &", script, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Prerequisites_SayAnAbsentChocolatey()
    {
        (PrerequisitesStatus status, _) = await CheckAsync(FakeChocolatey.Absent());

        Assert.False(status.CheckFailed);
        Assert.False(status.ChocolateyInstalled);
        Assert.Null(status.ChocolateyRefusal);
        Assert.Equal("Not installed", status.ChocolateyVersion);
    }

    [Fact]
    public async Task Prerequisites_RunTheJudgedProgramFromAQuotedPath()
    {
        string program = ChocolateyTestFiles.WriteProgram(Path.Join(_root, "it's here"), "9.8.7");

        (PrerequisitesStatus status, _) = await CheckAsync(FakeChocolatey.At(program));

        Assert.True(status.ChocolateyUsable);
        Assert.Equal("9.8.7", status.ChocolateyVersion);
    }

    [Fact]
    public void ARefusedChocolatey_IsNotCountedAsMet()
    {
        PrerequisitesStatus status = new()
        {
            PowerShell7Installed = true, WingetInstalled = true, ChocolateyInstalled = true,
            DotNetInstalled = true, DotNetFrameworkInstalled = true, VCRedistInstalled = true, JavaInstalled = true,
            ChocolateyRefusal = FakeChocolatey.Reason
        };

        Assert.False(status.AllPrerequisitesMet);
        Assert.False(status.AllInstalled);
        Assert.Equal(1, status.MissingCount);
        Assert.Equal(1, status.TotalMissingCount);
        Assert.Equal(status.TotalCount - 1, status.InstalledCount);
    }

    [Fact]
    public async Task Pages_SayRefusedWithItsReason()
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.Setup(x => x.CheckPrerequisitesAsync()).ReturnsAsync(new PrerequisitesStatus
        {
            ChocolateyInstalled = true,
            ChocolateyRefusal = FakeChocolatey.Reason
        });
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync([]);
        Mock<IDeploymentHistoryService> history = new();
        history.Setup(x => x.GetRecentHistoryAsync(It.IsAny<int>())).ReturnsAsync([]);
        PrerequisitesViewModel prerequisites = new(bridge.Object, Mock.Of<IDialogService>());
        DashboardViewModel dashboard = new(bridge.Object, history.Object, Mock.Of<IAppSettingsService>());

        await prerequisites.CheckPrerequisitesCommand.ExecuteAsync(null);
        await dashboard.InitializeAsync();

        Assert.Equal(Loc.Status_Refused, prerequisites.ChocolateyVersionText);
        Assert.Equal(Loc.Status_Refused, dashboard.ChocolateyVersion);
        Assert.False(dashboard.ChocolateyUsable);
        Assert.Equal(FakeChocolatey.Reason, dashboard.ChocolateyRefusal);
    }

    [Theory]
    [InlineData("PrerequisitesView.xaml", "Status.ChocolateyUsable", "Text=\"{Binding Status.ChocolateyRefusal}\"")]
    [InlineData("DashboardView.xaml", "ChocolateyUsable", "ToolTip=\"{Binding ChocolateyRefusal}\"")]
    public void Views_DrawTheIconFromUsabilityAndShowTheReason(string view, string usable, string reason)
    {
        string xaml = File.ReadAllText(TestInfrastructure.RepositoryPathHelper.FindFile("GUI", "WinForge.GUI", "Views", view));

        Assert.Contains($"Symbol=\"{{Binding {usable},", xaml, StringComparison.Ordinal);
        Assert.Contains($"Foreground=\"{{Binding {usable},", xaml, StringComparison.Ordinal);
        Assert.Contains(reason, xaml, StringComparison.Ordinal);
    }

    private static void FromOwnThread(Func<Task> call)
    {
        // LongRunning gives a thread outside the pool, so a lookup made on the caller's thread is seen.
        Task.Factory.StartNew(
            () =>
            {
                Assert.False(Thread.CurrentThread.IsThreadPoolThread);
                call().GetAwaiter().GetResult();
            },
            CancellationToken.None,
            TaskCreationOptions.LongRunning,
            TaskScheduler.Default).GetAwaiter().GetResult();
    }

    // No variable in the process nor on the machine: only PATH says where Chocolatey is.
    private static ChocolateyHost LibraryHostOf(string program) => new()
    {
        ReadVariable = name => name == "PATH" ? Path.GetDirectoryName(program) : null,
        ReadMachineInstallFolder = () => null
    };

    private static string Program(string root, string shimFolder)
        => ChocolateyTestFiles.WriteProgram(Path.Join(root, shimFolder), "x", "choco.exe");

    private string Library(string name, string package)
    {
        string root = Path.Join(_root, name);
        string folder = Path.Join(root, "lib", package);
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Join(folder, package + ".nupkg"), string.Empty);
        File.WriteAllText(Path.Join(folder, package + ".nuspec"), "<package />");
        return root;
    }

    private string Program(string output)
        => ChocolateyTestFiles.WriteProgram(Path.Join(_root, "program", Guid.NewGuid().ToString("N")), output);

    private static Mock<IPowerShellExecutionService> Timeouts()
    {
        Mock<IPowerShellExecutionService> execution = new();
        execution.SetupGet(x => x.InstallationTimeoutMs).Returns(TimeoutMs);
        execution.SetupGet(x => x.DefaultQueryTimeoutMs).Returns(TimeoutMs);
        return execution;
    }

    private static VendorCommandRunner Runner(IChocolateyProgramService chocolatey)
        => new(Timeouts().Object, new RepositoryPathService(), Mock.Of<ILoggingService>(), chocolatey);

    private static DetectionProbe Probe(IChocolateyProgramService chocolatey, IDetectionProcessRunner runner)
        => new(null, new RepositoryPathService(), null, runner, chocolatey);

    private static DetectionConfiguration Rule(string command)
        => new() { Method = "Command", Command = command, VersionRegex = @"(\d+\.\d+)" };

    private static ApplicationModel App() => new() { AppId = "Acme", Name = "Acme" };

    private static Service Management(string? preferred, int? winget, FakeChocolatey? chocolatey = null)
    {
        string sources = winget is null ? """{ "Chocolatey": "acme" }""" : """{ "Winget": "Vendor.Acme", "Chocolatey": "acme" }""";
        string source = preferred is null ? string.Empty : $", \"PreferredUpdateSource\": \"{preferred}\"";
        using JsonDocument document = JsonDocument.Parse($"{{ \"Name\": \"Acme\", \"Sources\": {sources}{source} }}");
        JsonElement entry = document.RootElement.Clone();
        Mock<IApplicationCacheService> cache = new();
        cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out It.Ref<JsonElement>.IsAny))
            .Returns((string id, out JsonElement data) =>
            {
                data = entry;
                return true;
            });
        Mock<IApplicationDetectionService> detection = new();
        detection.Setup(x => x.GetInstalledPackagesAsync(true)).ReturnsAsync(new BatchDetectionResult
        {
            RuleResults = new Dictionary<string, InstalledPackageInfo?> { ["Acme"] = null },
            IsComplete = true
        });
        return new Service(cache.Object, detection.Object, chocolatey ?? FakeChocolatey.Refused(), winget ?? 0);
    }

    private static async Task<(PrerequisitesStatus Status, string Script)> CheckAsync(IChocolateyProgramService chocolatey)
    {
        string script = string.Empty;
        Mock<IPowerShellExecutionService> execution = new();
        execution.Setup(x => x.ExecutePowerShellScriptAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Returns((string text, CancellationToken _) =>
            {
                script = text;
                return RunScriptAsync(text);
            });
        PrerequisitesServiceImpl service = new(
            Mock.Of<IRepositoryPathService>(), execution.Object, Mock.Of<IVersionService>(),
            Mock.Of<ISystemInfoService>(), Mock.Of<IAppSettingsService>(), chocolatey);

        PrerequisitesStatus status = await service.CheckPrerequisitesAsync();
        return (status, script);
    }

    // The real status script: it only reads versions and registry keys.
    private static async Task<string> RunScriptAsync(string script)
    {
        ProcessStartInfo startInfo = new("pwsh")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true
        };
        foreach (string argument in new[]
        {
            "-NoProfile", "-NonInteractive", "-EncodedCommand",
            Convert.ToBase64String(Encoding.Unicode.GetBytes(script))
        })
        {
            startInfo.ArgumentList.Add(argument);
        }

        using Process process = Process.Start(startInfo)!;
        using CancellationTokenSource timeout = new(TimeoutMs);
        try
        {
            string output = await process.StandardOutput.ReadToEndAsync(timeout.Token);
            await process.WaitForExitAsync(timeout.Token);
            return output;
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);
            throw;
        }
    }

    private sealed class RecordingRunner : IDetectionProcessRunner
    {
        public List<string> Programs { get; } = [];

        public Task<DetectionProcessResult> RunAsync(ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken)
        {
            Programs.Add(startInfo.FileName);
            return Task.FromResult(new DetectionProcessResult(0, "2.7.3", string.Empty));
        }
    }

    /// <summary>WinGet answers what the test says; choco goes through the real runner.</summary>
    private sealed class Service(
        IApplicationCacheService cache,
        IApplicationDetectionService detection,
        FakeChocolatey chocolatey,
        int wingetExitCode)
        : ApplicationManagementServiceImpl(
            Mock.Of<IRepositoryPathService>(), Mock.Of<IPowerShellExecutionService>(), cache, detection,
            Mock.Of<IApplicationLauncher>(), chocolatey: chocolatey)
    {
        public FakeChocolatey Chocolatey => chocolatey;

        /// <summary>Null asks the library.</summary>
        public bool? Held { get; set; } = true;

        public bool WingetStarts { get; set; } = true;

        internal override bool IsChocolateyPackageRegistered(string package)
            => Held ?? base.IsChocolateyPackageRegistered(package);

        protected override Task<(bool Success, int ExitCode, string Output)> ExecuteUpdateCommandAsync(
            string command, string arguments, StringBuilder logBuilder)
            => command == "winget"
                ? Task.FromResult((false, wingetExitCode, string.Empty))
                : base.ExecuteUpdateCommandAsync(command, arguments, logBuilder);

        protected override Task<(bool Success, int ExitCode, string Output)> ExecuteUninstallCommandAsync(
            string command, string arguments, StringBuilder logBuilder)
        {
            if (command != "winget") return base.ExecuteUninstallCommandAsync(command, arguments, logBuilder);
            if (!WingetStarts) ReportCompletion(new VendorCommandResult(false, wingetExitCode, string.Empty, NotStarted: true));
            return Task.FromResult((wingetExitCode == 0, wingetExitCode, string.Empty));
        }
    }
}
