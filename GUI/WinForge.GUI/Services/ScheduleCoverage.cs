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
using System.Text.Json;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;

namespace WinForge.GUI.Services;

/// <summary>
/// Which applications of a profile a scheduled deployment, run by SYSTEM, cannot install.
/// </summary>
internal static class ScheduleCoverage
{
    public const string ListFileName = "schedule-unsupported-apps.json";

    // The names ApplicationModel.Sources is made of
    private const string SourceSeparator = ", ";
    private const string StoreSource = "Store";
    private const string ChocolateySource = "Chocolatey";
    private const string DirectSource = "Direct";
    private const string WingetSource = "Winget";

    // Names of the file that differ from those of ApplicationModel.Sources
    private const string OneAccountKey = "oneAccountSources";
    private const string DirectDownloadKey = "DirectDownload";

    /// <summary>
    /// The applications measured as out of reach of a schedule, by id.
    /// </summary>
    public static async Task<IReadOnlySet<string>> ReadListedAsync(string repositoryRoot)
    {
        string path = Path.Join(repositoryRoot, WinForgePathNames.ConfigDirectoryName, ListFileName);
        using JsonDocument document = JsonDocument.Parse(await File.ReadAllTextAsync(path));

        return document.RootElement.GetProperty("applications").EnumerateArray()
            .SelectMany(group => group.GetProperty("ids").EnumerateArray())
            .Select(id => id.GetString() ?? string.Empty)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>
    /// The applications whose other sources a schedule leaves out, because they install for
    /// one account only, and that WinGet cannot install for all users either. An absent or
    /// malformed key gives none.
    /// </summary>
    public static async Task<OneAccountSources> ReadOneAccountAsync(string repositoryRoot)
    {
        string path = Path.Join(repositoryRoot, WinForgePathNames.ConfigDirectoryName, ListFileName);
        using JsonDocument document = JsonDocument.Parse(await File.ReadAllTextAsync(path));

        if (document.RootElement.ValueKind != JsonValueKind.Object ||
            !document.RootElement.TryGetProperty(OneAccountKey, out JsonElement key) ||
            key.ValueKind != JsonValueKind.Object ||
            Texts(key, "sources") is not { } sources ||
            Texts(key, "outOfReach") is not { } outOfReach)
        {
            return OneAccountSources.None;
        }

        return new OneAccountSources(
            sources.Select(source => source == DirectDownloadKey ? DirectSource : source)
                .ToHashSet(StringComparer.OrdinalIgnoreCase),
            outOfReach.ToHashSet(StringComparer.OrdinalIgnoreCase));
    }

    private static List<string>? Texts(JsonElement key, string property) =>
        key.TryGetProperty(property, out JsonElement values) &&
        values.ValueKind == JsonValueKind.Array &&
        values.EnumerateArray().All(value => value.ValueKind == JsonValueKind.String)
            ? values.EnumerateArray().Select(value => value.GetString()!).ToList()
            : null;

    // A source added by the user, that a schedule does not leave out, may install it
    private static bool HasOnlyOneAccountSources(ApplicationModel application, OneAccountSources oneAccount) =>
        oneAccount.OutOfReach.Contains(application.AppId) &&
        (application.Sources ?? string.Empty)
            .Split(SourceSeparator, StringSplitOptions.RemoveEmptyEntries)
            .All(source => source is WingetSource or StoreSource || oneAccount.LeftOut.Contains(source));

    /// <summary>
    /// Whether the catalogue entry is offered by the Store only, or is listed and still has
    /// neither a Chocolatey source nor a direct download.
    /// </summary>
    public static bool IsOutOfReach(ApplicationModel application, IReadOnlySet<string> listed)
    {
        string[] sources = (application.Sources ?? string.Empty)
            .Split(SourceSeparator, StringSplitOptions.RemoveEmptyEntries);

        return sources is [StoreSource]
            || (listed.Contains(application.AppId)
                && !sources.Contains(ChocolateySource)
                && !sources.Contains(DirectSource));
    }

    /// <summary>
    /// The names of the applications of the profile that are out of reach, in its order.
    /// </summary>
    public static IReadOnlyList<string> NamesOutOfReach(
        IEnumerable<ApplicationModel> profileApplications,
        IEnumerable<ApplicationModel> catalogue,
        IReadOnlySet<string> listed,
        OneAccountSources? oneAccount = null)
    {
        Dictionary<string, ApplicationModel> outOfReach = catalogue
            .Where(application => IsOutOfReach(application, listed)
                || HasOnlyOneAccountSources(application, oneAccount ?? OneAccountSources.None))
            .ToDictionary(application => application.AppId, StringComparer.OrdinalIgnoreCase);

        return profileApplications
            .Select(application => application.AppId)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(outOfReach.ContainsKey)
            .Select(appId => outOfReach[appId].Name)
            .ToList();
    }
}

/// <summary>The "oneAccountSources" key: sources a schedule leaves out, and who has no other.</summary>
internal sealed record OneAccountSources(IReadOnlySet<string> LeftOut, IReadOnlySet<string> OutOfReach)
{
    public static OneAccountSources None { get; } = new(new HashSet<string>(), new HashSet<string>());
}
