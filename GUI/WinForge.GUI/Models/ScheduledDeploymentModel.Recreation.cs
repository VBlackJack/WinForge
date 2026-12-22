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
    /// <summary>
    /// The task runs code from a folder that is not protected.
    /// </summary>
    public bool NeedsRecreation { get; init; }

    /// <summary>
    /// What to do about it; empty for a sound schedule.
    /// </summary>
    public string RecreationNotice => NeedsRecreation
        ? Resources.Resources.ScheduledDeployment_NeedsRecreation
        : string.Empty;
}
