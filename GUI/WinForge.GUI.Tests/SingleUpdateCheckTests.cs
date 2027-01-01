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

using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// The check of one application: what winget does not cover is no failure, what it does not
/// answer is one, and both the log and the retry are exact.
/// </summary>
public class SingleUpdateCheckTests
{
    private const string AppKey = "ExampleApp";
    private const int NotFound = PackageManagerExitCodes.Winget.NoPackageFound;
    private const int Internal = PackageManagerExitCodes.Winget.InternalError;

    private readonly Mock<ILoggingService> _log = new();

    [Theory]
    [InlineData(NotFound, 0)]
    [InlineData(0, NotFound)]
    public async Task PackageUnknownToWinget_IsNotCovered(int list, int show)
    {
        UpdateCheckResult result = await Check(
            new WingetVersionAnswer(string.Empty, list), new WingetVersionAnswer(string.Empty, show));

        Assert.True(result.IsNotCovered);
        Assert.Null(result.ErrorMessage);
    }

    [Fact]
    public async Task ApplicationWithoutWingetId_IsNotCovered()
    {
        UpdateCheckResult result = await Check(
            new WingetVersionAnswer("1.0", 0), new WingetVersionAnswer("2.0", 0), """{"Sources":{}}""");

        Assert.True(result.IsNotCovered);
    }

    [Theory]
    [InlineData(Internal)]
    [InlineData(null)]
    public async Task StoppedList_IsAFailure_AndTheLogNamesTheApplicationAndTheReason(int? exitCode)
    {
        UpdateCheckResult result = await Check(
            new WingetVersionAnswer(string.Empty, exitCode, "winget list stopped 0x8A150001"),
            new WingetVersionAnswer("2.0", 0));

        Assert.NotNull(result.ErrorMessage);
        Assert.False(result.IsNotCovered);
        _log.Verify(x => x.LogWarning(
            It.Is<string>(message => message.Contains(AppKey) && message.Contains("0x8A150001")), It.IsAny<string?>()));
    }

    [Theory]
    [InlineData(Internal, 0, 2, "2.0")]
    [InlineData(Internal, Internal, 2, "")]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork, 0, 1, "")]
    public async Task Query_AsksAgainOnceOnAnInternalErrorOnly(int first, int second, int calls, string version)
    {
        int made = 0;
        VendorCommandRunner runner = Runner(_ =>
        {
            // A third call succeeds, so that a retry without end still ends
            int code = made == 0 ? first : made == 1 ? second : 0;
            made++;
            return Task.FromResult<(int?, string)>((code, code == 0 ? "Version: 2.0" : string.Empty));
        });

        WingetVersionAnswer answer = await runner.QueryWingetVersionAsync(
            "Some.Thing", "show --id \"Some.Thing\"", VersionServiceImpl.ParseVersionFromWingetShow);

        Assert.Equal(calls, made);
        Assert.Equal(version, answer.Version);
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork, "0x8A150107")]
    [InlineData(null, "timed out")]
    public async Task Query_LogsEveryFailure_WithPackageCommandAndCause(int? exitCode, string cause)
    {
        VendorCommandRunner runner = Runner(_ => Task.FromResult((exitCode, string.Empty)));

        WingetVersionAnswer answer = await runner.QueryWingetVersionAsync(
            "Some.Thing", "list --id \"Some.Thing\"", VersionServiceImpl.ParseVersionFromWingetList);

        Assert.Equal(exitCode, answer.ExitCode);
        Assert.NotNull(answer.Problem);
        _log.Verify(x => x.LogWarning(
            It.Is<string>(message => message.Contains("Some.Thing") && message.Contains("winget list") && message.Contains(cause)),
            It.IsAny<string?>()));
    }

    [Fact]
    public async Task Query_LogsAnUnknownPackageAsAnAnswer()
    {
        VendorCommandRunner runner = Runner(_ => Task.FromResult(((int?)NotFound, string.Empty)));

        WingetVersionAnswer answer = await runner.QueryWingetVersionAsync(
            "Some.Thing", "list --id \"Some.Thing\"", VersionServiceImpl.ParseVersionFromWingetList);

        Assert.Equal(NotFound, answer.ExitCode);
        _log.Verify(x => x.LogInfo(
            It.Is<string>(message => message.Contains("Some.Thing") && message.Contains("0x8A150014")), It.IsAny<string?>()));
        _log.Verify(x => x.LogWarning(It.IsAny<string>(), It.IsAny<string?>()), Times.Never);
    }

    [Theory]
    [InlineData(ApplicationStatus.Installed)]
    [InlineData(ApplicationStatus.UpdateAvailable)]
    public async Task ScanWithoutBatchDetection_KeepsTheVersionOfAnApplicationNotCovered(ApplicationStatus detected)
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.Setup(x => x.GetApplicationStatusAsync(AppKey)).ReturnsAsync(detected);
        bridge.Setup(x => x.CheckApplicationUpdateAsync(It.IsAny<ApplicationModel>()))
            .ReturnsAsync(UpdateCheckResult.NotCovered());
        AppScanCoordinator coordinator = new(
            bridge.Object, Mock.Of<IApplicationDetectionService>(), new MockAppSettingsService());
        ApplicationModel app = new() { AppId = AppKey, Name = AppKey, CurrentVersion = "1.0" };

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(detected, app.Status);
        Assert.Equal("1.0", app.CurrentVersion);
        Assert.False(result.UpdateCheckFailed);
        Assert.Equal(
            detected == ApplicationStatus.Installed
                ? WinForge.GUI.Resources.Resources.Status_Installed
                : WinForge.GUI.Resources.Resources.Status_UpdateAvailable,
            app.StatusMessage);
    }

    private VendorCommandRunner Runner(Func<string, Task<(int?, string)>> query) =>
        new(Mock.Of<IPowerShellExecutionService>(), Mock.Of<IRepositoryPathService>(), _log.Object)
        {
            WingetQuery = query
        };

    private Task<UpdateCheckResult> Check(
        WingetVersionAnswer list,
        WingetVersionAnswer show,
        string data = """{"Sources":{"Winget":"Some.Thing"}}""")
    {
        JsonElement element = JsonDocument.Parse(data).RootElement.Clone();
        Mock<IApplicationCacheService> cache = new();
        cache.Setup(x => x.EnsureApplicationsCacheAsync()).Returns(Task.CompletedTask);
        cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out element)).Returns(true);
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<ApplicationManagementServiceImpl>()).Returns(_log.Object);
        AnsweringService service = new(cache.Object, factory.Object, list, show);

        return service.CheckApplicationUpdateAsync(
            new ApplicationModel { AppId = AppKey, Name = AppKey, Status = ApplicationStatus.Installed });
    }

    private sealed class AnsweringService(
        IApplicationCacheService cache,
        ILoggerFactory loggers,
        WingetVersionAnswer list,
        WingetVersionAnswer show) : ApplicationManagementServiceImpl(
        Mock.Of<IRepositoryPathService>(),
        Mock.Of<IPowerShellExecutionService>(),
        cache,
        Mock.Of<IApplicationDetectionService>(),
        Mock.Of<IApplicationLauncher>(),
        loggers)
    {
        private protected override Task<WingetVersionAnswer> GetInstalledVersionAsync(string wingetId) =>
            Task.FromResult(list);

        private protected override Task<WingetVersionAnswer> GetRepositoryVersionAsync(string wingetId) =>
            Task.FromResult(show);
    }
}
