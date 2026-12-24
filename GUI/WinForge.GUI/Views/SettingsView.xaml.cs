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
using System.ComponentModel;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Threading;

namespace WinForge.GUI.Views;

/// <summary>
/// Code-behind for the Settings view.
/// </summary>
public partial class SettingsView : UserControl
{
    private bool _restoreScheduleFocus;

    public SettingsView()
    {
        InitializeComponent();
        DataContextChanged += OnDataContextChanged;
        // The page is cached: its last result would still be there at the next visit
        Unloaded += (_, _) => ForgetLastResult();
    }

    private void OnDataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (e.OldValue is INotifyPropertyChanged previous)
        {
            previous.PropertyChanged -= OnViewModelPropertyChanged;
        }

        if (e.NewValue is INotifyPropertyChanged current)
        {
            current.PropertyChanged += OnViewModelPropertyChanged;
        }
    }

    // A command disables its buttons and reloads the list: the keyboard would be left nowhere
    private void OnViewModelPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(ViewModels.SettingsViewModel.IsScheduleActionRunning)
            || sender is not ViewModels.SettingsViewModel viewModel)
        {
            return;
        }

        if (viewModel.IsScheduleActionRunning)
        {
            _restoreScheduleFocus = ScheduleList.IsKeyboardFocusWithin || ScheduleActions.IsKeyboardFocusWithin;
        }
        else if (_restoreScheduleFocus)
        {
            _restoreScheduleFocus = false;
            // Once the buttons are enabled again and the rows of the new list exist
            _ = Dispatcher.BeginInvoke(DispatcherPriority.Background, RestoreScheduleFocus);
        }
    }

    private void RestoreScheduleFocus()
    {
        // Not taken back from a user who has moved on meanwhile
        if (Keyboard.FocusedElement is FrameworkElement focused and not Window
            && !ScheduleList.IsKeyboardFocusWithin
            && !ScheduleActions.IsKeyboardFocusWithin
            && focused.IsEnabled
            && focused.IsVisible)
        {
            return;
        }

        if (!ScheduleList.IsVisible)
        {
            _ = ScheduleRefreshButton.Focus();
            return;
        }

        ScheduleList.UpdateLayout();
        if (ScheduleList.SelectedItem is { } item
            && ScheduleList.ItemContainerGenerator.ContainerFromItem(item) is DataGridRow row
            && row.MoveFocus(new TraversalRequest(FocusNavigationDirection.First)))
        {
            return;
        }

        _ = ScheduleList.Focus();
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
