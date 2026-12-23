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

using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Xml.Linq;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Xunit;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// Only the PowerShell 7 of Program Files counts: what is started, shown and logged.
/// Some of these tests change PSModulePath of the process.
/// </summary>
[Collection("ChocolateyRoot")]
public sealed class PowerShell7RuleTests
{
    private const string AccentedName = "L'éditeur à côté";

    [Theory]
    [InlineData("7.5")]
    [InlineData("7-preview")]
    [InlineData("70")]
    public void Resolve_AnotherFolderThan7_IsNotTaken(string folder)
    {
        using TestWorkspace workspace = new();
        CreateFile(workspace.RootPath, "PowerShell", folder, "pwsh.exe");
        string system = Path.Join(workspace.RootPath, "System32");

        Assert.Equal(
            Path.Join(system, "WindowsPowerShell", "v1.0", "powershell.exe"),
            PowerShellHost.Resolve(workspace.RootPath, system));
    }

    [Fact]
    public void ExecutionService_LooksAgainAtEachStart_AndSaysEachNewAnswerOnce()
    {
        using TestWorkspace workspace = new();
        List<string> lines = [];
        PowerShellExecutionService service = CreateService(workspace.RootPath, Path.Join(workspace.RootPath, "user"), lines);
        string windows = PowerShellHost.WindowsPowerShellPath;
        string expected = Path.Join(workspace.RootPath, "PowerShell", "7", "pwsh.exe");

        Assert.Equal(windows, service.GetPowerShellPath(), ignoreCase: true);
        Assert.Equal(windows, service.GetPowerShellPath(), ignoreCase: true);
        string absent = Assert.Single(lines);
        Assert.Contains(windows, absent, StringComparison.OrdinalIgnoreCase);
        Assert.Contains(expected, absent, StringComparison.Ordinal);
        Assert.DoesNotContain("package", absent, StringComparison.Ordinal);

        CopyVersionedFile(expected);
        Assert.Equal(expected, service.GetPowerShellPath());
        Assert.Equal(expected, service.GetPowerShellPath());
        Assert.Equal(2, lines.Count);
        Assert.Contains(expected, lines[1], StringComparison.Ordinal);
        Assert.Contains(PowerShellHost.ReadPowerShell7Version(expected), lines[1], StringComparison.Ordinal);

        File.Delete(expected);
        Assert.Equal(windows, service.GetPowerShellPath(), ignoreCase: true);
        Assert.Equal(3, lines.Count);
    }

    [Fact]
    public void ExecutionService_SaysThatThePackageIsPresentAndNotStarted()
    {
        using TestWorkspace workspace = new();
        string user = Path.Join(workspace.RootPath, "user");
        string alias = CreateFile(user, "Microsoft", "WindowsApps", "pwsh.exe");
        List<string> lines = [];
        PowerShellExecutionService service = CreateService(workspace.RootPath, user, lines);

        Assert.Equal(PowerShellHost.WindowsPowerShellPath, service.GetPowerShellPath(), ignoreCase: true);

        string line = Assert.Single(lines);
        Assert.Contains("installed as a package is present and is not started", line, StringComparison.Ordinal);
        Assert.DoesNotContain(alias, line, StringComparison.OrdinalIgnoreCase);
    }

    [Theory]
    [InlineData("7.6.11 SHA: 92361602+92361602", "PowerShell 7.6.11")]
    [InlineData(null, "PowerShell 7")]
    public void Version_IsWordedAsPowerShellSaysIt(string? productVersion, string expected) =>
        Assert.Equal(expected, PowerShellHost.FormatPowerShell7Version(productVersion));

    [Fact]
    public async Task Prerequisites_ReadPowerShell7FromItsFile_AndStartNothingForIt()
    {
        using TestWorkspace workspace = new();
        string file = Path.Join(workspace.RootPath, "PowerShell", "7", "pwsh.exe");
        CopyVersionedFile(file);

        (PrerequisitesStatus status, string script) = await CheckPrerequisitesAsync(workspace.RootPath);

        Assert.True(status.PowerShell7Installed);
        string version = FileVersionInfo.GetVersionInfo(file).ProductVersion!.Split(' ')[0];
        Assert.Equal("PowerShell " + version, status.PowerShellVersion);
        Assert.DoesNotContain("pwsh", script, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task Prerequisites_WithoutTheFile_SayPowerShell7IsNotInstalled()
    {
        using TestWorkspace workspace = new();

        // The script answers as a PowerShell 7 found by name would
        (PrerequisitesStatus status, _) = await CheckPrerequisitesAsync(workspace.RootPath);

        Assert.False(status.CheckFailed);
        Assert.False(status.PowerShell7Installed);
        Assert.Equal("Not installed", status.PowerShellVersion);
    }

    [Theory]
    [InlineData(false, false, true)]
    [InlineData(false, true, false)]
    [InlineData(true, false, false)]
    public async Task PrerequisitesPage_ShowsTheTextOnlyWithoutPowerShell7(bool checkFailed, bool installed, bool shown)
    {
        Mock<IPowerShellBridge> bridge = new();
        bridge.Setup(x => x.CheckPrerequisitesAsync())
            .ReturnsAsync(new PrerequisitesStatus { CheckFailed = checkFailed, PowerShell7Installed = installed });
        PrerequisitesViewModel viewModel = new(bridge.Object, Mock.Of<IDialogService>());
        List<string?> changed = [];
        viewModel.PropertyChanged += (_, e) => changed.Add(e.PropertyName);

        Assert.False(viewModel.IsPowerShell7Missing);
        await viewModel.CheckPrerequisitesCommand.ExecuteAsync(null);

        Assert.Equal(shown, viewModel.IsPowerShell7Missing);
        Assert.Contains(nameof(PrerequisitesViewModel.IsPowerShell7Missing), changed);
    }

    [Fact]
    public void PrerequisitesView_AnnouncesTheTextUnderTheLine()
    {
        XDocument view = XDocument.Load(RepositoryPathHelper.FindFile("GUI", "WinForge.GUI", "Views", "PrerequisitesView.xaml"));

        XElement text = Assert.Single(view.Descendants(), element =>
            element.Attribute("Text")?.Value == "{loc:Loc Prerequisites_PowerShell7Missing}");

        Assert.Equal("Polite", text.Attribute("AutomationProperties.LiveSetting")?.Value);
        Assert.StartsWith("{Binding IsPowerShell7Missing,", text.Attribute("Visibility")?.Value, StringComparison.Ordinal);
        // No other element of the card shares its row
        Assert.Single(text.Parent!.Elements(), element => element.Attribute("Grid.Row")?.Value == text.Attribute("Grid.Row")!.Value);
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void TextWithoutPowerShell7_NamesTheButtonAsItIsWritten(string language)
    {
        CultureInfo culture = CultureInfo.GetCultureInfo(language);
        string text = Loc.ResourceManager.GetString("Prerequisites_PowerShell7Missing", culture)!;

        Assert.Contains(Loc.ResourceManager.GetString("Prerequisites_InstallAll", culture)!, text, StringComparison.Ordinal);
        Assert.Equal(language == "fr", text.Contains("Windows PowerShell. Les", StringComparison.Ordinal));
    }

    [Fact]
    public Task Installation_RunsInWindowsPowerShell_AndGivesItsResultBack() => Installation_RunsInTheRealPowerShell_AndGivesItsResultBack(5);

    [PowerShell7Fact]
    public Task Installation_RunsInTheRealPowerShell7_AndGivesItsResultBack() => Installation_RunsInTheRealPowerShell_AndGivesItsResultBack(7);

    private async Task Installation_RunsInTheRealPowerShell_AndGivesItsResultBack(int major)
    {
        string host = RealPowerShell(major);
        using TestWorkspace workspace = new();
        CreateStandInModules(workspace.RepositoryRoot);
        Mock<IRepositoryPathService> paths = new();
        paths.Setup(x => x.GetPathForPowerShell(It.IsAny<string[]>()))
            .Returns((string[] parts) => Path.Join(workspace.RepositoryRoot, Path.Join(parts)));
        paths.Setup(x => x.GetSafeRepositoryRoot()).Returns(workspace.RepositoryRoot);
        Mock<IPowerShellExecutionService> execution = new();
        execution.Setup(x => x.GetPowerShellPath()).Returns(host);
        execution.SetupGet(x => x.InstallationTimeoutMs).Returns(120000);
        ApplicationManagementServiceImpl service = new(
            paths.Object, execution.Object, Mock.Of<IApplicationCacheService>(),
            Mock.Of<IApplicationDetectionService>(), Mock.Of<IApplicationLauncher>());
        ApplicationModel application = new()
        {
            AppId = "StandIn",
            Name = AccentedName,
            FrozenDefinitionJson = System.Text.Json.JsonSerializer.Serialize(new { Name = AccentedName })
        };

        InstallResult result = await WithoutInheritedModulePath(() =>
            service.InstallApplicationAsync(application, isDryRun: false));

        Assert.True(result.Success, result.Message + Environment.NewLine + result.Logs);
        Assert.Equal($"{major}:{AccentedName}", result.Message);
        Assert.Equal("1.2.3", result.InstalledVersion);
    }

    [Fact]
    public Task Script_RunsInWindowsPowerShell_AndGivesItsResultBack() => Script_RunsInTheRealPowerShell_AndGivesItsResultBack(5);

    [PowerShell7Fact]
    public Task Script_RunsInTheRealPowerShell7_AndGivesItsResultBack() => Script_RunsInTheRealPowerShell_AndGivesItsResultBack(7);

    private async Task Script_RunsInTheRealPowerShell_AndGivesItsResultBack(int major)
    {
        string host = RealPowerShell(major);
        using TestWorkspace workspace = new();
        string programFiles = major == 7
            ? Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
            : workspace.RootPath;
        PowerShellExecutionService service = CreateService(programFiles, workspace.RootPath, []);
        Assert.Equal(host, service.GetPowerShellPath(), ignoreCase: true);

        string output = await WithoutInheritedModulePath(() => service.ExecutePowerShellScriptAsync(
            "\"$($PSVersionTable.PSVersion.Major):" + AccentedName + "\""));

        Assert.Equal($"{major}:{AccentedName}", output.Trim());
    }

    [PowerShell7Fact]
    public void Version_OfTheInstalledPowerShell7_IsTheOneItPrints()
    {
        string host = RealPowerShell(7);

        using Process process = Process.Start(new ProcessStartInfo(host, "--version")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true
        })!;
        string printed = process.StandardOutput.ReadToEnd().Trim();
        process.WaitForExit();

        Assert.Equal(printed, PowerShellHost.ReadPowerShell7Version(host));
    }

    private static string RealPowerShell(int major) => major == 5
        ? PowerShellHost.WindowsPowerShellPath
        : PowerShellHost.GetPowerShell7Path(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles));

    // A PowerShell 7 parent leaves module folders that Windows PowerShell cannot load
    private static async Task<T> WithoutInheritedModulePath<T>(Func<Task<T>> action)
    {
        string? former = Environment.GetEnvironmentVariable("PSModulePath");
        try
        {
            Environment.SetEnvironmentVariable("PSModulePath", null);
            return await action();
        }
        finally
        {
            Environment.SetEnvironmentVariable("PSModulePath", former);
        }
    }

    private static void CreateStandInModules(string root)
    {
        void Module(string folder, string name, string content)
        {
            string path = CreateFile(root, folder, name + ".psm1");
            File.WriteAllText(path, content);
        }

        Module("Core", "Core", string.Empty);
        Module("Modules", "ApplicationDatabase", "function Get-ApplicationById { param($AppId) $null }");
        Module("Modules", "InstallationEngine", string.Empty);
        Module("Modules", "InstallationOrchestrator", """
            function Install-Application {
                param($Application, [switch]$ForceUpdate)
                @{ Success = $true; Message = "$($PSVersionTable.PSVersion.Major):$($Application.Name)"; Method = 'Winget'; AlreadyInstalled = $false }
            }
            """);
        Module("Modules", "ApplicationDetection", """
            function Clear-RegistryAppsCache { }
            function Get-ApplicationsInstallationStatus {
                param($Applications, [switch]$Refresh)
                @{ $Applications[0].AppId = @{ Version = '1.2.3' } }
            }
            """);
    }

    private static async Task<(PrerequisitesStatus Status, string Script)> CheckPrerequisitesAsync(string programFiles)
    {
        string script = string.Empty;
        Mock<IPowerShellExecutionService> execution = new();
        execution.Setup(x => x.ExecutePowerShellScriptAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Callback<string, CancellationToken>((text, _) => script = text)
            .ReturnsAsync("""{"PowerShell7Installed":true,"PowerShellVersion":"PowerShell 7.0.0"}""");
        PrerequisitesServiceImpl service = new(
            new RepositoryPathService(), execution.Object, Mock.Of<IVersionService>(),
            Mock.Of<ISystemInfoService>(), Mock.Of<IAppSettingsService>())
        {
            ProgramFilesDirectory = programFiles
        };

        return (await service.CheckPrerequisitesAsync(), script);
    }

    private static PowerShellExecutionService CreateService(string programFiles, string localApplicationData, List<string> lines)
    {
        Mock<ILoggingService> logger = new();
        logger.Setup(x => x.LogInfo(It.IsAny<string>(), It.IsAny<string?>()))
            .Callback<string, string?>((message, _) => lines.Add(message));
        Mock<ILoggerFactory> factory = new();
        factory.Setup(x => x.CreateLogger<PowerShellExecutionService>()).Returns(logger.Object);

        return new PowerShellExecutionService(new RepositoryPathService(), factory.Object)
        {
            ProgramFilesDirectory = programFiles,
            LocalApplicationDataDirectory = localApplicationData
        };
    }

    // A file with version information, in the place of pwsh.exe
    private static void CopyVersionedFile(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.Copy(typeof(PowerShellHost).Assembly.Location, path);
    }

    private static string CreateFile(string root, params string[] parts)
    {
        string path = Path.Join(root, Path.Join(parts));
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, string.Empty);
        return path;
    }
}

/// <summary>
/// A test that starts the PowerShell 7 of Program Files.
/// </summary>
public sealed class PowerShell7FactAttribute : FactAttribute
{
    public PowerShell7FactAttribute()
    {
        if (PowerShellHost.FindPowerShell7(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)) is null)
        {
            Skip = "No PowerShell 7 in Program Files.";
        }
    }
}
