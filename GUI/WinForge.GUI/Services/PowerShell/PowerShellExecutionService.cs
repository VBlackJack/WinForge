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

using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using WinForge.GUI.Services;

namespace WinForge.GUI.Services.PowerShell;

/// <summary>
/// Service for executing PowerShell scripts and commands.
/// </summary>
public class PowerShellExecutionService : IPowerShellExecutionService
{
    private readonly IRepositoryPathService _pathService;
    private readonly ILoggingService _logger;
    private readonly object _announcementLock = new object();
    private string? _announcement;

    /// <summary>
    /// Maximum allowed output size in bytes (100 MB) to prevent DoS via memory exhaustion.
    /// </summary>
    private const int MaxOutputSizeBytes = 100 * 1024 * 1024;

    /// <summary>
    /// Fallbacks used when Config/timeouts-settings.json cannot be read.
    /// </summary>
    private const int FallbackQueryTimeoutMs = 300000;      // 5 minutes
    private const int FallbackInstallationTimeoutMs = 2850000; // 47.5 minutes

    /// <summary>
    /// Headroom added on top of the slowest configured install timeout.
    /// </summary>
    /// <remarks>
    /// The GUI must outlive the PowerShell installer it launched, otherwise it kills a
    /// still-running install and reports a timeout the engine never saw. The margin
    /// covers process startup, module import and result marshalling.
    /// </remarks>
    private const int InstallationTimeoutHeadroomMs = 150000; // 2.5 minutes

    private readonly Lazy<TimeoutSettings> _timeouts;

    /// <inheritdoc/>
    public int DefaultQueryTimeoutMs => _timeouts.Value.QueryTimeoutMs;

    /// <inheritdoc/>
    public int InstallationTimeoutMs => _timeouts.Value.InstallationTimeoutMs;

    /// <summary>
    /// Initializes a new instance of the PowerShellExecutionService.
    /// </summary>
    /// <param name="pathService">The repository path service.</param>
    public PowerShellExecutionService(IRepositoryPathService pathService, ILoggerFactory? loggerFactory = null)
    {
        _pathService = pathService ?? throw new ArgumentNullException(nameof(pathService));
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<PowerShellExecutionService>();
        _timeouts = new Lazy<TimeoutSettings>(LoadTimeoutSettings);
    }

    /// <summary>
    /// Timeouts the GUI applies when it drives a PowerShell installation.
    /// </summary>
    private readonly record struct TimeoutSettings(int QueryTimeoutMs, int InstallationTimeoutMs);

    /// <summary>
    /// Derives the GUI-side timeouts from Config/timeouts-settings.json.
    /// </summary>
    /// <remarks>
    /// These values used to be hardcoded here while the authoritative numbers lived in
    /// the JSON, with a comment tying the installation timeout to the Office Click-to-Run
    /// value. Raising the Office timeout in configuration therefore silently left the GUI
    /// killing installs early. Reading the same file keeps one source of truth; the
    /// constants remain only as fallbacks when the file is missing or malformed.
    /// </remarks>
    private TimeoutSettings LoadTimeoutSettings()
    {
        try
        {
            string configPath = _pathService.GetPath("Config", "timeouts-settings.json");
            if (!File.Exists(configPath))
            {
                return new TimeoutSettings(FallbackQueryTimeoutMs, FallbackInstallationTimeoutMs);
            }

            using JsonDocument document = JsonDocument.Parse(File.ReadAllText(configPath));
            JsonElement root = document.RootElement;

            int queryTimeoutMs = ReadSeconds(root, "download", "timeoutSeconds") is int downloadSeconds
                ? downloadSeconds * 1000
                : FallbackQueryTimeoutMs;

            // The slowest configured install governs how long the GUI must wait.
            int slowestInstallSeconds = Math.Max(
                ReadSeconds(root, "installation", "officeTimeoutSeconds") ?? 0,
                ReadSeconds(root, "installation", "defaultTimeoutSeconds") ?? 0);

            int installationTimeoutMs = slowestInstallSeconds > 0
                ? (slowestInstallSeconds * 1000) + InstallationTimeoutHeadroomMs
                : FallbackInstallationTimeoutMs;

            return new TimeoutSettings(queryTimeoutMs, installationTimeoutMs);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(
                $"[PowerShellExecutionService] Falling back to built-in timeouts: {ex.Message}");
            return new TimeoutSettings(FallbackQueryTimeoutMs, FallbackInstallationTimeoutMs);
        }
    }

    private static int? ReadSeconds(JsonElement root, string sectionName, string propertyName)
    {
        if (root.TryGetProperty(sectionName, out JsonElement section) &&
            section.TryGetProperty(propertyName, out JsonElement value) &&
            value.TryGetInt32(out int seconds) &&
            seconds > 0)
        {
            return seconds;
        }

        return null;
    }

    /// <summary>Where PowerShell 7 is looked for.</summary>
    internal string ProgramFilesDirectory { get; init; } =
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);

    /// <summary>Where the alias of a PowerShell installed as a package is.</summary>
    internal string LocalApplicationDataDirectory { get; init; } =
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

    /// <inheritdoc/>
    public string GetPowerShellPath()
    {
        // Asked at each start: PowerShell 7 may be installed or removed while the application runs
        string path = PowerShellHost.Resolve(
            ProgramFilesDirectory,
            Environment.GetFolderPath(Environment.SpecialFolder.System));
        Announce(path);
        return path;
    }

    // Says which PowerShell runs and why, once per answer.
    private void Announce(string path)
    {
        string message = $"[PowerShellExecutionService] PowerShell in use: {path}";
        if (string.Equals(path, PowerShellHost.FindPowerShell7(ProgramFilesDirectory), StringComparison.Ordinal))
        {
            message += $" ({PowerShellHost.ReadPowerShell7Version(path)}).";
        }
        else
        {
            message += $", since PowerShell 7 was not found at {PowerShellHost.GetPowerShell7Path(ProgramFilesDirectory)}.";

            // Only that the alias is there: it is never started, read or resolved
            if (File.Exists(Path.Combine(LocalApplicationDataDirectory, "Microsoft", "WindowsApps", "pwsh.exe")))
            {
                message += " A PowerShell 7 installed as a package is present and is not started.";
            }
        }

        lock (_announcementLock)
        {
            if (string.Equals(message, _announcement, StringComparison.Ordinal))
            {
                return;
            }

            _announcement = message;
            _logger.LogInfo(message);
        }
    }

    /// <inheritdoc/>
    public async Task<string> ExecutePowerShellScriptAsync(string script, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();

        string psPath = GetPowerShellPath();
        string repoRoot = _pathService.GetSafeRepositoryRoot();

        // Escape script for command line
        string encodedScript = PowerShellHost.Encode(script);

        ProcessStartInfo startInfo = new ProcessStartInfo
        {
            FileName = psPath,
            Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy {PowerShellExecutionPolicy.ProcessScopePolicy} -EncodedCommand {encodedScript}",
            WorkingDirectory = repoRoot,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            CreateNoWindow = true
        };

        Process process = new Process { StartInfo = startInfo };
        try
        {
            process.Start();

            // Wait for both streams AND the process to complete with timeout
            using CancellationTokenSource timeoutCts = new CancellationTokenSource(DefaultQueryTimeoutMs);
            using CancellationTokenSource linkedCts = CancellationTokenSource.CreateLinkedTokenSource(timeoutCts.Token, cancellationToken);
            Task<string> outputTask = ReadStreamWithLimitAsync(process.StandardOutput, MaxOutputSizeBytes, linkedCts.Token);
            Task<string> errorTask = ReadStreamWithLimitAsync(process.StandardError, MaxOutputSizeBytes, linkedCts.Token);
            try
            {
                await Task.WhenAll(outputTask, errorTask, process.WaitForExitAsync(linkedCts.Token));
            }
            catch (OperationCanceledException)
            {
                try { process.Kill(entireProcessTree: true); } catch (Exception ex) { _logger.LogWarning($"Process kill failed (best effort): {ex.Message}"); }

                if (cancellationToken.IsCancellationRequested)
                {
                    throw;
                }

                throw new TimeoutException($"PowerShell script execution timed out after {DefaultQueryTimeoutMs / 1000} seconds");
            }

            string output = await outputTask;
            string error = await errorTask;

            if (PowerShellExecutionPolicy.IsBlocked(output) || PowerShellExecutionPolicy.IsBlocked(error))
            {
                string blockedMessage = ReportExecutionPolicyBlock();
                if (process.ExitCode != 0)
                {
                    throw new InvalidOperationException(blockedMessage);
                }
            }

            if (process.ExitCode != 0 && !string.IsNullOrEmpty(error))
            {
                throw new InvalidOperationException($"PowerShell error: {error}");
            }

            return output;
        }
        finally
        {
            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning($"Process cleanup failed: {ex.Message}");
            }
            process.Dispose();
        }
    }

    /// <inheritdoc/>
    public async Task<(bool Success, string ErrorMessage)> ExecutePowerShellWithStreamingAsync(
        string script,
        Action<string>? outputCallback,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();

        string psPath = GetPowerShellPath();
        string repoRoot = _pathService.GetSafeRepositoryRoot();

        string encodedScript = PowerShellHost.Encode(script);

        ProcessStartInfo startInfo = new ProcessStartInfo
        {
            FileName = psPath,
            Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy {PowerShellExecutionPolicy.ProcessScopePolicy} -EncodedCommand {encodedScript}",
            WorkingDirectory = repoRoot,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            CreateNoWindow = true
        };

        Process process = new Process { StartInfo = startInfo };
        bool success = false;
        bool blockedByPolicy = false;
        string errorMessage = string.Empty;

        try
        {
            // Handle stdout line by line
            process.OutputDataReceived += (sender, e) =>
            {
                if (e.Data != null)
                {
                    string line = e.Data.Trim();

                    if (line == "___SUCCESS___")
                    {
                        success = true;
                    }
                    else if (line.StartsWith("___ERROR___:"))
                    {
                        errorMessage = line.Substring("___ERROR___:".Length).Trim();
                    }
                    else if (!string.IsNullOrWhiteSpace(line))
                    {
                        // Filter out CLIXML serialized data and extract readable messages
                        string cleanLine = ExtractReadableMessage(line);
                        if (!string.IsNullOrWhiteSpace(cleanLine))
                        {
                            outputCallback?.Invoke(cleanLine);
                        }
                    }
                }
            };

            // Handle stderr - filter out CLIXML serialization noise
            process.ErrorDataReceived += (sender, e) =>
            {
                if (!string.IsNullOrWhiteSpace(e.Data))
                {
                    string data = e.Data.Trim();
                    blockedByPolicy |= PowerShellExecutionPolicy.IsBlocked(data);

                    // Skip CLIXML header and serialized data
                    if (data.StartsWith("#< CLIXML") ||
                        data.StartsWith("<Objs") ||
                        data.StartsWith("</Objs") ||
                        data.StartsWith("<Obj ") ||
                        data.StartsWith("</Obj>") ||
                        data.StartsWith("<TNRef") ||
                        data.StartsWith("<TN ") ||
                        data.StartsWith("</TN>") ||
                        data.StartsWith("<T>") ||
                        data.StartsWith("<MS>") ||
                        data.StartsWith("</MS>") ||
                        data.StartsWith("<Props>") ||
                        data.StartsWith("</Props>") ||
                        data.StartsWith("<I64 ") ||
                        data.StartsWith("<PR ") ||
                        data.StartsWith("<LST>") ||
                        data.StartsWith("</LST>") ||
                        data.StartsWith("<S ") ||
                        data.StartsWith("<B ") ||
                        data.StartsWith("<U32 ") ||
                        data.StartsWith("<DT ") ||
                        data.StartsWith("<AV>") ||
                        data.StartsWith("<AI>") ||
                        data.StartsWith("<Nil") ||
                        data.Contains("S=\"progress\"") ||
                        data.Contains("S=\"information\"") ||
                        data.Contains("S=\"warning\""))
                    {
                        // Skip CLIXML noise, but try to extract readable content if present
                        string cleanLine = ExtractReadableMessage(data);
                        if (!string.IsNullOrWhiteSpace(cleanLine))
                        {
                            outputCallback?.Invoke(cleanLine);
                        }
                        return;
                    }

                    // Only prefix with [ERROR] for actual error content
                    outputCallback?.Invoke($"[ERROR] {data}");
                }
            };

            process.Start();
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();

            // Wait with installation timeout, linked with external cancellation
            using CancellationTokenSource prereqTimeoutCts = new CancellationTokenSource(InstallationTimeoutMs);
            using CancellationTokenSource linkedCts = CancellationTokenSource.CreateLinkedTokenSource(prereqTimeoutCts.Token, cancellationToken);
            try
            {
                await process.WaitForExitAsync(linkedCts.Token);
            }
            catch (OperationCanceledException)
            {
                try { process.Kill(entireProcessTree: true); } catch (Exception ex) { _logger.LogWarning($"Process kill failed (best effort): {ex.Message}"); }

                if (cancellationToken.IsCancellationRequested)
                {
                    throw;
                }

                return (false, $"Operation timed out after {InstallationTimeoutMs / 60000} minutes");
            }

            // If process exited with 0 and we saw success marker, it's successful
            if (process.ExitCode == 0 && success)
            {
                return (true, string.Empty);
            }

            if (blockedByPolicy || PowerShellExecutionPolicy.IsBlocked(errorMessage))
            {
                return (false, ReportExecutionPolicyBlock());
            }

            // If we have an error message, return it
            if (!string.IsNullOrEmpty(errorMessage))
            {
                return (false, errorMessage);
            }

            // Fallback: check exit code
            if (process.ExitCode == 0)
            {
                return (true, string.Empty);
            }

            return (false, $"Process exited with code {process.ExitCode}");
        }
        finally
        {
            try
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning($"Process cleanup failed: {ex.Message}");
            }
            process.Dispose();
        }
    }

    /// <summary>
    /// Logs an execution policy refusal and returns the message to show to the user.
    /// </summary>
    private string ReportExecutionPolicyBlock()
    {
        _logger.LogWarning(
            "[PowerShellExecutionService] PowerShell execution policy refused to run the product scripts.");
        return Resources.Resources.PowerShell_ExecutionPolicyBlocked;
    }

    /// <summary>
    /// Extracts readable messages from PowerShell output, filtering out CLIXML serialization.
    /// </summary>
    private static string ExtractReadableMessage(string line)
    {
        // If the line contains CLIXML, extract all ToString messages
        if (line.Contains("<Objs") || line.Contains("<ToString>"))
        {
            List<string> messages = new List<string>();

            // Extract all ToString content (these contain the actual messages)
            Regex toStringPattern = new Regex(
                @"<ToString>([^<]*)</ToString>",
                RegexOptions.Compiled);

            MatchCollection matches = toStringPattern.Matches(line);
            foreach (Match match in matches)
            {
                string message = match.Groups[1].Value;
                if (!string.IsNullOrWhiteSpace(message))
                {
                    // Decode XML entities and newline markers
                    message = message.Replace("_x000D__x000A_", "\n")
                                     .Replace("_x000A_", "\n")
                                     .Replace("&lt;", "<")
                                     .Replace("&gt;", ">")
                                     .Replace("&amp;", "&")
                                     .Trim();

                    // Skip duplicate or empty messages
                    if (!string.IsNullOrWhiteSpace(message) && !messages.Contains(message))
                    {
                        messages.Add(message);
                    }
                }
            }

            return string.Join("\n", messages);
        }

        // Skip XML-looking lines
        if (line.StartsWith("<") && line.Contains(">"))
        {
            return string.Empty;
        }

        // Pass through normal text lines
        return line;
    }

    /// <summary>
    /// Reads from a stream with a maximum size limit to prevent DoS via memory exhaustion.
    /// </summary>
    /// <param name="reader">The stream reader to read from.</param>
    /// <param name="maxBytes">Maximum bytes to read before truncating.</param>
    /// <param name="cancellationToken">Cancels reads when the process deadline expires.</param>
    /// <returns>The content read from the stream, potentially truncated.</returns>
    private static async Task<string> ReadStreamWithLimitAsync(StreamReader reader, int maxBytes, CancellationToken cancellationToken)
    {
        char[] buffer = new char[8192];
        StringBuilder result = new System.Text.StringBuilder();
        int totalBytesRead = 0;
        bool truncated = false;

        while (true)
        {
            int charsRead = await reader.ReadAsync(buffer.AsMemory(), cancellationToken).ConfigureAwait(false);
            if (charsRead == 0) break;

            // Estimate byte count (UTF-16 chars can be 2-4 bytes in UTF-8)
            int estimatedBytes = charsRead * 2;

            if (totalBytesRead + estimatedBytes > maxBytes)
            {
                // Calculate how many chars we can still accept
                int remainingBytes = maxBytes - totalBytesRead;
                int charsToTake = Math.Max(0, remainingBytes / 2);

                if (charsToTake > 0)
                {
                    result.Append(buffer, 0, Math.Min(charsRead, charsToTake));
                }

                truncated = true;
                break;
            }

            result.Append(buffer, 0, charsRead);
            totalBytesRead += estimatedBytes;
        }

        if (truncated)
        {
            result.AppendLine();
            result.AppendLine($"[OUTPUT TRUNCATED: Exceeded {maxBytes / (1024 * 1024)} MB limit]");
        }

        return result.ToString();
    }
}
