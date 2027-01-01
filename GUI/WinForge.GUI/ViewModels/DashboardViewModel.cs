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
using System.ComponentModel;
using System.IO;
using System.Text.Json;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using CommunityToolkit.Mvvm.Messaging;
using WinForge.GUI.Exceptions;
using WinForge.GUI.Helpers;
using WinForge.GUI.Messages;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;

namespace WinForge.GUI.ViewModels;

/// <summary>
/// ViewModel for the Dashboard view.
/// Displays a hero section with system status, stats, and quick navigation.
/// </summary>
public partial class DashboardViewModel : ViewModelBase
{
    private const int MaxRecentHistory = 5;

    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IDeploymentHistoryService _historyService;
    private readonly IAppSettingsService _settingsService;
    private readonly IAppScanCoordinator? _scanCoordinator;
    private readonly IUpdateScanStateService? _updateScanStateService;
    private readonly IgnoredUpdateStore _ignoredUpdates;
    private List<ApplicationModel>? _scannedApplications;
    private readonly ILoggingService _logger;

    #region Hero Section Properties

    /// <summary>
    /// Current state of the dashboard hero section.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HeroTitle))]
    [NotifyPropertyChangedFor(nameof(HeroSubtitle))]
    [NotifyPropertyChangedFor(nameof(IsChecking))]
    [NotifyPropertyChangedFor(nameof(IsReady))]
    [NotifyPropertyChangedFor(nameof(NeedsPrerequisites))]
    [NotifyPropertyChangedFor(nameof(HasUpdatesAvailable))]
    [NotifyPropertyChangedFor(nameof(CanStartDeployment))]
    private DashboardState _currentState = DashboardState.Checking;

    /// <summary>
    /// Number of missing prerequisites.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HeroTitle))]
    private int _missingPrerequisitesCount;

    /// <summary>
    /// Current phase text during checking state.
    /// </summary>
    [ObservableProperty]
    private string _checkingPhaseText = string.Empty;

    /// <summary>
    /// Title for the hero section based on current state.
    /// </summary>
    public string HeroTitle => CurrentState switch
    {
        DashboardState.Checking => CheckingPhaseText,
        DashboardState.NeedPrereqs => string.Format(Resources.Resources.Dashboard_Hero_NeedPrereqs, MissingPrerequisitesCount),
        DashboardState.Ready => Resources.Resources.Dashboard_Hero_Ready,
        DashboardState.HasUpdates => string.Format(Resources.Resources.Dashboard_Hero_HasUpdates, UpdateCount),
        _ => Resources.Resources.Dashboard_Hero_Checking
    };

    /// <summary>
    /// Subtitle for the hero section based on current state.
    /// </summary>
    public string HeroSubtitle => CurrentState switch
    {
        DashboardState.Checking => Resources.Resources.Dashboard_Phase_LoadingInfo,
        DashboardState.NeedPrereqs => Resources.Resources.Dashboard_Hero_Subtitle_Prereqs,
        DashboardState.Ready => Resources.Resources.Dashboard_Hero_Subtitle_Ready,
        DashboardState.HasUpdates => Resources.Resources.Dashboard_Hero_Subtitle_Updates,
        _ => string.Empty
    };

    /// <summary>
    /// Whether the dashboard is in checking state.
    /// </summary>
    public bool IsChecking => CurrentState == DashboardState.Checking;

    /// <summary>
    /// Whether the system is ready for deployment.
    /// </summary>
    public bool IsReady => CurrentState == DashboardState.Ready || CurrentState == DashboardState.HasUpdates;

    /// <summary>
    /// Whether prerequisites are missing.
    /// </summary>
    public bool NeedsPrerequisites => CurrentState == DashboardState.NeedPrereqs;

    /// <summary>
    /// Whether updates are available.
    /// </summary>
    public bool HasUpdatesAvailable => CurrentState == DashboardState.HasUpdates;

    /// <summary>
    /// Whether deployment can be started.
    /// </summary>
    public bool CanStartDeployment => CurrentState == DashboardState.Ready || CurrentState == DashboardState.HasUpdates;

    #endregion

    #region System Info Properties

    /// <summary>
    /// WinForge version.
    /// </summary>
    [ObservableProperty]
    private string _appVersion = string.Empty;

    /// <summary>
    /// Computer hostname.
    /// </summary>
    [ObservableProperty]
    private string _hostname = string.Empty;

    /// <summary>
    /// Operating system name.
    /// </summary>
    [ObservableProperty]
    private string _oSName = string.Empty;

    /// <summary>
    /// Operating system build number.
    /// </summary>
    [ObservableProperty]
    private string _oSBuild = string.Empty;

    /// <summary>
    /// Whether running as administrator.
    /// </summary>
    [ObservableProperty]
    private bool _isAdmin;

    /// <summary>
    /// Admin status display text (localized).
    /// </summary>
    [ObservableProperty]
    private string _adminStatus = string.Empty;

    /// <summary>
    /// Whether Winget is installed.
    /// </summary>
    [ObservableProperty]
    private bool _wingetInstalled;

    /// <summary>
    /// Winget version or localized "Not installed".
    /// </summary>
    [ObservableProperty]
    private string _wingetVersion = string.Empty;

    /// <summary>
    /// Whether Chocolatey is installed.
    /// </summary>
    [ObservableProperty]
    private bool _chocolateyInstalled;

    /// <summary>
    /// Chocolatey version or localized "Not installed".
    /// </summary>
    [ObservableProperty]
    private string _chocolateyVersion = string.Empty;

    /// <summary>
    /// Whether Chocolatey is installed and may be run.
    /// </summary>
    [ObservableProperty]
    private bool _chocolateyUsable;

    /// <summary>
    /// Why the installed Chocolatey is not run, or null.
    /// </summary>
    [ObservableProperty]
    private string? _chocolateyRefusal;

    /// <summary>
    /// Whether PowerShell 7+ is installed.
    /// </summary>
    [ObservableProperty]
    private bool _powerShellInstalled;

    /// <summary>
    /// PowerShell version or localized "Not installed".
    /// </summary>
    [ObservableProperty]
    private string _powerShellVersion = string.Empty;

    #endregion

    #region Stats Properties

    /// <summary>
    /// Number of available profiles.
    /// </summary>
    [ObservableProperty]
    private int _profileCount;

    /// <summary>
    /// Number of available applications.
    /// </summary>
    [ObservableProperty]
    private int _appCount;

    /// <summary>
    /// Number of available updates.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HeroTitle))]
    private int _updateCount;

    #endregion

    #region Scan Properties

    /// <summary>
    /// Whether currently scanning for updates.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsNotScanning))]
    [NotifyPropertyChangedFor(nameof(ScanButtonText))]
    private bool _isScanning;

    /// <summary>
    /// Current scan progress (number of apps scanned).
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ScanButtonText))]
    private int _scanProgress;

    /// <summary>
    /// Total number of apps to scan.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ScanButtonText))]
    private int _scanTotal;

    /// <summary>
    /// Inverse of IsScanning for button enabling.
    /// </summary>
    public bool IsNotScanning => !IsScanning;

    /// <summary>
    /// Text for the scan button (localized).
    /// </summary>
    public string ScanButtonText => IsScanning
        ? string.Format(Resources.Resources.Dashboard_Scan_Progress, ScanProgress, ScanTotal)
        : Resources.Resources.Dashboard_Scan_Button;

    /// <summary>
    /// Timestamp of the last scan.
    /// </summary>
    [ObservableProperty]
    private DateTime? _lastScanTime;

    /// <summary>
    /// Formatted string for last scan time (localized).
    /// </summary>
    public string LastScanDisplay
    {
        get
        {
            if (!LastScanTime.HasValue) return string.Empty;
            TimeSpan elapsed = DateTime.Now - LastScanTime.Value;
            if (elapsed.TotalSeconds < 60)
                return Resources.Resources.Dashboard_LastCheck_JustNow;
            if (elapsed.TotalMinutes < 60)
                return string.Format(Resources.Resources.Dashboard_LastCheck_MinutesAgo, (int)elapsed.TotalMinutes);
            return string.Format(Resources.Resources.Dashboard_LastCheck_HoursAgo, (int)elapsed.TotalHours);
        }
    }

    /// <summary>
    /// Reads the age of the last check again: time passes without any property changing.
    /// </summary>
    public void RefreshLastScanDisplay() => OnPropertyChanged(nameof(LastScanDisplay));

    #endregion

    #region History Properties

    /// <summary>
    /// Recent deployment history entries.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<DeploymentHistoryEntry> _recentDeployments = [];

    /// <summary>
    /// Whether there are any recent deployments.
    /// </summary>
    public bool HasRecentDeployments => RecentDeployments.Count > 0;

    #endregion

    /// <summary>
    /// Initializes a new instance of DashboardViewModel.
    /// </summary>
    public DashboardViewModel(
        IPowerShellBridge powerShellBridge,
        IDeploymentHistoryService historyService,
        IAppSettingsService settingsService,
        IAppScanCoordinator? scanCoordinator = null,
        IUpdateScanStateService? updateScanStateService = null,
        ILoggerFactory? loggerFactory = null,
        CatalogRefresher? catalogRefresher = null,
        IgnoredUpdateStore? ignoredUpdates = null)
    {
        _powerShellBridge = powerShellBridge;
        _historyService = historyService;
        _settingsService = settingsService;
        _scanCoordinator = scanCoordinator;
        _updateScanStateService = updateScanStateService;
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<DashboardViewModel>();
        _ignoredUpdates = ignoredUpdates ?? new IgnoredUpdateStore(settingsService, loggerFactory);
        _ignoredUpdates.Changed += OnIgnoredUpdatesChanged;

        if (catalogRefresher is not null)
        {
            // Not Changed: the old catalogue is still served then, until a running operation ends
            catalogRefresher.Invalidated += (_, _) => RefreshCountsAsync().SafeFireAndForget(onException: LogCountsFailure);
        }
    }

    /// <summary>
    /// Initializes a new instance with just the PowerShell bridge.
    /// </summary>
    public DashboardViewModel(IPowerShellBridge powerShellBridge)
        : this(
            powerShellBridge,
            CreateDesignTimeService<IDeploymentHistoryService>(() => new DeploymentHistoryService()),
            CreateDesignTimeService<IAppSettingsService>(() => new AppSettingsService()))
    {
    }

    private static T CreateDesignTimeService<T>(Func<T> factory)
    {
        if (!DesignerProperties.GetIsInDesignMode(new DependencyObject()))
        {
            throw new InvalidOperationException("This DashboardViewModel constructor is design-time only.");
        }

        return factory();
    }

    /// <inheritdoc/>
    public override async Task InitializeAsync()
    {
        IsLoading = true;
        ErrorMessage = null;
        CurrentState = DashboardState.Checking;

        try
        {
            // Phase 1: Load basic information
            CheckingPhaseText = Resources.Resources.Dashboard_Phase_LoadingInfo;
            OnPropertyChanged(nameof(HeroTitle));

            AppVersion = await _powerShellBridge.GetWinForgeVersionAsync();
            await LoadSystemInfoAsync();

            await LoadCountsAsync();

            // Load recent deployments
            await RefreshHistoryAsync();

            // Phase 2: Check prerequisites
            CheckingPhaseText = Resources.Resources.Dashboard_Phase_CheckingPrereqs;
            OnPropertyChanged(nameof(HeroTitle));

            await LoadPrerequisitesStatusAsync();

            // Determine state based on prerequisites
            // Only WinGet is needed to go on: PowerShell 7 is an optional tool.
            // A failed check proves no absence and blocks nothing.
            int missingCount = WingetInstalled || ArePrerequisitesUnknown ? 0 : 1;

            MissingPrerequisitesCount = missingCount;

            if (missingCount > 0)
            {
                CurrentState = DashboardState.NeedPrereqs;
            }
            else
            {
                // Show Ready state immediately, then scan in background
                CurrentState = DashboardState.Ready;

                // Phase 3: Scan for updates in background (non-blocking)
                ScanForUpdatesInBackgroundAsync().SafeFireAndForget();
            }
        }
        catch (PowerShellBridgeException ex)
        {
            ErrorMessage = $"PowerShell error: {ex.Message}";
            CurrentState = DashboardState.Ready;
            _logger.LogError("PowerShellBridgeException in InitializeAsync", ex);
        }
        catch (DetectionException ex)
        {
            ErrorMessage = $"Detection error: {ex.Message}";
            CurrentState = DashboardState.Ready;
            _logger.LogError("DetectionException in InitializeAsync", ex);
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
            CurrentState = DashboardState.Ready;
            _logger.LogError("Unexpected exception in InitializeAsync", ex);
        }
        finally
        {
            IsLoading = false;
        }
    }

    /// <summary>
    /// Loads system information.
    /// </summary>
    private async Task LoadSystemInfoAsync()
    {
        try
        {
            SystemInfoModel systemInfo = await _powerShellBridge.GetSystemInfoAsync();
            if (systemInfo != null)
            {
                Hostname = !string.IsNullOrEmpty(systemInfo.Hostname) ? systemInfo.Hostname : Environment.MachineName;
                OSName = !string.IsNullOrEmpty(systemInfo.WindowsVersion) ? systemInfo.WindowsVersion : "Windows";
                OSBuild = !string.IsNullOrEmpty(systemInfo.WindowsBuild) ? systemInfo.WindowsBuild : Resources.Resources.Common_Unknown;
                IsAdmin = systemInfo.IsAdministrator;
                AdminStatus = IsAdmin ? Resources.Resources.Common_Yes : Resources.Resources.Common_No;
            }
            else
            {
                SetSystemInfoDefaults();
            }
        }
        catch
        {
            SetSystemInfoDefaults();
        }
    }

    private void SetSystemInfoDefaults()
    {
        Hostname = Environment.MachineName;
        OSName = "Windows";
        OSBuild = Environment.OSVersion.Version.Build.ToString();
        IsAdmin = false;
        AdminStatus = Resources.Resources.Common_No;
    }

    /// <summary>
    /// Loads prerequisites status.
    /// </summary>
    private async Task LoadPrerequisitesStatusAsync()
    {
        try
        {
            PrerequisitesStatus prereqStatus = await _powerShellBridge.CheckPrerequisitesAsync();
            if (prereqStatus is { CheckFailed: false })
            {
                ArePrerequisitesUnknown = false;
                PowerShellInstalled = prereqStatus.PowerShell7Installed;
                PowerShellVersion = prereqStatus.PowerShell7Installed
                    ? (!string.IsNullOrEmpty(prereqStatus.PowerShellVersion) ? prereqStatus.PowerShellVersion : "7+")
                    : Resources.Resources.Status_Missing;

                WingetInstalled = prereqStatus.WingetInstalled;
                WingetVersion = prereqStatus.WingetInstalled
                    ? (!string.IsNullOrEmpty(prereqStatus.WingetVersion) ? prereqStatus.WingetVersion : Resources.Resources.Status_Installed)
                    : Resources.Resources.Status_Missing;

                ChocolateyInstalled = prereqStatus.ChocolateyInstalled;
                ChocolateyUsable = prereqStatus.ChocolateyUsable;
                ChocolateyRefusal = prereqStatus.ChocolateyRefusal;
                ChocolateyVersion = prereqStatus.ChocolateyInstalled
                    ? (!string.IsNullOrEmpty(prereqStatus.ChocolateyVersion) ? prereqStatus.ChocolateyVersion : Resources.Resources.Status_Installed)
                    : Resources.Resources.Status_Missing;
                if (prereqStatus.ChocolateyRefusal != null)
                {
                    ChocolateyVersion = Resources.Resources.Status_Refused;
                }
            }
            else
            {
                SetPrerequisitesUnknown();
            }
        }
        catch
        {
            SetPrerequisitesUnknown();
        }
    }

    /// <summary>Whether the tools could not be checked.</summary>
    [ObservableProperty]
    private bool _arePrerequisitesUnknown;

    /// <summary>Reads the dashboard again after a failed check.</summary>
    [RelayCommand]
    private Task CheckPrerequisitesAgainAsync() => InitializeAsync();

    private void SetPrerequisitesUnknown()
    {
        ArePrerequisitesUnknown = true;
        PowerShellInstalled = false;
        PowerShellVersion = Resources.Resources.Common_Unknown;
        WingetInstalled = false;
        WingetVersion = Resources.Resources.Common_Unknown;
        ChocolateyInstalled = false;
        ChocolateyUsable = false;
        ChocolateyRefusal = null;
        ChocolateyVersion = Resources.Resources.Common_Unknown;
    }

    /// <summary>
    /// Reads again what other pages can change: the recent deployments and the numbers of profiles
    /// and applications. Called each time the dashboard is shown; the tools and the updates keep their last check.
    /// </summary>
    public async Task RefreshAsync()
    {
        // A delay may have ended without a scan
        _ignoredUpdates.Reevaluate();
        await RefreshHistoryAsync();
        await RefreshCountsAsync();
    }

    private async Task RefreshCountsAsync()
    {
        try
        {
            await LoadCountsAsync();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            // The last known numbers stay
            LogCountsFailure(ex);
        }
    }

    private void LogCountsFailure(Exception ex) =>
        _logger.LogError("The numbers of profiles and applications could not be read", ex);

    private async Task LoadCountsAsync()
    {
        List<string> profiles = await _powerShellBridge.GetAvailableProfilesAsync();
        ProfileCount = profiles.Count;

        List<ApplicationModel> apps = await _powerShellBridge.GetAllApplicationsAsync();
        AppCount = apps.Count;
    }

    /// <summary>
    /// Reads the recent deployments again.
    /// </summary>
    private async Task RefreshHistoryAsync()
    {
        try
        {
            List<DeploymentHistoryEntry> history = await _historyService.GetRecentHistoryAsync(MaxRecentHistory);
            RecentDeployments = new ObservableCollection<DeploymentHistoryEntry>(history);
        }
        catch (Exception ex)
        {
            _logger.LogError("Deployment history could not be read; the original file was preserved", ex);
            ErrorMessage = ex.Message;
        }

        OnPropertyChanged(nameof(HasRecentDeployments));
    }

    /// <summary>
    /// Performs the update scan in the background without blocking initialization.
    /// Updates dashboard state when complete.
    /// </summary>
    private Task ScanForUpdatesInBackgroundAsync() => ScanDashboardUpdatesAsync(forceRefresh: false);

    /// <summary>
    /// Scans for available updates from the dashboard.
    /// </summary>
    [RelayCommand]
    private Task ScanUpdatesAsync() => ScanDashboardUpdatesAsync(forceRefresh: true);

    private async Task ScanDashboardUpdatesAsync(bool forceRefresh)
    {
        if (IsScanning) return;

        IsScanning = true;
        UpdateCount = 0;
        ScanProgress = 0;
        ScanTotal = 0;

        try
        {
            if (_scanCoordinator is null)
            {
                _logger.LogWarning("Dashboard update scan skipped because no scan coordinator is available");
                ApplyDashboardScanResult(0);
                return;
            }

            _updateScanStateService?.PublishUpdateScanStarted();
            List<ApplicationModel> allApplications = await _powerShellBridge.GetAllApplicationsAsync();

            if (allApplications.Count == 0)
            {
                ApplyDashboardScanResult(0);
                _updateScanStateService?.PublishUpdateScanCompleted(allApplications, 0);
                return;
            }

            int timeoutMinutes = Math.Clamp(_settingsService.LoadSettings().UpdateScanTimeoutMinutes, 1, 30);
            using CancellationTokenSource timeoutSource = new CancellationTokenSource(TimeSpan.FromMinutes(timeoutMinutes));
            if (forceRefresh)
            {
                await InvalidateUpdateCacheBestEffortAsync();
            }

            Progress<AppOperationProgress> progress = new Progress<AppOperationProgress>(operationProgress =>
            {
                ScanProgress = operationProgress.Completed;
                ScanTotal = operationProgress.Total;
            });

            // Tracked here too, to count again when a choice changes without a scan
            allApplications.ForEach(_ignoredUpdates.Track);
            AppScanResult result = await _scanCoordinator.ScanAsync(
                allApplications,
                progress,
                timeoutSource.Token);

            _scannedApplications = allApplications;
            ApplyDashboardScanResult(result.UpdatesAvailableCount);
            _updateScanStateService?.PublishUpdateScanCompleted(allApplications, result.UpdatesAvailableCount);
        }
        catch (OperationCanceledException)
        {
            _logger.LogWarning("Dashboard update scan timed out or was cancelled");
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Dashboard update scan failed: {ex.Message}");
        }
        finally
        {
            IsScanning = false;
        }
    }

    private async Task InvalidateUpdateCacheBestEffortAsync()
    {
        try
        {
            await _powerShellBridge.InvalidateUpdateCacheAsync();
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Dashboard update cache invalidation failed: {ex.Message}");
        }
    }

    private void ApplyDashboardScanResult(int updateCount)
    {
        LastScanTime = DateTime.Now;
        OnPropertyChanged(nameof(LastScanDisplay));
        ShowUpdateCount(updateCount);
    }

    // A scan under way counts at its end, with the choice already applied
    private void OnIgnoredUpdatesChanged(object? sender, EventArgs e)
    {
        if (!IsScanning && _scannedApplications is not null)
        {
            ShowUpdateCount(_scannedApplications.Count(InstalledState.IsUpdatable));
        }
    }

    private void ShowUpdateCount(int updateCount)
    {
        UpdateCount = updateCount;

        if (CurrentState == DashboardState.Ready || CurrentState == DashboardState.HasUpdates)
        {
            CurrentState = updateCount > 0 ? DashboardState.HasUpdates : DashboardState.Ready;
        }
    }

    /// <summary>
    /// Navigates to the Prerequisites view.
    /// </summary>
    [RelayCommand]
    private void NavigateToPrerequisites()
    {
        WeakReferenceMessenger.Default.Send(new NavigateMessage(ViewIndex.Prerequisites));
    }

    /// <summary>
    /// Navigates to the Apps view.
    /// </summary>
    [RelayCommand]
    private void NavigateToApps()
    {
        WeakReferenceMessenger.Default.Send(new NavigateMessage(ViewIndex.Apps));
    }

    /// <summary>
    /// Navigates to the Deployment view for profile selection.
    /// </summary>
    [RelayCommand]
    private void NavigateToProfiles()
    {
        WeakReferenceMessenger.Default.Send(new NavigateMessage(ViewIndex.Deployment));
    }

    /// <summary>
    /// Navigates to the Apps view with updates filter.
    /// </summary>
    [RelayCommand]
    private void ViewUpdates()
    {
        WeakReferenceMessenger.Default.Send(new NavigateMessage(ViewIndex.Apps));
        WeakReferenceMessenger.Default.Send(new ApplyFilterMessage(StatusFilterOption.HasUpdates, triggerScan: true));
    }

    /// <summary>
    /// Starts the deployment process by navigating to the deployment view.
    /// </summary>
    [RelayCommand]
    private void StartDeployment()
    {
        WeakReferenceMessenger.Default.Send(new NavigateMessage(ViewIndex.Apps));
    }
}
