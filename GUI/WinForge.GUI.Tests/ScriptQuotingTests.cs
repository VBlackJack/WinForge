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
using System.Management.Automation.Language;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.ViewModels;
using Xunit;

namespace WinForge.GUI.Tests;

/// <summary>
/// A name stays one string literal in every script, whatever quotes it holds. The scripts
/// are only parsed, never run.
/// </summary>
[Collection("Messenger")]
public sealed class ScriptQuotingTests
{
    private const string Crafted = "x\u2019; $global:hit = 1; \u2019";

    [Theory]
    [InlineData('\'')]
    [InlineData('\u2018')]
    [InlineData('\u2019')]
    [InlineData('\u201A')]
    [InlineData('\u201B')]
    public void EveryQuoteCharacterStaysInsideTheLiteral(char quote)
    {
        string name = $"x{quote}; $global:hit = 1; {quote}";

        string script = $"$value = '{PowerShellValidation.EscapeSingleQuoted(name)}'";

        AssertLiteral(script, name, allowedAssignment: "$value");
    }

    [Fact]
    public async Task Scheduling_QuotesTheProfileName()
    {
        List<string> scripts = [];
        ScheduledDeploymentService service = new ScheduledDeploymentService(
            Bridge(scripts, "{\"Success\":true,\"Id\":\"1\"}").Object);

        await service.CreateScheduledDeploymentAsync(
            Crafted, new DateTime(2027, 1, 1, 9, 0, 0), ScheduledTriggerType.Daily);

        AssertLiteral(scripts.Single(), Crafted, "$deployment", "[Console]::OutputEncoding");
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task RemovingAndStarting_QuoteTheId(bool remove)
    {
        List<string> scripts = [];
        ScheduledDeploymentService service = new ScheduledDeploymentService(Bridge(scripts, string.Empty).Object);

        await (remove
            ? service.RemoveScheduledDeploymentAsync(Crafted)
            : service.StartScheduledDeploymentAsync(Crafted));

        AssertLiteral(scripts.Single(), Crafted, "[Console]::OutputEncoding");
    }

    [Fact]
    public async Task TheCatalog_QuotesPathsAndIds()
    {
        List<string> scripts = [];
        ApplicationDatabaseService service = new ApplicationDatabaseService(Bridge(scripts, string.Empty).Object);

        await service.ExportApplicationsAsync(["x\u2019; calc; \u2019"], Crafted);

        AssertLiteral(scripts.Single(), Crafted, "$appIds");
        AssertLiteral(scripts.Single(), "x\u2019; calc; \u2019", "$appIds");
    }

    [Fact]
    public async Task ThePreview_QuotesTheRootAndThePlanPath()
    {
        List<string> scripts = [];
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.Setup(x => x.RepositoryRoot).Returns(Crafted);
        paths.Setup(x => x.GetUserDataPath(It.IsAny<string[]>())).Returns(Crafted + ".json");
        AppsViewModel viewModel = AppsListHonestyTests.PreviewPage(Bridge(scripts, string.Empty).Object, paths.Object);
        await viewModel.InitializeAsync();
        foreach (ApplicationModel shown in viewModel.FilteredApplications)
        {
            shown.IsSelected = true;
        }


        await viewModel.PreviewSelectedCommand.ExecuteAsync(null);

        string[] allowed = ["$ErrorActionPreference", "$ids", "$applications", "$plan"];
        AssertLiteral(scripts.Single(), Crafted + ".json", allowed);
        AssertLiteral(scripts.Single(), Crafted + "/Modules/ApplicationDatabase.psm1", allowed);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TheBridge_QuotesTheRepositoryFolder(bool runScriptFile)
    {
        using TestWorkspace workspace = new TestWorkspace();
        string root = Path.Join(workspace.RootPath, Crafted.Replace(":", string.Empty, StringComparison.Ordinal));
        Directory.CreateDirectory(root);
        string file = Path.Join(root, "run.ps1");
        File.WriteAllText(file, string.Empty);
        List<string> scripts = [];
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.Setup(x => x.GetSafeRepositoryRoot()).Returns(root);
        paths.Setup(x => x.GetPath(It.IsAny<string[]>())).Returns(file);
        PowerShellBridgeFacade bridge = new PowerShellBridgeFacade(
            paths.Object,
            Execution(scripts).Object,
            new Mock<IVersionService>().Object,
            new Mock<IProfileManagementService>().Object,
            new Mock<IApplicationManagementService>().Object,
            new Mock<ISystemInfoService>().Object,
            new Mock<IPrerequisitesService>().Object,
            new Mock<IApplicationDetectionService>().Object);

        await (runScriptFile ? bridge.ExecuteScriptAsync("run.ps1") : bridge.ExecuteCommandAsync("Get-Date"));

        string expected = (runScriptFile ? file : root).Replace("\\", "/", StringComparison.Ordinal);
        AssertLiteral(scripts.Single(), expected);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ApplicationQueries_QuoteTheModulePaths(bool updateCache)
    {
        List<string> scripts = [];
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.Setup(x => x.GetPathForPowerShell(It.IsAny<string[]>())).Returns(Crafted);
        Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
        ApplicationManagementServiceImpl service = new ApplicationManagementServiceImpl(
            paths.Object,
            Execution(scripts).Object,
            cache.Object,
            new Mock<IApplicationDetectionService>().Object,
            new Mock<IApplicationLauncher>().Object);

        if (updateCache)
        {
            await service.InvalidateUpdateCacheAsync();
        }
        else
        {
            await service.GetBatchApplicationStatusAsync([new ApplicationModel { AppId = "Acme" }]);
        }

        AssertLiteral(
            scripts.Single(), Crafted,
            "$ErrorActionPreference", "$appIds", "$apps", "$app", "$results");
    }

    [Fact]
    public async Task ThePrerequisites_QuoteTheModulePaths()
    {
        List<string> scripts = [];
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.Setup(x => x.GetPathForPowerShell(It.IsAny<string[]>())).Returns(Crafted);
        Mock<IPowerShellExecutionService> execution = new Mock<IPowerShellExecutionService>();
        execution.Setup(x => x.ExecutePowerShellWithStreamingAsync(
                It.IsAny<string>(), It.IsAny<Action<string>?>(), It.IsAny<CancellationToken>()))
            .Callback<string, Action<string>?, CancellationToken>((script, _, _) => scripts.Add(script))
            .ReturnsAsync((false, "stopped"));
        PrerequisitesServiceImpl service = new PrerequisitesServiceImpl(
            paths.Object,
            execution.Object,
            new Mock<IVersionService>().Object,
            new Mock<ISystemInfoService>().Object,
            new MockAppSettingsService());

        await service.InstallPrerequisitesAsync();

        AssertLiteral(
            scripts.Single(), Crafted,
            "$ErrorActionPreference", "$utf8NoBom", "[Console]::OutputEncoding",
            "[Console]::InputEncoding", "$OutputEncoding", "$result", "$summary", "$failureText");
    }

    private static Mock<IPowerShellBridge> Bridge(List<string> scripts, string answer)
    {
        Mock<IPowerShellBridge> bridge = new Mock<IPowerShellBridge>();
        bridge.Setup(x => x.RepositoryRoot).Returns(Crafted);
        bridge.Setup(x => x.GetAllApplicationsAsync())
            .ReturnsAsync([new ApplicationModel { AppId = "Acme", Name = "Acme", Category = "Tools" }]);
        bridge.Setup(x => x.GetAvailableProfilesAsync()).ReturnsAsync([]);
        bridge.Setup(x => x.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => scripts.Add(script))
            .ReturnsAsync(answer);
        return bridge;
    }

    private static Mock<IPowerShellExecutionService> Execution(List<string> scripts)
    {
        Mock<IPowerShellExecutionService> execution = new Mock<IPowerShellExecutionService>();
        execution.Setup(x => x.ExecutePowerShellScriptAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((script, _) => scripts.Add(script))
            .ReturnsAsync(string.Empty);
        return execution;
    }

    private static void AssertLiteral(string script, string value, string allowedAssignment) =>
        AssertLiteral(script, value, [allowedAssignment]);

    /// <summary>
    /// The script parses, holds the value as one literal, and assigns only what it should.
    /// </summary>
    private static void AssertLiteral(string script, string value, params string[] allowedAssignments)
    {
        ScriptBlockAst ast = Parser.ParseInput(script, out _, out ParseError[] errors);

        Assert.Empty(errors);
        Assert.Contains(
            ast.FindAll(node => node is StringConstantExpressionAst, true).Cast<StringConstantExpressionAst>(),
            literal => literal.Value == value);
        Assert.All(
            ast.FindAll(node => node is AssignmentStatementAst, true).Cast<AssignmentStatementAst>(),
            assignment => Assert.DoesNotContain("hit", assignment.Left.Extent.Text, StringComparison.Ordinal));
    }
}
