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

namespace WinForge.GUI.Services;

/// <summary>
/// The Chocolatey program that may be run. Both values empty: Chocolatey is absent.
/// </summary>
/// <param name="Path">Full path of the program to run, exactly as to be started.</param>
/// <param name="Refusal">Whole sentence for the user: a program is there and is not run.</param>
public readonly record struct ChocolateyProgram(string? Path, string? Refusal);

/// <summary>
/// The only way the application learns which Chocolatey it may run.
/// </summary>
public interface IChocolateyProgramService
{
    /// <summary>
    /// Looks for Chocolatey through PATH and, in an elevated process, judges what was found.
    /// Judged again on each call: a repaired folder is accepted at the next one.
    /// </summary>
    ChocolateyProgram Find();
}
