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
using System.Globalization;
using System.IO;
using WinForge.GUI.Services.Implementations;

namespace WinForge.GUI.Services;

/// <summary>
/// Default <see cref="IDesktopOpener"/>, through the shell of the user's desktop.
/// </summary>
public sealed class DesktopOpener : IDesktopOpener
{
    private const string ShellExecutableName = "explorer.exe";

    private readonly IProcessLauncher _processLauncher;
    private readonly Func<bool> _hasDesktopShell;
    private readonly Func<bool> _isShellOfDesktopUser;
    private readonly Func<bool> _isShellOfAnotherAccount;

    /// <summary>
    /// Initializes a new instance of the DesktopOpener class.
    /// </summary>
    public DesktopOpener(IProcessLauncher processLauncher)
        : this(
            processLauncher,
            () => DesktopShell.Exists,
            DesktopShell.BelongsToDesktopUser,
            DesktopShell.BelongsToAnotherAccount)
    {
    }

    internal DesktopOpener(
        IProcessLauncher processLauncher,
        Func<bool> hasDesktopShell,
        Func<bool> isShellOfDesktopUser,
        Func<bool> isShellOfAnotherAccount)
    {
        _processLauncher = processLauncher ?? throw new ArgumentNullException(nameof(processLauncher));
        _hasDesktopShell = hasDesktopShell;
        _isShellOfDesktopUser = isShellOfDesktopUser;
        _isShellOfAnotherAccount = isShellOfAnotherAccount;
    }

    /// <summary>
    /// Hands a path or an address to the running shell, which opens it with the rights of the desktop.
    /// </summary>
    internal static void StartThroughShell(IProcessLauncher processLauncher, string target)
    {
        processLauncher.Start(new ProcessStartInfo
        {
            FileName = Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.Windows), ShellExecutableName),
            // explorer.exe splits an unquoted argument at commas
            Arguments = $"\"{target}\"",
            UseShellExecute = false
        });
    }

    /// <inheritdoc/>
    public void OpenLink(string address)
    {
        if (!Uri.TryCreate(address, UriKind.Absolute, out Uri? uri)
            || (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
        {
            throw Refused(Resources.Resources.Open_AddressRefused, address);
        }

        Open(uri.AbsoluteUri);
    }

    /// <inheritdoc/>
    public void OpenPath(string path)
    {
        // A quotation mark would end the quoted argument of the shell
        if (path.Contains('"') || !Path.IsPathFullyQualified(path) || !Path.Exists(path))
        {
            throw Refused(Resources.Resources.Open_PathRefused, path);
        }

        Open(Path.GetFullPath(path));
    }

    private void Open(string target)
    {
        if (!_hasDesktopShell())
        {
            throw Refused(Resources.Resources.Open_NoDesktopShell, target);
        }

        if (_isShellOfDesktopUser())
        {
            StartThroughShell(_processLauncher, target);
        }
        else if (_isShellOfAnotherAccount())
        {
            // The account running WinForge is not the one of the desktop: its own associations apply
            _processLauncher.Start(new ProcessStartInfo { FileName = target, UseShellExecute = true });
        }
        else
        {
            // Opened from here, it would have the administrator rights of this process
            throw Refused(Resources.Resources.Open_NoDesktopShell, target);
        }
    }

    private static InvalidOperationException Refused(string format, string target) =>
        new(string.Format(CultureInfo.CurrentCulture, format, target));
}
