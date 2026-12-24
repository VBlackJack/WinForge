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
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Resume;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    /// <summary>
    /// Resumes an interrupted batch operation by re-running the coordinator on the
    /// applications that were not yet recorded as completed in the checkpoint.
    /// </summary>
    /// <remarks>
    /// The catalog is loaded if it has not been initialised yet. An update or an
    /// uninstallation skips the applications that left the catalog and names them. An
    /// installation of one requires a frozen definition, or recovery stops. The
    /// coordinator installs from a frozen definition only while it equals the catalogue.
    ///
    /// The new batch creates its own checkpoint via the coordinator; the caller is
    /// responsible for deleting the original checkpoint after the resumed operation
    /// returns successfully. Persistence errors leave the original available for retry.
    /// </remarks>
    public async Task<IReadOnlyList<string>> ResumeBatchAsync(BatchCheckpoint checkpoint, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(checkpoint);

        if (_allApplications.Count == 0)
        {
            await InitializeAsync();
        }

        IReadOnlyList<string> remainingIds = checkpoint.GetRemainingAppIds();
        if (remainingIds.Count == 0)
        {
            return [];
        }

        Dictionary<string, ApplicationModel> byId = _allApplications.ToDictionary(a => a.AppId, StringComparer.OrdinalIgnoreCase);
        List<ApplicationModel> apps = new List<ApplicationModel>(remainingIds.Count);
        List<string> gone = [];
        foreach (string id in remainingIds)
        {
            if (checkpoint.OperationKind == BatchOperationKind.Install &&
                checkpoint.Options.Definitions?.TryGetValue(id, out System.Text.Json.JsonElement definition) == true)
            {
                apps.Add(new ApplicationModel
                {
                    AppId = id,
                    Name = definition.GetProperty("Name").GetString() ?? id,
                    FrozenDefinitionJson = definition.GetRawText()
                });
                continue;
            }
            if (byId.TryGetValue(id, out ApplicationModel? app))
            {
                apps.Add(app);
            }
            else if (checkpoint.OperationKind != BatchOperationKind.Install && byId.Count > 0)
            {
                gone.Add(id);
            }
            else
            {
                throw new InvalidOperationException(PreflightText("MissingDefinition") + " " + id);
            }
        }

        string? skipped = await DescribeMissingAsync(gone);
        IReadOnlyList<string> unidentified = await FindUnidentifiedAsync(gone);
        CatalogueNotice = string.Empty;
        if (apps.Count == 0)
        {
            if (skipped != null)
            {
                ShowCatalogueNotice(
                    unidentified.Count == 0
                        ? Resources.Resources.RemovedApp_Notice_ResumeNothing
                        : Resources.Resources.RemovedApp_Notice_Resume,
                    skipped);
            }

            return unidentified;
        }

        if (IsBusy || IsScanning || IsScanningUpdates)
        {
            throw new InvalidOperationException(Resources.Resources.Apps_Error_OperationRunning);
        }

        if (skipped != null)
        {
            ShowCatalogueNotice(Resources.Resources.RemovedApp_Notice_Resume, skipped);
        }

        // Same cancellation, pause and end-of-batch path as a batch started on the page.
        bool started = true;
        switch (checkpoint.OperationKind)
        {
            case BatchOperationKind.Install:
                started = await RunInstallBatchAsync(
                    apps,
                    apps,
                    [],
                    alreadyCurrentCount: 0,
                    checkpoint.Options.ForceUpdate,
                    cancellationToken);
                break;

            case BatchOperationKind.Update:
                started = await RunUpdateBatchAsync(apps, cancellationToken);
                break;

            case BatchOperationKind.Uninstall:
                await RunUninstallBatchAsync(apps, cancellationToken);
                break;

            default:
                throw new ArgumentOutOfRangeException(
                    nameof(checkpoint),
                    checkpoint.OperationKind,
                    "Unknown BatchOperationKind on resume.");
        }

        // The caller keeps the checkpoint only when the resume does not return normally.
        if (!started)
        {
            throw new InvalidOperationException(Resources.Resources.Apps_Error_OperationRunning);
        }

        return unidentified;
    }

    /// <summary>
    /// Resumes an interrupted batch, then disposes of its checkpoint. An application that
    /// neither the catalogue nor the list of removed ones knows may come back with a
    /// catalogue imported again: the batch is kept for those alone.
    /// </summary>
    internal async Task ResumeAndSettleAsync(BatchCheckpoint checkpoint, IBatchResumeService resume)
    {
        IReadOnlyList<string> unidentified = await ResumeBatchAsync(checkpoint);
        if (unidentified.Count > 0)
        {
            // Written before the original is deleted, so that a failure loses nothing.
            await resume.BeginBatchAsync(checkpoint.OperationKind, unidentified, checkpoint.Options);
            CatalogueNotice += Environment.NewLine + Resources.Resources.RemovedApp_Notice_BatchKept;
        }

        await resume.DeleteCheckpointAsync(checkpoint.BatchId);
    }

    private async Task<IReadOnlyList<string>> FindUnidentifiedAsync(IReadOnlyList<string> gone)
    {
        if (gone.Count == 0)
        {
            return [];
        }

        IReadOnlyDictionary<string, RemovedApplication> removed =
            await RemovedApplications.ReadAsync(_powerShellBridge.RepositoryRoot, _logger);
        return gone.Where(id => !removed.ContainsKey(id)).ToList();
    }
}
