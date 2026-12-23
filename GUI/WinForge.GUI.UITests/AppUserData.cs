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
}
