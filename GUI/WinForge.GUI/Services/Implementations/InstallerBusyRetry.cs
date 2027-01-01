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

namespace WinForge.GUI.Services.Implementations;

/// <summary>
/// How an update waits while another installation holds the system.
/// </summary>
/// <remarks>
/// Same rule and numbers as Invoke-WhenInstallerIdle of Modules/InstallationMethods.psm1.
/// A test compares the two.
/// </remarks>
internal static class InstallerBusyRetry
{
    /// <summary>The wait before each further attempt.</summary>
    public static readonly IReadOnlyList<TimeSpan> Delays =
    [
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(30),
        TimeSpan.FromSeconds(60),
    ];

    /// <summary>No attempt starts with less time than this left: it would only be stopped.</summary>
    public static readonly TimeSpan MinimumTimeForRetry = TimeSpan.FromSeconds(60);

    /// <summary>Whether winget answers that another installation is running.</summary>
    public static bool IsWingetBusy(int exitCode)
        => exitCode == PackageManagerExitCodes.Winget.InstallInProgress || IsInstallerBusy(exitCode);

    /// <summary>Whether an installer, or Chocolatey, answers the same.</summary>
    public static bool IsInstallerBusy(int exitCode)
        => exitCode == PackageManagerExitCodes.General.InstallInProgress;
}
