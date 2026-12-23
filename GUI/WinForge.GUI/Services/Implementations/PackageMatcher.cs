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
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// The exact ids and other names the catalogue gives one application.
/// </summary>
internal sealed record CatalogueIdentity(
    string? WingetId,
    string? ChocolateyId,
    string? StoreId,
    IReadOnlyList<string> Aliases,
    IReadOnlyList<string>? StorePackageNames = null)
{
    public static CatalogueIdentity None { get; } = new CatalogueIdentity(null, null, null, []);

    /// <summary>Reads the identity from a catalogue entry.</summary>
    public static CatalogueIdentity FromJson(JsonElement application)
    {
        JsonElement sources = ReadObject(application, "Sources");
        JsonElement detection = ReadObject(application, "Detection");

        return new CatalogueIdentity(
            ReadString(sources, "Winget"),
            ReadString(sources, "Chocolatey"),
            ReadString(sources, "Store"),
            ReadStrings(detection, "Aliases"),
            ReadStrings(detection, "StorePackageNames"));
    }

    private static List<string> ReadStrings(JsonElement element, string name)
    {
        return element.ValueKind == JsonValueKind.Object &&
               element.TryGetProperty(name, out JsonElement declared) &&
               declared.ValueKind == JsonValueKind.Array
            ? declared.EnumerateArray()
                .Where(value => value.ValueKind == JsonValueKind.String)
                .Select(value => value.GetString()!)
                .Where(value => !string.IsNullOrWhiteSpace(value))
                .ToList()
            : [];
    }

    private static JsonElement ReadObject(JsonElement element, string name)
    {
        return element.ValueKind == JsonValueKind.Object &&
               element.TryGetProperty(name, out JsonElement value) &&
               value.ValueKind == JsonValueKind.Object
            ? value
            : default;
    }

    private static string? ReadString(JsonElement element, string name)
    {
        return element.ValueKind == JsonValueKind.Object &&
               element.TryGetProperty(name, out JsonElement value) &&
               value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;
    }
}

/// <summary>
/// Reconciles catalog applications with packages reported by detection.
/// </summary>
/// <remarks>
/// An application is never recognised by a part of another one's name. In order: its own
/// detection rule, an exact id, then, only when no rule could be evaluated, an equal name.
/// The same order as the PowerShell engine.
/// </remarks>
internal static partial class PackageMatcher
{
    private static readonly TimeSpan ListMatchTimeout = TimeSpan.FromSeconds(1);

    private static readonly object IdentitiesLock = new object();
    private static IReadOnlyDictionary<string, CatalogueIdentity> _identities =
        new Dictionary<string, CatalogueIdentity>();
    private static string? _identitiesPath;
    private static bool _identitiesStale = true;

    /// <summary>
    /// Finds the detected package corresponding to a catalog application.
    /// </summary>
    /// <param name="app">The catalog application.</param>
    /// <param name="detectionResult">The batch detection result to search.</param>
    /// <param name="identity">
    /// Ids and aliases of the application; read from the shipped catalogue when omitted.
    /// </param>
    /// <returns>The matching package, or <see langword="null"/> when none is found.</returns>
    public static InstalledPackageInfo? FindDetectedPackage(
        ApplicationModel app,
        BatchDetectionResult detectionResult,
        CatalogueIdentity? identity = null)
    {
        bool ruleEvaluated = detectionResult.RuleResults.TryGetValue(app.AppId, out InstalledPackageInfo? ruleResult);
        if (ruleResult != null)
        {
            return ruleResult;
        }

        identity ??= Identities.GetValueOrDefault(app.AppId) ?? CatalogueIdentity.None;

        // Rule results are answers about their own application, not installed packages.
        HashSet<InstalledPackageInfo> ruleAnswers = detectionResult.RuleResults.Values
            .OfType<InstalledPackageInfo>()
            .ToHashSet();
        List<InstalledPackageInfo> packages = detectionResult.Packages.Values
            .Distinct()
            .Where(package => !ruleAnswers.Contains(package))
            .ToList();

        InstalledPackageInfo? byId = packages.FirstOrDefault(package => HasExactId(identity, package))
            ?? FindListedId(app, identity, detectionResult.WingetList);
        if (byId != null && !string.IsNullOrEmpty(byId.InstalledVersion))
        {
            return byId;
        }

        // A name supplies the version of an application already found, or recognises one
        // that has no rule to decide.
        if (byId == null && ruleEvaluated)
        {
            return null;
        }

        return FindByName(app.Name, identity, packages) ?? byId;
    }

    /// <summary>
    /// Returns whether anything but Chocolatey still shows the application: its rule, an
    /// id, or an uninstall entry of the same name. Stricter than detection on purpose,
    /// since a wrong "absent" leads to forgetting a package.
    /// </summary>
    public static bool IsStillPresent(ApplicationModel app, BatchDetectionResult result, CatalogueIdentity identity)
    {
        BatchDetectionResult others = new BatchDetectionResult
        {
            Packages = result.Packages
                .Where(pair => pair.Value.Source != DetectionSource.Chocolatey)
                .ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.OrdinalIgnoreCase),
            RuleResults = result.RuleResults,
            WingetList = result.WingetList
        };

        return FindDetectedPackage(app, others, identity) != null ||
            FindByName(app.Name, identity, others.Packages.Values
                .Where(package => package.Source == DetectionSource.Registry)
                .ToList()) != null;
    }

    private static bool HasExactId(CatalogueIdentity identity, InstalledPackageInfo package)
    {
        return package.Source switch
        {
            DetectionSource.WinGet => IsSame(package.Id, identity.WingetId) ||
                IsSame(package.Id, identity.StoreId) ||
                identity.Aliases.Any(alias => IsSame(package.Id, alias)),
            DetectionSource.Chocolatey => IsSame(package.Id, identity.ChocolateyId),
            // An alias repeating the winget id says nothing about an AppX package.
            // A Store package name stays an AppX name even when it repeats the winget id.
            DetectionSource.AppX => identity.Aliases.Any(alias =>
                    IsSame(package.Id, alias) && !IsSame(alias, identity.WingetId)) ||
                (identity.StorePackageNames ?? []).Any(name => IsSame(package.Id, name)),
            _ => false
        };
    }

    /// <summary>
    /// Looks for the winget or Store id as a whole id in winget list output; the column
    /// after it holds the installed version.
    /// </summary>
    private static InstalledPackageInfo? FindListedId(
        ApplicationModel app,
        CatalogueIdentity identity,
        string wingetList)
    {
        if (string.IsNullOrEmpty(wingetList))
        {
            return null;
        }

        foreach (string id in GetPackageIds(identity))
        {
            Match match = MatchListedId(wingetList, id);
            if (match.Success)
            {
                string version = match.Groups["version"].Value;
                return new InstalledPackageInfo
                {
                    Id = id,
                    Name = app.Name,
                    InstalledVersion = version.Length > 0 && char.IsAsciiDigit(version[0]) ? version : string.Empty,
                    Source = DetectionSource.WinGet
                };
            }
        }

        return null;
    }

    /// <summary>
    /// The ids winget may list for an application: winget, Store, and the aliases
    /// shaped like a package id.
    /// </summary>
    internal static IEnumerable<string> GetPackageIds(CatalogueIdentity identity)
    {
        return new[] { identity.WingetId, identity.StoreId }
            .Concat(identity.Aliases.Where(alias => PackageIdPattern().IsMatch(alias)))
            .OfType<string>()
            .Where(id => id.Length > 0);
    }

    /// <summary>
    /// Returns whether winget list cut a value that may hold this id: the id is then
    /// neither listed nor absent. A stem without a dot is taken for a cut name.
    /// </summary>
    internal static bool IsTruncatedInList(string wingetList, string id)
    {
        return !MatchListedId(wingetList, id).Success &&
            CutValuePattern().Matches(wingetList)
                .Select(match => match.Groups["stem"].Value)
                .Any(stem => stem.Contains('.') && id.StartsWith(stem, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>Finds a whole id; the column after it holds the installed version.</summary>
    internal static Match MatchListedId(string wingetList, string id)
    {
        return Regex.Match(
            wingetList,
            $@"(?<!\S){Regex.Escape(id)}(?!\S)(?:[^\S\r\n]+(?<version>\S+))?",
            RegexOptions.IgnoreCase,
            ListMatchTimeout);
    }

    /// <summary>
    /// Identities of the catalogue, by application key. A file that cannot be read leaves
    /// the earlier ones and is read again at the next use.
    /// </summary>
    internal static IReadOnlyDictionary<string, CatalogueIdentity> Identities
    {
        get
        {
            lock (IdentitiesLock)
            {
                if (_identitiesStale)
                {
                    try
                    {
                        _identities = LoadIdentities(_identitiesPath ?? GetCataloguePath(new RepositoryPathService()));
                        _identitiesStale = false;
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
                    {
                        Trace.WriteLine($"Catalogue identities not read: {ex.Message}");
                    }
                }

                return _identities;
            }
        }
    }

    /// <summary>
    /// Has the identities read again at the next use, from the given repository or, when
    /// omitted, from the shipped one.
    /// </summary>
    internal static void InvalidateIdentities(IRepositoryPathService? paths = null)
    {
        lock (IdentitiesLock)
        {
            _identitiesPath = paths is null ? null : GetCataloguePath(paths);
            _identitiesStale = true;
        }
    }

    private static string GetCataloguePath(IRepositoryPathService paths) => paths.GetPath(
        WinForgePathNames.AppsDirectoryName,
        WinForgePathNames.DatabaseDirectoryName,
        WinForgePathNames.ApplicationsDatabaseFileName);

    private static bool IsSame(string value, string? expected)
    {
        return string.Equals(value, expected, StringComparison.OrdinalIgnoreCase);
    }

    private static InstalledPackageInfo? FindByName(
        string appName,
        CatalogueIdentity identity,
        IReadOnlyList<InstalledPackageInfo> packages)
    {
        HashSet<string> names = identity.Aliases
            .Prepend(appName)
            .Select(ToComparableName)
            .Where(name => name.Length > 0)
            .ToHashSet(StringComparer.Ordinal);

        // A Chocolatey entry is named after its id, which is not a product name.
        List<InstalledPackageInfo> named = packages
            .Where(package => package.Source != DetectionSource.Chocolatey)
            .ToList();

        return named.FirstOrDefault(package => names.Contains(ToComparableName(package.Name)))
            ?? named.FirstOrDefault(package => GetInstalledNameCandidates(package.Name).Any(names.Contains));
    }

    /// <summary>
    /// Lower-cases a product name and collapses its spaces.
    /// </summary>
    internal static string ToComparableName(string name)
    {
        return SpacesPattern().Replace(name, " ").Trim().ToLowerInvariant();
    }

    /// <summary>
    /// Returns the forms of an installed name that a catalogue name may equal: the name,
    /// then without its architecture, language and user suffixes, and without its version
    /// number or with fewer version components. Never applied to the catalogue name.
    /// </summary>
    internal static IReadOnlyList<string> GetInstalledNameCandidates(string name)
    {
        List<string> candidates = new List<string>();
        string current = ToComparableName(name);

        while (current.Length > 0)
        {
            candidates.Add(current);
            string shorter = QualifierGroupSuffixPattern().Replace(current, string.Empty);
            if (shorter == current)
            {
                shorter = ArchitectureSuffixPattern().Replace(current, string.Empty);
            }

            if (shorter == current)
            {
                shorter = LanguageSuffixPattern().Replace(current, string.Empty);
            }

            if (shorter == current)
            {
                Match version = VersionSuffixPattern().Match(current);
                if (version.Success)
                {
                    shorter = version.Groups["stem"].Value;
                    string prefix = shorter + version.Groups["separator"].Value;
                    string[] parts = version.Groups["version"].Value.Split('.');
                    for (int length = parts.Length - 1; length > 0; length--)
                    {
                        candidates.Add(prefix + string.Join('.', parts.Take(length)));
                    }
                }
            }

            if (shorter == current)
            {
                break;
            }

            current = shorter.TrimEnd(' ', '-');
        }

        return candidates;
    }

    private static IReadOnlyDictionary<string, CatalogueIdentity> LoadIdentities(string path)
    {
        Dictionary<string, CatalogueIdentity> identities =
            new Dictionary<string, CatalogueIdentity>(StringComparer.OrdinalIgnoreCase);
        if (!File.Exists(path))
        {
            return identities;
        }

        using JsonDocument document = JsonDocument.Parse(File.ReadAllText(path));
        if (document.RootElement.TryGetProperty("Applications", out JsonElement applications))
        {
            foreach (JsonProperty application in applications.EnumerateObject())
            {
                identities[application.Name] = CatalogueIdentity.FromJson(application.Value);
            }
        }

        return identities;
    }

    private const string ArchitectureToken = "(?:x64|x86|arm64|amd64|64[- ]?bit|32[- ]?bit)";
    private const string LanguageToken = "[a-z]{2}-[a-z]{2,4}";

    [GeneratedRegex(@"\s+")]
    private static partial Regex SpacesPattern();

    [GeneratedRegex(@"^[^\s\\.]+(\.[^\s\\.]+)+$")]
    private static partial Regex PackageIdPattern();

    [GeneratedRegex(@"(?<!\S)(?<stem>\S+?)\u2026")]
    private static partial Regex CutValuePattern();

    [GeneratedRegex(@"\s*\((?:(?:" + ArchitectureToken + "|" + LanguageToken + @"|user|edition)[\s,]*)+\)$")]
    private static partial Regex QualifierGroupSuffixPattern();

    [GeneratedRegex(@"\s+(?:-\s+)?" + ArchitectureToken + "$")]
    private static partial Regex ArchitectureSuffixPattern();

    [GeneratedRegex(@"\s+-\s+" + LanguageToken + "$")]
    private static partial Regex LanguageSuffixPattern();

    [GeneratedRegex(@"^(?<stem>.*?\S)(?<separator>\s+(?:-\s+)?(?:version\s+)?v?)(?<version>\d+(?:\.\d+)+)(?:[-+][0-9a-z.]+)?$")]
    private static partial Regex VersionSuffixPattern();
}
