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
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// A source that could not be asked is neither valid nor invalid.
/// </summary>
public sealed class VerificationNotCheckedTests
{
    private const string Reason = "test reason";
    private const string Known = "Vendor.Known";
    private const string Unknown = "Vendor.Unknown";

    public enum Outcome
    {
        NotChecked,
        Valid,
        Invalid
    }

    [Theory]
    [InlineData(null, Outcome.NotChecked)]
    [InlineData(Known, Outcome.Valid)]
    [InlineData(Unknown, Outcome.Invalid)]
    public async Task AllEntries(string? winget, Outcome outcome)
    {
        foreach (bool before in new[] { false, true })
        {
            AppCatalogViewModel viewModel = Catalog();
            EditableApplicationModel app = App(winget, before);
            viewModel.Applications.Add(app);

            await viewModel.VerifyAllSourcesCommand.ExecuteAsync(null);

            Assert.Equal(outcome == Outcome.NotChecked ? before : outcome == Outcome.Valid, app.Verified);
            string summary = string.Format(
                Loc.ResourceManager.GetString("Verify_CompleteSummary", Loc.Culture)!, outcome == Outcome.Valid ? 1 : 0, outcome == Outcome.Invalid ? 1 : 0);
            Assert.Equal(
                outcome == Outcome.NotChecked
                    ? string.Format(Loc.Verify_NotCheckedSummary, summary, 1, Reason)
                    : string.Format(Loc.Verify_NotCheckedSource, summary, Reason),
                viewModel.StatusMessage);
        }
    }

    [Theory]
    [InlineData(null, Outcome.NotChecked)]
    [InlineData(Known, Outcome.Valid)]
    [InlineData(Unknown, Outcome.Invalid)]
    public async Task TheSelectedEntry(string? winget, Outcome outcome)
    {
        foreach (bool before in new[] { false, true })
        {
            AppCatalogViewModel viewModel = Catalog();
            EditableApplicationModel app = App(winget, before);
            viewModel.SelectedApplication = app;

            await viewModel.VerifySelectedCommand.ExecuteAsync(null);

            Assert.Equal(outcome == Outcome.NotChecked ? before : outcome == Outcome.Valid, app.Verified);
            Assert.Equal(Message(outcome), viewModel.StatusMessage);
        }
    }

    [Theory]
    [InlineData(null, Outcome.NotChecked)]
    [InlineData(Known, Outcome.Valid)]
    [InlineData(Unknown, Outcome.Invalid)]
    public async Task TheEditor(string? winget, Outcome outcome)
    {
        ApplicationEditorViewModel viewModel = new(
            new MockApplicationDatabaseService(), Verification(), new MockPackageSearchService())
        {
            Application = App(winget, verified: false),
            WingetEnabled = winget != null,
            ChocolateyEnabled = true
        };

        await viewModel.VerifySourcesCommand.ExecuteAsync(null);

        Assert.Equal(outcome == Outcome.Valid, viewModel.VerificationSuccess);
        Assert.Equal(Message(outcome), viewModel.VerificationResult);
    }

    private static string Message(Outcome outcome)
    {
        if (outcome == Outcome.NotChecked) return string.Format(Loc.Verify_NotChecked, Reason);

        string answer = outcome == Outcome.Valid
            ? string.Format(Loc.Verify_SomeSourcesInvalid, 1, 2)
            : Loc.Verify_NoValidSources;
        return string.Format(Loc.Verify_NotCheckedSource, answer, Reason);
    }

    private static EditableApplicationModel App(string? winget, bool verified) => new()
    {
        AppId = "Acme",
        Name = "Acme",
        Verified = verified,
        Sources = new ApplicationSourcesModel { Winget = winget, Chocolatey = "acme" }
    };

    // Chocolatey is never asked; WinGet knows one of the two ids.
    private static IPackageVerificationService Verification()
    {
        Mock<IPackageVerificationService> service = new();
        service.Setup(x => x.VerifyAllSourcesAsync(
                It.IsAny<ApplicationSourcesForVerification>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync((ApplicationSourcesForVerification sources, CancellationToken _) => new(
                string.IsNullOrEmpty(sources.Winget) ? null
                    : sources.Winget == Known ? PackageVerificationResult.Found(sources.Winget, PackageSource.Winget)
                    : PackageVerificationResult.NotFound(sources.Winget, PackageSource.Winget),
                PackageVerificationResult.Unchecked("acme", PackageSource.Chocolatey, Reason),
                null,
                null));
        return service.Object;
    }

    private static AppCatalogViewModel Catalog() => new(
        new MockApplicationDatabaseService(), new MockUndoService(), Verification(),
        new TestApplicationEditorDialogService(), new TestDialogService(), new TestFileDialogService());
}
