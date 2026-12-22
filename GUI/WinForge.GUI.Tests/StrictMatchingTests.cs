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
using WinForge.GUI.Configuration;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests;

/// <summary>
/// An application is never recognised by a part of another one's name.
/// </summary>
public class StrictMatchingTests
{
    private const string Key = "Fixture";

    [Theory]
    [InlineData("Git", "Logitech G HUB")]
    [InlineData("GitHub Desktop", "Git")]
    [InlineData("Zoom", "ZoomIt")]
    [InlineData("R", "R for Windows 4.3.1")]
    [InlineData("KeePass", "KeePassXC")]
    [InlineData("Malwarebytes", "Malwarebytes Windows Firewall Control")]
    [InlineData("Free Download Manager", "Documentation Manager")]
    [InlineData("Acme Tool 2.5", "Acme Tool")]
    [InlineData("Acme 3.1", "Acme 3.12.1")]
    public void Name_IsNotRecognisedInADifferentName(string name, string installed)
    {
        Assert.Null(Find(name, Result(Package(installed)), CatalogueIdentity.None));
    }

    [Theory]
    [InlineData("Python 3.12", "Python 3.12.1 (64-bit)")]
    [InlineData("Mozilla Firefox", "Mozilla Firefox (x64 en-US)")]
    [InlineData("Acme Tool", "Acme  Tool 24.08 (x64)")]
    [InlineData("Acme Editor", "Acme Editor (User)")]
    [InlineData("Acme Suite 2024", "Acme Suite 2024")]
    [InlineData("R", "R 4.3.1")]
    public void Name_IsRecognisedWithoutItsInstallerSuffixes(string name, string installed)
    {
        Assert.NotNull(Find(name, Result(Package(installed)), CatalogueIdentity.None));
    }

    [Fact]
    public void NegativeRule_IsNotOverturnedByAnEqualName()
    {
        BatchDetectionResult result = Result(Package("Acme Tool"), ruleAnswered: true);

        Assert.Null(Find("Acme Tool", result, CatalogueIdentity.None));
    }

    [Theory]
    [InlineData(DetectionSource.WinGet, "Acme.Tool")]
    [InlineData(DetectionSource.Chocolatey, "acme-portable")]
    [InlineData(DetectionSource.AppX, "AcmeStore")]
    public void NegativeRule_IsOverturnedByAnExactId(DetectionSource source, string id)
    {
        CatalogueIdentity identity = new CatalogueIdentity("Acme.Tool", "acme-portable", null, ["AcmeStore"]);
        BatchDetectionResult result = Result(Package("Anything", id, source), ruleAnswered: true);

        Assert.NotNull(Find("Acme Tool", result, identity));
    }

    [Theory]
    [InlineData("Codex CLI  OpenAI.Codex  0.9.0  winget", false)]
    [InlineData("ChatGPT  OpenAI.ChatGPT  1.2.0  winget", true)]
    public void WingetList_IsSearchedForTheWholeId(string list, bool expected)
    {
        CatalogueIdentity identity = new CatalogueIdentity("OpenAI.ChatGPT", null, null, []);
        BatchDetectionResult result = new BatchDetectionResult
        {
            WingetList = list,
            RuleResults = new Dictionary<string, InstalledPackageInfo?> { [Key] = null }
        };

        Assert.Equal(expected, Find("ChatGPT", result, identity) != null);
    }

    [Fact]
    public void AliasRepeatingTheWingetId_DoesNotMatchAnAppXPackageAgainstANegativeRule()
    {
        CatalogueIdentity identity = new CatalogueIdentity("Vendor.Cli", null, null, ["Vendor.Cli"]);
        BatchDetectionResult result = Result(
            Package("Vendor.Cli", "Vendor.Cli", DetectionSource.AppX), ruleAnswered: true);

        Assert.Null(Find("Acme CLI", result, identity));
    }

    [Fact]
    public void WingetId_DoesNotMatchAnAppXPackage()
    {
        CatalogueIdentity identity = new CatalogueIdentity("OpenAI.Codex", null, null, []);
        BatchDetectionResult result = Result(
            Package("OpenAI.Codex", "OpenAI.Codex", DetectionSource.AppX), ruleAnswered: true);

        Assert.Null(Find("Codex CLI", result, identity));
    }

    [Fact]
    public void RuleAnswerOfAnotherApplication_IsNotAnInstalledPackage()
    {
        InstalledPackageInfo answer = Package("Acme Tool", "Acme.Other", DetectionSource.File);
        BatchDetectionResult result = new BatchDetectionResult
        {
            Packages = new Dictionary<string, InstalledPackageInfo> { ["Other"] = answer },
            RuleResults = new Dictionary<string, InstalledPackageInfo?> { ["Other"] = answer }
        };

        Assert.Null(Find("Acme Tool", result, CatalogueIdentity.None));
    }

    [Fact]
    public async Task RuleAnswers_SeparateAbsentFromUndecidable()
    {
        using TestWorkspace workspace = new TestWorkspace();
        JsonApplicationDetectionService rules = Rules(workspace, """
            { "Applications": {
                "Present": { "Name": "Present", "Detection": { "Method": "StoreApp", "PackageName": "Vendor.Present" } },
                "Absent": { "Name": "Absent", "Detection": { "Method": "StoreApp", "PackageName": "Vendor.Absent" } },
                "Undecidable": { "Name": "Undecidable", "Detection": { "Method": "StoreApp" } } } }
            """);

        Dictionary<string, InstalledPackageInfo?> answers = await rules.EvaluateRulesAsync();

        Assert.NotNull(answers["Present"]);
        Assert.Null(answers["Absent"]);
        Assert.False(answers.ContainsKey("Undecidable"));
    }

    [Fact]
    public async Task Scan_WithoutTheWinGetModule_KeepsTheWingetListAndTheRuleAnswers()
    {
        using TestWorkspace workspace = new TestWorkspace();
        LoggerFactory loggerFactory = new LoggerFactory();
        using ListOnlyDetectionService service = new ListOnlyDetectionService(
            loggerFactory,
            Rules(workspace, """
                { "Applications": { "Absent": { "Name": "Absent", "Detection": { "Method": "StoreApp", "PackageName": "Vendor.Absent" } } } }
                """));

        BatchDetectionResult scanned = await service.GetInstalledPackagesAsync();
        BatchDetectionResult cached = await service.GetInstalledPackagesAsync();

        foreach (BatchDetectionResult result in new[] { scanned, cached })
        {
            Assert.Equal(ListOnlyDetectionService.List, result.WingetList);
            Assert.Null(result.RuleResults["Absent"]);
        }
    }

    private static JsonApplicationDetectionService Rules(TestWorkspace workspace, string database)
    {
        string directory = Path.Join(
            workspace.RepositoryRoot,
            WinForgePathNames.AppsDirectoryName,
            WinForgePathNames.DatabaseDirectoryName);
        Directory.CreateDirectory(directory);
        File.WriteAllText(Path.Join(directory, WinForgePathNames.ApplicationsDatabaseFileName), database);

        return new JsonApplicationDetectionService(
            new RepositoryPathService(workspace.RepositoryRoot, [workspace.UserDataBasePath]),
            null,
            new DetectionProbe(null, null, new OnePackageProvider()));
    }

    private sealed class OnePackageProvider : IAppxPackageProvider
    {
        public Task<IReadOnlyList<AppxPackageEntry>> GetPackagesAsync(CancellationToken cancellationToken = default)
        {
            return Task.FromResult<IReadOnlyList<AppxPackageEntry>>([new AppxPackageEntry("Vendor.Present", "1.0")]);
        }

        public void Invalidate()
        {
        }
    }

    private sealed class ListOnlyDetectionService : HybridDetectionService
    {
        public const string List = "Acme  Acme.Tool  1.0";

        public ListOnlyDetectionService(ILoggerFactory loggerFactory, JsonApplicationDetectionService rules)
            : base(loggerFactory, new RegistryDetectionService(loggerFactory), rules, new OnePackageProvider())
        {
        }

        internal override Task<bool> IsWinGetModuleAvailableAsync()
        {
            return Task.FromResult(false);
        }

        internal override Task<string?> QueryCliInstalledListAsync()
        {
            return Task.FromResult<string?>(List);
        }
    }

    private static InstalledPackageInfo Package(
        string name,
        string? id = null,
        DetectionSource source = DetectionSource.Registry)
    {
        return new InstalledPackageInfo { Id = id ?? name, Name = name, InstalledVersion = "1.0", Source = source };
    }

    private static BatchDetectionResult Result(InstalledPackageInfo package, bool ruleAnswered = false)
    {
        Dictionary<string, InstalledPackageInfo?> rules = new Dictionary<string, InstalledPackageInfo?>();
        if (ruleAnswered)
        {
            rules[Key] = null;
        }

        return new BatchDetectionResult
        {
            // The dictionary keys are deliberately the name: a key is not evidence.
            Packages = new Dictionary<string, InstalledPackageInfo> { [package.Name] = package },
            RuleResults = rules
        };
    }

    private static InstalledPackageInfo? Find(
        string name,
        BatchDetectionResult result,
        CatalogueIdentity identity)
    {
        ApplicationModel app = new ApplicationModel { AppId = Key, Name = name };
        return PackageMatcher.FindDetectedPackage(app, result, identity);
    }
}
