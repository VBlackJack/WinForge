/*
 * Copyright 2027 Julien Bombled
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

using WinForge.GUI.Models;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services.Coordinators.Internal;

/// <summary>What the row of a batch answer says of an application.</summary>
internal enum BatchRowOutcome
{
    /// <summary>One side has no version that can be compared.</summary>
    NoComparableVersion,

    /// <summary>The offered version is not newer than the installed one.</summary>
    NotNewer,

    /// <summary>The application was marked as having an update.</summary>
    Newer
}

/// <summary>
/// Reads the rows of a batch update answer for the scan and update coordinators.
/// </summary>
internal static class BatchUpdateRows
{
    // What winget puts at the end of a value it cut.
    private const char CutValueMarker = '\u2026';

    /// <summary>Indexes the rows by id; the first of two rows with one id wins.</summary>
    public static Dictionary<string, UpdateInfo> IndexById(IReadOnlyList<UpdateInfo> updates, ILoggingService logger)
    {
        Dictionary<string, UpdateInfo> byId = new Dictionary<string, UpdateInfo>(StringComparer.OrdinalIgnoreCase);
        foreach (IGrouping<string, UpdateInfo> rows in updates.GroupBy(update => update.Id, StringComparer.OrdinalIgnoreCase))
        {
            byId.Add(rows.Key, rows.First());
            foreach (UpdateInfo duplicate in rows.Skip(1))
            {
                logger.LogWarning($"Duplicate update id ignored: {duplicate.Id}");
            }
        }

        return byId;
    }

    /// <summary>The row of an application: its own id first, then the id the update command targets.</summary>
    public static UpdateInfo? Find(
        ApplicationModel app,
        IReadOnlyDictionary<string, UpdateInfo> byId,
        IReadOnlyList<UpdateInfo> updates) =>
        byId.TryGetValue(app.AppId, out UpdateInfo? direct)
            ? direct
            : updates.FirstOrDefault(update => IsMatch(app, update));

    /// <summary>Whether a cut id of the answer may designate the application.</summary>
    public static bool MayBeCut(ApplicationModel app, IReadOnlyList<UpdateInfo> updates)
    {
        string? target = PackageMatcher.Identities.GetValueOrDefault(app.AppId)?.WingetId;
        return !string.IsNullOrEmpty(target) && updates.Any(update => IsCutForm(update.Id, target));
    }

    /// <summary>
    /// Applies a row. A text without digits, such as "Installed", is no version and is never
    /// compared: the version of the other side replaces it, when it has one.
    /// </summary>
    /// <param name="app">The application to mark.</param>
    /// <param name="row">Its row in the batch answer.</param>
    /// <param name="rowVersionWins">Whether the row is newer knowledge than the application's version.</param>
    public static BatchRowOutcome Apply(ApplicationModel app, UpdateInfo row, bool rowVersionWins)
    {
        string preferred = rowVersionWins ? row.CurrentVersion : app.CurrentVersion;
        string currentVersion = VersionServiceImpl.IsVersion(preferred)
            ? preferred
            : rowVersionWins ? app.CurrentVersion : row.CurrentVersion;
        if (!VersionServiceImpl.IsVersion(currentVersion))
        {
            return BatchRowOutcome.NoComparableVersion;
        }

        app.CurrentVersion = currentVersion;
        if (!VersionServiceImpl.IsVersion(row.NewVersion))
        {
            return BatchRowOutcome.NoComparableVersion;
        }

        if (VersionServiceImpl.CompareVersions(currentVersion, row.NewVersion) >= 0)
        {
            return BatchRowOutcome.NotNewer;
        }

        app.Status = ApplicationStatus.UpdateAvailable;
        app.AvailableVersion = row.NewVersion;
        app.StatusMessage = Resources.Resources.Status_UpdateAvailable;
        return BatchRowOutcome.Newer;
    }

    // An update concerns an application only when it names the id the update command
    // targets: never a part of an id or of a name, nor another edition.
    private static bool IsMatch(ApplicationModel app, UpdateInfo update)
    {
        CatalogueIdentity? identity = PackageMatcher.Identities.GetValueOrDefault(app.AppId);
        string? target = string.Equals(update.Source, UpdateSourcePolicy.SourceChocolatey, StringComparison.OrdinalIgnoreCase)
            ? identity?.ChocolateyId
            : identity?.WingetId;

        return string.Equals(update.Id, target, StringComparison.OrdinalIgnoreCase);
    }

    private static bool IsCutForm(string listedId, string id) =>
        listedId.EndsWith(CutValueMarker) &&
        id.StartsWith(listedId.TrimEnd(CutValueMarker), StringComparison.OrdinalIgnoreCase);
}
