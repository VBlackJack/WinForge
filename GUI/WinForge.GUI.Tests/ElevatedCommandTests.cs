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
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// What an elevated process does with a command: only a program that no standard user can change
/// is run. Real folders with real access lists; only elevation and the trusted accounts are said
/// by the test. A stand-in that runs writes a witness file.
/// </summary>
[Collection("ChocolateyRoot")]
public sealed class ElevatedCommandTests : IDisposable
{
    private readonly TestWorkspace _workspace = new();
    private readonly string? _savedPath = Environment.GetEnvironmentVariable("PATH");
    private readonly string _root;
    private readonly string _witness;
    private readonly RecordingRunner _runner = new();
    private string _path = string.Empty;
    private string? _javaHome;

    public ElevatedCommandTests()
    {
        _root = Path.GetFullPath(_workspace.RootPath);
        _witness = Path.Join(_root, "witness.txt");
    }

    public void Dispose()
    {
        Environment.SetEnvironmentVariable("PATH", _savedPath);
        _workspace.Dispose();
    }

    [Fact]
    public async Task ATrustedProgram_IsRunByItsFullPath()
    {
        string program = Program("tools", "go.exe", trusted: true);
        _path = Folder("tools");

        DetectionProbeResult result = await ProbeAsync("go");

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal([program], _runner.Programs);
    }

    [Fact]
    public async Task AnUntrustedFolderBeforeATrustedOne_DoesNotHideIt()
    {
        Program("first", "go.exe", trusted: false);
        Program("first", "go.cmd", trusted: false);
        string program = Program("second", "go.exe", trusted: true);
        _path = string.Join(';', Folder("first"), Folder("second"));

        DetectionProbeResult result = await ProbeAsync("go");

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal([program], _runner.Programs);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ANo_IsAnAbsenceOnlyWhenNothingWasPassedOver(bool passedOver)
    {
        if (passedOver) Program("first", "go.exe", trusted: false);
        Program("second", "go.exe", trusted: true);
        _path = string.Join(';', Folder("first"), Folder("second"));

        DetectionProbeResult result = await ProbeAsync("go", expected: "not printed");

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
        Assert.Equal(passedOver, result.IsRefused);
    }

    [Fact]
    public async Task AnUntrustedProgram_IsNotRunAndItsFileAnswers()
    {
        (string program, FileVersionInfo info) = VersionedProgram("open", "go.exe");
        _path = Folder("open");

        DetectionProbeResult result = await ProbeAsync("go", versionRegex: @"go version (\d+)");

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal(info.ProductVersion!.Split(' ', '+', '-', ',')[0], result.Version);
        Assert.Empty(_runner.Programs);
        Assert.True(File.Exists(program));
    }

    [Fact]
    public async Task TheExpectedText_MustBeginTheProductText()
    {
        (_, FileVersionInfo info) = VersionedProgram("open", "go.exe");
        _path = Folder("open");
        string[] numbers = info.ProductVersion!.Split('.');

        DetectionProbeResult begins = await ProbeAsync(
            "go", expected: info.ProductName + " ", versionRegex: @"(\d+\.\d+\.\d+)");
        // Held by the text, but not at its start: ".NET 10.0.16" is no answer to "10.0.".
        DetectionProbeResult holds = await ProbeAsync("go", expected: $"{numbers[0]}.{numbers[1]}.");

        Assert.Equal(DetectionOutcome.Found, begins.Outcome);
        Assert.StartsWith($"{numbers[0]}.{numbers[1]}.", begins.Version, StringComparison.Ordinal);
        Assert.Equal(DetectionOutcome.NotFound, holds.Outcome);
        Assert.True(holds.IsRefused);
        Assert.DoesNotContain("not allowed", holds.Detail, StringComparison.Ordinal);
        Assert.Empty(_runner.Programs);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task AScript_IsNeverRunEvenInATrustedFolder(bool trusted)
    {
        (_, FileVersionInfo info) = VersionedProgram("editor", "code.exe", trusted);
        string script = Script(Path.Join("editor", "bin"), "code.cmd", trusted);
        _path = Path.GetDirectoryName(script)!;

        DetectionProbeResult result = await ProbeAsync("code", runner: null);

        Assert.False(File.Exists(_witness));
        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        // The program above the script says the version.
        Assert.StartsWith(result.Version!, info.ProductVersion, StringComparison.Ordinal);
    }

    [Fact]
    public async Task AFullPathInARule_IsJudgedAsItIs()
    {
        string script = Script("open", "code.cmd", trusted: false);

        DetectionProbeResult result = await ProbeAsync(script, runner: null);

        Assert.False(File.Exists(_witness));
        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Null(result.Version);
    }

    [Theory]
    [InlineData("\"{0}\"")]
    [InlineData(" {0}")]
    [InlineData("{0} ")]
    [InlineData(" \"{0}\" ")]
    public async Task SpacesAndOnePairOfQuotesAroundAnEntry_AreNotPartOfTheFolder(string entry)
    {
        string program = Program("tools", "go.exe", trusted: true);
        _path = string.Format(CultureInfo.InvariantCulture, entry, Folder("tools"));

        DetectionProbeResult result = await ProbeAsync("go");

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Equal([program], _runner.Programs);
    }

    [Theory]
    [InlineData("tools")]
    [InlineData("\"tools\"")]
    public async Task ARelativeEntry_IsNotRead(string entry)
    {
        Program("tools", "go.exe", trusted: true);
        _path = entry;
        string current = Environment.CurrentDirectory;
        try
        {
            // The entry leads to the program from here; this collection runs alone.
            Environment.CurrentDirectory = _root;

            DetectionProbeResult result = await ProbeAsync("go");

            Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
            Assert.False(result.IsRefused);
            Assert.Empty(_runner.Programs);
        }
        finally
        {
            Environment.CurrentDirectory = current;
        }
    }

    [Theory]
    [InlineData(".cmd")]
    [InlineData(".bat")]
    [InlineData(".ps1")]
    public void AScript_IsFoundByItsNameAndNotRun(string extension)
    {
        string script = Script("tools", "go" + extension, trusted: true);
        _path = Folder("tools");

        ElevatedCommand found = Resolve("go");

        Assert.Equal(ElevatedCommandState.Present, found.State);
        Assert.Contains(script, found.Refusal, StringComparison.Ordinal);
        Assert.Contains(Loc.Command_NotRun_Script, found.Refusal, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(".cmd", ".bat")]
    [InlineData(".bat", ".ps1")]
    public void ANameIsLookedForWithEachExtension_InThisOrder(string first, string second)
    {
        Script("tools", "go" + second, trusted: true);
        string script = Script("tools", "go" + first, trusted: true);
        _path = Folder("tools");

        ElevatedCommand found = Resolve("go");

        Assert.Contains(script, found.Refusal, StringComparison.Ordinal);
    }

    [Fact]
    public void TheProgram_IsSearchedBeforeTheScripts()
    {
        Script("tools", "go.cmd", trusted: true);
        string program = Program("tools", "go.exe", trusted: true);
        _path = Folder("tools");

        ElevatedCommand found = Resolve("go");

        Assert.Equal(program, found.Path);
        Assert.Null(found.Refusal);
    }

    [Theory]
    [InlineData(".bat")]
    [InlineData(".ps1")]
    public void ANameWithASearchedExtension_IsSearchedAsItIs(string extension)
    {
        Script("tools", "go" + extension, trusted: true);
        _path = Folder("tools");

        ElevatedCommand found = Resolve("go" + extension);

        Assert.Equal(ElevatedCommandState.Present, found.State);
    }

    [Theory]
    [InlineData("go")]
    [InlineData("go.cmd")]
    [InlineData("go.bat")]
    [InlineData("go.ps1")]
    public void AFullPathWithoutExtension_IsTriedAsItIsThenWithEach(string file)
    {
        string script = Script("open", file, trusted: true);

        ElevatedCommand found = Resolve(Path.Join(Folder("open"), "go"));

        Assert.Equal(ElevatedCommandState.Present, found.State);
        Assert.Contains(script, found.Refusal, StringComparison.Ordinal);
    }

    [Fact]
    public void AFullPathWithoutExtension_RunsTheTrustedProgramOfThatName()
    {
        string program = Program("tools", "go.exe", trusted: true);

        ElevatedCommand found = Resolve(Path.Join(Folder("tools"), "go"));

        Assert.Equal(ElevatedCommandState.Trusted, found.State);
        Assert.Equal(program, found.Path);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task AProgramThatCannotBeStarted_IsAnAbsenceOnlyWithoutElevation(bool elevated)
    {
        string program = Program("tools", "go.exe", trusted: true);
        _path = Folder("tools");
        _runner.StartError = "cannot start";

        // Without elevation the program is named by its path: the PATH of the test is not the process's.
        DetectionProbeResult result = await ProbeAsync(elevated ? "go" : program, elevated: elevated);

        Assert.Equal(elevated ? DetectionOutcome.Error : DetectionOutcome.NotFound, result.Outcome);
        Assert.False(result.IsRefused);
        Assert.Equal("cannot start", result.Detail);
    }

    [Theory]
    [InlineData(null, true)]
    [InlineData("Microsoft.DesktopAppInstaller_8wekyb3d8bbwe", false)]
    [InlineData("Vendor.Tool_1234567890abc", true)]
    public async Task AnAlias_IsUndecidedUnlessItIsThePlaceholderOfTheAppInstaller(string? package, bool undecided)
    {
        string alias = Program("apps", "go.exe", trusted: true);
        File.WriteAllBytes(alias, []);
        if (package is not null) Program(Path.Join("apps", package), "go.exe", trusted: true);
        _path = Folder("apps");

        DetectionProbeResult result = await ProbeAsync("go");

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
        Assert.Equal(undecided, result.IsRefused);
        Assert.Empty(_runner.Programs);
    }

    [Fact]
    public void ARelativeCommand_IsUndecided()
    {
        ElevatedCommand found = Resolve(@"open\code.cmd");

        Assert.Equal(ElevatedCommandState.Undecided, found.State);
        Assert.Contains(Loc.Command_NotRun_Relative, found.Refusal, StringComparison.Ordinal);
    }

    [Fact]
    public void AnAdministratorAsOwner_IsNotEnoughForACommandButIsForChocolatey()
    {
        string program = Program("tools", "go.exe", trusted: true);
        string folder = Folder("tools");
        _path = folder;
        // The account of the test owns the folder and only reads it; the host names it an
        // administrator and leaves it out of the trusted accounts.
        ChocolateyHost host = Host(elevated: true) with
        {
            TrustedSids = ChocolateyTestFiles.TrustedSids
                .Where(sid => sid != ChocolateyTestFiles.CurrentUser)
                .ToArray(),
            ReadAdministrators = _ => [ChocolateyTestFiles.CurrentUser]
        };
        SetRightsOfTheTest(folder, FileSystemRights.ReadAndExecute);
        try
        {
            ElevatedCommand found = new ElevatedCommandResolver(host, Mock.Of<ILoggingService>()).Resolve("go");
            string? chocolatey = new ChocolateyProgramService(null, host).Judge(program);

            string account = AccountName(ChocolateyTestFiles.CurrentUser);
            Assert.Equal(ElevatedCommandState.Present, found.State);
            Assert.Equal(
                Refusal(program, Format(Loc.Command_NotRun_Changeable, folder, account)), found.Refusal);
            // Chocolatey accepts the folder and goes on to the one above.
            Assert.StartsWith(
                Format(Loc.Chocolatey_Refused_Parent, _root, "|", folder).Split('|')[0],
                chocolatey,
                StringComparison.Ordinal);
        }
        finally
        {
            SetRightsOfTheTest(folder, FileSystemRights.FullControl);
        }
    }

    [Fact]
    public void AProgramThatOthersCanChange_HasAReasonThatOnlyStatesTheFact()
    {
        string program = Program("open", "go.exe", trusted: false);
        _path = Folder("open");

        ElevatedCommand found = Resolve("go");

        string everyone = AccountName(ChocolateyTestFiles.EveryoneSid);
        Assert.Equal(
            Refusal(program, Format(Loc.Command_NotRun_Changeable, Folder("open"), everyone)), found.Refusal);
    }

    [Fact]
    public void AProgramBehindALink_HasAReasonThatOnlyStatesTheFact()
    {
        Program("tools", "go.exe", trusted: true);
        string link = Folder("link");
        using (Process mklink = Process.Start(new ProcessStartInfo(
            "cmd.exe", $"/c mklink /J \"{link}\" \"{Folder("tools")}\"")
        {
            UseShellExecute = false,
            CreateNoWindow = true
        })!)
        {
            mklink.WaitForExit();
        }

        _path = link;
        try
        {
            ElevatedCommand found = Resolve("go");

            Assert.Equal(
                Refusal(Path.Join(link, "go.exe"), Format(Loc.Command_NotRun_Link, link)), found.Refusal);
        }
        finally
        {
            Directory.Delete(link);
        }
    }

    [Fact]
    public void AProgramThatIsNotLocal_HasAReasonThatOnlyStatesTheFact()
    {
        string program = Program("tools", "go.exe", trusted: true);
        _path = Folder("tools");
        ChocolateyHost host = Host(elevated: true) with { ReadDriveType = _ => DriveType.Network };

        ElevatedCommand found = new ElevatedCommandResolver(host, Mock.Of<ILoggingService>()).Resolve("go");

        Assert.Equal(Refusal(program, Format(Loc.Command_NotRun_NotLocal, program)), found.Refusal);
    }

    [Theory]
    [InlineData("a[b")]
    [InlineData("a]b")]
    [InlineData("a`b")]
    public void AProgramWhosePathPowerShellCanReadAsAnother_IsNotRun(string folder)
    {
        string program = Program(folder, "go.exe", trusted: true);
        _path = Folder(folder);

        ElevatedCommand found = Resolve("go");

        Assert.Equal(ElevatedCommandState.Present, found.State);
        Assert.Equal(Refusal(program, Loc.Command_NotRun_Characters), found.Refusal);
    }

    [Fact]
    public async Task ThePythonOfTheStore_IsInstalledThroughItsPackageName()
    {
        const string PackageName = "PythonSoftwareFoundation.Python.3.13";
        using JsonDocument database = JsonDocument.Parse(File.ReadAllText(
            new RepositoryPathService().GetPath("Apps", "Database", "applications.json")));
        JsonElement entry = database.RootElement.GetProperty("Applications").GetProperty("Python3");
        JsonElement rule = entry.GetProperty("Detection");
        string alias = Program("apps", "python.exe", trusted: true);
        File.WriteAllBytes(alias, []);
        _path = Folder("apps");

        DetectionProbeResult probe = await new DetectionProbe(null, new RepositoryPathService(), null, _runner)
        {
            CommandHost = Host(elevated: true)
        }.ProbeAsync(
            new DetectionConfiguration
            {
                Method = rule.GetProperty("Method").GetString()!,
                Command = rule.GetProperty("Command").GetString(),
                Arguments = rule.GetProperty("Arguments").GetString()
            },
            PathValidationPolicy.Strict);
        BatchDetectionResult scan = new()
        {
            Packages = new Dictionary<string, InstalledPackageInfo>
            {
                [PackageName] = new()
                {
                    Id = PackageName,
                    Name = PackageName,
                    InstalledVersion = "3.13.1",
                    Source = DetectionSource.AppX
                }
            }
        };

        // The rule is not evaluated: only the package list can say the application is there.
        Assert.True(probe.IsRefused);
        Assert.NotNull(PackageMatcher.FindDetectedPackage(
            new ApplicationModel { AppId = "Python3", Name = entry.GetProperty("Name").GetString()! },
            scan,
            CatalogueIdentity.FromJson(entry)));
    }

    [Fact]
    public async Task Nothing_IsAbsent()
    {
        _path = _root;

        DetectionProbeResult result = await ProbeAsync("go");

        Assert.Equal(DetectionOutcome.NotFound, result.Outcome);
        Assert.False(result.IsRefused);
    }

    [Fact]
    public async Task AKnownFolder_IsJudgedToo()
    {
        Script(Path.Join("jdk", "bin"), "javac.cmd", trusted: true);
        string compiler = Program(Path.Join("jdk", "bin"), "javac.exe", trusted: false);
        _javaHome = Folder("jdk");

        DetectionProbeResult result = await ProbeAsync("javac");

        Assert.Equal(DetectionOutcome.Found, result.Outcome);
        Assert.Empty(_runner.Programs);
        Assert.True(File.Exists(compiler));
    }

    [Fact]
    public async Task WithoutElevation_TheProgramIsRunAsBefore()
    {
        string script = Script("open", "code.cmd", trusted: false);

        DetectionProbeResult result = await ProbeAsync(script, runner: null, elevated: false);

        Assert.True(File.Exists(_witness));
        Assert.Equal(DetectionOutcome.Found, result.Outcome);
    }

    [Fact]
    public async Task AProgramNotRun_IsLoggedOnceWithItsPath()
    {
        string script = Script("open", "code.cmd", trusted: true);
        Mock<ILoggingService> logger = new();
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<DetectionProbe>()).Returns(logger.Object);

        await ProbeAsync(script, factory: factory.Object);
        await ProbeAsync(script, factory: factory.Object);

        logger.Verify(x => x.LogWarning(
            string.Format(CultureInfo.CurrentCulture, Loc.Command_NotRun, script, Loc.Command_NotRun_Script),
            It.IsAny<string>()), Times.Once);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TheUpdateCheck_RunsAnotherProgramOnlyWithoutElevation(bool elevated)
    {
        string script = Script("open", "code.cmd", trusted: false);
        Mock<IRepositoryPathService> paths = new();
        RepositoryPathService repository = new();
        paths.Setup(x => x.GetPath(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join([repository.RepositoryRoot, .. parts]));
        Mock<IPowerShellExecutionService> execution = new();
        execution.SetupGet(x => x.DefaultQueryTimeoutMs).Returns(60000);
        VendorCommandRunner runner = new(execution.Object, paths.Object, Mock.Of<ILoggingService>())
        {
            IsElevated = () => elevated
        };

        VendorCommandResult result = await runner.RunDetectionAsync(script + " --version", new StringBuilder());

        Assert.Equal(!elevated, File.Exists(_witness));
        Assert.Equal(elevated, result.ExitCode == VendorCommandRunner.NotVerifiedExitCode);
    }

    [Fact]
    public async Task AnUpdateThatIsNotVerified_IsNotAFailedUpdate()
    {
        using JsonDocument document = JsonDocument.Parse("""
            {
              "Name": "Git",
              "PreferredUpdateSource": "Chocolatey",
              "Sources": { "Chocolatey": "git" },
              "Detection": { "Method": "Command", "Command": "git --version", "VersionRegex": "\\d+" }
            }
            """);
        JsonElement entry = document.RootElement.Clone();
        Mock<IApplicationCacheService> cache = new();
        cache.Setup(x => x.TryGetApplicationData(It.IsAny<string>(), out It.Ref<JsonElement>.IsAny))
            .Returns((string id, out JsonElement data) =>
            {
                data = entry;
                return true;
            });
        UnverifiedService service = new(cache.Object);

        InstallResult result = await service.UpdateApplicationAsync(new ApplicationModel
        {
            AppId = "Git",
            Name = "Git",
            Status = ApplicationStatus.UpdateAvailable
        });

        Assert.True(result.Success, result.Message);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Prerequisites_RunDotNetAndJavaByNameOnlyWithoutElevation(bool elevated)
    {
        Script("open", "java.cmd", trusted: false);
        Program("open", "dotnet.exe", trusted: false);
        _path = Folder("open");

        (PrerequisitesStatus status, string script) = await CheckPrerequisitesAsync(elevated);

        Assert.Equal(!elevated, script.Contains("java -version", StringComparison.Ordinal));
        Assert.Equal(!elevated, script.Contains("dotnet --list-runtimes", StringComparison.Ordinal));
        // What is there and is not run is never an absent program.
        Assert.Equal(elevated, status.JavaInstalled);
        Assert.Equal(elevated, status.DotNetInstalled);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Prerequisites_RunTheJudgedProgramAndKeepANoOnlyWithNothingPassedOver(bool passedOver)
    {
        if (passedOver)
        {
            Script("first", "java.cmd", trusted: false);
        }

        string dotnet = Program("second", "dotnet.exe", trusted: true);
        string java = Program("second", "java.exe", trusted: true);
        _path = string.Join(';', Folder("first"), Folder("second"));

        (PrerequisitesStatus status, string script) = await CheckPrerequisitesAsync(elevated: true);

        Assert.Contains($"& '{dotnet}' --list-runtimes", script, StringComparison.Ordinal);
        Assert.Contains($"& '{java}' -version", script, StringComparison.Ordinal);
        Assert.Equal(passedOver, status.JavaInstalled);
        Assert.False(status.DotNetInstalled);
    }

    // The script is not run: it is read, and answers that nothing is installed.
    private async Task<(PrerequisitesStatus Status, string Script)> CheckPrerequisitesAsync(bool elevated)
    {
        string script = string.Empty;
        Mock<IPowerShellExecutionService> execution = new();
        execution.Setup(x => x.ExecutePowerShellScriptAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((text, _) => script = text)
            .ReturnsAsync("""{"DotNetInstalled":false,"JavaInstalled":false}""");
        PrerequisitesServiceImpl service = new(
            Mock.Of<IRepositoryPathService>(), execution.Object, Mock.Of<IVersionService>(),
            Mock.Of<ISystemInfoService>(), Mock.Of<IAppSettingsService>(), FakeChocolatey.Absent())
        {
            CommandHost = Host(elevated)
        };

        return (await service.CheckPrerequisitesAsync(), script);
    }

    private static string Format(string text, params object[] values) =>
        string.Format(CultureInfo.CurrentCulture, text, values);

    private static string Refusal(string program, string reason) => Format(Loc.Command_NotRun, program, reason);

    private static string AccountName(string sid) =>
        new SecurityIdentifier(sid).Translate(typeof(NTAccount)).Value;

    // The owner stays: it may always write the access list, and only that is written here.
    // Reading and running is no violation, so the owner is then what differs.
    private static void SetRightsOfTheTest(string folder, FileSystemRights ofTheTest)
    {
        DirectorySecurity security = new();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach ((string sid, FileSystemRights rights) in new[]
        {
            ("S-1-5-18", FileSystemRights.FullControl),
            ("S-1-5-32-544", FileSystemRights.FullControl),
            (ChocolateyTestFiles.CurrentUser, ofTheTest)
        })
        {
            security.AddAccessRule(new FileSystemAccessRule(
                new SecurityIdentifier(sid),
                rights,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None,
                AccessControlType.Allow));
        }

        new DirectoryInfo(folder).SetAccessControl(security);
    }

    private ElevatedCommand Resolve(string command) =>
        new ElevatedCommandResolver(Host(elevated: true), Mock.Of<ILoggingService>()).Resolve(command);

    private Task<DetectionProbeResult> ProbeAsync(
        string command,
        string? expected = null,
        string? versionRegex = null,
        bool elevated = true,
        ILoggerFactory? factory = null) =>
        ProbeAsync(command, _runner, expected, versionRegex, elevated, factory);

    // Without a runner, processes are really started.
    private Task<DetectionProbeResult> ProbeAsync(
        string command,
        IDetectionProcessRunner? runner,
        string? expected = null,
        string? versionRegex = null,
        bool elevated = true,
        ILoggerFactory? factory = null)
    {
        DetectionProbe probe = runner is null
            ? new DetectionProbe(factory, new RepositoryPathService()) { CommandHost = Host(elevated) }
            : new DetectionProbe(factory, new RepositoryPathService(), null, runner) { CommandHost = Host(elevated) };

        return probe.ProbeAsync(
            new DetectionConfiguration
            {
                Method = DetectionMethodStrings.Command,
                Command = command + " --version",
                Arguments = expected,
                VersionRegex = versionRegex
            },
            PathValidationPolicy.Strict);
    }

    private ChocolateyHost Host(bool elevated) => new()
    {
        IsElevated = () => elevated,
        ReadVariable = name => name switch
        {
            "PATH" => _path,
            "JAVA_HOME" => _javaHome,
            _ => null
        },
        TrustedSids = ChocolateyTestFiles.TrustedSids,
        ReadAdministrators = _ => []
    };

    private string Folder(string relative) => Path.Join(_root, relative);

    private string Program(string relative, string name, bool trusted)
    {
        string folder = Folder(relative);
        Directory.CreateDirectory(folder);
        string program = Path.Join(folder, name);
        File.WriteAllText(program, "stand-in");
        Protect(folder, program, trusted);
        return program;
    }

    private string Script(string relative, string name, bool trusted)
    {
        string folder = Folder(relative);
        Directory.CreateDirectory(folder);
        string script = Path.Join(folder, name);
        File.WriteAllText(script, $"@echo off\r\necho ran> \"{_witness}\"\r\necho 1.0\r\n", Encoding.ASCII);
        Protect(folder, script, trusted);
        return script;
    }

    // A real program with a version resource; it is never started.
    private (string Path, FileVersionInfo Info) VersionedProgram(string relative, string name, bool trusted = false)
    {
        string program = Program(relative, name, trusted: true);
        File.Copy(
            Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet", "dotnet.exe"),
            program,
            overwrite: true);
        Protect(Folder(relative), program, trusted);
        return (program, FileVersionInfo.GetVersionInfo(program));
    }

    private static void Protect(string folder, string file, bool trusted)
    {
        string? everyone = trusted ? null : ChocolateyTestFiles.EveryoneSid;
        ChocolateyTestFiles.Restrict(folder, everyone);
        ChocolateyTestFiles.Restrict(file, everyone);
    }

    private sealed class RecordingRunner : IDetectionProcessRunner
    {
        public List<string> Programs { get; } = [];

        public string? StartError { get; set; }

        public Task<DetectionProcessResult> RunAsync(ProcessStartInfo startInfo, int timeoutMs, CancellationToken cancellationToken)
        {
            Programs.Add(startInfo.FileName);
            return Task.FromResult(new DetectionProcessResult(0, "1.0", string.Empty, StartError: StartError));
        }
    }

    /// <summary>Chocolatey updates; the check after it says it was not made.</summary>
    private sealed class UnverifiedService(IApplicationCacheService cache)
        : ApplicationManagementServiceImpl(
            Mock.Of<IRepositoryPathService>(), Mock.Of<IPowerShellExecutionService>(), cache,
            Mock.Of<IApplicationDetectionService>(), Mock.Of<IApplicationLauncher>(),
            chocolatey: FakeChocolatey.Absent())
    {
        protected override Task<(bool Success, int ExitCode, string Output)> ExecuteUpdateCommandAsync(
            string command, string arguments, StringBuilder logBuilder)
            => Task.FromResult((true, 0, string.Empty));

        protected override Task<(bool Success, int ExitCode, string Output)> ExecuteCommandDetectionAsync(
            string commandLine, StringBuilder logBuilder)
            => Task.FromResult((false, VendorCommandRunner.NotVerifiedExitCode, string.Empty));
    }
}
