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

// Adapted from UniGetUI (https://github.com/Devolutions/UniGetUI), MIT License,
// Copyright (c) 2025 Martí Climent. See THIRD-PARTY-NOTICES.txt.

using System.Collections.Concurrent;
using System.ComponentModel;
using System.IO;

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// Lists the program files of a folder and asks which programs use them.
/// </summary>
internal static class LockingProcessFinder
{
    internal const int MaxScannedFiles = 4096;
    private const int MaxScanDepth = 12;
    private const int MaxParallelSessions = 8;
    private const int FilesPerSession = 64;

    private static readonly HashSet<string> ScannedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe",
        ".dll",
        ".pyd",
        ".node",
    };

    /// <summary>
    /// Adds the programs found to <paramref name="found"/> as they come, so that a caller
    /// who stops waiting keeps what is already known.
    /// </summary>
    /// <param name="folder">An accepted install folder.</param>
    /// <param name="query">Asks which programs use a group of files.</param>
    /// <param name="found">Receives the programs, by process identifier.</param>
    /// <param name="expired">Whether the time given to the search is over.</param>
    /// <param name="failed">Told about a query that failed; the other groups are still asked.</param>
    public static void Find(
        string folder,
        Func<IReadOnlyList<string>, IReadOnlyList<LockingProcess>> query,
        ConcurrentDictionary<int, LockingProcess> found,
        Func<bool> expired,
        Action<Exception> failed)
    {
        // Executables first: they are the most likely to be running if time runs out.
        IEnumerable<string[]> groups = CollectFiles(folder, expired)
            .OrderBy(file => Path.GetExtension(file).Equals(".exe", StringComparison.OrdinalIgnoreCase) ? 0 : 1)
            .Chunk(FilesPerSession);

        Parallel.ForEach(
            Partitioner.Create(groups, EnumerablePartitionerOptions.NoBuffering),
            new ParallelOptions { MaxDegreeOfParallelism = MaxParallelSessions },
            (group, state) =>
            {
                if (expired())
                {
                    state.Stop();
                    return;
                }

                try
                {
                    foreach (LockingProcess process in query(group))
                    {
                        found.TryAdd(process.ProcessId, process);
                    }
                }
                catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
                {
                    // One group that cannot be asked must not lose the names already found
                    failed(ex);
                }
            });
    }

    internal static List<string> CollectFiles(string folder, Func<bool> expired)
    {
        EnumerationOptions options = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = true,
            // A reparse point is neither listed nor entered.
            AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Offline,
            MaxRecursionDepth = MaxScanDepth,
        };

        List<string> files = new List<string>();
        foreach (string file in Directory.EnumerateFiles(folder, "*", options))
        {
            if (expired() || files.Count >= MaxScannedFiles)
            {
                break;
            }

            if (ScannedExtensions.Contains(Path.GetExtension(file)))
            {
                files.Add(file);
            }
        }

        return files;
    }
}
