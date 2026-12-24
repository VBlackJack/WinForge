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

    /// <summary>
    /// The applications measured as out of reach of a schedule, by id.
    /// </summary>
    public static async Task<IReadOnlySet<string>> ReadListedAsync(string repositoryRoot)
    {
        string path = Path.Combine(repositoryRoot, WinForgePathNames.ConfigDirectoryName, ListFileName);
        using JsonDocument document = JsonDocument.Parse(await File.ReadAllTextAsync(path));

        return document.RootElement.GetProperty("applications").EnumerateArray()
            .SelectMany(group => group.GetProperty("ids").EnumerateArray())
            .Select(id => id.GetString() ?? string.Empty)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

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
        IReadOnlySet<string> listed)
    {
        Dictionary<string, ApplicationModel> outOfReach = catalogue
            .Where(application => IsOutOfReach(application, listed))
            .ToDictionary(application => application.AppId, StringComparer.OrdinalIgnoreCase);

        return profileApplications
            .Select(application => application.AppId)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Where(outOfReach.ContainsKey)
            .Select(appId => outOfReach[appId].Name)
            .ToList();
    }
}
