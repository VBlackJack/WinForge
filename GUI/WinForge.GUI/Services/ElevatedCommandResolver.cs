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
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>What an elevated process may do with a command.</summary>
internal enum ElevatedCommandState
{
    /// <summary>A program that only trusted accounts can change: it is run by its full path.</summary>
    Trusted,

    /// <summary>A program is there and is not run.</summary>
    Present,

    /// <summary>Nothing says whether the program is there.</summary>
    Undecided,

    /// <summary>No program of that name.</summary>
    Absent
}

/// <summary>The answer of <see cref="ElevatedCommandResolver"/>.</summary>
/// <param name="State">What may be done.</param>
/// <param name="Path">Full path of the program to run; for <see cref="ElevatedCommandState.Trusted"/> only.</param>
/// <param name="Refusal">
/// Why a program of that name was not run. With <see cref="ElevatedCommandState.Trusted"/>, one was
/// passed over before the trusted one: a "no" from that one does not prove an absence.
/// </param>
/// <param name="Text">Product name and version read from the file that is not run.</param>
/// <param name="ProductVersion">Product version read from that file.</param>
internal sealed record ElevatedCommand(
    ElevatedCommandState State,
    string? Path = null,
    string? Refusal = null,
    string? Text = null,
    string? ProductVersion = null)
{
    /// <summary>The leading digits of the product version, or null.</summary>
    public string? LeadingVersion
    {
        get
        {
            Match match = Regex.Match(ProductVersion?.Trim() ?? string.Empty, @"^[0-9]+(\.[0-9]+)*");
            return match.Success ? match.Value : null;
        }
    }
}

/// <summary>
/// Says which program an elevated process may run for a command name: only one that no standard
/// user can change, judged as Chocolatey is. Nothing is run here and no verdict is kept.
/// </summary>
internal sealed class ElevatedCommandResolver(ChocolateyHost host, ILoggingService logger)
{
    private const string ProgramExtension = ".exe";
    private const char Quote = '"';

    // PowerShell can read a path that holds one of these as a pattern that leads elsewhere.
    private static readonly char[] PatternCharacters = ['[', ']', '`'];

    // In the order they are searched. Only the first can be run; the others are scripts.
    // PATHEXT is not read: the user controls it.
    private static readonly string[] SearchedExtensions = [ProgramExtension, ".cmd", ".bat", ".ps1"];

    // Its aliases are placeholders that only open the Store.
    private const string PlaceholderFolderName = "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe";

    // One line for each program and session.
    private static readonly ConcurrentDictionary<string, byte> LoggedPrograms = new(StringComparer.OrdinalIgnoreCase);

    // Unlike for Chocolatey, an administrator account that owns a file is not trusted for it:
    // its programs without elevation could rewrite the access list.
    private readonly ChocolateyProgramService _judge =
        new(null, host with { ReadAdministrators = _ => [] }) { StatesTheFactOnly = true };

    /// <summary>
    /// Looks for the command through PATH, then in the known places, and judges what is found.
    /// </summary>
    /// <param name="command">A program name, or the full path of a program.</param>
    /// <param name="knownPaths">Places searched after PATH.</param>
    public ElevatedCommand Resolve(string command, IEnumerable<string>? knownPaths = null)
    {
        IEnumerable<string> candidates;
        if (command != System.IO.Path.GetFileName(command))
        {
            // A relative path leads elsewhere from another folder.
            if (command != command.Trim() || !ChocolateyProgramService.IsFullPath(command))
            {
                return new ElevatedCommand(
                    ElevatedCommandState.Undecided, Refusal: Refuse(command, Loc.Command_NotRun_Relative));
            }

            candidates = HasSearchedExtension(command)
                ? [command]
                : [command, .. AddExtensions(command)];
        }
        else
        {
            string[] names = HasSearchedExtension(command) ? [command] : AddExtensions(command);
            candidates = ReadFolders()
                .SelectMany(folder => names.Select(name => System.IO.Path.Join(folder, name)))
                .Concat(knownPaths ?? []);
        }

        return Judge(candidates);
    }

    private static bool HasSearchedExtension(string command) =>
        SearchedExtensions.Contains(System.IO.Path.GetExtension(command), StringComparer.OrdinalIgnoreCase);

    private static string[] AddExtensions(string command) =>
        SearchedExtensions.Select(extension => command + extension).ToArray();

    // Unlike for Chocolatey, a padded or quoted entry is read: what is judged and started is the
    // full path built from the cleaned entry. A relative one leads elsewhere from another folder.
    private IEnumerable<string> ReadFolders()
        => (host.ReadVariable(ChocolateyProgramService.PathVariable) ?? string.Empty)
            .Split(System.IO.Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Select(CleanEntry)
            .Where(ChocolateyProgramService.IsFullPath);

    private static string CleanEntry(string entry)
    {
        string folder = entry.Trim();
        return folder.Length > 1 && folder[0] == Quote && folder[^1] == Quote ? folder[1..^1] : folder;
    }

    private ElevatedCommand Judge(IEnumerable<string> candidates)
    {
        string? present = null;
        string? presentRefusal = null;
        string? alias = null;
        string? aliasRefusal = null;

        foreach (string candidate in candidates)
        {
            try
            {
                // False for a folder of that name.
                if (!System.IO.Path.IsPathFullyQualified(candidate) || !File.Exists(candidate)) continue;

                string? program = ChocolateyProgramService.ReadProgramPath(candidate);
                if (program is null) continue;

                FileInfo file = new(program);
                if ((file.Attributes & FileAttributes.ReparsePoint) != 0 || file.Length == 0)
                {
                    if (!IsPlaceholder(program))
                    {
                        alias ??= program;
                        aliasRefusal ??= Refuse(program, Loc.Command_NotRun_Alias);
                    }

                    continue;
                }

                string? reason =
                    // A script starts programs that nobody judged.
                    !program.EndsWith(ProgramExtension, StringComparison.OrdinalIgnoreCase)
                        ? Loc.Command_NotRun_Script
                        : program.IndexOfAny(PatternCharacters) >= 0
                            ? Loc.Command_NotRun_Characters
                            : JudgeProgram(program);
                if (reason is null)
                {
                    return new ElevatedCommand(
                        ElevatedCommandState.Trusted, program, presentRefusal ?? aliasRefusal);
                }

                string refusal = Refuse(program, reason);
                present ??= program;
                presentRefusal ??= refusal;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException
                or ArgumentException or NotSupportedException)
            {
                // What cannot be read is neither run nor taken for absent.
                alias ??= candidate;
                aliasRefusal ??= Refuse(candidate, ex.Message);
            }
        }

        if (present is not null)
        {
            (string? text, string? version) = Describe(present);
            return new ElevatedCommand(
                ElevatedCommandState.Present, Refusal: presentRefusal, Text: text, ProductVersion: version);
        }

        return alias is null
            ? new ElevatedCommand(ElevatedCommandState.Absent)
            : new ElevatedCommand(ElevatedCommandState.Undecided, Refusal: aliasRefusal);
    }

    private string? JudgeProgram(string program)
    {
        try
        {
            return _judge.Judge(program);
        }
        catch (Exception ex)
        {
            // What cannot be judged is not run.
            return ex.Message;
        }
    }

    // An alias of a folder whose only package of that name is the App Installer.
    private static bool IsPlaceholder(string alias)
    {
        string folder = System.IO.Path.GetDirectoryName(alias)!;
        if (System.IO.Path.GetFileName(folder).Equals(PlaceholderFolderName, StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        string name = System.IO.Path.GetFileName(alias);
        string[] holders = Directory.GetDirectories(folder)
            .Where(package => File.Exists(System.IO.Path.Join(package, name)))
            .Select(package => System.IO.Path.GetFileName(package))
            .ToArray();
        return holders.Length > 0 &&
            holders.All(holder => holder.Equals(PlaceholderFolderName, StringComparison.OrdinalIgnoreCase));
    }

    // For a script, the program one folder above it says the product: <dir>\x.cmd, <dir>\..\x.exe.
    private static (string? Text, string? Version) Describe(string program)
    {
        string described = program;
        if (!program.EndsWith(ProgramExtension, StringComparison.OrdinalIgnoreCase))
        {
            string? above = System.IO.Path.GetDirectoryName(System.IO.Path.GetDirectoryName(program));
            if (above is null) return (null, null);
            described = System.IO.Path.Join(
                above, System.IO.Path.GetFileNameWithoutExtension(program) + ProgramExtension);
        }

        try
        {
            if (!File.Exists(described)) return (null, null);

            FileVersionInfo info = FileVersionInfo.GetVersionInfo(described);
            string text = $"{info.ProductName?.Trim()} {info.ProductVersion?.Trim()}".Trim();
            return (text.Length == 0 ? null : text, info.ProductVersion);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return (null, null);
        }
    }

    private string Refuse(string program, string reason)
    {
        string refusal = string.Format(CultureInfo.CurrentCulture, Loc.Command_NotRun, program, reason);
        if (LoggedPrograms.TryAdd(program, 0))
        {
            logger.LogWarning(refusal);
        }

        return refusal;
    }
}
