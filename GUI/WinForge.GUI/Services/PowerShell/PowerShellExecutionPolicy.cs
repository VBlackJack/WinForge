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

using System.Text.RegularExpressions;

namespace WinForge.GUI.Services.PowerShell;

/// <summary>
/// Execution policy used to start the product's PowerShell scripts, and diagnosis of the
/// case where Windows refuses to run them anyway.
/// </summary>
internal static class PowerShellExecutionPolicy
{
    /// <summary>
    /// Process-scope policy passed to every PowerShell process the GUI starts with a script.
    /// </summary>
    /// <remarks>
    /// The scripts are the product's own files. Extracted from a downloaded ZIP they carry a
    /// mark of the web, and a stricter process policy then refuses to import the unsigned
    /// modules. Execution policy is not a security boundary, and a machine or user policy set
    /// by an administrator through group policy still takes precedence over this value.
    /// </remarks>
    public const string ProcessScopePolicy = "Bypass";

    /// <summary>
    /// Line a script writes when it catches an execution policy refusal. Error messages are
    /// localized by PowerShell, so the script classifies the error record and reports this.
    /// </summary>
    public const string BlockedMarker = "___EXECUTION_POLICY_BLOCKED___";

    /// <summary>
    /// PowerShell condition, valid inside a catch block, that is true for a policy refusal.
    /// </summary>
    public const string BlockedCondition =
        "$_.FullyQualifiedErrorId -match '^UnauthorizedAccess(,|$)' -and " +
        "$_.Exception -is [System.Management.Automation.PSSecurityException]";

    // The label and the error id are not localized. A file access denial has a different
    // id (UnauthorizedAccessException) and must not match.
    private static readonly Regex BlockedErrorIdPattern = new Regex(
        @"FullyQualifiedErrorId\s*:\s*UnauthorizedAccess(?![A-Za-z])",
        RegexOptions.Compiled);

    /// <summary>
    /// Wraps a script body so that a policy refusal is reported before the error propagates.
    /// </summary>
    public static string ReportIfBlocked(string body)
        => $@"
try {{
    {body}
}} catch {{
    if ({BlockedCondition}) {{ Write-Output '{BlockedMarker}' }}
    throw
}}
";

    /// <summary>
    /// Tells whether process output or error text reports an execution policy refusal.
    /// </summary>
    public static bool IsBlocked(string? text)
        => !string.IsNullOrEmpty(text) &&
           (text.Contains(BlockedMarker, StringComparison.Ordinal) || BlockedErrorIdPattern.IsMatch(text));
}
