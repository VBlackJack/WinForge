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
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.RegularExpressions;
using WinForge.GUI.Services.Implementations;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>
/// What the Chocolatey judgement reads from the machine. Tests replace single members.
/// </summary>
internal sealed record ChocolateyHost
{
    public Func<bool> IsElevated { get; init; } = SystemInfoServiceImpl.IsRunningAsAdministrator;

    /// <summary>Reads a variable of this process.</summary>
    public Func<string, string?> ReadVariable { get; init; } = Environment.GetEnvironmentVariable;

    public Func<string?> ReadMachineInstallFolder { get; init; } = () => Environment.GetEnvironmentVariable(
        ChocolateyProgramService.InstallVariable, EnvironmentVariableTarget.Machine);

    /// <summary>Gives this process the machine value of ChocolateyInstall, or removes it.</summary>
    public Action<string?> ApplyInstallFolder { get; init; } = machineValue =>
        PrerequisitesServiceImpl.ApplyEnvironmentValue(
            ChocolateyProgramService.InstallVariable, machineValue, userValue: null);

    /// <summary>SYSTEM, Administrators and TrustedInstaller.</summary>
    public IReadOnlyCollection<string> TrustedSids { get; init; } =
    [
        "S-1-5-18",
        "S-1-5-32-544",
        "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
    ];

    /// <summary>Takes whether this process is elevated.</summary>
    public Func<bool, IReadOnlyCollection<string>> ReadAdministrators { get; init; } = LocalAdministrators.Read;

    public Func<string, DriveType> ReadDriveType { get; init; } = root => new DriveInfo(root).DriveType;
}

/// <summary>
/// Finds Chocolatey and refuses, in an elevated process, a program that others than the trusted
/// accounts could have put or changed there. Same rules as Core/ChocolateyTrust.psm1.
/// </summary>
public sealed class ChocolateyProgramService : IChocolateyProgramService
{
    internal const string InstallVariable = "ChocolateyInstall";

    private const string ProgramName = "choco";
    private const string ProgramFileName = "choco.exe";
    internal const string PathVariable = "PATH";
    private static readonly Regex AmbiguousPath = new(@"[ .]\\|:", RegexOptions.CultureInvariant);

    private readonly ILoggingService _logger;
    private readonly ChocolateyHost _host;
    private readonly HashSet<string> _loggedRefusals = new(StringComparer.Ordinal);

    /// <summary>
    /// Initializes a service that judges the Chocolatey of this machine.
    /// </summary>
    /// <param name="loggerFactory">Receives each different refusal once.</param>
    public ChocolateyProgramService(ILoggerFactory? loggerFactory = null)
        : this(loggerFactory, new ChocolateyHost())
    {
    }

    internal ChocolateyProgramService(ILoggerFactory? loggerFactory, ChocolateyHost host)
    {
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<ChocolateyProgramService>();
        _host = host;
    }

    /// <summary>Whether a command names Chocolatey, whatever folder it is given with.</summary>
    internal static bool IsChocolateyCommand(string command)
    {
        string name = System.IO.Path.GetFileName(command);
        return name.Equals(ProgramName, StringComparison.OrdinalIgnoreCase) ||
            name.Equals(ProgramFileName, StringComparison.OrdinalIgnoreCase);
    }

    /// <inheritdoc/>
    public ChocolateyProgram Find()
    {
        string? program = null;
        string? reason;
        try
        {
            program = FindOnPath(_host, message => _logger.LogDebug(message));
            if (program is null) return default;
            if (!_host.IsElevated()) return new ChocolateyProgram(program, null);

            // choco reads its configuration and package sources from the folder this names.
            _host.ApplyInstallFolder(_host.ReadMachineInstallFolder());
            reason = Judge(program);
        }
        catch (Exception ex)
        {
            // What cannot be judged is not run.
            reason = ex.Message;
        }

        if (reason is null) return new ChocolateyProgram(program, null);

        string refusal = Format(Loc.Chocolatey_Refused, reason);
        LogOnce(refusal);
        return new ChocolateyProgram(null, refusal);
    }

    /// <summary>
    /// Returns the choco.exe found through PATH, or null. Nothing is run or judged.
    /// </summary>
    internal static string? FindOnPath(ChocolateyHost host, Action<string>? skipped = null)
    {
        // The first folder of PATH that holds choco.exe. PATHEXT is not read: the user controls it,
        // and an entry such as "\..\cmd.exe" led the lookup to another trusted program. No other
        // extension either: a .cmd would go through cmd.exe, which runs commands the user can register.
        // Only full paths are followed: a relative one leads elsewhere from another folder.
        // Quoted and padded entries are skipped too. The engine does the same.
        foreach (string folder in ReadPathFolders(host))
        {
            try
            {
                string candidate = System.IO.Path.Join(folder, ProgramFileName);

                // False for a folder of that name.
                if (!File.Exists(candidate)) continue;

                if (ReadProgramPath(candidate) is string program) return program;
            }
            catch (Exception ex) when (ex is ArgumentException or NotSupportedException)
            {
                skipped?.Invoke(ex.Message);
            }
        }

        return null;
    }

    /// <summary>The entries of PATH that are full paths, neither quoted nor padded.</summary>
    internal static IEnumerable<string> ReadPathFolders(ChocolateyHost host)
        => (host.ReadVariable(PathVariable) ?? string.Empty)
            .Split(System.IO.Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Where(entry => entry == entry.Trim() && IsFullPath(entry));

    /// <summary>The full path of a program, or null when Windows would read it differently.</summary>
    internal static string? ReadProgramPath(string candidate)
    {
        // Windows drops a space or dot that ends a path, so "good \" would be judged as
        // "good"; a colon after the drive names a stream or a device.
        string program = System.IO.Path.GetFullPath(candidate);
        return AmbiguousPath.IsMatch(program[2..]) ? null : program;
    }

    // "X:" and a separator, or two separators: a share is found, then refused when judged.
    internal static bool IsFullPath(string folder)
    {
        static bool IsSeparator(char value) => value is '\\' or '/';

        return (folder.Length > 2 && char.IsAsciiLetter(folder[0]) && folder[1] == ':' && IsSeparator(folder[2])) ||
            (folder.Length > 1 && IsSeparator(folder[0]) && IsSeparator(folder[1]));
    }

    /// <summary>
    /// Whether the reasons of <see cref="Judge"/> only state the fact, for a command that is not
    /// Chocolatey: nothing has to be repaired where it is.
    /// </summary>
    internal bool StatesTheFactOnly { get; init; }

    /// <summary>Why an elevated process must not run this program, or null. Any program, not choco only.</summary>
    internal string? Judge(string program)
    {
        // A share or a stick can show any access list it likes.
        if (!IsOnFixedDrive(program))
        {
            return Format(StatesTheFactOnly ? Loc.Command_NotRun_NotLocal : Loc.Chocolatey_Refused_NotLocal, program);
        }

        DirectoryInfo folder = new FileInfo(program).Directory!;
        string? reason = JudgeWithParents(folder) ?? JudgeItem(new FileInfo(program), folder.FullName, above: false);
        if (reason is not null) return reason;

        // bin\choco.exe is a shim that starts ..\choco.exe: that folder and that program run too.
        DirectoryInfo? parent = folder.Parent;
        if (parent is null || !IsShimFolder(folder.Name)) return null;

        FileInfo target = new FileInfo(System.IO.Path.Join(parent.FullName, ProgramFileName));
        return target.Exists
            ? JudgeItem(parent, folder.FullName, above: false) ?? JudgeItem(target, folder.FullName, above: false)
            : null;
    }

    /// <summary>Whether a folder of that name holds shims of the programs above it.</summary>
    internal static bool IsShimFolder(string name)
        => name.Equals("bin", StringComparison.OrdinalIgnoreCase) ||
            name.Equals("redirects", StringComparison.OrdinalIgnoreCase);

    private string? JudgeWithParents(DirectoryInfo folder)
    {
        for (DirectoryInfo? item = folder; item is not null; item = item.Parent)
        {
            string? reason = JudgeItem(item, folder.FullName, above: item != folder);
            if (reason is not null) return reason;
        }

        return null;
    }

    // Above: a parent may let others add files, not replace what is below it.
    private string? JudgeItem(FileSystemInfo item, string folder, bool above)
    {
        item.Refresh();
        if ((item.Attributes & FileAttributes.ReparsePoint) != 0)
        {
            return StatesTheFactOnly
                ? Format(Loc.Command_NotRun_Link, item.FullName)
                : Format(Loc.Chocolatey_Refused_Link, item.FullName, folder);
        }

        const AccessControlSections Sections = AccessControlSections.Access | AccessControlSections.Owner;
        FileSystemSecurity security = item is DirectoryInfo directory
            ? directory.GetAccessControl(Sections)
            : ((FileInfo)item).GetAccessControl(Sections);

        int mask = DirectoryTrustRules.ChangeMask;
        if (above)
        {
            mask = item is DirectoryInfo { Parent: null }
                ? DirectoryTrustRules.ReplaceChildMask & ~DirectoryTrustRules.DeleteRight
                : DirectoryTrustRules.ReplaceChildMask;
        }

        IReadOnlyList<string> violations = DirectoryTrustRules.GetViolations(
            new RawSecurityDescriptor(security.GetSecurityDescriptorBinaryForm(), 0),
            _host.TrustedSids,
            mask,
            skipInheritOnly: above,
            // Some elevated sessions leave their own account as owner of what they create.
            () => _host.ReadAdministrators(true));
        if (violations.Count == 0) return null;

        string accounts = string.Join(", ", violations.Select(GetAccountName));
        if (StatesTheFactOnly) return Format(Loc.Command_NotRun_Changeable, item.FullName, accounts);

        return Format(
            above ? Loc.Chocolatey_Refused_Parent : Loc.Chocolatey_Refused_Changeable,
            item.FullName, accounts, folder);
    }

    private bool IsOnFixedDrive(string program)
        => program.Length > 2 && char.IsAsciiLetter(program[0]) && program[1] == ':' && program[2] == '\\' &&
            _host.ReadDriveType(program[..3]) == DriveType.Fixed;

    private static string GetAccountName(string sid)
    {
        try
        {
            return new SecurityIdentifier(sid).Translate(typeof(NTAccount)).Value;
        }
        catch (SystemException)
        {
            return sid;
        }
    }

    private static string Format(string text, params object[] values)
        => string.Format(CultureInfo.CurrentCulture, text, values);

    private void LogOnce(string refusal)
    {
        lock (_loggedRefusals)
        {
            if (!_loggedRefusals.Add(refusal)) return;
        }

        _logger.LogWarning(refusal);
    }
}
