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

// Adapted from UniGetUI (https://github.com/Devolutions/UniGetUI), MIT License,
// Copyright (c) 2025 Martí Climent. See THIRD-PARTY-NOTICES.txt.

namespace WinForge.GUI.Services.LockedFiles;

/// <summary>
/// A program that uses a file, as the Windows Restart Manager reports it.
/// </summary>
/// <param name="ProcessId">The process identifier.</param>
/// <param name="AppName">The friendly name, empty when Windows gives none.</param>
/// <param name="ExecutableName">The executable name, empty when the process cannot be read.</param>
/// <param name="IsService">Whether it is a Windows service.</param>
internal sealed record LockingProcess(int ProcessId, string AppName, string ExecutableName, bool IsService);
