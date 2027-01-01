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

namespace WinForge.GUI.Services.ReleaseAges;

/// <summary>
/// Learns the age of the offered versions during a scan: a few calls at once, each with a
/// time limit, and one for them all.
/// </summary>
public sealed class ReleaseAgeCheck
{
    private readonly IReleaseDateSource _source;
    private readonly ILoggingService _logger;

    public ReleaseAgeCheck(ReleaseAgeStore ages, IReleaseDateSource source, ILoggerFactory? loggerFactory = null)
    {
        Ages = ages ?? throw new ArgumentNullException(nameof(ages));
        _source = source ?? throw new ArgumentNullException(nameof(source));
        _logger = (loggerFactory ?? new LoggerFactory()).CreateLogger<ReleaseAgeCheck>();
    }

    /// <summary>What is known so far.</summary>
    public ReleaseAgeStore Ages { get; }

    internal int ParallelCalls { get; init; } = 4;

    internal TimeSpan CallTimeout { get; init; } = TimeSpan.FromSeconds(15);

    internal TimeSpan TotalTimeout { get; init; } = TimeSpan.FromSeconds(60);

    /// <summary>
    /// Records the offered versions and asks for the release dates still unknown. A version
    /// left without an answer is asked for at the next scan.
    /// </summary>
    /// <exception cref="OperationCanceledException">The scan was cancelled.</exception>
    public async Task RunAsync(
        IReadOnlyCollection<(string AppId, string Version)> offered,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(offered);
        List<(string AppId, string Version)> unknown =
            offered.Where(update => Ages.NoteOffered(update.AppId, update.Version)).ToList();

        using CancellationTokenSource limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        limit.CancelAfter(TotalTimeout);
        using SemaphoreSlim slots = new SemaphoreSlim(ParallelCalls);
        try
        {
            await Task.WhenAll(unknown.Select(update => AskAsync(update.AppId, update.Version, slots, limit.Token)))
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            _logger.LogWarning("The release dates took too long: the others are asked for at the next scan");
        }
        finally
        {
            Ages.Save();
        }

        cancellationToken.ThrowIfCancellationRequested();
    }

    private async Task AskAsync(string appId, string version, SemaphoreSlim slots, CancellationToken cancellationToken)
    {
        await slots.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ReleaseDateAnswer answer = await _source
                .AskAsync(appId, version, CallTimeout, cancellationToken)
                .ConfigureAwait(false);
            if (answer.Answered)
            {
                Ages.SetReleaseDate(appId, version, answer.ReleaseDate);
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            // A date is a help: without it the scan goes on
            _logger.LogWarning($"The release date of {appId} could not be read: {ex.Message}");
        }
        finally
        {
            slots.Release();
        }
    }
}
