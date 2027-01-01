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

using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// Asks the Windows Restart Manager which programs use some files. It only reads: nothing
/// here closes, stops or restarts a program.
/// </summary>
internal static class RestartManager
{
    private const int ErrorSuccess = 0;
    private const int ErrorMoreData = 234;
    private const int SessionKeyLength = 33;
    private const int AppNameLength = 256;
    private const int ServiceNameLength = 64;
    private const int ServiceApplicationType = 3;
    private const int ListAttempts = 5;
    private const int ListHeadroom = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct RmUniqueProcess
    {
        public int ProcessId;
        public uint StartTimeLow;
        public uint StartTimeHigh;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct RmProcessInfo
    {
        public RmUniqueProcess Process;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = AppNameLength)]
        public string AppName;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = ServiceNameLength)]
        public string ServiceShortName;

        public int ApplicationType;
        public uint AppStatus;
        public uint TsSessionId;
        public int Restartable;
    }

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int RmStartSession(out uint sessionHandle, int sessionFlags, [Out] char[] sessionKey);

    [DllImport("rstrtmgr.dll")]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int RmEndSession(uint sessionHandle);

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int RmRegisterResources(
        uint sessionHandle,
        uint fileCount,
        string[] fileNames,
        uint applicationCount,
        IntPtr applications,
        uint serviceCount,
        IntPtr serviceNames);

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int RmGetList(
        uint sessionHandle,
        out uint processInfoNeeded,
        ref uint processInfoCount,
        [In, Out] RmProcessInfo[]? affectedApplications,
        out uint rebootReasons);

    /// <summary>Returns the programs that use at least one of the files.</summary>
    /// <param name="files">Full paths of existing files.</param>
    public static IReadOnlyList<LockingProcess> FindProcessesUsing(IReadOnlyList<string> files)
    {
        ThrowOnError(RmStartSession(out uint session, 0, new char[SessionKeyLength]), nameof(RmStartSession));
        try
        {
            ThrowOnError(
                RmRegisterResources(session, (uint)files.Count, files.ToArray(), 0, IntPtr.Zero, 0, IntPtr.Zero),
                nameof(RmRegisterResources));
            return GetList(session);
        }
        finally
        {
            _ = RmEndSession(session);
        }
    }

    private static List<LockingProcess> GetList(uint session)
    {
        RmProcessInfo[]? buffer = null;
        for (int attempt = 0; attempt < ListAttempts; attempt++)
        {
            uint count = (uint)(buffer?.Length ?? 0);
            int result = RmGetList(session, out uint needed, ref count, buffer, out _);
            if (result == ErrorSuccess)
            {
                return (buffer ?? []).Take((int)count).Select(ToLockingProcess).ToList();
            }

            if (result != ErrorMoreData)
            {
                ThrowOnError(result, nameof(RmGetList));
            }

            buffer = new RmProcessInfo[needed + ListHeadroom];
        }

        throw new InvalidOperationException("The list of programs using the files kept changing.");
    }

    private static LockingProcess ToLockingProcess(RmProcessInfo info)
        => new LockingProcess(
            info.Process.ProcessId,
            info.AppName ?? string.Empty,
            ReadExecutableName(info.Process.ProcessId),
            info.ApplicationType == ServiceApplicationType);

    private static string ReadExecutableName(int processId)
    {
        try
        {
            using Process process = Process.GetProcessById(processId);
            return process.ProcessName + ".exe";
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or Win32Exception)
        {
            // Gone, or not readable: the friendly name is enough.
            return string.Empty;
        }
    }

    private static void ThrowOnError(int result, string function)
    {
        if (result != ErrorSuccess)
        {
            throw new Win32Exception(result, $"{function} failed with error {result}");
        }
    }
}
