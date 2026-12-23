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
/// Opens links, logs and folders for the user.
/// </summary>
/// <remarks>
/// WinForge runs elevated: what it opens is handed to the user's own desktop, which opens
/// it without administrator rights. A failure is thrown with a reason the page can show.
/// </remarks>
public interface IDesktopOpener
{
    /// <summary>Opens an absolute http or https address.</summary>
    void OpenLink(string address);

    /// <summary>Opens an existing file or folder given by its full path.</summary>
    void OpenPath(string path);
}
