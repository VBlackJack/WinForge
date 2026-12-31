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

using System.Collections.ObjectModel;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services;

namespace WinForge.GUI.ViewModels;

/// <summary>One ignored update as the settings page lists it.</summary>
/// <param name="AppId">Catalogue identifier.</param>
/// <param name="Name">Application name, or the identifier once it left the catalogue.</param>
/// <param name="VersionText">The ignored version, or that all are.</param>
public sealed record IgnoredUpdateItem(string AppId, string Name, string VersionText)
{
    /// <summary>Accessible name of the button: each row has its own.</summary>
    public string StopActionName => string.Format(
        CultureInfo.CurrentCulture, Resources.Resources.Settings_IgnoredUpdates_StopName, Name);
}

public partial class SettingsViewModel
{
    private readonly IgnoredUpdateStore _ignoredUpdates;
    private Dictionary<string, string> _catalogueNames = new(StringComparer.OrdinalIgnoreCase);

    // The catalogue is not read for a page never shown
    private bool _ignoredUpdatesShown;

    /// <summary>The ignored updates, by application name.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasNoIgnoredUpdates))]
    private ObservableCollection<IgnoredUpdateItem> _ignoredUpdateItems = [];

    /// <summary>Whether the list has nothing to show.</summary>
    public bool HasNoIgnoredUpdates => IgnoredUpdateItems.Count == 0;

    /// <summary>
    /// Called when the page is shown again: an entry whose version was installed is dropped
    /// by a scan, which announces nothing.
    /// </summary>
    public Task RefreshIgnoredUpdatesAsync() => LoadIgnoredUpdatesAsync();

    private async Task LoadIgnoredUpdatesAsync()
    {
        _ignoredUpdatesShown = true;
        // The catalogue is read only to name what is listed
        if (_ignoredUpdates.Entries.Count > 0)
        {
            try
            {
                Dictionary<string, string> names = new(StringComparer.OrdinalIgnoreCase);
                foreach (ApplicationModel application in await _powerShellBridge.GetAllApplicationsAsync())
                {
                    names.TryAdd(application.AppId, application.Name);
                }

                _catalogueNames = names;
            }
            catch (Exception ex)
            {
                // The identifiers stand in: the choices can still be undone
                _logger.LogWarning($"The names of the ignored updates could not be read: {ex.Message}");
            }
        }

        ShowIgnoredUpdates();
    }

    private void OnIgnoredUpdatesChanged(object? sender, EventArgs e)
    {
        if (_ignoredUpdatesShown && _ignoredUpdates.Entries.Keys.Any(id => !_catalogueNames.ContainsKey(id)))
        {
            LoadIgnoredUpdatesAsync().SafeFireAndForget();
        }
        else
        {
            ShowIgnoredUpdates();
        }
    }

    private void ShowIgnoredUpdates()
    {
        IgnoredUpdateItems = new ObservableCollection<IgnoredUpdateItem>(_ignoredUpdates.Entries
            .Select(entry => new IgnoredUpdateItem(
                entry.Key,
                _catalogueNames.GetValueOrDefault(entry.Key, entry.Key),
                entry.Value == UpdateHoldPolicy.AllVersions
                    ? Resources.Resources.Settings_IgnoredUpdates_AllVersions
                    : entry.Value))
            .OrderBy(item => item.Name, StringComparer.CurrentCultureIgnoreCase));
    }

    [RelayCommand]
    private void StopIgnoring(IgnoredUpdateItem? item)
    {
        if (item is not null && !_ignoredUpdates.StopIgnoring(item.AppId))
        {
            StatusMessage = Resources.Resources.Settings_SaveFailed;
        }
    }
}
