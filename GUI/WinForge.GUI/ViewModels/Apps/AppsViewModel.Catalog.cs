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
using System.ComponentModel;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    private readonly CatalogRefresher? _catalogRefresher;
    private bool _catalogChanged;
    private bool _applyingCatalogChange;
    private bool _loadAttempted;

    // Rows that left the catalogue, kept so that an undo gives them back as they were.
    private readonly Dictionary<string, RemovedRow> _removedRows = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>A load, a scan or an operation is reading what a reload would replace.</summary>
    private bool IsCatalogInUse =>
        IsLoading || IsScanning || IsScanningUpdates || CurrentOperation != RunningOperation.None
        || _operationGate.IsHeldByAnother(this);

    private void OnCatalogChanged(object? sender, EventArgs e) => _ = InvokeOnUiAsync(() =>
    {
        _catalogChanged = true;
        _ = ApplyCatalogChangeAsync();
    });

    private void OnCatalogBlockerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(IsLoading) or nameof(IsScanning) or nameof(IsScanningUpdates)
            or nameof(IsInstalling) or nameof(IsUninstalling) or nameof(IsUpdating) or nameof(SingleOperation))
        {
            _ = ApplyCatalogChangeAsync();
        }
    }

    private void OnCatalogGateChanged(object? sender, EventArgs e) => _ = ApplyCatalogChangeAsync();

    /// <summary>Applies a waiting catalogue change once nothing uses the old one.</summary>
    private async Task ApplyCatalogChangeAsync()
    {
        if (_applyingCatalogChange)
        {
            return;
        }

        _applyingCatalogChange = true;
        try
        {
            while (_catalogChanged && !IsCatalogInUse)
            {
                _catalogChanged = false;
                _catalogRefresher!.Invalidate();
                if (_allApplications.Count > 0 || _removedRows.Count > 0)
                {
                    await ReloadCatalogAsync();
                }
                else if (_loadAttempted)
                {
                    await InitializeAsync();
                }
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
            _logger.LogError("The changed catalogue could not be loaded", ex);
        }
        finally
        {
            _applyingCatalogChange = false;
        }
    }

    /// <summary>
    /// Reloads the list and keeps the row of every application that is still there, with
    /// its selection, status and logs.
    /// </summary>
    private async Task ReloadCatalogAsync()
    {
        List<ApplicationModel> loaded = RemoveDuplicateIds(await _powerShellBridge.GetAllApplicationsAsync());
        if (IsCatalogInUse)
        {
            // Something started while the file was read.
            _catalogChanged = true;
            return;
        }

        Dictionary<string, ApplicationModel> shown = _allApplications
            .ToDictionary(app => app.AppId, StringComparer.OrdinalIgnoreCase);
        _allApplications = loaded
            .Select(app => shown.Remove(app.AppId, out ApplicationModel? row) ? CopyDefinition(app, row) : AddRow(app))
            .ToList();
        foreach (ApplicationModel left in shown.Values)
        {
            RemoveRow(left);
        }
        TotalApplicationsCount = _allApplications.Count;

        string category = SelectedCategory;
        _applicationsSource.Clear();
        foreach (ApplicationModel app in _allApplications)
        {
            _applicationsSource.Add(app);
        }

        Categories = new ObservableCollection<string>(
            new[] { Resources.Resources.Apps_CategoryAll }.Concat(_allApplications
                .Select(app => app.Category)
                .Where(name => !string.IsNullOrEmpty(name))
                .Distinct()
                .OrderBy(name => name)));
        SelectedCategory = Categories.Contains(category) ? category : Categories[0];

        OnPropertyChanged(nameof(ApplicationNames));
        UpdateCounters();
        ApplyFilter();
        NotifyOperationCommands();
    }

    /// <summary>The rows shown and those kept aside: a change of the whole selection covers both.</summary>
    private IEnumerable<ApplicationModel> ShownAndRemovedRows =>
        _allApplications.Concat(_removedRows.Values.Select(removed => removed.Row));

    private void RemoveRow(ApplicationModel row)
    {
        bool wasApplied = _lastAppliedProfileSelectionSnapshot?.Remove(row.AppId) ?? false;
        _removedRows[row.AppId] = new RemovedRow(row) { WasApplied = wasApplied };
    }

    /// <summary>
    /// The row of an application that was not shown: the one it had, or a new one, for which
    /// the applied profile decides.
    /// </summary>
    private ApplicationModel AddRow(ApplicationModel loaded)
    {
        ApplicationModel row = loaded;
        bool wasApplied = false;
        if (_removedRows.Remove(loaded.AppId, out RemovedRow? removed))
        {
            row = CopyDefinition(loaded, removed.Row);
            wasApplied = removed.WasApplied;
        }
        else if (_lastAppliedProfile is not null &&
            _resolvedProfileAppIdsCache.TryGetValue(_lastAppliedProfile, out HashSet<string>? profileAppIds))
        {
            wasApplied = profileAppIds.Contains(row.AppId);
            row.IsSelected = wasApplied;
            if (wasApplied && _profileAppTiers.TryGetValue(row.AppId, out string? tier))
            {
                row.ProfileTier = tier;
            }
        }

        if (wasApplied)
        {
            _lastAppliedProfileSelectionSnapshot?.Add(row.AppId);
        }

        return row;
    }

    /// <summary>Takes over what the catalogue says; what happened on the machine stays.</summary>
    private static ApplicationModel CopyDefinition(ApplicationModel from, ApplicationModel to)
    {
        to.AppId = from.AppId;
        to.Name = from.Name;
        to.Category = from.Category;
        to.Description = from.Description;
        to.Priority = from.Priority;
        to.IsRequired = from.IsRequired;
        to.IsPrerequisite = from.IsPrerequisite;
        to.IsRuntimeBase = from.IsRuntimeBase;
        to.EndOfSupport = from.EndOfSupport;
        to.Sources = from.Sources;
        to.ManualInstallOnly = from.ManualInstallOnly;
        to.OfficialUrl = from.OfficialUrl;
        to.InstallNotes = from.InstallNotes;
        return to;
    }

    private sealed record RemovedRow(ApplicationModel Row)
    {
        /// <summary>Whether the row belongs to the selection the applied profile left.</summary>
        public bool WasApplied { get; set; }
    }
}
