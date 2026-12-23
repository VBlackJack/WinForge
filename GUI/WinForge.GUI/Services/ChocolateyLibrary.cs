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
using System.IO.Compression;
using System.Xml;
using System.Xml.Linq;

namespace WinForge.GUI.Services;

/// <summary>
/// Reads the packages Chocolatey holds from its library folder, without starting it.
/// </summary>
internal static class ChocolateyLibrary
{
    private const string RootVariable = "ChocolateyInstall";
    private const string LibraryFolder = "lib";
    private const string PackageExtension = ".nupkg";
    private const string ManifestExtension = ".nuspec";
    private const string DependencyElement = "dependency";
    private const string DependencyIdAttribute = "id";

    // What a registration is made of: the package, its texts, its scripts and the
    // marker files Chocolatey puts beside a shimmed file.
    private static readonly HashSet<string> PackageFileExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        PackageExtension, ManifestExtension, ".txt", ".md", ".ps1", ".psm1", ".psd1", ".ignore", ".gui"
    };

    /// <summary>
    /// Ids of the registered packages. A folder without its package is a leftover.
    /// </summary>
    public static IReadOnlyList<string> GetPackageIds() => GetPackageIds(new ChocolateyHost());

    internal static IReadOnlyList<string> GetPackageIds(ChocolateyHost host) => ReadPackageIds(FindLibrary(host));

    public static bool IsRegistered(string id) => IsRegistered(id, new ChocolateyHost());

    internal static bool IsRegistered(string id, ChocolateyHost host)
    {
        return !string.IsNullOrWhiteSpace(id) && GetPackageIds(host).Contains(id, StringComparer.OrdinalIgnoreCase);
    }

    // Same rule as the engine. The variable of the process alone is not enough: the judgement
    // before a run gives it the machine value, or removes it.
    private static string? FindLibrary(ChocolateyHost host)
    {
        foreach (Func<string?> findRoot in new Func<string?>[]
        {
            () => host.ReadVariable(RootVariable),
            host.ReadMachineInstallFolder,
            () => FindProgramRoot(host)
        })
        {
            string? root = findRoot();
            if (string.IsNullOrWhiteSpace(root)) continue;

            string library = Path.Join(root, LibraryFolder);
            if (Directory.Exists(library)) return library;
        }

        return null;
    }

    private static string? FindProgramRoot(ChocolateyHost host)
    {
        string? program = ChocolateyProgramService.FindOnPath(host);
        if (program is null) return null;

        DirectoryInfo folder = new FileInfo(program).Directory!;
        return ChocolateyProgramService.IsShimFolder(folder.Name) ? folder.Parent?.FullName : folder.FullName;
    }

    private static List<string> ReadPackageIds(string? library)
    {
        return library is null
            ? []
            : Directory.GetDirectories(library)
                .Select(directory => Path.GetFileName(directory))
                .Where(id => File.Exists(Path.Join(library, id, id + PackageExtension)))
                .ToList();
    }

    /// <summary>
    /// Returns why forgetting a registered package could cost something, or null when its
    /// folder holds only package files and no other package depends on it.
    /// </summary>
    public static string? FindRemovalBlocker(string id) => FindRemovalBlocker(id, new ChocolateyHost());

    internal static string? FindRemovalBlocker(string id, ChocolateyHost host)
    {
        try
        {
            string? library = FindLibrary(host);
            if (library is null) return "the Chocolatey library was not found";

            EnumerationOptions everything = new EnumerationOptions
            {
                RecurseSubdirectories = true,
                AttributesToSkip = FileAttributes.None,
                IgnoreInaccessible = false
            };

            foreach (string entry in Directory.EnumerateFileSystemEntries(Path.Join(library, id), "*", everything))
            {
                FileAttributes attributes = File.GetAttributes(entry);
                if (attributes.HasFlag(FileAttributes.ReparsePoint))
                {
                    return $"the package folder holds a link: {Path.GetFileName(entry)}";
                }

                if (!attributes.HasFlag(FileAttributes.Directory) &&
                    !PackageFileExtensions.Contains(Path.GetExtension(entry)))
                {
                    return $"the package folder holds more than package files: {Path.GetFileName(entry)}";
                }
            }

            string? dependent = ReadPackageIds(library)
                .Where(other => !other.Equals(id, StringComparison.OrdinalIgnoreCase))
                .FirstOrDefault(other => ReadDependencies(library, other).Contains(id, StringComparer.OrdinalIgnoreCase));
            return dependent == null ? null : $"the package {dependent} depends on it";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or XmlException)
        {
            return $"the Chocolatey library could not be read: {ex.Message}";
        }
    }

    private static List<string> ReadDependencies(string library, string id)
    {
        string manifest = Path.Join(library, id, id + ManifestExtension);
        if (File.Exists(manifest))
        {
            using FileStream file = File.OpenRead(manifest);
            return ReadDependencies(file);
        }

        using ZipArchive package = ZipFile.OpenRead(Path.Join(library, id, id + PackageExtension));
        ZipArchiveEntry entry = package.Entries.FirstOrDefault(
            candidate => candidate.FullName.EndsWith(ManifestExtension, StringComparison.OrdinalIgnoreCase))
            ?? throw new InvalidDataException($"The package {id} has no manifest.");
        using Stream content = entry.Open();
        return ReadDependencies(content);
    }

    private static List<string> ReadDependencies(Stream manifest)
    {
        return XDocument.Load(manifest)
            .Descendants()
            .Where(element => element.Name.LocalName == DependencyElement)
            .Select(element => element.Attribute(DependencyIdAttribute)?.Value)
            .OfType<string>()
            .ToList();
    }
}
