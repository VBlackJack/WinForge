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

using System.IO;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using Xunit;

namespace WinForge.GUI.Tests;

/// <summary>
/// The service runs real PowerShell against a stand-in engine module: no task is touched.
/// </summary>
public sealed class ScheduledDeploymentBridgeTests
{
    private const string Untrusted = "Untrusted folder: C:\\ProgramData\\Zoé";
    private const string Running = "The scheduled deployment 0a1b2c3d is running.";

    private const string Engine = """
        function Get-ScheduledDeployment {
            Write-Host 'Reading tasks'
            [pscustomobject]@{
                Id = '0a1b2c3d'; ProfileName = 'Zoé'; ScheduledTime = [datetime]'2027-01-01T09:00:00'
                TriggerType = 'Daily'; Status = 'Pending'; CreatedBy = 'me'; CreatedAt = [datetime]'2026-01-01'
                LastRunTime = $null; LastRunResult = $null; NeedsRecreation = $true; Options = @{}
            }
        }
        function New-ScheduledDeployment {
            param($ProfileName, $ProfileDirectories, $ScheduledTime, $TriggerType, $DaysOfWeek)
            Write-Host 'Copying the engine'
            throw [System.UnauthorizedAccessException]::new('Untrusted folder: C:\ProgramData\Zoé')
        }
        function Remove-ScheduledDeployment {
            param($Id, [switch]$Force)
            Write-Host 'Removing'
            throw [System.InvalidOperationException]::new("The scheduled deployment $Id is running.")
        }
        function Start-ScheduledDeployment {
            param($Id)
            Write-Host "Scheduled deployment started: $Id"
        }
        """;

    [Fact]
    public async Task Listing_ReadsTheAnswerDespiteProgressText()
    {
        using TestWorkspace workspace = new TestWorkspace();

        IReadOnlyList<ScheduledDeploymentModel> listed = await Service(workspace).GetScheduledDeploymentsAsync();

        ScheduledDeploymentModel schedule = Assert.Single(listed);
        Assert.Equal("Zoé", schedule.ProfileName);
        Assert.True(schedule.NeedsRecreation);
        Assert.Equal(Resources.Resources.ScheduledDeployment_NeedsRecreation, schedule.RecreationNotice);
    }

    [Theory]
    [InlineData("MissingProgram", "ScheduledDeployment_MissingPowerShell")]
    [InlineData("Unprotected", "ScheduledDeployment_NeedsRecreation")]
    [InlineData("", "ScheduledDeployment_NeedsRecreation")]
    public async Task Listing_SaysWhyAScheduleHasToBeCreatedAgain(string reason, string notice)
    {
        using TestWorkspace workspace = new TestWorkspace();
        string engine = Engine.Replace(
            "NeedsRecreation = $true;", $"NeedsRecreation = $true; RecreationReason = '{reason}';", StringComparison.Ordinal);

        ScheduledDeploymentService service = Service(workspace);
        // The module is read at each call: this variant replaces the one the helper wrote
        File.WriteAllText(
            Path.Join(workspace.RepositoryRoot, "Modules", "ScheduledDeployment.psm1"), engine, new System.Text.UTF8Encoding(true));

        ScheduledDeploymentModel schedule = Assert.Single(await service.GetScheduledDeploymentsAsync());

        Assert.Equal(reason, schedule.RecreationReason);
        string? expected = Resources.Resources.ResourceManager.GetString(notice, Resources.Resources.Culture);
        Assert.NotNull(expected);
        Assert.Equal(expected, schedule.RecreationNotice);
    }

    [Fact]
    public async Task Creating_PassesTheRefusalOfTheEngineOn()
    {
        using TestWorkspace workspace = new TestWorkspace();

        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => Service(workspace).CreateScheduledDeploymentAsync(
                "Base", new DateTime(2027, 1, 1, 9, 0, 0), ScheduledTriggerType.Daily));

        Assert.Equal(Untrusted, refusal.Message);
    }

    [Fact]
    public async Task Removing_PassesTheRefusalOfTheEngineOn()
    {
        using TestWorkspace workspace = new TestWorkspace();

        InvalidOperationException refusal = await Assert.ThrowsAsync<InvalidOperationException>(
            () => Service(workspace).RemoveScheduledDeploymentAsync("0a1b2c3d"));

        Assert.Equal(Running, refusal.Message);
    }

    [Fact]
    public async Task Starting_Succeeds()
    {
        using TestWorkspace workspace = new TestWorkspace();

        await Service(workspace).StartScheduledDeploymentAsync("0a1b2c3d");
    }

    private static ScheduledDeploymentService Service(TestWorkspace workspace)
    {
        string modules = Path.Join(workspace.RepositoryRoot, "Modules");
        Directory.CreateDirectory(modules);
        File.WriteAllText(
            Path.Join(modules, "ScheduledDeployment.psm1"), Engine, new System.Text.UTF8Encoding(true));
        PowerShellExecutionService execution = new PowerShellExecutionService(
            new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]));
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge.Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Returns<string, CancellationToken>(execution.ExecutePowerShellScriptAsync);
        return new ScheduledDeploymentService(bridge.Object);
    }
}
