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
using WinForge.GUI.Services.Coordinators;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// An application known to be there without a version shows "Installed" in its place. That word
/// is never compared with a version.
/// </summary>
public sealed class UnknownVersionUpdateTests
{
    [Theory]
    // WinGet gives the installed version: it replaces the word, and decides.
    [InlineData("2.0", "2.0", false)]
    [InlineData("1.0", "2.0", true)]
    // It gives none either: nothing is offered.
    [InlineData("", "2.0", false)]
    [InlineData("Unknown", "2.0", false)]
    public async Task ABatchScan_NeverComparesTheWordInstalled(string listed, string newer, bool offered)
    {
        ApplicationModel app = new() { AppId = "Vendor.Tool", Name = "Tool" };
        AppScanCoordinator coordinator = Coordinator(new UpdateInfo
        {
            Id = app.AppId,
            Name = app.Name,
            CurrentVersion = listed,
            NewVersion = newer
        });

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(offered ? ApplicationStatus.UpdateAvailable : ApplicationStatus.Installed, app.Status);
        Assert.Equal(offered ? 1 : 0, result.UpdatesAvailableCount);
        Assert.Equal(listed.Any(char.IsAsciiDigit) ? listed : Loc.Status_Installed, app.CurrentVersion);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ABatchScanThatWinGetCannotAnswer_LeavesItInstalled(bool fails)
    {
        // Holds a behaviour that was already right.
        ApplicationModel app = new() { AppId = "Vendor.Tool", Name = "Tool" };
        AppScanCoordinator coordinator = Coordinator(update: null, fails);

        AppScanResult result = await coordinator.ScanAsync([app]);

        Assert.Equal(ApplicationStatus.Installed, app.Status);
        Assert.Equal(1, result.InstalledCount);
        Assert.Equal(0, result.UpdatesAvailableCount);
    }

    private static AppScanCoordinator Coordinator(UpdateInfo? update, bool fails = false)
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.Setup(x => x.GetBatchApplicationStatusAsync(It.IsAny<IReadOnlyList<ApplicationModel>>()))
            .ReturnsAsync(new Dictionary<string, BatchAppStatus>
            {
                ["Vendor.Tool"] = new(ApplicationStatus.Installed, Loc.Status_Installed)
            });
        Mock<IApplicationDetectionService> detection = new();
        if (fails)
        {
            detection.Setup(x => x.GetAvailableUpdatesAsync()).ThrowsAsync(new InvalidOperationException("offline"));
        }
        else
        {
            detection.Setup(x => x.GetAvailableUpdatesAsync()).ReturnsAsync(update is null ? [] : [update]);
        }

        return new AppScanCoordinator(bridge.Object, detection.Object, new MockAppSettingsService());
    }
}
