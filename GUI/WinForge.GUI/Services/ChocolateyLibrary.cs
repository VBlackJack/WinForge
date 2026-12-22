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
    public static IReadOnlyList<string> GetPackageIds()
    {
        string? root = Environment.GetEnvironmentVariable(RootVariable);
        if (string.IsNullOrWhiteSpace(root))
        {
            return [];
        }

        string library = Path.Join(root, LibraryFolder);
        return Directory.Exists(library)
            ? Directory.GetDirectories(library)
                .Select(directory => Path.GetFileName(directory))
                .Where(id => File.Exists(Path.Join(library, id, id + PackageExtension)))
                .ToList()
            : [];
    }

    public static bool IsRegistered(string id)
    {
        return GetPackageIds().Contains(id, StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Returns why forgetting a registered package could cost something, or null when its
    /// folder holds only package files and no other package depends on it.
    /// </summary>
    public static string? FindRemovalBlocker(string id)
    {
        try
        {
            string library = Path.Join(Environment.GetEnvironmentVariable(RootVariable), LibraryFolder);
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

            string? dependent = GetPackageIds()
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
