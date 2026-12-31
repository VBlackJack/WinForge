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

using System.Globalization;
using System.Text;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// Turns the programs found into the reason an update failed.
/// </summary>
internal static class LockingProcessNames
{
    internal const int MaxNamesListed = 3;
    internal const int MaxNameLength = 60;
    private const string Ellipsis = "...";
    private const string Separator = ", ";

    /// <summary>
    /// Returns the sentence that names the programs, or null when there is none to name.
    /// </summary>
    /// <param name="processes">The programs found.</param>
    /// <param name="ownProcessId">The process of WinForge, named only when it is alone.</param>
    public static string? Describe(IReadOnlyCollection<LockingProcess> processes, int ownProcessId)
    {
        if (processes.Count == 0)
        {
            return null;
        }

        List<string> names = processes
            .Where(process => process.ProcessId != ownProcessId)
            .Select(DisplayName)
            .Distinct(StringComparer.CurrentCultureIgnoreCase)
            .OrderBy(name => name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();

        if (names.Count == 0)
        {
            return Loc.UpdateFailure_InUseByWinForge;
        }

        if (names.Count == 1)
        {
            return string.Format(CultureInfo.CurrentCulture, Loc.UpdateFailure_InUseByOne, names[0]);
        }

        string list = string.Join(Separator, names.Take(MaxNamesListed));
        int others = names.Count - MaxNamesListed;
        if (others > 0)
        {
            list = string.Format(
                CultureInfo.CurrentCulture,
                others == 1 ? Loc.LockingProcess_AndOneOther : Loc.LockingProcess_AndOthers,
                list,
                others);
        }

        return string.Format(CultureInfo.CurrentCulture, Loc.UpdateFailure_InUseByMany, list);
    }

    private static string DisplayName(LockingProcess process)
    {
        string name = Clean(process.AppName);
        if (name.Length == 0)
        {
            name = Clean(process.ExecutableName);
        }

        if (name.Length == 0)
        {
            name = string.Format(CultureInfo.CurrentCulture, Loc.LockingProcess_Unnamed, process.ProcessId);
        }

        return process.IsService
            ? string.Format(CultureInfo.CurrentCulture, Loc.LockingProcess_Service, name)
            : name;
    }

    /// <summary>
    /// A program chooses its own name: control, direction and line break characters are
    /// removed and the length is limited.
    /// </summary>
    internal static string Clean(string name)
    {
        StringBuilder cleaned = new StringBuilder(name.Length);
        bool space = false;
        foreach (char c in name)
        {
            UnicodeCategory category = char.GetUnicodeCategory(c);
            if (char.IsWhiteSpace(c) || category is UnicodeCategory.Control or UnicodeCategory.Format
                or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator)
            {
                space = cleaned.Length > 0;
                continue;
            }

            if (space)
            {
                cleaned.Append(' ');
                space = false;
            }

            cleaned.Append(c);
        }

        if (cleaned.Length <= MaxNameLength)
        {
            return cleaned.ToString();
        }

        int length = MaxNameLength - Ellipsis.Length;
        if (char.IsHighSurrogate(cleaned[length - 1]))
        {
            length--;
        }

        return cleaned.ToString(0, length).TrimEnd() + Ellipsis;
    }
}
