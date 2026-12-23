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

using System;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.ViewModels;

/// <summary>
/// ViewModel for the Prerequisites view.
/// Displays detailed prerequisites status and allows installation.
/// </summary>
public partial class PrerequisitesViewModel : ViewModelBase
{
    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IDialogService _dialogService;
    private readonly IApplicationLifetimeService _applicationLifetimeService;
    private readonly IProcessLauncher _processLauncher;
    private readonly ICloseGuard? _closeGuard;
    private readonly OperationGate _operationGate;
    private readonly TimeProvider _timeProvider;
    private readonly ILoggingService _logger;

    // What the user ticked or unticked, kept across checks.
    private readonly Dictionary<string, bool> _userChoices = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Prerequisites status.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsWingetMissing), nameof(IsPowerShell7Missing), nameof(PowerShellVersionText),
        nameof(WingetVersionText), nameof(ChocolateyVersionText),
        nameof(HasStatus), nameof(IsStatusCheckFailed))]
    [NotifyCanExecuteChangedFor(nameof(InstallPrerequisitesCommand))]
    private PrerequisitesStatus? _status;

    /// <summary>
    /// Whether prerequisites are being checked.
    /// </summary>
    [ObservableProperty]
    private bool _isChecking;

    /// <summary>
    /// Whether prerequisites are being installed.
    /// </summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(InstallSelectedRuntimesCommand))]
    private bool _isInstalling;

    /// <summary>Whether the runtimes are being looked for.</summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(InstallSelectedRuntimesCommand))]
    private bool _isDetectingRuntimes;

    /// <summary>Whether the runtime list could not be read from the catalogue.</summary>
    [ObservableProperty]
    private bool _areRuntimesUnavailable;

    /// <summary>
    /// Current installation progress message.
    /// </summary>
    [ObservableProperty]
    private string? _progressMessage;

    /// <summary>
    /// Installation log output.
    /// </summary>
    [ObservableProperty]
    private string _logOutput = string.Empty;

    /// <summary>
    /// Initializes a new instance of PrerequisitesViewModel.
    /// </summary>
    public PrerequisitesViewModel(
        IPowerShellBridge powerShellBridge,
        IDialogService dialogService,
        IApplicationLifetimeService? applicationLifetimeService = null,
        IProcessLauncher? processLauncher = null,
        ICloseGuard? closeGuard = null,
        OperationGate? operationGate = null,
        TimeProvider? timeProvider = null,
        ILoggerFactory? loggerFactory = null)
    {
        _powerShellBridge = powerShellBridge;
        _dialogService = dialogService;
        _applicationLifetimeService = applicationLifetimeService ?? new ApplicationLifetimeService();
        _processLauncher = processLauncher ?? new ProcessLauncher();
        _closeGuard = closeGuard;
        _operationGate = operationGate ?? new OperationGate();
        _timeProvider = timeProvider ?? TimeProvider.System;
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<PrerequisitesViewModel>();
    }

    /// <summary>Whether a check found no WinGet, which nothing here can install.</summary>
    public bool IsWingetMissing => Status is { CheckFailed: false, WingetInstalled: false };

    /// <summary>Whether a check found no PowerShell 7 in Program Files.</summary>
    public bool IsPowerShell7Missing => Status is { CheckFailed: false, PowerShell7Installed: false };

    /// <summary>The PowerShell 7 version, or words saying that there is none.</summary>
    public string PowerShellVersionText => VersionText(Status?.PowerShell7Installed, Status?.PowerShellVersion);

    /// <summary>The WinGet version, or words saying that there is none.</summary>
    public string WingetVersionText => VersionText(Status?.WingetInstalled, Status?.WingetVersion);

    /// <summary>The Chocolatey version, or words saying that there is none.</summary>
    public string ChocolateyVersionText => Status?.ChocolateyRefusal is null
        ? VersionText(Status?.ChocolateyInstalled, Status?.ChocolateyVersion)
        : Loc.Status_Refused;

    // The status script reports an absent tool in English: the page words it itself.
    private static string VersionText(bool? installed, string? version)
    {
        // Nothing to say before a check.
        if (installed is null) return string.Empty;

        return installed.Value ? version ?? string.Empty : Loc.Prerequisites_Runtime_NotInstalled;
    }

    /// <summary>Whether the last check could not read the status.</summary>
    public bool IsStatusCheckFailed => Status is { CheckFailed: true };

    /// <summary>Whether a check gave a status to show.</summary>
    public bool HasStatus => Status is { CheckFailed: false };

    /// <summary>The runtimes of the catalogue that a fresh PC may need.</summary>
    public ObservableCollection<RuntimeItemViewModel> Runtimes { get; } = [];

    /// <inheritdoc/>
    public override async Task InitializeAsync()
    {
        IsLoading = true;
        ErrorMessage = null;

        try
        {
            await CheckPrerequisitesAsync();
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
        finally
        {
            IsLoading = false;
        }
    }

    /// <summary>
    /// Checks the status of all prerequisites.
    /// </summary>
    [RelayCommand]
    private async Task CheckPrerequisitesAsync()
    {
        IsChecking = true;
        try
        {
            // The check reads the PATH again before it first waits; its slow part must not
            // hold back the runtimes.
            Task<PrerequisitesStatus> check = _powerShellBridge.CheckPrerequisitesAsync();
            Task runtimes = RefreshRuntimesAsync();
            try
            {
                Status = await check;
            }
            finally
            {
                await runtimes;
            }
        }
        catch (Exception ex)
        {
            Status = new PrerequisitesStatus { CheckFailed = true };
            ErrorMessage = ex.Message;
        }
        finally
        {
            IsChecking = false;
        }
    }

    /// <summary>
    /// Installs all missing prerequisites.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanInstallPrerequisites))]
    private async Task InstallPrerequisitesAsync()
    {
        // Both installations of this page hold the gate under the same owner.
        if (IsInstalling) return;

        if (!_operationGate.TryEnter(this))
        {
            // The page has no error banner: only a dialog reaches the user.
            await _dialogService.ShowInfoAsync(
                Resources.Resources.Prerequisites_Title,
                Resources.Resources.Apps_Error_OperationRunning);
            return;
        }

        IsInstalling = true;
        ProgressMessage = Resources.Resources.Prerequisites_Starting;
        LogOutput = string.Empty;

        try
        {
            bool success = await _powerShellBridge.InstallPrerequisitesAsync(ReportProgress);

            if (success)
            {
                await CheckPrerequisitesAsync();

                // Show restart dialog if some prerequisites still show as not installed
                // This happens because the current process doesn't have the updated PATH
                LogOutput += Environment.NewLine + Resources.Resources.Prerequisites_RestartRequired + Environment.NewLine;

                // The work is over: the question must not count as a running installation
                IsInstalling = false;
                _operationGate.Exit(this);

                bool shouldRestart = await _dialogService.ShowConfirmAsync(
                    Resources.Resources.Prerequisites_Complete,
                    Resources.Resources.Prerequisites_RestartRequired,
                    Resources.Resources.Prerequisites_RestartApp,
                    Resources.Resources.Prerequisites_DismissRestart);

                if (shouldRestart)
                {
                    RestartApplication();
                }
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
            LogOutput += $"Exception: {ex.Message}" + Environment.NewLine;
        }
        finally
        {
            IsInstalling = false;
            _operationGate.Exit(this);
        }
    }

    /// <summary>
    /// Installs the ticked runtimes one after the other.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanInstallSelectedRuntimes))]
    private async Task InstallSelectedRuntimesAsync()
    {
        // A key press executes the command without asking CanExecute.
        if (IsInstalling) return;

        List<RuntimeItemViewModel> selected = Runtimes.Where(row => row.IsSelected && row.CanSelect).ToList();
        if (selected.Count == 0) return;

        if (!_operationGate.TryEnter(this))
        {
            await _dialogService.ShowInfoAsync(Loc.Prerequisites_Title, Loc.Apps_Error_OperationRunning);
            return;
        }

        List<string> failed = [];
        List<string> restart = [];
        Dictionary<string, string?> installed = new(StringComparer.OrdinalIgnoreCase);

        IsInstalling = true;
        LogOutput = string.Empty;

        try
        {
            foreach (RuntimeItemViewModel row in selected)
            {
                row.State = RuntimeState.Installing;
                ReportProgress(string.Format(CultureInfo.CurrentCulture, Loc.Common_InstallingItem, row.Name));

                InstallResult result = await InstallRuntimeAsync(row.Application);
                if (result.Success)
                {
                    installed[row.Application.AppId] = result.InstalledVersion;
                    row.ShowInstalled(result.InstalledVersion);
                    if (result.RestartRequired) restart.Add(row.Name);
                    ReportProgress($"{row.Name}: {Loc.Status_Installed}");
                }
                else
                {
                    failed.Add(row.Name);
                    row.State = RuntimeState.Failed;
                    ReportProgress($"{row.Name}: {result.Message}");
                }
            }

            await InvalidateDetectionAsync();
            await CheckPrerequisitesAsync();

            // The engine verified each installation; a new check may still miss it before a restart.
            foreach (RuntimeItemViewModel row in Runtimes)
            {
                if (installed.TryGetValue(row.Application.AppId, out string? version) &&
                    row.State != RuntimeState.Installed)
                {
                    row.ShowInstalled(version);
                }
                else if (failed.Contains(row.Name) && row.State != RuntimeState.Installed)
                {
                    row.State = RuntimeState.Failed;
                }
            }
        }
        finally
        {
            IsInstalling = false;
            _operationGate.Exit(this);
        }

        // The page has no error banner: only a dialog reaches the user.
        List<string> notices = [];
        if (failed.Count > 0)
        {
            notices.Add(string.Format(CultureInfo.CurrentCulture, Loc.Prerequisites_Runtime_Failures, string.Join(", ", failed)));
        }

        if (failed.Count > 0 && Status is { CheckFailed: false, WingetInstalled: false, ChocolateyUsable: false })
        {
            notices.Add(Loc.Prerequisites_NoPackageManager);
        }

        if (restart.Count > 0)
        {
            notices.Add(string.Format(CultureInfo.CurrentCulture, Loc.Prerequisites_Runtime_RestartWindows, string.Join(", ", restart)));
        }

        if (notices.Count > 0)
        {
            string message = string.Join(Environment.NewLine, notices);
            LogOutput += message + Environment.NewLine;
            await _dialogService.ShowInfoAsync(Loc.Prerequisites_Title, message);
        }
    }

    // WinGet does not count: this cannot install it. An unread or refused state keeps the button.
    private bool CanInstallPrerequisites() =>
        Status is not { CheckFailed: false, PowerShell7Installed: true, ChocolateyUsable: true };

    private bool CanInstallSelectedRuntimes() =>
        !IsInstalling && !IsDetectingRuntimes && Runtimes.Any(row => row.IsSelected && row.CanSelect);

    private async Task<InstallResult> InstallRuntimeAsync(ApplicationModel application)
    {
        try
        {
            return await _powerShellBridge.InstallApplicationAsync(
                application, isDryRun: false, forceUpdate: false, progressCallback: ReportProgress);
        }
        catch (Exception ex)
        {
            _logger.LogError($"Installation of {application.AppId} failed", ex);
            return InstallResult.Failed(ex.Message, string.Empty);
        }
    }

    private async Task InvalidateDetectionAsync()
    {
        try
        {
            await _powerShellBridge.InvalidateUpdateCacheAsync();
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Detection cache invalidation failed: {ex.Message}");
        }
    }

    /// <summary>
    /// Reads the runtimes from the catalogue and looks for each of them.
    /// </summary>
    private async Task RefreshRuntimesAsync()
    {
        IsDetectingRuntimes = true;
        try
        {
            List<ApplicationModel> applications;
            try
            {
                applications = (await _powerShellBridge.GetAllApplicationsAsync() ?? [])
                    .Where(application => application.IsRuntimeBase)
                    .OrderBy(application => application.Name,
                        StringComparer.Create(CultureInfo.InvariantCulture, CompareOptions.NumericOrdering))
                    .ToList();
                AreRuntimesUnavailable = false;
            }
            catch (Exception ex)
            {
                _logger.LogError("The runtime list could not be read", ex);
                AreRuntimesUnavailable = true;
                return;
            }

            ShowRuntimes(applications);
            if (applications.Count == 0) return;

            Dictionary<string, BatchAppStatus>? statuses = null;
            try
            {
                statuses = await _powerShellBridge.GetLiveStatusAsync(applications);
            }
            catch (Exception ex)
            {
                _logger.LogError("The runtimes could not be detected", ex);
            }

            foreach (RuntimeItemViewModel row in Runtimes)
            {
                row.ShowDetection(statuses?.GetValueOrDefault(row.Application.AppId));
                row.IsSelected = row.CanSelect &&
                    _userChoices.GetValueOrDefault(row.Application.AppId, row.IsSelectedByDefault);
            }
        }
        finally
        {
            IsDetectingRuntimes = false;
            InstallSelectedRuntimesCommand.NotifyCanExecuteChanged();
        }
    }

    private void ShowRuntimes(IReadOnlyList<ApplicationModel> applications)
    {
        DateOnly today = DateOnly.FromDateTime(_timeProvider.GetLocalNow().DateTime);

        foreach (RuntimeItemViewModel row in Runtimes)
        {
            row.PropertyChanged -= OnRuntimeChanged;
        }

        Runtimes.Clear();
        foreach (ApplicationModel application in applications)
        {
            RuntimeItemViewModel row = new(application, today);
            row.PropertyChanged += OnRuntimeChanged;
            Runtimes.Add(row);
        }
    }

    private void OnRuntimeChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(RuntimeItemViewModel.IsSelected) || sender is not RuntimeItemViewModel row)
        {
            return;
        }

        // Ticks set by a check are not choices of the user.
        if (!IsDetectingRuntimes && row.CanSelect)
        {
            _userChoices[row.Application.AppId] = row.IsSelected;
        }

        InstallSelectedRuntimesCommand.NotifyCanExecuteChanged();
    }

    private void ReportProgress(string message)
    {
        void Append()
        {
            ProgressMessage = message;
            LogOutput += message + Environment.NewLine;
        }

        System.Windows.Threading.Dispatcher? dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher is null)
        {
            Append();
        }
        else
        {
            dispatcher.BeginInvoke(Append);
        }
    }

    /// <summary>
    /// Clears the log output.
    /// </summary>
    [RelayCommand]
    private void ClearLog()
    {
        LogOutput = string.Empty;
    }

    /// <summary>
    /// Restarts the application to apply environment changes.
    /// </summary>
    private void RestartApplication()
    {
        try
        {
            ApplicationRestart.TryRestart(_closeGuard, _processLauncher, _applicationLifetimeService);
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
    }
}
