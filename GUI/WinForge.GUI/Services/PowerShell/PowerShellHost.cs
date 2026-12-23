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
using System.IO;
using System.Text;

namespace WinForge.GUI.Services.PowerShell;

/// <summary>
/// Which PowerShell the application starts, and how every script it gives to one begins.
/// </summary>
/// <remarks>
/// Only the PowerShell of Program Files or of the Windows folder is started, since the
/// application runs elevated.
/// </remarks>
internal static class PowerShellHost
{
    /// <summary>
    /// First statement of every script: an elevated process keeps the module folders of this PC
    /// only, and those of PowerShell itself alone when they cannot be listed. Made of language and
    /// .NET calls, since a cmdlet would already look for a module.
    /// The deployment scripts begin with the same text.
    /// </summary>
    internal const string ModulePathStatement =
        @"try { if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { $wfFiles = ''; try { $wfFiles = [string][Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion').GetValue('ProgramFilesDir', '', 'DoNotExpandEnvironmentNames') } catch { $wfFiles = '' }; if ($wfFiles -notmatch '^[A-Za-z]:\\[^%]*$') { $wfFiles = '' }; $wfOwn = [IO.Path]::Combine($PSHOME, 'Modules'); $env:PSModulePath = [string]::Join(';', [string[]]@(if ($PSVersionTable.PSVersion.Major -ge 6) { if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'PowerShell\Modules') }; $wfOwn; if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'WindowsPowerShell\Modules') }; [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\Modules') } else { if ($wfFiles) { [IO.Path]::Combine($wfFiles, 'WindowsPowerShell\Modules') }; $wfOwn })) } } catch { $env:PSModulePath = ""$PSHOME\Modules"" }";

    /// <summary>
    /// The application reads what a script writes as UTF-8, which neither PowerShell uses on its
    /// own when its output is redirected.
    /// </summary>
    private const string Utf8OutputStatement =
        "try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { $null = $_ }";

    /// <summary>
    /// Windows PowerShell of the Windows folder.
    /// </summary>
    internal static string WindowsPowerShellPath =>
        GetWindowsPowerShellPath(Environment.GetFolderPath(Environment.SpecialFolder.System));

    /// <summary>
    /// Puts <see cref="ModulePathStatement"/>, then the output encoding, before a script.
    /// </summary>
    internal static string WithMachineModules(string script) => ModulePathStatement + "\n" + Utf8OutputStatement + "\n" + script;

    /// <summary>
    /// The script as the value of -EncodedCommand.
    /// </summary>
    internal static string Encode(string script) =>
        Convert.ToBase64String(Encoding.Unicode.GetBytes(WithMachineModules(script)));

    /// <summary>
    /// Where the only PowerShell 7 the application starts is installed.
    /// </summary>
    internal static string GetPowerShell7Path(string programFiles) =>
        Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe");

    /// <summary>
    /// The PowerShell 7 of Program Files, or null when it is not installed there.
    /// </summary>
    internal static string? FindPowerShell7(string programFiles)
    {
        // Without a folder the path would be relative to the current directory
        if (string.IsNullOrEmpty(programFiles))
        {
            return null;
        }

        string path = GetPowerShell7Path(programFiles);
        return File.Exists(path) ? path : null;
    }

    /// <summary>
    /// PowerShell 7 of Program Files, else Windows PowerShell of the Windows folder. The latter is
    /// returned even when absent, so that the start fails with its own error.
    /// </summary>
    internal static string Resolve(string programFiles, string systemDirectory) =>
        FindPowerShell7(programFiles) ?? GetWindowsPowerShellPath(systemDirectory);

    /// <summary>
    /// The version of a PowerShell 7, worded as its --version does, read from the file so that
    /// nothing is started.
    /// </summary>
    internal static string ReadPowerShell7Version(string path) =>
        FormatPowerShell7Version(FileVersionInfo.GetVersionInfo(path).ProductVersion);

    /// <summary>
    /// The product version carries the commit after the number.
    /// </summary>
    internal static string FormatPowerShell7Version(string? productVersion) =>
        "PowerShell " + (string.IsNullOrWhiteSpace(productVersion) ? "7" : productVersion.Trim().Split(' ')[0]);

    private static string GetWindowsPowerShellPath(string systemDirectory) =>
        Path.Combine(systemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
}
