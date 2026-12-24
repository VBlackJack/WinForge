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

namespace WinForge.GUI.Models;

public partial class ScheduledDeploymentModel
{
    private const string MissingProgramReason = "MissingProgram";

    /// <summary>
    /// The task has to be removed and created again.
    /// </summary>
    public bool NeedsRecreation { get; init; }

    /// <summary>
    /// Why, as the engine says it: Unprotected, MissingProgram or empty.
    /// </summary>
    public string RecreationReason { get; init; } = string.Empty;

    /// <summary>
    /// The schedule runs the engine of an older version of WinForge.
    /// </summary>
    public bool EngineOutdated { get; init; }

    /// <summary>
    /// Whether the engine accepts to update the schedule. It refuses an unprotected one, and
    /// a one-time schedule whose date has passed.
    /// </summary>
    public bool CanUpdate => !IsPastOneTime
        && (NeedsRecreation ? RecreationReason == MissingProgramReason : EngineOutdated);

    private bool IsPastOneTime => TriggerType == ScheduledTriggerType.OneTime && ScheduledTime < DateTime.Now;

    /// <summary>
    /// What to do about it; empty for a sound schedule.
    /// </summary>
    public string RecreationNotice => !NeedsRecreation
        ? (CanUpdate ? Resources.Resources.ScheduledDeployment_UsesOldEngine : string.Empty)
        : RecreationReason != MissingProgramReason
            ? Resources.Resources.ScheduledDeployment_NeedsRecreation
            : CanUpdate
                ? Resources.Resources.ScheduledDeployment_MissingPowerShell
                : Resources.Resources.ScheduledDeployment_MissingPowerShellPast;
}
