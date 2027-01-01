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

namespace WinForge.GUI.Services.ReleaseAges;

/// <summary>The answer to "when was this version released".</summary>
/// <param name="Answered">False after a call that failed or timed out: it is worth asking again.</param>
/// <param name="ReleaseDate">The date, when there is one.</param>
public readonly record struct ReleaseDateAnswer(bool Answered, DateOnly? ReleaseDate);

/// <summary>Where the release date of a version comes from.</summary>
public interface IReleaseDateSource
{
    Task<ReleaseDateAnswer> AskAsync(
        string appId,
        string version,
        TimeSpan timeout,
        CancellationToken cancellationToken);
}
