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

namespace WinForge.GUI.UITests;

/// <summary>
/// Drives the executable of a release package instead of the build output.
/// </summary>
internal static class PackageMode
{
    public const string ExecutableVariable = "WINFORGE_UIA_PACKAGE_EXE";
    public const string PreviousExecutableVariable = "WINFORGE_UIA_PREVIOUS_EXE";
    private const string DisposableComputerVariable = "WINFORGE_UIA_DISPOSABLE_COMPUTER";

    /// <summary>Full path of the packaged executable, or null outside package mode.</summary>
    public static string? ExecutablePath => ReadPath(ExecutableVariable);

    /// <summary>Full path of the executable of the previous release, or null.</summary>
    public static string? PreviousExecutablePath => ReadPath(PreviousExecutableVariable);

    public static bool IsHostedRunner =>
        Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" &&
        Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted";

    /// <summary>
    /// Package mode overwrites the settings and profiles of the current user: only a
    /// GitHub-hosted runner, or a machine named explicitly, accepts that.
    /// </summary>
    public static void RequireDisposableMachine()
    {
        bool named = string.Equals(
            Environment.GetEnvironmentVariable(DisposableComputerVariable),
            Environment.MachineName,
            StringComparison.OrdinalIgnoreCase);
        if (!IsHostedRunner && !named)
        {
            throw new InvalidOperationException(
                $"Package mode overwrites user data. Run it on a GitHub-hosted runner, or set {DisposableComputerVariable} to the name of a disposable machine.");
        }
    }

    private static string? ReadPath(string variable)
    {
        string? path = Environment.GetEnvironmentVariable(variable);
        return string.IsNullOrWhiteSpace(path) ? null : System.IO.Path.GetFullPath(path);
    }
}
