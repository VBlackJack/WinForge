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

using System.Text.Json;
using WinForge.GUI.Models;
using WinForge.GUI.Services.PowerShell;

namespace WinForge.GUI.Services;

public sealed class ScheduledDeploymentService : IScheduledDeploymentService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private readonly IPowerShellBridge _powerShellBridge;
    private readonly IRepositoryPathService _pathService;

    public ScheduledDeploymentService(IPowerShellBridge powerShellBridge, IRepositoryPathService? pathService = null)
    {
        _powerShellBridge = powerShellBridge;
        _pathService = pathService ?? new RepositoryPathService();
    }

    public async Task<ScheduledDeploymentAvailability> GetAvailabilityAsync(CancellationToken cancellationToken = default)
    {
        string result = await RunAsync($@"
@{{
    TaskSchedulerAvailable = Test-ScheduledTasksAvailable 6>$null
    IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}} | ConvertTo-Json -Compress
", cancellationToken);

        if (string.IsNullOrWhiteSpace(result))
        {
            return new ScheduledDeploymentAvailability(false, false);
        }

        ScheduledDeploymentAvailability? availability = JsonSerializer.Deserialize<ScheduledDeploymentAvailability>(result, JsonOptions);
        return availability ?? new ScheduledDeploymentAvailability(false, false);
    }

    public async Task<IReadOnlyList<ScheduledDeploymentModel>> GetScheduledDeploymentsAsync(CancellationToken cancellationToken = default)
    {
        string result = await RunAsync($@"
Get-ScheduledDeployment 6>$null | ForEach-Object {{
    @{{
        Id = $_.Id
        ProfileName = $_.ProfileName
        ScheduledTime = $_.ScheduledTime.ToString('o')
        TriggerType = $_.TriggerType
        Status = $_.Status
        CreatedBy = $_.CreatedBy
        CreatedAt = $_.CreatedAt.ToString('o')
        LastRunTime = if ($_.LastRunTime -and $_.LastRunTime -ne [datetime]::MinValue) {{ $_.LastRunTime.ToString('o') }} else {{ $null }}
        LastRunResult = $_.LastRunResult
        NeedsRecreation = [bool]$_.NeedsRecreation
        RecreationReason = [string]$_.RecreationReason
        EngineOutdated = [bool]$_.EngineOutdated
        DaysOfWeek = @($_.Options.DaysOfWeek | Where-Object {{ $_ }})
    }}
}} | ConvertTo-Json -Compress
", cancellationToken);

        if (string.IsNullOrWhiteSpace(result) || string.Equals(result.Trim(), "null", StringComparison.OrdinalIgnoreCase))
        {
            return [];
        }

        string trimmed = result.TrimStart();
        List<ScheduledDeploymentJson>? deployments = trimmed.StartsWith('[')
            ? JsonSerializer.Deserialize<List<ScheduledDeploymentJson>>(result, JsonOptions)
            : DeserializeSingleDeployment(result);

        return deployments?.Select(MapToModel).ToList() ?? [];
    }

    public async Task<string?> CreateScheduledDeploymentAsync(
        string profileName,
        DateTime scheduledTime,
        ScheduledTriggerType triggerType,
        CancellationToken cancellationToken = default)
    {
        string escapedProfile = PowerShellValidation.EscapeSingleQuoted(profileName);
        string triggerTypeText = PowerShellValidation.EscapeSingleQuoted(triggerType.ToString());
        string scheduledTimeText = PowerShellValidation.EscapeSingleQuoted(scheduledTime.ToString("o"));
        string userProfiles = PowerShellValidation.EscapeSingleQuoted(_pathService.UserProfilesDirectory);
        string defaults = PowerShellValidation.EscapeSingleQuoted(_pathService.DefaultProfilesDirectory);

        // Without a day the engine takes Monday
        string daysArgument = triggerType == ScheduledTriggerType.Weekly
            ? $" -DaysOfWeek '{scheduledTime.DayOfWeek}'"
            : string.Empty;

        string result = await RunAsync($@"
$deployment = New-ScheduledDeployment -ProfileName '{escapedProfile}' -ProfileDirectories @('{userProfiles}', '{defaults}') -ScheduledTime ([datetime]'{scheduledTimeText}') -TriggerType '{triggerTypeText}'{daysArgument} 6>$null
@{{
    Success = $true
    Id = $deployment.Id
}} | ConvertTo-Json -Compress
", cancellationToken);

        return ReadId(result);
    }

    private static string? ReadId(string result)
    {
        if (string.IsNullOrWhiteSpace(result))
        {
            return null;
        }

        using JsonDocument document = JsonDocument.Parse(result);
        return document.RootElement.TryGetProperty("Success", out JsonElement successProp)
            && successProp.GetBoolean()
            && document.RootElement.TryGetProperty("Id", out JsonElement idProp)
            ? idProp.GetString()
            : null;
    }

    public Task RemoveScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default)
    {
        string escapedId = PowerShellValidation.EscapeSingleQuoted(id);
        return RunAsync($@"
Remove-ScheduledDeployment -Id '{escapedId}' -Force
", cancellationToken);
    }

    public Task StartScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default)
    {
        string escapedId = PowerShellValidation.EscapeSingleQuoted(id);
        return RunAsync($@"
Start-ScheduledDeployment -Id '{escapedId}'
", cancellationToken);
    }

    public async Task<ScheduleUpdateResult> UpdateScheduledDeploymentAsync(string id, CancellationToken cancellationToken = default)
    {
        string escapedId = PowerShellValidation.EscapeSingleQuoted(id);
        string result = await RunAsync($@"
$deployment = Update-ScheduledDeployment -Id '{escapedId}' 6>$null
@{{
    Success = $true
    Id = $deployment.Id
    Warning = [string]$deployment.UpdateWarning
}} | ConvertTo-Json -Compress
", cancellationToken);

        return new ScheduleUpdateResult(ReadId(result), ReadWarning(result));
    }

    private static string ReadWarning(string result)
    {
        if (string.IsNullOrWhiteSpace(result))
        {
            return string.Empty;
        }

        using JsonDocument document = JsonDocument.Parse(result);
        return document.RootElement.TryGetProperty("Warning", out JsonElement warning)
            ? warning.GetString() ?? string.Empty
            : string.Empty;
    }

    /// <summary>
    /// Runs engine commands and returns their JSON answer, without any progress text.
    /// A refusal of the engine comes back as an exception that carries its message.
    /// </summary>
    private async Task<string> RunAsync(string body, CancellationToken cancellationToken)
    {
        // Left to itself, PowerShell reports an error as serialized XML on the error stream.
        string output = await _powerShellBridge.ExecuteCommandAsync($@"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
try {{
    {GetModuleImportScript()}
{body}
}} catch {{
    if ({PowerShellExecutionPolicy.BlockedCondition}) {{ throw }}
    @{{ Success = $false; Error = $_.Exception.Message }} | ConvertTo-Json -Compress
}}
", cancellationToken) ?? string.Empty;

        string answer = output.Split('\n', StringSplitOptions.TrimEntries)
            .LastOrDefault(line => line.StartsWith('{') || line.StartsWith('[')) ?? string.Empty;
        ThrowIfRefused(answer);
        return answer;
    }

    private static void ThrowIfRefused(string answer)
    {
        if (!answer.StartsWith('{'))
        {
            return;
        }

        using JsonDocument document = JsonDocument.Parse(answer);
        if (document.RootElement.TryGetProperty("Error", out JsonElement error))
        {
            throw new InvalidOperationException(error.GetString());
        }
    }

    private string GetModuleImportScript()
    {
        string repoRoot = PowerShellValidation.EscapeSingleQuoted(_powerShellBridge.RepositoryRoot);
        return $"Import-Module (Join-Path '{repoRoot}' 'Modules\\ScheduledDeployment.psm1') -Force -ErrorAction Stop 6>$null";
    }

    private static List<ScheduledDeploymentJson>? DeserializeSingleDeployment(string json)
    {
        ScheduledDeploymentJson? deployment = JsonSerializer.Deserialize<ScheduledDeploymentJson>(json, JsonOptions);
        return deployment == null ? null : [deployment];
    }

    private static ScheduledDeploymentModel MapToModel(ScheduledDeploymentJson json)
    {
        ScheduledDeploymentStatus status = json.Status?.ToLowerInvariant() switch
        {
            "pending" => ScheduledDeploymentStatus.Pending,
            "running" => ScheduledDeploymentStatus.Running,
            "completed" => ScheduledDeploymentStatus.Completed,
            "failed" => ScheduledDeploymentStatus.Failed,
            "cancelled" => ScheduledDeploymentStatus.Cancelled,
            _ => ScheduledDeploymentStatus.Unknown
        };

        ScheduledTriggerType triggerType = json.TriggerType?.ToLowerInvariant() switch
        {
            "onetime" => ScheduledTriggerType.OneTime,
            "daily" => ScheduledTriggerType.Daily,
            "weekly" => ScheduledTriggerType.Weekly,
            "atstartup" => ScheduledTriggerType.AtStartup,
            "atlogon" => ScheduledTriggerType.AtLogon,
            _ => ScheduledTriggerType.OneTime
        };

        return new ScheduledDeploymentModel
        {
            Id = json.Id ?? string.Empty,
            ProfileName = json.ProfileName ?? string.Empty,
            ScheduledTime = DateTime.TryParse(json.ScheduledTime, out DateTime scheduledTime) ? scheduledTime : DateTime.Now,
            TriggerType = triggerType,
            Status = status,
            CreatedBy = json.CreatedBy ?? string.Empty,
            CreatedAt = DateTime.TryParse(json.CreatedAt, out DateTime createdAt) ? createdAt : DateTime.Now,
            LastRunTime = DateTime.TryParse(json.LastRunTime, out DateTime lastRunTime) ? lastRunTime : null,
            LastRunResult = json.LastRunResult,
            NeedsRecreation = json.NeedsRecreation,
            RecreationReason = json.RecreationReason ?? string.Empty,
            EngineOutdated = json.EngineOutdated,
            DaysOfWeek = triggerType == ScheduledTriggerType.Weekly ? ParseDays(json.DaysOfWeek) : []
        };
    }

    // A schedule saved without a day was registered for Monday by the engine
    private static DayOfWeek[] ParseDays(IReadOnlyList<string>? names)
    {
        DayOfWeek[] days = (names ?? [])
            .Select(name => Enum.TryParse(name, ignoreCase: true, out DayOfWeek day) ? day : (DayOfWeek?)null)
            .OfType<DayOfWeek>()
            .ToArray();

        return days.Length > 0 ? days : [DayOfWeek.Monday];
    }

    private sealed class ScheduledDeploymentJson
    {
        public string? Id { get; set; }
        public string? ProfileName { get; set; }
        public string? ScheduledTime { get; set; }
        public string? TriggerType { get; set; }
        public string? Status { get; set; }
        public string? CreatedBy { get; set; }
        public string? CreatedAt { get; set; }
        public string? LastRunTime { get; set; }
        public string? LastRunResult { get; set; }
        public bool NeedsRecreation { get; set; }
        public string? RecreationReason { get; set; }
        public bool EngineOutdated { get; set; }
        public List<string>? DaysOfWeek { get; set; }
    }
}
