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

namespace WinForge.GUI.Services.Coordinators;

/// <summary>
/// Final aggregate result for an application installation operation.
/// </summary>
public sealed record AppInstallationResult(
    int Total,
    int InstalledCount,
    int AlreadyInstalledCount,
    int FailedCount,
    int SkippedCount,
    bool WasCancelled)
{
    /// <summary>Installations that succeeded but need a Windows restart to finish.</summary>
    public int RestartRequiredCount { get; init; }

    /// <summary>Installed applications that neither package manager can update.</summary>
    public int UpdateUnavailableCount { get; init; }
}
