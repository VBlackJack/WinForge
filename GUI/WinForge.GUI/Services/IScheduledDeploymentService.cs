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

namespace WinForge.GUI.Services;

public interface IScheduledDeploymentService
{
    Task<ScheduledDeploymentAvailability> GetAvailabilityAsync(CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ScheduledDeploymentModel>> GetScheduledDeploymentsAsync(CancellationToken cancellationToken = default);

    Task<string?> CreateScheduledDeploymentAsync(
        string profileName,
        DateTime scheduledTime,
        ScheduledTriggerType triggerType,
        CancellationToken cancellationToken = default);

    Task RemoveScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default);

    Task StartScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default);

    /// <summary>A refusal of the engine is thrown.</summary>
    Task<ScheduleUpdateResult> UpdateScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default);
}

/// <summary>
/// The id of the updated schedule, and what the engine has to say about it; empty when all is well.
/// </summary>
public sealed record ScheduleUpdateResult(string? Id, string Warning = "");

public sealed record ScheduledDeploymentAvailability(bool TaskSchedulerAvailable, bool IsAdmin)
{
    public bool IsAvailable => TaskSchedulerAvailable && IsAdmin;
}
