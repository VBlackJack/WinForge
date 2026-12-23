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
using System.Windows.Threading;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Views;

/// <summary>
/// Dashboard view displaying system information and version.
/// Acts as a navigation hub for deployment, maintenance, and monitoring.
/// </summary>
public partial class DashboardView : UserControl
{
    private static readonly TimeSpan LastCheckRefreshInterval = TimeSpan.FromMinutes(1);

    public DashboardView()
    {
        InitializeComponent();
        LastCheckTimer = new DispatcherTimer { Interval = LastCheckRefreshInterval };
        LastCheckTimer.Tick += (_, _) => RefreshLastCheck();
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    /// <summary>
    /// Keeps the age of the last check current while the page is on screen only.
    /// </summary>
    internal DispatcherTimer LastCheckTimer { get; }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        // The page is cached: the text is as old as the last time it was shown
        RefreshLastCheck();
        LastCheckTimer.Start();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e) => LastCheckTimer.Stop();

    private void RefreshLastCheck() => (DataContext as DashboardViewModel)?.RefreshLastScanDisplay();
}
