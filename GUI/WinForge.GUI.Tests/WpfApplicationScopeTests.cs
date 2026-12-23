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
using System.Windows.Threading;
using WinForge.GUI.Tests.TestInfrastructure;

namespace WinForge.GUI.Tests;

[Collection("WpfApplication")]
public sealed class WpfApplicationScopeTests
{
    private static readonly TimeSpan ReleaseBound = TimeSpan.FromSeconds(30);

    [Fact]
    public async Task TheEndOfAScope_ReleasesTheWorkThatWaitsForItsThread()
    {
        Task? waiting = null;
        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Dispatcher dispatcher = scope.Application.Dispatcher;
            // As the log page does from another thread; nothing runs this dispatcher
            waiting = Task.Run(() => dispatcher.Invoke(static () => { }));
        });

        await Assert.ThrowsAsync<TaskCanceledException>(() => waiting!.WaitAsync(ReleaseBound));
    }

    [Fact]
    public async Task TheEndOfAScope_ThatFails_StillReleasesTheWorkThatWaits()
    {
        Task? waiting = null;
        Assert.Throws<InvalidOperationException>(() => WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = WpfApplicationScope.Create();
            Dispatcher dispatcher = scope.Application.Dispatcher;
            // Giving the resources back changes this value, so the end of the scope throws
            FailingWindow window = new FailingWindow();
            window.SetResourceReference(FrameworkElement.TagProperty, "FontSizeBody");
            window.Armed = true;
            waiting = Task.Run(() => dispatcher.Invoke(static () => { }));
        }));

        await Assert.ThrowsAsync<TaskCanceledException>(() => waiting!.WaitAsync(ReleaseBound));
    }

    private sealed class FailingWindow : Window
    {
        public bool Armed { get; set; }

        protected override void OnPropertyChanged(DependencyPropertyChangedEventArgs e)
        {
            base.OnPropertyChanged(e);
            if (Armed && e.Property == TagProperty)
            {
                throw new InvalidOperationException();
            }
        }
    }
}
