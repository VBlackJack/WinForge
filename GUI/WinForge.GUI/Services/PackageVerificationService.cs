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

using System.Diagnostics;
using System.Globalization;
using System.Net.Http;
using System.Text;
using System.Text.RegularExpressions;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services.Implementations;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services;

/// <summary>
/// Regex pattern for validating package identifiers to prevent command injection.
/// Allows alphanumeric characters, dots, hyphens, underscores, plus signs (Notepad++) and forward
/// slashes (for scoped packages). None of them splits or quotes a command line argument.
/// </summary>
internal static partial class PackageIdValidator
{
    [GeneratedRegex(@"^[a-zA-Z0-9._+\-/]+$")]
    public static partial Regex SafePackageIdPattern();

    public static bool IsValidPackageId(string? packageId)
    {
        if (string.IsNullOrWhiteSpace(packageId)) return false;
        return SafePackageIdPattern().IsMatch(packageId);
    }
}

/// <summary>
/// Service implementation for verifying package manager package existence.
/// </summary>
public partial class PackageVerificationService : IPackageVerificationService
{
    private readonly ILoggingService _logger;

    private static readonly string AppVersion =
        typeof(PackageVerificationService).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";

    private static readonly string UserAgentValue = $"WinForge/{AppVersion}";

    // Product names, shown as they are in both languages.
    private const string WingetName = "WinGet";
    private const string ChocolateyName = "Chocolatey";
    private const string StoreName = "Microsoft Store";

    private const string WingetProgram = "winget";

    // Chocolatey's optional exit code for a search without result.
    private const int ChocolateyNoResultExitCode = 2;

    private const string StoreDetailUrlFormat = "https://apps.microsoft.com/detail/{0}";

    private static readonly HttpClient SharedHttpClient = new()
    {
        Timeout = TimeoutDefaults.HttpClient
    };

    /// <summary>
    /// Compiled regex for validating Microsoft Store ID format, the one of the model.
    /// </summary>
    [GeneratedRegex(ApplicationSourcesModel.StoreIdPattern)]
    private static partial Regex StoreIdPattern();

    /// <summary>
    /// Compiled regex for extracting version numbers from winget output.
    /// Matches patterns like 1.2, 1.2.3, 1.2.3.4.
    /// </summary>
    [GeneratedRegex(@"\b(\d+\.\d+(?:\.\d+)?(?:\.\d+)?)\b")]
    private static partial Regex VersionPattern();

    // The check of WinGet. Its result is null when winget did not answer within the limit.
    private Task<bool?>? _wingetCheck;
    private readonly object _wingetCheckLock = new();
    private readonly Func<bool>? _wingetAvailable;
    private readonly IChocolateyProgramService _chocolatey;

    private readonly TimeSpan _commandTimeout;

    /// <summary>
    /// Initializes a new instance of PackageVerificationService.
    /// </summary>
    public PackageVerificationService(ILoggerFactory? loggerFactory = null, IChocolateyProgramService? chocolatey = null)
        : this(loggerFactory, chocolatey, null, TimeoutDefaults.PackageOperation)
    {
    }

    /// <summary>
    /// Takes what tests replace: whether WinGet is there, and the time a tool is given.
    /// </summary>
    internal PackageVerificationService(
        ILoggerFactory? loggerFactory,
        IChocolateyProgramService? chocolatey,
        Func<bool>? wingetAvailable,
        TimeSpan commandTimeout)
    {
        _chocolatey = chocolatey ?? new ChocolateyProgramService(loggerFactory);
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<PackageVerificationService>();
        _wingetAvailable = wingetAvailable;
        _commandTimeout = commandTimeout;
    }

    /// <summary>
    /// The client of the Store and address checks. Tests replace it.
    /// </summary>
    internal HttpClient Http { get; init; } = SharedHttpClient;

    /// <summary>
    /// The program run as winget. Tests replace it.
    /// </summary>
    internal string Winget { get; init; } = WingetProgram;

    /// <inheritdoc/>
    public bool IsWingetAvailable => CheckWingetAsync().GetAwaiter().GetResult() == true;

    /// <inheritdoc/>
    public bool IsChocolateyAvailable => _chocolatey.Find() != default;

    /// <inheritdoc/>
    public async Task<PackageVerificationResult> VerifyWingetPackageAsync(
        string packageId,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(packageId))
        {
            return PackageVerificationResult.Error(packageId, PackageSource.Winget, "Package ID is required");
        }

        // Validate package ID to prevent command injection
        if (!PackageIdValidator.IsValidPackageId(packageId))
        {
            _logger.LogWarning("Rejected invalid Winget package id (failed safe-charset validation)");
            return PackageVerificationResult.Error(packageId, PackageSource.Winget, "Invalid package ID format");
        }

        bool? available = await CheckWingetAsync().WaitAsync(cancellationToken);
        if (available is null)
        {
            return SourceFailed(packageId, PackageSource.Winget, Loc.SourceEditor_UrlTestTimeout);
        }

        if (available == false)
        {
            return PackageVerificationResult.Unchecked(packageId, PackageSource.Winget, Loc.Verify_WingetUnavailable);
        }

        try
        {
            // One source, as the engine installs: another one that cannot be opened reads as "not found".
            (int ExitCode, string Output) result = await RunProcessAsync(
                Winget,
                $"search --id \"{packageId}\" --exact --source winget --accept-source-agreements",
                cancellationToken);

            return ReadWingetAnswer(packageId, result.ExitCode, result.Output);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            return SourceFailed(packageId, PackageSource.Winget, Loc.SourceEditor_UrlTestTimeout);
        }
        catch (Exception ex)
        {
            _logger.LogError("Winget verification failed.", ex);
            return SourceFailed(packageId, PackageSource.Winget, ex.Message);
        }
    }

    /// <inheritdoc/>
    public async Task<PackageVerificationResult> VerifyChocolateyPackageAsync(
        string packageName,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(packageName))
        {
            return PackageVerificationResult.Error(packageName, PackageSource.Chocolatey, "Package name is required");
        }

        // Validate package name to prevent command injection
        if (!PackageIdValidator.IsValidPackageId(packageName))
        {
            _logger.LogWarning("Rejected invalid Chocolatey package id (failed safe-charset validation)");
            return PackageVerificationResult.Error(packageName, PackageSource.Chocolatey, "Invalid package name format");
        }

        ChocolateyProgram chocolatey = await Task.Run(_chocolatey.Find, cancellationToken);
        if (chocolatey.Path is null)
        {
            PackageVerificationResult notAsked = PackageVerificationResult.Unchecked(
                packageName, PackageSource.Chocolatey, chocolatey.Refusal ?? Loc.Verify_ChocoUnavailable);
            return notAsked with { ToolAbsent = chocolatey.Refusal is null };
        }

        try
        {
            (int ExitCode, string Output) result = await RunProcessAsync(
                chocolatey.Path,
                $"search \"{packageName}\" --exact --limit-output",
                cancellationToken);

            return ReadChocolateyAnswer(packageName, result.ExitCode, result.Output);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            return SourceFailed(packageName, PackageSource.Chocolatey, Loc.SourceEditor_UrlTestTimeout);
        }
        catch (Exception ex)
        {
            _logger.LogError("Chocolatey verification failed.", ex);
            return SourceFailed(packageName, PackageSource.Chocolatey, ex.Message);
        }
    }

    /// <summary>
    /// Reads what "winget search" gave back. Only two exit codes say something about the package.
    /// </summary>
    internal static PackageVerificationResult ReadWingetAnswer(string packageId, int exitCode, string output)
    {
        return exitCode switch
        {
            // A long id is cut in the table: the version is then unknown.
            0 => PackageVerificationResult.Found(
                packageId, PackageSource.Winget, ExtractVersionFromWingetOutput(output, packageId)),
            PackageManagerExitCodes.Winget.NoPackageFound =>
                PackageVerificationResult.NotFound(packageId, PackageSource.Winget),
            _ => SourceFailed(packageId, PackageSource.Winget, DescribeExitCode(exitCode))
        };
    }

    /// <summary>
    /// Reads what "choco search --limit-output" gave back. It ends with 0 even for a source it
    /// cannot reach, so only silence says that there is no such package.
    /// </summary>
    internal static PackageVerificationResult ReadChocolateyAnswer(string packageName, int exitCode, string output)
    {
        // The format is packageName|version.
        string[] lines = output.Split(new[] { '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries);
        string? match = lines.FirstOrDefault(line =>
            line.StartsWith(packageName + "|", StringComparison.OrdinalIgnoreCase));
        if (match != null)
        {
            return PackageVerificationResult.Found(
                packageName, PackageSource.Chocolatey, match.Split('|')[1].Trim());
        }

        string? printed = lines.Select(line => line.Trim()).FirstOrDefault(line => line.Length > 0);
        return printed is null && exitCode is 0 or ChocolateyNoResultExitCode
            ? PackageVerificationResult.NotFound(packageName, PackageSource.Chocolatey)
            : SourceFailed(packageName, PackageSource.Chocolatey, printed ?? DescribeExitCode(exitCode));
    }

    private static string DescribeExitCode(int exitCode)
        => string.Format(CultureInfo.CurrentCulture, Loc.Verify_ExitCode, exitCode);

    private static PackageVerificationResult SourceFailed(string packageId, PackageSource source, string reason)
        => PackageVerificationResult.Unchecked(packageId, source, string.Format(
            CultureInfo.CurrentCulture,
            Loc.Verify_SourceFailed,
            source switch
            {
                PackageSource.Winget => WingetName,
                PackageSource.Chocolatey => ChocolateyName,
                PackageSource.Store => StoreName,
                _ => Loc.AppEditor_DirectUrl
            },
            reason));

    /// <inheritdoc/>
    public async Task<PackageVerificationResult> VerifyStoreProductAsync(
        string storeId,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(storeId))
        {
            return PackageVerificationResult.Error(storeId, PackageSource.Store, "Store ID is required");
        }

        // Validate Store ID format
        if (!StoreIdPattern().IsMatch(storeId))
        {
            return PackageVerificationResult.Error(storeId, PackageSource.Store, "Invalid Store ID format");
        }

        try
        {
            // Try to access the Microsoft Store product page
            string url = string.Format(StoreDetailUrlFormat, storeId);

            using HttpRequestMessage request = new HttpRequestMessage(HttpMethod.Head, url);
            request.Headers.Add("User-Agent", UserAgentValue);

            using HttpResponseMessage response = await Http.SendAsync(request, cancellationToken);

            if (response.IsSuccessStatusCode)
            {
                return PackageVerificationResult.Found(storeId, PackageSource.Store);
            }

            if (response.StatusCode == System.Net.HttpStatusCode.NotFound)
            {
                return PackageVerificationResult.NotFound(storeId, PackageSource.Store);
            }

            return PackageVerificationResult.Error(storeId, PackageSource.Store, $"HTTP {(int)response.StatusCode}");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            return SourceFailed(storeId, PackageSource.Store, Loc.SourceEditor_UrlTestTimeout);
        }
        catch (HttpRequestException ex) when (ex.StatusCode is null)
        {
            // No HTTP answer: nothing was learned about the source.
            _logger.LogError("Store verification HTTP error.", ex);
            return SourceFailed(storeId, PackageSource.Store, ex.Message);
        }
        catch (HttpRequestException ex)
        {
            _logger.LogError("Store verification HTTP error.", ex);
            return PackageVerificationResult.Error(storeId, PackageSource.Store, ex.Message);
        }
        catch (Exception ex)
        {
            _logger.LogError("Store verification failed.", ex);
            return PackageVerificationResult.Error(storeId, PackageSource.Store, ex.Message);
        }
    }

    /// <inheritdoc/>
    public async Task<PackageVerificationResult> VerifyDirectUrlAsync(
        string url,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(url))
        {
            return PackageVerificationResult.Error(url, PackageSource.DirectUrl, "URL is required");
        }

        if (!Uri.TryCreate(url, UriKind.Absolute, out Uri? uri) ||
            (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
        {
            return PackageVerificationResult.Error(url, PackageSource.DirectUrl, "Invalid URL format");
        }

        try
        {
            using HttpRequestMessage request = new HttpRequestMessage(HttpMethod.Head, url);
            request.Headers.Add("User-Agent", UserAgentValue);

            using HttpResponseMessage response = await Http.SendAsync(request, cancellationToken);

            if (response.IsSuccessStatusCode)
            {
                return PackageVerificationResult.Found(url, PackageSource.DirectUrl);
            }

            if (response.StatusCode == System.Net.HttpStatusCode.NotFound)
            {
                return PackageVerificationResult.NotFound(url, PackageSource.DirectUrl);
            }

            // Some servers don't support HEAD, try GET with small range
            if (response.StatusCode == System.Net.HttpStatusCode.MethodNotAllowed)
            {
                using HttpRequestMessage getRequest = new HttpRequestMessage(HttpMethod.Get, url);
                getRequest.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(0, 0);
                getRequest.Headers.Add("User-Agent", UserAgentValue);

                using HttpResponseMessage getResponse = await Http.SendAsync(getRequest, HttpCompletionOption.ResponseHeadersRead, cancellationToken);

                if (getResponse.IsSuccessStatusCode || getResponse.StatusCode == System.Net.HttpStatusCode.PartialContent)
                {
                    return PackageVerificationResult.Found(url, PackageSource.DirectUrl);
                }
            }

            return PackageVerificationResult.Error(url, PackageSource.DirectUrl, $"HTTP {(int)response.StatusCode}");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            return SourceFailed(url, PackageSource.DirectUrl, Loc.SourceEditor_UrlTestTimeout);
        }
        catch (HttpRequestException ex) when (ex.StatusCode is null)
        {
            // No HTTP answer: nothing was learned about the source.
            _logger.LogError($"Direct URL verification HTTP error: {ex.GetType().Name}");
            return SourceFailed(url, PackageSource.DirectUrl, ex.Message);
        }
        catch (HttpRequestException ex)
        {
            _logger.LogError($"Direct URL verification HTTP error: {ex.GetType().Name}");
            return PackageVerificationResult.Error(url, PackageSource.DirectUrl, ex.Message);
        }
        catch (Exception ex)
        {
            _logger.LogError($"Direct URL verification failed: {ex.GetType().Name}");
            return PackageVerificationResult.Error(url, PackageSource.DirectUrl, ex.Message);
        }
    }

    /// <inheritdoc/>
    public async Task<ApplicationSourcesVerificationResult> VerifyAllSourcesAsync(
        ApplicationSourcesForVerification sources,
        CancellationToken cancellationToken = default)
    {
        // Start all verification tasks in parallel
        Task<PackageVerificationResult?> wingetTask = !string.IsNullOrWhiteSpace(sources.Winget)
            ? ToNullableTask(VerifyWingetPackageAsync(sources.Winget, cancellationToken))
            : Task.FromResult<PackageVerificationResult?>(null);

        Task<PackageVerificationResult?> chocoTask = !string.IsNullOrWhiteSpace(sources.Chocolatey)
            ? ToNullableTask(VerifyChocolateyPackageAsync(sources.Chocolatey, cancellationToken))
            : Task.FromResult<PackageVerificationResult?>(null);

        Task<PackageVerificationResult?> storeTask = !string.IsNullOrWhiteSpace(sources.Store)
            ? ToNullableTask(VerifyStoreProductAsync(sources.Store, cancellationToken))
            : Task.FromResult<PackageVerificationResult?>(null);

        Task<PackageVerificationResult?> directTask = !string.IsNullOrWhiteSpace(sources.DirectUrl)
            ? ToNullableTask(VerifyDirectUrlAsync(sources.DirectUrl, cancellationToken))
            : Task.FromResult<PackageVerificationResult?>(null);

        // Wait for all tasks using proper async/await pattern
        await Task.WhenAll(wingetTask, chocoTask, storeTask, directTask);

        // Access results after awaiting - this is safe and doesn't block
        return new ApplicationSourcesVerificationResult(
            await wingetTask,
            await chocoTask,
            await storeTask,
            await directTask
        );
    }

    private static async Task<PackageVerificationResult?> ToNullableTask(Task<PackageVerificationResult> task)
    {
        return await task.ConfigureAwait(false);
    }

    // An answer is kept, a timeout is not: the next check asks again.
    private Task<bool?> CheckWingetAsync()
    {
        lock (_wingetCheckLock)
        {
            if (_wingetCheck is null || (_wingetCheck.IsCompletedSuccessfully && _wingetCheck.Result is null))
            {
                // Never on the thread of the caller: starting winget can take long.
                _wingetCheck = Task.Run(() => _wingetAvailable is null
                    ? AnswersVersionAsync(Winget)
                    : Task.FromResult<bool?>(_wingetAvailable()));
            }

            return _wingetCheck;
        }
    }

    /// <summary>
    /// Whether the program answers "--version", within the limit and with the stop of a search.
    /// Null when it did not answer in time.
    /// </summary>
    internal async Task<bool?> AnswersVersionAsync(string program)
    {
        try
        {
            (int ExitCode, string Output) result = await RunProcessAsync(program, "--version", CancellationToken.None);
            return result.ExitCode == 0;
        }
        catch (OperationCanceledException ex)
        {
            _logger.LogWarning($"{program} did not answer: {ex.Message}");
            return null;
        }
        // Kept generic: start, stream reads and exit have no closed list of exceptions,
        // and every one of them means "not available".
        catch (Exception ex)
        {
            _logger.LogWarning($"{program} did not answer: {ex.Message}");
            return false;
        }
    }

    private async Task<(int ExitCode, string Output)> RunProcessAsync(
        string fileName,
        string arguments,
        CancellationToken cancellationToken)
    {
        using Process process = new Process
        {
            StartInfo = new ProcessStartInfo
            {
                FileName = fileName,
                Arguments = arguments,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
                UseShellExecute = false,
                CreateNoWindow = true
            }
        };

        process.Start();

        // Read both streams concurrently to prevent deadlocks
        Task<string> outputTask = process.StandardOutput.ReadToEndAsync();
        Task<string> errorTask = process.StandardError.ReadToEndAsync();

        using CancellationTokenSource cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        cts.CancelAfter(_commandTimeout);

        try
        {
            // The reads cannot be cancelled: stop waiting for them when the time is up.
            await Task.WhenAll(outputTask, errorTask, process.WaitForExitAsync(cts.Token)).WaitAsync(cts.Token);
            return (process.ExitCode, await outputTask);
        }
        catch (OperationCanceledException)
        {
            try
            {
                process.Kill(entireProcessTree: true);
            }
            catch (Exception ex)
            {
                _logger.LogWarning($"Failed to kill process {fileName}: {ex.Message}");
            }
            throw;
        }
    }

    private static string? ExtractVersionFromWingetOutput(string output, string packageId)
    {
        // Winget output has a table format with Version column
        // Try to extract version using regex
        string[] lines = output.Split(new[] { '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries);

        foreach (string line in lines)
        {
            if (line.Contains(packageId, StringComparison.OrdinalIgnoreCase))
            {
                // Try to find version pattern (e.g., 1.2.3, 1.2.3.4, v1.2.3)
                Match versionMatch = VersionPattern().Match(line);
                if (versionMatch.Success)
                {
                    return versionMatch.Groups[1].Value;
                }
            }
        }

        return null;
    }
}
