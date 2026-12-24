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
using WinForge.GUI.Configuration;

namespace WinForge.GUI.Services;

/// <summary>
/// The names a referenced profile can have on disk, in the order the engine looks for them.
/// </summary>
internal static class ProfileFileNames
{
    /// <summary>
    /// The name as written first, then without its .json extension: "x.json" means x.json.json
    /// when there is one, and x.json otherwise. Each name is to be looked for in every
    /// directory before the next one.
    /// </summary>
    public static IEnumerable<string> Candidates(string profileName)
    {
        yield return profileName;

        string extension = WinForgePathNames.JsonFileExtension;
        if (profileName.Length > extension.Length &&
            profileName.EndsWith(extension, StringComparison.OrdinalIgnoreCase))
        {
            yield return profileName[..^extension.Length];
        }
    }

    /// <summary>
    /// The name a profile is known by, whatever way it was referred to.
    /// </summary>
    public static string FromPath(string profilePath) => Path.GetFileNameWithoutExtension(profilePath);
}
