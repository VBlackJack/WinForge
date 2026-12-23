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

using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace WinForge.GUI.Services;

/// <summary>
/// Reads the accounts that are administrators of this PC.
/// </summary>
internal static class LocalAdministrators
{
    private const string AdministratorsGroupSid = "S-1-5-32-544";

    // Level 0 returns SIDs only: nothing is resolved, so an unreachable domain cannot block.
    private const int SidOnlyLevel = 0;
    private const int MaxPreferredLength = -1;
    private const int Success = 0;

    /// <summary>
    /// Returns the current account when this process is elevated, and the direct members of the
    /// local Administrators group. When the group cannot be read, only the first case counts.
    /// </summary>
    public static IReadOnlyCollection<string> Read(bool elevated)
    {
        List<string> sids = [];
        if (elevated)
        {
            using WindowsIdentity identity = WindowsIdentity.GetCurrent();
            if (identity.User is not null) sids.Add(identity.User.Value);
        }

        try
        {
            sids.AddRange(ReadMembers());
        }
        catch (Exception ex) when (ex is Win32Exception or SystemException)
        {
            // The owner is then judged against the trusted accounts and the current one only.
        }

        return sids;
    }

    internal static List<string> ReadMembers()
    {
        // The group name depends on the language of Windows.
        string account = new SecurityIdentifier(AdministratorsGroupSid).Translate(typeof(NTAccount)).Value;
        string group = account[(account.LastIndexOf('\\') + 1)..];

        int status = NetLocalGroupGetMembers(
            null, group, SidOnlyLevel, out IntPtr buffer, MaxPreferredLength, out int read, out _, IntPtr.Zero);
        try
        {
            if (status != Success) throw new Win32Exception(status);

            List<string> members = new List<string>(read);
            for (int index = 0; index < read; index++)
            {
                members.Add(new SecurityIdentifier(Marshal.ReadIntPtr(buffer, index * IntPtr.Size)).Value);
            }

            return members;
        }
        finally
        {
            if (buffer != IntPtr.Zero) _ = NetApiBufferFree(buffer);
        }
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetLocalGroupGetMembers(
        string? serverName,
        string groupName,
        int level,
        out IntPtr buffer,
        int preferredMaximumLength,
        out int entriesRead,
        out int totalEntries,
        IntPtr resumeHandle);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);
}
