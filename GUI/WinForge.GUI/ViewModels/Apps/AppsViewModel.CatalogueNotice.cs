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

using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Services;

namespace WinForge.GUI.ViewModels;

/// <summary>
/// The applications asked for that the catalogue no longer holds.
/// </summary>
public partial class AppsViewModel
{
    /// <summary>Stays on the page until dismissed or replaced; empty when there is nothing to say.</summary>
    [ObservableProperty]
    private string _catalogueNotice = string.Empty;

    [RelayCommand]
    private void DismissCatalogueNotice() => CatalogueNotice = string.Empty;

    private Task<string?> DescribeMissingAsync(IEnumerable<string> ids) =>
        RemovedApplications.DescribeMissingAsync(ids, _allApplications, _powerShellBridge.RepositoryRoot, _logger);

    private void ShowCatalogueNotice(string heading, string missing)
    {
        CatalogueNotice = heading + Environment.NewLine + missing;
        _toastService?.ShowWarning(CatalogueNotice);
    }
}
