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

using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

[Collection("WpfApplication")]
public sealed class GuiShellTests
{
    private static SettingsViewModel CreateSettings(
        MockAppSettingsService settings,
        MockProcessLauncher? launcher = null,
        MockApplicationLifetimeService? lifetime = null,
        ICloseGuard? guard = null,
        IScheduledDeploymentService? scheduler = null)
    {
        return new SettingsViewModel(
            settings,
            new MockDeploymentHistoryService(),
            new MockPowerShellBridge(),
            applicationLifetimeService: lifetime ?? new MockApplicationLifetimeService(),
            processLauncher: launcher ?? new MockProcessLauncher(),
            scheduledDeploymentService: scheduler,
            closeGuard: guard);
    }

    [Fact]
    public void Restart_SavesThePickedLanguageFirst()
    {
        MockAppSettingsService settings = new() { SettingsToReturn = new AppSettings { LanguageCode = "en" } };
        MockProcessLauncher launcher = new();
        SettingsViewModel viewModel = CreateSettings(settings, launcher);
        viewModel.SelectedLanguage = viewModel.AvailableLanguages.First(language => language.Code == "fr");

        viewModel.RestartApplicationCommand.Execute(null);

        Assert.Equal("fr", settings.LastSavedSettings?.LanguageCode);
        Assert.Equal(SingleInstanceStartup.RestartArgument, launcher.LastStartInfo?.Arguments);
    }

    [Fact]
    public void Restart_DoesNotRestartWhenTheSaveFails()
    {
        MockProcessLauncher launcher = new();
        MockApplicationLifetimeService lifetime = new();
        SettingsViewModel viewModel = CreateSettings(
            new MockAppSettingsService { SaveShouldSucceed = false }, launcher, lifetime);

        viewModel.RestartApplicationCommand.Execute(null);

        Assert.Equal(0, launcher.StartCallCount);
        Assert.Equal(0, lifetime.RequestShutdownCallCount);
        Assert.Equal(Loc.Settings_RestartSaveFailed, viewModel.StatusMessage);
    }

    [Fact]
    public void Restart_StartsNothingWhenTheUserKeepsTheRunningOperation()
    {
        MockProcessLauncher launcher = new();
        CloseGuard guard = new((_, _) => false) { Probe = () => RunningOperation.Install };
        SettingsViewModel viewModel = CreateSettings(new MockAppSettingsService(), launcher, guard: guard);

        viewModel.RestartApplicationCommand.Execute(null);

        Assert.Equal(0, launcher.StartCallCount);
    }

    [Fact]
    public async Task Schedule_UsesTheTypedTime()
    {
        Mock<IScheduledDeploymentService> scheduler = new();
        SettingsViewModel viewModel = CreateSettings(new MockAppSettingsService(), scheduler: scheduler.Object);
        Assert.Equal(viewModel.NewScheduledTime.ToString("t", CultureInfo.CurrentCulture), viewModel.NewScheduledTimeText);

        viewModel.NewScheduledProfile = "Office";
        viewModel.NewScheduledTime = DateTime.Today.AddDays(2);
        viewModel.NewScheduledTimeText = "07:45";
        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);

        scheduler.Verify(service => service.CreateScheduledDeploymentAsync(
            "Office",
            DateTime.Today.AddDays(2).AddHours(7).AddMinutes(45),
            ScheduledTriggerType.OneTime,
            It.IsAny<CancellationToken>()));
    }

    [Theory]
    [InlineData("25:00", 2)]
    [InlineData("", 2)]
    [InlineData("10:00", -2)]
    public async Task Schedule_RefusesAnInvalidOrPastTime(string time, int dayOffset)
    {
        Mock<IScheduledDeploymentService> scheduler = new();
        SettingsViewModel viewModel = CreateSettings(new MockAppSettingsService(), scheduler: scheduler.Object);
        viewModel.NewScheduledProfile = "Office";
        viewModel.NewScheduledTime = DateTime.Today.AddDays(dayOffset);
        viewModel.NewScheduledTimeText = time;

        await viewModel.CreateScheduledDeploymentCommand.ExecuteAsync(null);

        Assert.False(string.IsNullOrEmpty(viewModel.ScheduledTimeError));
        scheduler.VerifyNoOtherCalls();
    }

    [Fact]
    public async Task DeploymentCancelDialog_HasTwoDifferentButtons()
    {
        TestDialogService dialog = new();
        dialog.QueueConfirmResult(false);
        using DeploymentViewModel viewModel = new(
            new MockDeploymentStateServiceForTests { MockIsDeploying = true }, dialog);

        await viewModel.CancelDeploymentCommand.ExecuteAsync(null);

        (string _, string _, string? confirm, string? cancel) = Assert.Single(dialog.ConfirmRequests);
        Assert.Equal(Loc.Dialog_StopOperation, confirm);
        Assert.Equal(Loc.Dialog_ContinueOperation, cancel);
        Assert.NotEqual(confirm, cancel);
    }

    private static List<ApplicationModel> Apps(params ApplicationStatus[] statuses) =>
        statuses.Select((status, index) => new ApplicationModel
        {
            AppId = "App." + index.ToString(CultureInfo.InvariantCulture),
            Name = "App " + index.ToString(CultureInfo.InvariantCulture),
            Status = status
        }).ToList();

    [Fact]
    public void EndDeployment_WritesOneHistoryEntry()
    {
        List<DeploymentHistoryEntry> written = [];
        Mock<IDeploymentHistoryService> history = new();
        history.Setup(service => service.AddEntryAsync(It.IsAny<DeploymentHistoryEntry>()))
            .Callback<DeploymentHistoryEntry>(written.Add)
            .Returns(Task.CompletedTask);
        using DeploymentStateService service = new(history.Object);
        List<ApplicationModel> apps = Apps(ApplicationStatus.Pending, ApplicationStatus.Pending);
        service.StartDeployment(apps);
        apps[0].Status = ApplicationStatus.Installed;
        apps[1].Status = ApplicationStatus.Failed;

        service.EndDeployment();
        service.EndDeployment();

        DeploymentHistoryEntry entry = Assert.Single(written);
        Assert.Equal(DeploymentResult.PartialSuccess, entry.Result);
        Assert.Equal((2, 1, 1), (entry.TotalApps, entry.SuccessfulApps, entry.FailedApps));
        Assert.Equal(Loc.History_Operation_Install, entry.ProfileName);
        Assert.Equal(
            string.Format(CultureInfo.CurrentCulture, Loc.Deployment_Result_Partial, 1),
            service.StatusMessage);
    }

    [Fact]
    public void History_ThatCannotBeWrittenDoesNotFailTheBatch()
    {
        Mock<IDeploymentHistoryService> history = new();
        history.Setup(service => service.AddEntryAsync(It.IsAny<DeploymentHistoryEntry>()))
            .ThrowsAsync(new IOException("disk full"));
        using DeploymentStateService service = new(history.Object);

        service.RecordBatch(new BatchSummary(BatchOperationKind.Uninstall, 1, 1, 0, 0, false, TimeSpan.Zero));

        history.Verify(value => value.AddEntryAsync(It.Is<DeploymentHistoryEntry>(
            entry => entry.ProfileName == Loc.History_Operation_Uninstall)), Times.Once);
    }

    [Fact]
    public void DeploymentMonitor_NeitherShowsAPlaceholderNorContradictsTheResult()
    {
        using DeploymentStateService service = new();
        using DeploymentViewModel viewModel = new(service);
        List<ApplicationModel> apps = Apps(ApplicationStatus.Pending, ApplicationStatus.Pending);
        service.StartDeployment(apps);
        // The view model is driven directly: no WPF dispatcher is involved
        viewModel.InitializeAsync();
        apps[0].Status = ApplicationStatus.Installed;

        service.EndDeployment();
        viewModel.InitializeAsync();

        // One application never ran: this is not a success
        Assert.Equal(DeploymentResultType.Cancelled, viewModel.DeploymentResult);
        Assert.Equal(Loc.Progress_Cancelled, service.StatusMessage);
        Assert.False(viewModel.ShowEmptyState);
        Assert.DoesNotContain("{0}", viewModel.PartialResultText, StringComparison.Ordinal);
    }

    [Fact]
    public void Favourites_SurviveARestart()
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        ObservableCollection<ApplicationModel> first = [];
        using (FavoritesKeeper keeper = new(new AppSettingsService(path), first))
        {
            first.Add(new ApplicationModel { AppId = "Vendor.App", Name = "App" });
            first[0].IsFavorite = true;
        }

        ObservableCollection<ApplicationModel> second = [];
        using (new FavoritesKeeper(new AppSettingsService(path), second))
        {
            second.Add(new ApplicationModel { AppId = "Vendor.App", Name = "App" });

            Assert.True(second[0].IsFavorite);
            second[0].IsFavorite = false;
            Assert.Empty(new AppSettingsService(path).LoadSettings().FavoriteApplicationIds);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task CorruptSettings_AreKeptBeforeTheNextSave(bool asynchronous)
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        await File.WriteAllTextAsync(path, "{ \"themeName\": ");
        AppSettingsService service = new(path);

        AppSettings settings = asynchronous ? await service.LoadSettingsAsync() : service.LoadSettings();
        Assert.True(service.SaveSettings(settings));

        string kept = Assert.Single(Directory.GetFiles(workspace.RootPath, "settings.corrupt-*.json"));
        Assert.Equal(kept, service.CorruptSettingsBackupPath);
        Assert.Equal("{ \"themeName\": ", await File.ReadAllTextAsync(kept));
        Assert.Empty(Directory.GetFiles(workspace.RootPath, "*.tmp"));
    }

    [Theory]
    [InlineData(null, "fr")]
    [InlineData("{\"themeName\":\"Drakul\"}", "fr")]
    [InlineData("{\"languageCode\":\"en\"}", "en")]
    public void Language_FollowsWindowsUnlessOneWasChosen(string? content, string expected)
    {
        using TestWorkspace workspace = new();
        string path = Path.Join(workspace.RootPath, "settings.json");
        if (content is not null)
        {
            File.WriteAllText(path, content);
        }

        AppSettingsService service = new(path, CultureInfo.GetCultureInfo("fr-FR"));

        Assert.Equal(expected, service.LoadSettings().LanguageCode);
    }

    [Fact]
    public void CloseGuard_AsksOnlyOverARunningOperation()
    {
        List<string> questions = [];
        RunningOperation running = RunningOperation.None;
        CloseGuard guard = new((_, message) => { questions.Add(message); return false; }) { Probe = () => running };

        Assert.True(guard.ConfirmClose());
        running = RunningOperation.Uninstall;
        Assert.False(guard.ConfirmClose());
        Assert.Contains(Loc.Closing_Operation_Uninstall, Assert.Single(questions), StringComparison.Ordinal);
        guard.NotifySessionEnding();
        Assert.True(guard.ConfirmClose());
        Assert.Single(questions);
    }

    [Fact]
    public void SecondStart_SignalsTheFirstAndLeaves()
    {
        Mock<ISingleInstanceLock> instanceLock = new();
        instanceLock.Setup(value => value.TryAcquire(TimeSpan.Zero)).Returns(false);

        Assert.False(SingleInstanceStartup.TryEnter(instanceLock.Object, []));
        instanceLock.Verify(value => value.SignalHolder(), Times.Once);
    }

    [Fact]
    public void Restart_WaitsForTheOldProcessToRelease()
    {
        Mock<ISingleInstanceLock> instanceLock = new();
        instanceLock.Setup(value => value.TryAcquire(SingleInstanceStartup.RestartWaitTimeout)).Returns(true);

        Assert.True(SingleInstanceStartup.TryEnter(instanceLock.Object, [SingleInstanceStartup.RestartArgument]));
    }

    [Fact]
    public void InstanceLock_ExcludesASecondHolderAndCarriesTheSignal()
    {
        string name = @"Local\WinForge.Tests." + Guid.NewGuid().ToString("N");
        using SingleInstanceLock first = new(name);
        using ManualResetEventSlim activated = new();
        Assert.True(first.TryAcquire(TimeSpan.Zero));
        first.ListenForActivation(activated.Set);

        // A mutex is reentrant on its own thread: the second holder needs another one
        bool secondAcquired = true;
        Thread other = new(() =>
        {
            using SingleInstanceLock second = new(name);
            secondAcquired = SingleInstanceStartup.TryEnter(second, []);
        });
        other.Start();
        other.Join();

        Assert.False(secondAcquired);
        Assert.True(activated.Wait(TimeSpan.FromSeconds(10)));
    }

    [Fact]
    public async Task ScheduledDeployments_SurviveAnEngineThatPrints()
    {
        using TestWorkspace workspace = new();
        string modules = Path.Join(workspace.RepositoryRoot, "Modules");
        Directory.CreateDirectory(modules);
        await File.WriteAllTextAsync(Path.Join(modules, "ScheduledDeployment.psm1"), """
            Write-Host 'module loaded'
            function New-ScheduledDeployment {
                param($ProfileName, $ProfileDirectories, $ScheduledTime, $TriggerType)
                Write-Host 'Scheduled deployment created'
                [pscustomobject]@{ Id = 'abc123' }
            }
            function Get-ScheduledDeployment {
                Write-Host 'reading'
                [pscustomobject]@{ Id = 'abc123'; ProfileName = 'Office'; ScheduledTime = Get-Date; TriggerType = 'OneTime'
                    Status = 'Pending'; CreatedBy = 'x'; CreatedAt = Get-Date; LastRunTime = $null; LastRunResult = $null
                    NeedsRecreation = $true }
            }
            """);
        Mock<IPowerShellBridge> bridge = new();
        bridge.SetupGet(value => value.RepositoryRoot).Returns(workspace.RepositoryRoot);
        bridge.Setup(value => value.ExecuteCommandAsync(It.IsAny<string>(), It.IsAny<CancellationToken>()))
            .Returns<string, CancellationToken>((script, _) => RunWindowsPowerShellAsync(script));
        Mock<IRepositoryPathService> paths = new();
        paths.SetupGet(value => value.UserProfilesDirectory).Returns(workspace.UserProfilesDirectory);
        paths.SetupGet(value => value.DefaultProfilesDirectory).Returns(workspace.UserProfilesDirectory);
        ScheduledDeploymentService service = new(bridge.Object, paths.Object);

        string? id = await service.CreateScheduledDeploymentAsync(
            "Office", DateTime.Now.AddDays(1), ScheduledTriggerType.OneTime);
        ScheduledDeploymentModel listed = Assert.Single(await service.GetScheduledDeploymentsAsync());

        Assert.Equal("abc123", id);
        Assert.True(listed.NeedsRecreation);
        Assert.Equal(Loc.ScheduledDeployment_NeedsRecreation, listed.RecreationNotice);
    }

    private static async Task<string> RunWindowsPowerShellAsync(string script)
    {
        ProcessStartInfo startInfo = new("powershell.exe")
        {
            RedirectStandardOutput = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };
        startInfo.ArgumentList.Add("-NoProfile");
        startInfo.ArgumentList.Add("-ExecutionPolicy");
        startInfo.ArgumentList.Add("Bypass");
        startInfo.ArgumentList.Add("-EncodedCommand");
        startInfo.ArgumentList.Add(Convert.ToBase64String(Encoding.Unicode.GetBytes(script)));
        // A module path inherited from PowerShell 7 breaks Windows PowerShell
        startInfo.Environment.Remove("PSModulePath");
        using Process process = Process.Start(startInfo)!;
        string output = await process.StandardOutput.ReadToEndAsync();
        await process.WaitForExitAsync();
        return output.Trim();
    }

    [Theory]
    [InlineData("unins000", "Tool", true)]
    [InlineData("Uninstall Tool", "Tool", true)]
    [InlineData("ToolUpdater", "Tool", true)]
    [InlineData("Tool", "Tool", false)]
    [InlineData("Patch My Updates", "Patch My Updates", false)]
    public void Launcher_RefusesUninstallersAndUpdaters(string candidate, string application, bool excluded)
    {
        Assert.Equal(excluded, ApplicationLauncher.IsExcludedCandidate(candidate, application));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Launcher_StartsOnlyThroughTheDesktopShell(bool hasShell)
    {
        using TestWorkspace workspace = new();
        string executable = Path.Join(workspace.RootPath, "Tool, one.exe");
        await File.WriteAllTextAsync(executable, string.Empty);
        using JsonDocument data = JsonDocument.Parse(
            JsonSerializer.Serialize(new Dictionary<string, string> { ["Executable"] = executable }));
        JsonElement element = data.RootElement;
        Mock<IApplicationCacheService> cache = new();
        cache.Setup(value => value.TryGetApplicationData("Vendor.Tool", out element)).Returns(true);
        MockProcessLauncher processes = new();
        ApplicationLauncher launcher = new(cache.Object, processes, () => hasShell);
        // A name that matches nothing on this machine, so that no later strategy finds anything
        ApplicationModel app = new() { AppId = "Vendor.Tool", Name = "zq" + Guid.NewGuid().ToString("N") };

        bool launched = await launcher.LaunchApplicationAsync(app);

        if (hasShell)
        {
            Assert.True(launched);
            Assert.EndsWith("explorer.exe", processes.LastStartInfo!.FileName, StringComparison.OrdinalIgnoreCase);
            Assert.Equal($"\"{executable}\"", processes.LastStartInfo.Arguments);
        }
        else
        {
            Assert.Equal(0, processes.StartCallCount);
        }
    }
}
