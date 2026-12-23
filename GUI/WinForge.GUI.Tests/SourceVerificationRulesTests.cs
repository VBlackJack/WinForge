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

using System.ComponentModel.DataAnnotations;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows.Threading;
using CommunityToolkit.Mvvm.Input;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Tests.TestInfrastructure;
using WinForge.GUI.UserControls;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The verification, the search and the source editors agree on what an id and an answer are.
/// </summary>
[Collection("WpfApplication")]
public sealed class SourceVerificationRulesTests : IDisposable
{
    private const string Reason = "connection reason";

    // Time enough for the slow program to start on a busy PC.
    private static readonly TimeSpan ProgramStartBound = TimeSpan.FromSeconds(5);

    private readonly TestWorkspace _workspace = new();

    public void Dispose() => _workspace.Dispose();

    [Fact]
    public async Task EveryStoreIdOfTheCatalogue_PassesTheThreeRules()
    {
        string[] ids = CatalogueStoreIds();
        Assert.Contains(ids, id => id.StartsWith("XP", StringComparison.Ordinal));
        using HttpClient http = new(new StatusHandler(HttpStatusCode.OK));
        PackageVerificationService service = Service(http);

        foreach (string id in ids)
        {
            PackageVerificationResult answer = await service.VerifyStoreProductAsync(id);
            Assert.True(answer.Exists, $"{id}: {answer.ErrorMessage}");

            ApplicationSourcesModel sources = new() { Store = id };
            List<System.ComponentModel.DataAnnotations.ValidationResult> errors = [];
            Assert.True(
                Validator.TryValidateProperty(
                    sources.Store,
                    new ValidationContext(sources) { MemberName = nameof(ApplicationSourcesModel.Store) },
                    errors),
                id);
        }

        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateScope();
            StoreSourceEditor editor = new();
            // Code is not held by MaxLength, typing and pasting are: check the box itself.
            System.Windows.Controls.TextBox box = Assert.IsAssignableFrom<System.Windows.Controls.TextBox>(
                editor.FindName("StoreIdBox"));
            Assert.True(box.MaxLength >= ids.Max(id => id.Length), $"MaxLength {box.MaxLength}");
            foreach (string id in ids)
            {
                editor.StoreId = id;
                Assert.True(editor.IsValid, id);
            }
        });
    }

    [Theory]
    [InlineData(PackageSource.Store)]
    [InlineData(PackageSource.DirectUrl)]
    public async Task AConnectionWithoutHttpAnswer_IsNotChecked(PackageSource source)
    {
        using HttpClient http = new(new BrokenHandler(new HttpRequestException(Reason)));

        PackageVerificationResult answer = await Ask(Service(http), source);

        Assert.True(answer.NotChecked);
        Assert.Equal(
            string.Format(
                Loc.Verify_SourceFailed,
                source == PackageSource.Store ? "Microsoft Store" : Loc.AppEditor_DirectUrl,
                Reason),
            answer.ErrorMessage);
    }

    [Theory]
    [InlineData(PackageSource.Store)]
    [InlineData(PackageSource.DirectUrl)]
    public async Task AnHttpAnswer_KeepsItsMeaning(PackageSource source)
    {
        using HttpClient refused = new(new StatusHandler(HttpStatusCode.InternalServerError));
        using HttpClient thrown = new(new BrokenHandler(
            new HttpRequestException(Reason, null, HttpStatusCode.BadGateway)));
        using HttpClient absent = new(new StatusHandler(HttpStatusCode.NotFound));

        PackageVerificationResult error = await Ask(Service(refused), source);
        PackageVerificationResult carried = await Ask(Service(thrown), source);
        PackageVerificationResult missing = await Ask(Service(absent), source);

        Assert.Equal("HTTP 500", error.ErrorMessage);
        Assert.False(error.NotChecked);
        Assert.Equal(Reason, carried.ErrorMessage);
        Assert.False(carried.NotChecked);
        Assert.True(missing.IsSuccess);
        Assert.False(missing.Exists);
    }

    [Fact]
    public void TheSearch_AsksAgainAfterATimeout()
    {
        // Slow the first time only, then every command ends with 0.
        string program = Path.Join(_workspace.RootPath, "slowonce.cmd");
        File.WriteAllText(
            program,
            "@echo off\r\nif exist \"%~dp0asked.txt\" exit /b 0\r\necho 1 >\"%~dp0asked.txt\"\r\n"
                + "ping -n 120 127.0.0.1 >nul\r\n",
            Encoding.ASCII);
        PackageVerificationService verification = new(null, FakeChocolatey.Absent(), null, ProgramStartBound)
        {
            Winget = program
        };
        PackageSearchService search = new(chocolatey: FakeChocolatey.Absent(), verification: verification);

        Assert.False(search.IsWingetAvailable);
        Assert.True(search.IsWingetAvailable);
        Assert.True(verification.IsWingetAvailable);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void TheChocolateyTest_WrapsOnlyAnErrorOfThePackage(bool notChecked)
    {
        PackageVerificationResult answer = notChecked
            ? PackageVerificationResult.Unchecked("git", PackageSource.Chocolatey, Reason)
            : PackageVerificationResult.Error("git", PackageSource.Chocolatey, Reason);
        Mock<IPackageVerificationService> service = new();
        service.SetupGet(x => x.IsChocolateyAvailable).Returns(true);
        service.Setup(x => x.VerifyChocolateyPackageAsync("git", It.IsAny<CancellationToken>()))
            .ReturnsAsync(answer);

        WpfApplicationScope.RunOnStaThread(() =>
        {
            using WpfApplicationScope scope = CreateScope();
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext());
            ChocolateySourceEditor editor = new() { Verification = () => service.Object, PackageName = "git" };

            Task test = ((IAsyncRelayCommand)editor.TestCommand!).ExecuteAsync(null);
            DispatcherFrame frame = new();
            test.ContinueWith(_ => frame.Continue = false, TaskScheduler.Default);
            Dispatcher.PushFrame(frame);
            test.GetAwaiter().GetResult();

            Assert.False(editor.TestSuccess);
            Assert.Equal(notChecked ? Reason : string.Format(Loc.Verify_Error, Reason), editor.TestResult);
        });
    }

    private static WpfApplicationScope CreateScope()
    {
        WpfApplicationScope scope = WpfApplicationScope.Create();
        // The XAML reader only resolves the namespaces of assemblies already loaded.
        Assert.NotNull(typeof(Wpf.Ui.Markup.ThemesDictionary).Assembly);
        scope.Application.Resources = ApplicationEditorDialogXamlTests.LoadApplicationResources();
        return scope;
    }

    private static PackageVerificationService Service(HttpClient http)
        => new(null, FakeChocolatey.Absent(), () => false, TimeSpan.FromMinutes(1)) { Http = http };

    private static Task<PackageVerificationResult> Ask(PackageVerificationService service, PackageSource source)
        => source == PackageSource.Store
            ? service.VerifyStoreProductAsync("9NBLGGH4NNS1")
            : service.VerifyDirectUrlAsync("https://example.invalid/setup.exe");

    private static string[] CatalogueStoreIds()
    {
        using JsonDocument catalogue = JsonDocument.Parse(
            File.ReadAllText(RepositoryPathHelper.FindFile(["Apps", "Database", "applications.json"])));
        return catalogue.RootElement.GetProperty("Applications").EnumerateObject()
            .Select(entry => entry.Value.GetProperty("Sources"))
            .Select(sources => sources.TryGetProperty("Store", out JsonElement store) ? store.GetString() : null)
            .OfType<string>()
            .Where(id => id.Length > 0)
            .ToArray();
    }

    private sealed class StatusHandler(HttpStatusCode status) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
            => Task.FromResult(new HttpResponseMessage(status));
    }

    private sealed class BrokenHandler(HttpRequestException failure) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
            => Task.FromException<HttpResponseMessage>(failure);
    }
}
