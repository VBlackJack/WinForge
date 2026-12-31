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
using WinForge.GUI.Services.LockedFiles;
using WinForge.GUI.Tests.TestInfrastructure;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// An update stopped by programs in use names them, and looks nowhere it must not.
/// </summary>
public sealed class BlockingProgramTests : IDisposable
{
    private const int InUse = PackageManagerExitCodes.Winget.PackageInUse;
    private const int OwnProcess = 42;

    // Built from LocalApplicationData: TEMP may hold a short name, which is refused.
    private readonly string _root = Path.Join(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Temp",
        "winforge-locked-" + Guid.NewGuid().ToString("N"));

    public BlockingProgramTests() => Directory.CreateDirectory(_root);

    public void Dispose()
    {
        // A file just released may still be held for a moment, by an antivirus scan for one.
        Stopwatch waited = Stopwatch.StartNew();
        while (true)
        {
            try
            {
                Directory.Delete(_root, recursive: true);
                return;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException &&
                waited.Elapsed < TimeSpan.FromSeconds(30))
            {
                Thread.Sleep(100);
            }
        }
    }

    [Theory]
    [InlineData(@"\\server\share\app")]
    [InlineData("//server/share/app")]
    [InlineData(@"\\?\C:\Apps\Example")]
    [InlineData(@"\\.\C:\Apps\Example")]
    [InlineData(@"\??\C:\Apps\Example")]
    [InlineData(@"Apps\Example")]
    [InlineData(@"C:Apps\Example")]
    [InlineData(@"C:\Apps\..\Windows")]
    [InlineData(@"C:\PROGRA~1\Example")]
    public void Folder_ThatIsNotAPlainLocalPath_IsRefusedBeforeAnyAccess(string folder)
    {
        InstallFolderResolver resolver = Untouchable();

        Assert.False(resolver.IsAcceptable(folder));
    }

    [Fact]
    public void Folder_ThatIsBroad_IsRefused()
    {
        string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string[] broad =
        [
            Path.GetPathRoot(windows)!,
            windows,
            Environment.SystemDirectory,
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            profile,
            Path.GetDirectoryName(profile)!,
            localAppData,
            Path.Join(localAppData, "Programs"),
        ];
        InstallFolderResolver resolver = Untouchable();

        Assert.All(broad, folder => Assert.False(resolver.IsAcceptable(folder), folder));
    }

    [Theory]
    [InlineData(DriveType.Network)]
    [InlineData(DriveType.Removable)]
    public void Folder_OffAFixedDrive_IsRefusedWithoutBeingRead(DriveType type)
    {
        InstallFolderResolver resolver = new InstallFolderResolver(Mock.Of<ILoggingService>())
        {
            ReadDriveType = _ => type,
            ReadAttributes = path => throw new Xunit.Sdk.XunitException("Read: " + path),
        };

        Assert.False(resolver.IsAcceptable(@"Q:\Apps\Example"));
    }

    [Theory]
    [InlineData(@"C:\Apps\Example")]
    [InlineData(@"C:\Apps")]
    public void Folder_BehindAReparsePoint_IsRefusedAndNothingBelowIsRead(string link)
    {
        List<string> read = new List<string>();
        InstallFolderResolver resolver = new InstallFolderResolver(Mock.Of<ILoggingService>())
        {
            ReadDriveType = _ => DriveType.Fixed,
            ReadAttributes = path =>
            {
                read.Add(path);
                return path.Equals(link, StringComparison.OrdinalIgnoreCase)
                    ? FileAttributes.Directory | FileAttributes.ReparsePoint
                    : FileAttributes.Directory;
            },
        };

        Assert.False(resolver.IsAcceptable(@"C:\Apps\Example"));
        Assert.Equal(link, read[^1]);
    }

    [Fact]
    public void Folder_OfAProgram_IsAccepted()
    {
        Assert.True(new InstallFolderResolver(Mock.Of<ILoggingService>()).IsAcceptable(_root));
    }

    [Fact]
    public void Resolve_TakesTheFolderOfTheDetectionFileThatExists()
    {
        string folder = Directory.CreateDirectory(Path.Join(_root, "Example")).FullName;
        File.WriteAllText(Path.Join(folder, "example.exe"), string.Empty);
        InstallFolderResolver resolver = NoUninstallEntry();

        string? found = resolver.Resolve("Example", Entry(new
        {
            Method = "File",
            Path = Path.Join(_root, "absent", "example.exe"),
            AlternatePaths = new[] { Path.Join(_root, "Exam*", "example.exe") },
        }));

        Assert.Equal(folder, found);
    }

    [Fact]
    public void Resolve_WithAUncDetectionPath_TouchesNothing()
    {
        InstallFolderResolver resolver = Untouchable();

        Assert.Null(resolver.Resolve("Example", Entry(new { Method = "File", Path = @"\\server\share\example.exe" })));
    }

    [Fact]
    public void Resolve_WithoutADetectionFile_TakesTheMachineInstallLocation()
    {
        string location = Directory.CreateDirectory(Path.Join(_root, "Mozilla Firefox")).FullName;
        InstallFolderResolver resolver = new InstallFolderResolver(Mock.Of<ILoggingService>())
        {
            MachineEntries = () =>
            [
                new InstalledPackageInfo { Id = "other", Name = "Other", InstallLocation = _root },
                new InstalledPackageInfo
                {
                    Id = "Mozilla Firefox 1.0",
                    Name = "Mozilla Firefox (x64 en-US)",
                    InstallLocation = $"\"{location}\"",
                },
            ],
        };

        string? found = resolver.Resolve("Mozilla Firefox", Entry(new
        {
            Method = "Registry",
            Path = @"HKLM:\SOFTWARE\Mozilla\Mozilla Firefox",
        }));

        Assert.Equal(location, found);
    }

    [Fact]
    public void Name_LosesControlDirectionAndLineBreakCharactersAndIsShortened()
    {
        Assert.Equal("Evil name here", LockingProcessNames.Clean(" Evil\r\n\tname\u202E\u2028here\u0007 "));
        string shortened = LockingProcessNames.Clean(new string('a', 500));
        Assert.Equal(LockingProcessNames.MaxNameLength, shortened.Length);
        Assert.EndsWith("...", shortened);
    }

    [Fact]
    public void Wording_NamesThreeWithoutDuplicatesThenCountsTheOthers()
    {
        string? reason = LockingProcessNames.Describe(
            [Program(1, "Echo"), Program(2, "alpha"), Program(3, "Alpha"), Program(4, "Bravo"), Program(5, "Charlie"), Program(6, "Delta")],
            OwnProcess);

        Assert.Equal(
            Format(Loc.UpdateFailure_InUseByMany, Format(Loc.LockingProcess_AndOthers, "alpha, Bravo, Charlie", 2)),
            reason);
    }

    [Fact]
    public void Wording_OfOneService_SaysSoAndLeavesWinForgeOut()
    {
        string? reason = LockingProcessNames.Describe(
            [new LockingProcess(1, string.Empty, "agent.exe", IsService: true), Program(OwnProcess, "WinForge")],
            OwnProcess);

        Assert.Equal(Format(Loc.UpdateFailure_InUseByOne, Format(Loc.LockingProcess_Service, "agent.exe")), reason);
    }

    [Fact]
    public void Wording_WhenOnlyWinForgeHoldsTheFiles_SaysSo()
    {
        Assert.Equal(
            Loc.UpdateFailure_InUseByWinForge,
            LockingProcessNames.Describe([Program(OwnProcess, "WinForge")], OwnProcess));
        Assert.Null(LockingProcessNames.Describe([], OwnProcess));
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.PackageInUse)]
    [InlineData(PackageManagerExitCodes.Winget.FileInUse)]
    [InlineData(PackageManagerExitCodes.Winget.PackageInUseByApplication)]
    public async Task Update_StoppedByProgramsInUse_NamesThemAfterTheLastSource(int exitCode)
    {
        // Chocolatey does not manage it: the winget reason is the one reported.
        ScriptedUpdateService service = ScriptedUpdateService.Create(ScriptedUpdateService.BothSources);
        service.Results.Enqueue(new VendorCommandResult(false, exitCode, string.Empty));
        service.Results.Enqueue(new VendorCommandResult(false, 1, string.Empty));
        service.Results.Enqueue(new VendorCommandResult(true, 0, "2.4.3"));
        service.Results.Enqueue(new VendorCommandResult(true, 0, "0 packages installed."));
        List<int> commandsAtSearch = new List<int>();
        service.BlockingPrograms = Search(
            (_, _) => { commandsAtSearch.Add(service.Commands.Count); return _root; },
            _ => [Program(1, "Firefox")]);
        File.WriteAllText(Path.Join(_root, "example.dll"), string.Empty);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal([4], commandsAtSearch);
        Assert.Equal(exitCode, result.ExitCode);
        Assert.Equal(Failure(Format(Loc.UpdateFailure_InUseByOne, "Firefox")), result.Message);
    }

    [Theory]
    [InlineData(PackageManagerExitCodes.Winget.InstallerHashMismatch)]
    [InlineData(PackageManagerExitCodes.Winget.NoNetwork)]
    public async Task Update_FailedForAnotherReason_SearchesNothing(int exitCode)
    {
        ScriptedUpdateService service = WingetOnly(exitCode);
        int searches = 0;
        service.BlockingPrograms = Search((_, _) => { searches++; return null; }, _ => []);

        await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal(0, searches);
    }

    [Fact]
    public async Task Update_WhenNothingIsFound_KeepsTheGenericReason()
    {
        ScriptedUpdateService service = WingetOnly(InUse);
        service.BlockingPrograms = Search((_, _) => null, _ => []);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal(Failure(Loc.UpdateFailure_InUse), result.Message);
    }

    [Fact]
    public async Task Update_WhenTheSearchFails_KeepsTheResult()
    {
        ScriptedUpdateService service = WingetOnly(InUse);
        service.BlockingPrograms = Search((_, _) => throw new InvalidOperationException("boom"), _ => []);

        InstallResult result = await service.UpdateApplicationAsync(ScriptedUpdateService.App());

        Assert.Equal(Failure(Loc.UpdateFailure_InUse), result.Message);
        Assert.Equal(InUse, result.ExitCode);
        Assert.Contains("boom", result.Logs, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Search_WithOneQueryThatFails_KeepsTheNamesFoundAndLogsIt()
    {
        File.WriteAllText(Path.Join(_root, "first.exe"), string.Empty);
        // Enough files for a second group, which cannot be asked
        for (int index = 0; index < 70; index++)
        {
            File.WriteAllText(Path.Join(_root, $"library{index}.dll"), string.Empty);
        }

        Mock<ILoggingService> logger = new Mock<ILoggingService>();
        BlockingProgramSearch search = new BlockingProgramSearch(logger.Object)
        {
            Budget = TimeSpan.FromSeconds(30),
            ResolveFolder = (_, _) => _root,
            Query = files => files.Any(file => file.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                ? [Program(1, "Firefox")]
                : throw new InvalidOperationException("boom"),
        };

        string? reason = await search.DescribeAsync("Example", default, new StringBuilder());

        Assert.Equal(Format(Loc.UpdateFailure_InUseByOne, "Firefox"), reason);
        logger.Verify(
            x => x.LogWarning(It.Is<string>(message => message.Contains("boom")), It.IsAny<string>()),
            Times.Once);
    }

    [Fact]
    public async Task Search_ThatTakesTooLong_IsNotWaitedFor()
    {
        using ManualResetEventSlim release = new ManualResetEventSlim();
        BlockingProgramSearch search = new BlockingProgramSearch(Mock.Of<ILoggingService>())
        {
            Budget = TimeSpan.FromMilliseconds(100),
            ResolveFolder = (_, _) => { release.Wait(TimeSpan.FromSeconds(30)); return null; },
        };
        Stopwatch elapsed = Stopwatch.StartNew();
        StringBuilder log = new StringBuilder();

        string? reason = await search.DescribeAsync("Example", default, log);

        release.Set();
        Assert.Null(reason);
        Assert.True(elapsed.Elapsed < TimeSpan.FromSeconds(10), elapsed.Elapsed.ToString());
        Assert.Contains("time limit", log.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Search_NamesTheChildProcessThatHoldsAFile()
    {
        string held = Path.Join(_root, "held.dll");
        File.WriteAllText(held, "held");
        ProcessStartInfo start = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
        };
        start.ArgumentList.Add("-NoProfile");
        start.ArgumentList.Add("-NonInteractive");
        start.ArgumentList.Add("-Command");
        start.ArgumentList.Add($"$f = [IO.File]::Open('{held}', 'Open', 'Read', 'None'); 'ready'; Start-Sleep -Seconds 60");
        using Process child = Process.Start(start)!;
        try
        {
            Assert.Equal("ready", await child.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(60)));
            IReadOnlyList<LockingProcess> holders = [];
            BlockingProgramSearch search = new BlockingProgramSearch(Mock.Of<ILoggingService>())
            {
                // A loaded machine must not fail the test; the limit itself is tested apart.
                Budget = TimeSpan.FromSeconds(30),
                Query = files => holders = RestartManager.FindProcessesUsing(files),
            };

            string? reason = await search.DescribeAsync(
                "Example", Entry(new { Method = "File", Path = held }), new StringBuilder());

            Assert.Contains(holders, holder => holder.ProcessId == child.Id);
            Assert.StartsWith(
                LockingProcessNames.Describe(holders, OwnProcess)!, reason, StringComparison.Ordinal);
            Assert.False(child.HasExited);
        }
        finally
        {
            child.Kill();
            await child.WaitForExitAsync();
        }
    }

    private static InstallFolderResolver Untouchable()
        => new InstallFolderResolver(Mock.Of<ILoggingService>())
        {
            ReadDriveType = root => throw new Xunit.Sdk.XunitException("Drive read: " + root),
            ReadAttributes = path => throw new Xunit.Sdk.XunitException("Read: " + path),
            MachineEntries = () => [],
        };

    private static InstallFolderResolver NoUninstallEntry()
        => new InstallFolderResolver(Mock.Of<ILoggingService>()) { MachineEntries = () => [] };

    private static BlockingProgramSearch Search(
        Func<string, JsonElement, string?> folder,
        Func<IReadOnlyList<string>, IReadOnlyList<LockingProcess>> query)
        => new BlockingProgramSearch(Mock.Of<ILoggingService>())
        {
            Budget = TimeSpan.FromSeconds(30),
            ResolveFolder = folder,
            Query = query,
        };

    private static ScriptedUpdateService WingetOnly(int exitCode)
        => ScriptedUpdateService.Create("""{ "Sources": { "Winget": "Example.Package" } }""", exitCode);

    private static JsonElement Entry(object detection)
        => JsonSerializer.SerializeToElement(new { Detection = detection });

    private static LockingProcess Program(int id, string name)
        => new LockingProcess(id, name, name + ".exe", IsService: false);

    private static string Format(string format, params object[] args)
        => string.Format(CultureInfo.CurrentCulture, format, args);

    private static string Failure(string reason) => Format(Loc.UpdateResult_Failed, "Winget", reason);
}
