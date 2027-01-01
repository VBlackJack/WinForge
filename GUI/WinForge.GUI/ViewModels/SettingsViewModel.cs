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
using System.Globalization;
using System.IO;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinForge.GUI.Configuration;
using WinForge.GUI.Localization;
using WinForge.GUI.Models;
using WinForge.GUI.Resources;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.ViewModels;

/// <summary>One choice of delay for new versions.</summary>
/// <param name="Days">The delay, 0 meaning off.</param>
/// <param name="Label">What the list shows.</param>
public sealed record UpdateDelayOption(int Days, string Label);

/// <summary>
/// ViewModel for the Settings view.
/// Handles theme and language configuration with persistence.
/// </summary>
public partial class SettingsViewModel : ViewModelBase, IDisposable
{
    private readonly IAppSettingsService _settingsService;
    private readonly IThemeService _themeService;
    private readonly IDeploymentHistoryService _historyService;
    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IErrorHistoryService? _errorHistoryService;
    private readonly IApplicationDetectionService? _detectionService;
    private readonly IToastService? _toastService;
    private readonly IApplicationLifetimeService _applicationLifetimeService;
    private readonly IProcessLauncher _processLauncher;
    private readonly IDesktopOpener _desktopOpener;
    private readonly IFileDialogService _fileDialogService;
    private readonly IDialogService _dialogService;
    private readonly IRepositoryPathService _pathService;
    private readonly IScheduledDeploymentService _scheduledDeploymentService;
    private readonly ILoggingService _logger;
    private string _initialLanguageCode = string.Empty;
    private bool _isLoadingSettings;
    private bool _settingsLoaded;
    private bool? _reducedMotionOverride;
    private readonly ICloseGuard? _closeGuard;
    private bool _scheduledTimeEdited;

    // The date the user picked: a recurring schedule may show a later one
    private DateTime _pickedScheduleDate;

    // The settings the page shows: saving its fields over others would lose them
    private AppSettings? _pageSettings;
    private bool _movingScheduleDate;

    private static readonly string[] AcceptedTimeFormats = ["HH:mm", "H:mm"];
    private static readonly TimeSpan DefaultScheduleDelay = TimeSpan.FromHours(1);

    /// <summary>
    /// Available application themes.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<ThemeDescriptor> _availableThemes = [];

    /// <summary>
    /// Selected application theme.
    /// </summary>
    [ObservableProperty]
    private ThemeDescriptor? _selectedTheme;

    /// <summary>
    /// Available application accent tints.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<AccentTintDescriptor> _availableAccentTints = [];

    /// <summary>
    /// Selected application accent tint.
    /// </summary>
    [ObservableProperty]
    private AccentTintDescriptor? _selectedAccentTint;

    /// <summary>
    /// Available languages.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<LanguageOption> _availableLanguages = [];

    /// <summary>
    /// Selected language.
    /// </summary>
    [ObservableProperty]
    private LanguageOption? _selectedLanguage;

    /// <summary>
    /// Whether restart is required for language change.
    /// </summary>
    [ObservableProperty]
    private bool _restartRequired;

    /// <summary>
    /// Status message for settings changes.
    /// </summary>
    [ObservableProperty]
    private string? _statusMessage;

    /// <summary>
    /// Whether the status message tells a success. Any other message is shown as an error.
    /// </summary>
    [ObservableProperty]
    private bool _isStatusSuccess;

    /// <summary>
    /// Whether the status message tells of something done, with something left to see to.
    /// </summary>
    [ObservableProperty]
    private bool _isStatusWarning;

    /// <summary>
    /// WinForge version string.
    /// </summary>
    [ObservableProperty]
    private string _appVersion = string.Empty;

    /// <summary>
    /// Maximum number of parallel installations (1-10).
    /// </summary>
    [ObservableProperty]
    private int _maxParallelInstalls = 5;

    /// <summary>
    /// Maximum number of parallel scans (1-20).
    /// </summary>
    [ObservableProperty]
    private int _maxParallelScans = 8;

    /// <summary>
    /// Update scan timeout in minutes (1-30).
    /// </summary>
    [ObservableProperty]
    private int _updateScanTimeoutMinutes = 5;

    /// <summary>
    /// Days a new version waits before it is offered, 0 meaning off.
    /// </summary>
    [ObservableProperty]
    private int _updateDelayDays;

    /// <summary>
    /// The delays offered, with the current one when a file holds another.
    /// </summary>
    [ObservableProperty]
    private IReadOnlyList<UpdateDelayOption> _updateDelayOptions = [];

    /// <summary>
    /// Whether reduced motion is enabled for accessibility.
    /// </summary>
    [ObservableProperty]
    private bool _reducedMotion;

    /// <summary>
    /// Whether high contrast mode is enabled for accessibility.
    /// </summary>
    [ObservableProperty]
    private bool _isHighContrastEnabled;

    /// <summary>
    /// Available parallel install options.
    /// </summary>
    public int[] ParallelInstallOptions { get; } = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

    /// <summary>
    /// Available parallel scan options.
    /// </summary>
    public int[] ParallelScanOptions { get; } = [1, 2, 4, 6, 8, 10, 12, 16, 20];

    /// <summary>
    /// Available update scan timeout options in minutes.
    /// </summary>
    public int[] UpdateScanTimeoutOptions { get; } = [1, 2, 3, 5, 10, 15, 20, 30];

    private static readonly int[] UpdateDelayChoices = [0, 1, 2, 3, 5, 7, 14, 30, 60, UpdateHoldPolicy.MaximumDelayDays];

    /// <summary>
    /// Collection of scheduled deployments.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<ScheduledDeploymentModel> _scheduledDeployments = [];

    /// <summary>
    /// Currently selected scheduled deployment.
    /// </summary>
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(UpdateScheduledDeploymentCommand))]
    [NotifyCanExecuteChangedFor(nameof(RunScheduledDeploymentNowCommand))]
    [NotifyCanExecuteChangedFor(nameof(RemoveScheduledDeploymentCommand))]
    private ScheduledDeploymentModel? _selectedScheduledDeployment;

    /// <summary>
    /// Whether scheduled deployments are loading.
    /// </summary>
    [ObservableProperty]
    private bool _isLoadingScheduledDeployments;

    /// <summary>
    /// Whether the scheduled deployment feature is available (requires admin).
    /// </summary>
    [ObservableProperty]
    private bool _isScheduledDeploymentsAvailable;

    /// <summary>
    /// Why the schedules could not be listed, shown above the list.
    /// </summary>
    [ObservableProperty]
    private string? _scheduleLoadError;

    /// <summary>
    /// Available profiles for scheduling.
    /// </summary>
    [ObservableProperty]
    private ObservableCollection<string> _availableProfiles = [];

    /// <summary>
    /// Selected profile for new scheduled deployment.
    /// </summary>
    [ObservableProperty]
    private string? _newScheduledProfile;

    /// <summary>
    /// Scheduled time for new deployment.
    /// </summary>
    [ObservableProperty]
    private DateTime _newScheduledTime = DateTime.Now.AddHours(1);

    /// <summary>
    /// Time of day of the new deployment, as typed.
    /// </summary>
    [ObservableProperty]
    private string _newScheduledTimeText = string.Empty;

    /// <summary>
    /// Why the typed time cannot be used, shown next to the field.
    /// </summary>
    [ObservableProperty]
    private string? _scheduledTimeError;

    /// <summary>
    /// Trigger type for new scheduled deployment.
    /// </summary>
    [ObservableProperty]
    private ScheduledTriggerType _newScheduledTriggerType = ScheduledTriggerType.OneTime;

    /// <summary>
    /// Available trigger types for the dropdown.
    /// </summary>
    public ScheduledTriggerOption[] AvailableTriggerTypes { get; } =
    [
        new(ScheduledTriggerType.OneTime, Resources.Resources.ScheduledDeployment_OneTime),
        new(ScheduledTriggerType.Daily, Resources.Resources.ScheduledDeployment_Type_Daily),
        new(ScheduledTriggerType.Weekly, Resources.Resources.ScheduledDeployment_Type_Weekly),
        new(ScheduledTriggerType.AtStartup, Resources.Resources.ScheduledDeployment_AtStartup),
        new(ScheduledTriggerType.AtLogon, Resources.Resources.ScheduledDeployment_AtLogon)
    ];

    #region Error History

    /// <summary>
    /// Recent errors from the error history service.
    /// </summary>
    public ObservableCollection<ErrorHistoryEntry>? RecentErrors => _errorHistoryService?.Errors;

    /// <summary>
    /// Whether there are any errors in history.
    /// </summary>
    [ObservableProperty]
    private bool _hasErrors;

    /// <summary>
    /// Number of errors in history.
    /// </summary>
    [ObservableProperty]
    private int _errorCount;

    /// <summary>
    /// Clears the error history.
    /// </summary>
    [RelayCommand]
    private void ClearErrorHistory()
    {
        StatusMessage = null;
        _errorHistoryService?.ClearErrors();
        ShowSuccess(Resources.Resources.Settings_ErrorsCleared);
        _toastService?.ShowSuccess(Resources.Resources.Settings_ErrorsCleared);
    }

    #endregion

    #region Cache Statistics

    /// <summary>
    /// Number of cached packages.
    /// </summary>
    [ObservableProperty]
    private int _cachePackageCount;

    /// <summary>
    /// Number of cache hits.
    /// </summary>
    [ObservableProperty]
    private int _cacheHits;

    /// <summary>
    /// Number of cache misses.
    /// </summary>
    [ObservableProperty]
    private int _cacheMisses;

    /// <summary>
    /// Cache hit rate as percentage string.
    /// </summary>
    [ObservableProperty]
    private string _cacheHitRate = "0%";

    /// <summary>
    /// Last cache refresh time.
    /// </summary>
    [ObservableProperty]
    private string _lastCacheRefresh = Resources.Resources.Common_NotAvailable;

    /// <summary>
    /// Average detection time.
    /// </summary>
    [ObservableProperty]
    private string _averageDetectionTime = "0 ms";

    /// <summary>
    /// Refreshes cache statistics.
    /// </summary>
    [RelayCommand]
    private void RefreshCacheStatistics()
    {
        if (_detectionService == null) return;

        CacheStatistics stats = _detectionService.GetCacheStatistics();
        CachePackageCount = stats.PackageCount;
        CacheHits = stats.Hits;
        CacheMisses = stats.Misses;

        int total = stats.Hits + stats.Misses;
        CacheHitRate = total > 0
            ? $"{(stats.Hits * 100.0 / total):F1}%"
            : "0%";

        LastCacheRefresh = stats.LastRefresh.HasValue
            ? stats.LastRefresh.Value.ToLocalTime().ToString("g")
            : Resources.Resources.Common_NotAvailable;

        AverageDetectionTime = stats.AverageDetectionTime.TotalMilliseconds > 0
            ? $"{stats.AverageDetectionTime.TotalMilliseconds:F0} ms"
            : "0 ms";
    }

    /// <summary>
    /// Clears the detection cache.
    /// </summary>
    [RelayCommand]
    private void ClearCache()
    {
        _detectionService?.ClearCache();
        RefreshCacheStatistics();
        _toastService?.ShowSuccess(Resources.Resources.Settings_CacheCleared);
    }

    #endregion

    /// <summary>
    /// Initializes a new instance of SettingsViewModel with default services.
    /// Used for XAML design-time support only.
    /// </summary>
    public SettingsViewModel()
        : this(
            CreateDesignTimeService<IAppSettingsService>(() => new AppSettingsService()),
            CreateDesignTimeService<IDeploymentHistoryService>(() => new DeploymentHistoryService()),
            CreateDesignTimeService<IPowerShellBridge>(() => new DesignTimePowerShellBridge()),
            null,
            null,
            null,
            null,
            null,
            null)
    {
    }

    private static T CreateDesignTimeService<T>(Func<T> factory)
    {
        if (!DesignerProperties.GetIsInDesignMode(new DependencyObject()))
        {
            throw new InvalidOperationException("The parameterless SettingsViewModel constructor is design-time only.");
        }

        return factory();
    }

    /// <summary>
    /// Initializes a new instance of SettingsViewModel with injected services.
    /// </summary>
    public SettingsViewModel(
        IAppSettingsService settingsService,
        IDeploymentHistoryService historyService,
        IPowerShellBridge powerShellBridge,
        IThemeService? themeService = null,
        IToastService? toastService = null,
        IErrorHistoryService? errorHistoryService = null,
        IApplicationDetectionService? detectionService = null,
        IApplicationLifetimeService? applicationLifetimeService = null,
        IProcessLauncher? processLauncher = null,
        IFileDialogService? fileDialogService = null,
        IDialogService? dialogService = null,
        IRepositoryPathService? pathService = null,
        IScheduledDeploymentService? scheduledDeploymentService = null,
        ILoggerFactory? loggerFactory = null,
        ICloseGuard? closeGuard = null,
        IDesktopOpener? desktopOpener = null,
        IgnoredUpdateStore? ignoredUpdates = null)
    {
        _closeGuard = closeGuard;
        _pickedScheduleDate = _newScheduledTime.Date;
        _newScheduledTimeText = FormatTime(_newScheduledTime);
        _settingsService = settingsService;
        _themeService = themeService ?? new ThemeService(settingsService);
        _historyService = historyService;
        _powerShellBridge = powerShellBridge;
        _toastService = toastService;
        _errorHistoryService = errorHistoryService;
        _detectionService = detectionService;
        _applicationLifetimeService = applicationLifetimeService ?? new ApplicationLifetimeService();
        _processLauncher = processLauncher ?? new ProcessLauncher();
        _desktopOpener = desktopOpener ?? new DesktopOpener(_processLauncher);
        _fileDialogService = fileDialogService ?? new FileDialogService();
        _dialogService = dialogService ?? new DialogService();
        _pathService = pathService ?? new RepositoryPathService();
        _scheduledDeploymentService = scheduledDeploymentService ?? new ScheduledDeploymentService(powerShellBridge);
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<SettingsViewModel>();

        // Subscribe to error history changes
        if (_errorHistoryService != null)
        {
            _errorHistoryService.ErrorCountChanged += OnErrorCountChanged;
            HasErrors = _errorHistoryService.HasErrors;
            ErrorCount = _errorHistoryService.ErrorCount;
        }

        // Initialize available languages
        AvailableLanguages = new ObservableCollection<LanguageOption>(
            SupportedLocales.Codes.Select(code =>
                new LanguageOption(code, SupportedLocales.DisplayNames[code])));

        // Version will be loaded in InitializeAsync
        AppVersion = "...";

        _ignoredUpdates = ignoredUpdates ?? new IgnoredUpdateStore(settingsService, loggerFactory);
        _ignoredUpdates.Changed += OnIgnoredUpdatesChanged;

        // Load current settings
        LoadCurrentSettings();
    }

    private void OnErrorCountChanged(object? sender, EventArgs e)
    {
        if (_errorHistoryService == null) return;
        HasErrors = _errorHistoryService.HasErrors;
        ErrorCount = _errorHistoryService.ErrorCount;
    }

    /// <inheritdoc/>
    public override async Task InitializeAsync()
    {
        if (!_settingsLoaded)
        {
            LoadCurrentSettings();
        }

        // The view may open long after startup: do not offer a time already gone
        if (!_scheduledTimeEdited && NewScheduledTime < DateTime.Now)
        {
            ResetScheduledTime(DateTime.Now + DefaultScheduleDelay);
        }

        // Load version and scheduled deployments in parallel
        Task<string> versionTask = _powerShellBridge.GetWinForgeVersionAsync();
        Task deploymentsTask = LoadScheduledDeploymentsAsync();

        await Task.WhenAll(versionTask, deploymentsTask, LoadIgnoredUpdatesAsync());
        AppVersion = await versionTask;
    }

    /// <summary>
    /// Loads the current theme and language settings from persisted storage.
    /// </summary>
    private void LoadCurrentSettings()
    {
        _isLoadingSettings = true;
        try
        {
            AppSettings settings = _settingsService.LoadSettings();

            _pageSettings = settings;

            AvailableThemes = new ObservableCollection<ThemeDescriptor>(_themeService.AvailableThemes);
            _themeService.ApplyTheme(settings.ThemeName);
            AvailableAccentTints = new ObservableCollection<AccentTintDescriptor>(_themeService.AvailableAccentTints);
            _themeService.ApplyAccentTint(settings.AccentTintName);
            SelectedTheme = AvailableThemes.FirstOrDefault(theme =>
                    string.Equals(theme.Name, _themeService.CurrentTheme, StringComparison.Ordinal))
                ?? AvailableThemes.First(theme => theme.Name == ThemeNames.Default);
            SelectedAccentTint = AvailableAccentTints.FirstOrDefault(tint =>
                    string.Equals(tint.Name, _themeService.CurrentAccentTint, StringComparison.Ordinal))
                ?? AvailableAccentTints.First(tint => tint.Name == ThemeNames.DefaultAccentTint);

            // Get language from settings
            _initialLanguageCode = settings.LanguageCode;
            SelectedLanguage = AvailableLanguages.FirstOrDefault(l => l.Code == settings.LanguageCode)
                              ?? AvailableLanguages.First();

            // Get parallel installs setting
            MaxParallelInstalls = Math.Clamp(settings.MaxParallelInstalls, 1, 10);
            MaxParallelScans = Math.Clamp(settings.MaxParallelScans, 1, 20);
            UpdateScanTimeoutMinutes = Math.Clamp(settings.UpdateScanTimeoutMinutes, 1, 30);
            ShowUpdateDelay(UpdateHoldPolicy.ClampDelayDays(settings.UpdateDelayDays));
            _reducedMotionOverride = settings.ReducedMotionOverride;
            ReducedMotion = _reducedMotionOverride ?? App.ReducedMotion;
            IsHighContrastEnabled = settings.IsHighContrastEnabled;

            // Apply accessibility immediately
            App.ApplyHighContrastMode(IsHighContrastEnabled);
            App.SetReducedMotionOverride(_reducedMotionOverride);
            // Also after an import or a reset, which replace the ignored updates
            _ignoredUpdates.Reload(settings);
            _settingsLoaded = true;
        }
        finally
        {
            _isLoadingSettings = false;
        }
    }

    /// <summary>
    /// Called when MaxParallelInstalls changes.
    /// </summary>
    partial void OnMaxParallelInstallsChanged(int value)
    {
        if (_isLoadingSettings) return;
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_ParallelInstallsApplied);
        }
    }

    /// <summary>
    /// Called when MaxParallelScans changes.
    /// </summary>
    partial void OnMaxParallelScansChanged(int value)
    {
        if (_isLoadingSettings) return;
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_ParallelScansApplied);
        }
    }

    /// <summary>
    /// Called when UpdateScanTimeoutMinutes changes.
    /// </summary>
    partial void OnUpdateScanTimeoutMinutesChanged(int value)
    {
        if (_isLoadingSettings) return;
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_ScanTimeoutApplied);
        }
    }

    private void ShowUpdateDelay(int days)
    {
        UpdateDelayOptions = UpdateDelayChoices.Append(days)
            .Distinct()
            .Order()
            .Select(choice => new UpdateDelayOption(
                choice,
                choice == 0
                    ? Resources.Resources.Settings_UpdateDelay_Off
                    : choice.ToString(CultureInfo.CurrentCulture)))
            .ToList();
        UpdateDelayDays = days;
    }

    /// <summary>
    /// Called when the delay for new versions changes: what is on screen follows at once.
    /// </summary>
    partial void OnUpdateDelayDaysChanged(int value)
    {
        if (_isLoadingSettings) return;
        if (TrySaveSettings())
        {
            _ignoredUpdates.Reload(_settingsService.LoadSettings());
            ShowSuccess(Resources.Resources.Settings_UpdateDelayApplied);
        }
    }

    /// <summary>
    /// Called when the selected application theme changes.
    /// </summary>
    partial void OnSelectedThemeChanged(ThemeDescriptor? value)
    {
        if (_isLoadingSettings || value is null) return;

        _themeService.ApplyTheme(value.Name);
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_ThemeApplied);
        }
    }

    /// <summary>
    /// Called when the selected application accent tint changes.
    /// </summary>
    partial void OnSelectedAccentTintChanged(AccentTintDescriptor? value)
    {
        if (_isLoadingSettings || value is null) return;

        _themeService.ApplyAccentTint(value.Name);
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_ThemeApplied);
        }
    }

    /// <summary>
    /// Called when reduced motion preference changes.
    /// </summary>
    partial void OnReducedMotionChanged(bool value)
    {
        if (_isLoadingSettings) return;
        _reducedMotionOverride = value;
        App.SetReducedMotionOverride(value);
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_AutoSaved);
        }
    }

    /// <summary>
    /// Called when high contrast mode changes.
    /// </summary>
    partial void OnIsHighContrastEnabledChanged(bool value)
    {
        if (_isLoadingSettings) return;
        App.ApplyHighContrastMode(value);
        if (TrySaveSettings())
        {
            ShowSuccess(Resources.Resources.Settings_AutoSaved);
        }
    }

    /// <summary>
    /// Called when SelectedLanguage changes.
    /// </summary>
    partial void OnSelectedLanguageChanged(LanguageOption? value)
    {
        if (value == null) return;

        // Check if language actually changed from initial
        if (value.Code != _initialLanguageCode)
        {
            RestartRequired = true;
        }
    }

    private static string FormatTime(DateTime time) => time.ToString("t", CultureInfo.CurrentCulture);

    private void ResetScheduledTime(DateTime time)
    {
        _pickedScheduleDate = time.Date;
        NewScheduledTime = time;
        NewScheduledTimeText = FormatTime(time);
        _scheduledTimeEdited = false;
    }

    partial void OnNewScheduledTimeTextChanged(string value)
    {
        _scheduledTimeEdited = true;
        // Not on every key: "1:00" typed on the way to another time must not move the date
        _ = TryGetScheduledTime(out _, moveDate: false);
    }

    partial void OnNewScheduledTimeChanged(DateTime value)
    {
        if (_movingScheduleDate)
        {
            return;
        }

        _pickedScheduleDate = value.Date;
        _ = TryGetScheduledTime(out _);
    }

    /// <summary>
    /// The time box was left: a recurring schedule shows its next occurrence.
    /// </summary>
    public void CommitScheduledTime() => _ = TryGetScheduledTime(out _);

    private void ShowScheduleDate(DateTime date)
    {
        if (NewScheduledTime.Date == date)
        {
            return;
        }

        _movingScheduleDate = true;
        NewScheduledTime = date + NewScheduledTime.TimeOfDay;
        _movingScheduleDate = false;
    }

    partial void OnNewScheduledTriggerTypeChanged(ScheduledTriggerType value) => _ = TryGetScheduledTime(out _);

    /// <summary>
    /// Combines the chosen date with the typed time, or says why it cannot be used.
    /// Startup and logon triggers have no time.
    /// </summary>
    private bool TryGetScheduledTime(out DateTime scheduledTime, bool moveDate = true)
    {
        scheduledTime = NewScheduledTime;
        if (NewScheduledTriggerType is ScheduledTriggerType.AtStartup or ScheduledTriggerType.AtLogon)
        {
            ScheduledTimeError = null;
            return true;
        }

        string[] formats = [CultureInfo.CurrentCulture.DateTimeFormat.ShortTimePattern, .. AcceptedTimeFormats];
        if (!DateTime.TryParseExact(
                NewScheduledTimeText,
                formats,
                CultureInfo.CurrentCulture,
                DateTimeStyles.AllowWhiteSpaces,
                out DateTime typed))
        {
            ScheduledTimeError = string.Format(
                CultureInfo.CurrentCulture,
                Resources.Resources.ScheduledDeployment_InvalidTime,
                FormatTime(DateTime.Today.AddHours(14)));
            return false;
        }

        scheduledTime = _pickedScheduleDate + typed.TimeOfDay;
        int repeatDays = NewScheduledTriggerType switch
        {
            ScheduledTriggerType.Daily => 1,
            ScheduledTriggerType.Weekly => 7,
            _ => 0
        };
        while (repeatDays > 0 && scheduledTime <= DateTime.Now)
        {
            scheduledTime = scheduledTime.AddDays(repeatDays);
        }

        if (moveDate)
        {
            ShowScheduleDate(scheduledTime.Date);
        }

        if (scheduledTime <= DateTime.Now)
        {
            ScheduledTimeError = Resources.Resources.ScheduledDeployment_PastTime;
            return false;
        }

        ScheduledTimeError = null;
        return true;
    }

    /// <summary>
    /// Applies the selected language and saves settings.
    /// </summary>
    [RelayCommand]
    private void ApplyLanguage()
    {
        if (SelectedLanguage == null) return;

        // Save the language setting (will take effect on restart)
        if (!TrySaveSettings()) return;

        // Set the culture for immediate partial effect
        try
        {
            CultureInfo culture = new CultureInfo(SelectedLanguage.Code);
            CultureInfo.CurrentCulture = culture;
            CultureInfo.CurrentUICulture = culture;
            Thread.CurrentThread.CurrentCulture = culture;
            Thread.CurrentThread.CurrentUICulture = culture;
            Resources.Resources.Culture = culture;
        }
        catch
        {
            // Language application is non-critical
        }

        RestartRequired = true;
        ShowSuccess(Resources.Resources.Settings_RestartRequired);
    }

    /// <summary>
    /// Restarts the application to apply language changes.
    /// </summary>
    [RelayCommand]
    private void RestartApplication()
    {
        // A language picked without "Apply" must survive the restart
        if (!TrySaveSettings())
        {
            if (StatusMessage != Resources.Resources.Settings_Reloaded)
            {
                StatusMessage = Resources.Resources.Settings_RestartSaveFailed;
            }

            return;
        }

        try
        {
            ApplicationRestart.TryRestart(_closeGuard, _processLauncher, _applicationLifetimeService);
        }
        catch (Exception ex)
        {
            // A refused elevation prompt ends here
            _logger.LogError("Failed to restart application", ex);
            StatusMessage = string.Format(CultureInfo.CurrentCulture, Resources.Resources.Settings_RestartFailed, ex.Message);
            _toastService?.ShowError(StatusMessage);
        }
    }

    partial void OnStatusMessageChanged(string? value)
    {
        IsStatusSuccess = false;
        IsStatusWarning = false;
    }

    private void ShowSuccess(string message)
    {
        StatusMessage = message;
        IsStatusSuccess = true;
    }

    // A refusal goes as soon as its reason does
    private void ForgetRefusal(string? refusal)
    {
        if (refusal is not null && StatusMessage == refusal)
        {
            StatusMessage = null;
        }
    }

    partial void OnScheduledTimeErrorChanged(string? oldValue, string? newValue) => ForgetRefusal(oldValue);

    partial void OnNewScheduledProfileChanged(string? value)
    {
        ForgetRefusal(Resources.Resources.ScheduledDeployment_SelectProfile);
        ScheduleWarningTask = RefreshScheduleWarningAsync(value);
    }

    /// <summary>
    /// Saves current settings to disk.
    /// </summary>
    private bool TrySaveSettings()
    {
        // Each attempt empties the message: the same text twice is two results, and a screen reader says both
        StatusMessage = null;

        // Load existing settings to preserve fields not managed by this view
        AppSettings settings = _settingsService.LoadSettings();
        if (_pageSettings != null && !ReferenceEquals(settings, _pageSettings))
        {
            // The page shows stand-in values: show the real ones and save nothing
            LoadCurrentSettings();
            StatusMessage = Resources.Resources.Settings_Reloaded;
            _toastService?.ShowError(StatusMessage);
            return false;
        }

        settings.ThemeName = SelectedTheme?.Name ?? ThemeNames.Default;
        settings.AccentTintName = SelectedAccentTint?.Name ?? ThemeNames.DefaultAccentTint;
        settings.IsHighContrastEnabled = IsHighContrastEnabled;
        settings.ReducedMotionOverride = _reducedMotionOverride;
        settings.LanguageCode = SelectedLanguage?.Code ?? SupportedLocales.Default;
        settings.MaxParallelInstalls = MaxParallelInstalls;
        settings.MaxParallelScans = MaxParallelScans;
        settings.UpdateScanTimeoutMinutes = UpdateScanTimeoutMinutes;
        settings.UpdateDelayDays = UpdateDelayDays;

        if (_settingsService.SaveSettings(settings))
        {
            return true;
        }

        string saveFailedMessage = Resources.Resources.Settings_SaveFailed;
        StatusMessage = saveFailedMessage;
        _toastService?.ShowError(saveFailedMessage);
        return false;
    }

    /// <summary>
    /// Clears the deployment history with confirmation.
    /// </summary>
    [RelayCommand]
    private async Task ClearHistoryAsync()
    {
        bool confirmed = await _dialogService.ShowConfirmAsync(
            Resources.Resources.Confirm_ClearHistory_Title,
            Resources.Resources.Confirm_ClearHistory_Message,
            Resources.Resources.Confirm_ClearHistory_Btn,
            Resources.Resources.Common_Cancel);

        if (!confirmed)
        {
            return;
        }

        StatusMessage = null;

        try
        {
            await _historyService.ClearHistoryAsync();
            ShowSuccess(Resources.Resources.Settings_HistoryCleared);
        }
        catch (Exception ex)
        {
            _logger.LogError("Failed to clear deployment history", ex);
            StatusMessage = ex.Message;
            _toastService?.ShowError(StatusMessage);
        }
    }

    /// <summary>
    /// Opens the log folder in Windows Explorer.
    /// </summary>
    [RelayCommand]
    private void OpenLogFolder()
    {
        StatusMessage = null;

        try
        {
            string logFolderPath = _pathService.LogsDirectory;

            // Create the directory if it doesn't exist
            if (!Directory.Exists(logFolderPath))
            {
                Directory.CreateDirectory(logFolderPath);
            }

            _desktopOpener.OpenPath(logFolderPath);
        }
        catch (Exception ex)
        {
            StatusMessage = ex.Message;
        }
    }

    /// <summary>
    /// Opens the GitHub repository in the default browser.
    /// </summary>
    [RelayCommand]
    private void OpenGitHub()
    {
        StatusMessage = null;

        try
        {
            _desktopOpener.OpenLink(ProjectLinks.Repository);
        }
        catch (Exception ex)
        {
            _logger.LogWarning($"Failed to open GitHub: {ex.Message}");
            StatusMessage = string.Format(CultureInfo.CurrentCulture, Resources.Resources.Settings_OpenGitHubFailed, ex.Message);
            _toastService?.ShowError(StatusMessage);
        }
    }

    /// <summary>
    /// Exports settings to a JSON file.
    /// </summary>
    [RelayCommand]
    private async Task ExportSettingsAsync()
    {
        StatusMessage = null;

        try
        {
            string? filePath = await _fileDialogService.ShowSaveAsync(new FileDialogOptions(
                string.Empty,
                FileDialogFilters.Json,
                DefaultFileName: $"WinForge_Settings_{DateTime.Now:yyyyMMdd}",
                DefaultExtension: FileDialogFilters.JsonDefaultExtension));

            if (filePath != null)
            {
                AppSettings settings = _settingsService.LoadSettings();
                string json = System.Text.Json.JsonSerializer.Serialize(settings, new System.Text.Json.JsonSerializerOptions
                {
                    WriteIndented = true
                });
                await File.WriteAllTextAsync(filePath, json);
                ShowSuccess(Resources.Resources.Settings_ExportSuccess);
            }
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.Settings_ExportFailed}: {ex.Message}";
        }
    }

    /// <summary>
    /// Imports settings from a JSON file.
    /// </summary>
    [RelayCommand]
    private async Task ImportSettingsAsync()
    {
        StatusMessage = null;

        try
        {
            string? filePath = await _fileDialogService.ShowOpenAsync(new FileDialogOptions(
                string.Empty,
                FileDialogFilters.Json,
                DefaultExtension: FileDialogFilters.JsonDefaultExtension));

            if (filePath != null)
            {
                string json = await File.ReadAllTextAsync(filePath);
                AppSettings? importedSettings = System.Text.Json.JsonSerializer.Deserialize<AppSettings>(json);

                if (importedSettings != null)
                {
                    if (importedSettings.FavoriteApplicationIds is not { Count: > 0 })
                    {
                        importedSettings.FavoriteApplicationIds = _settingsService.LoadSettings().FavoriteApplicationIds;
                    }

                    if (importedSettings.IgnoredUpdates is not { Count: > 0 })
                    {
                        importedSettings.IgnoredUpdates = _settingsService.LoadSettings().IgnoredUpdates;
                    }

                    importedSettings.ThemeName = ThemeService.NormalizeThemeName(importedSettings.ThemeName);
                    importedSettings.AccentTintName = ThemeService.NormalizeAccentTintName(importedSettings.AccentTintName);
                    if (!_settingsService.SaveSettings(importedSettings))
                    {
                        StatusMessage = Resources.Resources.Settings_SaveFailed;
                        return;
                    }

                    // Reload settings into UI
                    LoadCurrentSettings();
                    ShowSuccess(Resources.Resources.Settings_ImportSuccess);
                    RestartRequired = true;
                }
            }
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.Settings_ImportFailed}: {ex.Message}";
        }
    }

    /// <summary>
    /// Resets all settings to default values.
    /// </summary>
    [RelayCommand]
    private async Task ResetToDefaultsAsync()
    {
        bool confirmed = await _dialogService.ShowConfirmAsync(
            Resources.Resources.Confirm_ResetSettings_Title,
            Resources.Resources.Confirm_ResetSettings_Message,
            Resources.Resources.Confirm_Reset_Btn,
            Resources.Resources.Common_Cancel);

        if (!confirmed)
        {
            return;
        }

        StatusMessage = null;

        try
        {
            AppSettings defaultSettings = _settingsService.CreateDefaultSettings();
            // Favourites and ignored updates are the user's data, not settings
            defaultSettings.FavoriteApplicationIds = _settingsService.LoadSettings().FavoriteApplicationIds;
            defaultSettings.IgnoredUpdates = _settingsService.LoadSettings().IgnoredUpdates;
            if (!_settingsService.SaveSettings(defaultSettings))
            {
                StatusMessage = Resources.Resources.Settings_SaveFailed;
                return;
            }
            LoadCurrentSettings();
            ShowSuccess(Resources.Resources.Settings_ResetSuccess);
            RestartRequired = true;
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.Settings_ResetFailed}: {ex.Message}";
        }
    }

    /// <summary>
    /// Loads scheduled deployments from the system.
    /// </summary>
    [RelayCommand]
    private async Task LoadScheduledDeploymentsAsync()
    {
        try
        {
            IsLoadingScheduledDeployments = true;
            ScheduleLoadError = null;

            ScheduledDeploymentAvailability availability = await _scheduledDeploymentService.GetAvailabilityAsync();
            IsScheduledDeploymentsAvailable = availability.IsAvailable;

            if (!IsScheduledDeploymentsAvailable)
            {
                return;
            }

            // Load available profiles
            List<string> profiles = await _powerShellBridge.GetAvailableProfilesAsync();
            // Emptying the list empties the box of the form: it is touched only when it differs
            if (!AvailableProfiles.SequenceEqual(profiles))
            {
                string? chosen = NewScheduledProfile;
                AvailableProfiles.Clear();
                foreach (string profile in profiles)
                {
                    AvailableProfiles.Add(profile);
                }

                NewScheduledProfile = chosen is not null && profiles.Contains(chosen) ? chosen : null;
            }

            if (AvailableProfiles.Count > 0 && NewScheduledProfile == null)
            {
                NewScheduledProfile = AvailableProfiles[0];
            }
            else
            {
                // The profile may have been edited since it was chosen
                ScheduleWarningTask = RefreshScheduleWarningAsync(NewScheduledProfile);
            }

            IReadOnlyList<ScheduledDeploymentModel> deployments;
            try
            {
                deployments = await _scheduledDeploymentService.GetScheduledDeploymentsAsync();
            }
            catch
            {
                ScheduledDeployments.Clear();
                throw;
            }

            // Nothing is awaited from here on: two loads that overlap cannot double the rows
            ScheduledDeployments.Clear();
            foreach (ScheduledDeploymentModel deployment in deployments)
            {
                ScheduledDeployments.Add(deployment);
            }
        }
        catch (Exception ex)
        {
            ScheduleLoadError = $"{Resources.Resources.ScheduledDeployment_LoadError}: {ex.Message}";
        }
        finally
        {
            IsLoadingScheduledDeployments = false;
        }
    }

    /// <summary>
    /// Creates a new scheduled deployment.
    /// </summary>
    [RelayCommand]
    private async Task CreateScheduledDeploymentAsync()
    {
        StatusMessage = null;

        if (string.IsNullOrEmpty(NewScheduledProfile))
        {
            StatusMessage = Resources.Resources.ScheduledDeployment_SelectProfile;
            return;
        }

        if (!TryGetScheduledTime(out DateTime scheduledTime))
        {
            StatusMessage = ScheduledTimeError;
            return;
        }

        try
        {
            string? deploymentId = await _scheduledDeploymentService.CreateScheduledDeploymentAsync(
                NewScheduledProfile,
                scheduledTime,
                NewScheduledTriggerType);

            if (!string.IsNullOrEmpty(deploymentId))
            {
                ShowSuccess(Resources.Resources.ScheduledDeployment_Created);
                await LoadScheduledDeploymentsAsync();
            }
            else
            {
                StatusMessage = Resources.Resources.ScheduledDeployment_CreateError;
            }
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.ScheduledDeployment_CreateError}: {ex.Message}";
        }
    }

    /// <summary>
    /// Removes the selected scheduled deployment.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanActOnSchedule))]
    private async Task RemoveScheduledDeploymentAsync()
    {
        if (IsScheduleActionRunning || SelectedScheduledDeployment is not { } selected)
        {
            return;
        }

        IsScheduleActionRunning = true;
        try
        {
            await ConfirmAndRemoveAsync(selected.Id);
        }
        finally
        {
            IsScheduleActionRunning = false;
        }
    }

    private async Task ConfirmAndRemoveAsync(string id)
    {
        bool confirmed = await _dialogService.ShowConfirmAsync(
            Resources.Resources.ScheduledDeployment_ConfirmRemoveTitle,
            Resources.Resources.ScheduledDeployment_ConfirmRemove,
            Resources.Resources.Confirm_Delete_Btn,
            Resources.Resources.Common_Cancel);

        if (!confirmed)
        {
            return;
        }

        StatusMessage = null;

        try
        {
            await _scheduledDeploymentService.RemoveScheduledDeploymentAsync(id);
            ShowSuccess(Resources.Resources.ScheduledDeployment_Removed);
            await LoadScheduledDeploymentsAsync();
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.ScheduledDeployment_RemoveError}: {ex.Message}";
        }
    }

    /// <summary>
    /// Runs the selected scheduled deployment immediately.
    /// </summary>
    [RelayCommand(CanExecute = nameof(CanActOnSchedule))]
    private async Task RunScheduledDeploymentNowAsync()
    {
        if (IsScheduleActionRunning || SelectedScheduledDeployment is not { } selected)
        {
            return;
        }

        IsScheduleActionRunning = true;
        StatusMessage = null;

        try
        {
            await _scheduledDeploymentService.StartScheduledDeploymentAsync(selected.Id);
            ShowSuccess(Resources.Resources.ScheduledDeployment_Started);
            await LoadScheduledDeploymentsAsync();
            SelectSchedule(selected.Id);
        }
        catch (Exception ex)
        {
            StatusMessage = $"{Resources.Resources.ScheduledDeployment_StartError}: {ex.Message}";
        }
        finally
        {
            IsScheduleActionRunning = false;
        }
    }

    #region IDisposable

    private bool _disposed;

    /// <summary>
    /// Releases all resources used by the SettingsViewModel.
    /// </summary>
    public void Dispose()
    {
        Dispose(disposing: true);
        GC.SuppressFinalize(this);
    }

    /// <summary>
    /// Releases managed and unmanaged resources.
    /// </summary>
    /// <param name="disposing">True if disposing managed resources.</param>
    protected virtual void Dispose(bool disposing)
    {
        if (_disposed) return;

        if (disposing)
        {
            // Unsubscribe from error history events
            if (_errorHistoryService != null)
            {
                _errorHistoryService.ErrorCountChanged -= OnErrorCountChanged;
            }

            _ignoredUpdates.Changed -= OnIgnoredUpdatesChanged;
        }

        _disposed = true;
    }

    #endregion
}

/// <summary>
/// Represents a language option.
/// </summary>
public class LanguageOption
{
    /// <summary>
    /// ISO language code (e.g., "en", "fr").
    /// </summary>
    public string Code { get; }

    /// <summary>
    /// Display name (e.g., "English", "Français").
    /// </summary>
    public string DisplayName { get; }

    public LanguageOption(string code, string displayName)
    {
        Code = code;
        DisplayName = displayName;
    }

    public override string ToString() => DisplayName;
}
