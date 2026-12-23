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
using WinForge.GUI.Services;
using WinForge.GUI.ViewModels;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// What an import left out must reach the user.
/// </summary>
public class ApplicationCatalogImportMessageTests
{
    [Fact]
    public async Task Import_SkippedEntries_ShowsTheCountTheFirstReasonsAndTheTotal()
    {
        string[] reasons = Enumerable.Range(1, 7).Select(index => $"reason-{index};").ToArray();
        TestDialogService dialogs = new TestDialogService();
        using AppCatalogViewModel viewModel = CreateViewModel(new ApplicationImportResult(true, 1, 0, 7, reasons), dialogs);

        await viewModel.ImportApplicationsAsync("import.json", ImportMode.Merge);

        string message = Assert.Single(dialogs.InfoRequests).Message;
        Assert.Contains(string.Format(Loc.AppCatalog_ImportSkipped, 7), message);
        Assert.Contains("reason-5;", message);
        Assert.DoesNotContain("reason-6;", message);
        Assert.Contains(string.Format(Loc.AppCatalog_ImportReasonsTruncated, 5, 7), message);
        Assert.Equal(message, viewModel.StatusMessage);
    }

    [Fact]
    public async Task Import_Failure_ShowsTheReason()
    {
        TestDialogService dialogs = new TestDialogService();
        using AppCatalogViewModel viewModel = CreateViewModel(
            new ApplicationImportResult(false, 0, 0, 0, ["why it failed"]),
            dialogs);

        await viewModel.ImportApplicationsAsync("import.json", ImportMode.Merge);

        Assert.Contains("why it failed", Assert.Single(dialogs.ErrorRequests).Message);
    }

    private static AppCatalogViewModel CreateViewModel(ApplicationImportResult result, TestDialogService dialogs)
    {
        Mock<IApplicationDatabaseService> database = new Mock<IApplicationDatabaseService>();
        database
            .Setup(service => service.ImportApplicationsAsync(It.IsAny<string>(), It.IsAny<ImportMode>(), It.IsAny<CancellationToken>()))
            .ReturnsAsync(result);

        return new AppCatalogViewModel(
            database.Object,
            Mock.Of<IUndoService>(),
            Mock.Of<IPackageVerificationService>(),
            Mock.Of<IApplicationEditorDialogService>(),
            dialogs,
            Mock.Of<IFileDialogService>());
    }
}
