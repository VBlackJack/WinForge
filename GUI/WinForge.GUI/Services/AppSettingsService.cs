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
using System.Text.Json;
using WinForge.GUI.Localization;
using WinForge.GUI.Resources;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services;

/// <summary>
/// Service for persisting application settings (theme, language) to JSON.
/// Settings are stored via the centralized repository path service.
/// Thread-safe implementation using lock for concurrent access.
/// </summary>
public class AppSettingsService : IAppSettingsService
{
    private static readonly JsonSerializerOptions JsonOptions;
    private readonly string _settingsFilePath;
    private readonly object _cacheLock = new();
    private readonly ILoggingService _logger;
    private readonly IValidationService _validation;

    /// <summary>
    /// Serializes the asynchronous load path.
    /// </summary>
    /// <remarks>
    /// The cache check cannot stay held across the file read (a lock cannot span an
    /// await), so without this gate two concurrent first-callers both miss the cache,
    /// both read and deserialize the file, and each walks away with a *different*
    /// AppSettings instance - a mutation made through one is invisible to the other.
    /// </remarks>
    private readonly SemaphoreSlim _asyncLoadGate = new(1, 1);

    private AppSettings? _cachedSettings;

    /// <summary>
    /// Windows display language, captured before the saved choice changes the process culture.
    /// </summary>
    private static readonly CultureInfo SystemDisplayLanguage = CultureInfo.CurrentUICulture;

    private const string CorruptFileMarker = ".corrupt-";
    private const string CorruptFileDateFormat = "yyyyMMdd-HHmmssfff";

    private readonly CultureInfo _displayLanguage = SystemDisplayLanguage;
    private bool _preservationPending;
    private bool _readFailed;

    // Handed out while the file cannot be read: it must never be written over that file
    private AppSettings? _unreadFallback;

    private const int ReadAttempts = 4;
    private static readonly TimeSpan ReadRetryDelay = TimeSpan.FromMilliseconds(100);

    /// <inheritdoc/>
    public string? CorruptSettingsBackupPath { get; private set; }

    /// <inheritdoc/>
    public event EventHandler? CorruptSettingsPreserved;

    static AppSettingsService()
    {
        JsonOptions = new JsonSerializerOptions
        {
            WriteIndented = true,
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase
        };
    }

    /// <summary>
    /// Initializes a new instance of the <see cref="AppSettingsService"/> class.
    /// </summary>
    public AppSettingsService(ILoggerFactory? loggerFactory = null)
        : this(new RepositoryPathService(), loggerFactory)
    {
    }

    /// <summary>
    /// Initializes a new instance of the <see cref="AppSettingsService"/> class.
    /// </summary>
    /// <param name="pathService">Centralized path service.</param>
    public AppSettingsService(IRepositoryPathService pathService, ILoggerFactory? loggerFactory = null)
        : this((pathService ?? throw new ArgumentNullException(nameof(pathService))).SettingsFilePath, loggerFactory)
    {
    }

    /// <summary>
    /// Initializes a new instance of the <see cref="AppSettingsService"/> class with a custom settings path.
    /// </summary>
    /// <param name="settingsFilePath">Settings file path. Used by tests to isolate migration scenarios.</param>
    public AppSettingsService(string settingsFilePath, ILoggerFactory? loggerFactory = null)
    {
        _settingsFilePath = string.IsNullOrWhiteSpace(settingsFilePath)
            ? new RepositoryPathService().SettingsFilePath
            : settingsFilePath;
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<AppSettingsService>();
        _validation = new ValidationService();
    }

    /// <summary>
    /// Initializes a service that sees the given Windows display language. Used by tests.
    /// </summary>
    internal AppSettingsService(string settingsFilePath, CultureInfo displayLanguage)
        : this(settingsFilePath)
    {
        _displayLanguage = displayLanguage;
    }

    /// <inheritdoc/>
    public AppSettings CreateDefaultSettings()
    {
        return new AppSettings { LanguageCode = SupportedLocales.Resolve(_displayLanguage.Name) };
    }

    /// <summary>
    /// Without a saved language, follows the Windows display language. A saved choice always wins.
    /// </summary>
    private void ApplyDefaultLanguage(AppSettings settings, string json)
    {
        using JsonDocument document = JsonDocument.Parse(json);
        if (!document.RootElement.TryGetProperty("languageCode", out _)
            && !document.RootElement.TryGetProperty("LanguageCode", out _))
        {
            settings.LanguageCode = SupportedLocales.Resolve(_displayLanguage.Name);
        }
    }

    /// <summary>
    /// Sets an unreadable settings file aside under a dated name, so that no save overwrites it.
    /// </summary>
    private void PreserveUnreadableFile()
    {
        if (!File.Exists(_settingsFilePath))
        {
            _preservationPending = false;
            return;
        }

        string backupPath = Path.Join(
            Path.GetDirectoryName(_settingsFilePath),
            Path.GetFileNameWithoutExtension(_settingsFilePath)
                + CorruptFileMarker
                + DateTime.Now.ToString(CorruptFileDateFormat, CultureInfo.InvariantCulture)
                + Path.GetExtension(_settingsFilePath));
        try
        {
            File.Move(_settingsFilePath, backupPath);
            CorruptSettingsBackupPath = backupPath;
            _preservationPending = false;
            _logger.LogWarning($"Unreadable settings file kept as '{backupPath}'.");
            CorruptSettingsPreserved?.Invoke(this, EventArgs.Empty);
        }
        catch (Exception ex)
        {
            _preservationPending = true;
            _logger.LogError("Failed to keep the unreadable settings file; settings will not be saved over it", ex);
        }
    }

    private static bool IsTransientReadError(Exception ex) => ex is IOException or UnauthorizedAccessException;

    /// <summary>
    /// Reads the settings file, waiting out a lock held for a moment.
    /// </summary>
    private string ReadSettingsText()
    {
        // Once a read has failed, later ones do not wait again
        int attempts = _readFailed ? 1 : ReadAttempts;
        for (int attempt = 1; ; attempt++)
        {
            try
            {
                return File.ReadAllText(_settingsFilePath);
            }
            catch (Exception ex) when (IsTransientReadError(ex) && attempt < attempts)
            {
                Thread.Sleep(ReadRetryDelay);
            }
        }
    }

    private async Task<string> ReadSettingsTextAsync(CancellationToken cancellationToken)
    {
        int attempts = _readFailed ? 1 : ReadAttempts;
        for (int attempt = 1; ; attempt++)
        {
            try
            {
                return await File.ReadAllTextAsync(_settingsFilePath, cancellationToken);
            }
            catch (Exception ex) when (IsTransientReadError(ex) && attempt < attempts)
            {
                await Task.Delay(ReadRetryDelay, cancellationToken);
            }
        }
    }

    /// <summary>
    /// The file may be fine: it is left in place, nothing is cached and saving waits.
    /// </summary>
    private AppSettings ReadFailed(Exception ex)
    {
        _logger.LogError("Failed to read the settings file; it will not be saved over until it can be read", ex);
        lock (_cacheLock)
        {
            _readFailed = true;
            return _unreadFallback ??= CreateDefaultSettings();
        }
    }

    private string CreateTemporaryPath()
    {
        string? directory = Path.GetDirectoryName(_settingsFilePath);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }

        return _settingsFilePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
    }

    /// <summary>
    /// Replaces the settings file only after the complete content has been written.
    /// </summary>
    private void WriteSettingsFile(AppSettings settings, string json)
    {
        if (ReferenceEquals(settings, _unreadFallback))
        {
            throw new IOException("These are stand-in settings for a file that could not be read.");
        }

        if (_readFailed)
        {
            // Throws while the file still cannot be read
            if (File.Exists(_settingsFilePath))
            {
                ReadSettingsText();
            }

            _readFailed = false;
        }

        if (_preservationPending)
        {
            PreserveUnreadableFile();
            if (_preservationPending)
            {
                throw new IOException("The unreadable settings file could not be set aside.");
            }
        }

        string temporaryPath = CreateTemporaryPath();
        try
        {
            File.WriteAllText(temporaryPath, json);
            File.Move(temporaryPath, _settingsFilePath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporaryPath)) File.Delete(temporaryPath);
        }
    }

    /// <summary>
    /// Repairs any persisted value that violates the model's own constraints.
    /// </summary>
    /// <remarks>
    /// The <see cref="AppSettings"/> annotations (<c>Range</c>, <c>StringLength</c>,
    /// <c>RegularExpression</c>) and its <c>IValidatableObject</c> implementation used to be
    /// declarative only: nothing ran them, so a hand-edited or corrupted settings.json
    /// flowed straight into the app (for example MaxParallelInstalls far outside 1-10,
    /// which sizes real work queues). Invalid members are reset to the model default
    /// rather than rejecting the whole file, so one bad value never costs the user every
    /// other setting.
    /// </remarks>
    /// <param name="settings">The freshly deserialized settings.</param>
    /// <returns>The same instance, with invalid members reset to their defaults.</returns>
    private AppSettings NormalizeSettings(AppSettings settings)
    {
        IList<System.ComponentModel.DataAnnotations.ValidationResult> results = _validation.Validate(settings);
        if (results.Count == 0)
        {
            return settings;
        }

        AppSettings defaults = new AppSettings();

        foreach (System.ComponentModel.DataAnnotations.ValidationResult result in results)
        {
            foreach (string memberName in result.MemberNames)
            {
                System.Reflection.PropertyInfo? property = typeof(AppSettings).GetProperty(memberName);
                if (property == null || !property.CanWrite)
                {
                    continue;
                }

                // Only per-property constraints justify a reset. AppSettings also carries a
                // cross-field advisory rule (MaxParallelInstalls vs MaxParallelScans) that is
                // documented as a performance hint, and resetting both fields because of a
                // hint would silently discard a deliberate user choice.
                if (IsPropertyValid(settings, property))
                {
                    continue;
                }

                object? fallback = property.GetValue(defaults);
                property.SetValue(settings, fallback);
                _logger.LogWarning(
                    $"Settings value '{memberName}' was invalid ({result.ErrorMessage}); reset to default '{fallback}'.");
            }
        }

        return settings;
    }

    /// <summary>
    /// Validates a single property against its own DataAnnotations constraints.
    /// </summary>
    private static bool IsPropertyValid(AppSettings settings, System.Reflection.PropertyInfo property)
    {
        System.ComponentModel.DataAnnotations.ValidationContext context =
            new System.ComponentModel.DataAnnotations.ValidationContext(settings)
            {
                MemberName = property.Name
            };

        return System.ComponentModel.DataAnnotations.Validator.TryValidateProperty(
            property.GetValue(settings),
            context,
            new List<System.ComponentModel.DataAnnotations.ValidationResult>());
    }

    /// <inheritdoc/>
    public AppSettings LoadSettings()
    {
        lock (_cacheLock)
        {
            if (_cachedSettings != null)
            {
                return _cachedSettings;
            }

            try
            {
                if (File.Exists(_settingsFilePath))
                {
                    string json = ReadSettingsText();
                    _readFailed = false;
                    if (!string.IsNullOrEmpty(json))
                    {
                        AppSettings? settings = JsonSerializer.Deserialize<AppSettings>(json, JsonOptions);
                        if (settings != null)
                        {
                            ApplyDefaultLanguage(settings, json);
                            settings = NormalizeSettings(settings);

                            if (TryMigrateThemeSettings(settings, json))
                            {
                                PersistMigratedSettings(settings);
                            }

                            _cachedSettings = settings;
                            return settings;
                        }

                        PreserveUnreadableFile();
                    }
                }
            }
            catch (JsonException ex)
            {
                _logger.LogError("Failed to load settings (using defaults)", ex);
                PreserveUnreadableFile();
            }
            catch (Exception ex)
            {
                return ReadFailed(ex);
            }

            // Return default settings
            _cachedSettings = CreateDefaultSettings();
            return _cachedSettings;
        }
    }

    /// <inheritdoc/>
    public bool SaveSettings(AppSettings settings)
    {
        lock (_cacheLock)
        {
            try
            {
                WriteSettingsFile(settings, JsonSerializer.Serialize(settings, JsonOptions));
                _cachedSettings = settings;
                return true;
            }
            catch (Exception ex)
            {
                // Settings persistence is non-critical, but log for diagnostics
                _logger.LogError("Failed to save settings", ex);
                return false;
            }
        }
    }

    /// <inheritdoc/>
    public async Task<AppSettings> LoadSettingsAsync(CancellationToken cancellationToken = default)
    {
        // Fast path: cache already populated.
        lock (_cacheLock)
        {
            if (_cachedSettings != null)
            {
                return _cachedSettings;
            }
        }

        await _asyncLoadGate.WaitAsync(cancellationToken);

        try
        {
            // Re-check: another caller may have populated the cache while we waited.
            lock (_cacheLock)
            {
                if (_cachedSettings != null)
                {
                    return _cachedSettings;
                }
            }

            if (File.Exists(_settingsFilePath))
            {
                string json = await ReadSettingsTextAsync(cancellationToken);
                lock (_cacheLock)
                {
                    _readFailed = false;
                }

                if (!string.IsNullOrEmpty(json))
                {
                    AppSettings? settings = JsonSerializer.Deserialize<AppSettings>(json, JsonOptions);
                    if (settings != null)
                    {
                        ApplyDefaultLanguage(settings, json);
                        settings = NormalizeSettings(settings);

                        bool migrated = TryMigrateThemeSettings(settings, json);
                        lock (_cacheLock)
                        {
                            _cachedSettings = settings;
                        }

                        if (migrated)
                        {
                            await SaveSettingsAsync(settings, cancellationToken);
                        }

                        return settings;
                    }

                    lock (_cacheLock)
                    {
                        PreserveUnreadableFile();
                    }
                }
            }
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (JsonException ex)
        {
            _logger.LogError("Failed to load settings async (using defaults)", ex);
            lock (_cacheLock)
            {
                PreserveUnreadableFile();
            }
        }
        catch (Exception ex)
        {
            return ReadFailed(ex);
        }
        finally
        {
            _asyncLoadGate.Release();
        }

        // Return and cache default settings
        AppSettings defaultSettings = CreateDefaultSettings();
        lock (_cacheLock)
        {
            _cachedSettings ??= defaultSettings;
            return _cachedSettings;
        }
    }

    /// <inheritdoc/>
    public Task<bool> SaveSettingsAsync(AppSettings settings, CancellationToken cancellationToken = default)
    {
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            string json = JsonSerializer.Serialize(settings, JsonOptions);

            // The file is small: writing it under the lock keeps sync and async saves ordered
            lock (_cacheLock)
            {
                WriteSettingsFile(settings, json);
                _cachedSettings = settings;
            }
            return Task.FromResult(true);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            // Settings persistence is non-critical, but log for diagnostics
            _logger.LogError("Failed to save settings async", ex);
            return Task.FromResult(false);
        }
    }

    /// <inheritdoc/>
    public void ApplySettings(AppSettings settings)
    {
        // Theme is applied via IThemeService by startup and SettingsViewModel callers.
        // Keeping this method focused avoids a settings-service/theme-service dependency cycle.

        // Apply high contrast mode
        try
        {
            App.ApplyHighContrastMode(settings.IsHighContrastEnabled);
        }
        catch (Exception ex)
        {
            // High contrast application is non-critical, but log for diagnostics
            _logger.LogError("Failed to apply high contrast mode", ex);
        }

        // Apply reduced motion override
        try
        {
            App.SetReducedMotionOverride(settings.ReducedMotionOverride);
        }
        catch (Exception ex)
        {
            // Reduced motion application is non-critical, but log for diagnostics
            _logger.LogError("Failed to apply reduced motion setting", ex);
        }

        // Apply language/culture
        try
        {
            if (!string.IsNullOrEmpty(settings.LanguageCode))
            {
                CultureInfo culture = new CultureInfo(settings.LanguageCode);
                CultureInfo.CurrentCulture = culture;
                CultureInfo.CurrentUICulture = culture;
                Thread.CurrentThread.CurrentCulture = culture;
                Thread.CurrentThread.CurrentUICulture = culture;
                Resources.Resources.Culture = culture;
            }
        }
        catch (Exception ex)
        {
            // Language application is non-critical, but log for diagnostics
            _logger.LogError("Failed to apply language setting", ex);
        }
    }

    /// <summary>
    /// Applies saved settings at application startup.
    /// Call this from App.xaml.cs OnStartup.
    /// </summary>
    public static void ApplyStartupSettings()
    {
        AppSettingsService service = new AppSettingsService();
        AppSettings settings = service.LoadSettings();
        service.ApplySettings(settings);
    }

    private static bool TryMigrateThemeSettings(AppSettings settings, string json)
    {
        bool migrated = TryMigrateThemeName(settings, json);
        migrated |= TryMigrateAccentTintName(settings, json);
        return migrated;
    }

    private static bool TryMigrateThemeName(AppSettings settings, string json)
    {
        if (!HasThemeNameProperty(json) || string.IsNullOrWhiteSpace(settings.ThemeName))
        {
            bool legacyIsDark = TryReadLegacyIsDarkTheme(json);
            settings.ThemeName = legacyIsDark
                ? ThemeNames.Default
                : ThemeNames.Folio;
            return true;
        }

        string canonicalTheme = ThemeService.NormalizeThemeName(settings.ThemeName);
        if (string.Equals(settings.ThemeName, canonicalTheme, StringComparison.Ordinal))
        {
            return false;
        }

        settings.ThemeName = canonicalTheme;
        return true;
    }

    private static bool TryMigrateAccentTintName(AppSettings settings, string json)
    {
        if (!HasAccentTintNameProperty(json) || string.IsNullOrWhiteSpace(settings.AccentTintName))
        {
            settings.AccentTintName = ThemeNames.DefaultAccentTint;
            return true;
        }

        string canonicalAccentTint = ThemeService.NormalizeAccentTintName(settings.AccentTintName);
        if (string.Equals(settings.AccentTintName, canonicalAccentTint, StringComparison.Ordinal))
        {
            return false;
        }

        settings.AccentTintName = canonicalAccentTint;
        return true;
    }

    private static bool HasThemeNameProperty(string json)
    {
        try
        {
            using JsonDocument document = JsonDocument.Parse(json);
            return document.RootElement.TryGetProperty("themeName", out _)
                || document.RootElement.TryGetProperty("ThemeName", out _);
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool HasAccentTintNameProperty(string json)
    {
        try
        {
            using JsonDocument document = JsonDocument.Parse(json);
            return document.RootElement.TryGetProperty("accentTintName", out _)
                || document.RootElement.TryGetProperty("AccentTintName", out _);
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool TryReadLegacyIsDarkTheme(string json)
    {
        try
        {
            using JsonDocument document = JsonDocument.Parse(json);
            if (document.RootElement.TryGetProperty("isDarkTheme", out JsonElement camelCaseValue)
                && (camelCaseValue.ValueKind is JsonValueKind.True or JsonValueKind.False))
            {
                return camelCaseValue.GetBoolean();
            }

            if (document.RootElement.TryGetProperty("IsDarkTheme", out JsonElement pascalCaseValue)
                && (pascalCaseValue.ValueKind is JsonValueKind.True or JsonValueKind.False))
            {
                return pascalCaseValue.GetBoolean();
            }
        }
        catch (JsonException)
        {
            return true;
        }

        return true;
    }

    private void PersistMigratedSettings(AppSettings settings)
    {
        try
        {
            WriteSettingsFile(settings, JsonSerializer.Serialize(settings, JsonOptions));
        }
        catch (Exception ex)
        {
            _logger.LogError("Failed to persist migrated settings", ex);
        }
    }
}

/// <summary>
/// Interface for application settings service.
/// </summary>
public interface IAppSettingsService
{
    /// <summary>
    /// Raised when an unreadable settings file has been set aside.
    /// </summary>
    event EventHandler? CorruptSettingsPreserved { add { } remove { } }

    /// <summary>
    /// Loads settings from disk synchronously.
    /// Prefer LoadSettingsAsync for non-blocking operations.
    /// </summary>
    AppSettings LoadSettings();

    /// <summary>
    /// Loads settings from disk asynchronously.
    /// </summary>
    /// <param name="cancellationToken">Cancellation token</param>
    /// <returns>Loaded settings or defaults if file doesn't exist</returns>
    Task<AppSettings> LoadSettingsAsync(CancellationToken cancellationToken = default);

    /// <summary>
    /// Saves settings to disk synchronously.
    /// Prefer SaveSettingsAsync for non-blocking operations.
    /// Returns false when persistence fails.
    /// </summary>
    bool SaveSettings(AppSettings settings);

    /// <summary>
    /// Saves settings to disk asynchronously.
    /// Returns false when persistence fails.
    /// </summary>
    /// <param name="settings">Settings to save</param>
    /// <param name="cancellationToken">Cancellation token</param>
    Task<bool> SaveSettingsAsync(AppSettings settings, CancellationToken cancellationToken = default);

    /// <summary>
    /// Applies settings to the application (theme, language).
    /// Must be called on UI thread.
    /// </summary>
    void ApplySettings(AppSettings settings);

    /// <summary>
    /// Default settings for this machine.
    /// </summary>
    AppSettings CreateDefaultSettings() => new AppSettings();

    /// <summary>
    /// Where an unreadable settings file was kept during this session, if one was found.
    /// </summary>
    string? CorruptSettingsBackupPath => null;
}

/// <summary>
/// Application settings model.
/// </summary>
public class AppSettings : System.ComponentModel.DataAnnotations.IValidatableObject
{
    /// <summary>
    /// Canonical theme name.
    /// </summary>
    public string ThemeName { get; set; } = ThemeNames.Default;

    /// <summary>
    /// Canonical ThemeForge accent tint name.
    /// </summary>
    public string AccentTintName { get; set; } = ThemeNames.DefaultAccentTint;

    /// <summary>
    /// Whether the selected theme is dark. Kept for backward compatibility.
    /// </summary>
    [Obsolete("Use ThemeName. Property remains for backward compatibility during migration.", error: false)]
    public bool IsDarkTheme
    {
        get
        {
            return !ThemeNames.IsLightTheme(ThemeName);
        }
    }

    /// <summary>
    /// Whether high contrast mode is enabled for accessibility.
    /// </summary>
    public bool IsHighContrastEnabled { get; set; } = false;

    /// <summary>
    /// User override for reduced motion.
    /// True/False forces the value, null follows system preference.
    /// </summary>
    public bool? ReducedMotionOverride { get; set; }

    /// <summary>
    /// ISO language code (e.g., "en", "fr").
    /// </summary>
    [System.ComponentModel.DataAnnotations.Required(ErrorMessage = "Language code is required")]
    [System.ComponentModel.DataAnnotations.StringLength(10, MinimumLength = 2, ErrorMessage = "Language code must be between 2 and 10 characters")]
    [System.ComponentModel.DataAnnotations.RegularExpression(@"^[a-z]{2}(-[A-Z]{2})?$", ErrorMessage = "Language code must be in format 'xx' or 'xx-XX'")]
    public string LanguageCode { get; set; } = "en";

    /// <summary>
    /// Maximum number of parallel installations (1-10, default 5).
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(1, 10, ErrorMessage = "Max parallel installs must be between 1 and 10")]
    public int MaxParallelInstalls { get; set; } = 5;

    /// <summary>
    /// Maximum number of parallel scans (1-20, default 8).
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(1, 20, ErrorMessage = "Max parallel scans must be between 1 and 20")]
    public int MaxParallelScans { get; set; } = 8;

    /// <summary>
    /// Timeout in minutes for update scan operations (1-30, default 5).
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(1, 30, ErrorMessage = "Update scan timeout must be between 1 and 30 minutes")]
    public int UpdateScanTimeoutMinutes { get; set; } = 5;

    /// <summary>
    /// Identifiers of the applications marked as favourites.
    /// </summary>
    public List<string> FavoriteApplicationIds { get; set; } = [];

    /// <summary>
    /// Ignored version by application identifier, or "*" for every version.
    /// Read through IgnoredUpdateStore, which drops the bad entries.
    /// </summary>
    [System.Text.Json.Serialization.JsonConverter(typeof(IgnoredUpdatesJsonConverter))]
    public Dictionary<string, string> IgnoredUpdates { get; set; } = [];

    /// <summary>
    /// Days a new version waits before it is offered, 0 meaning off. Read by the GUI only.
    /// </summary>
    [System.Text.Json.Serialization.JsonConverter(typeof(DelayDaysJsonConverter))]
    public int UpdateDelayDays { get; set; }

    /// <summary>
    /// Whether this is the first run of the application.
    /// </summary>
    public bool IsFirstRun { get; set; } = true;

    /// <summary>
    /// Last selected navigation index for view state preservation.
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(0, 10, ErrorMessage = "Navigation index must be between 0 and 10")]
    public int LastNavigationIndex { get; set; } = 0;

    /// <summary>
    /// Last known main window restore bounds and state.
    /// </summary>
    public WindowPlacementSettings? MainWindowPlacement { get; set; }

    /// <summary>
    /// Maximum number of undo actions to keep in history (1-100, default 50).
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(1, 100, ErrorMessage = "Max undo history must be between 1 and 100")]
    public int MaxUndoHistory { get; set; } = 50;

    /// <summary>
    /// Whether enhanced tooltips are enabled.
    /// </summary>
    public bool EnhancedTooltipsEnabled { get; set; } = true;

    #region Apps Filter State (persisted across navigation)

    /// <summary>
    /// Last search text in the Apps view.
    /// </summary>
    public string AppsLastSearchText { get; set; } = string.Empty;

    /// <summary>
    /// Last selected category filter in the Apps view.
    /// </summary>
    public string AppsLastSelectedCategory { get; set; } = string.Empty;

    /// <summary>
    /// Last selected status filter in the Apps view (0=All, 1=Installed, 2=NotInstalled, 3=Selected, 4=Favorites, 5=HasUpdates).
    /// </summary>
    [System.ComponentModel.DataAnnotations.Range(0, 5, ErrorMessage = "Status filter must be between 0 and 5")]
    public int AppsLastStatusFilter { get; set; } = 0;

    /// <summary>
    /// Whether the Favorites column is visible in the Apps view.
    /// </summary>
    public bool AppsShowFavoritesColumn { get; set; } = true;

    /// <summary>
    /// Whether the Version column is visible in the Apps view.
    /// The name is new on purpose: older files hold a false that was never applied.
    /// </summary>
    public bool AppsVersionColumnVisible { get; set; } = true;

    /// <summary>
    /// Whether the Status column is visible in the Apps view.
    /// </summary>
    public bool AppsShowStatusColumn { get; set; } = true;

    /// <summary>
    /// Whether the Category column is visible in the Apps view.
    /// </summary>
    public bool AppsShowCategoryColumn { get; set; } = true;

    /// <summary>
    /// Whether the Sources column is visible in the Apps view.
    /// The name is new on purpose: older files hold a false that was never applied.
    /// </summary>
    public bool AppsSourcesColumnVisible { get; set; } = true;

    /// <summary>
    /// Whether the Logs column is visible in the Apps view.
    /// The name is new on purpose: older files hold a false that was never applied.
    /// </summary>
    public bool AppsLogsColumnVisible { get; set; } = true;

    #endregion

    /// <summary>
    /// Validates the settings model.
    /// </summary>
    public System.Collections.Generic.IEnumerable<System.ComponentModel.DataAnnotations.ValidationResult> Validate(
        System.ComponentModel.DataAnnotations.ValidationContext validationContext)
    {
        // High contrast mode is most useful with dark theme
        // This is a warning, not an error - just informational

        // Validate that parallel settings make sense together
        if (MaxParallelInstalls > MaxParallelScans)
        {
            yield return new System.ComponentModel.DataAnnotations.ValidationResult(
                "MaxParallelInstalls should not exceed MaxParallelScans for optimal performance",
                new[] { nameof(MaxParallelInstalls), nameof(MaxParallelScans) });
        }
    }
}

/// <summary>
/// Persisted restore bounds and launch state for the main window.
/// </summary>
public sealed class WindowPlacementSettings
{
    /// <summary>
    /// Restore-bounds left coordinate in WPF device-independent units.
    /// </summary>
    public double Left { get; set; }

    /// <summary>
    /// Restore-bounds top coordinate in WPF device-independent units.
    /// </summary>
    public double Top { get; set; }

    /// <summary>
    /// Restore-bounds width in WPF device-independent units.
    /// </summary>
    public double Width { get; set; }

    /// <summary>
    /// Restore-bounds height in WPF device-independent units.
    /// </summary>
    public double Height { get; set; }

    /// <summary>
    /// Persisted launch state. Only Normal and Maximized are restored.
    /// </summary>
    public string WindowState { get; set; } = "Normal";
}
