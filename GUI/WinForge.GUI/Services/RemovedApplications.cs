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
using System.Security;
using System.Text.Json;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>An application WinForge offered once, as the list of removed applications tells it.</summary>
internal sealed record RemovedApplication(string Name, string Reason, string Replacement);

/// <summary>
/// Says what became of the applications a profile, a schedule, a batch or a file names
/// and the present catalogue does not hold.
/// </summary>
internal static class RemovedApplications
{
    public const string ListFileName = "removed-applications.json";
    public const int MaxNamed = 8;

    private const string DiscontinuedReason = "discontinued";
    private const string InstallerOffersReason = "installer_offers";
    private const string NotNeededReason = "not_needed";

    /// <summary>
    /// One sentence for each id the catalogue does not hold, at most <see cref="MaxNamed"/>;
    /// null when it holds them all. The list is read only in the first case.
    /// </summary>
    public static async Task<string?> DescribeMissingAsync(
        IEnumerable<string> ids,
        IEnumerable<ApplicationModel> catalogue,
        string repositoryRoot,
        ILoggingService logger)
    {
        Dictionary<string, string> names = new(StringComparer.OrdinalIgnoreCase);
        foreach (ApplicationModel application in catalogue)
        {
            names.TryAdd(application.AppId, application.Name);
        }

        // An empty catalogue was not loaded: it does not tell what is missing.
        List<string> missing = names.Count == 0
            ? []
            : ids.Distinct(StringComparer.OrdinalIgnoreCase).Where(id => !names.ContainsKey(id)).ToList();
        if (missing.Count == 0)
        {
            return null;
        }

        IReadOnlyDictionary<string, RemovedApplication> removed = await ReadAsync(repositoryRoot, logger);
        string lines = string.Join(
            Environment.NewLine,
            missing.Take(MaxNamed).Select(id => Describe(id, removed, names)));

        return missing.Count > MaxNamed
            ? string.Format(CultureInfo.CurrentCulture, Loc.RemovedApp_More, lines, missing.Count - MaxNamed)
            : lines;
    }

    /// <summary>
    /// The removed applications, by id. An absent or unreadable list gives none.
    /// </summary>
    public static async Task<IReadOnlyDictionary<string, RemovedApplication>> ReadAsync(
        string repositoryRoot,
        ILoggingService logger)
    {
        Dictionary<string, RemovedApplication> removed = new(StringComparer.OrdinalIgnoreCase);
        try
        {
            string path = Path.Join(repositoryRoot, WinForgePathNames.ConfigDirectoryName, ListFileName);
            using JsonDocument document = JsonDocument.Parse(await File.ReadAllTextAsync(path));

            foreach (JsonProperty entry in document.RootElement.GetProperty("applications").EnumerateObject())
            {
                removed[entry.Name] = new RemovedApplication(
                    Text(entry.Value, "name"), Text(entry.Value, "reason"), Text(entry.Value, "replacement"));
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException
            or ArgumentException or NotSupportedException or InvalidOperationException
            or JsonException or KeyNotFoundException)
        {
            logger.LogWarning($"Could not read the list of removed applications: {ex.Message}");
            removed.Clear();
        }

        return removed;
    }

    private static string Text(JsonElement entry, string property) =>
        entry.TryGetProperty(property, out JsonElement value) ? value.GetString() ?? string.Empty : string.Empty;

    private static string Describe(
        string id,
        IReadOnlyDictionary<string, RemovedApplication> removed,
        IReadOnlyDictionary<string, string> catalogueNames)
    {
        if (!removed.TryGetValue(id, out RemovedApplication? application))
        {
            return string.Format(CultureInfo.CurrentCulture, Loc.RemovedApp_Unknown, id, Loc.Profile_App_NotInCatalog);
        }

        string name = application.Name.Length > 0 ? application.Name : id;
        string? reason = application.Reason switch
        {
            DiscontinuedReason => Loc.RemovedApp_Reason_Discontinued,
            InstallerOffersReason => Loc.RemovedApp_Reason_InstallerOffers,
            NotNeededReason => Loc.RemovedApp_Reason_NotNeeded,
            _ => null
        };
        string sentence = reason is null
            ? string.Format(CultureInfo.CurrentCulture, Loc.RemovedApp_Sentence, name)
            : string.Format(CultureInfo.CurrentCulture, Loc.RemovedApp_SentenceWithReason, name, reason);

        // Only offered, never substituted: and only while the catalogue holds it.
        return catalogueNames.TryGetValue(application.Replacement, out string? replacement)
            ? string.Format(CultureInfo.CurrentCulture, Loc.RemovedApp_Replacement, sentence, replacement)
            : sentence;
    }
}
