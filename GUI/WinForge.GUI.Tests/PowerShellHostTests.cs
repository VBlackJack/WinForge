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
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using Xunit;
using Xunit.Abstractions;

namespace WinForge.GUI.Tests;

/// <summary>
/// The PowerShell the application starts, and the first statement of what it gives to it.
/// </summary>
[Collection("ChocolateyRoot")]
public sealed class PowerShellHostTests
{
    private const int CommandLineLimit = 32767;

    private readonly ITestOutputHelper _output;

    public PowerShellHostTests(ITestOutputHelper output) => _output = output;

    [Fact]
    public void Resolve_PowerShell7OfProgramFiles_Wins()
    {
        using TestWorkspace workspace = new();
        string programFiles = Path.Join(workspace.RootPath, "Program Files");
        string system = Path.Join(workspace.RootPath, "System32");
        string expected = CreateFile(programFiles, "PowerShell", "7", "pwsh.exe");
        CreateFile(system, "WindowsPowerShell", "v1.0", "powershell.exe");

        Assert.Equal(expected, PowerShellHost.Resolve(programFiles, system));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Resolve_WithoutPowerShell7OfProgramFiles_TakesWindowsPowerShell(bool present)
    {
        using TestWorkspace workspace = new();
        string programFiles = Path.Join(workspace.RootPath, "Program Files");
        string system = Path.Join(workspace.RootPath, "System32");
        string expected = Path.Join(system, "WindowsPowerShell", "v1.0", "powershell.exe");
        if (present)
        {
            CreateFile(system, "WindowsPowerShell", "v1.0", "powershell.exe");
        }

        string inPath = Path.GetDirectoryName(CreateFile(workspace.RootPath, "tools", "pwsh.exe"))!;
        CreateFile(workspace.RootPath, "user", "Microsoft", "WindowsApps", "pwsh.exe");
        string? path = Environment.GetEnvironmentVariable("PATH");
        string? localAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
        try
        {
            Environment.SetEnvironmentVariable("PATH", inPath + Path.PathSeparator + path);
            Environment.SetEnvironmentVariable("LOCALAPPDATA", Path.Join(workspace.RootPath, "user"));

            Assert.Equal(expected, PowerShellHost.Resolve(programFiles, system));
        }
        finally
        {
            Environment.SetEnvironmentVariable("PATH", path);
            Environment.SetEnvironmentVariable("LOCALAPPDATA", localAppData);
        }
    }

    [Fact]
    public async Task ExecutePowerShellScript_BeginsWithTheModulePathStatement()
    {
        PowerShellExecutionService service = new(new RepositoryPathService());

        string output = await service.ExecutePowerShellScriptAsync(FirstLineOfOwnScript);

        Assert.Equal(PowerShellHost.ModulePathStatement, output.Trim());
    }

    [Fact]
    public async Task ExecutePowerShellWithStreaming_BeginsWithTheModulePathStatement()
    {
        PowerShellExecutionService service = new(new RepositoryPathService());
        List<string> lines = [];

        (bool success, string error) = await service.ExecutePowerShellWithStreamingAsync(
            FirstLineOfOwnScript + "\n'___SUCCESS___'", lines.Add);

        Assert.True(success, error);
        Assert.Equal(PowerShellHost.ModulePathStatement, Assert.Single(lines));
    }

    [Fact]
    public async Task WindowsFeatureDetection_StartsWindowsPowerShellOfWindowsWithTheStatement()
    {
        RecordingRunner runner = new();
        DetectionProbe probe = new(null, new RepositoryPathService(), null, runner);

        await probe.ProbeAsync(
            new DetectionConfiguration { Method = DetectionMethodStrings.WindowsFeature, FeatureName = "TelnetClient" },
            PathValidationPolicy.Strict);

        AssertWindowsPowerShell(Assert.Single(runner.Starts));
    }

    [Fact]
    public async Task AppxListing_StartsWindowsPowerShellOfWindowsWithTheStatement()
    {
        RecordingRunner runner = new();

        await new AppxPackageProvider(runner).GetPackagesAsync(CancellationToken.None);

        AssertWindowsPowerShell(Assert.Single(runner.Starts));
    }

    [Fact]
    public void Installation_BeginsWithTheModulePathStatement()
    {
        ProcessStartInfo startInfo = CreateInstallationStart(null);

        Assert.StartsWith(PowerShellHost.ModulePathStatement + "\n", Decode(startInfo), StringComparison.Ordinal);
    }

    [Fact]
    public void Installation_OfTheLongestDefinition_FitsTheCommandLine()
    {
        using JsonDocument catalog = JsonDocument.Parse(File.ReadAllText(
            new RepositoryPathService().GetPath("Apps", "Database", "applications.json")));
        string longest = catalog.RootElement.GetProperty("Applications").EnumerateObject()
            .Select(entry => entry.Value.GetRawText())
            .MaxBy(text => Encoding.UTF8.GetByteCount(text))!;

        ProcessStartInfo startInfo = CreateInstallationStart(longest);

        // The quoted program, a space and the arguments
        int length = startInfo.FileName.Length + 3 + startInfo.Arguments.Length;
        string bare = Decode(startInfo)[(PowerShellHost.ModulePathStatement.Length + 1)..];
        int withoutStatement = length
            - Convert.ToBase64String(Encoding.Unicode.GetBytes(Decode(startInfo))).Length
            + Convert.ToBase64String(Encoding.Unicode.GetBytes(bare)).Length;
        _output.WriteLine($"Definition {longest.Length} characters; command line {withoutStatement} without the statement, {length} with it");
        Assert.InRange(length, 1, CommandLineLimit - 1);
    }

    private const string FirstLineOfOwnScript = """
        $arguments = [Environment]::GetCommandLineArgs()
        $script = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($arguments[$arguments.Length - 1]))
        $script.Split("`n")[0]
        """;

    private static ProcessStartInfo CreateInstallationStart(string? definition)
    {
        Mock<IPowerShellExecutionService> execution = new();
        execution.Setup(x => x.GetPowerShellPath()).Returns(PowerShellHost.WindowsPowerShellPath);
        ApplicationManagementServiceImpl service = new(
            new RepositoryPathService(),
            execution.Object,
            Mock.Of<IApplicationCacheService>(),
            Mock.Of<IApplicationDetectionService>(),
            Mock.Of<IApplicationLauncher>());

        return service.CreateInstallationStartInfo(
            new ApplicationModel { AppId = "GoogleChrome", Name = "Google Chrome", FrozenDefinitionJson = definition },
            forceUpdate: true);
    }

    private static void AssertWindowsPowerShell(ProcessStartInfo startInfo)
    {
        Assert.Equal(
            Path.Join(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
            startInfo.FileName,
            ignoreCase: true);
        Assert.StartsWith(PowerShellHost.ModulePathStatement + "\n", Decode(startInfo), StringComparison.Ordinal);
    }

    private static string Decode(ProcessStartInfo startInfo) =>
        Encoding.Unicode.GetString(Convert.FromBase64String(startInfo.Arguments.Split(' ')[^1]));

    private static string CreateFile(string root, params string[] parts)
    {
        string path = Path.Join(root, Path.Join(parts));
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, string.Empty);
        return path;
    }

    private sealed class RecordingRunner : IDetectionProcessRunner
    {
        public List<ProcessStartInfo> Starts { get; } = [];

        public Task<DetectionProcessResult> RunAsync(ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken)
        {
            Starts.Add(startInfo);
            return Task.FromResult(new DetectionProcessResult(0, string.Empty, string.Empty));
        }
    }
}
