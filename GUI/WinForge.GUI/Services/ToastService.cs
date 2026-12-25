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

using System.Windows;
using System.Windows.Media;
using Wpf.Ui.Controls;

namespace WinForge.GUI.Services;

/// <summary>
/// Toast notification severity levels.
/// </summary>
public enum ToastLevel
{
    Info,
    Success,
    Warning,
    Error
}

/// <summary>
/// Service for displaying toast/snackbar notifications using WPF UI Snackbar.
/// </summary>
public class ToastService : IToastService
{
    private Snackbar? _snackbar;

    /// <summary>
    /// Sets the WPF UI snackbar control from the main window.
    /// </summary>
    public void SetSnackbarControl(Snackbar snackbar)
    {
        _snackbar = snackbar;
        // Only the close button of an info toast reads this key inside the control. Its fill
        // follows high contrast while the toast does not, so it shows the toast instead.
        snackbar.Resources["SubtleFillColorSecondaryBrush"] = Brushes.Transparent;
    }

    /// <inheritdoc/>
    public void Show(string message, ToastLevel level = ToastLevel.Info, int durationMs = 3000)
    {
        if (_snackbar == null) return;

        Application.Current.Dispatcher.BeginInvoke(() =>
        {
            _snackbar.Title = string.Empty;
            _snackbar.Content = message;
            _snackbar.Appearance = ToLevelAppearance(level);
            ApplyTextBrush(_snackbar, ToLevelTextBrushKey(level));
            _snackbar.Icon = ToLevelIcon(level);
            _snackbar.Timeout = TimeSpan.FromMilliseconds(durationMs);
            _snackbar.Show();
        });
    }

    /// <inheritdoc/>
    public void ShowWithAction(string message, string actionText, Action action, ToastLevel level = ToastLevel.Info)
    {
        // WPF UI Snackbar does not support inline action buttons;
        // show message with extended duration as fallback
        Show(message, level, 5000);
    }

    /// <inheritdoc/>
    public void ShowSuccess(string message)
    {
        Show(message, ToastLevel.Success, 3500);
    }

    /// <inheritdoc/>
    public void ShowError(string message)
    {
        Show(message, ToastLevel.Error, 5000);
    }

    /// <inheritdoc/>
    public void ShowWarning(string message)
    {
        Show(message, ToastLevel.Warning, 4000);
    }

    /// <inheritdoc/>
    public void ShowInfo(string message)
    {
        Show(message, ToastLevel.Info, 3000);
    }

    private static ControlAppearance ToLevelAppearance(ToastLevel level) => level switch
    {
        ToastLevel.Success => ControlAppearance.Success,
        ToastLevel.Warning => ControlAppearance.Caution,
        ToastLevel.Error => ControlAppearance.Danger,
        _ => ControlAppearance.Secondary
    };

    // WPF UI writes white on the level colors, which the themes keep light. Each of these
    // brushes is computed against its level color and follows a theme change.
    private static string? ToLevelTextBrushKey(ToastLevel level) => level switch
    {
        ToastLevel.Success => "OnSuccessBrush",
        ToastLevel.Warning => "BadgeWarningForegroundBrush",
        ToastLevel.Error => "OnErrorBrush",
        _ => null
    };

    private static void ApplyTextBrush(Snackbar snackbar, string? brushKey)
    {
        foreach (DependencyProperty property in new[] { Snackbar.ForegroundProperty, Snackbar.ContentForegroundProperty })
        {
            if (brushKey is null)
            {
                // The control style gives the colors of a level without a fill of its own.
                snackbar.ClearValue(property);
            }
            else
            {
                snackbar.SetResourceReference(property, brushKey);
            }
        }
    }

    private static SymbolIcon ToLevelIcon(ToastLevel level) => level switch
    {
        ToastLevel.Success => new SymbolIcon(SymbolRegular.CheckmarkCircle24),
        ToastLevel.Warning => new SymbolIcon(SymbolRegular.Warning24),
        ToastLevel.Error => new SymbolIcon(SymbolRegular.ErrorCircle24),
        _ => new SymbolIcon(SymbolRegular.Info24)
    };
}

/// <summary>
/// Interface for toast notification service.
/// </summary>
public interface IToastService
{
    /// <summary>
    /// Shows a toast notification.
    /// </summary>
    void Show(string message, ToastLevel level = ToastLevel.Info, int durationMs = 3000);

    /// <summary>
    /// Shows a toast with an action button.
    /// </summary>
    void ShowWithAction(string message, string actionText, Action action, ToastLevel level = ToastLevel.Info);

    /// <summary>
    /// Shows a success toast.
    /// </summary>
    void ShowSuccess(string message);

    /// <summary>
    /// Shows an error toast.
    /// </summary>
    void ShowError(string message);

    /// <summary>
    /// Shows a warning toast.
    /// </summary>
    void ShowWarning(string message);

    /// <summary>
    /// Shows an info toast.
    /// </summary>
    void ShowInfo(string message);
}
