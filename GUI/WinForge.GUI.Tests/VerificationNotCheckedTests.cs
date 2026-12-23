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
using System.IO;
using System.Net.Http;
using System.Text;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A source that could not be asked is neither valid nor invalid.
/// </summary>
public sealed class VerificationNotCheckedTests : IDisposable
{
    private const string WingetReason = "winget reason";
    private const string ChocolateyReason = "chocolatey reason";
    private const string Known = "Vendor.Known";
    private const string Unknown = "Vendor.Unknown";
    private const string Unavailable = "Vendor.Unavailable";
    private const string Refused = "refused";
    private const string Absent = "absent";
    private const string Failed = "failed";
    private const string Missing = "missing";

    // Far below the life of the slow program: past it, the answer waited for the tool.
    private static readonly TimeSpan AnswerBound = TimeSpan.FromSeconds(60);
    // Time enough for the slow program to start on a busy PC.
    private static readonly TimeSpan ProgramStartBound = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan PollDelay = TimeSpan.FromMilliseconds(50);

    private readonly TestWorkspace _workspace = new();

    public void Dispose() => _workspace.Dispose();

    public enum Outcome
    {
        // No source was checked.
        NotChecked,
        // A source was checked, but what is left could still be valid.
        Kept,
        Valid,
        Invalid
    }

    public static TheoryData<string?, string, Outcome> Entries => new()
    {
        { null, Refused, Outcome.NotChecked },
        { Known, Refused, Outcome.Valid },
        { Unknown, Absent, Outcome.Invalid },
        { Unknown, Refused, Outcome.Kept },
        { Unknown, Failed, Outcome.Kept },
        { Unknown, Missing, Outcome.Invalid },
        { Unavailable, Missing, Outcome.Kept },
        { Unavailable, Absent, Outcome.NotChecked },
        { null, Absent, Outcome.NotChecked },
        { null, Failed, Outcome.NotChecked }
    };

    [Theory]
    [MemberData(nameof(Entries))]
    public async Task AllEntries(string? winget, string chocolatey, Outcome outcome)
    {
        foreach (bool before in new[] { false, true })
        {
            AppCatalogViewModel viewModel = Catalog();
            EditableApplicationModel app = App(winget, chocolatey, before);
            viewModel.Applications.Add(app);

            await viewModel.VerifyAllSourcesCommand.ExecuteAsync(null);

            bool undecided = outcome is Outcome.NotChecked or Outcome.Kept;
            Assert.Equal(undecided ? before : outcome == Outcome.Valid, app.Verified);
            string summary = Summary(valid: outcome == Outcome.Valid ? 1 : 0, invalid: outcome == Outcome.Invalid ? 1 : 0);
            string? reason = Reason(winget, chocolatey);
            string expected = undecided ? string.Format(Loc.Verify_NotCheckedSummary, summary, 1, reason)
                : reason is null ? summary
                : string.Format(Loc.Verify_NotCheckedSource, summary, reason);
            Assert.Equal(expected, viewModel.StatusMessage);
        }
    }

    [Fact]
    public async Task AllEntries_GiveTheReasonOfAnUndecidedEntry()
    {
        AppCatalogViewModel viewModel = Catalog();
        viewModel.Applications.Add(App(Unknown, Absent, verified: true));
        viewModel.Applications.Add(App(Unknown, Refused, verified: true));

        await viewModel.VerifyAllSourcesCommand.ExecuteAsync(null);

        Assert.Equal(
            string.Format(Loc.Verify_NotCheckedSummary, Summary(valid: 0, invalid: 1), 1, ChocolateyReason),
            viewModel.StatusMessage);
    }

    [Theory]
    [MemberData(nameof(Entries))]
    public async Task TheSelectedEntry(string? winget, string chocolatey, Outcome outcome)
    {
        foreach (bool before in new[] { false, true })
        {
            AppCatalogViewModel viewModel = Catalog();
            EditableApplicationModel app = App(winget, chocolatey, before);
            viewModel.SelectedApplication = app;

            await viewModel.VerifySelectedCommand.ExecuteAsync(null);

            Assert.Equal(
                outcome is Outcome.NotChecked or Outcome.Kept ? before : outcome == Outcome.Valid, app.Verified);
            Assert.Equal(Message(winget, chocolatey, outcome), viewModel.StatusMessage);
        }
    }

    [Theory]
    [MemberData(nameof(Entries))]
    public async Task TheEditor(string? winget, string chocolatey, Outcome outcome)
    {
        ApplicationEditorViewModel viewModel = new(
            new MockApplicationDatabaseService(), Verification(), new MockPackageSearchService())
        {
            Application = App(winget, chocolatey, verified: false),
            WingetEnabled = winget != null,
            ChocolateyEnabled = true
        };

        await viewModel.VerifySourcesCommand.ExecuteAsync(null);

        Assert.Equal(outcome == Outcome.Valid, viewModel.VerificationSuccess);
        Assert.Equal(Message(winget, chocolatey, outcome), viewModel.VerificationResult);
    }

    [Theory]
    [InlineData(0, "Acme  Vendor.Acme  1.2.3", true, "1.2.3")]
    // A long id is cut in the table.
    [InlineData(0, "Acme  Vendor.Ac...", true, null)]
    [InlineData(PackageManagerExitCodes.Winget.NoPackageFound, "No package found", false, null)]
    public void WingetAnswers(int exitCode, string output, bool exists, string? version)
    {
        PackageVerificationResult result = PackageVerificationService.ReadWingetAnswer("Vendor.Acme", exitCode, output);

        Assert.False(result.NotChecked);
        Assert.Equal(exists, result.Exists);
        Assert.Equal(version, result.Version);
    }

    [Fact]
    public void AnotherExitCodeOfWinget_IsNoAnswer()
    {
        PackageVerificationResult result = PackageVerificationService.ReadWingetAnswer("Vendor.Acme", -1, string.Empty);

        Assert.True(result.NotChecked);
        Assert.Equal(SourceFailed("WinGet", string.Format(Loc.Verify_ExitCode, -1)), result.ErrorMessage);
    }

    [Theory]
    [InlineData(0, "git|2.56.1.2", true)]
    [InlineData(0, "Unable to load the service index\r\ngit|2.56.1.2", true)]
    [InlineData(1, "git|2.56.1.2", true)]
    [InlineData(0, "", false)]
    [InlineData(2, "\r\n", false)]
    public void ChocolateyAnswers(int exitCode, string output, bool exists)
    {
        PackageVerificationResult result = PackageVerificationService.ReadChocolateyAnswer("git", exitCode, output);

        Assert.False(result.NotChecked);
        Assert.Equal(exists, result.Exists);
    }

    [Theory]
    [InlineData(0, "Unable to load the service index\r\nsecond line", "Unable to load the service index")]
    [InlineData(0, "gitextensions|1.0", "gitextensions|1.0")]
    [InlineData(1, "", null)]
    public void AnythingElseFromChocolatey_IsNoAnswer(int exitCode, string output, string? printed)
    {
        PackageVerificationResult result = PackageVerificationService.ReadChocolateyAnswer("git", exitCode, output);

        Assert.True(result.NotChecked);
        Assert.False(result.ToolAbsent);
        Assert.Equal(
            SourceFailed("Chocolatey", printed ?? string.Format(Loc.Verify_ExitCode, exitCode)), result.ErrorMessage);
    }

    [Fact]
    public async Task AnUnavailableWinget_IsNotChecked()
    {
        PackageVerificationService service = new(null, FakeChocolatey.Absent(), () => false, TimeSpan.FromMinutes(1));

        ApplicationSourcesVerificationResult result = await service.VerifyAllSourcesAsync(
            new ApplicationSourcesForVerification("Vendor.Acme", "git", null, null));

        Assert.Equal(Loc.Verify_WingetUnavailable, result.WingetResult!.ErrorMessage);
        Assert.True(result.WingetResult.NotChecked);
        Assert.False(result.WingetResult.ToolAbsent);
        Assert.True(result.ChocolateyResult!.ToolAbsent);
        Assert.True(result.IsUndecided);
    }

    [Fact]
    public async Task ARefusedChocolatey_IsNotAnAbsentOne()
    {
        PackageVerificationService service = new(chocolatey: FakeChocolatey.Refused());

        PackageVerificationResult result = await service.VerifyChocolateyPackageAsync("git");

        Assert.True(result.NotChecked);
        Assert.False(result.ToolAbsent);
    }

    [Fact]
    public async Task AToolPastTheLimit_IsAnsweredWithoutWaitingForItsEnd()
    {
        PackageVerificationService service = Running(SlowProgram(), ProgramStartBound);

        PackageVerificationResult result = await service.VerifyChocolateyPackageAsync("git").WaitAsync(AnswerBound);

        Assert.True(result.NotChecked);
        Assert.Equal(SourceFailed("Chocolatey", Loc.SourceEditor_UrlTestTimeout), result.ErrorMessage);
        await AssertEnded();
    }

    [Fact]
    public async Task ACancelledCaller_EndsTheRun()
    {
        PackageVerificationService service = Running(SlowProgram(), TimeSpan.FromMinutes(1));
        using CancellationTokenSource caller = new();
        Task<PackageVerificationResult> run = service.VerifyChocolateyPackageAsync("git", caller.Token);
        await Until(() => File.Exists(HeldFile));

        await caller.CancelAsync();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run.WaitAsync(AnswerBound));
        await AssertEnded();
    }

    [Fact]
    public async Task AVersionPastTheLimit_IsNoAnswer_AndItsProgramIsStopped()
    {
        PackageVerificationService service = Running(SlowProgram(), ProgramStartBound);

        Assert.Null(await service.AnswersVersionAsync(SlowProgram()).WaitAsync(AnswerBound));
        await AssertEnded();
    }

    [Fact]
    public async Task AVersionPastTheLimit_IsAskedAgain()
    {
        // Slow the first time only, then every command ends with 0.
        string program = Path.Join(_workspace.RootPath, "slowonce.cmd");
        File.WriteAllText(
            program,
            "@echo off\r\nif exist \"%~dp0asked.txt\" exit /b 0\r\necho 1 >\"%~dp0asked.txt\"\r\n"
                + "ping -n 120 127.0.0.1 >nul\r\n",
            Encoding.ASCII);
        PackageVerificationService service = new(null, FakeChocolatey.Absent(), null, ProgramStartBound)
        {
            Winget = program
        };

        PackageVerificationResult first = await service.VerifyWingetPackageAsync("Vendor.Acme").WaitAsync(AnswerBound);
        PackageVerificationResult second = await service.VerifyWingetPackageAsync("Vendor.Acme").WaitAsync(AnswerBound);

        Assert.True(first.NotChecked);
        Assert.Equal(SourceFailed("WinGet", Loc.SourceEditor_UrlTestTimeout), first.ErrorMessage);
        Assert.True(second.Exists);
    }

    [Fact]
    public async Task TheCheckOfWinget_DoesNotHoldTheCaller()
    {
        using ManualResetEventSlim answer = new();
        PackageVerificationService service = new(
            null, FakeChocolatey.Absent(), () => { answer.Wait(AnswerBound); return false; }, TimeSpan.FromMinutes(1));

        Task<PackageVerificationResult> run = service.VerifyWingetPackageAsync("Vendor.Acme");

        Assert.False(run.IsCompleted);
        answer.Set();
        Assert.Equal(Loc.Verify_WingetUnavailable, (await run.WaitAsync(AnswerBound)).ErrorMessage);
    }

    [Theory]
    [InlineData(PackageSource.Store)]
    [InlineData(PackageSource.DirectUrl)]
    public async Task AnAddressPastTheLimit_IsNotChecked(PackageSource source)
    {
        using HttpClient http = new(new SilentHandler()) { Timeout = TimeSpan.FromMilliseconds(100) };
        PackageVerificationService service = new(null, FakeChocolatey.Absent(), () => false, TimeSpan.FromMinutes(1))
        {
            Http = http
        };

        ApplicationSourcesVerificationResult result = await service.VerifyAllSourcesAsync(Address(source))
            .WaitAsync(AnswerBound);

        PackageVerificationResult answer = (result.StoreResult ?? result.DirectUrlResult)!;
        Assert.True(answer.NotChecked);
        Assert.True(result.IsUndecided);
        Assert.Equal(
            SourceFailed(
                source == PackageSource.Store ? "Microsoft Store" : Loc.AppEditor_DirectUrl,
                Loc.SourceEditor_UrlTestTimeout),
            answer.ErrorMessage);
    }

    [Theory]
    [InlineData(PackageSource.Store)]
    [InlineData(PackageSource.DirectUrl)]
    public async Task ACancelledCaller_EndsTheCheckOfAnAddress(PackageSource source)
    {
        using HttpClient http = new(new SilentHandler()) { Timeout = TimeSpan.FromMinutes(1) };
        PackageVerificationService service = new(null, FakeChocolatey.Absent(), () => false, TimeSpan.FromMinutes(1))
        {
            Http = http
        };
        using CancellationTokenSource caller = new(TimeSpan.FromMilliseconds(100));

        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            () => service.VerifyAllSourcesAsync(Address(source), caller.Token).WaitAsync(AnswerBound));
    }

    private static ApplicationSourcesForVerification Address(PackageSource source) => source == PackageSource.Store
        ? new(null, null, "9NBLGGH4NNS1", null)
        : new(null, null, null, "https://example.invalid/setup.exe");

    // Never answers: only a limit or a cancellation ends the request.
    private sealed class SilentHandler : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            throw new InvalidOperationException();
        }
    }

    [Fact]
    public async Task AToolThatCannotStart_SaysWhy()
    {
        PackageVerificationService service = Running(
            Path.Join(_workspace.RootPath, "none", "choco.exe"), TimeSpan.FromMinutes(1));

        PackageVerificationResult result = await service.VerifyChocolateyPackageAsync("git");

        Assert.True(result.NotChecked);
        Assert.StartsWith(SourceFailed("Chocolatey", string.Empty).TrimEnd(')'), result.ErrorMessage, StringComparison.Ordinal);
    }

    private static PackageVerificationService Running(string program, TimeSpan limit)
        => new(null, FakeChocolatey.At(program), () => false, limit);

    private string SlowProgram()
    {
        string program = Path.Join(_workspace.RootPath, "slow.cmd");
        // The program and its child hold the file open for as long as they run.
        File.WriteAllText(program, "@echo off\r\nping -n 120 127.0.0.1 >\"%~dp0held.txt\"\r\n", Encoding.ASCII);
        return program;
    }

    private string HeldFile => Path.Join(_workspace.RootPath, "held.txt");

    private async Task AssertEnded()
    {
        Assert.True(File.Exists(HeldFile), "The program did not start.");
        await Until(() =>
        {
            try
            {
                using FileStream free = new(HeldFile, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
                return true;
            }
            catch (IOException)
            {
                return false;
            }
        });
    }

    // Far below the life of the slow program, so it cannot have ended on its own.
    private static async Task Until(Func<bool> done)
    {
        Stopwatch waited = Stopwatch.StartNew();
        while (!done())
        {
            Assert.True(waited.Elapsed < AnswerBound, "Still not true.");
            await Task.Delay(PollDelay);
        }
    }

    private static string SourceFailed(string tool, string reason) => string.Format(Loc.Verify_SourceFailed, tool, reason);

    private static string Summary(int valid, int invalid) => string.Format(
        Loc.ResourceManager.GetString("Verify_CompleteSummary", Loc.Culture)!, valid, invalid);

    // Why the first source that was not checked was not, WinGet before Chocolatey.
    private static string? Reason(string? winget, string chocolatey)
        => winget == Unavailable ? WingetReason : chocolatey == Missing ? null : ChocolateyReason;

    private static string Message(string? winget, string chocolatey, Outcome outcome)
    {
        string? reason = Reason(winget, chocolatey);
        if (outcome == Outcome.NotChecked) return string.Format(Loc.Verify_NotChecked, reason);

        string answer = outcome != Outcome.Valid ? Loc.Verify_NoValidSources
            : string.Format(Loc.Verify_SomeSourcesInvalid, 1, 2);
        return reason is null ? answer : string.Format(Loc.Verify_NotCheckedSource, answer, reason);
    }

    private static EditableApplicationModel App(string? winget, string chocolatey, bool verified) => new()
    {
        AppId = "Acme",
        Name = "Acme",
        Verified = verified,
        Sources = new ApplicationSourcesModel { Winget = winget, Chocolatey = chocolatey }
    };

    // Neither tool is asked: the two ids of an entry say what each one answers.
    private static IPackageVerificationService Verification()
    {
        Mock<IPackageVerificationService> service = new();
        service.Setup(x => x.VerifyAllSourcesAsync(
                It.IsAny<ApplicationSourcesForVerification>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync((ApplicationSourcesForVerification sources, CancellationToken _) =>
                new(Winget(sources.Winget), Chocolatey(sources.Chocolatey!), null, null));
        return service.Object;
    }

    private static PackageVerificationResult? Winget(string? id) => id switch
    {
        null or "" => null,
        Known => PackageVerificationResult.Found(id, PackageSource.Winget),
        Unavailable => PackageVerificationResult.Unchecked(id, PackageSource.Winget, WingetReason),
        _ => PackageVerificationResult.NotFound(id, PackageSource.Winget)
    };

    private static PackageVerificationResult Chocolatey(string id)
    {
        if (id == Missing) return PackageVerificationResult.NotFound(id, PackageSource.Chocolatey);

        PackageVerificationResult result = PackageVerificationResult.Unchecked(
            id, PackageSource.Chocolatey, ChocolateyReason);
        return result with { ToolAbsent = id == Absent };
    }

    private static AppCatalogViewModel Catalog() => new(
        new MockApplicationDatabaseService(), new MockUndoService(), Verification(),
        new TestApplicationEditorDialogService(), new TestDialogService(), new TestFileDialogService());
}
