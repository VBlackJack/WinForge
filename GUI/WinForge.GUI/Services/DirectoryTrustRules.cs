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

using System.Security.AccessControl;

namespace WinForge.GUI.Services;

/// <summary>
/// Who owns or can change a folder or a file. Same rules as Core/DirectoryTrust.psm1.
/// </summary>
internal static class DirectoryTrustRules
{
    /// <summary>
    /// Write data, append, write (extended) attributes, delete, delete child, change permissions,
    /// take ownership, generic write, generic all and maximum allowed.
    /// </summary>
    public const int ChangeMask = 0x520D0156;

    /// <summary>
    /// Rights on a parent that let someone swap what is below: delete child, delete, change
    /// permissions, take ownership, generic all and maximum allowed.
    /// </summary>
    public const int ReplaceChildMask = 0x120D0040;

    /// <summary>A drive root cannot be deleted or renamed, whatever its DELETE right says.</summary>
    public const int DeleteRight = 0x00010000;

    private const string OwnerRightsSid = "S-1-3-4";
    private const string CreatorOwnerSid = "S-1-3-0";

    // Stands for "anybody" when a descriptor names nobody.
    private const string EveryoneSid = "S-1-1-0";

    /// <summary>
    /// Returns the SIDs, other than the trusted ones, that own or can change an item.
    /// </summary>
    /// <param name="descriptor">Security descriptor, inherited entries included.</param>
    /// <param name="trustedSids">The only accounts allowed to own or change it.</param>
    /// <param name="deniedMask">Rights that others must not hold.</param>
    /// <param name="skipInheritOnly">Ignore entries that only apply to children.</param>
    /// <param name="administrators">
    /// Accounts also accepted as owner, and only as owner; asked only when needed.
    /// </param>
    public static IReadOnlyList<string> GetViolations(
        RawSecurityDescriptor descriptor,
        IReadOnlyCollection<string> trustedSids,
        int deniedMask,
        bool skipInheritOnly,
        Func<IReadOnlyCollection<string>>? administrators)
    {
        List<string> violations = [];
        string? owner = descriptor.Owner?.Value;
        if (owner is null)
        {
            violations.Add(EveryoneSid);
        }
        else if (!trustedSids.Contains(owner, StringComparer.OrdinalIgnoreCase) &&
                 administrators?.Invoke().Contains(owner, StringComparer.OrdinalIgnoreCase) != true)
        {
            violations.Add(owner);
        }

        // A missing list grants everything to everybody.
        if (descriptor.DiscretionaryAcl is null)
        {
            violations.Add(EveryoneSid);
        }
        else
        {
            foreach (GenericAce entry in descriptor.DiscretionaryAcl)
            {
                if (entry is not CommonAce ace)
                {
                    violations.Add(EveryoneSid);
                    continue;
                }

                if (ace.AceQualifier != AceQualifier.AccessAllowed) continue;

                string sid = ace.SecurityIdentifier.Value;

                // OWNER RIGHTS only speaks for the owner, judged above.
                if (trustedSids.Contains(sid, StringComparer.OrdinalIgnoreCase) || sid == OwnerRightsSid) continue;

                // CREATOR OWNER on children only: whoever can create them is judged by the other entries.
                bool inheritOnly = (ace.AceFlags & AceFlags.InheritOnly) != 0;
                if (inheritOnly && (skipInheritOnly || sid == CreatorOwnerSid)) continue;

                if ((ace.AccessMask & deniedMask) != 0) violations.Add(sid);
            }
        }

        return violations.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }
}
