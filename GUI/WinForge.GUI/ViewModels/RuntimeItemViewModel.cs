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

using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using WinForge.GUI.Models;
using WinForge.GUI.Services;
using WinForge.GUI.Services.Coordinators;
using Loc = WinForge.GUI.Resources.Resources;

namespace WinForge.GUI.ViewModels;

/// <summary>What is known of one runtime.</summary>
public enum RuntimeState
{
    /// <summary>Not looked for yet.</summary>
    Checking,

    /// <summary>Found on this PC.</summary>
    Installed,

    /// <summary>Looked for and not found.</summary>
    Missing,

    /// <summary>The detection could not tell.</summary>
    Unknown,

    /// <summary>Being installed.</summary>
    Installing,

    /// <summary>The installation failed.</summary>
    Failed
}

/// <summary>
/// One line of the runtime list of the prerequisites page.
/// </summary>
public partial class RuntimeItemViewModel : ObservableObject
{
    private string? _version;

    /// <summary>Initializes a line, judging the vendor support on the given day.</summary>
    public RuntimeItemViewModel(ApplicationModel application, DateOnly today)
    {
        Application = application ?? throw new ArgumentNullException(nameof(application));
        IsSupported = application.EndOfSupport is not DateOnly lastDay || today <= lastDay;
        SupportText = application.EndOfSupport is DateOnly end
            ? string.Format(
                // Month names follow the language of the text around them.
                Loc.Culture ?? CultureInfo.CurrentUICulture,
                IsSupported ? Loc.Prerequisites_Runtime_SupportedUntil : Loc.Prerequisites_Runtime_UnsupportedSince,
                end)
            : string.Empty;
    }

    /// <summary>The catalogue entry.</summary>
    public ApplicationModel Application { get; }

    /// <summary>Display name.</summary>
    public string Name => Application.Name;

    /// <summary>Whether the vendor still supports the runtime.</summary>
    public bool IsSupported { get; }

    /// <summary>End of support, in words; empty when the catalogue names none.</summary>
    public string SupportText { get; }

    /// <summary>What is known of the runtime.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(StatusText), nameof(CanSelect), nameof(AccessibleName))]
    private RuntimeState _state = RuntimeState.Checking;

    /// <summary>Whether the runtime is ticked for installation.</summary>
    [ObservableProperty]
    private bool _isSelected;

    /// <summary>Whether the line can be ticked.</summary>
    public bool CanSelect => State is RuntimeState.Missing or RuntimeState.Unknown or RuntimeState.Failed;

    /// <summary>Whether a check ticks the line by itself.</summary>
    public bool IsSelectedByDefault => State == RuntimeState.Missing && Application.IsRequired && IsSupported;

    /// <summary>The state, in words.</summary>
    public string StatusText => State switch
    {
        RuntimeState.Installed => string.IsNullOrEmpty(_version) || _version == Loc.Status_Installed
            ? Loc.Status_Installed
            : string.Format(CultureInfo.CurrentCulture, Loc.Prerequisites_Runtime_InstalledVersion, _version),
        RuntimeState.Missing => Loc.Prerequisites_Runtime_NotInstalled,
        RuntimeState.Unknown => Loc.Prerequisites_Runtime_Unknown,
        RuntimeState.Installing => Loc.Status_Installing,
        RuntimeState.Failed => Loc.Prerequisites_Runtime_Failed,
        _ => Loc.Prerequisites_Runtime_Checking
    };

    /// <summary>What a screen reader says of the line.</summary>
    public string AccessibleName => string.Join(
        ", ", new[] { Name, StatusText, SupportText }.Where(part => part.Length > 0));

    /// <summary>Applies the answer of a check; null when there is none.</summary>
    public void ShowDetection(BatchAppStatus? detection)
    {
        if (detection is not null && InstalledState.IsInstalled(detection.Status))
        {
            ShowInstalled(detection.Version);
        }
        else
        {
            State = detection is null || detection.IsInconclusive ? RuntimeState.Unknown : RuntimeState.Missing;
        }
    }

    /// <summary>Marks the runtime as present.</summary>
    public void ShowInstalled(string? version)
    {
        _version = version;
        State = RuntimeState.Installed;
        IsSelected = false;
        OnPropertyChanged(nameof(StatusText));
        OnPropertyChanged(nameof(AccessibleName));
    }
}
