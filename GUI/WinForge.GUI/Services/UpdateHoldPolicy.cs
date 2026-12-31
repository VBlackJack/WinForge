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

using WinForge.GUI.Models;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services;

/// <summary>What the user chose to ignore for one application.</summary>
/// <param name="AppId">Catalogue identifier, compared without case.</param>
/// <param name="Version">The ignored version, or <see cref="UpdateHoldPolicy.AllVersions"/>.</param>
public sealed record IgnoredUpdate(string AppId, string Version);

/// <summary>What is known about the age of the offered version of one application.</summary>
/// <param name="ReleaseDate">The date WinGet gives, when it gives one.</param>
/// <param name="FirstSeen">When WinForge first saw the version offered.</param>
/// <param name="HeldSince">When WinForge began holding the application back, across versions.</param>
public sealed record VersionAge(DateOnly? ReleaseDate, DateTimeOffset FirstSeen, DateTimeOffset? HeldSince);

/// <summary>
/// The only place that decides whether an update is held.
/// </summary>
public static class UpdateHoldPolicy
{
    /// <summary>Stored in the place of a version when every version is ignored.</summary>
    public const string AllVersions = "*";

    /// <summary>The longest delay for new versions, in days.</summary>
    public const int MaximumDelayDays = 90;

    // An application that releases often is offered once held this many delays in total
    private const double LongestHoldInDelays = 2;

    /// <summary>A delay as it is read: a file may hold any number.</summary>
    public static int ClampDelayDays(int days) => Math.Clamp(days, 0, MaximumDelayDays);

    /// <summary>
    /// The one reason an update is held for. An ignored update keeps its own reason.
    /// </summary>
    public static UpdateHoldReason Evaluate(
        string appId,
        string offeredVersion,
        string installedVersion,
        IgnoredUpdate? entry,
        VersionAge? age = null,
        int delayDays = 0,
        DateTimeOffset now = default)
    {
        UpdateHoldReason ignored = EvaluateIgnored(appId, offeredVersion, installedVersion, entry);
        if (ignored != UpdateHoldReason.None || age is null || ClampDelayDays(delayDays) == 0)
        {
            return ignored;
        }

        return now.DateTime < OfferedFrom(age, delayDays, now) ? UpdateHoldReason.TooRecent : UpdateHoldReason.None;
    }

    /// <summary>
    /// The local time from which a version is offered: once it is as old as the delay, or
    /// once the application has been held twice the delay, whichever comes first. A date
    /// ahead of the clock counts as now.
    /// </summary>
    public static DateTime OfferedFrom(VersionAge age, int delayDays, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(age);
        int days = ClampDelayDays(delayDays);
        DateTime present = now.DateTime;

        DateTime heldSince = age.HeldSince is DateTimeOffset since
            ? Earliest(since.ToOffset(now.Offset).DateTime, present)
            : present;

        return Earliest(MatureFrom(age, days, now), heldSince.AddDays(days * LongestHoldInDelays));
    }

    /// <summary>Whether a version is as old as the delay by its own age, whatever the hold.</summary>
    public static bool IsOldEnough(VersionAge age, int delayDays, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(age);
        return now.DateTime >= MatureFrom(age, ClampDelayDays(delayDays), now);
    }

    private static DateTime MatureFrom(VersionAge age, int days, DateTimeOffset now)
    {
        DateTime published = age.ReleaseDate is DateOnly date
            ? date.ToDateTime(TimeOnly.MinValue)
            : age.FirstSeen.ToOffset(now.Offset).DateTime;
        return Earliest(published, now.DateTime).AddDays(days);
    }

    private static DateTime Earliest(DateTime first, DateTime second) => first <= second ? first : second;

    private static UpdateHoldReason EvaluateIgnored(
        string appId,
        string offeredVersion,
        string installedVersion,
        IgnoredUpdate? entry)
    {
        if (entry is null || !string.Equals(entry.AppId, appId, StringComparison.OrdinalIgnoreCase))
        {
            return UpdateHoldReason.None;
        }

        if (entry.Version == AllVersions)
        {
            return UpdateHoldReason.IgnoredAllVersions;
        }

        if (IsReached(entry, installedVersion))
        {
            return UpdateHoldReason.None;
        }

        // Without two versions there is no order: only the same text is the same update.
        bool held = VersionServiceImpl.IsVersion(offeredVersion) && VersionServiceImpl.IsVersion(entry.Version)
            ? VersionServiceImpl.CompareVersions(offeredVersion, entry.Version) <= 0
            : string.Equals(offeredVersion, entry.Version, StringComparison.Ordinal);
        return held ? UpdateHoldReason.IgnoredVersion : UpdateHoldReason.None;
    }

    /// <summary>
    /// Whether the installed version has reached the ignored one, which makes the entry
    /// useless. Ignoring every version never expires.
    /// </summary>
    public static bool IsReached(IgnoredUpdate entry, string installedVersion)
    {
        if (entry.Version == AllVersions)
        {
            return false;
        }

        return VersionServiceImpl.IsVersion(installedVersion) && VersionServiceImpl.IsVersion(entry.Version)
            ? VersionServiceImpl.CompareVersions(installedVersion, entry.Version) >= 0
            : string.Equals(installedVersion, entry.Version, StringComparison.Ordinal);
    }
}
