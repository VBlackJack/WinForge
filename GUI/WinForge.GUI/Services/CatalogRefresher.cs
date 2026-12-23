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

using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services;

/// <summary>
/// Says when the catalogue has changed, and drops what was read from its earlier state.
/// The subscriber chooses when: nothing is dropped under a running operation.
/// </summary>
public sealed class CatalogRefresher
{
    private readonly IApplicationCacheService _cacheService;
    private readonly JsonApplicationDetectionService _ruleDetection;
    private readonly IApplicationDetectionService _detectionService;
    private readonly IRepositoryPathService _pathService;

    public CatalogRefresher(
        IApplicationDatabaseService databaseService,
        IApplicationCacheService cacheService,
        JsonApplicationDetectionService ruleDetection,
        IApplicationDetectionService detectionService,
        IRepositoryPathService pathService)
    {
        ArgumentNullException.ThrowIfNull(databaseService);
        _cacheService = cacheService ?? throw new ArgumentNullException(nameof(cacheService));
        _ruleDetection = ruleDetection ?? throw new ArgumentNullException(nameof(ruleDetection));
        _detectionService = detectionService ?? throw new ArgumentNullException(nameof(detectionService));
        _pathService = pathService ?? throw new ArgumentNullException(nameof(pathService));
        databaseService.DatabaseChanged += (_, _) => Changed?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>Raised when the catalogue file has been written.</summary>
    public event EventHandler? Changed;

    /// <summary>Raised when the earlier state has been dropped: what is read from here on is the new catalogue.</summary>
    public event EventHandler? Invalidated;

    /// <summary>Drops the cached entries, the identities, the detection rules and the detection results.</summary>
    public void Invalidate()
    {
        _cacheService.ClearCache();
        PackageMatcher.InvalidateIdentities(_pathService);
        _ruleDetection.ReloadDatabase();
        _detectionService.ClearCache();
        Invalidated?.Invoke(this, EventArgs.Empty);
    }
}
