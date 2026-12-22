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

namespace WinForge.GUI.Services;

/// <summary>
/// The one way WinForge restarts itself.
/// </summary>
internal static class ApplicationRestart
{
    /// <summary>
    /// Asks over running work, starts the new process and shuts this one down.
    /// Returns false when nothing was started. A failed start is thrown to the caller.
    /// </summary>
    public static bool TryRestart(
        ICloseGuard? closeGuard,
        IProcessLauncher processLauncher,
        IApplicationLifetimeService lifetimeService)
    {
        string? executablePath = Environment.ProcessPath;

        // Shutdown cannot be refused once started: ask before launching the new process
        if (string.IsNullOrEmpty(executablePath) || closeGuard?.ConfirmClose() == false)
        {
            return false;
        }

        try
        {
            processLauncher.Start(new ProcessStartInfo
            {
                FileName = executablePath,
                // Without it the new process finds this one running and leaves
                Arguments = SingleInstanceStartup.RestartArgument,
                UseShellExecute = true,
                Verb = "runas"
            });
        }
        catch
        {
            closeGuard?.Reset();
            throw;
        }

        lifetimeService.RequestShutdown();
        return true;
    }
}
