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

using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Tests;

/// <summary>
/// Which missing tool keeps the dashboard from going on.
/// </summary>
public class DashboardToolsTests
{
    [Theory]
    [InlineData(true, false, false)]
    [InlineData(false, true, true)]
    public async Task OnlyAMissingWinget_AsksForPrerequisites(bool winget, bool powerShell7, bool blocked)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge> { DefaultValue = DefaultValue.Mock };
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.CheckPrerequisitesAsync()).ReturnsAsync(
            new PrerequisitesStatus { WingetInstalled = winget, PowerShell7Installed = powerShell7 });
        DashboardViewModel viewModel = new DashboardViewModel(
            bridge.Object, new MockDashboardHistoryService(), new MockDashboardAppSettingsService());

        await viewModel.InitializeAsync();

        Assert.Equal(blocked, viewModel.CurrentState == DashboardState.NeedPrereqs);
        Assert.Equal(blocked ? 1 : 0, viewModel.MissingPrerequisitesCount);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task FailedCheck_DoesNotBlockAndCanBeRunAgain(bool throws)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge> { DefaultValue = DefaultValue.Mock };
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.GetAllApplicationsAsync()).ReturnsAsync([]);
        Moq.Language.ISetupSequentialResult<Task<PrerequisitesStatus>> check = bridge.SetupSequence(x => x.CheckPrerequisitesAsync());
        check = throws
            ? check.ThrowsAsync(new InvalidOperationException("no shell"))
            : check.ReturnsAsync(new PrerequisitesStatus { CheckFailed = true });
        check.ReturnsAsync(new PrerequisitesStatus { WingetInstalled = true });
        DashboardViewModel viewModel = new DashboardViewModel(
            bridge.Object, new MockDashboardHistoryService(), new MockDashboardAppSettingsService());

        await viewModel.InitializeAsync();

        Assert.True(viewModel.ArePrerequisitesUnknown);
        Assert.NotEqual(DashboardState.NeedPrereqs, viewModel.CurrentState);

        await viewModel.CheckPrerequisitesAgainCommand.ExecuteAsync(null);

        Assert.False(viewModel.ArePrerequisitesUnknown);
        Assert.True(viewModel.WingetInstalled);
    }
}
