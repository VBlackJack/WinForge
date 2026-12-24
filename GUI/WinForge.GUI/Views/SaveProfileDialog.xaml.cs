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

namespace WinForge.GUI.Views;

/// <summary>
/// Interaction logic for SaveProfileDialog.xaml.
/// </summary>
public partial class SaveProfileDialog : UserControl
{
    public SaveProfileDialog()
    {
        InitializeComponent();
    }

    private void LiveRegion_IsVisibleChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (e.NewValue is true && sender is FrameworkElement element)
        {
            AppsView.QueueLiveRegion(element, bringIntoView: false);
        }
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        (DataContext as ViewModels.SaveProfileDialogViewModel)?.Close(false);
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        (DataContext as ViewModels.SaveProfileDialogViewModel)?.Close(true);
    }
}
