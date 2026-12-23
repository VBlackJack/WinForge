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

using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// The probe must evaluate every kind of rule the catalogue carries.
/// </summary>
public class DetectionProbeRuleTests
{
    [Fact]
    public async Task ProbeAsync_PathWithParentheses_IsEvaluated()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string file = CreateFile(workspace, "Program Files (x86)", "App", "app.exe");

        DetectionProbeResult result = await ProbeFileAsync(file);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
    }

    [Fact]
    public async Task ProbeAsync_WildcardSegments_VisitsMatchesInDescendingOrder()
    {
        using TestWorkspace workspace = new TestWorkspace();
        // Real binaries with different versions, so that the result names the file chosen.
        string older = typeof(DetectionProbe).Assembly.Location;
        string newer = typeof(object).Assembly.Location;
        string expected = FileVersionInfo.GetVersionInfo(newer).FileVersion!;
        Assert.NotEqual(FileVersionInfo.GetVersionInfo(older).FileVersion, expected);
        CopyFile(older, Path.Join(workspace.RootPath, "apps", "app-1.0", "tool.dll"));
        CopyFile(newer, Path.Join(workspace.RootPath, "apps", "app-2.0", "tool.dll"));
        Directory.CreateDirectory(Path.Join(workspace.RootPath, "apps", "app-3.0"));

        DetectionProbe probe = new DetectionProbe();
        DetectionConfiguration configuration = new DetectionConfiguration
        {
            Method = DetectionMethodStrings.File,
            Path = Path.Join(workspace.RootPath, "apps", "APP-*", "t?ol.dll")
        };

        DetectionProbeResult result = await probe.ProbeAsync(configuration, PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal(expected, result.Version);
    }

    [Fact]
    public async Task ProbeAsync_WildcardWithoutMatch_ReturnsNotFound()
    {
        using TestWorkspace workspace = new TestWorkspace();
        CreateFile(workspace, "apps", "app-1.0", "tool.exe");

        DetectionProbeResult result = await ProbeFileAsync(
            Path.Join(workspace.RootPath, "apps", "app-*", "other.exe"));

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
    }

    [Fact]
    public async Task ProbeAsync_WildcardNeverFollowsJunctions()
    {
        using TestWorkspace workspace = new TestWorkspace();
        CreateFile(workspace, "elsewhere", "tool.exe");
        string apps = Path.Join(workspace.RootPath, "apps");
        Directory.CreateDirectory(apps);
        string junction = Path.Join(apps, "app-link");
        using Process link = Process.Start(new ProcessStartInfo(
            "cmd.exe",
            $"/c mklink /J \"{junction}\" \"{Path.Join(workspace.RootPath, "elsewhere")}\"")
        {
            CreateNoWindow = true,
            UseShellExecute = false
        })!;
        await link.WaitForExitAsync();
        Assert.True(File.Exists(Path.Join(junction, "tool.exe")));

        try
        {
            DetectionProbeResult result = await ProbeFileAsync(Path.Join(apps, "app-*", "tool.exe"));

            Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
        }
        finally
        {
            Directory.Delete(junction);
        }
    }

    [Fact]
    public async Task ProbeAsync_FileAlternatePath_IsTriedAfterPath()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string file = CreateFile(workspace, "second", "app.exe");
        DetectionProbe probe = new DetectionProbe();
        DetectionConfiguration configuration = new DetectionConfiguration
        {
            Method = DetectionMethodStrings.File,
            Path = Path.Join(workspace.RootPath, "first", "app.exe"),
            AlternatePaths = [file]
        };

        DetectionProbeResult result = await probe.ProbeAsync(configuration, PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
    }

    [Fact]
    public async Task ProbeAsync_RegistryAlternatePath_ReadsVersionFromTheMatch()
    {
        RepositoryPathService pathService = new RepositoryPathService();
        DetectionProbe probe = new DetectionProbe(null, pathService);
        string subKey = $@"Software\WinForge\Tests\DetectionProbe\{Guid.NewGuid():N}";
        using RegistryKey key = Registry.CurrentUser.CreateSubKey(subKey);
        key.SetValue("Version", "4.5.6", RegistryValueKind.String);

        try
        {
            DetectionConfiguration configuration = new DetectionConfiguration
            {
                Method = DetectionMethodStrings.Registry,
                Path = $@"HKCU:\{subKey}\Missing",
                AlternatePaths = [$@"HKCU:\{subKey}"],
                VersionKey = "Version"
            };

            DetectionProbeResult result = await probe.ProbeAsync(configuration, PathValidationPolicy.Strict);

            Assert.Equal(DetectionOutcome.Found, result.Outcome);
            Assert.Equal("4.5.6", result.Version);
        }
        finally
        {
            Registry.CurrentUser.DeleteSubKeyTree(subKey, throwOnMissingSubKey: false);
        }
    }

    [Fact]
    public void ProbeCandidates_AfterTheFirstMatch_ProbesNothingMore()
    {
        List<string> probed = [];
        Func<string, DetectionProbeResult> probe = candidate =>
        {
            probed.Add(candidate);
            return candidate == "absent"
                ? DetectionProbeResult.NotFound()
                : DetectionProbeResult.Found(DetectionSource.File, null);
        };
        System.Reflection.MethodInfo method = typeof(DetectionProbe).GetMethod(
            "ProbeCandidates",
            System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static)!;

        object? result = method.Invoke(null, [new[] { "absent", "present", "later" }, probe]);

        Assert.Equal(DetectionOutcome.Found, ((DetectionProbeResult)result!).Outcome);
        Assert.Equal(["absent", "present"], probed);
    }

    [Fact]
    public void DetectionConfiguration_ReadsAlternatePathsAndPackageName()
    {
        DetectionConfiguration configuration = JsonSerializer.Deserialize<DetectionConfiguration>(
            """{ "Method": "StoreApp", "PackageName": "Vendor.App", "AlternatePaths": ["a", "b"] }""")!;

        Assert.Equal("Vendor.App", configuration.PackageName);
        Assert.Equal(["a", "b"], configuration.AlternatePaths!);
    }

    [Theory]
    [InlineData("Microsoft.WindowsTerminal", "1.0")]
    [InlineData("microsoft.windowsterminal", "1.0")]
    [InlineData("Microsoft.WindowsTerminalPreview", "2.0")]
    [InlineData("Microsoft.Windows*", "1.0")]
    public async Task ProbeAsync_StoreApp_MatchesTheWholeNameOrAWildcardPrefix(string packageName, string version)
    {
        DetectionProbe probe = new DetectionProbe(null, null, new FakeAppxProvider(
            new AppxPackageEntry("Microsoft.WindowsTerminalPreview", "2.0"),
            new AppxPackageEntry("Microsoft.WindowsTerminal", "1.0")));

        DetectionProbeResult result = await probe.ProbeAsync(StoreApp(packageName), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal(DetectionSource.AppX, result.Source);
        Assert.Equal(version, result.Version);
    }

    [Theory]
    [InlineData("Microsoft.WindowsTerminal", "Microsoft.WindowsTerminalPreview")]
    [InlineData("OpenAI.Codex", "OpenAI.CodexPrimaryRuntime.v26-1")]
    [InlineData("*", "Vendor.App")]
    public async Task ProbeAsync_StoreApp_DoesNotTakeASiblingForThePackage(string packageName, string installed)
    {
        DetectionProbe probe = new DetectionProbe(null, null, new FakeAppxProvider(
            new AppxPackageEntry(installed, "2.0")));

        DetectionProbeResult result = await probe.ProbeAsync(StoreApp(packageName), PathValidationPolicy.Strict);

        Assert.NotEqual(DetectionOutcome.Found, result.Outcome);
    }

    [Fact]
    public async Task AppxPackageProvider_FailedListing_IsNotRetriedUntilInvalidatedAndNeverMeansAbsent()
    {
        StaticProcessRunner runner = new StaticProcessRunner(
            new DetectionProcessResult(-1, string.Empty, string.Empty, TimedOut: true));
        AppxPackageProvider provider = new AppxPackageProvider(runner);
        DetectionProbe probe = new DetectionProbe(null, null, provider);

        DetectionProbeResult first = await probe.ProbeAsync(StoreApp("Vendor.App"), PathValidationPolicy.Strict);
        DetectionProbeResult second = await probe.ProbeAsync(StoreApp("Vendor.Other"), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.Error, first.Outcome);
        Assert.Equal(DetectionOutcome.Error, second.Outcome);
        Assert.Equal(1, runner.RunCount);

        provider.Invalidate();
        await probe.ProbeAsync(StoreApp("Vendor.App"), PathValidationPolicy.Strict);
        Assert.Equal(2, runner.RunCount);
    }

    [Theory]
    [InlineData("""[{"Name":"A","Version":"1"},{"Name":"B","Version":"2"}]""", 2)]
    [InlineData("""{"Name":"A","Version":"1"}""", 1)]
    [InlineData("", 0)]
    public async Task AppxPackageProvider_ReadsAndCachesTheListing(string output, int count)
    {
        AppxPackageProvider provider = new AppxPackageProvider(
            new StaticProcessRunner(new DetectionProcessResult(0, output, string.Empty)));

        IReadOnlyList<AppxPackageEntry> first = await provider.GetPackagesAsync();

        Assert.Equal(count, first.Count);
        Assert.Same(first, await provider.GetPackagesAsync());
    }

    [Fact]
    public async Task AppxPackageProvider_FailedListing_Throws()
    {
        AppxPackageProvider provider = new AppxPackageProvider(
            new StaticProcessRunner(new DetectionProcessResult(1, string.Empty, "boom")));

        await Assert.ThrowsAsync<InvalidOperationException>(() => provider.GetPackagesAsync());
    }

    [Fact]
    public async Task DetectionEditorStoreAppTest_ProbesTheTypedPackageName()
    {
        DetectionConfiguration configuration = WinForge.GUI.UserControls.DetectionEditor.BuildConfiguration(
            DetectionMethod.StoreApp,
            "Vendor.App",
            string.Empty);
        DetectionProbe probe = new DetectionProbe(null, null, new FakeAppxProvider(
            new AppxPackageEntry("Vendor.App", "1.0")));

        DetectionProbeResult result = await probe.ProbeAsync(configuration, PathValidationPolicy.AdHoc);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
    }

    [Fact]
    public async Task ProbeAsync_StoreAppAbsent_ReturnsNotFound()
    {
        DetectionProbe probe = new DetectionProbe(null, null, new FakeAppxProvider(
            new AppxPackageEntry("Vendor.Other", "1.0")));

        DetectionProbeResult result = await probe.ProbeAsync(StoreApp("Vendor.App"), PathValidationPolicy.Strict);

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
    }

    [Theory]
    [InlineData(1, null, DetectionOutcome.NotFound)]
    [InlineData(0, null, DetectionOutcome.Found)]
    [InlineData(1, "expected", DetectionOutcome.Found)]
    [InlineData(0, "absent", DetectionOutcome.NotFound)]
    public async Task ProbeAsync_Command_ExitCodeMattersOnlyWithoutPattern(
        int exitCode,
        string? pattern,
        DetectionOutcome expected)
    {
        DetectionProbe probe = new DetectionProbe(
            null,
            new RepositoryPathService(),
            null,
            new StaticProcessRunner(new DetectionProcessResult(exitCode, "expected output", string.Empty)));
        DetectionConfiguration configuration = new DetectionConfiguration
        {
            Method = DetectionMethodStrings.Command,
            Command = "dotnet --version",
            Arguments = pattern
        };

        DetectionProbeResult result = await probe.ProbeAsync(configuration, PathValidationPolicy.Strict);

        Assert.Equal(expected, result.Outcome);
    }

    [Fact]
    public async Task DetectionProcessRunner_OnTimeout_KillsTheWholeProcessTree()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string pidFile = Path.Join(workspace.RootPath, "child.pid");
        string script = $"$PID | Set-Content -LiteralPath '{pidFile}'; Start-Sleep -Seconds 60";
        string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
        ProcessStartInfo startInfo = new ProcessStartInfo(
            "cmd.exe",
            $"/c powershell.exe -NoProfile -EncodedCommand {encoded}")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };

        DetectionProcessResult result = await new DetectionProcessRunner().RunAsync(
            startInfo,
            15000,
            CancellationToken.None);

        Assert.True(result.TimedOut);
        int childId = int.Parse(File.ReadAllText(pidFile).Trim(), System.Globalization.CultureInfo.InvariantCulture);
        Assert.True(HasExited(childId), "The grandchild process survived the timeout.");
    }

    [Fact]
    public async Task ProbeAsync_AppExecutionAlias_IsPresentWithoutVersion()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string alias = CreateFile(workspace, "WindowsApps", "alias.exe");
        File.WriteAllBytes(alias, []);
        AppExecutionAlias.Apply(alias);
        Assert.True(new FileInfo(alias).Attributes.HasFlag(FileAttributes.ReparsePoint));

        DetectionProbeResult result = await ProbeFileAsync(alias);

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Null(result.Version);
    }

    [Fact]
    public async Task DetectAllAsync_EvaluatesStoreAppRules()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string databaseDirectory = Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(databaseDirectory);
        File.WriteAllText(Path.Join(databaseDirectory, WinForgePathNames.ApplicationsDatabaseFileName), """
            { "Applications": { "Store": { "Name": "Store", "Detection": { "Method": "StoreApp", "PackageName": "Vendor.Store" } } } }
            """);
        DetectionProbe probe = new DetectionProbe(null, null, new FakeAppxProvider(
            new AppxPackageEntry("Vendor.Store", "3.1")));
        JsonApplicationDetectionService service = new JsonApplicationDetectionService(
            new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]),
            null,
            probe);

        Dictionary<string, InstalledPackageInfo> detected = await service.DetectAllAsync();

        Assert.Equal("3.1", detected["Store"].InstalledVersion);
    }

    /// <summary>
    /// Parity with the catalogue: a rule the GUI cannot evaluate shows as "absent" forever.
    /// Commands are not run and AppX packages are faked.
    /// </summary>
    [Fact]
    public async Task ProbeAsync_EveryCatalogueRule_CanBeEvaluated()
    {
        RepositoryPathService pathService = new RepositoryPathService();
        DetectionProbe probe = new DetectionProbe(
            null,
            pathService,
            new FakeAppxProvider(),
            new StaticProcessRunner(new DetectionProcessResult(0, string.Empty, string.Empty)));
        ApplicationsDatabase database = JsonSerializer.Deserialize<ApplicationsDatabase>(
            File.ReadAllText(pathService.GetPath(
                WinForgePathNames.AppsDirectoryName,
                WinForgePathNames.DatabaseDirectoryName,
                WinForgePathNames.ApplicationsDatabaseFileName)))!;
        List<string> failures = [];

        foreach (KeyValuePair<string, ApplicationJsonEntry> entry in database.Applications!)
        {
            DetectionConfiguration? rule = entry.Value.Detection;
            if (rule == null)
            {
                continue;
            }

            // Each path is checked alone, so a bad alternate cannot hide behind a good one.
            List<string?> paths = [rule.Path, .. rule.AlternatePaths ?? []];
            for (int index = 0; index < paths.Count; index++)
            {
                DetectionConfiguration single = new DetectionConfiguration
                {
                    Method = rule.Method,
                    Path = paths[index],
                    VersionKey = rule.VersionKey,
                    RegistryValue = rule.RegistryValue,
                    ExpectedValue = rule.ExpectedValue,
                    Command = rule.Command,
                    Arguments = rule.Arguments,
                    VersionRegex = rule.VersionRegex,
                    FeatureName = rule.FeatureName,
                    PackageName = rule.PackageName
                };

                DetectionProbeResult result = await probe.ProbeAsync(single, PathValidationPolicy.Strict);
                bool refused = result.Detail?.Contains("not allowed", StringComparison.Ordinal) == true;
                if (refused || result.Outcome is DetectionOutcome.Unsupported
                    or DetectionOutcome.InvalidInput or DetectionOutcome.Error)
                {
                    failures.Add($"{entry.Key} (path {index}): {result.Outcome} - {result.Detail}");
                }
            }
        }

        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
    }

    private static DetectionConfiguration StoreApp(string packageName)
    {
        return new DetectionConfiguration
        {
            Method = DetectionMethodStrings.StoreApp,
            PackageName = packageName
        };
    }

    [Fact]
    public async Task ProbeAsync_CommaFileVersion_IsReportedWithDots()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string source = typeof(DetectionProbe).Assembly.Location;
        string dotted = FileVersionInfo.GetVersionInfo(source).FileVersion!;
        string copy = Path.Join(workspace.RootPath, "apps", "tool.dll");
        CopyFile(source, copy);
        WriteCommaFileVersion(copy);
        Assert.Equal(dotted.Replace('.', ','), FileVersionInfo.GetVersionInfo(copy).FileVersion);

        DetectionProbeResult result = await ProbeFileAsync(copy);

        Assert.Equal(dotted, result.Version);
    }

    // Rewrites the dots of the FileVersion text of the version resource as commas, in place.
    private static void WriteCommaFileVersion(string path)
    {
        byte[] content = File.ReadAllBytes(path);
        byte[] key = System.Text.Encoding.Unicode.GetBytes("FileVersion\0");
        int at = content.AsSpan().IndexOf(key);
        Assert.True(at >= 0, "No FileVersion entry in the version resource");
        at += key.Length;
        while (content[at] == 0)
        {
            at += 2;
        }

        for (; content[at] != 0; at += 2)
        {
            if (content[at] == '.')
            {
                content[at] = (byte)',';
            }
        }

        File.WriteAllBytes(path, content);
    }

    private static Task<DetectionProbeResult> ProbeFileAsync(string path)
    {
        DetectionConfiguration configuration = new DetectionConfiguration
        {
            Method = DetectionMethodStrings.File,
            Path = path
        };

        return new DetectionProbe().ProbeAsync(configuration, PathValidationPolicy.Strict);
    }

    private static string CreateFile(TestWorkspace workspace, params string[] segments)
    {
        string path = Path.Join([workspace.RootPath, .. segments]);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, "probe");
        return path;
    }

    private static void CopyFile(string source, string destination)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        File.Copy(source, destination);
    }

    private static bool HasExited(int processId)
    {
        try
        {
            using Process process = Process.GetProcessById(processId);
            return process.WaitForExit(5000);
        }
        catch (ArgumentException)
        {
            return true;
        }
    }

    private sealed class FakeAppxProvider : IAppxPackageProvider
    {
        private readonly IReadOnlyList<AppxPackageEntry> _packages;

        public FakeAppxProvider(params AppxPackageEntry[] packages)
        {
            _packages = packages;
        }

        public Task<IReadOnlyList<AppxPackageEntry>> GetPackagesAsync(CancellationToken cancellationToken = default)
        {
            return Task.FromResult(_packages);
        }

        public void Invalidate()
        {
        }
    }

    private sealed class StaticProcessRunner : IDetectionProcessRunner
    {
        private readonly DetectionProcessResult _result;

        public StaticProcessRunner(DetectionProcessResult result)
        {
            _result = result;
        }

        public int RunCount { get; private set; }

        public Task<DetectionProcessResult> RunAsync(
            System.Diagnostics.ProcessStartInfo startInfo,
            int timeoutMs,
            CancellationToken cancellationToken)
        {
            RunCount++;
            return Task.FromResult(_result);
        }
    }

    /// <summary>
    /// Turns an empty file into an app execution alias, as found under WindowsApps.
    /// </summary>
    private static class AppExecutionAlias
    {
        private const uint ReparseTag = 0x8000001B;
        private const uint SetReparsePointControlCode = 0x000900A4;
        private const uint GenericWrite = 0x40000000;
        private const uint OpenExisting = 3;
        private const uint OpenReparsePointFlags = 0x02200000;
        private const int AliasVersion = 3;
        private const int HeaderLength = 8;

        public static void Apply(string path)
        {
            byte[] strings = Encoding.Unicode.GetBytes(
                "Vendor.App_abc\0Vendor.App_abc!App\0C:\\missing\\app.exe\0" + "0\0");
            byte[] buffer = new byte[HeaderLength + sizeof(int) + strings.Length];
            BitConverter.GetBytes(ReparseTag).CopyTo(buffer, 0);
            BitConverter.GetBytes((ushort)(sizeof(int) + strings.Length)).CopyTo(buffer, sizeof(uint));
            BitConverter.GetBytes(AliasVersion).CopyTo(buffer, HeaderLength);
            strings.CopyTo(buffer, HeaderLength + sizeof(int));

            using SafeFileHandle handle = CreateFileW(
                path, GenericWrite, 0, IntPtr.Zero, OpenExisting, OpenReparsePointFlags, IntPtr.Zero);
            if (handle.IsInvalid || !DeviceIoControl(
                handle, SetReparsePointControlCode, buffer, buffer.Length, IntPtr.Zero, 0, out int _, IntPtr.Zero))
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(
            string fileName, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(
            SafeFileHandle device, uint code, byte[] input, int inputLength,
            IntPtr output, int outputLength, out int returned, IntPtr overlapped);
    }
}
