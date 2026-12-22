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
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Models;
using WinForge.GUI.Services;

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

    /// <summary>
    /// Prerequisites status.
    /// </summary>
    [ObservableProperty]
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
    private bool _isInstalling;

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
        OperationGate? operationGate = null)
    {
        _powerShellBridge = powerShellBridge;
        _dialogService = dialogService;
        _applicationLifetimeService = applicationLifetimeService ?? new ApplicationLifetimeService();
        _processLauncher = processLauncher ?? new ProcessLauncher();
        _closeGuard = closeGuard;
        _operationGate = operationGate ?? new OperationGate();
    }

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
            Status = await _powerShellBridge.CheckPrerequisitesAsync();
        }
        catch (Exception ex)
        {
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
    [RelayCommand]
    private async Task InstallPrerequisitesAsync()
    {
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
            bool success = await _powerShellBridge.InstallPrerequisitesAsync(msg =>
            {
                System.Windows.Application.Current.Dispatcher.BeginInvoke(() =>
                {
                    ProgressMessage = msg;
                    LogOutput += msg + Environment.NewLine;
                });
            });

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
