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

using System.Text;
using System.Text.Json;
using Moq;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Tests.TestInfrastructure;

/// <summary>
/// The update path with scripted package managers: no process is started.
/// </summary>
internal sealed class ScriptedUpdateService : ApplicationManagementServiceImpl
{
    public const string AppId = "ExampleApp";
    public const string BothSources = """{ "Sources": { "Winget": "Example.Package", "Chocolatey": "example" } }""";

    private DateTimeOffset _now = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);

    private ScriptedUpdateService(IApplicationCacheService cache, TimeSpan timeLimit)
        : base(
            Mock.Of<IRepositoryPathService>(),
            Mock.Of<IPowerShellExecutionService>(x => x.InstallationTimeoutMs == (int)timeLimit.TotalMilliseconds),
            cache,
            Mock.Of<IApplicationDetectionService>(),
            Mock.Of<IApplicationLauncher>())
    {
        Clock = () => _now;
    }

    public static TimeSpan DefaultTimeLimit { get; } = TimeSpan.FromMinutes(45);

    /// <summary>How long every command takes on the scripted clock.</summary>
    public TimeSpan CommandDuration { get; set; }

    /// <summary>The waits asked for; none is really waited.</summary>
    public List<TimeSpan> Delays { get; } = new();

    /// <summary>The time each command was given.</summary>
    public List<TimeSpan?> TimesLeft { get; } = new();

    /// <summary>The programs and arguments run, in order.</summary>
    public List<string> Commands { get; } = new();

    /// <summary>What the commands answer, in order.</summary>
    public Queue<VendorCommandResult> Results { get; } = new();

    public static ApplicationModel App()
        => new ApplicationModel { AppId = AppId, Name = AppId, Status = ApplicationStatus.UpdateAvailable };

    public static ScriptedUpdateService Create(string json, params int[] exitCodes)
        => Create(json, DefaultTimeLimit, exitCodes);

    public static ScriptedUpdateService Create(string json, TimeSpan timeLimit, params int[] exitCodes)
    {
        using JsonDocument document = JsonDocument.Parse(json);
        JsonElement data = document.RootElement.Clone();
        Mock<IApplicationCacheService> cache = new Mock<IApplicationCacheService>();
        cache.Setup(x => x.EnsureApplicationsCacheAsync()).Returns(Task.CompletedTask);
        cache.Setup(x => x.TryGetApplicationData(AppId, out data)).Returns(true);

        ScriptedUpdateService service = new ScriptedUpdateService(cache.Object, timeLimit);
        foreach (int exitCode in exitCodes)
        {
            service.Results.Enqueue(new VendorCommandResult(exitCode == 0, exitCode, string.Empty));
        }

        return service;
    }

    private protected override Task<VendorCommandResult> RunVendorUpdateCommandAsync(
        string command,
        string arguments,
        StringBuilder logBuilder)
    {
        Commands.Add($"{command} {arguments}");
        TimesLeft.Add(UpdateTimeLeft);
        _now += CommandDuration;
        return Task.FromResult(Results.Dequeue());
    }

    protected override Task DelayAsync(TimeSpan delay)
    {
        Delays.Add(delay);
        _now += delay;
        return Task.CompletedTask;
    }
}
