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
using System.Diagnostics;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;

namespace WinForge.GUI.Services;

/// <summary>
/// Shared service for deployment state that can be observed by multiple ViewModels.
/// </summary>
public interface IDeploymentStateService : IDisposable
{
    /// <summary>
    /// Whether a deployment is currently in progress.
    /// </summary>
    bool IsDeploying { get; }

    /// <summary>
    /// Whether the deployment is paused.
    /// </summary>
    bool IsPaused { get; }

    /// <summary>
    /// Whether the deployment was cancelled.
    /// </summary>
    bool IsCancelled { get; }

    /// <summary>
    /// Current deployment status message.
    /// </summary>
    string? StatusMessage { get; }

    /// <summary>
    /// Name of the app currently being processed.
    /// </summary>
    string? CurrentAppName { get; }

    /// <summary>
    /// Number of completed installations.
    /// </summary>
    int CompletedCount { get; }

    /// <summary>
    /// Total number of apps to install.
    /// </summary>
    int TotalCount { get; }

    /// <summary>
    /// Progress percentage (0-100).
    /// </summary>
    double ProgressPercentage { get; }

    /// <summary>
    /// Elapsed time string.
    /// </summary>
    string? ElapsedTime { get; }

    /// <summary>
    /// Estimated time remaining string.
    /// </summary>
    string? EstimatedTimeRemaining { get; }

    /// <summary>
    /// List of applications being deployed.
    /// </summary>
    ObservableCollection<ApplicationModel> Applications { get; }

    /// <summary>
    /// Event raised when any property changes.
    /// </summary>
    event EventHandler? StateChanged;

    /// <summary>
    /// Event raised when pause is requested from monitoring view.
    /// </summary>
    event EventHandler? PauseRequested;

    /// <summary>
    /// Event raised when resume is requested from monitoring view.
    /// </summary>
    event EventHandler? ResumeRequested;

    /// <summary>
    /// Event raised when cancel is requested from monitoring view.
    /// </summary>
    event EventHandler? CancelRequested;

    /// <summary>
    /// Starts a deployment session.
    /// </summary>
    void StartDeployment(IEnumerable<ApplicationModel> apps);

    /// <summary>
    /// Starts a deployment session unless one is running. Null means refused: run nothing.
    /// Disposing the handle ends that session and no other; a second dispose does nothing.
    /// </summary>
    IDisposable? TryStartDeployment(IEnumerable<ApplicationModel> apps)
    {
        StartDeployment(apps);
        return new DeploymentHandle(EndDeployment);
    }

    /// <summary>
    /// Updates the current deployment progress.
    /// </summary>
    void UpdateProgress(string? currentAppName, int completed, int total, string? statusMessage);

    /// <summary>
    /// Updates time information.
    /// </summary>
    void UpdateTime(string? elapsed, string? remaining);

    /// <summary>
    /// Sets the paused state.
    /// </summary>
    void SetPaused(bool isPaused);

    /// <summary>
    /// Ends the deployment session.
    /// </summary>
    void EndDeployment();

    /// <summary>
    /// Records that the running batch is being cancelled, without raising CancelRequested.
    /// </summary>
    void NotifyCancelled() { }

    /// <summary>
    /// Writes the history entry of a batch that is not tracked by StartDeployment and
    /// EndDeployment. Tracked batches are written by EndDeployment.
    /// </summary>
    void RecordBatch(BatchSummary summary) { }

    /// <summary>
    /// Applications of the last session that were installed before it started.
    /// </summary>
    IReadOnlySet<ApplicationModel> InstalledBefore => new HashSet<ApplicationModel>();

    /// <summary>
    /// Clears application logs and resets state after successful deployment.
    /// This frees memory used by log strings while keeping applications for display.
    /// </summary>
    void ClearApplicationLogs();

    /// <summary>
    /// Requests pause from the monitoring view.
    /// </summary>
    void RequestPause();

    /// <summary>
    /// Requests resume from the monitoring view.
    /// </summary>
    void RequestResume();

    /// <summary>
    /// Requests cancel from the monitoring view.
    /// </summary>
    void RequestCancel();
}

/// <summary>
/// Ends one deployment session, once.
/// </summary>
internal sealed class DeploymentHandle : IDisposable
{
    private Action? _end;

    public DeploymentHandle(Action end)
    {
        _end = end;
    }

    public void Dispose() => Interlocked.Exchange(ref _end, null)?.Invoke();
}

/// <summary>
/// Implementation of the deployment state service.
/// </summary>
public partial class DeploymentStateService : ObservableObject, IDeploymentStateService
{
    private readonly object _applicationsLock = new();
    private bool _isDeploying;
    private bool _isPaused;
    private bool _isCancelled;
    private string? _statusMessage;
    private string? _currentAppName;
    private int _completedCount;
    private int _totalCount;
    private double _progressPercentage;
    private string? _elapsedTime;
    private string? _estimatedTimeRemaining;
    private BatchOperationKind _operation;
    private long _startTimestamp;
    private readonly HashSet<ApplicationModel> _installedBefore = [];
    private int _session;

    // The session opened by StartDeployment: the only one EndDeployment() may end
    private IDisposable? _ownSession;
    private readonly IDeploymentHistoryService? _historyService;
    private readonly ILoggingService _logger;

    /// <summary>
    /// Initializes a new instance with thread-safe collection support.
    /// </summary>
    /// <param name="historyService">Where finished batches are written. None: no history.</param>
    public DeploymentStateService(
        IDeploymentHistoryService? historyService = null,
        ILoggerFactory? loggerFactory = null)
    {
        _historyService = historyService;
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<DeploymentStateService>();

        // Enable cross-thread access to the ObservableCollection
        System.Windows.Data.BindingOperations.EnableCollectionSynchronization(Applications, _applicationsLock);
    }

    public bool IsDeploying
    {
        get => _isDeploying;
        private set => SetProperty(ref _isDeploying, value);
    }

    public bool IsPaused
    {
        get => _isPaused;
        private set => SetProperty(ref _isPaused, value);
    }

    public bool IsCancelled
    {
        get => _isCancelled;
        private set => SetProperty(ref _isCancelled, value);
    }

    public string? StatusMessage
    {
        get => _statusMessage;
        private set => SetProperty(ref _statusMessage, value);
    }

    public string? CurrentAppName
    {
        get => _currentAppName;
        private set => SetProperty(ref _currentAppName, value);
    }

    public int CompletedCount
    {
        get => _completedCount;
        private set => SetProperty(ref _completedCount, value);
    }

    public int TotalCount
    {
        get => _totalCount;
        private set => SetProperty(ref _totalCount, value);
    }

    public double ProgressPercentage
    {
        get => _progressPercentage;
        private set => SetProperty(ref _progressPercentage, value);
    }

    public string? ElapsedTime
    {
        get => _elapsedTime;
        private set => SetProperty(ref _elapsedTime, value);
    }

    public string? EstimatedTimeRemaining
    {
        get => _estimatedTimeRemaining;
        private set => SetProperty(ref _estimatedTimeRemaining, value);
    }

    public ObservableCollection<ApplicationModel> Applications { get; } = [];

    public event EventHandler? StateChanged;
    public event EventHandler? PauseRequested;
    public event EventHandler? ResumeRequested;
    public event EventHandler? CancelRequested;

    public IReadOnlySet<ApplicationModel> InstalledBefore => _installedBefore;

    /// <summary>
    /// Starts a session that <see cref="EndDeployment"/> ends. Refused while one is running.
    /// </summary>
    public void StartDeployment(IEnumerable<ApplicationModel> apps)
    {
        IDisposable? session = TryStartDeployment(apps);
        if (session is not null)
        {
            _ownSession = session;
        }
    }

    public IDisposable? TryStartDeployment(IEnumerable<ApplicationModel> apps)
    {
        int session;
        lock (_applicationsLock)
        {
            if (IsDeploying)
            {
                _logger.LogWarning("A deployment is running: the second start is refused and will not be monitored.");
                return null;
            }

            // Clear logs from previous deployment to free memory
            foreach (ApplicationModel existingApp in Applications)
            {
                existingApp.LogOutput = string.Empty;
            }

            Applications.Clear();
            foreach (ApplicationModel app in apps)
            {
                // Clear any existing logs on the new apps
                app.LogOutput = string.Empty;
                Applications.Add(app);
            }

            _installedBefore.Clear();
            _installedBefore.UnionWith(Applications.Where(app => app.Status == ApplicationStatus.Installed));

            _operation = Applications.Count > 0
                && Applications.All(app => app.Status == ApplicationStatus.UpdateAvailable)
                    ? BatchOperationKind.Update
                    : BatchOperationKind.Install;
            _startTimestamp = Stopwatch.GetTimestamp();
            session = ++_session;
            _ownSession = null;

            // Thread-safety: Update all state properties inside the lock
            // to prevent race conditions with UI thread reading inconsistent state
            IsDeploying = true;
            IsPaused = false;
            IsCancelled = false;
            CompletedCount = 0;
            TotalCount = Applications.Count;
            ProgressPercentage = 0;
            StatusMessage = Resources.Resources.Progress_Deploying;
            CurrentAppName = null;
            ElapsedTime = null;
            EstimatedTimeRemaining = null;
        }

        try
        {
            RaiseStateChanged();
        }
        catch
        {
            // The caller gets no handle: nothing may stay running
            IsDeploying = false;
            throw;
        }

        return new DeploymentHandle(() => End(session));
    }

    public void UpdateProgress(string? currentAppName, int completed, int total, string? statusMessage)
    {
        CurrentAppName = currentAppName;
        CompletedCount = completed;
        TotalCount = total;
        ProgressPercentage = total > 0 ? (double)completed / total * 100 : 0;
        StatusMessage = statusMessage;

        RaiseStateChanged();
    }

    public void UpdateTime(string? elapsed, string? remaining)
    {
        ElapsedTime = elapsed;
        EstimatedTimeRemaining = remaining;

        RaiseStateChanged();
    }

    public void SetPaused(bool isPaused)
    {
        IsPaused = isPaused;
        StatusMessage = isPaused
            ? Resources.Resources.Status_Paused
            : Resources.Resources.Progress_Deploying;

        RaiseStateChanged();
    }

    public void EndDeployment() => _ownSession?.Dispose();

    private void End(int session)
    {
        BatchSummary summary;
        lock (_applicationsLock)
        {
            // An old handle must not end the session that followed
            if (session != _session || !IsDeploying)
            {
                return;
            }

            summary = BatchSummary.FromApplications(
                _operation,
                Applications,
                IsCancelled,
                Stopwatch.GetElapsedTime(_startTimestamp),
                _installedBefore);
        }

        IsDeploying = false;
        IsPaused = false;
        StatusMessage = DescribeResult(summary);
        CurrentAppName = null;

        RaiseStateChanged();
        RecordBatch(summary);
    }

    public void NotifyCancelled()
    {
        IsCancelled = true;
    }

    public void RecordBatch(BatchSummary summary)
    {
        ArgumentNullException.ThrowIfNull(summary);
        if (_historyService is null || summary.Total == 0)
        {
            return;
        }

        _ = WriteHistoryAsync(new DeploymentHistoryEntry
        {
            ProfileName = summary.Operation switch
            {
                BatchOperationKind.Update => Resources.Resources.History_Operation_Update,
                BatchOperationKind.Uninstall => Resources.Resources.History_Operation_Uninstall,
                _ => Resources.Resources.History_Operation_Install
            },
            Result = summary.Result,
            TotalApps = summary.Total,
            SuccessfulApps = summary.Succeeded,
            FailedApps = summary.Failed,
            SkippedApps = summary.Skipped,
            DurationSeconds = Math.Clamp(
                summary.Duration.TotalSeconds, 0, DeploymentHistoryEntry.MaxDeploymentDurationSeconds)
        });
    }

    /// <summary>
    /// A history that cannot be written must neither block nor fail the batch.
    /// </summary>
    private async Task WriteHistoryAsync(DeploymentHistoryEntry entry)
    {
        try
        {
            await _historyService!.AddEntryAsync(entry);
        }
        catch (Exception ex)
        {
            _logger.LogError("Failed to write the deployment history", ex);
        }
    }

    private static string DescribeResult(BatchSummary summary) => summary.Result switch
    {
        DeploymentResult.Cancelled => Resources.Resources.Progress_Cancelled,
        DeploymentResult.Failed => Resources.Resources.Deployment_Result_Failed,
        DeploymentResult.PartialSuccess => string.Format(
            CultureInfo.CurrentCulture, Resources.Resources.Deployment_Result_Partial, summary.Failed),
        _ => Resources.Resources.Progress_Complete
    };

    public void ClearApplicationLogs()
    {
        lock (_applicationsLock)
        {
            foreach (ApplicationModel app in Applications)
            {
                // Clear log output to free memory (can be 256KB per app)
                app.LogOutput = string.Empty;
            }
        }

        RaiseStateChanged();
    }

    public void RequestPause()
    {
        PauseRequested?.Invoke(this, EventArgs.Empty);
    }

    public void RequestResume()
    {
        ResumeRequested?.Invoke(this, EventArgs.Empty);
    }

    public void RequestCancel()
    {
        IsCancelled = true;
        CancelRequested?.Invoke(this, EventArgs.Empty);
    }

    private void RaiseStateChanged()
    {
        StateChanged?.Invoke(this, EventArgs.Empty);
    }

    private bool _disposed;

    /// <summary>
    /// Releases all resources used by the DeploymentStateService.
    /// </summary>
    public void Dispose()
    {
        Dispose(true);
        GC.SuppressFinalize(this);
    }

    /// <summary>
    /// Releases the unmanaged resources and optionally releases managed resources.
    /// </summary>
    protected virtual void Dispose(bool disposing)
    {
        if (_disposed) return;

        if (disposing)
        {
            lock (_applicationsLock)
            {
                Applications.Clear();
            }
            StateChanged = null;
            PauseRequested = null;
            ResumeRequested = null;
            CancelRequested = null;
        }

        _disposed = true;
    }
}
