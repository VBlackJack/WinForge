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
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services.ReleaseAges;

/// <summary>
/// Reads the release date of a version from "winget show".
/// </summary>
public sealed partial class WingetReleaseDateSource : IReleaseDateSource
{
    // winget knows the package but not this version
    private const int NoManifestFound = -1978335209; // 0x8A150017

    private const string DateFormat = "yyyy-MM-dd";

    private readonly IDetectionProcessRunner _runner;
    private readonly Func<string, string?> _wingetId;

    public WingetReleaseDateSource()
        : this(new DetectionProcessRunner(), appId => PackageMatcher.Identities.GetValueOrDefault(appId)?.WingetId)
    {
    }

    internal WingetReleaseDateSource(IDetectionProcessRunner runner, Func<string, string?> wingetId)
    {
        _runner = runner;
        _wingetId = wingetId;
    }

    /// <inheritdoc/>
    public async Task<ReleaseDateAnswer> AskAsync(
        string appId,
        string version,
        TimeSpan timeout,
        CancellationToken cancellationToken)
    {
        string? id = _wingetId(appId);
        if (!PackageIdValidator.IsValidPackageId(id))
        {
            // Nothing to ask winget, now or later
            return new ReleaseDateAnswer(Answered: true, ReleaseDate: null);
        }

        ProcessStartInfo startInfo = new ProcessStartInfo
        {
            FileName = "winget",
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        foreach (string argument in new[]
        {
            "show", "--id", id!, "--exact", "--version", version,
            "--accept-source-agreements", "--disable-interactivity"
        })
        {
            startInfo.ArgumentList.Add(argument);
        }

        DetectionProcessResult result = await _runner
            .RunAsync(startInfo, (int)timeout.TotalMilliseconds, cancellationToken)
            .ConfigureAwait(false);
        if (result.TimedOut || result.StartError is not null)
        {
            return default;
        }

        return result.ExitCode switch
        {
            0 => new ReleaseDateAnswer(Answered: true, ParseReleaseDate(result.Output)),
            PackageManagerExitCodes.Winget.NoPackageFound or NoManifestFound =>
                new ReleaseDateAnswer(Answered: true, ReleaseDate: null),
            _ => default
        };
    }

    /// <summary>
    /// The labels are localized, so the date is known by its shape: an indented line whose
    /// whole value is a date. The installer block comes last, so the last one is taken.
    /// </summary>
    internal static DateOnly? ParseReleaseDate(string output)
    {
        DateOnly? found = null;
        foreach (Match match in DateLine().Matches(output ?? string.Empty))
        {
            if (DateOnly.TryParseExact(
                    match.Groups["date"].Value,
                    DateFormat,
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.None,
                    out DateOnly date))
            {
                found = date;
            }
        }

        return found;
    }

    [GeneratedRegex(@"^[ \t]+[^:\r\n]+:[ \t]*(?<date>\d{4}-\d{2}-\d{2})[ \t]*\r?$", RegexOptions.Multiline)]
    private static partial Regex DateLine();
}
