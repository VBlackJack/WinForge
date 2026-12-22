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

using System.Globalization;
using System.Windows;

namespace WinForge.GUI.Services;

/// <summary>
/// Kinds of running work that closing the application would interrupt.
/// </summary>
public enum RunningOperation
{
    None,
    Install,
    Update,
    Uninstall
}

/// <summary>
/// Asks before the application closes over a running operation.
/// </summary>
public interface ICloseGuard
{
    /// <summary>
    /// Tells what is running now.
    /// </summary>
    Func<RunningOperation>? Probe { get; set; }

    /// <summary>
    /// Windows is shutting down or the session is ending: nothing is asked any more.
    /// </summary>
    void NotifySessionEnding();

    /// <summary>
    /// True when the application may close. Asks the user when something is running.
    /// </summary>
    bool ConfirmClose();

    /// <summary>
    /// Forgets an agreement to close that was not followed by the closing.
    /// </summary>
    void Reset();
}

/// <inheritdoc/>
public sealed class CloseGuard : ICloseGuard
{
    private readonly Func<string, string, bool> _ask;
    private bool _sessionEnding;
    private bool _confirmed;
    private bool _asking;

    public CloseGuard()
        : this(FindMainWindow, AskWithMessageBox)
    {
    }

    /// <param name="ask">Takes a title and a message, returns true to close.</param>
    internal CloseGuard(Func<string, string, bool> ask)
    {
        _ask = ask;
    }

    /// <param name="findOwner">Gives the window the question belongs to, if any.</param>
    /// <param name="ask">Takes that window, a title and a message, returns true to close.</param>
    internal CloseGuard(Func<object?> findOwner, Func<object?, string, string, bool> ask)
        : this((title, message) => ask(findOwner(), title, message))
    {
    }

    public Func<RunningOperation>? Probe { get; set; }

    public void NotifySessionEnding() => _sessionEnding = true;

    public void Reset() => _confirmed = false;

    public bool ConfirmClose()
    {
        if (_sessionEnding || _confirmed)
        {
            return true;
        }

        string operation;
        switch (Probe?.Invoke() ?? RunningOperation.None)
        {
            case RunningOperation.Install:
                operation = Resources.Resources.Closing_Operation_Install;
                break;
            case RunningOperation.Update:
                operation = Resources.Resources.Closing_Operation_Update;
                break;
            case RunningOperation.Uninstall:
                operation = Resources.Resources.Closing_Operation_Uninstall;
                break;
            default:
                return true;
        }

        // A second request while the question is open: not yet, and not asked again
        if (_asking)
        {
            return false;
        }

        _asking = true;
        try
        {
            _confirmed = _ask(
                Resources.Resources.Closing_Title,
                string.Format(CultureInfo.CurrentCulture, Resources.Resources.Closing_Message, operation));
        }
        finally
        {
            _asking = false;
        }

        return _confirmed;
    }

    // A synchronous box answers inside the Closing event and cannot collide with an open ContentDialog
    private static bool AskWithMessageBox(object? owner, string title, string message)
    {
        MessageBoxResult answer = owner is Window window
            ? MessageBox.Show(window, message, title, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No)
            : MessageBox.Show(message, title, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
        return answer == MessageBoxResult.Yes;
    }

    // A window not yet loaded cannot own a box
    private static object? FindMainWindow() =>
        Application.Current?.MainWindow is { IsLoaded: true } window ? window : null;
}
