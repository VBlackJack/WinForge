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
using System.Text.Json.Nodes;

namespace WinForge.GUI.UITests;

/// <summary>
/// The files the application keeps for the current user, as the tests read and write them.
/// </summary>
internal static class AppUserData
{
    private static readonly JsonSerializerOptions Indented = new() { WriteIndented = true };

    public static string Root { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "WinForge");

    // The former product name: the application renames this folder to Root when Root is missing
    private static string LegacyRoot { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Win11Forge");

    public static string SettingsPath => Path.Combine(Root, "settings.json");

    public static string ProfilesDirectory => Path.Combine(Root, "Profiles");

    public static JsonObject DefaultSettings(string languageCode = "en") => new()
    {
        ["languageCode"] = languageCode,
        ["isFirstRun"] = false,
        ["lastNavigationIndex"] = 0
    };

    public static void WriteSettings(JsonObject settings)
    {
        PackageMode.RequireDisposableMachine();
        Directory.CreateDirectory(Root);
        File.WriteAllText(SettingsPath, settings.ToJsonString(Indented));
    }

    public static JsonObject ReadSettings() =>
        JsonNode.Parse(File.ReadAllText(SettingsPath))!.AsObject();

    public static bool IsPastFirstRun() =>
        File.Exists(SettingsPath) && ReadSettings()["isFirstRun"]?.GetValue<bool>() == false;

    /// <summary>
    /// Moves the user data away, so that a test starts without any. Disposing copies what
    /// the test left into <paramref name="keepCopyIn"/>, removes it and puts the data back.
    /// </summary>
    public static IDisposable SetAside(string keepCopyIn)
    {
        PackageMode.RequireDisposableMachine();
        return new SetAsideData(keepCopyIn);
    }

    private sealed class SetAsideData : IDisposable
    {
        private const int DeleteAttempts = 20;
        private static readonly TimeSpan DeleteDelay = TimeSpan.FromMilliseconds(500);
        private const string BackupSuffix = ".set-aside";
        private readonly string _keepCopyIn;
        private readonly List<string> _moved = [];

        public SetAsideData(string keepCopyIn)
        {
            _keepCopyIn = keepCopyIn;
            string[] folders = [Root, LegacyRoot];
            foreach (string folder in folders)
            {
                if (Directory.Exists(folder + BackupSuffix))
                {
                    throw new InvalidOperationException(
                        $"User data set aside by an earlier run is still in {folder + BackupSuffix}.");
                }
            }

            try
            {
                foreach (string folder in folders.Where(Directory.Exists))
                {
                    Directory.Move(folder, folder + BackupSuffix);
                    _moved.Add(folder);
                }
            }
            catch
            {
                Restore();
                throw;
            }
        }

        public void Dispose()
        {
            if (Directory.Exists(Root))
            {
                try
                {
                    Copy(Root, _keepCopyIn);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                {
                    // The copy is only for diagnosis: it must not hide the result of the test
                    Trace.TraceWarning($"The user data could not be copied: {ex.Message}");
                }

                Delete(Root);
            }

            Restore();
        }

        private void Restore()
        {
            foreach (string folder in _moved)
            {
                Directory.Move(folder + BackupSuffix, folder);
            }
        }

        // A file can stay open a moment after the process that wrote it has ended
        private static void Delete(string directory)
        {
            for (int attempt = 1; ; attempt++)
            {
                try
                {
                    Directory.Delete(directory, recursive: true);
                    return;
                }
                catch (Exception ex) when (attempt < DeleteAttempts && ex is IOException or UnauthorizedAccessException)
                {
                    Thread.Sleep(DeleteDelay);
                }
            }
        }

        private static void Copy(string source, string destination)
        {
            Directory.CreateDirectory(destination);
            foreach (string file in Directory.GetFiles(source))
            {
                File.Copy(file, Path.Combine(destination, Path.GetFileName(file)), overwrite: true);
            }

            foreach (string directory in Directory.GetDirectories(source))
            {
                Copy(directory, Path.Combine(destination, Path.GetFileName(directory)));
            }
        }
    }
}
