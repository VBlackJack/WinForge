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

using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using Microsoft.Extensions.DependencyInjection;
using WinForge.GUI.Configuration;
using WinForge.GUI.Helpers;
using WinForge.GUI.Resources;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.Views;
using Wpf.Ui.Appearance;

namespace WinForge.GUI;

/// <summary>
/// Application entry point.
/// </summary>
public partial class App : Application
{
    private const int AnimationFastMs = 150;
    private const int AnimationNormalMs = 300;
    private const int AnimationSlowMs = 500;
    private const int AnimationMicroMs = 50;

    private static IRepositoryPathService? _bootstrapPathService;
    private ISingleInstanceLock? _instanceLock;
    private static bool? _reducedMotionOverride;
    private static readonly UTF8Encoding StartupLogEncoding = new(encoderShouldEmitUTF8Identifier: false);

    /// <summary>
    /// Gets the service provider for dependency injection.
    /// Thread-safe initialization with defensive null check.
    /// </summary>
    private static IServiceProvider? _services;
    public static IServiceProvider Services
    {
        get => _services ?? throw new InvalidOperationException(
            "Services not initialized. Ensure OnStartup has completed before accessing Services.");
        private set => _services = value;
    }

    /// <summary>
    /// Gets whether services have been initialized.
    /// Use this to safely check before accessing Services during startup.
    /// </summary>
    public static bool IsServicesInitialized => _services != null;

    /// <summary>
    /// Gets whether reduced motion is enabled.
    /// Uses user override when available, otherwise follows system preference.
    /// </summary>
    public static bool ReducedMotion => _reducedMotionOverride ?? AnimationHelper.ReducedMotion;

    /// <summary>
    /// Sets the user override for reduced motion and reapplies animation resources.
    /// </summary>
    /// <param name="enabled">True/False to force a value, null to follow system preference.</param>
    internal static void SetReducedMotionOverride(bool? enabled)
    {
        _reducedMotionOverride = enabled;
        ApplyAnimationResources(ReducedMotion);
    }

    /// <summary>
    /// Gets a service from the DI container.
    /// Throws InvalidOperationException if services are not yet initialized.
    /// </summary>
    public static T GetService<T>() where T : class
    {
        if (_services == null)
        {
            throw new InvalidOperationException(
                $"Cannot resolve service {typeof(T).Name}: Services not initialized.");
        }
        return _services.GetRequiredService<T>();
    }

    private static IServiceProvider ConfigureServices()
    {
        ServiceCollection services = new ServiceCollection();
        services.AddWinForgeServices();
        services.AddSingleton<ICloseGuard, CloseGuard>();

        return services.BuildServiceProvider();
    }

    /// <summary>
    /// Called on application startup.
    /// Loads and applies persisted user settings (theme, language) BEFORE UI initialization.
    /// Shows splash screen during initialization for better UX.
    /// </summary>
    protected override void OnStartup(StartupEventArgs e)
    {
        _instanceLock = new SingleInstanceLock();
        if (!SingleInstanceStartup.TryEnter(_instanceLock, e.Args))
        {
            Shutdown();
            return;
        }

        _instanceLock.ListenForActivation(() => Dispatcher.BeginInvoke(BringMainWindowToFront));

        // Global exception handlers (registered synchronously, active ASAP).
        AppDomain.CurrentDomain.UnhandledException += (s, args) =>
            LogError("UnhandledException", args.ExceptionObject as Exception);
        DispatcherUnhandledException += (s, args) =>
        {
            LogError("DispatcherUnhandledException", args.Exception);
            args.Handled = true;
        };
        TaskScheduler.UnobservedTaskException += (s, args) =>
            LogError("UnobservedTaskException", args.Exception);

        // Run startup asynchronously without blocking the UI thread. The splash
        // window is shown before the first await and MainWindow is reassigned
        // before the splash closes, matching OnMainWindowClose shutdown mode.
        InitializeStartupAsync(e).SafeFireAndForget(
            ex => LogError("InitializeStartupAsync", ex));
    }

    private void BringMainWindowToFront()
    {
        Window? window = MainWindow;
        if (window is null)
        {
            return;
        }

        if (window.WindowState == WindowState.Minimized)
        {
            SystemCommands.RestoreWindow(window);
        }

        window.Show();
        window.Activate();
    }

    /// <inheritdoc/>
    protected override void OnSessionEnding(SessionEndingCancelEventArgs e)
    {
        _services?.GetService<ICloseGuard>()?.NotifySessionEnding();
        base.OnSessionEnding(e);
    }

    private async Task InitializeStartupAsync(StartupEventArgs e)
    {
        Views.SplashScreen? splash = null;

        try
        {
            Log("App.OnStartup starting...");

            // Step 0: Show splash screen immediately
            Log("Showing splash screen...");
            splash = new Views.SplashScreen();
            splash.Show();
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_Initializing);

            // Step 1: Configure dependency injection
            Log("Configuring services...");
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_ConfiguringServices);
            Services = ConfigureServices();
            LogUserDataFallbackIfActive();
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_LoadingSettings);
            await Task.Run(RunProfileMigration);

            // Step 2: Load settings FIRST (before any UI)
            Log("Loading settings...");
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_LoadingSettings);
            IAppSettingsService settingsService = Services.GetRequiredService<IAppSettingsService>();
            AppSettings settings = await settingsService.LoadSettingsAsync();

            // Get version for splash screen
            try
            {
                string version = await Task.Run(ReadVersionForSplash);
                splash.SetVersion(version);
            }
            catch (Exception ex)
            {
                // Version display is non-critical, but log for diagnostics
                LogWarning($"Failed to get version for splash screen: {ex.Message}");
            }

            // Step 3: Apply language/culture BEFORE UI initialization
            Log($"Applying language: {settings.LanguageCode}");
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_ApplyingLanguage);
            if (!string.IsNullOrEmpty(settings.LanguageCode))
            {
                try
                {
                    CultureInfo culture = new CultureInfo(settings.LanguageCode);
                    CultureInfo.DefaultThreadCurrentUICulture = culture;
                    CultureInfo.DefaultThreadCurrentCulture = culture;
                    Thread.CurrentThread.CurrentUICulture = culture;
                    Thread.CurrentThread.CurrentCulture = culture;
                    CultureInfo.CurrentUICulture = culture;
                    CultureInfo.CurrentCulture = culture;
                    WinForge.GUI.Resources.Resources.Culture = culture;
                }
                catch (CultureNotFoundException ex)
                {
                    Log($"Invalid culture '{settings.LanguageCode}', using system default: {ex.Message}");
                }
            }

            // Step 4: Apply theme through the centralized theme service
            Log($"Applying theme: {settings.ThemeName}");
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_ApplyingTheme);
            try
            {
                IThemeService themeService = Services.GetRequiredService<IThemeService>();
                themeService.ApplyTheme(settings.ThemeName);
                themeService.ApplyAccentTint(settings.AccentTintName);
            }
            catch (Exception ex)
            {
                Log($"Theme application failed: {ex.Message}");
            }

            // Step 5: Detect reduced motion preference for accessibility
            SetReducedMotionOverride(settings.ReducedMotionOverride);
            splash.ApplyReducedMotionPreference();
            Log($"Reduced motion preference: {ReducedMotion}");
            InitializeAnimationResources();

            // Step 6: Call base AFTER settings are applied
            base.OnStartup(e);

            // Step 6b: Apply visual settings that depend on the initialized WPF pipeline.
            try
            {
                ApplyHighContrastMode(settings.IsHighContrastEnabled);
            }
            catch (Exception ex)
            {
                Log($"Post-startup visual settings failed: {ex.Message}");
            }

            // Step 7: NOW create and show MainWindow (after culture is set)
            Log("Creating MainWindow...");
            splash.UpdateStatus(WinForge.GUI.Resources.Resources.Splash_LoadingInterface);
            MainWindow mainWindow = new MainWindow();

            // Keep the persisted in-app theme stable across navigation and restarts.
            // Do not auto-follow OS theme changes unless an explicit user option is added.

            // Set as main window FIRST (prevents shutdown when splash closes)
            MainWindow = mainWindow;
            mainWindow.Show();

            // Close splash AFTER main window is visible
            splash.CloseWithAnimation();

            // Fire-and-forget: remove stale batch resume checkpoints (older than the
            // configured TTL or with an unknown schema version). Failures are logged
            // by the service via Debug.WriteLine and never thrown, so this is safe to
            // run unawaited from the startup path.
            try
            {
                IBatchResumeService resumeService = Services.GetRequiredService<IBatchResumeService>();
                _ = Task.Run(async () =>
                {
                    try
                    {
                        await resumeService.PruneStaleAsync();
                    }
                    catch (Exception ex)
                    {
                        LogError("PruneStaleAsync", ex);
                    }
                });
            }
            catch (Exception ex)
            {
                Log($"Resume service prune scheduling failed: {ex.Message}");
            }

            Log("Startup complete.");
        }
        catch (Exception ex)
        {
            LogError("OnStartup", ex);

            // Close splash if it's open
            try
            {
                splash?.Close();
            }
            catch (Exception closeEx)
            {
                LogError("Closing splash screen", closeEx);
            }

            base.OnStartup(e);

            // Still try to show MainWindow even if settings failed
            try
            {
                MainWindow mainWindow = new MainWindow();
                mainWindow.Show();
            }
            catch (Exception innerEx)
            {
                LogError("MainWindow creation failed", innerEx);
                throw;
            }
        }
    }

    private static void Log(string message)
    {
        LogToStartupFile(message);
    }

    private static string ReadVersionForSplash()
    {
        IRepositoryPathService? pathService = Services.GetService<IRepositoryPathService>();
        if (pathService == null)
        {
            return string.Empty;
        }

        string versionPath = pathService.GetPath(
            WinForgePathNames.ConfigDirectoryName,
            WinForgePathNames.VersionFileName);
        if (!File.Exists(versionPath))
        {
            return string.Empty;
        }

        using FileStream stream = File.OpenRead(versionPath);
        using JsonDocument versionJson = System.Text.Json.JsonDocument.Parse(stream);
        return versionJson.RootElement.TryGetProperty("Version", out JsonElement versionElement)
            ? versionElement.GetString() ?? string.Empty
            : string.Empty;
    }

    private static void LogWarning(string message)
    {
        LogToStartupFile($"WARNING: {message}");
    }

    private static void LogToStartupFile(string message)
    {
        try
        {
            string logPath = GetStartupLogPath();
            string? logDirectory = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(logDirectory))
            {
                Directory.CreateDirectory(logDirectory);
            }

            File.AppendAllText(logPath, $"[{DateTime.Now:HH:mm:ss}] {message}\n", StartupLogEncoding);
        }
        catch (Exception ex)
        {
            // Intentional Debug.WriteLine: fallback when the startup file log write fails.
            System.Diagnostics.Debug.WriteLine($"[WinForge] {message} (file log failed: {ex.Message})");
        }
    }

    private static void LogError(string context, Exception? ex)
    {
        try
        {
            string logPath = GetStartupLogPath();
            string? logDirectory = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(logDirectory))
            {
                Directory.CreateDirectory(logDirectory);
            }

            File.AppendAllText(
                logPath,
                $"[{DateTime.Now:HH:mm:ss}] ERROR in {context}:\n{ex}\n\n",
                StartupLogEncoding);
        }
        catch (Exception logEx)
        {
            // Intentional Debug.WriteLine: fallback when the startup error-log write fails.
            System.Diagnostics.Debug.WriteLine($"[WinForge ERROR] {context}: {ex?.Message} (file log failed: {logEx.Message})");
        }
    }

    private static string GetStartupLogPath()
    {
        IRepositoryPathService pathService = GetLoggingPathService();
        return Path.Combine(pathService.LogsDirectory, WinForgePathNames.StartupLogFileName);
    }

    private static IRepositoryPathService GetLoggingPathService()
    {
        if (_services?.GetService<IRepositoryPathService>() is { } servicePath)
        {
            return servicePath;
        }

        return _bootstrapPathService ??= new RepositoryPathService();
    }

    private static void LogUserDataFallbackIfActive()
    {
        IRepositoryPathService pathService = Services.GetRequiredService<IRepositoryPathService>();
        if (!pathService.IsUserDataFallbackActive)
        {
            return;
        }

        LogWarning($"User data fallback active. Using '{pathService.UserDataRoot}'.");
    }

    private static void RunProfileMigration()
    {
        try
        {
            IProfileMigrationService migrationService = Services.GetRequiredService<IProfileMigrationService>();
            ProfileMigrationResult result = migrationService.EnsureProfilesMigrated();
            if (result.MigrationPerformed)
            {
                Log($"Profile migration completed. sourceDefaults={result.SourceDefaults}, sourceLegacy={result.SourceLegacy}");
            }
        }
        catch (Exception ex)
        {
            LogWarning($"Profile migration failed: {ex.Message}");
        }
    }

    /// <summary>
    /// Initializes animation resources based on reduced motion preference.
    /// Sets animation durations to zero when reduced motion is enabled.
    /// </summary>
    private void InitializeAnimationResources()
    {
        try
        {
            ApplyAnimationResources(ReducedMotion);
            Log($"Animation resources initialized (reduced motion: {ReducedMotion})");
        }
        catch (Exception ex)
        {
            Log($"Failed to initialize animation resources: {ex.Message}");
        }
    }

    /// <summary>
    /// Applies animation duration resources for the current reduced motion mode.
    /// </summary>
    private static void ApplyAnimationResources(bool reducedMotion)
    {
        Application app = Current;
        if (app?.Resources == null)
            return;

        ApplyAnimationResources(app.Resources, reducedMotion);
    }

    /// <summary>
    /// Applies animation duration resources to a target dictionary.
    /// </summary>
    internal static void ApplyAnimationResources(ResourceDictionary resources, bool reducedMotion)
    {
        ArgumentNullException.ThrowIfNull(resources);

        resources["AnimationFast"] = reducedMotion
            ? new Duration(TimeSpan.Zero)
            : new Duration(TimeSpan.FromMilliseconds(AnimationFastMs));
        resources["AnimationNormal"] = reducedMotion
            ? new Duration(TimeSpan.Zero)
            : new Duration(TimeSpan.FromMilliseconds(AnimationNormalMs));
        resources["AnimationSlow"] = reducedMotion
            ? new Duration(TimeSpan.Zero)
            : new Duration(TimeSpan.FromMilliseconds(AnimationSlowMs));
        resources["AnimationMicro"] = reducedMotion
            ? new Duration(TimeSpan.Zero)
            : new Duration(TimeSpan.FromMilliseconds(AnimationMicroMs));
    }

    /// <summary>
    /// Applies or removes high contrast resources.
    /// </summary>
    internal static void ApplyHighContrastMode(bool enable)
    {
        Application app = Current;
        if (app?.Resources == null) return;

        // Names the assembly: a relative address is looked up in the assembly of the process.
        Uri highContrastUri = new Uri(
            "pack://application:,,,/WinForge.GUI;component/Resources/HighContrastTheme.xaml",
            UriKind.Absolute);

        ResourceDictionary? existingDict = null;
        foreach (ResourceDictionary? dict in app.Resources.MergedDictionaries)
        {
            if (dict.Source?.OriginalString.Contains("HighContrastTheme", StringComparison.Ordinal) == true)
            {
                existingDict = dict;
                break;
            }
        }

        if (existingDict != null)
        {
            // No theme defines this key, so only removing it undoes the high contrast swap
            if (!enable
                && app.Resources.Contains("BadgeTextBrush")
                && ReferenceEquals(app.Resources["BadgeTextBrush"], existingDict["HighContrastPrimaryForegroundBrush"]))
            {
                app.Resources.Remove("BadgeTextBrush");
            }

            app.Resources.MergedDictionaries.Remove(existingDict);
        }

        if (enable)
        {
            try
            {
                ResourceDictionary highContrastDict = new ResourceDictionary { Source = highContrastUri };
                app.Resources.MergedDictionaries.Add(highContrastDict);

                // Override commonly-used Fluent brush keys so high contrast is actually visible.
                SwapIfExists(app, "ApplicationBackgroundBrush", "HighContrastBackgroundBrush");
                SwapIfExists(app, "SolidBackgroundFillColorBaseBrush", "HighContrastBackgroundBrush");
                SwapIfExists(app, "SolidBackgroundFillColorSecondaryBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "CardBackgroundFillColorDefaultBrush", "HighContrastCardBrush");
                SwapIfExists(app, "CardBackgroundFillColorSecondaryBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ControlFillColorDefaultBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "TextFillColorPrimaryBrush", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "TextFillColorSecondaryBrush", "HighContrastTextSecondaryBrush");
                SwapIfExists(app, "TextControlForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "TextControlPlaceholderForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "TextControlButtonForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchContentForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOff", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOffPointerOver", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOffPressed", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "TextControlBackground", "HighContrastSurfaceBrush");
                SwapIfExists(app, "TextControlBackgroundPointerOver", "HighContrastSurfaceBrush");
                SwapIfExists(app, "TextControlBackgroundFocused", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ToggleSwitchFillOff", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ToggleSwitchFillOffPointerOver", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ToggleSwitchFillOffPressed", "HighContrastSurfaceBrush");
                SwapIfExists(app, "TextControlElevationBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "ToggleSwitchStrokeOff", "HighContrastBorderBrush");
                SwapIfExists(app, "ToggleSwitchStrokeOffPointerOver", "HighContrastBorderBrush");
                SwapIfExists(app, "ToggleSwitchStrokeOffPressed", "HighContrastBorderBrush");
                SwapIfExists(app, "TextControlFocusedBorderBrush", "HighContrastPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchFillOn", "HighContrastPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchFillOnPointerOver", "HighContrastPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchFillOnPressed", "HighContrastPrimaryBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOn", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOnPointerOver", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "ToggleSwitchKnobFillOnPressed", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "NavigationViewItemForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "NavigationViewItemForegroundPointerOver", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "NavigationViewItemBackground", "HighContrastBackgroundBrush");
                SwapIfExists(app, "NavigationViewItemBackgroundPointerOver", "HighContrastCardBrush");
                SwapIfExists(app, "NavigationViewItemBackgroundPressed", "HighContrastCardBrush");
                SwapIfExists(app, "NavigationViewItemBackgroundSelected", "HighContrastCardBrush");
                SwapIfExists(app, "NavigationViewItemBorderBrush", "HighContrastBackgroundBrush");
                SwapIfExists(app, "NavigationViewSelectionIndicatorForeground", "HighContrastPrimaryBrush");
                SwapIfExists(app, "NavigationViewContentBackground", "HighContrastBackgroundBrush");
                SwapIfExists(app, "NavigationViewContentGridBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "LeftNavigationViewSeparatorBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "ButtonForeground", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ButtonForegroundPointerOver", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ButtonForegroundPressed", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "ButtonForegroundDisabled", "HighContrastTextDisabledBrush");
                SwapIfExists(app, "ButtonBackground", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ButtonBackgroundPointerOver", "HighContrastCardBrush");
                SwapIfExists(app, "ButtonBackgroundPressed", "HighContrastCardBrush");
                SwapIfExists(app, "SubtleFillColorSecondaryBrush", "HighContrastCardBrush");
                SwapIfExists(app, "SubtleFillColorTertiaryBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "ThemeAdaptiveAccentBrush", "HighContrastPrimaryBrush");
                SwapIfExists(app, "BadgeTextBrush", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "AccentFillColorDefaultBrush", "HighContrastPrimaryBrush");
                SwapIfExists(app, "AccentFillColorSecondaryBrush", "HighContrastSecondaryBrush");
                SwapIfExists(app, "AccentFillColorTertiaryBrush", "HighContrastSecondaryBrush");
                SwapIfExists(app, "AccentButtonBackground", "HighContrastPrimaryBrush");
                SwapIfExists(app, "AccentButtonBackgroundPointerOver", "HighContrastSecondaryBrush");
                SwapIfExists(app, "AccentButtonBackgroundPressed", "HighContrastSecondaryBrush");
                SwapIfExists(app, "AccentButtonForeground", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "AccentButtonForegroundPointerOver", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "AccentButtonForegroundPressed", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "ControlStrokeColorDefaultBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "DividerStrokeColorDefaultBrush", "HighContrastBorderLightBrush");
                SwapIfExists(app, "SubtleDataGridLineBrush", "HighContrastBorderLightBrush");
                SwapIfExists(app, "SystemAccentColorPrimaryBrush", "HighContrastPrimaryBrush");
                SwapIfExists(app, "SystemAccentColorSecondaryBrush", "HighContrastSecondaryBrush");
                SwapIfExists(app, "FocusIndicatorBrush", "HighContrastFocusBorderBrush");
                SwapIfExists(app, "SystemFillColorCriticalBrush", "HighContrastErrorBrush");
                SwapIfExists(app, "ErrorTextBrush", "HighContrastErrorBrush");
                SwapIfExists(app, "WarningTextBrush", "HighContrastWarningBrush");
                SwapIfExists(app, "SuccessTextBrush", "HighContrastSuccessBrush");
                // WPF-UI uses these foregrounds for accent-painted Button states.
                SwapIfExists(app, "TextOnAccentFillColorPrimaryBrush", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "TextOnAccentFillColorSecondaryBrush", "HighContrastPrimaryForegroundBrush");
                SwapIfExists(app, "TextOnAccentFillColorDisabledBrush", "HighContrastTextDisabledBrush");
                SwapIfExists(app, "SourceWingetBadgeBackgroundBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "SourceWingetBadgeBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "SourceWingetBadgeForegroundBrush", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "SourceChocolateyBadgeBackgroundBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "SourceChocolateyBadgeBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "SourceChocolateyBadgeForegroundBrush", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "SourceStoreBadgeBackgroundBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "SourceStoreBadgeBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "SourceStoreBadgeForegroundBrush", "HighContrastTextPrimaryBrush");
                SwapIfExists(app, "SourceDirectBadgeBackgroundBrush", "HighContrastSurfaceBrush");
                SwapIfExists(app, "SourceDirectBadgeBorderBrush", "HighContrastBorderBrush");
                SwapIfExists(app, "SourceDirectBadgeForegroundBrush", "HighContrastTextPrimaryBrush");

                // Existing button styles consume these semantic brushes. Keep their
                // identities so disabling high contrast restores the original styles.
            }
            catch (Exception ex)
            {
                Log($"Failed to load high contrast resources: {ex.Message}");
            }
        }
        else
        {
            // Only re-apply standard resources when we were actually leaving high contrast mode.
            // Avoid forcing a theme change during normal settings reload when high contrast is already disabled.
            if (existingDict != null)
            {
                try
                {
                    if (IsServicesInitialized)
                    {
                        IThemeService themeService = GetService<IThemeService>();
                        themeService.ApplyTheme(themeService.CurrentTheme);
                        themeService.ApplyAccentTint(themeService.CurrentAccentTint);
                    }
                    else
                    {
                        bool isDark = ApplicationThemeManager.GetAppTheme() == ApplicationTheme.Dark;
                        ApplyThemeResources(isDark);
                    }
                }
                catch (Exception ex)
                {
                    Log($"Failed to restore standard resources after high contrast: {ex.Message}");
                }
            }
        }
    }

    /// <summary>
    /// Restores standard theme resources through the ThemeForge palette bridge.
    /// </summary>
    internal static void ApplyThemeResources(bool isDark)
    {
        Application app = Application.Current;
        if (app?.Resources == null) return;

        try
        {
            _ = isDark;
            ThemeService.ClearPaletteBridgeResources(app.Resources);
            ThemeService.ApplyPaletteBridgeResources(app.Resources);
            Log("ThemeForge bridge resources applied");
        }
        catch (Exception ex)
        {
            Log($"Failed to apply theme resources: {ex.Message}");
        }
    }

    /// <summary>
    /// Swaps a target resource with a source resource only if the source exists.
    /// Prevents null injection into the resource dictionary during theme switching.
    /// </summary>
    private static void SwapIfExists(Application app, string targetKey, string sourceKey)
    {
        object source = app.TryFindResource(sourceKey);
        if (source != null)
        {
            app.Resources[targetKey] = source;
        }
    }

    /// <summary>
    /// Called on application exit.
    /// Disposes all services that implement IDisposable.
    /// </summary>
    protected override void OnExit(ExitEventArgs e)
    {
        try
        {
            Log("Application exiting, disposing services...");

            // Dispose the service provider which will dispose all IDisposable services.
            // A second instance leaves before any service exists.
            if (_services is IDisposable disposableServices)
            {
                disposableServices.Dispose();
            }

            Log("Services disposed successfully.");
        }
        catch (Exception ex)
        {
            LogError("OnExit", ex);
        }

        // Last: a restarted process waits for this release
        _instanceLock?.Dispose();

        base.OnExit(e);
    }
}
