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
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.Tests.TestInfrastructure;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The GUI must report what the engine and the package managers actually answered:
/// restart needed, update unavailable, failure reason, failed prerequisite steps.
/// </summary>
public class OperationOutcomeTests
{
    private const string AppId = "ExampleApp";
    private const string BothSources = """{ "Sources": { "Winget": "Example.Package", "Chocolatey": "example" } }""";
    private const string WingetOnly = """{ "Sources": { "Winget": "Example.Package" } }""";
    private const string ChocolateyOnly = """{ "Sources": { "Chocolatey": "example" } }""";
    private const string NotInstalledList = "Chocolatey v2.4.3\n0 packages installed.";

    [Theory]
    [InlineData("Winget", typeof(PackageManagerExitCodes.Winget))]
    [InlineData("General", typeof(PackageManagerExitCodes.General))]
    public void ExitCodes_MatchTheEngineTable(string table, Type mirror)
    {
        string source = File.ReadAllText(RepositoryPathHelper.FindFile("Core", "DirectoryConstants.psm1"));
        System.Text.RegularExpressions.Match block = Regex.Match(source, @"^\s*" + table + @"\s*=\s*@\{(?<body>[^}]*)\}", RegexOptions.Multiline);
        Assert.True(block.Success, $"Exit code table {table} not found");
        Dictionary<string, int> engine = Regex.Matches(block.Groups["body"].Value, @"^\s*(\w+)\s*=\s*(-?\d+)", RegexOptions.Multiline)
            .ToDictionary(m => m.Groups[1].Value, m => int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture));

        FieldInfo[] fields = mirror.GetFields(BindingFlags.Public | BindingFlags.Static);

        Assert.NotEmpty(fields);
        foreach (FieldInfo field in fields)
        {
            Assert.True(engine.TryGetValue(field.Name, out int expected), $"{table}.{field.Name} is not in the engine table");
            Assert.Equal(expected, (int)field.GetRawConstantValue()!);
        }
    }

    [Theory]
    [InlineData(3010)]
    [InlineData(1641)]
    [InlineData(unchecked((int)0x8A150109))]
    [InlineData(unchecked((int)0x8A15010B))]
    public async Task Update_WithWingetRestartCode_SucceedsAndAsksForRestart(int exitCode)
    {
        FakeUpdateService service = CreateService(BothSources, (false, exitCode, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.Success);
        Assert.True(result.RestartRequired);
        Assert.Equal(exitCode, result.ExitCode);
        Assert.Single(service.Commands);
    }

    [Theory]
    [InlineData(unchecked((int)0x8A15002B))]
    [InlineData(unchecked((int)0x8A15004F))]
    public async Task Update_WithWingetUpToDateCode_IsAlreadyCurrent(int exitCode)
    {
        FakeUpdateService service = CreateService(BothSources, (false, exitCode, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.Success);
        Assert.True(result.AlreadyInstalled);
        Assert.False(result.RestartRequired);
        Assert.Single(service.Commands);
    }

    [Theory]
    [InlineData(3010)]
    [InlineData(1641)]
    public async Task Update_WithChocolateyRestartCode_SucceedsAndAsksForRestart(int exitCode)
    {
        FakeUpdateService service = CreateService(
            BothSources,
            (false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty),
            (false, exitCode, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.Success);
        Assert.True(result.RestartRequired);
    }

    [Fact]
    public async Task Update_WhenNeitherManagerHasThePackage_IsUnavailableAndInstallsNothing()
    {
        FakeUpdateService service = CreateService(
            BothSources,
            (false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty),
            (false, 1, string.Empty),
            (true, 0, "2.4.3"),
            (true, 0, NotInstalledList));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.Success);
        Assert.True(result.UpdateUnavailable);
        Assert.False(result.AlreadyInstalled);
        Assert.Equal("upgrade example -y --no-progress --fail-on-not-installed", service.Commands[1]);
        Assert.Equal("list example --exact", service.Commands[3]);
    }

    [Fact]
    public async Task Update_WithWingetOnlyAndNoPackageFound_IsUnavailable()
    {
        FakeUpdateService service = CreateService(
            WingetOnly,
            (false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.UpdateUnavailable);
    }

    [Fact]
    public async Task Update_WhenWingetFailsAndChocolateyDoesNotManageIt_ReportsTheWingetReason()
    {
        FakeUpdateService service = CreateService(
            BothSources,
            (false, PackageManagerExitCodes.Winget.InstallerHashMismatch, string.Empty),
            (false, 1, string.Empty),
            (true, 0, "2.4.3"),
            (true, 0, NotInstalledList));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.Success);
        Assert.False(result.UpdateUnavailable);
        Assert.Equal(PackageManagerExitCodes.Winget.InstallerHashMismatch, result.ExitCode);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_Failed, "Winget", Loc.UpdateFailure_Hash),
            result.Message);
    }

    [Fact]
    public async Task Update_WhenTheManagedChocolateyPackageFails_ReportsTheChocolateyReason()
    {
        FakeUpdateService service = CreateService(
            BothSources,
            (false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty),
            (false, 1, string.Empty),
            (true, 0, "2.4.3"),
            (true, 0, "example 1.0\n1 packages installed."));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.False(result.UpdateUnavailable);
        Assert.Equal(1, result.ExitCode);
    }

    [Theory]
    [InlineData("1.4.0", "list example --exact --local-only")]
    [InlineData("2.4.3", "list example --exact")]
    public async Task Update_ListsOnlyLocalPackagesOnEveryChocolateyVersion(string version, string expected)
    {
        FakeUpdateService service = CreateService(
            BothSources,
            (false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty),
            (false, 1, string.Empty),
            (true, 0, version),
            (true, 0, NotInstalledList));

        await service.UpdateApplicationAsync(App());

        Assert.Equal("--version", service.Commands[2]);
        Assert.Equal(expected, service.Commands[3]);
    }

    [Fact]
    public async Task Update_OfAChocolateyOnlyEntry_NeverInstallsASecondCopy()
    {
        FakeUpdateService service = CreateService(
            ChocolateyOnly,
            (false, 1, string.Empty),
            (true, 0, "2.4.3"),
            (true, 0, NotInstalledList));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.Equal("upgrade example -y --no-progress --fail-on-not-installed", service.Commands[0]);
        Assert.True(result.UpdateUnavailable);
    }

    [Fact]
    public async Task Update_WhenChocolateyExitsWithMinusOne_IsAnErrorAndNotATimeout()
    {
        FakeUpdateService service = CreateService(ChocolateyOnly, (false, -1, string.Empty), (true, 0, "2.4.3"), (true, 0, NotInstalledList));

        InstallResult result = await service.UpdateApplicationAsync(App());

        // The list shows that Chocolatey does not have it: a timeout would have skipped that question.
        Assert.True(result.UpdateUnavailable);
    }

    [Fact]
    public async Task Update_WhenTheCommandTimesOut_SaysSo()
    {
        FakeUpdateService service = CreateService(ChocolateyOnly);
        service.ProcessResults.Enqueue(new VendorCommandResult(false, -1, string.Empty, TimedOut: true));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_Failed, "Chocolatey", Loc.UpdateFailure_TimedOut),
            result.Message);
    }

    [Theory]
    [InlineData(ChocolateyOnly)]
    [InlineData(BothSources)]
    public async Task Update_WhenChocolateyCannotStart_DoesNotBlameIt(string sources)
    {
        FakeUpdateService service = CreateService(sources);
        if (sources == BothSources)
        {
            service.ProcessResults.Enqueue(new VendorCommandResult(false, PackageManagerExitCodes.Winget.NoPackageFound, string.Empty));
        }

        service.ProcessResults.Enqueue(new VendorCommandResult(false, -1, "not found", NotStarted: true));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.UpdateUnavailable);
        Assert.Empty(service.ProcessResults);
    }

    [Fact]
    public async Task Runner_WhenTheProgramDoesNotExist_ReportsNotStarted()
    {
        VendorCommandRunner runner = new VendorCommandRunner(
            Mock.Of<IPowerShellExecutionService>(), Mock.Of<IRepositoryPathService>(), Mock.Of<ILoggingService>());

        VendorCommandResult result = await runner.RunAsync(
            "winforge-absent-program", "--version", "Update command", new StringBuilder());

        Assert.True(result.NotStarted);
        Assert.False(result.TimedOut);
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.InstalledVersionUnknown)]
    [InlineData(PackageManagerExitCodes.Winget.PackagePinned)]
    public async Task Update_WhenWingetWillNeverUpdateIt_IsUnavailableWithTheReason(int exitCode)
    {
        FakeUpdateService service = CreateService(BothSources, (false, exitCode, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.True(result.UpdateUnavailable);
        Assert.Equal(
            exitCode == PackageManagerExitCodes.Winget.PackagePinned
                ? Loc.UpdateUnavailable_Pinned
                : Loc.UpdateUnavailable_VersionUnknown,
            result.UnavailableReason);
        Assert.Single(service.Commands);
    }

    [Fact]
    public async Task Update_WithNoApplicableUpdate_DoesNotClaimItIsTheLatest()
    {
        FakeUpdateService service = CreateService(
            WingetOnly, (false, PackageManagerExitCodes.Winget.UpdateNotApplicable, string.Empty));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_NoApplicableUpdate, AppId),
            result.Message);
    }

    [Theory]
    [InlineData(ApplicationStatus.Installed)]
    [InlineData(ApplicationStatus.AlreadyInstalled)]
    public async Task UpdateCoordinator_WhenUnavailable_RestoresTheStatus(ApplicationStatus status)
    {
        ApplicationModel app = new ApplicationModel { AppId = AppId, Name = AppId, Status = status };
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge
            .Setup(x => x.UpdateApplicationAsync(app, It.IsAny<Action<string>?>()))
            .ReturnsAsync(new InstallResult
            {
                UpdateUnavailable = true,
                UnavailableReason = "pinned",
                Message = "WinForge cannot update it: pinned"
            });
        AppUpdateCoordinator coordinator = new AppUpdateCoordinator(
            bridge.Object, Mock.Of<IApplicationDetectionService>(), new MockAppSettingsService { SettingsToReturn = new AppSettings() }, Mock.Of<IBatchResumeService>());

        await coordinator.UpdateAsync([app]);

        Assert.Equal(status, app.Status);
        Assert.Equal("WinForge cannot update it: pinned", app.StatusMessage);
    }

    [Fact]
    public async Task Update_WhenWingetTimesOut_DoesNotStartASecondSource()
    {
        FakeUpdateService service = CreateService(BothSources);
        service.ProcessResults.Enqueue(new VendorCommandResult(false, -1, string.Empty, TimedOut: true));

        InstallResult result = await service.UpdateApplicationAsync(App());

        Assert.Single(service.Commands);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_Failed, "Winget", Loc.UpdateFailure_TimedOut),
            result.Message);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task UnavailableUpdate_IsNotOfferedAgainByRecovery(bool installPath)
    {
        List<BatchItemOutcome> recorded = new List<BatchItemOutcome>();
        Mock<IBatchResumeService> resume = new Mock<IBatchResumeService>();
        resume
            .Setup(x => x.AppendCompletedAsync(It.IsAny<Guid>(), AppId, It.IsAny<BatchItemOutcome>(), It.IsAny<CancellationToken>()))
            .Callback((Guid _, string _, BatchItemOutcome outcome, CancellationToken _) => recorded.Add(outcome))
            .Returns(Task.CompletedTask);
        InstallResult unavailable = new InstallResult { UpdateUnavailable = true, Message = "unavailable" };
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge
            .Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync(unavailable);
        bridge
            .Setup(x => x.InstallApplicationAsync(It.IsAny<ApplicationModel>(), false, true, It.IsAny<Action<string>?>()))
            .ReturnsAsync(unavailable);
        MockAppSettingsService settings = new MockAppSettingsService { SettingsToReturn = new AppSettings() };

        if (installPath)
        {
            await new AppInstallationCoordinator(bridge.Object, settings, new PauseGate(), resume.Object)
                .InstallAsync([App()], new AppInstallationOptions(ForceUpdate: true));
        }
        else
        {
            await new AppUpdateCoordinator(bridge.Object, Mock.Of<IApplicationDetectionService>(), settings, resume.Object).UpdateAsync([App()]);
        }

        BatchCheckpoint checkpoint = new BatchCheckpoint(
            BatchCheckpoint.CurrentSchemaVersion,
            Guid.NewGuid(),
            BatchOperationKind.Update,
            BatchState.Completed,
            DateTimeOffset.UtcNow,
            DateTimeOffset.UtcNow,
            [AppId],
            [new BatchCompletedItem(AppId, Assert.Single(recorded), DateTimeOffset.UtcNow)],
            new BatchOptions(ForceUpdate: false));
        Assert.Empty(checkpoint.GetRetryAppIds());
        Assert.NotEqual(
            "Preflight_" + recorded[0],
            WinForge.GUI.Resources.LocalizationProvider.Instance["Preflight_" + recorded[0]]);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Receipt_CarriesRestartUnavailableAndExitCode(bool present)
    {
        string json = present
            ? """{"Success":true,"RestartRequired":true,"UpdateUnavailable":true,"ExitCode":3010}"""
            : """{"Success":true,"ExitCode":null}""";
        using JsonDocument document = JsonDocument.Parse(json);

        InstallResult result = ApplicationManagementServiceImpl.ParseEngineReceipt(document.RootElement, new StringBuilder());

        Assert.Equal(present, result.RestartRequired);
        Assert.Equal(present, result.UpdateUnavailable);
        Assert.Equal(present ? 3010 : null, result.ExitCode);
    }

    [Fact]
    public async Task InstallCoordinator_CountsRestartAndUnavailableAndKeepsTheUpdateBadge()
    {
        ApplicationModel restart = new ApplicationModel { AppId = "Restart", Name = "Restart" };
        ApplicationModel unmanaged = new ApplicationModel
        {
            AppId = "Unmanaged",
            Name = "Unmanaged",
            Status = ApplicationStatus.UpdateAvailable
        };
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge
            .Setup(x => x.InstallApplicationAsync(It.IsAny<ApplicationModel>(), false, true, It.IsAny<Action<string>?>()))
            .ReturnsAsync((ApplicationModel app, bool _, bool _, Action<string>? _) => app.AppId == "Restart"
                ? new InstallResult { Success = true, RestartRequired = true }
                : new InstallResult { Success = false, UpdateUnavailable = true, Message = "unavailable" });
        MockAppSettingsService settings = new MockAppSettingsService { SettingsToReturn = new AppSettings() };
        AppInstallationCoordinator coordinator = new AppInstallationCoordinator(
            bridge.Object, settings, new PauseGate(), Mock.Of<IBatchResumeService>());

        AppInstallationResult result = await coordinator.InstallAsync(
            [restart, unmanaged], new AppInstallationOptions(ForceUpdate: true));

        Assert.Equal(1, result.RestartRequiredCount);
        Assert.Equal(1, result.UpdateUnavailableCount);
        Assert.Equal(1, result.InstalledCount);
        Assert.Equal(0, result.FailedCount);
        Assert.Equal(0, result.AlreadyInstalledCount);
        Assert.Equal(Loc.Status_RestartRequired, restart.StatusMessage);
        Assert.Equal(ApplicationStatus.UpdateAvailable, unmanaged.Status);
        Assert.Equal(Loc.Status_UpdateUnavailable, unmanaged.StatusMessage);
    }

    [Fact]
    public async Task UpdateCoordinator_CountsUnavailableApartAndSaysWhenARestartIsNeeded()
    {
        ApplicationModel restart = App("Restart");
        ApplicationModel unmanaged = App("Unmanaged");
        unmanaged.AvailableVersion = "2.0";
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge
            .Setup(x => x.UpdateApplicationAsync(It.IsAny<ApplicationModel>(), It.IsAny<Action<string>?>()))
            .ReturnsAsync((ApplicationModel app, Action<string>? _) => app.AppId == "Restart"
                ? new InstallResult { Success = true, RestartRequired = true }
                : new InstallResult { Success = false, UpdateUnavailable = true, Message = "unavailable" });
        bridge
            .Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>(), true))
            .ReturnsAsync(UpdateCheckResult.UpToDate("2.0"));
        AppUpdateCoordinator coordinator = new AppUpdateCoordinator(
            bridge.Object, Mock.Of<IApplicationDetectionService>(), new MockAppSettingsService { SettingsToReturn = new AppSettings() }, Mock.Of<IBatchResumeService>());

        AppUpdateResult result = await coordinator.UpdateAsync([restart, unmanaged]);

        Assert.Equal(1, result.UpdatedCount);
        Assert.Equal(0, result.FailedCount);
        Assert.Equal(0, result.SkippedCount);
        Assert.Equal(1, result.RestartRequiredCount);
        Assert.Equal(1, result.UpdateUnavailableCount);
        Assert.Equal(Loc.Status_RestartRequired, restart.StatusMessage);
        Assert.Equal(ApplicationStatus.UpdateAvailable, unmanaged.Status);
        Assert.Equal("2.0", unmanaged.AvailableVersion);
        Assert.Equal(Loc.Status_UpdateUnavailable, unmanaged.StatusMessage);
    }

    [Fact]
    public async Task Prerequisites_WithFailedSteps_ReturnsFalseAndNamesThem()
    {
        using TempRepository repository = new TempRepository(
            "function Start-PrerequisitesInstallation { [ordered]@{ FailedSteps = [string[]]@('Java', 'DotNet') } }");
        PrerequisitesServiceImpl service = repository.CreateService();
        List<string> messages = new List<string>();

        bool success = await service.InstallPrerequisitesAsync(messages.Add);

        Assert.False(success);
        Assert.Contains(string.Format(CultureInfo.CurrentCulture, Loc.Prerequisites_StepsFailed, "Java, DotNet"), messages);
        Assert.DoesNotContain(messages, m => m.Contains("___", StringComparison.Ordinal));
        Assert.False(await service.InstallPrerequisiteAsync("Java"));
    }

    [Fact]
    public async Task Prerequisites_WithoutFailedSteps_ReturnsTrue()
    {
        using TempRepository repository = new TempRepository(
            "function Start-PrerequisitesInstallation { [ordered]@{ FailedSteps = [string[]]@() } }");

        Assert.True(await repository.CreateService().InstallPrerequisitesAsync());
    }

    private static ApplicationModel App(string appId = AppId)
        => new ApplicationModel { AppId = appId, Name = appId, Status = ApplicationStatus.UpdateAvailable };

    private static FakeUpdateService CreateService(string json, params (bool Success, int ExitCode, string Output)[] results)
    {
        using JsonDocument document = JsonDocument.Parse(json);
        JsonElement data = document.RootElement.Clone();
        Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
        cache.Setup(x => x.EnsureApplicationsCacheAsync()).Returns(Task.CompletedTask);
        cache.Setup(x => x.TryGetApplicationData(AppId, out data)).Returns(true);

        FakeUpdateService service = new FakeUpdateService(cache.Object);
        foreach ((bool Success, int ExitCode, string Output) result in results)
        {
            service.Results.Enqueue(result);
        }

        return service;
    }

    private sealed class FakeUpdateService : ApplicationManagementServiceImpl
    {
        public FakeUpdateService(IApplicationCacheService cache)
            : base(
                Mock.Of<IRepositoryPathService>(),
                Mock.Of<IPowerShellExecutionService>(),
                cache,
                Mock.Of<IApplicationDetectionService>(),
                Mock.Of<IApplicationLauncher>())
        {
        }

        public List<string> Commands { get; } = new();

        public Queue<(bool Success, int ExitCode, string Output)> Results { get; } = new();

        /// <summary>When filled, stands for the process itself instead of the exit code tuple.</summary>
        public Queue<VendorCommandResult> ProcessResults { get; } = new();

        protected override Task<(bool Success, int ExitCode, string Output)> ExecuteUpdateCommandAsync(
            string command,
            string arguments,
            StringBuilder logBuilder)
        {
            Commands.Add(arguments);
            return Results.Count > 0
                ? Task.FromResult(Results.Dequeue())
                : base.ExecuteUpdateCommandAsync(command, arguments, logBuilder);
        }

        private protected override Task<VendorCommandResult> RunVendorUpdateCommandAsync(
            string command,
            string arguments,
            StringBuilder logBuilder)
            => Task.FromResult(ProcessResults.Dequeue());
    }

    /// <summary>Stand-in modules, so the real script runs without installing anything.</summary>
    private sealed class TempRepository : IDisposable
    {
        private readonly string _root = Directory.CreateTempSubdirectory("winforge-prereq-").FullName;

        public TempRepository(string prerequisitesModule)
        {
            File.WriteAllText(Path.Join(_root, "Prerequisites.psm1"), prerequisitesModule);
            File.WriteAllText(Path.Join(_root, "Localization.psm1"), "function Initialize-Localization { param($Locale) }");
            File.WriteAllText(Path.Join(_root, "Core.psm1"), string.Empty);
            File.WriteAllText(Path.Join(_root, "ModuleLoader.psm1"), string.Empty);
        }

        public PrerequisitesServiceImpl CreateService()
        {
            Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
            paths.Setup(x => x.GetPathForPowerShell(It.IsAny<string[]>()))
                .Returns((string[] parts) => Path.Join(_root, parts[^1]));
            paths.Setup(x => x.GetSafeRepositoryRoot()).Returns(_root);

            return new PrerequisitesServiceImpl(
                paths.Object,
                new PowerShellExecutionService(paths.Object),
                Mock.Of<IVersionService>(),
                Mock.Of<ISystemInfoService>(),
                Mock.Of<IAppSettingsService>());
        }

        public void Dispose() => Directory.Delete(_root, recursive: true);
    }
}
