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
/// Exit codes the GUI update path reads from winget and Chocolatey.
/// </summary>
/// <remarks>
/// Names and values mirror the exit code tables of Core/DirectoryConstants.psm1, which the
/// engine uses. A test compares the two, so a code changed on one side fails the build.
/// </remarks>
internal static class PackageManagerExitCodes
{
    /// <summary>Codes returned by winget.</summary>
    public static class Winget
    {
        public const int InternalError = -1978335231;               // 0x8A150001
        public const int DownloadFailed = -1978335224;              // 0x8A150008
        public const int NoApplicableInstaller = -1978335216;       // 0x8A150010
        public const int InstallerHashMismatch = -1978335215;       // 0x8A150011
        public const int NoPackageFound = -1978335212;              // 0x8A150014
        public const int UpdateNotApplicable = -1978335189;         // 0x8A15002B
        public const int DownloadSizeMismatch = -1978335186;        // 0x8A15002E
        public const int UpgradeVersionNotNewer = -1978335153;      // 0x8A15004F
        public const int InstalledVersionUnknown = -1978335152;       // 0x8A150050
        public const int PackagePinned = -1978335128;               // 0x8A150068
        public const int PackageInUse = -1978334975;                // 0x8A150101
        public const int InstallInProgress = -1978334974;           // 0x8A150102
        public const int FileInUse = -1978334973;                   // 0x8A150103
        public const int NoNetwork = -1978334969;                   // 0x8A150107
        public const int RebootRequiredToFinish = -1978334967;      // 0x8A150109
        public const int RebootRequiredForInstall = -1978334966;    // 0x8A15010A
        public const int RebootInitiated = -1978334965;             // 0x8A15010B
        public const int PackageInUseByApplication = -1978334959;   // 0x8A150111
    }

    /// <summary>Codes returned by installers, and passed through by Chocolatey.</summary>
    public static class General
    {
        public const int RebootRequired = 3010;
        public const int RebootInitiated = 1641;
        public const int InstallInProgress = 1618;
    }

    /// <summary>An exit code as winget documents it, for the log.</summary>
    public static string Hex(int exitCode) => $"0x{exitCode:X8}";

    /// <summary>Whether a winget upgrade succeeded and Windows must restart to finish it.</summary>
    public static bool IsWingetRestart(int exitCode)
        => exitCode is Winget.RebootRequiredToFinish or Winget.RebootInitiated || IsInstallerRestart(exitCode);

    /// <summary>Whether an installer exit code means "succeeded, restart to finish".</summary>
    public static bool IsInstallerRestart(int exitCode)
        => exitCode is General.RebootRequired or General.RebootInitiated;

    /// <summary>Whether winget reports that programs hold the application.</summary>
    public static bool IsWingetInUse(int exitCode)
        => exitCode is Winget.PackageInUse or Winget.FileInUse or Winget.PackageInUseByApplication;

    /// <summary>Whether winget reports that there is nothing newer to install.</summary>
    public static bool IsWingetUpToDate(int exitCode)
        => exitCode is Winget.UpdateNotApplicable or Winget.UpgradeVersionNotNewer;
}
