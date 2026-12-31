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

using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// Says which programs keep an application from being updated. The whole search has a short
/// time limit and never fails its caller.
/// </summary>
internal sealed class BlockingProgramSearch
{
    internal static readonly TimeSpan DefaultBudget = TimeSpan.FromSeconds(2);

    private readonly ILoggingService _logger;

    public BlockingProgramSearch(ILoggingService logger)
    {
        _logger = logger;
        ResolveFolder = new InstallFolderResolver(logger).Resolve;
    }

    internal TimeSpan Budget { get; init; } = DefaultBudget;

    /// <summary>Finds the install folder. Tests replace it.</summary>
    internal Func<string, JsonElement, string?> ResolveFolder { get; init; }

    /// <summary>Asks which programs use some files. Tests replace it.</summary>
    internal Func<IReadOnlyList<string>, IReadOnlyList<LockingProcess>> Query { get; init; } =
        RestartManager.FindProcessesUsing;

    /// <summary>Returns the sentence naming the programs, or null when none is known.</summary>
    public async Task<string?> DescribeAsync(string appName, JsonElement application, StringBuilder logBuilder)
    {
        ConcurrentDictionary<int, LockingProcess> found = new ConcurrentDictionary<int, LockingProcess>();
        Stopwatch elapsed = Stopwatch.StartNew();
        try
        {
            // Listing and asking are synchronous and may block: they are only waited for this long.
            Task search = Task.Run(() =>
            {
                string? folder = ResolveFolder(appName, application);
                if (folder != null)
                {
                    LockingProcessFinder.Find(
                        folder,
                        Query,
                        found,
                        () => elapsed.Elapsed >= Budget,
                        ex => _logger.LogWarning(
                            $"Some files of {appName} could not be checked for programs using them: {ex.Message}"));
                }
            });

            try
            {
                await search.WaitAsync(Budget);
            }
            catch (TimeoutException)
            {
                logBuilder.AppendLine("Search for the programs using the files stopped: time limit reached");
            }

            return LockingProcessNames.Describe(found.Values.ToList(), Environment.ProcessId);
        }
        catch (Exception ex)
        {
            // Naming programs is a help: it must not change what the update answered.
            logBuilder.AppendLine($"Programs using the files not identified: {ex.Message}");
            _logger.LogWarning($"Search for the programs using the files of {appName} failed: {ex.Message}");
            return null;
        }
    }
}
