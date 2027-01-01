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
using System.IO;
using System.Security;
using System.Text.Json;
using Microsoft.Win32;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// Finds the folder an application is installed in, and refuses any folder that must not be
/// searched. WinForge runs elevated: nothing a standard user writes in the registry is read,
/// and a path is judged before it is touched, since a UNC path alone contacts a server.
/// </summary>
internal sealed class InstallFolderResolver
{
    private const string FileMethod = "File";
    private const string RegistryMethod = "Registry";
    private const string UninstallSegment = @"\Uninstall\";
    private static readonly char[] Wildcards = ['*', '?'];

    private static readonly string[] MachineUninstallPaths =
    [
        @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
    ];

    private readonly ILoggingService _logger;

    public InstallFolderResolver(ILoggingService logger)
    {
        _logger = logger;
        MachineEntries = ReadMachineEntries;
    }

    /// <summary>Reads the attributes of a path without following it. Tests replace it.</summary>
    internal Func<string, FileAttributes> ReadAttributes { get; init; } = File.GetAttributes;

    /// <summary>Reads the type of a drive. Tests replace it.</summary>
    internal Func<string, DriveType> ReadDriveType { get; init; } = root => new DriveInfo(root).DriveType;

    /// <summary>The uninstall entries of the machine, never those of a user. Tests replace it.</summary>
    internal Func<IReadOnlyList<InstalledPackageInfo>> MachineEntries { get; init; }

    /// <summary>
    /// Returns the folder of the detection file, else the install location of a machine
    /// uninstall entry, or null.
    /// </summary>
    /// <param name="appName">Name of the application in the catalogue.</param>
    /// <param name="application">Its catalogue entry.</param>
    public string? Resolve(string appName, JsonElement application)
    {
        if (application.ValueKind != JsonValueKind.Object)
        {
            return null;
        }

        List<string> paths = new List<string>();
        string? method = null;
        if (application.TryGetProperty("Detection", out JsonElement detection) &&
            detection.ValueKind == JsonValueKind.Object)
        {
            method = JsonHelper.GetJsonString(detection, "Method");
            if (JsonHelper.GetJsonString(detection, "Path") is string primary)
            {
                paths.Add(primary);
            }

            if (detection.TryGetProperty("AlternatePaths", out JsonElement alternates) &&
                alternates.ValueKind == JsonValueKind.Array)
            {
                paths.AddRange(alternates.EnumerateArray()
                    .Where(value => value.ValueKind == JsonValueKind.String)
                    .Select(value => value.GetString()!));
            }
        }

        if (string.Equals(method, FileMethod, StringComparison.OrdinalIgnoreCase))
        {
            string? folder = paths.Select(FolderOfDetectionFile).FirstOrDefault(found => found != null);
            if (folder != null)
            {
                return folder;
            }
        }

        bool byRegistry = string.Equals(method, RegistryMethod, StringComparison.OrdinalIgnoreCase);
        return FolderOfUninstallEntry(appName, application, byRegistry ? paths : []);
    }

    /// <summary>Whether a folder is on a local fixed drive, is not broad and may be listed.</summary>
    public bool IsAcceptable(string folder)
    {
        string? path = Normalize(folder);
        if (path == null || IsBroad(path) || !IsReachable(path))
        {
            return false;
        }

        return ReadAttributes(path).HasFlag(FileAttributes.Directory);
    }

    private string? FolderOfDetectionFile(string declared)
    {
        string? path = Normalize(Environment.ExpandEnvironmentVariables(declared));
        if (path == null)
        {
            return null;
        }

        // Only what precedes the first wildcard can be judged before the file is looked for.
        int wildcard = path.IndexOfAny(Wildcards);
        string literal = wildcard < 0 ? path : path[..(path.LastIndexOf(Path.DirectorySeparatorChar, wildcard) + 1)];
        if (!IsReachable(Path.TrimEndingDirectorySeparator(literal)))
        {
            return null;
        }

        string? file = DetectionProbe.FindFile(path, _logger);
        string? folder = file == null ? null : Path.GetDirectoryName(file);
        return folder != null && IsAcceptable(folder) ? folder : null;
    }

    private string? FolderOfUninstallEntry(string appName, JsonElement application, List<string> registryPaths)
    {
        HashSet<string> keys = registryPaths
            .Where(path => path.Contains(UninstallSegment, StringComparison.OrdinalIgnoreCase))
            .Select(path => path[(path.LastIndexOf('\\') + 1)..])
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        HashSet<string> names = CatalogueIdentity.FromJson(application).Aliases
            .Prepend(appName)
            .Select(PackageMatcher.ToComparableName)
            .Where(name => name.Length > 0)
            .ToHashSet(StringComparer.Ordinal);

        IReadOnlyList<InstalledPackageInfo> entries = MachineEntries();

        // The key the rule names, then an equal name, then a name without its version or architecture.
        return entries.Where(entry => keys.Contains(entry.Id))
            .Concat(entries.Where(entry => names.Contains(PackageMatcher.ToComparableName(entry.Name))))
            .Concat(entries.Where(entry => PackageMatcher.GetInstalledNameCandidates(entry.Name).Any(names.Contains)))
            .Select(entry => Normalize(entry.InstallLocation?.Trim().Trim('"') ?? string.Empty))
            .FirstOrDefault(location => location != null && IsAcceptable(location));
    }

    /// <summary>
    /// Judges the text of a path only: null for anything that is not a full path on a drive letter.
    /// </summary>
    private static string? Normalize(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Contains('\0') || path.Contains('%'))
        {
            return null;
        }

        string windows = path.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar);
        if (windows.Length < 3 || !char.IsAsciiLetter(windows[0]) || windows[1] != ':' ||
            windows[2] != Path.DirectorySeparatorChar || windows.IndexOf(':', 2) >= 0 ||
            windows.Split(Path.DirectorySeparatorChar).Any(segment => segment == ".." || IsShortName(segment)))
        {
            return null;
        }

        // GetFullPath only rewrites the text; a wildcard segment is kept as it is.
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(windows));
    }

    // A short name such as PROGRA~1 would pass for another folder than the broad one it is.
    private static bool IsShortName(string segment)
    {
        int tilde = segment.IndexOf('~');
        return tilde >= 0 && tilde + 1 < segment.Length && char.IsAsciiDigit(segment[tilde + 1]);
    }

    private static bool IsBroad(string path)
    {
        if (string.Equals(path, Path.GetPathRoot(path), StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (IsSameOrBelow(path, windows))
        {
            return true;
        }

        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string?[] broad =
        [
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetEnvironmentVariable("ProgramW6432"),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFilesX86),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            localAppData,
            Path.Join(localAppData, "Programs"),
        ];

        // A folder that contains a broad one is broader still.
        return broad.Any(folder => !string.IsNullOrEmpty(folder) && IsSameOrBelow(folder, path));
    }

    private static bool IsSameOrBelow(string path, string folder)
        => folder.Length > 0 &&
           (path.Equals(folder, StringComparison.OrdinalIgnoreCase) ||
            path.StartsWith(folder + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// Whether a normalized path exists on a fixed drive without any reparse point on the way:
    /// one could lead anywhere, a server included.
    /// </summary>
    private bool IsReachable(string path)
    {
        try
        {
            string root = path[..2] + Path.DirectorySeparatorChar;
            if (ReadDriveType(root) != DriveType.Fixed)
            {
                return false;
            }

            string current = root;
            foreach (string segment in path[2..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
            {
                current = Path.Join(current, segment);
                if (ReadAttributes(current).HasFlag(FileAttributes.ReparsePoint))
                {
                    return false;
                }
            }

            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException
            or NotSupportedException or SecurityException)
        {
            return false;
        }
    }

    private IReadOnlyList<InstalledPackageInfo> ReadMachineEntries()
    {
        RegistryDetectionService registry = new RegistryDetectionService();
        ConcurrentBag<InstalledPackageInfo> entries = new ConcurrentBag<InstalledPackageInfo>();
        foreach (string path in MachineUninstallPaths)
        {
            try
            {
                registry.ScanRegistryPath(Registry.LocalMachine, path, isUserScope: false, entries);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
            {
                _logger.LogWarning($"Uninstall key not read: {ex.Message}");
            }
        }

        return entries.OrderBy(entry => entry.Id, StringComparer.OrdinalIgnoreCase).ToList();
    }
}
