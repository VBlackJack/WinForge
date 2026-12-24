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
using WinForge.GUI.Models;
using WinForge.GUI.Services;

namespace WinForge.GUI.Tests;

/// <summary>
/// The applications a schedule has no source for once those of one account are left out.
/// </summary>
public sealed class OneAccountSourcesTests : IDisposable
{
    private readonly TestWorkspace _workspace = new TestWorkspace();

    public void Dispose() => _workspace.Dispose();

    [Theory]
    [InlineData("Chocolatey", true)]
    [InlineData("Winget, Chocolatey", true)]
    [InlineData("Winget, Chocolatey, Direct", true)]
    [InlineData("Winget", true)]
    public async Task AListedApplication_IsNamedWhateverItsOtherSources(string sources, bool named)
    {
        IReadOnlyList<string> names = await Names(
            """{ "oneAccountSources": { "sources": ["Chocolatey", "DirectDownload"], "outOfReach": ["Tool"] } }""",
            sources);

        Assert.Equal(named, names.Count == 1);
    }

    [Fact]
    public async Task ASourceTheScheduleDoesNotLeaveOut_SparesIt()
        => Assert.Empty(await Names(
            """{ "oneAccountSources": { "sources": ["Chocolatey"], "outOfReach": ["Tool"] } }""",
            "Winget, Direct"));

    [Theory]
    [InlineData("{}")]
    [InlineData("[]")]
    [InlineData("""{ "oneAccountSources": [] }""")]
    [InlineData("""{ "oneAccountSources": { "outOfReach": ["Tool"] } }""")]
    [InlineData("""{ "oneAccountSources": { "sources": "Chocolatey", "outOfReach": ["Tool"] } }""")]
    [InlineData("""{ "oneAccountSources": { "sources": [], "outOfReach": [1] } }""")]
    public async Task AnAbsentOrMalformedKey_NamesNobody(string file)
        => Assert.Empty(await Names(file, "Chocolatey"));

    private async Task<IReadOnlyList<string>> Names(string file, string sources)
    {
        string config = Path.Join(_workspace.RepositoryRoot, "Config");
        Directory.CreateDirectory(config);
        File.WriteAllText(Path.Join(config, ScheduleCoverage.ListFileName), file);
        ApplicationModel app = new ApplicationModel { AppId = "Tool", Name = "Tool", Sources = sources };

        return ScheduleCoverage.NamesOutOfReach(
            [app], [app], new HashSet<string>(),
            await ScheduleCoverage.ReadOneAccountAsync(_workspace.RepositoryRoot));
    }
}
