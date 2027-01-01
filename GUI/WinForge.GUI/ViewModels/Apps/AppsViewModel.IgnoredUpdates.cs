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

using System.Collections.Specialized;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    private readonly IgnoredUpdateStore _ignoredUpdates;

    // How many times a choice changed, to know whether one did during an operation
    private int _ignoredChoiceChanges;

    /// <summary>Says how many updates are held, ignored and too recent apart; empty when none is.</summary>
    [ObservableProperty]
    private string _heldUpdatesNotice = string.Empty;

    private void TrackShownApplications(object? sender, NotifyCollectionChangedEventArgs e)
    {
        foreach (ApplicationModel app in e.NewItems?.OfType<ApplicationModel>() ?? [])
        {
            _ignoredUpdates.Track(app);
        }
    }

    private void OnIgnoredUpdatesChanged(object? sender, EventArgs e)
    {
        _ignoredChoiceChanges++;
        RecountUpdates();
        ApplyFilter();
    }

    private void RecountUpdates()
    {
        UpdatesAvailableCount = _allApplications.Count(InstalledState.IsUpdatable);
        RecountHeldUpdates();
    }

    /// <summary>
    /// Notes, before an update or a removal, whether every target is counted. The function
    /// returned takes the finished ones off the count afterwards, or counts the rows again when
    /// taking off would be wrong: a held update was never counted, and a choice may change meanwhile.
    /// </summary>
    private Action<int> CountBeforeUpdate(IReadOnlyCollection<ApplicationModel> targets)
    {
        bool allCounted = targets.All(InstalledState.IsUpdatable);
        int choiceChanges = _ignoredChoiceChanges;
        return updated =>
        {
            if (allCounted && choiceChanges == _ignoredChoiceChanges)
            {
                UpdatesAvailableCount = Math.Max(0, UpdatesAvailableCount - updated);
                RecountHeldUpdates();
            }
            else
            {
                RecountUpdates();
            }
        };
    }

    /// <summary>Called when the page is shown again: a delay may have ended without a scan.</summary>
    public void RefreshHeldUpdates() => _ignoredUpdates.Reevaluate();

    // A hidden update is never silent
    private void RecountHeldUpdates()
    {
        int ignored = _allApplications.Count(app => app.ShowsHeldUpdate && app.IsUpdateIgnored);
        int tooRecent = _allApplications.Count(app => app.ShowsHeldUpdate) - ignored;
        string ignoredText = CountText(Resources.Resources.Apps_HeldUpdatesCount, ignored);
        string tooRecentText = CountText(Resources.Resources.Apps_TooRecentUpdatesCount, tooRecent);
        HeldUpdatesNotice = ignoredText.Length > 0 && tooRecentText.Length > 0
            ? string.Format(CultureInfo.CurrentCulture, Resources.Resources.Apps_HeldUpdatesBoth, ignoredText, tooRecentText)
            : ignoredText + tooRecentText;
    }

    private static string CountText(string format, int count) =>
        count == 0 ? string.Empty : string.Format(CultureInfo.CurrentCulture, format, count);

    [RelayCommand]
    private void IgnoreVersion(ApplicationModel? app)
    {
        if (app is { CanIgnoreUpdate: true } && !string.IsNullOrWhiteSpace(app.AvailableVersion))
        {
            ShowSaveResult(_ignoredUpdates.Ignore(app.AppId, app.AvailableVersion));
        }
    }

    [RelayCommand]
    private void IgnoreAllVersions(ApplicationModel? app)
    {
        if (app is { CanIgnoreUpdate: true })
        {
            ShowSaveResult(_ignoredUpdates.Ignore(app.AppId, UpdateHoldPolicy.AllVersions));
        }
    }

    [RelayCommand]
    private void StopIgnoringUpdates(ApplicationModel? app)
    {
        if (app is { IsUpdateIgnored: true })
        {
            ShowSaveResult(_ignoredUpdates.StopIgnoring(app.AppId));
        }
    }

    private void ShowSaveResult(bool saved)
    {
        if (!saved)
        {
            ErrorMessage = Resources.Resources.Settings_SaveFailed;
        }
    }
}
