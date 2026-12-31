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
using System.Text.RegularExpressions;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// An update waits for another installation as the engine does.
/// </summary>
public class InstallerBusyRetryTests
{
    private const int WingetBusy = PackageManagerExitCodes.Winget.InstallInProgress;
    private const int InstallerBusy = PackageManagerExitCodes.General.InstallInProgress;
    private const string ChocolateyOnly = """{ "Sources": { "Chocolatey": "example" } }""";

    [Fact]
    public void DelaysAndMinimum_AreThoseOfTheEngine()
    {
        string source = Module("InstallationMethods.psm1");

        int[] delays = Capture(source, @"\$script:InstallBusyRetryDelaysSeconds\s*=\s*@\((?<v>[^)]*)\)")
            .Split(',')
            .Select(value => int.Parse(value, CultureInfo.InvariantCulture))
            .ToArray();
        int minimum = int.Parse(
            Capture(source, @"\$script:MinimumRetrySeconds\s*=\s*(?<v>\d+)"), CultureInfo.InvariantCulture);

        Assert.Equal(delays, InstallerBusyRetry.Delays.Select(delay => (int)delay.TotalSeconds));
        Assert.Equal(minimum, (int)InstallerBusyRetry.MinimumTimeForRetry.TotalSeconds);
    }

    [Fact]
    public void BusyCodes_AreThoseOfTheEngineUpgrade()
    {
        string source = Module("InstallationOrchestrator.psm1");

        Assert.Equal(
            "$script:WingetCodes.InstallInProgress, $script:GeneralCodes.InstallInProgress",
            Capture(source, @"\$script:WingetUpgradeBusyCodes\s*=\s*@\((?<v>[^)]*)\)"));
        Assert.Equal(
            "$script:GeneralCodes.InstallInProgress",
            Capture(source, @"\$script:ChocolateyUpgradeBusyCodes\s*=\s*@\((?<v>[^)]*)\)"));
        Assert.True(InstallerBusyRetry.IsWingetBusy(WingetBusy));
        Assert.True(InstallerBusyRetry.IsWingetBusy(InstallerBusy));
        Assert.True(InstallerBusyRetry.IsInstallerBusy(InstallerBusy));
        Assert.False(InstallerBusyRetry.IsInstallerBusy(WingetBusy));
    }

    [Theory]
    [InlineData(WingetBusy)]
    [InlineData(InstallerBusy)]
    public async Task Winget_StillBusyAfterEveryDelay_IsReportedAndChocolateyIsNotStarted(int exitCode)
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(
            ScriptedUpdateService.BothSources, exitCode, exitCode, exitCode, exitCode);
        List<string> messages = new List<string>();

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App(), messages.Add);

        Assert.Equal(InstallerBusyRetry.Delays, service.Delays);
        Assert.Equal(4, service.Commands.Count);
        Assert.All(service.Commands, command => Assert.StartsWith("winget upgrade", command, StringComparison.Ordinal));
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.UpdateResult_Failed, "Winget", Loc.UpdateFailure_InstallerBusy),
            result.Message);
        Assert.Equal(
            new[] { 15, 30, 60 }.Select(Waiting),
            messages.Where(message => new[] { 15, 30, 60 }.Select(Waiting).Contains(message)));
    }

    [Fact]
    public async Task Winget_FreeAtTheSecondAttempt_Succeeds()
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(ScriptedUpdateService.BothSources, WingetBusy, 0);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.True(result.Success);
        Assert.Equal([TimeSpan.FromSeconds(15)], service.Delays);
        Assert.Equal(service.Commands[0], service.Commands[1]);
    }

    [Fact]
    public async Task Chocolatey_Busy_IsRetried()
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(ChocolateyOnly, InstallerBusy, 0);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.True(result.Success);
        Assert.Equal([TimeSpan.FromSeconds(15)], service.Delays);
        Assert.Equal(2, service.Commands.Count);
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.PackageInUse)]
    [InlineData(PackageManagerExitCodes.Winget.InstallerHashMismatch)]
    public async Task OtherCodes_AreNotRetriedAndStillTryTheOtherSource(int exitCode)
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(ScriptedUpdateService.BothSources, exitCode, 0);
        service.BlockingPrograms = new Services.LockedFiles.BlockingProgramSearch(Mock.Of<ILoggingService>())
        {
            ResolveFolder = (_, _) => null,
        };

        await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Empty(service.Delays);
        Assert.StartsWith("choco upgrade", service.Commands[1], StringComparison.Ordinal);
    }

    // 75 seconds leave 60 after the first delay of 15, one second less does not.
    [Theory]
    [InlineData(75, 1)]
    [InlineData(74, 0)]
    public async Task Retry_NeedsAMinuteLeftAfterTheDelay(int limitSeconds, int retries)
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(
            ScriptedUpdateService.BothSources, TimeSpan.FromSeconds(limitSeconds), WingetBusy, WingetBusy);

        await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal(retries, service.Delays.Count);
        Assert.Equal(retries + 1, service.Commands.Count);
    }

    [Fact]
    public void TimeForASecondSource_IsThatOfTheEngine()
    {
        string source = Module("InstallationOrchestrator.psm1");

        int minimum = int.Parse(
            Capture(source, @"\$script:MinimumSourceSeconds\s*=\s*(?<v>\d+)"), CultureInfo.InvariantCulture);

        Assert.Equal(minimum, (int)UpdateSourcePolicy.MinimumTimeForSecondSource.TotalSeconds);
    }

    // Winget takes 100 seconds: 160 leave a minute for Chocolatey, one second less does not.
    [Theory]
    [InlineData(160, 2)]
    [InlineData(159, 1)]
    public async Task SecondSource_NeedsAMinuteLeft(int limitSeconds, int commands)
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(
            ScriptedUpdateService.BothSources,
            TimeSpan.FromSeconds(limitSeconds),
            PackageManagerExitCodes.Winget.InstallerHashMismatch, 0);
        service.CommandDuration = TimeSpan.FromSeconds(100);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal(commands, service.Commands.Count);
        Assert.Equal(commands == 2, result.Success);
        if (commands == 1)
        {
            Assert.Equal(PackageManagerExitCodes.Winget.InstallerHashMismatch, result.ExitCode);
            Assert.Contains("Winget", result.Message, StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task EveryCommandAndWait_SharesOneTimeLimit()
    {
        ScriptedUpdateService service = ScriptedUpdateService.Create(
            ScriptedUpdateService.BothSources,
            TimeSpan.FromSeconds(600),
            WingetBusy, PackageManagerExitCodes.Winget.InstallerHashMismatch, 0);
        service.CommandDuration = TimeSpan.FromSeconds(100);

        await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        // 600, then less the first command and the delay, then less the second command.
        Assert.Equal(
            new TimeSpan?[] { TimeSpan.FromSeconds(600), TimeSpan.FromSeconds(485), TimeSpan.FromSeconds(385) },
            service.TimesLeft);
    }

    [Fact]
    public async Task Runner_StopsAtTheTimeLeftRatherThanTheWholeTimeout()
    {
        VendorCommandRunner runner = Runner();
        Stopwatch elapsed = Stopwatch.StartNew();

        VendorCommandResult result = await runner.RunAsync(
            "powershell.exe", "-NoProfile -NonInteractive -Command Start-Sleep -Seconds 60",
            "Update command", new StringBuilder(), TimeSpan.FromMilliseconds(500));

        Assert.True(result.TimedOut);
        Assert.True(elapsed.Elapsed < TimeSpan.FromSeconds(30), elapsed.Elapsed.ToString());
    }

    [Fact]
    public async Task Runner_WithNoTimeLeft_StartsNothing()
    {
        VendorCommandResult result = await Runner().RunAsync(
            "winforge-absent-program", "--version", "Update command", new StringBuilder(), TimeSpan.Zero);

        Assert.True(result.TimedOut);
        Assert.False(result.NotStarted);
    }

    private static VendorCommandRunner Runner()
        => new VendorCommandRunner(
            Mock.Of<IPowerShellExecutionService>(x => x.InstallationTimeoutMs == 600000),
            Mock.Of<IRepositoryPathService>(),
            Mock.Of<ILoggingService>());

    private static string Waiting(int seconds)
        => string.Format(CultureInfo.CurrentCulture, Loc.UpdateProgress_InstallerBusy, seconds);

    private static string Module(string name)
        => File.ReadAllText(RepositoryPathHelper.FindFile("Modules", name));

    private static string Capture(string source, string pattern)
    {
        System.Text.RegularExpressions.Match match = Regex.Match(source, pattern);
        Assert.True(match.Success, pattern);
        return match.Groups["v"].Value;
    }
}
