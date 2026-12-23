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

using WinForge.GUI.Models;

namespace WinForge.GUI.Services;

/// <summary>
/// Service for showing the application editor dialog behind a ViewModel-safe abstraction.
/// </summary>
public interface IApplicationEditorDialogService
{
    /// <summary>
    /// Whether the editor writes the application itself before returning it.
    /// </summary>
    bool SavesApplication { get; }

    /// <summary>
    /// Shows the add application editor and returns the saved application, or null when cancelled.
    /// </summary>
    Task<EditableApplicationModel?> ShowAddDialogAsync(EditableApplicationModel? initialApplication = null);

    /// <summary>
    /// Shows the edit application editor and returns the saved application, or null when cancelled.
    /// </summary>
    Task<EditableApplicationModel?> ShowEditDialogAsync(EditableApplicationModel application);
}
