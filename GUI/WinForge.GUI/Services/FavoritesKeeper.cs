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
using System.Collections.Specialized;
using System.ComponentModel;
using WinForge.GUI.Models;

namespace WinForge.GUI.Services;

/// <summary>
/// Restores the favourites when the application list is filled, and saves every change.
/// </summary>
public sealed class FavoritesKeeper : IDisposable
{
    private readonly IAppSettingsService _settingsService;
    private readonly ObservableCollection<ApplicationModel> _applications;
    private readonly Action _restored;
    private readonly HashSet<ApplicationModel> _watched = [];
    private readonly ILoggingService _logger;

    // Read once for a list: reading per application is slow when the file is locked
    private List<string>? _saved;

    public FavoritesKeeper(
        IAppSettingsService settingsService,
        ObservableCollection<ApplicationModel> applications,
        Action? restored = null,
        ILoggerFactory? loggerFactory = null)
    {
        _settingsService = settingsService ?? throw new ArgumentNullException(nameof(settingsService));
        _applications = applications ?? throw new ArgumentNullException(nameof(applications));
        _restored = restored ?? (() => { });
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<FavoritesKeeper>();
        _applications.CollectionChanged += OnCollectionChanged;
        foreach (ApplicationModel application in _applications)
        {
            Watch(application);
        }
    }

    public void Dispose()
    {
        _applications.CollectionChanged -= OnCollectionChanged;
        Forget();
    }

    private void OnCollectionChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        if (e.Action == NotifyCollectionChangedAction.Reset)
        {
            Forget();
            _saved = null;
        }

        if (e.NewItems is not null)
        {
            foreach (ApplicationModel application in e.NewItems)
            {
                Watch(application);
            }
        }
    }

    private void Watch(ApplicationModel application)
    {
        if (!_watched.Add(application))
        {
            return;
        }

        _saved ??= _settingsService.LoadSettings().FavoriteApplicationIds ?? [];
        if (_saved.Contains(application.AppId, StringComparer.OrdinalIgnoreCase))
        {
            application.IsFavorite = true;
            _restored();
        }

        application.PropertyChanged += OnApplicationChanged;
    }

    private void Forget()
    {
        foreach (ApplicationModel application in _watched)
        {
            application.PropertyChanged -= OnApplicationChanged;
        }

        _watched.Clear();
    }

    private void OnApplicationChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(ApplicationModel.IsFavorite)
            || sender is not ApplicationModel application
            || string.IsNullOrEmpty(application.AppId))
        {
            return;
        }

        AppSettings settings = _settingsService.LoadSettings();
        // Identifiers absent from the current list are kept
        List<string> favorites = (settings.FavoriteApplicationIds ?? [])
            .Where(id => !string.Equals(id, application.AppId, StringComparison.OrdinalIgnoreCase))
            .ToList();
        if (application.IsFavorite)
        {
            favorites.Add(application.AppId);
        }

        settings.FavoriteApplicationIds = favorites;
        _saved = favorites;
        if (!_settingsService.SaveSettings(settings))
        {
            _logger.LogWarning("Failed to save the favourites");
        }
    }
}
