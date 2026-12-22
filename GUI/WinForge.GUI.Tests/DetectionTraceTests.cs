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

using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using Microsoft.Win32;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using Xunit;

namespace WinForge.GUI.Tests;

/// <summary>
/// What a scan could not establish leaves a trace and is never counted as complete.
/// </summary>
public sealed class DetectionTraceTests
{
    [Fact]
    public async Task UndeterminedRule_IsLoggedOncePerScanWithItsReason()
    {
        using TestWorkspace workspace = new TestWorkspace();
        WriteDatabase(workspace, """
            { "Applications": { "Acme": { "Name": "Acme",
              "Detection": { "Method": "Command", "Command": "python --version" } } } }
            """);
        List<string> warnings = [];
        Mock<ILoggingService> logger = new Mock<ILoggingService>();
        logger.Setup(x => x.LogWarning(It.IsAny<string>(), It.IsAny<string?>()))
            .Callback<string, string?>((message, _) => warnings.Add(message));
        Mock<ILoggerFactory> factory = new Mock<ILoggerFactory>();
        factory.Setup(x => x.CreateLogger<JsonApplicationDetectionService>()).Returns(logger.Object);
        Mock<IDetectionProbe> probe = new Mock<IDetectionProbe>();
        probe.Setup(x => x.ProbeAsync(
                It.IsAny<DetectionConfiguration>(), It.IsAny<PathValidationPolicy>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync(DetectionProbeResult.Error("Command timed out."));
        JsonApplicationDetectionService rules = new JsonApplicationDetectionService(
            Paths(workspace), factory.Object, probe.Object);

        await rules.EvaluateRulesAsync();

        string warning = Assert.Single(warnings);
        Assert.Contains("Acme", warning, StringComparison.Ordinal);
        Assert.Contains("Command timed out.", warning, StringComparison.Ordinal);
    }

    [Fact]
    public async Task FailedRegistryHive_LeavesTheScanIncomplete()
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ScriptedScan service = ScriptedScan.Create(workspace, new FailingRegistry());

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.False(result.IsComplete);
    }

    [Theory]
    [InlineData(null, false)]
    [InlineData("", true)]
    public async Task FailedExactQueryForACutId_LeavesTheScanIncomplete(string? answer, bool complete)
    {
        using TestWorkspace workspace = new TestWorkspace();
        using ScriptedScan service = ScriptedScan.Create(workspace, new EmptyRegistry());
        service.List = "Epic Games Launch\u2026  EpicGames.EpicGamesLaun\u2026  1.0";
        service.ExactAnswer = answer;

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.Equal(complete, result.IsComplete);
    }

    [Theory]
    [InlineData(0, "rows", "rows")]
    [InlineData(-1978335212, "No installed package found", "")]
    [InlineData(1, "error", null)]
    public void WingetList_NothingListedIsNotAFailure(int exitCode, string output, string? expected)
    {
        Assert.Equal(expected, HybridDetectionService.ReadWingetListResult(exitCode, output));
    }

    [Theory]
    [InlineData("Name  Id  Version\n-----------------\nGit  Git.Git  2.0\n", true)]
    [InlineData("A source failed.\n", false)]
    public async Task FailedListing_KeepsItsRowsAndIsIncomplete(string output, bool rows)
    {
        using TestWorkspace workspace = new TestWorkspace();
        WriteDatabase(workspace, """{ "Applications": {} }""");
        LoggerFactory factory = new LoggerFactory();
        using FailingListScan service = new FailingListScan(
            factory, new EmptyRegistry(), new JsonApplicationDetectionService(
                Paths(workspace), null, new DetectionProbe(null, null, new NoPackages())))
        {
            Output = output
        };

        BatchDetectionResult result = await service.GetInstalledPackagesAsync();

        Assert.False(result.IsComplete);
        Assert.Equal(rows, result.WingetList.Contains("Git.Git", StringComparison.Ordinal));
    }

    [Fact]
    public async Task WindowsFeatureCheckThatTimesOut_IsUndeterminedNotAbsent()
    {
        DetectionProbe probe = new DetectionProbe(null, null, null, new TimedOutRunner());

        DetectionProbeResult result = await probe.ProbeAsync(
            new DetectionConfiguration { Method = "WindowsFeature", FeatureName = "TelnetClient" },
            PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Error, result.Outcome);
    }

    private static RepositoryPathService Paths(TestWorkspace workspace) =>
        new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]);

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
        public Task<DetectionProcessResult> RunAsync(ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken) =>
            Task.FromResult(new DetectionProcessResult(0, string.Empty, string.Empty, TimedOut: true));
    }

    private sealed class EmptyRegistry : RegistryDetectionService
    {
        protected internal override void ScanRegistryPath(
            RegistryKey root, string path, bool isUserScope, ConcurrentBag<InstalledPackageInfo> results)
        {
        }
    }

    private sealed class FailingRegistry : RegistryDetectionService
    {
        protected internal override void ScanRegistryPath(
            RegistryKey root, string path, bool isUserScope, ConcurrentBag<InstalledPackageInfo> results) =>
            throw new UnauthorizedAccessException("denied");
    }

    private sealed class NoPackages : IAppxPackageProvider
    {
        public Task<IReadOnlyList<AppxPackageEntry>> GetPackagesAsync(CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyList<AppxPackageEntry>>([]);

        public void Invalidate()
        {
        }
    }

    private sealed class FailingListScan : HybridDetectionService
    {
        public FailingListScan(
            ILoggerFactory factory, RegistryDetectionService registry, JsonApplicationDetectionService rules)
            : base(factory, registry, rules, new NoPackages())
        {
        }

        public string Output { get; init; } = string.Empty;

        internal override Task<bool> IsWinGetModuleAvailableAsync() => Task.FromResult(false);

        internal override Task<(int? ExitCode, string Output)> RunWingetProcessAsync(string arguments) =>
            Task.FromResult<(int?, string)>((1, Output));
    }

    private sealed class ScriptedScan : HybridDetectionService
    {
        private ScriptedScan(
            ILoggerFactory factory, RegistryDetectionService registry, JsonApplicationDetectionService rules)
            : base(factory, registry, rules, new NoPackages())
        {
        }

        public string List { get; set; } = string.Empty;

        public string? ExactAnswer { get; set; }

        public static ScriptedScan Create(TestWorkspace workspace, RegistryDetectionService registry)
        {
            WriteDatabase(workspace, """{ "Applications": {} }""");
            return new ScriptedScan(new LoggerFactory(), registry, new JsonApplicationDetectionService(
                Paths(workspace), null, new DetectionProbe(null, null, new NoPackages())));
        }

        internal override Task<bool> IsWinGetModuleAvailableAsync() => Task.FromResult(false);

        internal override Task<string?> QueryCliInstalledListAsync() => Task.FromResult<string?>(List);

        internal override Task<string?> QueryCliExactAsync(string id) => Task.FromResult(ExactAnswer);
    }
}
