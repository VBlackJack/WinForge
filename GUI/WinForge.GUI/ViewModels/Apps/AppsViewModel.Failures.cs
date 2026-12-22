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
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;

namespace WinForge.GUI.ViewModels;

/// <summary>One application a batch could not process, with the reason.</summary>
public sealed record BatchFailure(string Name, string Reason);

public partial class AppsViewModel
{
    /// <summary>Failures of the last batch, listed in the summary dialog.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasBatchFailures))]
    [NotifyCanExecuteChangedFor(nameof(RetryFailedCommand))]
    private ObservableCollection<BatchFailure> _batchFailures = [];

    /// <summary>Whether the last batch left anything to retry.</summary>
    public bool HasBatchFailures => BatchFailures.Count > 0;

    private Func<Task>? _retryFailedBatch;

    /// <summary>
    /// Keeps the failed applications of a batch and how to run the same operation on them.
    /// </summary>
    private void SetBatchFailures(
        IEnumerable<ApplicationModel> targets,
        Func<List<ApplicationModel>, Task> retry)
    {
        List<ApplicationModel> failed = targets.Where(app => app.Status == ApplicationStatus.Failed).ToList();
        _retryFailedBatch = failed.Count == 0 ? null : () => retry(failed);
        BatchFailures = new ObservableCollection<BatchFailure>(
            failed.Select(app => new BatchFailure(app.Name, app.ErrorMessage ?? app.StatusMessage)));
    }

    private bool CanRetryFailed() => HasBatchFailures && !IsBusy;

    /// <summary>Runs the same operation again on the failed applications only.</summary>
    [RelayCommand(CanExecute = nameof(CanRetryFailed))]
    private async Task RetryFailedAsync()
    {
        Func<Task>? retry = _retryFailedBatch;
        if (retry is null || RefuseWhileScanning())
        {
            return;
        }

        IsSummaryDialogOpen = false;
        await retry();
    }
}
