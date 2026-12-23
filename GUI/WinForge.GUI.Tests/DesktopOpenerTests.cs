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
using System.Reflection;
using Microsoft.Extensions.DependencyInjection;
using Moq;
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// Links, logs and folders are opened by the desktop of the user, without administrator rights.
/// </summary>
[Collection("WpfApplication")]
public sealed class DesktopOpenerTests : IDisposable
{
    private const string Address = "https://example.com/a%20b?x=1&y=(2),3;4";

    private readonly TestWorkspace _workspace = new TestWorkspace();
    private readonly List<ProcessStartInfo> _starts = [];
    private readonly Mock<IProcessLauncher> _launcher = new Mock<IProcessLauncher>();

    public DesktopOpenerTests()
    {
        _launcher.Setup(x => x.Start(It.IsAny<ProcessStartInfo>())).Callback<ProcessStartInfo>(_starts.Add);
    }

    public void Dispose() => _workspace.Dispose();

    private static string Explorer =>
        Path.Join(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");

    [Fact]
    public void WithTheShellOfTheUser_EverythingGoesThroughIt()
    {
        string folder = Path.Join(_workspace.RootPath, "logs, of today");
        Directory.CreateDirectory(folder);
        string log = Path.Join(folder, "a log, one.log");
        File.WriteAllText(log, "line");
        DesktopOpener opener = Opener(shell: true, sameUser: true);

        opener.OpenLink(Address);
        opener.OpenPath(folder);
        opener.OpenPath(log);

        Assert.Equal([$"\"{Address}\"", $"\"{folder}\"", $"\"{log}\""], _starts.Select(start => start.Arguments));
        Assert.All(_starts, start =>
        {
            Assert.Equal(Explorer, start.FileName);
            Assert.False(start.UseShellExecute);
        });
    }

    [Fact]
    public void WithoutAShell_NothingStarts_AndTheMessageShowsWhatToOpen()
    {
        DesktopOpener opener = Opener(shell: false, sameUser: false, anotherAccount: true);

        InvalidOperationException link = Assert.Throws<InvalidOperationException>(() => opener.OpenLink(Address));
        InvalidOperationException path = Assert.Throws<InvalidOperationException>(
            () => opener.OpenPath(_workspace.RootPath));

        Assert.Equal(Format(Loc.Open_NoDesktopShell, Address), link.Message);
        Assert.Equal(Format(Loc.Open_NoDesktopShell, _workspace.RootPath), path.Message);
        Assert.Contains(Address, link.Message, StringComparison.Ordinal);
        Assert.Empty(_starts);
    }

    [Fact]
    public void WithTheShellOfAnotherAccount_TheOwnAssociationsApply()
    {
        DesktopOpener opener = Opener(shell: true, sameUser: false, anotherAccount: true);

        opener.OpenLink(Address);
        opener.OpenPath(_workspace.RootPath);

        Assert.Equal([Address, _workspace.RootPath], _starts.Select(start => start.FileName));
        Assert.All(_starts, start =>
        {
            Assert.True(start.UseShellExecute);
            Assert.Empty(start.Arguments);
        });
    }

    [Fact]
    public void WhenTheAccountOfTheShellCannotBeTold_NothingStarts()
    {
        DesktopOpener opener = Opener(shell: true, sameUser: false);

        InvalidOperationException link = Assert.Throws<InvalidOperationException>(() => opener.OpenLink(Address));
        InvalidOperationException path = Assert.Throws<InvalidOperationException>(
            () => opener.OpenPath(_workspace.RootPath));

        Assert.Equal(Format(Loc.Open_NoDesktopShell, Address), link.Message);
        Assert.Equal(Format(Loc.Open_NoDesktopShell, _workspace.RootPath), path.Message);
        Assert.Empty(_starts);
    }

    [Theory]
    [InlineData("S-1-5-21-1", "S-1-5-21-2", true)]
    [InlineData("S-1-5-21-1", "S-1-5-21-1", false)]
    [InlineData(null, "S-1-5-21-1", false)]
    [InlineData("S-1-5-21-1", null, false)]
    public void OnlyAnAccountThatWasReadCountsAsAnother(string? shell, string? current, bool expected)
    {
        static System.Security.Principal.SecurityIdentifier? Sid(string? value) =>
            value is null ? null : new System.Security.Principal.SecurityIdentifier(value);

        Assert.Equal(expected, Services.Implementations.DesktopShell.IsAnotherAccountShell(Sid(shell), Sid(current)));
    }

    [Theory]
    [InlineData("file:///C:/Windows/notepad.exe")]
    [InlineData("ms-settings:windowsupdate")]
    [InlineData("example.com/page")]
    [InlineData(@"C:\Windows\notepad.exe")]
    public void OnlyAWebAddressIsALink(string address)
    {
        foreach (InvalidOperationException refusal in new[] { true, false }.Select(
            sameUser => Assert.Throws<InvalidOperationException>(
                () => Opener(shell: true, sameUser).OpenLink(address))))
        {
            Assert.Equal(Format(Loc.Open_AddressRefused, address), refusal.Message);
        }

        Assert.Empty(_starts);
    }

    [Fact]
    public void AQuotationMarkInAnAddressIsEncoded()
    {
        Opener(shell: true, sameUser: true).OpenLink("http://example.com/a\"b?c=\"d");

        Assert.Equal("\"http://example.com/a%22b?c=%22d\"", Assert.Single(_starts).Arguments);
    }

    [Theory]
    [InlineData("a\"quoted\".log")]
    [InlineData("missing.log")]
    public void APathThatCannotBeHandedOverIsRefused(string name)
    {
        string path = Path.Join(_workspace.RootPath, name);

        InvalidOperationException refusal = Assert.Throws<InvalidOperationException>(
            () => Opener(shell: true, sameUser: true).OpenPath(path));

        Assert.Equal(Format(Loc.Open_PathRefused, path), refusal.Message);
        Assert.Empty(_starts);
    }

    [Fact]
    public void ARelativePathIsRefused()
    {
        // It exists from the current folder, so only its form can refuse it.
        string relative = Path.GetRelativePath(Environment.CurrentDirectory, typeof(DesktopOpenerTests).Assembly.Location);
        Assert.True(File.Exists(relative));

        Assert.Throws<InvalidOperationException>(() => Opener(shell: true, sameUser: true).OpenPath(relative));

        Assert.Empty(_starts);
    }

    [Fact]
    public void OpenWebsite_GoesThroughTheService_AndShowsAFailure()
    {
        Mock<IDesktopOpener> opener = new Mock<IDesktopOpener>();
        Mock<IToastService> toast = new Mock<IToastService>();
        AppsViewModel viewModel = Apps(opener.Object, toast.Object);
        ApplicationModel app = new ApplicationModel { AppId = "Tool", Name = "Tool", OfficialUrl = Address };

        viewModel.OpenWebsiteCommand.Execute(app);
        opener.Verify(x => x.OpenLink(Address), Times.Once);
        opener.Setup(x => x.OpenLink(Address)).Throws(new InvalidOperationException("why"));
        viewModel.OpenWebsiteCommand.Execute(app);

        toast.Verify(x => x.ShowWarning(Format(Loc.Apps_Toast_OpenWebsiteFailed, "Tool", "why")), Times.Once);
    }

    [Fact]
    public void TheLogCommands_GoThroughTheService_AndShowAFailure()
    {
        Mock<IDesktopOpener> opener = new Mock<IDesktopOpener>();
        string folder = Path.Join(_workspace.RootPath, "logs");
        LogsViewModel viewModel = Logs(folder, opener.Object);
        string log = Path.Join(_workspace.RootPath, "one.log");
        File.WriteAllText(log, "line");
        LogFileEntry entry = new LogFileEntry { FullPath = log, FileName = "one.log" };

        viewModel.OpenLogFolderCommand.Execute(null);
        viewModel.ViewLogCommand.Execute(entry);

        Assert.True(Directory.Exists(folder));
        opener.Verify(x => x.OpenPath(folder), Times.Once);
        opener.Verify(x => x.OpenPath(log), Times.Once);

        opener.Setup(x => x.OpenPath(It.IsAny<string>())).Throws(new InvalidOperationException("why"));
        viewModel.OpenLogFolderCommand.Execute(null);
        Assert.Equal(Format(Loc.Logs_Error_OpenFolderFailed, "why"), viewModel.StatusMessage);
        viewModel.ViewLogCommand.Execute(entry);
        Assert.Equal(Format(Loc.Logs_Error_OpenLogFailed, "why"), viewModel.StatusMessage);
    }

    [Fact]
    public void TheSettingsCommands_GoThroughTheService_AndShowAFailure()
    {
        Mock<IDesktopOpener> opener = new Mock<IDesktopOpener>();
        Mock<IToastService> toast = new Mock<IToastService>();
        string folder = Path.Join(_workspace.RootPath, "settings-logs");
        SettingsViewModel viewModel = Settings(folder, opener.Object, toast.Object);

        viewModel.OpenLogFolderCommand.Execute(null);
        viewModel.OpenGitHubCommand.Execute(null);

        opener.Verify(x => x.OpenPath(folder), Times.Once);
        opener.Verify(x => x.OpenLink(ProjectLinks.Repository), Times.Once);

        opener.Setup(x => x.OpenLink(It.IsAny<string>())).Throws(new InvalidOperationException("why"));
        viewModel.OpenGitHubCommand.Execute(null);

        string expected = Format(Loc.Settings_OpenGitHubFailed, "why");
        Assert.Equal(expected, viewModel.StatusMessage);
        toast.Verify(x => x.ShowError(expected), Times.Once);
    }

    [Fact]
    public void TheApplication_GivesItsPagesTheRegisteredService()
    {
        using ServiceProvider provider = new ServiceCollection().AddWinForgeServices().BuildServiceProvider();

        IDesktopOpener registered = provider.GetRequiredService<IDesktopOpener>();

        Assert.IsType<DesktopOpener>(registered);
        foreach (Type page in new[] { typeof(AppsViewModel), typeof(LogsViewModel), typeof(SettingsViewModel) })
        {
            object viewModel = provider.GetRequiredService(page);
            FieldInfo field = page.GetField("_desktopOpener", BindingFlags.Instance | BindingFlags.NonPublic)!;
            Assert.Same(registered, field.GetValue(viewModel));
        }
    }

    [Fact]
    public void OnlyTwoSources_LetTheShellPickTheProgram()
    {
        string root = RepositoryPathHelper.FindDirectory("GUI", "WinForge.GUI");
        List<string> sources = Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories)
            .Select(file => Path.GetRelativePath(root, file))
            .Where(file => !file.StartsWith("obj" + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
                && !file.StartsWith("bin" + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            .ToList();

        Assert.Contains(Path.Join("Services", "Implementations", "ApplicationLauncher.cs"), sources);
        Assert.Equal(
            [Path.Join("Services", "ApplicationRestart.cs"), Path.Join("Services", "DesktopOpener.cs")],
            sources.Where(file => System.Text.RegularExpressions.Regex.IsMatch(
                    File.ReadAllText(Path.Join(root, file)), @"UseShellExecute\s*=\s*true"))
                .Order(StringComparer.OrdinalIgnoreCase));
    }

    private DesktopOpener Opener(bool shell, bool sameUser, bool anotherAccount = false) =>
        new DesktopOpener(_launcher.Object, () => shell, () => sameUser, () => anotherAccount);

    private static string Format(string format, params object[] values) =>
        string.Format(CultureInfo.CurrentCulture, format, values);

    private static AppsViewModel Apps(IDesktopOpener opener, IToastService toast)
    {
        AppsViewModel viewModel = new AppsViewModel(
            new Mock<IPowerShellBridge>().Object,
            new MockAppSettingsService(),
            new MockDeploymentStateService(),
            new TestAppScanCoordinator(),
            new TestAppInstallationCoordinator(),
            new TestAppUpdateCoordinator(),
            new TestAppUninstallCoordinator(),
            new TestPauseGate(),
            new TestDialogService(),
            toastService: toast,
            desktopOpener: opener);
        CommunityToolkit.Mvvm.Messaging.WeakReferenceMessenger.Default.UnregisterAll(viewModel);
        return viewModel;
    }

    private static LogsViewModel Logs(string folder, IDesktopOpener opener)
    {
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.SetupGet(x => x.LogsDirectory).Returns(folder);
        LogsViewModel viewModel = new LogsViewModel(
            new TestFileDialogService(), new TestDialogService(), paths.Object, desktopOpener: opener);
        // The first reading of the folder writes the status too: let it end before the commands.
        Assert.True(SpinWait.SpinUntil(
            () => viewModel.StatusMessage == Format(Loc.Logs_Status_FilesFound, 0), TimeSpan.FromSeconds(10)));
        return viewModel;
    }

    private static SettingsViewModel Settings(string folder, IDesktopOpener opener, IToastService toast)
    {
        Mock<IRepositoryPathService> paths = new Mock<IRepositoryPathService>();
        paths.SetupGet(x => x.LogsDirectory).Returns(folder);
        return new SettingsViewModel(
            new MockAppSettingsService(),
            new MockDeploymentHistoryService(),
            new MockPowerShellBridge(),
            toastService: toast,
            pathService: paths.Object,
            desktopOpener: opener);
    }
}
