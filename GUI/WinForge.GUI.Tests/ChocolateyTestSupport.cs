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

using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using WinForge.GUI.Services;

namespace WinForge.GUI.Tests;

/// <summary>Answers what a test says, so no test depends on the Chocolatey of the machine.</summary>
internal sealed class FakeChocolatey(string? path = null, string? refusal = null) : IChocolateyProgramService
{
    public const string Reason = "Chocolatey was found but is not run: test reason";

    public int Calls { get; private set; }

    public static FakeChocolatey Refused() => new(refusal: Reason);

    public static FakeChocolatey Absent() => new();

    public static FakeChocolatey At(string path) => new(path);

    /// <summary>Whether the last call ran on a thread of the pool.</summary>
    public bool? FoundOnPoolThread { get; private set; }

    /// <summary>What the judgement does to the process, if a test needs it.</summary>
    public Action? OnFind { get; init; }

    public ChocolateyProgram Find()
    {
        OnFind?.Invoke();
        Calls++;
        FoundOnPoolThread = Thread.CurrentThread.IsThreadPoolThread;
        return new ChocolateyProgram(path, refusal);
    }
}

internal static class ChocolateyTestFiles
{
    private const string SystemSid = "S-1-5-18";
    private const string AdministratorsSid = "S-1-5-32-544";
    private const string TrustedInstallerSid = "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464";

    public const string EveryoneSid = "S-1-1-0";

    public static string CurrentUser { get; } = ReadCurrentUser();

    /// <summary>
    /// The product list, the account running the tests, which owns what they create whether
    /// or not the session is elevated, and the accounts that hold rights on the temporary
    /// folder and above: the judged folders sit below, and only what a test changes is its own.
    /// </summary>
    public static string[] TrustedSids { get; } =
        new[] { SystemSid, AdministratorsSid, TrustedInstallerSid, CurrentUser }
            .Union(ReadAccountsAbove(Path.GetTempPath()))
            .Where(sid => sid != EveryoneSid)
            .ToArray();

    /// <summary>Writes a stand-in program that prints one line.</summary>
    public static string WriteProgram(string folder, string output, string name = "choco.cmd")
    {
        Directory.CreateDirectory(folder);
        string path = Path.Join(folder, name);
        File.WriteAllText(path, $"@echo off\r\necho {output.Replace("|", "^|", StringComparison.Ordinal)}\r\n", Encoding.ASCII);
        return path;
    }

    // Win32 keeps these names behind the \\?\ prefix only.
    private const string LiteralPrefix = @"\\?\";

    /// <summary>
    /// PATH entries whose folder holds choco.exe but reads differently once Windows has
    /// normalized it. Remove them with <see cref="DeleteAmbiguousFolders"/>.
    /// </summary>
    public static (string Name, string Entry)[] WriteAmbiguousEntries(string root)
    {
        string At(string relative) => Path.Join(root, relative);
        foreach (string folder in new[] { "good ", "good..", @"base \inner", "good" })
        {
            Directory.CreateDirectory(LiteralPrefix + At(folder));
            File.WriteAllText(LiteralPrefix + At(folder) + @"\choco.exe", "x");
        }

        return
        [
            ("ends with a space", At("good ") + @"\"),
            ("ends with dots", At("good..") + @"\"),
            ("parent ends with a space", At(@"base \inner")),
            ("stream", At("good::$INDEX_ALLOCATION"))
        ];
    }

    public static void DeleteAmbiguousFolders(string root)
    {
        foreach (string path in new[] { "good ", "good..", "base " }
            .Select(folder => LiteralPrefix + Path.Join(root, folder))
            .Where(Directory.Exists))
        {
            Directory.Delete(path, recursive: true);
        }
    }

    /// <summary>Sets owner and access list explicitly: defaults differ between sessions.</summary>
    public static void Restrict(string path, string? extraSid = null, FileSystemRights extraRights = FileSystemRights.Modify)
    {
        bool folder = Directory.Exists(path);
        FileSystemSecurity security = folder ? new DirectorySecurity() : new FileSecurity();
        security.SetOwner(new SecurityIdentifier(CurrentUser));
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (string sid in new[] { CurrentUser, SystemSid, AdministratorsSid })
        {
            security.AddAccessRule(Rule(folder, sid, FileSystemRights.FullControl));
        }

        if (extraSid is not null)
        {
            security.AddAccessRule(Rule(folder, extraSid, extraRights));
        }

        if (folder)
        {
            new DirectoryInfo(path).SetAccessControl((DirectorySecurity)security);
        }
        else
        {
            new FileInfo(path).SetAccessControl((FileSecurity)security);
        }
    }

    private static FileSystemAccessRule Rule(bool folder, string sid, FileSystemRights rights) => new(
        new SecurityIdentifier(sid),
        rights,
        folder ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit : InheritanceFlags.None,
        PropagationFlags.None,
        AccessControlType.Allow);

    private static IEnumerable<string> ReadAccountsAbove(string folder)
    {
        for (DirectoryInfo? item = new(Path.TrimEndingDirectorySeparator(folder)); item is not null; item = item.Parent)
        {
            DirectorySecurity security = item.GetAccessControl(AccessControlSections.Access | AccessControlSections.Owner);
            if (security.GetOwner(typeof(SecurityIdentifier)) is SecurityIdentifier owner)
            {
                yield return owner.Value;
            }

            foreach (FileSystemAccessRule rule in security.GetAccessRules(true, true, typeof(SecurityIdentifier)))
            {
                yield return rule.IdentityReference.Value;
            }
        }
    }

    private static string ReadCurrentUser()
    {
        using WindowsIdentity identity = WindowsIdentity.GetCurrent();
        return identity.User!.Value;
    }
}
