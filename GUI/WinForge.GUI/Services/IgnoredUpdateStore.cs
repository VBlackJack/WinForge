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

using System.ComponentModel;
using System.Runtime.CompilerServices;
using WinForge.GUI.Models;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.ReleaseAges;

namespace WinForge.GUI.Services;

/// <summary>
/// Keeps the ignored updates in the settings, and the held marker of every application it
/// tracks, whether the update is ignored or too recent. The marker follows the application
/// itself, so that no scan or operation has to remember to set it.
/// </summary>
public sealed class IgnoredUpdateStore
{
    private readonly IAppSettingsService _settingsService;
    private readonly ILoggingService _logger;
    private readonly ReleaseAgeCheck? _releaseAges;
    private readonly object _sync = new();

    // Weak: a list that is dropped must not be kept alive by this long-lived store
    private readonly ConditionalWeakTable<ApplicationModel, object> _tracked = new();

    // Replaced, never changed: background scans read it
    private volatile IReadOnlyDictionary<string, string>? _entries;

    public IgnoredUpdateStore(
        IAppSettingsService settingsService,
        ILoggerFactory? loggerFactory = null,
        ReleaseAgeCheck? releaseAges = null)
    {
        _releaseAges = releaseAges;
        _settingsService = settingsService ?? throw new ArgumentNullException(nameof(settingsService));
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<IgnoredUpdateStore>();
    }

    /// <summary>Raised after a choice of the user, once the markers are up to date.</summary>
    public event EventHandler? Changed;

    /// <summary>Ignored version by application identifier.</summary>
    public IReadOnlyDictionary<string, string> Entries => _entries ??= Read(_settingsService.LoadSettings());

    // Without anywhere to keep the ages there is no delay
    private int DelayDays => _releaseAges is null
        ? 0
        : UpdateHoldPolicy.ClampDelayDays(_settingsService.LoadSettings().UpdateDelayDays);

    /// <summary>
    /// Part of a scan, before its counts: learns the age of the offered versions and marks
    /// the recent ones. Does nothing while the delay is off.
    /// </summary>
    /// <param name="scanned">The applications the scan read.</param>
    /// <param name="isConclusive">Whether the scan is sure of what it read for an application.</param>
    /// <param name="cancellationToken">The token of the scan.</param>
    public async Task CheckReleaseAgesAsync(
        IReadOnlyCollection<ApplicationModel> scanned,
        Func<ApplicationModel, bool> isConclusive,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(scanned);
        ArgumentNullException.ThrowIfNull(isConclusive);
        if (_releaseAges is null || DelayDays == 0)
        {
            return;
        }

        List<(string AppId, string Version)> offered = [];
        foreach (ApplicationModel application in scanned)
        {
            if (!InstalledState.HasUpdate(application) || string.IsNullOrEmpty(application.AvailableVersion))
            {
                // No update any more: nothing to remember, and the hold starts over
                if (isConclusive(application))
                {
                    _releaseAges.Ages.Forget(application.AppId);
                }
            }
            else if (UpdateHoldPolicy.Evaluate(
                application.AppId,
                application.AvailableVersion,
                application.CurrentVersion,
                EntryFor(application.AppId)) == UpdateHoldReason.None)
            {
                offered.Add((application.AppId, application.AvailableVersion));
            }
        }

        try
        {
            await _releaseAges.RunAsync(offered, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            ApplyAll();
        }
    }

    /// <summary>Sets the marker of an application now, and again whenever it changes.</summary>
    public void Track(ApplicationModel application)
    {
        ArgumentNullException.ThrowIfNull(application);
        if (_tracked.TryAdd(application, application))
        {
            application.PropertyChanged += OnApplicationChanged;
        }

        Apply(application);
        _releaseAges?.Ages.Save();
    }

    /// <summary>Ignores a version, or every version. False when it could not be saved.</summary>
    public bool Ignore(string appId, string version)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(appId);
        ArgumentException.ThrowIfNullOrWhiteSpace(version);
        bool saved = Replace(entries => entries[appId] = version);
        Publish();
        return saved;
    }

    /// <summary>Offers the updates of an application again. False when it could not be saved.</summary>
    public bool StopIgnoring(string appId)
    {
        bool saved = Replace(entries => entries.Remove(appId));
        Publish();
        return saved;
    }

    /// <summary>Takes over settings that were just read, imported or reset.</summary>
    public void Reload(AppSettings settings)
    {
        _entries = Read(settings);
        Publish();
    }

    // Entries are filtered one by one: a bad one must not cost the others
    private static Dictionary<string, string> Read(AppSettings? settings)
    {
        Dictionary<string, string> entries = new(StringComparer.OrdinalIgnoreCase);
        foreach ((string id, string? version) in settings?.IgnoredUpdates ?? [])
        {
            if (!string.IsNullOrWhiteSpace(id) && !string.IsNullOrWhiteSpace(version))
            {
                entries.TryAdd(id, version);
            }
        }

        return entries;
    }

    private bool Replace(Action<Dictionary<string, string>> change)
    {
        lock (_sync)
        {
            AppSettings settings = _settingsService.LoadSettings();
            Dictionary<string, string> entries = Read(settings);
            change(entries);
            settings.IgnoredUpdates = entries;
            _entries = entries;
            bool saved = _settingsService.SaveSettings(settings);
            if (!saved)
            {
                _logger.LogWarning("Failed to save the ignored updates");
            }

            return saved;
        }
    }

    /// <summary>
    /// Reads the markers again: a date can pass without any scan. Raises Changed only when
    /// one moved, so that the counts follow.
    /// </summary>
    public void Reevaluate()
    {
        bool moved = false;
        foreach (KeyValuePair<ApplicationModel, object> tracked in _tracked)
        {
            ApplicationModel application = tracked.Key;
            (UpdateHoldReason, DateOnly?) before = (application.UpdateHold, application.OfferedFrom);
            Apply(application);
            moved |= before != (application.UpdateHold, application.OfferedFrom);
        }

        _releaseAges?.Ages.Save();
        if (moved)
        {
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }

    private void Publish()
    {
        // Turning the delay off ends every hold, so that turning it on again starts afresh
        if (DelayDays == 0)
        {
            _releaseAges?.Ages.ClearHolds();
        }

        ApplyAll();
        Changed?.Invoke(this, EventArgs.Empty);
    }

    private void ApplyAll()
    {
        foreach (KeyValuePair<ApplicationModel, object> tracked in _tracked)
        {
            Apply(tracked.Key);
        }

        _releaseAges?.Ages.Save();
    }

    private IgnoredUpdate? EntryFor(string appId) => Entries.TryGetValue(appId, out string? version)
        ? new IgnoredUpdate(appId, version)
        : null;

    private void Apply(ApplicationModel application)
    {
        IgnoredUpdate? entry = EntryFor(application.AppId);
        if (entry is not null && UpdateHoldPolicy.IsReached(entry, application.CurrentVersion))
        {
            // Nothing that was held changes, so nothing is published: this also runs on scan threads
            Replace(entries => entries.Remove(entry.AppId));
            entry = null;
        }

        int delayDays = DelayDays;
        VersionAge? age = null;
        DateTimeOffset now = default;
        if (_releaseAges is ReleaseAgeCheck releaseAges)
        {
            releaseAges.Ages.ForgetIfReached(application.AppId, application.CurrentVersion);
            if (delayDays > 0)
            {
                now = releaseAges.Ages.Now;
                age = releaseAges.Ages.Find(application.AppId, application.AvailableVersion);
                // A newer version nothing is recorded about waits too, until a scan reads its age
                if (age is null && OffersNewVersion(application))
                {
                    age = releaseAges.Ages.AssumeFirstSeenNow(application.AppId);
                }
            }
        }

        UpdateHoldReason reason = UpdateHoldPolicy.Evaluate(
            application.AppId,
            application.AvailableVersion,
            application.CurrentVersion,
            entry,
            age,
            delayDays,
            now);
        if (reason == UpdateHoldReason.TooRecent)
        {
            _releaseAges!.Ages.NoteHeld(application.AppId, application.AvailableVersion);
            application.OfferedFrom = DateOnly.FromDateTime(UpdateHoldPolicy.OfferedFrom(age!, delayDays, now));
        }
        else
        {
            application.OfferedFrom = null;
            // Days during which the update was ignored, or mature and left aside, are not days
            // of hold. A version offered only because of the longest hold keeps it.
            if (reason != UpdateHoldReason.None
                || (age is not null && UpdateHoldPolicy.IsOldEnough(age, delayDays, now)))
            {
                _releaseAges?.Ages.ClearHold(application.AppId);
            }
        }

        application.UpdateHold = reason;
    }

    private static bool OffersNewVersion(ApplicationModel application) =>
        !string.IsNullOrEmpty(application.AvailableVersion)
        && !UpdateHoldPolicy.IsReached(
            new IgnoredUpdate(application.AppId, application.AvailableVersion),
            application.CurrentVersion);

    private void OnApplicationChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ApplicationModel.AppId)
            or nameof(ApplicationModel.AvailableVersion)
            or nameof(ApplicationModel.CurrentVersion)
            && sender is ApplicationModel application)
        {
            Apply(application);
            _releaseAges?.Ages.Save();
        }
    }
}
