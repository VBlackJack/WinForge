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
using Moq;
using WinForge.GUI.Services;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The judgement itself: rules on descriptors, then on real folders whose owner and access
/// list are set by the test.
/// </summary>
public sealed class ChocolateyProgramServiceTests : IDisposable
{
    // PATHEXT is the user's: the lookup must give the same answer whatever it holds.
    private const string HostileExtensions = @"\..\cmd.exe;.COM;.EXE";
    private const string Admins = "S-1-5-32-544";
    private const string Users = "S-1-5-32-545";

    private readonly TestWorkspace _workspace = new();
    private readonly List<string?> _appliedInstallFolders = [];

    // Expanded: %TEMP% may be written with a short name, which the service does not return.
    private readonly string _root;

    public ChocolateyProgramServiceTests() => _root = Path.GetFullPath(_workspace.RootPath);

    public void Dispose()
    {
        // First: the other calls would read these names without their last space or dot.
        ChocolateyTestFiles.DeleteAmbiguousFolders(_root);
        foreach (string link in Directory.Exists(_root)
            ? Directory.GetDirectories(_root)
                .Where(path => new DirectoryInfo(path).Attributes.HasFlag(FileAttributes.ReparsePoint))
                .ToArray()
            : [])
        {
            Directory.Delete(link);
        }

        _workspace.Dispose();
    }

    [Theory]
    // Owner and list of trusted accounts only.
    [InlineData("O:BAD:(A;;FA;;;BA)(A;;FA;;;SY)", DirectoryTrustRules.ChangeMask, false, "")]
    // Another owner, then another writer.
    [InlineData("O:BUD:(A;;FA;;;BA)", DirectoryTrustRules.ChangeMask, false, Users)]
    [InlineData("O:BAD:(A;;FA;;;BA)(A;;0x1301bf;;;BU)", DirectoryTrustRules.ChangeMask, false, Users)]
    // Reading and running is no violation, denying neither.
    [InlineData("O:BAD:(A;;0x1200a9;;;BU)(D;;FA;;;WD)", DirectoryTrustRules.ChangeMask, false, "")]
    // A missing list grants everything.
    [InlineData("O:BA", DirectoryTrustRules.ChangeMask, false, "S-1-1-0")]
    // No owner.
    [InlineData("D:(A;;FA;;;BA)", DirectoryTrustRules.ChangeMask, false, "S-1-1-0")]
    // OWNER RIGHTS speaks for the owner; CREATOR OWNER on children only is left out.
    [InlineData("O:BAD:(A;;FA;;;OW)(A;OICIIO;FA;;;CO)", DirectoryTrustRules.ChangeMask, false, "")]
    [InlineData("O:BAD:(A;;FA;;;CO)", DirectoryTrustRules.ChangeMask, false, "S-1-3-0")]
    // Inherit only entries, judged for the folder itself or not.
    [InlineData("O:BAD:(A;OICIIO;FA;;;BU)", DirectoryTrustRules.ChangeMask, false, Users)]
    [InlineData("O:BAD:(A;OICIIO;FA;;;BU)", DirectoryTrustRules.ReplaceChildMask, true, "")]
    // A parent may let others add, not replace.
    [InlineData("O:BAD:(A;;0x6;;;BU)", DirectoryTrustRules.ReplaceChildMask, true, "")]
    [InlineData("O:BAD:(A;;0x40;;;BU)", DirectoryTrustRules.ReplaceChildMask, true, Users)]
    [InlineData("O:BAD:(A;;SD;;;BU)", DirectoryTrustRules.ReplaceChildMask, true, Users)]
    [InlineData("O:BAD:(A;;SD;;;BU)", DirectoryTrustRules.ReplaceChildMask & ~DirectoryTrustRules.DeleteRight, true, "")]
    // An entry that is not a plain one.
    [InlineData("O:BAD:(OA;;CC;bf967aba-0de6-11d0-a285-00aa003049e2;;BU)", DirectoryTrustRules.ChangeMask, false, "S-1-1-0")]
    public void Rules_JudgeTheDescriptor(string sddl, int mask, bool skipInheritOnly, string expected)
    {
        IReadOnlyList<string> violations = DirectoryTrustRules.GetViolations(
            new RawSecurityDescriptor(sddl), ["S-1-5-18", Admins], mask, skipInheritOnly, administrators: null);

        Assert.Equal(expected, string.Join(',', violations));
    }

    [Fact]
    public void Rules_AcceptAnAdministratorAsOwnerOnly()
    {
        RawSecurityDescriptor descriptor = new("O:BUD:(A;;FA;;;BU)");

        IReadOnlyList<string> violations = DirectoryTrustRules.GetViolations(
            descriptor, [Admins], DirectoryTrustRules.ChangeMask, false, () => [Users]);

        // Listed for the access entry, not for the ownership.
        Assert.Equal([Users], violations);
        Assert.Empty(DirectoryTrustRules.GetViolations(
            new RawSecurityDescriptor("O:BUD:(A;;FA;;;BA)"), [Admins], DirectoryTrustRules.ChangeMask, false, () => [Users]));
    }

    [Fact]
    public void Administrators_IncludeTheCurrentAccountWhenElevated()
    {
        Assert.Contains(ChocolateyTestFiles.CurrentUser, LocalAdministrators.Read(elevated: true));
    }

    [Fact]
    public void ATrustedProgram_IsGivenAsIs()
    {
        string program = Install("choco");

        Assert.Equal(new ChocolateyProgram(program, null), Service(program).Find());
    }

    [Fact]
    public void NothingOnThePath_IsAbsent()
    {
        Assert.Equal(default, Service(path: _root).Find());
        Assert.Empty(_appliedInstallFolders);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AChangeableProgramOrFolder_IsRefusedWithItsName(bool theFolder)
    {
        string program = Install("choco");
        string changed = theFolder ? Path.GetDirectoryName(program)! : program;
        ChocolateyTestFiles.Restrict(changed, ChocolateyTestFiles.EveryoneSid);

        ChocolateyProgram found = Service(program).Find();

        Assert.Null(found.Path);
        Assert.StartsWith(Start(Loc.Chocolatey_Refused), found.Refusal, StringComparison.Ordinal);
        Assert.Contains(changed, found.Refusal, StringComparison.Ordinal);
    }

    [Fact]
    public void AParentThatLetsOthersReplaceTheFolder_IsRefused()
    {
        string program = Install(Path.Join("parent", "choco"));
        string parent = Path.Join(_root, "parent");
        ChocolateyTestFiles.Restrict(parent, ChocolateyTestFiles.EveryoneSid, FileSystemRights.DeleteSubdirectoriesAndFiles);

        ChocolateyProgram found = Service(program).Find();

        Assert.Equal(
            Refused(string.Format(
                CultureInfo.CurrentCulture, Loc.Chocolatey_Refused_Parent,
                parent, Account(ChocolateyTestFiles.EveryoneSid), Path.GetDirectoryName(program))),
            found.Refusal);
    }

    [Fact]
    public void ALinkOnTheWay_IsRefused()
    {
        string program = Install("real");
        string link = Path.Join(_root, "link");
        using (Process mklink = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{link}\" \"{Path.GetDirectoryName(program)}\"")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true
        })!)
        {
            mklink.WaitForExit();
        }

        ChocolateyProgram found = Service(path: link).Find();

        Assert.Equal(
            Refused(string.Format(CultureInfo.CurrentCulture, Loc.Chocolatey_Refused_Link, link, link)),
            found.Refusal);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AShim_HasItsTargetAndItsFolderJudged(bool theFolder)
    {
        string root = Path.Join(_root, "root");
        string target = ChocolateyTestFiles.WriteProgram(root, "target", "choco.exe");
        ChocolateyTestFiles.Restrict(root);
        ChocolateyTestFiles.Restrict(target);
        string shim = Install(Path.Join("root", "bin"));
        Assert.Equal(shim, Service(shim).Find().Path);

        // Adding files does not replace what is below: only the judgement as a folder sees it.
        ChocolateyTestFiles.Restrict(
            theFolder ? root : target,
            ChocolateyTestFiles.EveryoneSid,
            theFolder ? FileSystemRights.CreateFiles : FileSystemRights.Modify);
        if (theFolder)
        {
            ChocolateyTestFiles.Restrict(Path.GetDirectoryName(shim)!);
        }

        ChocolateyProgram found = Service(shim).Find();

        Assert.Null(found.Path);
        Assert.Contains(theFolder ? root + " " : target, found.Refusal, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("bin", true)]
    [InlineData("Redirects", true)]
    [InlineData("tools-folder", false)]
    public void TheProgramAbove_IsJudgedForAShimFolderOnly(string folder, bool refused)
    {
        string root = Path.Join(_root, "root");
        string planted = ChocolateyTestFiles.WriteProgram(root, "planted", "choco.exe");
        ChocolateyTestFiles.Restrict(root);
        string program = Install(Path.Join("root", folder));
        ChocolateyTestFiles.Restrict(planted, ChocolateyTestFiles.EveryoneSid);

        ChocolateyProgram found = Service(program).Find();

        Assert.Equal(refused ? null : program, found.Path);
        Assert.Equal(refused, found.Refusal?.Contains(planted, StringComparison.Ordinal) ?? false);
    }

    [Fact]
    public void Administrators_AreReadFromTheGroupOfThisPc()
    {
        // The built-in administrator cannot be taken out of the group.
        Assert.Contains(LocalAdministrators.ReadMembers(), sid =>
            sid.StartsWith("S-1-5-21-", StringComparison.Ordinal) && sid.EndsWith("-500", StringComparison.Ordinal));
    }

    [Theory]
    [InlineData(DriveType.Removable)]
    [InlineData(DriveType.Network)]
    public void AProgramNotOnAFixedDrive_IsRefused(DriveType type)
    {
        string program = Install("choco");

        ChocolateyProgram found = Service(program, host => host with { ReadDriveType = _ => type }).Find();

        Assert.Equal(
            Refused(string.Format(CultureInfo.CurrentCulture, Loc.Chocolatey_Refused_NotLocal, program)),
            found.Refusal);
    }

    [Fact]
    public void WhatCannotBeJudged_IsRefusedWithTheError()
    {
        string program = Install("choco");

        ChocolateyProgram found = Service(program, host => host with
        {
            ReadDriveType = _ => throw new IOException("drive not ready")
        }).Find();

        Assert.Equal(Refused("drive not ready"), found.Refusal);
    }

    [Fact]
    public void ANotElevatedProcess_DoesNotJudge()
    {
        string program = Install("choco");
        ChocolateyTestFiles.Restrict(program, ChocolateyTestFiles.EveryoneSid);

        ChocolateyProgram found = Service(program, host => host with { IsElevated = () => false }).Find();

        Assert.Equal(new ChocolateyProgram(program, null), found);
        Assert.Empty(_appliedInstallFolders);
    }

    [Theory]
    [InlineData(@"C:\ProgramData\chocolatey")]
    [InlineData(null)]
    public void AnElevatedProcess_GivesChocolateyItsMachineFolderOrNone(string? machine)
    {
        string program = Install("choco");

        Service(program, host => host with { ReadMachineInstallFolder = () => machine }).Find();

        Assert.Equal([machine], _appliedInstallFolders);
    }

    [Fact]
    public void AVerdict_IsNotKeptAndARefusalIsLoggedOnce()
    {
        string program = Install("choco");
        ChocolateyTestFiles.Restrict(program, ChocolateyTestFiles.EveryoneSid);
        Mock<ILoggingService> logger = new();
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<ChocolateyProgramService>()).Returns(logger.Object);
        ChocolateyProgramService service = Service(program, factory: factory.Object);

        string? first = service.Find().Refusal;
        service.Find();

        logger.Verify(x => x.LogWarning(first!, It.IsAny<string>()), Times.Once);

        ChocolateyTestFiles.Restrict(program);

        Assert.Equal(program, service.Find().Path);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Lookup_IsNotLedAwayByPathExtensions(bool installed)
    {
        string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        string folder = Path.Join(_root, "choco");
        string? program = installed ? Install("choco") : null;

        ChocolateyProgram found = Service(path: string.Join(';', system, folder)).Find();

        Assert.Equal(new ChocolateyProgram(program, null), found);
    }

    [Theory]
    [InlineData("choco.cmd")]
    [InlineData("choco.bat")]
    [InlineData("choco.com")]
    [InlineData("choco.ps1")]
    [InlineData("choco")]
    public void Lookup_PassesOverAnotherName(string name)
    {
        string other = Path.Join(_root, "other");
        ChocolateyTestFiles.WriteProgram(other, "x", name);
        string program = ChocolateyTestFiles.WriteProgram(Path.Join(_root, "later"), "x", "choco.exe");

        ChocolateyProgram found = Unelevated(string.Join(';', other, Path.GetDirectoryName(program))).Find();

        Assert.Equal(program, found.Path);
    }

    [Fact]
    public void Lookup_PassesOverAFolderOfThatName()
    {
        string other = Path.Join(_root, "folder");
        Directory.CreateDirectory(Path.Join(other, "choco.exe"));
        string program = ChocolateyTestFiles.WriteProgram(Path.Join(_root, "later"), "x", "choco.exe");

        ChocolateyProgram found = Unelevated(string.Join(';', other, Path.GetDirectoryName(program))).Find();

        Assert.Equal(program, found.Path);
    }

    [Theory]
    [InlineData("\"{0}\"")]
    [InlineData(" {0}")]
    [InlineData("{0} ")]
    [InlineData("found")]
    [InlineData(@"\??\{0}")]
    public void Lookup_IgnoresQuotedPaddedAndRelativeEntries(string entry)
    {
        string folder = Path.Join(_root, "found");
        ChocolateyTestFiles.WriteProgram(folder, "x", "choco.exe");

        Assert.Equal(default, Unelevated(string.Format(CultureInfo.InvariantCulture, entry, folder)).Find());
    }

    [Fact]
    public void Lookup_PassesOverAPathThatWindowsWouldReadDifferently()
    {
        (string Name, string Entry)[] entries = ChocolateyTestFiles.WriteAmbiguousEntries(_root);
        string program = ChocolateyTestFiles.WriteProgram(Path.Join(_root, "later"), "x", "choco.exe");

        foreach ((string name, string entry) in entries)
        {
            ChocolateyProgram found = Unelevated(string.Join(';', entry, Path.GetDirectoryName(program))).Find();

            Assert.True(found.Path == program, $"{name}: {found}");
        }
    }

    [Theory]
    [InlineData(".tools")]
    [InlineData("my.tools v1.2")]
    public void Lookup_FollowsNamesWithDotsAndSpaces(string folder)
    {
        string program = ChocolateyTestFiles.WriteProgram(Path.Join(_root, folder), "x", "choco.exe");

        Assert.Equal(program, Unelevated(Path.GetDirectoryName(program)!).Find().Path);
    }

    private string Install(string relativeFolder)
    {
        string folder = Path.Join(_root, relativeFolder);
        string program = ChocolateyTestFiles.WriteProgram(folder, "2.7.3", "choco.exe");
        ChocolateyTestFiles.Restrict(folder);
        ChocolateyTestFiles.Restrict(program);
        return program;
    }

    private ChocolateyProgramService Service(
        string? program = null,
        Func<ChocolateyHost, ChocolateyHost>? change = null,
        ILoggerFactory? factory = null,
        string? path = null)
    {
        string searched = path ?? Path.GetDirectoryName(program)!;
        ChocolateyHost host = new()
        {
            IsElevated = () => true,
            ReadVariable = name => name == "PATH" ? searched : HostileExtensions,
            ReadMachineInstallFolder = () => null,
            ApplyInstallFolder = _appliedInstallFolders.Add,
            TrustedSids = ChocolateyTestFiles.TrustedSids,
            ReadAdministrators = _ => []
        };
        return new ChocolateyProgramService(factory, change?.Invoke(host) ?? host);
    }

    private ChocolateyProgramService Unelevated(string path)
        => Service(path: path, change: host => host with { IsElevated = () => false });

    private static string Refused(string reason)
        => string.Format(CultureInfo.CurrentCulture, Loc.Chocolatey_Refused, reason);

    private static string Start(string format) => format[..format.IndexOf('{', StringComparison.Ordinal)];

    private static string Account(string sid) => new System.Security.Principal.SecurityIdentifier(sid)
        .Translate(typeof(System.Security.Principal.NTAccount)).Value;
}
