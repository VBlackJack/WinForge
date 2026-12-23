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
using WinForge.GUI.Tests.TestInfrastructure;

namespace WinForge.GUI.Tests;

/// <summary>
/// Classes without a collection run side by side in one process. One that changes a state of
/// the process fails or hangs the others at random, so it has to name the collection of that state.
/// </summary>
public sealed class SharedStateGuardTests
{
    private static readonly TimeSpan MatchTimeout = TimeSpan.FromSeconds(1);

    // The WPF application, and the identities of the catalogue
    private const string ApplicationChange =
        @"WpfApplicationScope\.Create\(|new\s+(System\.Windows\.)?App(lication)?\s*[({]"
        + @"|\bApplication\??\s+\w+\s*=\s*new\s*\(|GetRequiredService\<MainWindowViewModel|\.InvalidateIdentities\("
        + @"|new\s+CatalogRefresher\s*\(|\bCatalogRefresher\??\s+\w+\s*=\s*new\s*\(";

    // The default messenger: every Applications page listens to it from its constructor
    private const string MessengerChange =
        @"new\s+AppsViewModel\s*\(|\bAppsViewModel\??\s+\w+\s*=\s*new\s*\("
        + @"|\.PreviewPage\(|Messenger\.Default\.";

    // The variables of the process: the log switch has its own collection
    private const string FileLogChange = @"\.SetEnvironmentVariable\(\s*""WINFORGE_FILE_LOG""";
    private const string VariableChange = @"\.SetEnvironmentVariable\((?!\s*""WINFORGE_FILE_LOG"")";

    [Theory]
    [InlineData(ApplicationChange, "WpfApplication")]
    [InlineData(FileLogChange, "FileLogVariable")]
    [InlineData(VariableChange, "ChocolateyRoot")]
    [InlineData(MessengerChange, "Messenger", "WpfApplication")]
    public void AClassThatChangesASharedState_IsInItsCollection(string change, params string[] collections)
    {
        (string Name, string Text)[] users = TestClasses()
            .Where(file => Regex.IsMatch(file.Text, change, RegexOptions.None, MatchTimeout))
            .ToArray();

        Assert.NotEmpty(users);
        Assert.Empty(users
            .Where(file => !collections.Any(name =>
                file.Text.Contains($"[Collection(\"{name}\")]", StringComparison.Ordinal)))
            .Select(file => file.Name));
    }

    [Theory]
    [InlineData(ApplicationChange, "new Application { ShutdownMode = mode };")]
    [InlineData(ApplicationChange, "new Application\n{\n};")]
    [InlineData(ApplicationChange, "new App();")]
    [InlineData(ApplicationChange, "new System.Windows.Application();")]
    [InlineData(ApplicationChange, "Application app = new();")]
    [InlineData(ApplicationChange, "new CatalogRefresher(")]
    [InlineData(ApplicationChange, "CatalogRefresher refresher = new(")]
    [InlineData(MessengerChange, "AppsViewModel viewModel = new(")]
    [InlineData(VariableChange, "Environment.SetEnvironmentVariable(\"ChocolateyInstall\", root);")]
    [InlineData(FileLogChange, "Environment.SetEnvironmentVariable(\"WINFORGE_FILE_LOG\", null);")]
    public void APattern_SeesTheForm(string change, string line)
        => Assert.Matches(new Regex(change, RegexOptions.None, MatchTimeout), line);

    private static IEnumerable<(string Name, string Text)> TestClasses()
    {
        string root = RepositoryPathHelper.FindDirectory("GUI", "WinForge.GUI.Tests");
        return Directory.EnumerateFiles(root, "*Tests.cs", SearchOption.AllDirectories)
            // The samples above are text, not changes
            .Where(file => Path.GetFileName(file) != $"{nameof(SharedStateGuardTests)}.cs")
            .Select(file => (Path.GetRelativePath(root, file), File.ReadAllText(file)));
    }
}
