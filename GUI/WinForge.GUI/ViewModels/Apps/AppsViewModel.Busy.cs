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

using System.Collections.Concurrent;
using System.ComponentModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;

namespace WinForge.GUI.ViewModels;

public partial class AppsViewModel
{
    /// <summary>
    /// The operation on one application that is under way; set once it is confirmed.
    /// </summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(InstallAppCommand))]
    [NotifyCanExecuteChangedFor(nameof(UninstallAppCommand))]
    [NotifyCanExecuteChangedFor(nameof(UpdateAppCommand))]
    [NotifyCanExecuteChangedFor(nameof(InstallSelectedCommand))]
    [NotifyCanExecuteChangedFor(nameof(UpdateSelectedCommand))]
    [NotifyCanExecuteChangedFor(nameof(UninstallSelectedCommand))]
    [NotifyCanExecuteChangedFor(nameof(RetryFailedCommand))]
    private RunningOperation _singleOperation = RunningOperation.None;

    /// <summary>
    /// What closing the application would interrupt. A question waiting for its answer
    /// is not an operation.
    /// </summary>
    public RunningOperation CurrentOperation
    {
        get
        {
            if (IsUninstalling || SingleOperation == RunningOperation.Uninstall)
            {
                return RunningOperation.Uninstall;
            }

            if (IsUpdating || SingleOperation == RunningOperation.Update)
            {
                return RunningOperation.Update;
            }

            return IsInstalling || SingleOperation == RunningOperation.Install
                ? RunningOperation.Install
                : RunningOperation.None;
        }
    }

    /// <summary>One operation at a time: a second one would replace the state of the first.</summary>
    private bool IsBusy =>
        CurrentOperation != RunningOperation.None || _operationGate.IsHeldByAnother(this);

    private bool CanRunOnOneApplication(ApplicationModel? app) => !IsBusy;

    private readonly OperationGate _operationGate;
    private readonly ConcurrentDictionary<ApplicationModel, byte> _changedByOperation = new();
    private List<ApplicationModel> _watchedApplications = [];
    private bool _operationUnderWay;
    private DeferredScan? _deferredScan;

    private sealed record DeferredScan(
        IReadOnlyCollection<ApplicationModel> Applications,
        bool CheckFailed,
        IReadOnlyCollection<string>? UncheckedIds);

    /// <summary>
    /// Follows the start and the end of an operation: takes the gate, notes which rows the
    /// operation changes, then applies a scan that ended meanwhile to the other rows.
    /// </summary>
    private void OnOperationStateChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is not (nameof(IsInstalling) or nameof(IsUninstalling)
            or nameof(IsUpdating) or nameof(SingleOperation)))
        {
            return;
        }

        bool underWay = CurrentOperation != RunningOperation.None;
        if (underWay == _operationUnderWay)
        {
            return;
        }

        _operationUnderWay = underWay;
        if (underWay)
        {
            _operationGate.TryEnter(this);
            _watchedApplications = _allApplications.ToList();
            _watchedApplications.ForEach(app => app.PropertyChanged += NoteChangedByOperation);
        }
        else
        {
            _watchedApplications.ForEach(app => app.PropertyChanged -= NoteChangedByOperation);
            _operationGate.Exit(this);
            ApplyDeferredScan();
            RecountHeldUpdates();
        }

        NotifyOperationCommands();
    }

    private void NoteChangedByOperation(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(ApplicationModel.Status) && sender is ApplicationModel app)
        {
            _changedByOperation.TryAdd(app, 0);
        }
    }

    private void ApplyDeferredScan()
    {
        DeferredScan? scan = _deferredScan;
        _deferredScan = null;
        if (scan is not null)
        {
            ApplyPublishedScan(scan);
        }
    }

    private void ApplyPublishedScan(DeferredScan scan)
    {
        // What the operation established is newer than what the scan saw.
        HashSet<string> established = _changedByOperation.Keys
            .Concat(_deploymentStateService.IsDeploying ? _deploymentStateService.Applications : [])
            .Select(app => app.AppId)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        ApplyExternalUpdateScanResult(
            scan.Applications.Where(app => !established.Contains(app.AppId)).ToList(),
            scan.CheckFailed,
            scan.UncheckedIds);
    }

    /// <summary>
    /// A scan writes back what it saw when it started, so nothing that changes an
    /// application runs next to it. When refused, the page says why.
    /// </summary>
    private bool RefuseWhileScanning()
    {
        if (!IsScanning && !IsScanningUpdates)
        {
            return false;
        }

        ErrorMessage = Resources.Resources.Apps_Error_OperationRunning;
        return true;
    }

    private void OnOperationGateChanged(object? sender, EventArgs e) => NotifyOperationCommands();

    private void NotifyOperationCommands()
    {
        foreach (IRelayCommand command in new IRelayCommand[]
        {
            InstallAppCommand, UninstallAppCommand, UpdateAppCommand,
            InstallSelectedCommand, UpdateSelectedCommand, UpdateOutdatedInSelectionCommand, UninstallSelectedCommand,
            ScanCommand, ScanAppCommand, ScanSelectedCommand, ScanUpdatesCommand,
            RetryFailedCommand
        })
        {
            command.NotifyCanExecuteChanged();
        }
    }

    /// <summary>
    /// Opens the deployment session, unless another operation holds it. When refused,
    /// the page says why, nothing runs and the session is not ended.
    /// </summary>
    /// <param name="targets">The applications of the session.</param>
    /// <param name="updates">Those to update: the history must see them as updates.</param>
    private IDisposable? TryBeginDeployment(
        IReadOnlyCollection<ApplicationModel> targets,
        IReadOnlyCollection<ApplicationModel> updates)
    {
        List<(ApplicationModel App, ApplicationStatus Status, bool Present)> before = updates
            .Select(app => (app, app.Status, app.IsPresentAfterFailedUpdate))
            .ToList();
        foreach (ApplicationModel app in updates)
        {
            app.Status = ApplicationStatus.UpdateAvailable;
        }

        if (!IsScanning && !IsScanningUpdates
            && !_operationGate.IsHeldByAnother(this)
            && _deploymentStateService.TryStartDeployment(targets) is IDisposable deployment)
        {
            return deployment;
        }

        foreach ((ApplicationModel app, ApplicationStatus status, bool present) in before)
        {
            app.Status = status;
            app.IsPresentAfterFailedUpdate = present;
        }

        ErrorMessage = Resources.Resources.Apps_Error_OperationRunning;
        return null;
    }
}
