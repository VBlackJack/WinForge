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

#nullable enable

using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using WinForge.GUI.Exceptions;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;
using DataValidationContext = System.ComponentModel.DataAnnotations.ValidationContext;
using DataValidationResult = System.ComponentModel.DataAnnotations.ValidationResult;
using DataValidator = System.ComponentModel.DataAnnotations.Validator;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>
/// Service implementation for managing the application database.
/// Uses PowerShell backend via IPowerShellBridge for database operations.
/// </summary>
public class ApplicationDatabaseService : IApplicationDatabaseService, IStoredApplicationStore, IDisposable
{
    private bool _disposed;
    private readonly IPowerShellBridge _powerShellBridge;
    private readonly string _databasePath;
    private readonly string _repositoryRoot;
    private readonly ILoggingService _logger;
    private readonly SemaphoreSlim _operationLock = new(1, 1);

    /// <summary>
    /// Maximum allowed size for the applications database file (10MB).
    /// Prevents DoS attacks via extremely large JSON files.
    /// </summary>
    private const long MaxDatabaseFileSizeBytes = 10 * 1024 * 1024;

    private const string Sha256ChecksumPrefix = "sha256:";
    private const int Sha256HexLength = 64;
    private const string ExpectedHashProperty = "ExpectedSHA256";
    private const string LegacyHashProperty = "SHA256";
    private static readonly string[] MethodIndependentDetectionFields = ["Aliases", "StorePackageNames"];

    /// <summary>
    /// JSON document options with security limits to prevent DoS attacks.
    /// </summary>
    private static readonly JsonDocumentOptions SecureJsonDocumentOptions = new()
    {
        MaxDepth = 64, // Reasonable limit for applications.json structure
        AllowTrailingCommas = false,
        CommentHandling = JsonCommentHandling.Skip
    };

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        MaxDepth = 64
    };

    private static readonly string[] ClearableFields = ["InstallArguments", "PreferredUpdateSource"];

    private static readonly JsonSerializerOptions MergeJsonOptions = new(JsonOptions)
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.Never
    };

    /// <inheritdoc/>
    public string DatabasePath => _databasePath;

    /// <inheritdoc/>
    public event EventHandler<DatabaseChangedEventArgs>? DatabaseChanged;

    /// <summary>
    /// Initializes a new instance of ApplicationDatabaseService.
    /// </summary>
    /// <param name="powerShellBridge">PowerShell bridge for script execution.</param>
    public ApplicationDatabaseService(IPowerShellBridge powerShellBridge, ILoggerFactory? loggerFactory = null)
    {
        _powerShellBridge = powerShellBridge ?? throw new ArgumentNullException(nameof(powerShellBridge));
        _repositoryRoot = powerShellBridge.RepositoryRoot;
        _databasePath = Path.Combine(_repositoryRoot, "Apps", "Database", "applications.json");
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<ApplicationDatabaseService>();
    }

    /// <inheritdoc/>
    public async Task<IEnumerable<EditableApplicationModel>> LoadApplicationsAsync(CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();

        // Read JSON file directly instead of using PowerShell - more reliable on first launch
        if (!File.Exists(_databasePath))
        {
            return Enumerable.Empty<EditableApplicationModel>();
        }

        List<EditableApplicationModel> applications = new List<EditableApplicationModel>();

        try
        {
            // Security: Validate file size to prevent DoS via large files
            FileInfo fileInfo = new FileInfo(_databasePath);
            if (fileInfo.Length > MaxDatabaseFileSizeBytes)
            {
                _logger.LogWarning($"Database file too large: {fileInfo.Length} bytes (max: {MaxDatabaseFileSizeBytes})");
                return Enumerable.Empty<EditableApplicationModel>();
            }

            string jsonContent = await File.ReadAllTextAsync(_databasePath, cancellationToken);
            // Security: Use secure JSON options with depth limit
            using JsonDocument document = JsonDocument.Parse(jsonContent, SecureJsonDocumentOptions);

            if (TryGetPropertyCaseInsensitive(document.RootElement, "Applications", out JsonElement appsElement))
            {
                foreach (JsonProperty appProperty in appsElement.EnumerateObject())
                {
                    string appId = appProperty.Name;
                    JsonElement appData = appProperty.Value;

                    EditableApplicationModel? app = ParseApplicationFromJson(appData);
                    if (app != null)
                    {
                        app.AppId = appId; // AppId is the property name in JSON
                        applications.Add(app);
                    }
                }
            }
        }
        catch (Exception ex) when (ex is JsonException or IOException)
        {
            _logger.LogError("Failed to load applications", ex);
            // Return empty list on error
        }

        return applications;
    }

    /// <inheritdoc/>
    public async Task<EditableApplicationModel?> GetApplicationAsync(string appId, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(appId))
        {
            return null;
        }

        cancellationToken.ThrowIfCancellationRequested();

        // Read directly from JSON file
        if (!File.Exists(_databasePath))
        {
            return null;
        }

        try
        {
            // Security: Validate file size to prevent DoS via large files
            FileInfo fileInfo = new FileInfo(_databasePath);
            if (fileInfo.Length > MaxDatabaseFileSizeBytes)
            {
                _logger.LogWarning($"Database file too large: {fileInfo.Length} bytes");
                return null;
            }

            string jsonContent = await File.ReadAllTextAsync(_databasePath, cancellationToken);
            // Security: Use secure JSON options with depth limit
            using JsonDocument document = JsonDocument.Parse(jsonContent, SecureJsonDocumentOptions);

            if (TryGetPropertyCaseInsensitive(document.RootElement, "Applications", out JsonElement appsElement) &&
                TryGetPropertyCaseInsensitive(appsElement, appId, out JsonElement appData))
            {
                EditableApplicationModel? app = ParseApplicationFromJson(appData);
                if (app != null)
                {
                    app.AppId = appId;
                }
                return app;
            }

            return null;
        }
        catch (Exception ex) when (ex is JsonException or IOException)
        {
            return null;
        }
    }

    /// <inheritdoc/>
    public async Task<ApplicationSaveResult> SaveApplicationAsync(
        EditableApplicationModel application,
        bool isNew,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(application);

        // Validate locally first
        ApplicationValidationResult validation = await ValidateApplicationAsync(application, isNew, cancellationToken);
        if (!validation.IsValid)
        {
            return new ApplicationSaveResult(
                false,
                Loc.Apps_ValidationFailed,
                validation.Errors.Select(e => $"{e.Field}: {e.Message}"));
        }

        await _operationLock.WaitAsync(cancellationToken);
        try
        {
            string appJson = await MergeWithExistingEntryAsync(
                application,
                cancellationToken);

            string script = $@"
                Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
                $appData = @'
{appJson}
'@ | ConvertFrom-Json
                $result = Set-Application -Application $appData
                $result | ConvertTo-Json -Depth 5 -Compress
            ";

            string result = await ExecutePowerShellAsync(script, cancellationToken);

            if (string.IsNullOrWhiteSpace(result))
            {
                return new ApplicationSaveResult(false, Loc.Apps_SaveFailed);
            }

            using JsonDocument document = JsonDocument.Parse(result);
            JsonElement root = document.RootElement;

            bool success = root.TryGetProperty("Success", out JsonElement successProp) && successProp.GetBoolean();

            if (!success)
            {
                List<string> errors = new List<string>();
                if (root.TryGetProperty("Errors", out JsonElement errorsProp) && errorsProp.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement error in errorsProp.EnumerateArray())
                    {
                        string? field = error.TryGetProperty("Field", out JsonElement fieldProp) ? fieldProp.GetString() : "Unknown";
                        string? message = error.TryGetProperty("Message", out JsonElement msgProp) ? msgProp.GetString() : "Error";
                        errors.Add($"{field}: {message}");
                    }
                }

                return new ApplicationSaveResult(false, Loc.Apps_SaveFailed, errors);
            }

            // Raise event
            DatabaseChangeType changeType = isNew ? DatabaseChangeType.Added : DatabaseChangeType.Updated;
            OnDatabaseChanged(new DatabaseChangedEventArgs
            {
                ChangeType = changeType,
                AffectedAppIds = new[] { application.AppId }
            });

            return new ApplicationSaveResult(true);
        }
        finally
        {
            _operationLock.Release();
        }
    }

    /// <inheritdoc/>
    public async Task<bool> DeleteApplicationAsync(string appId, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(appId))
        {
            return false;
        }

        await _operationLock.WaitAsync(cancellationToken);
        try
        {
            string script = $@"
                Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
                $result = Remove-Application -AppId '{PowerShellValidation.EscapeSingleQuoted(appId)}'
                $result | ConvertTo-Json -Depth 5 -Compress
            ";

            string result = await ExecutePowerShellAsync(script, cancellationToken);

            if (string.IsNullOrWhiteSpace(result))
            {
                return false;
            }

            using JsonDocument document = JsonDocument.Parse(result);
            bool success = document.RootElement.TryGetProperty("Success", out JsonElement successProp) && successProp.GetBoolean();

            if (success)
            {
                OnDatabaseChanged(DatabaseChangedEventArgs.Deleted(appId));
            }

            return success;
        }
        finally
        {
            _operationLock.Release();
        }
    }

    /// <inheritdoc/>
    public async Task<string?> GetStoredEntryAsync(string appId, CancellationToken cancellationToken = default)
    {
        JsonObject? applications = await ReadStoredApplicationsAsync(cancellationToken);
        return string.IsNullOrWhiteSpace(appId) ? null : (applications?[appId] as JsonObject)?.ToJsonString();
    }

    /// <inheritdoc/>
    public async Task<ApplicationSaveResult> RestoreStoredEntryAsync(
        string appId,
        string entryJson,
        bool replaceExisting = false,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(appId);
        ArgumentException.ThrowIfNullOrWhiteSpace(entryJson);

        await _operationLock.WaitAsync(cancellationToken);
        try
        {
            string script = $@"
                Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
                $entry = @'
{entryJson}
'@ | ConvertFrom-Json
                $result = Restore-Application -AppId '{PowerShellValidation.EscapeSingleQuoted(appId)}' -Entry $entry{(replaceExisting ? " -Replace" : string.Empty)}
                $result | ConvertTo-Json -Depth 5 -Compress
            ";

            string result = await ExecutePowerShellAsync(script, cancellationToken);
            if (string.IsNullOrWhiteSpace(result))
            {
                return new ApplicationSaveResult(false, Loc.Apps_SaveFailed);
            }

            using JsonDocument document = JsonDocument.Parse(result);
            bool success = document.RootElement.TryGetProperty("Success", out JsonElement successProp) && successProp.GetBoolean();
            if (!success)
            {
                string? error = GetStringProperty(document.RootElement, "Error");
                return new ApplicationSaveResult(false, Loc.Apps_SaveFailed, string.IsNullOrEmpty(error) ? null : [error]);
            }

            OnDatabaseChanged(replaceExisting ? DatabaseChangedEventArgs.Updated(appId) : DatabaseChangedEventArgs.Added(appId));
            return new ApplicationSaveResult(true);
        }
        finally
        {
            _operationLock.Release();
        }
    }

    /// <inheritdoc/>
    public async Task<ApplicationValidationResult> ValidateApplicationAsync(
        EditableApplicationModel application,
        bool isNew,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(application);

        List<ApplicationValidationError> errors = new List<ApplicationValidationError>();

        // Local validation using DataAnnotations
        DataValidationContext validationContext = new DataValidationContext(application);
        List<DataValidationResult> validationResults = new List<DataValidationResult>();
        DataValidator.TryValidateObject(application, validationContext, validationResults, true);

        foreach (DataValidationResult vr in validationResults)
        {
            string fieldName = vr.MemberNames.FirstOrDefault() ?? "Unknown";
            errors.Add(new ApplicationValidationError(fieldName, vr.ErrorMessage ?? "Validation failed"));
        }

        // Validate sources
        if (application.IsMissingInstallSource)
        {
            errors.Add(new ApplicationValidationError(nameof(application.Sources), Loc.Validation_AtLeastOneSource));
        }

        if (application.Sources?.DirectDownloadConfig != null)
        {
            AddNestedValidationErrors(
                application.Sources.DirectDownloadConfig,
                $"{nameof(application.Sources)}.{nameof(application.Sources.DirectDownloadConfig)}",
                errors);
        }

        // Check ID uniqueness for new applications
        if (isNew && !string.IsNullOrWhiteSpace(application.AppId))
        {
            if (await ApplicationExistsAsync(application.AppId, cancellationToken))
            {
                errors.Add(new ApplicationValidationError(
                    nameof(application.AppId),
                    string.Format(Loc.Validation_DuplicateAppId, application.AppId)));
            }
        }

        return errors.Count == 0
            ? ApplicationValidationResult.Valid()
            : ApplicationValidationResult.Invalid(errors);
    }

    private static void AddNestedValidationErrors(
        object instance,
        string fieldPrefix,
        ICollection<ApplicationValidationError> errors)
    {
        DataValidationContext validationContext = new DataValidationContext(instance);
        List<DataValidationResult> validationResults = new List<DataValidationResult>();
        DataValidator.TryValidateObject(instance, validationContext, validationResults, validateAllProperties: true);

        foreach (DataValidationResult validationResult in validationResults)
        {
            string memberName = validationResult.MemberNames.FirstOrDefault() ?? string.Empty;
            string fieldName = string.IsNullOrWhiteSpace(memberName)
                ? fieldPrefix
                : $"{fieldPrefix}.{memberName}";
            errors.Add(new ApplicationValidationError(fieldName, validationResult.ErrorMessage ?? "Validation failed"));
        }
    }

    /// <inheritdoc/>
    public async Task<bool> ApplicationExistsAsync(string appId, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(appId))
        {
            return false;
        }

        EditableApplicationModel? existing = await GetApplicationAsync(appId, cancellationToken);
        return existing != null;
    }

    /// <inheritdoc/>
    public async Task<IEnumerable<string>> GetCategoriesAsync(CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();

        // Read categories directly from JSON file
        if (!File.Exists(_databasePath))
        {
            return Enumerable.Empty<string>();
        }

        try
        {
            string jsonContent = await File.ReadAllTextAsync(_databasePath, cancellationToken);
            using JsonDocument document = JsonDocument.Parse(jsonContent);

            HashSet<string> categories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (TryGetPropertyCaseInsensitive(document.RootElement, "Applications", out JsonElement appsElement))
            {
                foreach (JsonProperty appProperty in appsElement.EnumerateObject())
                {
                    if (TryGetPropertyCaseInsensitive(appProperty.Value, "Category", out JsonElement categoryElement) &&
                        categoryElement.ValueKind == JsonValueKind.String)
                    {
                        string? category = categoryElement.GetString();
                        if (!string.IsNullOrEmpty(category))
                        {
                            categories.Add(category);
                        }
                    }
                }
            }

            return categories.OrderBy(c => c).ToList();
        }
        catch (Exception ex) when (ex is JsonException or IOException)
        {
            return Enumerable.Empty<string>();
        }
    }

    /// <inheritdoc/>
    public async Task<ApplicationImportResult> ImportApplicationsAsync(
        string filePath,
        ImportMode mode,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
        {
            return new ApplicationImportResult(false, 0, 0, 0, new[] { Loc.Apps_FileNotFound });
        }

        await _operationLock.WaitAsync(cancellationToken);
        try
        {
            string modeString = mode.ToString();

            string script = $@"
                Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
                $result = Import-ApplicationsFromFile -Path '{PowerShellValidation.EscapeSingleQuoted(filePath)}' -Mode '{modeString}'
                $result | ConvertTo-Json -Depth 5 -Compress
            ";

            string result = await ExecutePowerShellAsync(script, cancellationToken);

            if (string.IsNullOrWhiteSpace(result))
            {
                return new ApplicationImportResult(false, 0, 0, 0, new[] { Loc.Apps_ImportFailed });
            }

            using JsonDocument document = JsonDocument.Parse(result);
            JsonElement root = document.RootElement;

            bool success = root.TryGetProperty("Success", out JsonElement successProp) && successProp.GetBoolean();
            int added = root.TryGetProperty("Added", out JsonElement addedProp) ? addedProp.GetInt32() : 0;
            int updated = root.TryGetProperty("Updated", out JsonElement updatedProp) ? updatedProp.GetInt32() : 0;
            int skipped = root.TryGetProperty("Skipped", out JsonElement skippedProp) ? skippedProp.GetInt32() : 0;

            List<string> errors = new List<string>();
            if (root.TryGetProperty("Error", out JsonElement errorProp) && errorProp.ValueKind == JsonValueKind.String)
            {
                string? error = errorProp.GetString();
                if (!string.IsNullOrEmpty(error))
                {
                    errors.Add(error);
                }
            }

            // One reason for each entry the module skipped
            if (root.TryGetProperty("Errors", out JsonElement skippedReasons) && skippedReasons.ValueKind == JsonValueKind.Array)
            {
                foreach (string? reason in skippedReasons.EnumerateArray().Select(element => element.GetString()))
                {
                    if (!string.IsNullOrEmpty(reason))
                    {
                        errors.Add(reason);
                    }
                }
            }

            if (success)
            {
                OnDatabaseChanged(new DatabaseChangedEventArgs
                {
                    ChangeType = DatabaseChangeType.Imported
                });
            }

            return new ApplicationImportResult(success, added, updated, skipped, errors);
        }
        finally
        {
            _operationLock.Release();
        }
    }

    /// <inheritdoc/>
    public async Task<bool> ExportApplicationsAsync(
        IEnumerable<string> appIds,
        string filePath,
        CancellationToken cancellationToken = default)
    {
        List<string>? appIdList = appIds?.ToList();
        if (appIdList == null || appIdList.Count == 0 || string.IsNullOrWhiteSpace(filePath))
        {
            return false;
        }

        // Validate and escape app IDs
        string escapedIds = string.Join("','", appIdList.Select(PowerShellValidation.EscapeSingleQuoted));

        string script = $@"
            Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
            $appIds = @('{escapedIds}')
            if (Export-ApplicationsToFile -AppIds $appIds -Path '{PowerShellValidation.EscapeSingleQuoted(filePath)}' -ErrorAction SilentlyContinue -ErrorVariable exportErrors) {{ 'True' }}
            else {{ $exportErrors | Select-Object -Last 1 | ForEach-Object {{ $_.ToString() }} }}
        ";

        // Called directly: a failure of PowerShell itself is a reason the user must see too.
        string result = (await _powerShellBridge.ExecuteCommandAsync(script, cancellationToken))?.Trim() ?? string.Empty;
        if (result.Equals("True", StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        if (result.Length > 0)
        {
            throw new ApplicationDatabaseException(result);
        }

        return false;
    }

    /// <inheritdoc/>
    public async Task<string> CreateBackupAsync(CancellationToken cancellationToken = default)
    {
        string script = $@"
            Import-Module '{PowerShellValidation.EscapeSingleQuoted(Path.Join(_repositoryRoot, "Modules", "ApplicationDatabase.psm1"))}' -Force
            New-DatabaseBackup
        ";

        string result = await ExecutePowerShellAsync(script, cancellationToken);
        return result?.Trim() ?? string.Empty;
    }

    #region Private Methods

    /// <summary>
    /// Executes a PowerShell script asynchronously.
    /// </summary>
    private async Task<string> ExecutePowerShellAsync(string script, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        try
        {
            return await _powerShellBridge.ExecuteCommandAsync(script, cancellationToken);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            _logger.LogError("PowerShell execution error", ex);
            return string.Empty;
        }
    }

    /// <summary>
    /// Parses an EditableApplicationModel from a JSON element.
    /// </summary>
    private static EditableApplicationModel? ParseApplicationFromJson(JsonElement element)
    {
        if (element.ValueKind != JsonValueKind.Object)
        {
            return null;
        }

        EditableApplicationModel app = new EditableApplicationModel
        {
            AppId = GetStringProperty(element, "AppId") ?? string.Empty,
            Name = GetStringProperty(element, "Name") ?? string.Empty,
            Category = GetStringProperty(element, "Category") ?? string.Empty,
            Description = GetStringProperty(element, "Description") ?? string.Empty,
            InstallArguments = GetStringProperty(element, "InstallArguments") ?? string.Empty,
            InstallMethod = GetStringProperty(element, "InstallMethod") ?? string.Empty,
            PreferredUpdateSource = GetStringProperty(element, "PreferredUpdateSource") ?? string.Empty,
            DefaultPriority = GetIntProperty(element, "DefaultPriority", 50),
            DefaultRequired = GetBoolProperty(element, "DefaultRequired"),
            LastVerified = GetStringProperty(element, "LastVerified") ?? string.Empty,
            Verified = GetBoolProperty(element, "Verified"),
            Homepage = GetStringProperty(element, "Homepage") ?? string.Empty
        };

        // Parse Sources
        if (TryGetPropertyCaseInsensitive(element, "Sources", out JsonElement sourcesElement) && sourcesElement.ValueKind == JsonValueKind.Object)
        {
            app.Sources = ParseSourcesFromJson(sourcesElement, app.InstallArguments);
        }

        // Parse Detection
        if (TryGetPropertyCaseInsensitive(element, "Detection", out JsonElement detectionElement) && detectionElement.ValueKind == JsonValueKind.Object)
        {
            app.Detection = ParseDetectionFromJson(detectionElement);
        }

        // Parse Tags
        if (TryGetPropertyCaseInsensitive(element, "Tags", out JsonElement tagsElement) && tagsElement.ValueKind == JsonValueKind.Array)
        {
            app.Tags = tagsElement.EnumerateArray()
                .Where(e => e.ValueKind == JsonValueKind.String)
                .Select(e => e.GetString())
                .Where(s => !string.IsNullOrEmpty(s))
                .Cast<string>()
                .ToList();
        }

        // Parse EnvironmentRestrictions
        if (TryGetPropertyCaseInsensitive(element, "EnvironmentRestrictions", out JsonElement envElement) && envElement.ValueKind == JsonValueKind.Array)
        {
            app.EnvironmentRestrictions = envElement.EnumerateArray()
                .Where(e => e.ValueKind == JsonValueKind.String)
                .Select(e => e.GetString())
                .Where(s => !string.IsNullOrEmpty(s))
                .Cast<string>()
                .ToList();
        }

        return app;
    }

    /// <summary>
    /// Parses ApplicationSourcesModel from JSON.
    /// </summary>
    private static ApplicationSourcesModel ParseSourcesFromJson(JsonElement element, string installArguments)
    {
        ApplicationSourcesModel sources = new ApplicationSourcesModel
        {
            Winget = GetStringProperty(element, "Winget"),
            Chocolatey = GetStringProperty(element, "Chocolatey"),
            Store = GetStringProperty(element, "Store"),
            DirectUrl = GetStringProperty(element, "DirectUrl"),
            ExpectedPublisher = GetStringProperty(element, "ExpectedPublisher")
        };

        // Parse extended configs
        if (TryGetPropertyCaseInsensitive(element, "WingetConfig", out JsonElement wingetConfig) && wingetConfig.ValueKind == JsonValueKind.Object)
        {
            sources.WingetConfig = new WingetSourceConfig
            {
                Version = GetStringProperty(wingetConfig, "Version") ?? string.Empty,
                Source = GetStringProperty(wingetConfig, "Source") ?? string.Empty,
                AdditionalArgs = GetStringProperty(wingetConfig, "AdditionalArgs") ?? string.Empty
            };
        }

        if (TryGetPropertyCaseInsensitive(element, "ChocolateyConfig", out JsonElement chocoConfig) && chocoConfig.ValueKind == JsonValueKind.Object)
        {
            sources.ChocolateyConfig = new ChocolateySourceConfig
            {
                Version = GetStringProperty(chocoConfig, "Version") ?? string.Empty,
                AdditionalArgs = GetStringProperty(chocoConfig, "AdditionalArgs") ?? string.Empty
            };
        }

        if (TryGetPropertyCaseInsensitive(element, "DirectDownloadConfig", out JsonElement directConfig) && directConfig.ValueKind == JsonValueKind.Object)
        {
            sources.DirectDownloadConfig = new DirectDownloadSourceConfig
            {
                InstallerType = GetStringProperty(directConfig, "InstallerType") ?? "exe",
                SilentArgs = GetStringProperty(directConfig, "SilentArgs") ?? string.Empty,
                Checksum = GetStringProperty(directConfig, "Checksum") ?? string.Empty,
                FileName = GetStringProperty(directConfig, "FileName") ?? string.Empty
            };
        }

        // The engine verifies the hash of the sources, so that is the one to show.
        string editorChecksum = FormatEditorChecksum(ReadStoredHash(element));
        if (sources.DirectDownloadConfig != null && editorChecksum.Length > 0)
        {
            sources.DirectDownloadConfig.Checksum = editorChecksum;
        }

        if (!string.IsNullOrWhiteSpace(sources.DirectUrl) && sources.DirectDownloadConfig == null)
        {
            sources.DirectDownloadConfig = new DirectDownloadSourceConfig
            {
                InstallerType = "exe",
                SilentArgs = installArguments,
                Checksum = editorChecksum,
                FileName = string.Empty
            };
        }

        return sources;
    }

    /// <summary>
    /// The stored hash of a Sources element; older editor versions wrote it as SHA256.
    /// </summary>
    private static string? ReadStoredHash(JsonElement sources)
    {
        return GetStringProperty(sources, ExpectedHashProperty) ?? GetStringProperty(sources, LegacyHashProperty);
    }

    /// <summary>
    /// Parses ApplicationDetectionModel from JSON.
    /// </summary>
    private static ApplicationDetectionModel ParseDetectionFromJson(JsonElement element)
    {
        string method = GetStringProperty(element, "Method") ?? "Registry";
        string targetField = GetDetectionTargetField(method);

        return new ApplicationDetectionModel
        {
            Method = method,
            Path = GetStringProperty(element, targetField) ?? GetStringProperty(element, "Path") ?? string.Empty,
            VersionKey = GetStringProperty(element, "VersionKey") ?? string.Empty,
            MinVersion = GetStringProperty(element, "MinVersion") ?? string.Empty
        };
    }

    /// <summary>
    /// Name of the rule field the editor's single target box stands for.
    /// </summary>
    private static string GetDetectionTargetField(string method)
    {
        return method.ToDetectionMethod() switch
        {
            DetectionMethod.Command => "Command",
            DetectionMethod.StoreApp => "PackageName",
            DetectionMethod.WindowsFeature => "Feature",
            _ => "Path"
        };
    }

    private static JsonObject? BuildDetectionObject(ApplicationDetectionModel? detection)
    {
        if (detection == null)
        {
            return null;
        }

        return new JsonObject
        {
            ["Method"] = detection.Method,
            [GetDetectionTargetField(detection.Method)] = detection.Path,
            ["VersionKey"] = detection.VersionKey,
            ["MinVersion"] = detection.MinVersion
        };
    }

    /// <summary>
    /// Converts an EditableApplicationModel to a JSON string for PowerShell.
    /// </summary>
    private static string ConvertToJsonObject(EditableApplicationModel app, JsonSerializerOptions options)
    {
        string canonicalInstallArguments = GetCanonicalInstallArguments(app);
        string? canonicalSha256 = ExtractSha256Hex(app.Sources.DirectDownloadConfig?.Checksum);

        object obj = new
        {
            app.AppId,
            app.Name,
            app.Category,
            InstallMethod = NormalizeOptionalString(app.InstallMethod),
            Description = app.Description ?? string.Empty,
            InstallArguments = canonicalInstallArguments,
            PreferredUpdateSource = NormalizeOptionalString(app.PreferredUpdateSource),
            Sources = new
            {
                app.Sources.Winget,
                app.Sources.Chocolatey,
                app.Sources.Store,
                app.Sources.DirectUrl,
                ExpectedPublisher = NormalizeOptionalString(app.Sources.ExpectedPublisher),
                ExpectedSHA256 = canonicalSha256,
                // Older readers know the second name: both always hold the same value.
                SHA256 = canonicalSha256,
                WingetConfig = app.Sources.WingetConfig != null ? new
                {
                    app.Sources.WingetConfig.Version,
                    app.Sources.WingetConfig.Source,
                    app.Sources.WingetConfig.AdditionalArgs
                } : null,
                ChocolateyConfig = app.Sources.ChocolateyConfig != null ? new
                {
                    app.Sources.ChocolateyConfig.Version,
                    app.Sources.ChocolateyConfig.AdditionalArgs
                } : null,
                DirectDownloadConfig = app.Sources.DirectDownloadConfig != null ? new
                {
                    app.Sources.DirectDownloadConfig.InstallerType,
                    app.Sources.DirectDownloadConfig.SilentArgs,
                    app.Sources.DirectDownloadConfig.Checksum,
                    app.Sources.DirectDownloadConfig.FileName
                } : null
            },
            Detection = BuildDetectionObject(app.Detection),
            app.DefaultPriority,
            app.DefaultRequired,
            EnvironmentRestrictions = app.EnvironmentRestrictions ?? new List<string>(),
            Tags = app.Tags ?? new List<string>(),
            LastVerified = app.LastVerified ?? string.Empty,
            app.Verified,
            Homepage = app.Homepage ?? string.Empty
        };

        return JsonSerializer.Serialize(obj, options);
    }

    /// <summary>
    /// Applies the editor's fields to the stored entry, so that saving keeps every field
    /// the editor does not manage (detection command, package name, alternate paths...).
    /// </summary>
    internal async Task<string> MergeWithExistingEntryAsync(
        EditableApplicationModel application,
        CancellationToken cancellationToken)
    {
        string editorJson = ConvertToJsonObject(application, JsonOptions);
        JsonObject? applications = await ReadStoredApplicationsAsync(cancellationToken);

        // A duplicate not saved yet starts from the entry it copies.
        if ((applications?[application.AppId] ?? applications?[application.CopiedFromAppId]) is not JsonObject existing)
        {
            return editorJson;
        }

        JsonObject merged = (JsonObject)existing.DeepClone();
        // Nulls are kept here: they are how an emptied field reaches the merge.
        JsonObject edited = (JsonObject)JsonNode.Parse(ConvertToJsonObject(application, MergeJsonOptions))!;
        // The editor has no box for the method: a model without one says nothing about it.
        if (edited["InstallMethod"] == null)
        {
            edited.Remove("InstallMethod");
        }

        KeepUnmanagedHash(edited);
        DropSynthesizedDirectDownload(merged, edited);
        ReconcileStoredHash(merged, edited);
        DropFieldsOfReplacedDetectionMethod(merged, edited);
        MergeManagedFields(merged, edited);
        SynchronizeLegacyHash(merged);
        MarkClearedFields(existing, merged);
        return merged.ToJsonString(JsonOptions);
    }

    /// <summary>
    /// The entries of the catalogue file, or null when it cannot be read.
    /// </summary>
    private async Task<JsonObject?> ReadStoredApplicationsAsync(CancellationToken cancellationToken)
    {
        if (!File.Exists(_databasePath) || new FileInfo(_databasePath).Length > MaxDatabaseFileSizeBytes)
        {
            return null;
        }

        try
        {
            string content = await File.ReadAllTextAsync(_databasePath, cancellationToken);
            return JsonNode.Parse(content, documentOptions: SecureJsonDocumentOptions) is JsonObject root
                ? FindProperty(root, "Applications")?.Value as JsonObject
                : null;
        }
        catch (Exception ex) when (ex is JsonException or IOException)
        {
            _logger.LogError("Failed to read the existing application entry", ex);
            return null;
        }
    }

    /// <summary>
    /// Overwrites the fields present in <paramref name="edited"/>. An emptied value removes
    /// the field; a field that was absent or already empty is left as it was.
    /// </summary>
    private static void MergeManagedFields(JsonObject target, JsonObject edited)
    {
        foreach (KeyValuePair<string, JsonNode?> field in edited)
        {
            // The name is the stored spelling, or the edited one when there is none.
            bool exists = TryFindProperty(target, field.Key, out string name, out JsonNode? current);

            if (IsBlank(field.Value))
            {
                if (exists && !IsBlank(current))
                {
                    target.Remove(name);
                }
            }
            else if (field.Value is JsonObject editedChild && current is JsonObject targetChild)
            {
                MergeManagedFields(targetChild, editedChild);
            }
            else if (!IsSameHash(name, current, field.Value))
            {
                target[name] = field.Value!.DeepClone();
            }
        }
    }

    /// <summary>
    /// The database module starts from the stored entry, so a field emptied here must be
    /// sent as null for it to be removed there.
    /// </summary>
    private static void MarkClearedFields(JsonObject existing, JsonObject merged)
    {
        foreach (string name in ClearableFields)
        {
            KeyValuePair<string, JsonNode?>? stored = FindProperty(existing, name);
            if (stored != null && !IsBlank(stored.Value.Value) && FindProperty(merged, name) == null)
            {
                merged[stored.Value.Key] = null;
            }
        }
    }

    /// <summary>
    /// The editor shows a default direct download configuration for an entry that has only
    /// a URL. Saving it untouched must not write it, since it assumes an exe installer.
    /// </summary>
    private static void DropSynthesizedDirectDownload(JsonObject existing, JsonObject edited)
    {
        if (FindProperty(existing, "Sources")?.Value is not JsonObject existingSources ||
            FindProperty(existingSources, "DirectDownloadConfig") != null ||
            edited["Sources"] is not JsonObject editedSources ||
            editedSources["DirectDownloadConfig"] is not JsonObject config)
        {
            return;
        }

        string installArguments = FindProperty(existing, "InstallArguments")?.Value?.ToString() ?? string.Empty;
        string checksum = FormatEditorChecksum(ReadStoredHash(existingSources));
        if (config["InstallerType"]?.ToString() == "exe" &&
            (config["SilentArgs"]?.ToString() ?? string.Empty) == installArguments &&
            (config["Checksum"]?.ToString() ?? string.Empty) == checksum &&
            string.IsNullOrEmpty(config["FileName"]?.ToString()))
        {
            editedSources.Remove("DirectDownloadConfig");
        }
    }

    /// <summary>
    /// A stored hash belongs to the file behind the stored URL: it goes when the URL
    /// changes, unless another one was typed. A value the editor cannot show, such as the
    /// validation opt-out, is kept while the URL stays. Hashes are written as ExpectedSHA256,
    /// which the engine enforces, and as SHA256 with the same value.
    /// </summary>
    private static void ReconcileStoredHash(JsonObject existing, JsonObject edited)
    {
        if (FindProperty(existing, "Sources")?.Value is not JsonObject storedSources ||
            edited["Sources"] is not JsonObject editedSources)
        {
            return;
        }

        // An entry may hold its hash in the download configuration alone.
        string? storedHash = ReadStoredHash(storedSources) ??
            ExtractSha256Hex((FindProperty(storedSources, "DirectDownloadConfig")?.Value as JsonObject)?["Checksum"]?.ToString());
        string? editedHash = editedSources[ExpectedHashProperty]?.ToString();
        bool sameUrl = string.Equals(
            FindProperty(storedSources, "DirectUrl")?.Value?.ToString() ?? string.Empty,
            editedSources["DirectUrl"]?.ToString() ?? string.Empty,
            StringComparison.Ordinal);

        if (!sameUrl)
        {
            RemoveProperty(storedSources, ExpectedHashProperty);
            RemoveProperty(storedSources, LegacyHashProperty);
            if (storedHash != null && string.Equals(storedHash, editedHash, StringComparison.OrdinalIgnoreCase))
            {
                RemoveHashes(editedSources);
                if (editedSources["DirectDownloadConfig"] is JsonObject config)
                {
                    config["Checksum"] = string.Empty;
                }
            }
        }
        else if (editedHash == null && storedHash != null && !IsSha256Hex(storedHash))
        {
            RemoveHashes(editedSources);
        }
    }

    /// <summary>
    /// SHA256 always repeats ExpectedSHA256 exactly, letter case included.
    /// </summary>
    private static void SynchronizeLegacyHash(JsonObject merged)
    {
        if (FindProperty(merged, "Sources")?.Value is JsonObject sources &&
            FindProperty(sources, ExpectedHashProperty)?.Value is JsonValue hash)
        {
            RemoveProperty(sources, LegacyHashProperty);
            sources[LegacyHashProperty] = hash.DeepClone();
        }
    }

    private static void RemoveHashes(JsonObject sources)
    {
        RemoveProperty(sources, ExpectedHashProperty);
        RemoveProperty(sources, LegacyHashProperty);
    }

    private static string? ReadStoredHash(JsonObject sources)
    {
        string? hash = FindProperty(sources, ExpectedHashProperty)?.Value?.ToString();
        return string.IsNullOrEmpty(hash) ? FindProperty(sources, LegacyHashProperty)?.Value?.ToString() : hash;
    }

    private static void RemoveProperty(JsonObject node, string name)
    {
        KeyValuePair<string, JsonNode?>? property = FindProperty(node, name);
        if (property != null)
        {
            node.Remove(property.Value.Key);
        }
    }

    /// <summary>
    /// The editor derives Sources.ExpectedSHA256 from the direct download checksum: without
    /// that configuration it has no say on a stored hash.
    /// </summary>
    private static void KeepUnmanagedHash(JsonObject edited)
    {
        if (edited["Sources"] is JsonObject sources && sources["DirectDownloadConfig"] == null)
        {
            RemoveHashes(sources);
        }
    }

    private static void DropFieldsOfReplacedDetectionMethod(JsonObject existing, JsonObject edited)
    {
        if (TryFindProperty(existing, "Detection", out string detectionKey, out JsonNode? stored) &&
            stored is JsonObject detection &&
            edited["Detection"] is JsonObject editedDetection &&
            !string.Equals(
                FindProperty(detection, "Method")?.Value?.ToString(),
                editedDetection["Method"]?.ToString(),
                StringComparison.OrdinalIgnoreCase))
        {
            // Names and packages identify the application, not the method that looks for it.
            JsonObject kept = new JsonObject();
            foreach (KeyValuePair<string, JsonNode?> field in MethodIndependentDetectionFields
                .Select(name => FindProperty(detection, name))
                .OfType<KeyValuePair<string, JsonNode?>>())
            {
                kept[field.Key] = field.Value?.DeepClone();
            }

            existing[detectionKey] = kept;
        }
    }

    private static bool TryFindProperty(JsonObject node, string name, out string key, out JsonNode? value)
    {
        if (FindProperty(node, name) is not KeyValuePair<string, JsonNode?> property)
        {
            key = name;
            value = null;
            return false;
        }

        key = property.Key;
        value = property.Value;
        return true;
    }

    private static KeyValuePair<string, JsonNode?>? FindProperty(JsonObject node, string name)
    {
        foreach (KeyValuePair<string, JsonNode?> property in node)
        {
            if (string.Equals(property.Key, name, StringComparison.OrdinalIgnoreCase))
            {
                return property;
            }
        }

        return null;
    }

    private static bool IsBlank(JsonNode? node)
    {
        return node == null || (node is JsonValue value && value.TryGetValue(out string? text) && text.Length == 0);
    }

    private static bool IsSameHash(string name, JsonNode? current, JsonNode? edited)
    {
        return (name.Equals(ExpectedHashProperty, StringComparison.OrdinalIgnoreCase) ||
                name.Equals(LegacyHashProperty, StringComparison.OrdinalIgnoreCase)) &&
            string.Equals(current?.ToString(), edited?.ToString(), StringComparison.OrdinalIgnoreCase);
    }

    private static string? NormalizeOptionalString(string? value)
    {
        return string.IsNullOrWhiteSpace(value) ? null : value.Trim();
    }

    private static string GetCanonicalInstallArguments(EditableApplicationModel app)
    {
        string? directDownloadArgs = app.Sources.DirectDownloadConfig?.SilentArgs;
        if (!string.IsNullOrWhiteSpace(directDownloadArgs))
        {
            return directDownloadArgs;
        }

        return app.InstallArguments ?? string.Empty;
    }

    private static string? ExtractSha256Hex(string? checksum)
    {
        if (string.IsNullOrWhiteSpace(checksum))
        {
            return null;
        }

        string trimmedChecksum = checksum.Trim();
        if (!trimmedChecksum.StartsWith(Sha256ChecksumPrefix, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        string hex = trimmedChecksum[Sha256ChecksumPrefix.Length..];
        return IsSha256Hex(hex) ? hex.ToUpperInvariant() : null;
    }

    private static string FormatEditorChecksum(string? bareSha256)
    {
        if (string.IsNullOrWhiteSpace(bareSha256))
        {
            return string.Empty;
        }

        string trimmedSha256 = bareSha256.Trim();
        return IsSha256Hex(trimmedSha256)
            ? $"{Sha256ChecksumPrefix}{trimmedSha256.ToLowerInvariant()}"
            : string.Empty;
    }

    private static bool IsSha256Hex(string value)
    {
        if (value.Length != Sha256HexLength)
        {
            return false;
        }

        foreach (char character in value)
        {
            if (!Uri.IsHexDigit(character))
            {
                return false;
            }
        }

        return true;
    }

    /// <summary>
    /// Gets a string property from a JSON element.
    /// </summary>
    private static string? GetStringProperty(JsonElement element, string propertyName)
    {
        return TryGetPropertyCaseInsensitive(element, propertyName, out JsonElement prop) && prop.ValueKind == JsonValueKind.String
            ? prop.GetString()
            : null;
    }

    /// <summary>
    /// Gets an integer property from a JSON element.
    /// </summary>
    private static int GetIntProperty(JsonElement element, string propertyName, int defaultValue = 0)
    {
        return TryGetPropertyCaseInsensitive(element, propertyName, out JsonElement prop) &&
               JsonHelper.TryGetWholeNumber(prop, out int value)
            ? value
            : defaultValue;
    }

    /// <summary>
    /// Gets a boolean property from a JSON element.
    /// </summary>
    private static bool GetBoolProperty(JsonElement element, string propertyName, bool defaultValue = false)
    {
        if (TryGetPropertyCaseInsensitive(element, propertyName, out JsonElement prop))
        {
            return prop.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                _ => defaultValue
            };
        }
        return defaultValue;
    }

    /// <summary>
    /// Gets a JSON property by name using case-insensitive comparison.
    /// </summary>
    private static bool TryGetPropertyCaseInsensitive(JsonElement element, string propertyName, out JsonElement value)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            foreach (JsonProperty prop in element.EnumerateObject())
            {
                if (string.Equals(prop.Name, propertyName, StringComparison.OrdinalIgnoreCase))
                {
                    value = prop.Value;
                    return true;
                }
            }
        }

        value = default;
        return false;
    }

    /// <summary>
    /// Raises the DatabaseChanged event.
    /// </summary>
    private void OnDatabaseChanged(DatabaseChangedEventArgs e)
    {
        DatabaseChanged?.Invoke(this, e);
    }

    #endregion

    #region IDisposable

    /// <summary>
    /// Releases all resources used by the ApplicationDatabaseService.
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
            _operationLock.Dispose();
        }

        _disposed = true;
    }

    #endregion
}
