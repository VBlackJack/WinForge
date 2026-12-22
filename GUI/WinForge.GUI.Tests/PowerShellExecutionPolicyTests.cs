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
using System.Text.RegularExpressions;
using Moq;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// A release extracted from a downloaded ZIP carries a mark of the web, under which the
/// GUI could not import its own modules.
/// </summary>
public class PowerShellExecutionPolicyTests
{
    private const string ModuleContent = "function Get-Probe { 'probe' }";
    private const string ZoneIdentifierStream = ":Zone.Identifier";
    private const string InternetZoneContent = "[ZoneTransfer]\r\nZoneId=3\r\n";

    [Fact]
    public async Task ExecuteScript_ImportsModuleCarryingMarkOfTheWeb()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string modulePath = WriteProbeModule(workspace);
        File.WriteAllText(modulePath + ZoneIdentifierStream, InternetZoneContent);

        string output = await CreateService().ExecutePowerShellScriptAsync(
            $"Import-Module '{modulePath}' -ErrorAction Stop\nGet-Probe");

        Assert.Contains("probe", output);
    }

    [Fact]
    public async Task ExecuteScript_PolicyRefusal_ThrowsLocalizedMessage()
    {
        using TestWorkspace workspace = new TestWorkspace();
        string modulePath = WriteProbeModule(workspace);
        string script = "Set-ExecutionPolicy -Scope Process -ExecutionPolicy Restricted -Force\n"
            + PowerShellExecutionPolicy.ReportIfBlocked($"Import-Module '{modulePath}' -ErrorAction Stop");

        InvalidOperationException exception = await Assert.ThrowsAsync<InvalidOperationException>(
            () => CreateService().ExecutePowerShellScriptAsync(script));

        Assert.Equal(Resources.Resources.PowerShell_ExecutionPolicyBlocked, exception.Message);
    }

    [Fact]
    public async Task ExecuteCommand_PolicyRefusal_ThrowsLocalizedMessage()
    {
        // PowerShell 7 does not print the error id on stderr, so the script must report it.
        using TestWorkspace workspace = new TestWorkspace();
        string modulePath = WriteProbeModule(workspace);
        RepositoryPathService pathService = new RepositoryPathService();
        using PowerShellBridgeFacade bridge = new PowerShellBridgeFacade(
            pathService,
            new PowerShellExecutionService(pathService),
            Mock.Of<IVersionService>(),
            Mock.Of<IProfileManagementService>(),
            Mock.Of<IApplicationManagementService>(),
            Mock.Of<ISystemInfoService>(),
            Mock.Of<IPrerequisitesService>(),
            Mock.Of<IApplicationDetectionService>());

        InvalidOperationException exception = await Assert.ThrowsAsync<InvalidOperationException>(
            () => bridge.ExecuteCommandAsync(
                "Set-ExecutionPolicy -Scope Process -ExecutionPolicy Restricted -Force\n" +
                $"Import-Module '{modulePath}' -ErrorAction Stop"));

        Assert.Equal(Resources.Resources.PowerShell_ExecutionPolicyBlocked, exception.Message);
    }

    [Fact]
    public async Task ExecuteWithStreaming_PolicyRefusal_ReturnsLocalizedMessage()
    {
        string script = $"Write-Output '___ERROR___: {PowerShellExecutionPolicy.BlockedMarker}'";

        (bool success, string errorMessage) =
            await CreateService().ExecutePowerShellWithStreamingAsync(script, outputCallback: null);

        Assert.False(success);
        Assert.Equal(Resources.Resources.PowerShell_ExecutionPolicyBlocked, errorMessage);
    }

    [Theory]
    [InlineData("    + FullyQualifiedErrorId : UnauthorizedAccess,Microsoft.PowerShell.Commands.ImportModuleCommand", true)]
    [InlineData("<S S=\"Error\">    + FullyQualifiedErrorId : UnauthorizedAccess_x000D__x000A_</S>", true)]
    [InlineData("    + FullyQualifiedErrorId : UnauthorizedAccessException,Microsoft.PowerShell.Commands.RemoveItemCommand", false)]
    [InlineData("Access to the path is denied.", false)]
    [InlineData("", false)]
    public void IsBlocked_MatchesOnlyTheExecutionPolicyErrorId(string text, bool expected)
    {
        Assert.Equal(expected, PowerShellExecutionPolicy.IsBlocked(text));
    }

    [Fact]
    public void GuiSources_PassOnlyTheSharedExecutionPolicyConstant()
    {
        string sourceRoot = new RepositoryPathService().GetPath("GUI", "WinForge.GUI");
        Regex literalPolicy = new Regex(
            @"-ExecutionPolicy\s+(?!\{PowerShellExecutionPolicy\.ProcessScopePolicy\})",
            RegexOptions.IgnoreCase);
        List<string> scanned = Directory
            .EnumerateFiles(sourceRoot, "*.cs", SearchOption.AllDirectories)
            .Select(path => Path.GetRelativePath(sourceRoot, path).Replace('\\', '/'))
            .Where(path => !path.StartsWith("bin/", StringComparison.Ordinal) &&
                           !path.StartsWith("obj/", StringComparison.Ordinal))
            .ToList();

        Assert.Contains("Services/PowerShell/PowerShellExecutionService.cs", scanned);

        List<string> offenders = scanned
            .Where(path =>
            {
                string source = File.ReadAllText(Path.Combine(sourceRoot, path));
                return source.Contains("RemoteSigned", StringComparison.OrdinalIgnoreCase) ||
                       literalPolicy.IsMatch(source);
            })
            .ToList();

        Assert.Empty(offenders);
    }

    private static PowerShellExecutionService CreateService()
        => new PowerShellExecutionService(new RepositoryPathService());

    private static string WriteProbeModule(TestWorkspace workspace)
    {
        string modulePath = Path.Combine(workspace.RootPath, "Probe.psm1");
        File.WriteAllText(modulePath, ModuleContent);
        return modulePath;
    }
}
