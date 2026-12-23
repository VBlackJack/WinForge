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
using System.Security.AccessControl;
using System.Text;
using System.Text.Json;
using WinForge.GUI.Services;
using WinForge.GUI.Tests.TestInfrastructure;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.Tests;

/// <summary>
/// The engine and the application judge with the same rules: the same descriptors, folders and
/// PATH values are given to Core/ChocolateyTrust.psm1 and to the service, and must be answered alike.
/// </summary>
public sealed class ChocolateyParityTests : IDisposable
{
    private const int ShellTimeoutMs = 180000;
    private const string Extensions = ".COM;.EXE;.BAT;.CMD";
    private const string HostileExtensions = @"\..\cmd.exe;.COM;.EXE";
    private const string Users = "S-1-5-32-545";

    // Static text: every path travels in the case file.
    private const string EngineScript = """
        param([string]$CaseFile, [string]$ResultFile)
        $ErrorActionPreference = 'Stop'
        $cases = Get-Content -LiteralPath $CaseFile -Raw -Encoding UTF8 | ConvertFrom-Json
        Import-Module (Join-Path $cases.repository 'Core\Localization.psm1')
        Initialize-Localization -Locale 'en'
        Import-Module (Join-Path $cases.repository 'Core\DirectoryTrust.psm1')
        Import-Module (Join-Path $cases.repository 'Core\ChocolateyTrust.psm1')
        & (Get-Module DirectoryTrust) { param($sids) $script:AdministratorSids = [string[]]@($sids) } $cases.administrators
        & (Get-Module ChocolateyTrust) {
            param($sids)
            $script:ChocolateyTrustedSids = [string[]]@($sids)
            function script:Test-ElevatedProcess { $script:ParityElevated }
            # The variables of this process are not under test
            function script:Set-ChocolateyProcessInstall { param($Value) }
        } $cases.trusted

        $rules = foreach ($rule in $cases.rules) {
            $check = @{
                Descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new([string]$rule.sddl)
                TrustedSid = [string[]]@($cases.ruleTrusted)
                DeniedMask = [int]$rule.mask
                SkipInheritOnly = [bool]$rule.skipInheritOnly
                AllowAdministratorOwner = [bool]$rule.administratorOwner
            }
            @(Get-DirectoryTrustViolation @check) -join ','
        }

        $path = $env:PATH
        $extensions = $env:PATHEXT
        $found = foreach ($case in $cases.lookups) {
            & (Get-Module ChocolateyTrust) { param($elevated) $script:ParityElevated = $elevated } ([bool]$case.elevated)
            $env:PATH = $case.path
            $env:PATHEXT = $case.extensions
            $answer = Get-RunnableChocolatey 3>$null 6>$null
            $env:PATH = $path
            $env:PATHEXT = $extensions
            [pscustomobject]@{ path = $answer.Program; refusal = $answer.Refusal }
        }

        [pscustomobject]@{ rules = @($rules); lookups = @($found) } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ResultFile -Encoding UTF8
        """;

    // Engine text, application text, and the named values in the order of the numbered ones.
    private static readonly (string, string, string[])[] RefusalTexts =
    [
        ("refused", "Chocolatey_Refused", ["Error"]),
        ("run_untrusted", "Chocolatey_Refused_Changeable", ["Path", "Accounts", "Folder"]),
        ("run_untrusted_parent", "Chocolatey_Refused_Parent", ["Path", "Accounts", "Folder"]),
        ("run_link", "Chocolatey_Refused_Link", ["Path", "Folder"]),
        ("run_not_local", "Chocolatey_Refused_NotLocal", ["Path"])
    ];

    // None of these is the program: the lookup takes choco.exe only.
    private static readonly (string Folder, string Name)[] OtherNames =
    [
        ("cmd", "choco.cmd"),
        ("bat", "choco.bat"),
        ("com", "choco.com"),
        ("bare", "choco"),
        ("script", "choco.ps1")
    ];

    private static readonly string[] RuleTrusted = ["S-1-5-18", "S-1-5-32-544"];

    private static readonly string[] Descriptors =
    [
        "O:BAD:(A;;FA;;;BA)(A;;FA;;;SY)",
        "O:BUD:(A;;FA;;;BA)",
        "O:BUD:(A;;FA;;;BU)",
        "O:BAD:(A;;0x1301bf;;;BU)(A;;FA;;;WD)(A;;FA;;;BU)",
        "O:BAD:(A;;0x1200a9;;;BU)(D;;FA;;;WD)",
        "O:BA",
        "D:(A;;FA;;;BA)",
        "O:BAD:(A;;FA;;;OW)(A;OICIIO;FA;;;CO)",
        "O:BAD:(A;;FA;;;CO)",
        "O:BAD:(A;OICIIO;FA;;;BU)",
        "O:BAD:(A;;0x6;;;BU)",
        "O:BAD:(A;;0x40;;;BU)",
        "O:BAD:(A;;SD;;;BU)",
        "O:BAD:(A;;GA;;;BU)",
        "O:BAD:(A;;GW;;;BU)",
        "O:BAD:(OA;;CC;bf967aba-0de6-11d0-a285-00aa003049e2;;BU)",
        "O:BAD:(XA;;FA;;;BU;(Member_of {SID(BA)}))"
    ];

    private readonly TestWorkspace _workspace = new();

    // Expanded: %TEMP% may be written with a short name, which the service does not return.
    private readonly string _root;

    public ChocolateyParityTests() => _root = Path.GetFullPath(_workspace.RootPath);

    public void Dispose()
    {
        string link = At("link");
        if (Directory.Exists(link))
        {
            Directory.Delete(link);
        }

        ChocolateyTestFiles.DeleteAmbiguousFolders(_root);
        _workspace.Dispose();
    }

    [Theory]
    [InlineData("pwsh")]
    [InlineData("powershell.exe")]
    public async Task TheEngineAndTheApplication_AnswerAlike(string shell)
    {
        List<Rule> rules = (
            from sddl in Descriptors
            from mask in new[]
            {
                DirectoryTrustRules.ChangeMask,
                DirectoryTrustRules.ReplaceChildMask,
                DirectoryTrustRules.ReplaceChildMask & ~DirectoryTrustRules.DeleteRight
            }
            from skipInheritOnly in new[] { false, true }
            from administratorOwner in new[] { false, true }
            select new Rule(sddl, mask, skipInheritOnly, administratorOwner)).ToList();
        List<Lookup> lookups = BuildFolders();

        (List<string> EngineRules, List<ChocolateyProgram> EngineLookups) engine =
            await AskEngineAsync(shell, Cases(rules, lookups));

        List<string> applicationRules = rules.Select(rule => string.Join(',', DirectoryTrustRules.GetViolations(
            new RawSecurityDescriptor(rule.sddl),
            RuleTrusted,
            rule.mask,
            rule.skipInheritOnly,
            rule.administratorOwner ? () => [Users] : null))).ToList();
        Assert.Equal(applicationRules, engine.EngineRules);

        CultureInfo previous = CultureInfo.CurrentUICulture;
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("en-US");
        try
        {
            for (int index = 0; index < lookups.Count; index++)
            {
                Lookup lookup = lookups[index];
                ChocolateyProgram application = Service(lookup).Find();
                ChocolateyProgram answer = engine.EngineLookups[index];

                Assert.True(
                    string.Equals(application.Path, answer.Path, StringComparison.OrdinalIgnoreCase) &&
                    string.Equals(application.Refusal, answer.Refusal, StringComparison.OrdinalIgnoreCase),
                    $"Case {lookup.name}: application {application}, {shell} {answer}");
            }
        }
        finally
        {
            CultureInfo.CurrentUICulture = previous;
        }
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    public void TheEngineAndTheApplication_RefuseInTheSameWords(string language)
    {
        using JsonDocument locale = JsonDocument.Parse(File.ReadAllText(
            RepositoryPathHelper.FindFile("Config", "Locales", $"{language}.json"), Encoding.UTF8));
        JsonElement texts = locale.RootElement.GetProperty("prerequisites").GetProperty("chocolatey");
        CultureInfo culture = CultureInfo.GetCultureInfo(language);

        foreach ((string engineKey, string resourceKey, string[] values) in RefusalTexts)
        {
            string expected = texts.GetProperty(engineKey).GetString()!;
            for (int index = 0; index < values.Length; index++)
            {
                expected = expected.Replace($"{{{values[index]}}}", $"{{{index}}}", StringComparison.Ordinal);
            }

            Assert.Equal(expected, Loc.ResourceManager.GetString(resourceKey, culture));
        }
    }

    private static object Cases(List<Rule> rules, List<Lookup> lookups) => new
    {
        repository = Path.GetDirectoryName(Path.GetDirectoryName(
            RepositoryPathHelper.FindFile("Core", "ChocolateyTrust.psm1"))),
        trusted = ChocolateyTestFiles.TrustedSids,
        administrators = new[] { Users },
        ruleTrusted = RuleTrusted,
        rules,
        lookups
    };

    private sealed record Rule(string sddl, int mask, bool skipInheritOnly, bool administratorOwner);

    private sealed record Lookup(string name, string path, bool elevated, string extensions);

    private static ChocolateyProgramService Service(Lookup lookup) => new(null, new ChocolateyHost
    {
        IsElevated = () => lookup.elevated,
        ReadVariable = name => name == "PATH" ? lookup.path : lookup.extensions,
        ReadMachineInstallFolder = () => null,
        ApplyInstallFolder = _ => { },
        TrustedSids = ChocolateyTestFiles.TrustedSids,
        ReadAdministrators = _ => [Users]
    });

    private string At(params string[] parts) => Path.Join([_root, .. parts]);

    private string Program(string folder, string name, bool restrict = true)
    {
        string program = ChocolateyTestFiles.WriteProgram(At(folder), "x", name);
        if (restrict)
        {
            ChocolateyTestFiles.Restrict(At(folder));
            ChocolateyTestFiles.Restrict(program);
        }

        return program;
    }

    private List<Lookup> BuildFolders()
    {
        // A program where the working directory of the engine is, for the relative entries.
        ChocolateyTestFiles.WriteProgram(_root, "x", "choco.exe");
        Program("trusted", "choco.exe");
        Program("second", "choco.exe");
        foreach ((string folder, string name) in OtherNames)
        {
            Program(folder, name);
        }

        Directory.CreateDirectory(At("folder", "choco.exe"));

        Program("open-program", "choco.exe");
        ChocolateyTestFiles.Restrict(At("open-program", "choco.exe"), ChocolateyTestFiles.EveryoneSid);
        Program("open-folder", "choco.exe");
        ChocolateyTestFiles.Restrict(At("open-folder"), ChocolateyTestFiles.EveryoneSid);
        Program(Path.Join("open-parent", "inner"), "choco.exe");
        ChocolateyTestFiles.Restrict(At("open-parent"), ChocolateyTestFiles.EveryoneSid, FileSystemRights.DeleteSubdirectoriesAndFiles);

        foreach (string shim in new[] { "shim-trusted", "shim-folder", "shim-target" })
        {
            Program(shim, "choco.exe");
            Program(Path.Join(shim, "bin"), "choco.exe");
        }

        ChocolateyTestFiles.Restrict(At("shim-folder"), ChocolateyTestFiles.EveryoneSid, FileSystemRights.CreateFiles);
        ChocolateyTestFiles.Restrict(At("shim-folder", "bin"));
        ChocolateyTestFiles.Restrict(At("shim-target", "choco.exe"), ChocolateyTestFiles.EveryoneSid);

        using (Process mklink = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{At("link")}\" \"{At("trusted")}\"")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true
        })!)
        {
            mklink.WaitForExit();
        }

        (string Name, string Entry)[] ambiguous = ChocolateyTestFiles.WriteAmbiguousEntries(_root);
        Program(".tools", "choco.exe");
        Program("my.tools v1.2", "choco.exe");

        // The program above is planted open: only a shim folder has it judged.
        string[] shimNames = ["bin", "redirects", "tools-folder"];
        foreach (string name in shimNames)
        {
            string above = $"above-{name}";
            Program(above, "choco.exe");
            Program(Path.Join(above, name), "choco.exe");
            ChocolateyTestFiles.Restrict(At(above, "choco.exe"), ChocolateyTestFiles.EveryoneSid);
        }

        List<Lookup> lookups = [];
        foreach (bool elevated in new[] { false, true })
        {
            void AddWith(string extensions, string name, params string[] entries)
                => lookups.Add(new Lookup($"{name}, elevated {elevated}", string.Join(';', entries), elevated, extensions));

            void Add(string name, params string[] entries) => AddWith(Extensions, name, entries);

            Add("nothing", At("nothing"));
            Add("trusted", At("trusted"));
            Add("first folder wins", At("second"), At("trusted"));
            foreach ((string folder, string name) in OtherNames)
            {
                Add($"{name} passed over", At(folder), At("trusted"));
            }

            Add("folder of that name", At("folder"), At("trusted"));
            Add("quoted", $"\"{At("trusted")}\"", At("second"));
            Add("padded before", " " + At("trusted"), At("second"));
            Add("padded after", At("trusted") + " ", At("second"));
            Add("relative", "trusted", At("second"));
            Add("dot relative", @".\trusted", At("second"));
            Add("current folder", ".", At("second"));
            Add("no drive", At("trusted")[2..], At("second"));
            Add("drive relative", At("trusted")[..2] + "trusted", At("second"));
            Add("missing share", @"\\localhost\winforge-no-such-share", At("second"));
            Add("object manager prefix", @"\??\" + At("trusted"), At("second"));
            AddWith(string.Empty, "empty PATHEXT", At("second"));
            string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
            AddWith(HostileExtensions, "hostile PATHEXT", system, At("trusted"));
            AddWith(HostileExtensions, "hostile PATHEXT, nothing", system, At("nothing"));
            foreach ((string name, string entry) in ambiguous)
            {
                Add(name, entry, At("trusted"));
            }

            foreach (string name in shimNames)
            {
                Add($"program above {name}", At($"above-{name}", name));
            }

            Add("leading dot", At(".tools"));
            Add("dots and spaces inside", At("my.tools v1.2"));
            Add("trailing separator", At("trusted") + "\\");
            Add("open program", At("open-program"));
            Add("open folder", At("open-folder"));
            Add("open parent", At("open-parent", "inner"));
            Add("shim", At("shim-trusted", "bin"));
            Add("shim folder", At("shim-folder", "bin"));
            Add("shim target", At("shim-target", "bin"));
            Add("link", At("link"));
        }

        return lookups;
    }

    private async Task<(List<string>, List<ChocolateyProgram>)> AskEngineAsync(string shell, object cases)
    {
        string script = At("engine.ps1");
        string caseFile = At("cases.json");
        string resultFile = At("result.json");
        File.WriteAllText(script, EngineScript, Encoding.UTF8);
        File.WriteAllText(caseFile, JsonSerializer.Serialize(cases), Encoding.UTF8);

        ProcessStartInfo startInfo = new(shell)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            // Relative PATH entries resolve from here, where they name an existing folder.
            WorkingDirectory = _root
        };
        // Windows PowerShell must not load the modules of PowerShell 7.
        startInfo.Environment.Remove("PSModulePath");
        startInfo.Environment["LOCALAPPDATA"] = At("appdata");
        foreach (string argument in new[]
        {
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script, caseFile, resultFile
        })
        {
            startInfo.ArgumentList.Add(argument);
        }

        using Process process = Process.Start(startInfo)!;
        Task<string> output = process.StandardOutput.ReadToEndAsync();
        Task<string> error = process.StandardError.ReadToEndAsync();
        using CancellationTokenSource timeout = new(ShellTimeoutMs);
        try
        {
            await process.WaitForExitAsync(timeout.Token);
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);
            throw new TimeoutException($"{shell} did not answer in time.");
        }

        Assert.True(File.Exists(resultFile), $"{shell}: {await error}{await output}");
        using JsonDocument result = JsonDocument.Parse(File.ReadAllText(resultFile));
        return (
            result.RootElement.GetProperty("rules").EnumerateArray().Select(item => item.GetString()!).ToList(),
            result.RootElement.GetProperty("lookups").EnumerateArray()
                .Select(item => new ChocolateyProgram(
                    item.GetProperty("path").GetString(), item.GetProperty("refusal").GetString()))
                .ToList());
    }
}
