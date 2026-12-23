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
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// Tells whose shell serves the desktop.
/// </summary>
internal static class DesktopShell
{
    private const uint ProcessQueryLimitedInformation = 0x1000;
    private const uint TokenQuery = 0x0008;
    private const int CurrentSession = -1;
    private const int WtsUserName = 5;
    private const int WtsDomainName = 7;
    private const string SessionDataKey =
        @"SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI\SessionData\";

    public static bool Exists => GetShellWindow() != IntPtr.Zero;

    internal static bool IsDesktopUserShell(
        SecurityIdentifier? shell,
        SecurityIdentifier? sessionUser,
        SecurityIdentifier? current) =>
        // explorer.exe started by another account does not reach that shell
        shell is not null && sessionUser is not null && current is not null
            && shell.Equals(sessionUser) && shell.Equals(current);

    internal static bool IsAnotherAccountShell(SecurityIdentifier? shell, SecurityIdentifier? current) =>
        shell is not null && current is not null && !shell.Equals(current);

    /// <summary>
    /// The identifier of the session's user: the one Windows recorded at logon, else the
    /// one the account name maps to. Null when neither can be read.
    /// </summary>
    internal static SecurityIdentifier? ResolveSessionUser(string? recordedSid, string? domain, string? user)
    {
        try
        {
            if (!string.IsNullOrEmpty(recordedSid))
            {
                return new SecurityIdentifier(recordedSid);
            }

            if (string.IsNullOrEmpty(user))
            {
                return null;
            }

            NTAccount account = string.IsNullOrEmpty(domain) ? new NTAccount(user) : new NTAccount(domain, user);
            return (SecurityIdentifier)account.Translate(typeof(SecurityIdentifier));
        }
        // IdentityNotMappedException, and the plain SystemException of an unreachable domain
        catch (SystemException)
        {
            return null;
        }
    }

    private static string? ReadRecordedSessionSid()
    {
        using Process process = Process.GetCurrentProcess();
        using RegistryKey? key = Registry.LocalMachine.OpenSubKey(SessionDataKey + process.SessionId);
        return key?.GetValue("LoggedOnUserSID") as string;
    }

    public static bool BelongsToDesktopUser() => AskAboutShell((shell, current) => IsDesktopUserShell(
        shell,
        ResolveSessionUser(ReadRecordedSessionSid(), QuerySession(WtsDomainName), QuerySession(WtsUserName)),
        current));

    /// <summary>
    /// Whether the account of the shell was read and is not the one of this process.
    /// </summary>
    public static bool BelongsToAnotherAccount() => AskAboutShell(IsAnotherAccountShell);

    // False when the account of the shell cannot be read
    private static bool AskAboutShell(Func<SecurityIdentifier?, SecurityIdentifier?, bool> question)
    {
        try
        {
            _ = GetWindowThreadProcessId(GetShellWindow(), out uint processId);
            using SafeProcessHandle process = OpenProcess(ProcessQueryLimitedInformation, false, processId);
            if (process.IsInvalid || !OpenProcessToken(process, TokenQuery, out SafeAccessTokenHandle token))
            {
                return false;
            }

            using (token)
            using (WindowsIdentity shell = new(token.DangerousGetHandle()))
            using (WindowsIdentity current = WindowsIdentity.GetCurrent())
            {
                return question(shell.User, current.User);
            }
        }
        catch (Exception ex) when (ex is Win32Exception or ArgumentException
            or UnauthorizedAccessException or System.Security.SecurityException or System.IO.IOException)
        {
            return false;
        }
    }

    private static string? QuerySession(int informationClass)
    {
        if (!WTSQuerySessionInformation(IntPtr.Zero, CurrentSession, informationClass, out IntPtr buffer, out _))
        {
            return null;
        }

        try
        {
            return Marshal.PtrToStringUni(buffer);
        }
        finally
        {
            WTSFreeMemory(buffer);
        }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetShellWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern SafeProcessHandle OpenProcess(uint access, bool inheritHandle, uint processId);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(SafeProcessHandle process, uint access, out SafeAccessTokenHandle token);

    [DllImport("wtsapi32.dll", EntryPoint = "WTSQuerySessionInformationW", SetLastError = true)]
    private static extern bool WTSQuerySessionInformation(
        IntPtr server, int sessionId, int informationClass, out IntPtr buffer, out int bytesReturned);

    [DllImport("wtsapi32.dll")]
    private static extern void WTSFreeMemory(IntPtr memory);
}
