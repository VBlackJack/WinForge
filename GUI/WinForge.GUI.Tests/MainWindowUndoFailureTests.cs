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

using Microsoft.Extensions.DependencyInjection;
using WinForge.GUI.Services;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

[Collection("WpfApplication")]
public class MainWindowUndoFailureTests
{
    [Fact]
    public void UndoAndRedo_ThatFail_SayWhichActionFailed()
        // The catalogue view model reaches Application.Current when the undo stack changes.
        => WpfApplicationScope.RunOnStaThread(() =>
    {
        using WpfApplicationScope scope = WpfApplicationScope.Create();
        using UndoService undoService = new UndoService();
        TestToastService toasts = new TestToastService();
        using ServiceProvider provider = new ServiceCollection()
            .AddWinForgeServices()
            .AddSingleton<IUndoService>(undoService)
            .AddSingleton<IToastService>(toasts)
            .BuildServiceProvider();
        MainWindowViewModel viewModel = provider.GetRequiredService<MainWindowViewModel>();
        bool undoFails = true;
        undoService.RecordAction(new UndoableAction
        {
            Description = "Edit Tool",
            UndoAction = () => undoFails
                ? Task.FromException(new InvalidOperationException("locked"))
                : Task.CompletedTask,
            DoAction = () => Task.FromException(new InvalidOperationException("locked"))
        });

        viewModel.UndoCommand.ExecuteAsync(null).GetAwaiter().GetResult();

        Assert.Equal(
            (string.Format(Loc.Undo_UndoFailed, "Edit Tool"), ToastLevel.Error),
            Assert.Single(toasts.Toasts));

        undoFails = false;
        viewModel.UndoCommand.ExecuteAsync(null).GetAwaiter().GetResult();
        toasts.Toasts.Clear();
        viewModel.RedoCommand.ExecuteAsync(null).GetAwaiter().GetResult();

        Assert.Equal(
            (string.Format(Loc.Undo_RedoFailed, "Edit Tool"), ToastLevel.Error),
            Assert.Single(toasts.Toasts));
    });
}
