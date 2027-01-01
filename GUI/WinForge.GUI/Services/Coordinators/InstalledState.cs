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

namespace WinForge.GUI.Services.Coordinators;

/// <summary>
/// The single answer to "is this application on the machine", shared by filters,
/// scan scope, counters and batch operations.
/// </summary>
public static class InstalledState
{
    /// <summary>An application with an available update is installed.</summary>
    public static bool IsInstalled(ApplicationStatus status) =>
        status is ApplicationStatus.Installed
            or ApplicationStatus.AlreadyInstalled
            or ApplicationStatus.UpdateAvailable;

    /// <summary>
    /// Whether the application is on the machine, including after an update or a removal
    /// that failed.
    /// </summary>
    public static bool IsStillInstalled(ApplicationModel app) =>
        IsInstalled(app.Status) ||
        (app.Status == ApplicationStatus.Failed &&
            (app.IsPresentAfterFailedUpdate || app.IsPresentAfterFailedUninstall));

    /// <summary>
    /// Whether a newer version is known, held or not, including after an update that failed.
    /// What concerns one application asked for by name uses this.
    /// </summary>
    public static bool HasUpdate(ApplicationModel app) =>
        app.Status == ApplicationStatus.UpdateAvailable ||
        (app.Status == ApplicationStatus.Failed && app.IsPresentAfterFailedUpdate);

    /// <summary>
    /// Whether an update is offered: what counts, filters, ticks and "Update all" use.
    /// </summary>
    public static bool IsUpdatable(ApplicationModel app) => HasUpdate(app) && !app.IsUpdateHeld;
}
