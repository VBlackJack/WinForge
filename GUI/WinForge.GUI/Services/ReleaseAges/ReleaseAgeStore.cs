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

namespace WinForge.GUI.Services.ReleaseAges;

/// <summary>
/// Keeps, beside the settings, what is known about the age of the offered versions. A file
/// that is missing or cannot be read means that nothing is known.
/// </summary>
public sealed class ReleaseAgeStore
{
    private static readonly JsonSerializerOptions JsonOptions = new JsonSerializerOptions { WriteIndented = true };

    // A date outside these limits was never written by WinForge, and may not survive a change of time zone
    private static readonly DateTimeOffset EarliestPlausibleDate = new(2000, 1, 1, 0, 0, 0, TimeSpan.Zero);
    private static readonly DateTimeOffset LatestPlausibleDate = new(9000, 1, 1, 0, 0, 0, TimeSpan.Zero);

    private readonly string _filePath;
    private readonly Func<DateTimeOffset> _clock;
    private readonly ILoggingService _logger;
    private readonly object _sync = new();
    private Dictionary<string, Entry>? _entries;
    private bool _changed;

    public ReleaseAgeStore(string filePath, Func<DateTimeOffset>? clock = null, ILoggerFactory? loggerFactory = null)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(filePath);
        _filePath = filePath;
        _clock = clock ?? (() => DateTimeOffset.Now);
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<ReleaseAgeStore>();
    }

    /// <summary>The time the ages are measured with.</summary>
    public DateTimeOffset Now => _clock();

    /// <summary>Notes that a version is offered. A new one starts with nothing but the hold.</summary>
    /// <returns>Whether its release date is still to be asked for.</returns>
    public bool NoteOffered(string appId, string version)
    {
        lock (_sync)
        {
            DateTimeOffset now = Now;
            Entry? entry = Entries.GetValueOrDefault(appId);
            if (entry is null || entry.Version != version)
            {
                entry = new Entry { Version = version, FirstSeen = now, HeldSince = entry?.HeldSince };
                Set(appId, entry);
            }

            // The clock was moved back: a date ahead of it counts as now
            if (entry.FirstSeen > now || entry.HeldSince > now)
            {
                Set(appId, entry with
                {
                    FirstSeen = entry.FirstSeen > now ? now : entry.FirstSeen,
                    HeldSince = entry.HeldSince > now ? now : entry.HeldSince
                });
            }

            return !Entries[appId].Asked;
        }
    }

    /// <summary>Keeps an answer, with or without a date: it is not asked for again.</summary>
    public void SetReleaseDate(string appId, string version, DateOnly? releaseDate)
    {
        lock (_sync)
        {
            if (Entries.GetValueOrDefault(appId) is Entry entry && entry.Version == version)
            {
                Set(appId, entry with { ReleaseDate = releaseDate, Asked = true });
            }
        }
    }

    /// <summary>
    /// What is known about this very version, or null. Both moments count from the start of
    /// their local day, so that the date a row announces is the day the version is offered.
    /// </summary>
    public VersionAge? Find(string appId, string version)
    {
        lock (_sync)
        {
            return Entries.GetValueOrDefault(appId) is Entry entry && entry.Version == version
                ? new VersionAge(entry.ReleaseDate, StartOfDay(entry.FirstSeen), HeldSince(entry))
                : null;
        }
    }

    /// <summary>
    /// The age of a version nothing is recorded about: first seen now, with the hold of the
    /// application. It is not stored, as two lists may show two different versions.
    /// </summary>
    public VersionAge AssumeFirstSeenNow(string appId)
    {
        lock (_sync)
        {
            Entry? entry = Entries.GetValueOrDefault(appId);
            return new VersionAge(null, StartOfDay(Now), entry is null ? null : HeldSince(entry));
        }
    }

    /// <summary>
    /// Records when the application began to be held back, once. Only the entry of the held
    /// version is written: another one says nothing about it.
    /// </summary>
    public void NoteHeld(string appId, string version)
    {
        lock (_sync)
        {
            if (Entries.GetValueOrDefault(appId) is { HeldSince: null } entry && entry.Version == version)
            {
                Set(appId, entry with { HeldSince = Now });
            }
        }
    }

    /// <summary>Ends the hold of one application: nothing is being held back any more.</summary>
    public void ClearHold(string appId)
    {
        lock (_sync)
        {
            if (Entries.GetValueOrDefault(appId) is { HeldSince: not null } entry)
            {
                Set(appId, entry with { HeldSince = null });
            }
        }
    }

    public void Forget(string appId)
    {
        lock (_sync)
        {
            _changed |= Entries.Remove(appId);
        }
    }

    /// <summary>Forgets an application once its installed version reached the offered one.</summary>
    public void ForgetIfReached(string appId, string installedVersion)
    {
        lock (_sync)
        {
            if (Entries.GetValueOrDefault(appId) is Entry entry
                && UpdateHoldPolicy.IsReached(new IgnoredUpdate(appId, entry.Version), installedVersion))
            {
                _changed |= Entries.Remove(appId);
            }
        }
    }

    /// <summary>Ends every hold: nothing is being held back any more.</summary>
    public void ClearHolds()
    {
        lock (_sync)
        {
            foreach (string appId in Entries.Where(pair => pair.Value.HeldSince is not null).Select(pair => pair.Key).ToList())
            {
                Set(appId, Entries[appId] with { HeldSince = null });
            }
        }
    }

    /// <summary>Writes what changed; the file is replaced only once it is complete.</summary>
    public void Save()
    {
        lock (_sync)
        {
            if (!_changed)
            {
                return;
            }

            string temporaryPath = _filePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                if (Path.GetDirectoryName(_filePath) is { Length: > 0 } directory)
                {
                    Directory.CreateDirectory(directory);
                }

                File.WriteAllText(temporaryPath, JsonSerializer.Serialize(Entries, JsonOptions));
                File.Move(temporaryPath, _filePath, overwrite: true);
                _changed = false;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                _logger.LogWarning($"Failed to save the release ages: {ex.Message}");
            }
            finally
            {
                if (File.Exists(temporaryPath))
                {
                    File.Delete(temporaryPath);
                }
            }
        }
    }

    private Dictionary<string, Entry> Entries => _entries ??= Read();

    private DateTimeOffset StartOfDay(DateTimeOffset moment)
    {
        TimeSpan offset = Now.Offset;
        return new DateTimeOffset(moment.ToOffset(offset).Date, offset);
    }

    private DateTimeOffset? HeldSince(Entry entry) =>
        entry.HeldSince is DateTimeOffset since ? StartOfDay(since) : null;

    private static bool IsPlausible(DateTimeOffset moment) =>
        moment >= EarliestPlausibleDate && moment <= LatestPlausibleDate;

    private void Set(string appId, Entry entry)
    {
        Entries[appId] = entry;
        _changed = true;
    }

    private Dictionary<string, Entry> Read()
    {
        Dictionary<string, Entry> entries = new(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (File.Exists(_filePath))
            {
                Dictionary<string, Entry?>? read =
                    JsonSerializer.Deserialize<Dictionary<string, Entry?>>(File.ReadAllText(_filePath), JsonOptions);
                foreach ((string appId, Entry? entry) in read ?? [])
                {
                    // A missing first sight reads as year 1
                    if (!string.IsNullOrWhiteSpace(appId)
                        && !string.IsNullOrWhiteSpace(entry?.Version)
                        && IsPlausible(entry.FirstSeen)
                        && (entry.HeldSince is not DateTimeOffset since || IsPlausible(since)))
                    {
                        entries.TryAdd(appId, entry);
                    }
                }
            }
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            _logger.LogWarning($"The release ages could not be read: {ex.Message}");
        }

        return entries;
    }

    private sealed record Entry
    {
        public string Version { get; init; } = string.Empty;

        public DateTimeOffset FirstSeen { get; init; }

        public DateOnly? ReleaseDate { get; init; }

        /// <summary>Whether winget answered for this version, with or without a date.</summary>
        public bool Asked { get; init; }

        public DateTimeOffset? HeldSince { get; init; }
    }
}
