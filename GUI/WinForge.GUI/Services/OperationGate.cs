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
/// One operation on the machine at a time, across the pages that start one.
/// Used on the UI thread only.
/// </summary>
public sealed class OperationGate
{
    private object? _owner;

    /// <summary>Raised when the gate is taken or released.</summary>
    public event EventHandler? Changed;

    /// <summary>Whether someone other than <paramref name="candidate"/> holds the gate.</summary>
    public bool IsHeldByAnother(object candidate) => _owner is not null && !ReferenceEquals(_owner, candidate);

    /// <summary>Takes the gate; false when another owner holds it.</summary>
    public bool TryEnter(object owner)
    {
        if (IsHeldByAnother(owner))
        {
            return false;
        }

        if (_owner is null)
        {
            _owner = owner;
            Changed?.Invoke(this, EventArgs.Empty);
        }

        return true;
    }

    /// <summary>Releases the gate when <paramref name="owner"/> holds it.</summary>
    public void Exit(object owner)
    {
        if (ReferenceEquals(_owner, owner))
        {
            _owner = null;
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }
}
