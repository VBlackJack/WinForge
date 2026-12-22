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
/// No code of the application may start the bare name choco: PATH also holds folders of
/// the user, so every process gets the judged path.
/// </summary>
public sealed class ChocolateyLiteralGuardTests
{
    // The name of a source read from a text, the service that looks the program up, and the
    // logical name above the command runner.
    private static readonly string[] NamedFiles =
    [
        Path.Join("Models", "InstallationMethod.cs"),
        Path.Join("Services", "ChocolateyProgramService.cs"),
        Path.Join("Services", "Implementations", "ApplicationManagementServiceImpl.cs")
    ];

    // A literal that names the program, or a script line that runs it.
    private static readonly Regex ProgramLiteral = new(
        """"choco(\.exe)?["\s]|(^|=|\(|\||;|&)\s*choco(\.exe)?\s+(--?[a-z]|list\b|install\b|upgrade\b|uninstall\b|search\b)"""",
        RegexOptions.IgnoreCase,
        TimeSpan.FromSeconds(1));

    private static readonly Regex StartedByName = new(
        """(\bFileName\s*=|ProcessStartInfo\(|Process\.Start\()\s*"choco""",
        RegexOptions.IgnoreCase,
        TimeSpan.FromSeconds(1));

    [Fact]
    public void NoFileNamesTheProgramOutsideTheNamedOnes()
    {
        List<(string Path, string[] Lines)> sources = Sources().ToList();

        List<string> found = sources
            .Where(source => !NamedFiles.Contains(source.Path, StringComparer.OrdinalIgnoreCase))
            .SelectMany(source => Find(source.Path, source.Lines, ProgramLiteral))
            .ToList();

        Assert.Empty(found);
        Assert.Empty(sources.SelectMany(source => Find(source.Path, source.Lines, StartedByName)));
    }

    [Fact]
    public void TheScanReachesSubfolders()
    {
        Assert.Contains(
            Sources(),
            source => source.Path == Path.Join("Services", "Implementations", "ApplicationManagementServiceImpl.cs"));
    }

    [Theory]
    [InlineData("""    FileName = "choco",""")]
    [InlineData("""    RunProcessSync("choco.exe", "--version");""")]
    [InlineData("""    $ver = choco --version 2>$null""")]
    [InlineData("""    Process.Start("choco list");""")]
    public void TheGuardFindsAPlantedUse(string line)
    {
        Assert.Single(Find("planted.cs", [line], ProgramLiteral));
    }

    private static IEnumerable<string> Find(string path, string[] lines, Regex pattern)
        => lines
            .Select((line, index) => (line, index))
            .Where(item => !item.line.TrimStart().StartsWith("//", StringComparison.Ordinal) && pattern.IsMatch(item.line))
            .Select(item => $"{path}:{item.index + 1}: {item.line.Trim()}");

    private static IEnumerable<(string Path, string[] Lines)> Sources()
    {
        string root = RepositoryPathHelper.FindDirectory("GUI", "WinForge.GUI");
        string[] built = ["bin", "obj"];
        return Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories)
            .Select(file => Path.GetRelativePath(root, file))
            .Where(file => !built.Contains(file.Split(Path.DirectorySeparatorChar)[0], StringComparer.OrdinalIgnoreCase))
            .Select(file => (file, File.ReadAllLines(Path.Join(root, file))));
    }
}
