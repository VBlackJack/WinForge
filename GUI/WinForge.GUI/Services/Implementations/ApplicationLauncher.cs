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
using System.Text.Json;
using Microsoft.Win32;
using WinForge.GUI.Helpers;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// Launches installed applications through known Windows shell locations.
/// </summary>
/// <remarks>
/// WinForge runs elevated. Every start goes through the shell of the user's desktop
/// (explorer.exe hands the path to the running shell), so that the launched application
/// does not inherit administrator rights. Without a desktop shell nothing is started, and a
/// shell that is not the desktop user's own is refused: it would keep the rights.
/// </remarks>
public class ApplicationLauncher : IApplicationLauncher
{
    private const string ShellExecutableName = "explorer.exe";
    private const string AppPathsKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\";

    /// <summary>
    /// Name fragments of programs that must never be taken for the application itself.
    /// </summary>
    private static readonly string[] ExcludedNameMarkers =
    [
        "unins",
        "desinstall",
        "d\u00e9sinstall",
        "update",
        "upgrade",
        "maintenancetool"
    ];

    private readonly IApplicationCacheService _cacheService;
    private readonly IProcessLauncher _processLauncher;
    private readonly Func<bool> _hasDesktopShell;
    private readonly Func<bool> _isShellOfDesktopUser;
    private readonly IReadOnlyList<string> _startMenuRoots;

    /// <summary>
    /// Initializes a new instance of the ApplicationLauncher class.
    /// </summary>
    public ApplicationLauncher(IApplicationCacheService cacheService, IProcessLauncher? processLauncher = null)
        : this(
            cacheService,
            processLauncher ?? new ProcessLauncher(),
            () => DesktopShell.Exists,
            DesktopShell.BelongsToDesktopUser)
    {
    }

    internal ApplicationLauncher(
        IApplicationCacheService cacheService,
        IProcessLauncher processLauncher,
        Func<bool> hasDesktopShell,
        Func<bool>? isShellOfDesktopUser = null,
        IReadOnlyList<string>? startMenuRoots = null)
    {
        _cacheService = cacheService ?? throw new ArgumentNullException(nameof(cacheService));
        _processLauncher = processLauncher;
        _hasDesktopShell = hasDesktopShell;
        _isShellOfDesktopUser = isShellOfDesktopUser ?? (() => true);
        _startMenuRoots = startMenuRoots ??
        [
            Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu),
            Environment.GetFolderPath(Environment.SpecialFolder.StartMenu)
        ];
    }

    /// <summary>
    /// Whether a file or shortcut name looks like an uninstaller or an updater of an
    /// application whose own name does not say so.
    /// </summary>
    internal static bool IsExcludedCandidate(string candidateName, string applicationName)
    {
        return ExcludedNameMarkers.Any(marker =>
            candidateName.Contains(marker, StringComparison.OrdinalIgnoreCase)
            && !applicationName.Contains(marker, StringComparison.OrdinalIgnoreCase));
    }

    private bool TryStartUnelevated(string path)
    {
        if (!_hasDesktopShell())
        {
            return false;
        }

        try
        {
            _processLauncher.Start(new ProcessStartInfo
            {
                FileName = Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.Windows), ShellExecutableName),
                // explorer.exe splits an unquoted argument at commas
                Arguments = $"\"{path}\"",
                UseShellExecute = false
            });
            return true;
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            return false;
        }
    }

    /// <summary>
    /// Turns an executable name into a full path: the shell hand-over needs one.
    /// </summary>
    private static string? ResolveExecutable(string name)
    {
        if (Path.IsPathRooted(name))
        {
            return File.Exists(name) ? name : null;
        }

        string fileName = Path.HasExtension(name) ? name : name + ".exe";
        if (fileName.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
        {
            return null;
        }

        string? registeredPath = new[] { Registry.CurrentUser, Registry.LocalMachine }
            .Select(hive =>
            {
                using RegistryKey? key = hive.OpenSubKey(AppPathsKey + fileName);
                return (key?.GetValue(null) as string)?.Trim('"');
            })
            .FirstOrDefault(registered => !string.IsNullOrEmpty(registered) && File.Exists(registered));
        if (registeredPath != null)
        {
            return registeredPath;
        }

        return (Environment.GetEnvironmentVariable("PATH") ?? string.Empty)
            .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Select(directory => Path.Join(directory.Trim('"'), fileName))
            .FirstOrDefault(File.Exists);
    }

    /// <inheritdoc/>
    public async Task<bool> LaunchApplicationAsync(ApplicationModel app)
    {
        if (_hasDesktopShell() && !_isShellOfDesktopUser())
        {
            // Thrown, not returned: the caller shows this reason instead of a plain failure
            throw new InvalidOperationException(Resources.Resources.Launch_DesktopShellRefused);
        }

        await _cacheService.EnsureApplicationsCacheAsync();

        return await Task.Run(() =>
        {
            try
            {
                string? executableName = null;

                if (_cacheService.TryGetApplicationData(app.AppId, out JsonElement appData))
                {
                    executableName = JsonHelper.GetJsonString(appData, "Executable");
                }

                // Strategy 1: Use executable name if available
                if (!string.IsNullOrEmpty(executableName)
                    && !IsExcludedCandidate(Path.GetFileNameWithoutExtension(executableName), app.Name)
                    && ResolveExecutable(executableName) is string resolved
                    && TryStartUnelevated(resolved))
                {
                    return true;
                }

                List<string> searchTerms = new List<string> { app.Name };

                if (!string.IsNullOrEmpty(app.AppId))
                {
                    string[] idParts = app.AppId.Split('.');
                    searchTerms.AddRange(idParts.Where(p => p.Length > 2));
                }

                // Strategy 2: Try to find in Start Menu
                foreach (string programsPath in _startMenuRoots.Select(root => Path.Join(root, "Programs")))
                {
                    if (!Directory.Exists(programsPath))
                        continue;

                    try
                    {
                        string[] shortcuts = Directory.GetFiles(programsPath, "*.lnk", SearchOption.AllDirectories)
                            .Where(s => !IsExcludedCandidate(Path.GetFileNameWithoutExtension(s), app.Name))
                            .ToArray();

                        string? exactMatch = shortcuts.FirstOrDefault(s =>
                            Path.GetFileNameWithoutExtension(s)
                                .Equals(app.Name, StringComparison.OrdinalIgnoreCase));

                        if (exactMatch != null)
                        {
                            return TryStartUnelevated(exactMatch);
                        }

                        foreach (string? term in searchTerms.Distinct())
                        {
                            string? matchingShortcut = shortcuts.FirstOrDefault(s =>
                            {
                                string shortcutName = Path.GetFileNameWithoutExtension(s);
                                return shortcutName.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                                       term.Contains(shortcutName, StringComparison.OrdinalIgnoreCase);
                            });

                            if (matchingShortcut != null)
                            {
                                return TryStartUnelevated(matchingShortcut);
                            }
                        }
                    }
                    catch
                    {
                        // Continue searching
                    }
                }

                // Strategy 3: Search in Program Files
                string[] programDirs = new[]
                {
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs")
                };

                foreach (string? programDir in programDirs.Where(d => Directory.Exists(d)))
                {
                    foreach (string? term in searchTerms.Distinct())
                    {
                        try
                        {
                            string[] appFolders = Directory.GetDirectories(programDir, $"*{term}*",
                                SearchOption.TopDirectoryOnly);

                            foreach (string[] exeFiles in appFolders.Select(folder =>
                                Directory.GetFiles(folder, "*.exe", SearchOption.TopDirectoryOnly)
                                    .Where(e => !IsExcludedCandidate(Path.GetFileNameWithoutExtension(e), app.Name))
                                    .ToArray()))
                            {
                                string? mainExe = exeFiles.FirstOrDefault(e =>
                                {
                                    string exeName = Path.GetFileNameWithoutExtension(e);
                                    return searchTerms.Any(t =>
                                        exeName.Contains(t, StringComparison.OrdinalIgnoreCase) ||
                                        t.Contains(exeName, StringComparison.OrdinalIgnoreCase));
                                }) ?? exeFiles.FirstOrDefault();

                                if (mainExe != null)
                                {
                                    return TryStartUnelevated(mainExe);
                                }
                            }
                        }
                        catch
                        {
                            // Continue searching
                        }
                    }
                }

                // Strategy 4: Try common executable names in PATH
                IEnumerable<string> possibleExeNames = searchTerms
                    .SelectMany(name => new[]
                    {
                        $"{name}.exe",
                        $"{name.Replace(" ", "")}.exe",
                        $"{name.Replace(" ", "-")}.exe",
                        $"{name.ToLowerInvariant()}.exe",
                        $"{name.Replace(" ", "").ToLowerInvariant()}.exe"
                    })
                    .Distinct();

                foreach (string exeName in possibleExeNames)
                {
                    if (!IsExcludedCandidate(Path.GetFileNameWithoutExtension(exeName), app.Name)
                        && ResolveExecutable(exeName) is string found)
                    {
                        return TryStartUnelevated(found);
                    }
                }

                return false;
            }
            catch
            {
                return false;
            }
        });
    }

}
