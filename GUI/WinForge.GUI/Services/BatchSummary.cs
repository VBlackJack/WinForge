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
using WinForge.GUI.Services.Resume;

namespace WinForge.GUI.Services;

/// <summary>
/// What a finished batch did.
/// </summary>
public sealed record BatchSummary(
    BatchOperationKind Operation,
    int Total,
    int Succeeded,
    int Failed,
    int Skipped,
    bool WasCancelled,
    TimeSpan Duration,
    int StillPresent = 0)
{
    /// <summary>
    /// Overall result shown to the user and written to the history.
    /// </summary>
    public DeploymentResult Result => WasCancelled
        ? DeploymentResult.Cancelled
        : Failed == 0
            // An application still there makes a batch neither a success nor a failure
            ? StillPresent == 0 ? DeploymentResult.Success : DeploymentResult.PartialSuccess
            : Succeeded > 0 ? DeploymentResult.PartialSuccess : DeploymentResult.Failed;

    /// <summary>
    /// Reads the outcome from the applications of a batch. An application still waiting
    /// or running means the batch did not go to its end. An application installed before
    /// the batch and still installed was not worked on: it counts as skipped.
    /// </summary>
    public static BatchSummary FromApplications(
        BatchOperationKind operation,
        IReadOnlyCollection<ApplicationModel> applications,
        bool cancelled,
        TimeSpan duration,
        IReadOnlySet<ApplicationModel>? installedBefore = null)
    {
        int succeeded = applications.Count(app => app.Status == ApplicationStatus.Installed
            && installedBefore?.Contains(app) != true);
        int failed = applications.Count(app => app.Status == ApplicationStatus.Failed);
        bool unfinished = applications.Any(app => app.Status is ApplicationStatus.Pending
            or ApplicationStatus.Installing
            or ApplicationStatus.Updating
            or ApplicationStatus.Uninstalling);
        return new BatchSummary(
            operation,
            applications.Count,
            succeeded,
            failed,
            applications.Count - succeeded - failed,
            cancelled || unfinished,
            duration);
    }
}
