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
using System.Windows.Controls;
using System.Windows.Data;

namespace WinForge.GUI.Views;

/// <summary>
/// Code-behind for the Settings view.
/// </summary>
public partial class SettingsView : UserControl
{
    public SettingsView()
    {
        InitializeComponent();
        // The page is cached: its last result would still be there at the next visit
        Unloaded += (_, _) => ForgetLastResult();
    }

    private void ScheduledTime_LostKeyboardFocus(object sender, System.Windows.Input.KeyboardFocusChangedEventArgs e) =>
        (DataContext as ViewModels.SettingsViewModel)?.CommitScheduledTime();

    private void LiveText_TargetUpdated(object sender, DataTransferEventArgs e)
    {
        if (sender is not TextBlock { Text.Length: > 0 } text)
        {
            return;
        }

        // A long message starts at its first line, wherever the previous one was left
        (text.Parent as ScrollViewer)?.ScrollToTop();
        AppsView.QueueLiveRegion(text, bringIntoView: false);
    }

    // A failed load happens before its tab is opened: the text changed while it could not be seen
    private void LiveText_IsVisibleChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (e.NewValue is true && sender is FrameworkElement element)
        {
            AppsView.QueueLiveRegion(element, bringIntoView: false);
        }
    }

    // The lists inside the tabs raise the same event: only the tab strip counts
    private void Tabs_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, sender))
        {
            ForgetLastResult();
        }
    }

    private void ForgetLastResult()
    {
        if (DataContext is ViewModels.SettingsViewModel viewModel)
        {
            viewModel.StatusMessage = null;
        }
    }
}
