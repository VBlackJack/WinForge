<#
.SYNOPSIS
    WinForge - System Configuration v3.7.2 (Zero Hardcoding)

.DESCRIPTION
    Applies system configuration from profile JSON:
    - Windows Explorer settings
    - Taskbar configuration
    - Network settings (DNS)
    - Privacy settings
    - Performance optimizations
    - Security settings

    All registry paths, names, types, and values are loaded from
    Config/SystemSettings.json - TRUE Zero Hardcoding implementation.

.NOTES
    Author: Julien Bombled
    v3.7.2
    Requires administrator privileges
#>

#
# Copyright 2026 Julien Bombled
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

Set-StrictMode -Version Latest

# === MODULE INITIALIZATION ===
$script:ModuleRoot = Split-Path -Parent $PSCommandPath
$script:RepositoryRoot = Split-Path $script:ModuleRoot -Parent
$script:CoreModulePath = Join-Path $script:RepositoryRoot 'Core\Core.psm1'
$script:SystemSettingsPath = Join-Path $script:RepositoryRoot 'Config\SystemSettings.json'

if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:CoreModulePath) {
        Import-Module -Name $script:CoreModulePath -Force
    }
}

# Import Localization module for i18n support
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        Import-Module -Name $script:LocalizationModulePath -Force
    }
}

# === SUPPORTED KEYS ===

# Every SystemConfig key this module applies, per section, in application order.
$script:SupportedSystemConfigKeys = [ordered]@{
    Explorer    = @('ShowHiddenFiles', 'ShowFileExtensions', 'NavigationPaneOptimized', 'ShowLibraries',
                    'ExpandToOpenFolder', 'ShowSyncProviderNotifications', 'ShowFullPathInTitleBar',
                    'LaunchFolderWindowsInSeparateProcess', 'DeveloperMode')
    Taskbar     = @('DisableWidgets', 'StartAlignment', 'SearchMode', 'HideTaskView', 'HideChat')
    Network     = @('DnsServers', 'GamingOptimizations', 'QoSOptimization')
    Privacy     = @('DisableTelemetry', 'MinimalDataCollection', 'DisableActivityHistory', 'DisableCortana',
                    'DisableConsumerFeatures', 'DisableWindowsTips')
    Performance = @('DisableVisualEffects', 'OptimizeServices', 'PowerPlan', 'GameMode')
    Security    = @('WindowsDefender', 'Firewall', 'DeveloperMode')
}

# Unknown keys already reported, so that each one is reported once
$script:ReportedUnknownKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

# === CONFIGURATION LOADING ===

# Initialize cached settings variable to avoid StrictMode errors
$script:CachedSystemSettings = $null
$script:SettingsLoaded = $false

function Get-SystemSettings {
    <#
    .SYNOPSIS
        Loads system settings from configuration file.

    .DESCRIPTION
        Reads and caches the SystemSettings.json configuration file.
        Falls back to defaults if the file is missing.
    #>
    [CmdletBinding()]
    param()

    if (-not $script:SettingsLoaded) {
        $script:SettingsLoaded = $true
        if (Test-Path -Path $script:SystemSettingsPath) {
            try {
                $script:CachedSystemSettings = Get-Content -Path $script:SystemSettingsPath -Raw | ConvertFrom-Json
                Write-Status -Message (Get-LogString -Key 'sysconfig.loaded_settings') -Level 'Verbose'
            }
            catch {
                Write-Status -Message (Get-LogString -Key 'sysconfig.load_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Warning'
                $script:CachedSystemSettings = $null
            }
        }
        else {
            Write-Status -Message (Get-LogString -Key 'sysconfig.settings_not_found') -Level 'Warning'
            $script:CachedSystemSettings = $null
        }
    }

    return $script:CachedSystemSettings
}

function Get-SystemConfigRegistryPath {
    <#
    .SYNOPSIS
        Gets a registry path from configuration.
    .DESCRIPTION
        Looks up a named registry path from the SystemSettings configuration. Returns the
        configured path if found, otherwise falls back to the provided default path.

    .PARAMETER PathKey
        The key name in RegistryPaths configuration.

    .PARAMETER FallbackPath
        The fallback path if configuration is not available.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$PathKey,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$FallbackPath
    )

    $settings = Get-SystemSettings
    if ($null -ne $settings -and $null -ne $settings.RegistryPaths) {
        $path = $settings.RegistryPaths.$PathKey
        if ($path) {
            return $path
        }
    }
    return $FallbackPath
}

function Get-RegistryValueDefinition {
    <#
    .SYNOPSIS
        Gets a registry value definition from configuration.
    .DESCRIPTION
        Retrieves the full registry value definition (path, name, type, and enabled/disabled values)
        for a specific setting within a configuration group from the SystemSettings file.

    .PARAMETER Group
        The group name (Explorer, Taskbar, Privacy, etc.).

    .PARAMETER Setting
        The setting key name.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Group,

        [Parameter(Mandatory)]
        [string]$Setting
    )

    $settings = Get-SystemSettings
    if ($null -ne $settings -and $null -ne $settings.RegistryValues) {
        $groupValues = $settings.RegistryValues.$Group
        if ($null -ne $groupValues) {
            return $groupValues.$Setting
        }
    }
    return $null
}

function Get-PowerPlanGuid {
    <#
    .SYNOPSIS
        Gets a power plan GUID from configuration.
    .DESCRIPTION
        Returns the Windows power plan GUID for the specified plan name from the SystemSettings
        configuration. Falls back to well-known default GUIDs if the configuration is unavailable.

    .PARAMETER PlanName
        The power plan name (HighPerformance, Balanced, PowerSaver).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('HighPerformance', 'Balanced', 'PowerSaver')]
        [string]$PlanName
    )

    $settings = Get-SystemSettings
    $fallbackGuids = @{
        'HighPerformance' = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        'Balanced'        = '381b4222-f694-41f0-9685-ff5bb260df2e'
        'PowerSaver'      = 'a1841308-3541-4fab-bc81-f71556f20b4a'
    }

    if ($null -ne $settings -and $null -ne $settings.PowerPlans) {
        $guid = $settings.PowerPlans.$PlanName
        if ($guid) {
            return $guid
        }
    }
    return $fallbackGuids[$PlanName]
}

function Get-ServicesList {
    <#
    .SYNOPSIS
        Gets services list from configuration.
    .DESCRIPTION
        Returns an array of Windows service names for the specified list type from the SystemSettings
        configuration. Falls back to a built-in default list if the configuration is unavailable.

    .PARAMETER ListType
        The type of services list (ToDisable, ToManual).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('ToDisable', 'ToManual')]
        [string]$ListType
    )

    $settings = Get-SystemSettings

    $fallbackServices = @{
        'ToDisable' = @(
            'MapsBroker', 'lfsvc', 'RetailDemo', 'PhoneSvc', 'Fax',
            'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc',
            'WalletService', 'WMPNetworkSvc'
        )
        'ToManual' = @(
            'WSearch', 'SysMain', 'TrkWks', 'WbioSrvc'
        )
    }

    if ($null -ne $settings -and $null -ne $settings.Services) {
        $services = $settings.Services.$ListType
        if ($services) {
            return @($services)
        }
    }
    return $fallbackServices[$ListType]
}

function Get-TimeoutValue {
    <#
    .SYNOPSIS
        Gets a timeout value from configuration.
    .DESCRIPTION
        Looks up a named timeout value from the SystemSettings configuration and returns it. Falls
        back to the provided default value if the configuration is unavailable or the key is missing.

    .PARAMETER TimeoutKey
        The timeout key name.

    .PARAMETER FallbackValue
        The fallback value if not configured.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$TimeoutKey,

        [Parameter(Mandatory)]
        [int]$FallbackValue
    )

    $settings = Get-SystemSettings
    if ($null -ne $settings -and $null -ne $settings.Timeouts) {
        $value = $settings.Timeouts.$TimeoutKey
        if ($null -ne $value) {
            return [int]$value
        }
    }
    return $FallbackValue
}

# === SECTION OUTCOME ===

# What the running section applied and could not apply
$script:AppliedCount = 0
$script:FailedSettings = New-Object 'System.Collections.Generic.List[string]'

function Clear-SettingOutcome {
    [CmdletBinding()]
    param()

    $script:AppliedCount = 0
    $script:FailedSettings.Clear()
}

function Add-SettingOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Succeeded
    )

    if ($Succeeded) {
        $script:AppliedCount++
    } else {
        $script:FailedSettings.Add($Name)
    }
}

function Complete-SystemSection {
    <#
    .SYNOPSIS
        Ends a section: throws when a setting failed, logs success only when
        something was applied.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$SuccessKey
    )

    if ($script:FailedSettings.Count -gt 0) {
        throw ($script:FailedSettings -join ', ')
    }
    if ($script:AppliedCount -gt 0) {
        Write-Status -Message (Get-LogString -Key $SuccessKey) -Level 'Success'
    }
}

function Get-ChoiceValue {
    <#
    .SYNOPSIS
        Maps a profile value to its choice; an unknown value is recorded as failed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Value,

        [Parameter(Mandatory)]
        [hashtable]$Choices
    )

    if ($Choices.ContainsKey($Value)) {
        return $Choices[$Value]
    }
    Write-Status -Message (Get-LogString -Key 'sysconfig.unknown_value' -Parameters @{ Name = $Name; Value = $Value }) -Level 'Warning'
    Add-SettingOutcome -Name "$Name '$Value'" -Succeeded $false
    return $null
}

# === ACCEPTED VALUES ===

# Profile values and the choice each one stands for, per setting
$script:SettingChoices = @{
    StartAlignment = @{ 'left' = 'ValueLeft'; 'center' = 'ValueCenter' }
    SearchMode     = @{ 'hidden' = 'ValueHidden'; 'icon_only' = 'ValueIconOnly'; 'box' = 'ValueBox'; 'search_box' = 'ValueBox' }
    PowerPlan      = @{ 'High Performance' = 'HighPerformance'; 'Balanced' = 'Balanced'; 'Power Saver' = 'PowerSaver' }
}

function Split-DnsServerList {
    <#
    .SYNOPSIS
        Separates the IPv4 addresses of a DNS list from the entries to reject.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        $Requested
    )

    $pattern = '^((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(25[0-5]|2[0-4]\d|1?\d?\d)$'
    $entries = @(@($Requested) | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return @{
        Valid    = @($entries | Where-Object { $_ -match $pattern })
        Rejected = @($entries | Where-Object { $_ -notmatch $pattern })
    }
}

# === REGISTRY HELPERS ===

function Get-RegistryPreviousState {
    <#
    .SYNOPSIS
        Describes the current data of a registry value, or its absence.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $previous = Get-LogString -Key 'sysconfig.previous.absent'
    if (Test-Path -Path $Path) {
        $key = Get-Item -Path $Path -ErrorAction Stop
        if ($key.GetValueNames() -contains $Name) {
            $data = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $previous = "$($key.GetValueKind($Name)) $(@($data) -join ' ')"
        }
    }
    return Get-LogString -Key 'sysconfig.previous.registry' -Parameters @{ Path = $Path; Name = $Name; Previous = $previous }
}

function Set-RegistryValue {
    <#
    .SYNOPSIS
        Sets a registry value with error handling.
    .DESCRIPTION
        Creates or overwrites a registry value at the specified path, automatically creating the
        registry key if it does not exist. Returns true on success or false if the operation fails.

    .PARAMETER Path
        Registry path

    .PARAMETER Name
        Value name

    .PARAMETER Value
        Value data

    .PARAMETER Type
        Value type
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        $Value,

        [Parameter()]
        [ValidateSet('String', 'DWord', 'QWord', 'Binary', 'MultiString', 'ExpandString')]
        [string]$Type = 'DWord'
    )

    try {
        # There is no rollback: without the previous value on record, nothing is written
        Write-Status -Message (Get-RegistryPreviousState -Path $Path -Name $Name) -Level 'Info'

        # Ensure path exists
        if (-not (Test-Path -Path $Path)) {
            New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
        }

        # Use New-ItemProperty with -Force to create or overwrite the value
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
        Write-Status -Message (Get-LogString -Key 'sysconfig.set_value' -Parameters @{ Path = $Path; Name = $Name; Value = $Value }) -Level 'Verbose'
        return $true
    }
    catch {
        Write-Status -Message (Get-LogString -Key 'sysconfig.set_failed' -Parameters @{ Path = $Path; Name = $Name; Error = $_.Exception.Message }) -Level 'Warning'
        return $false
    }
}

function Set-RegistrySettingFromConfig {
    <#
    .SYNOPSIS
        Sets a registry value using configuration from SystemSettings.json.

    .DESCRIPTION
        Looks up the setting definition in the configuration file and applies
        the appropriate registry value based on the Enable parameter.

    .PARAMETER Group
        The configuration group (Explorer, Taskbar, Privacy, etc.).

    .PARAMETER Setting
        The setting key name within the group.

    .PARAMETER Enable
        Whether to enable ($true) or disable ($false) the setting.

    .PARAMETER ValueKey
        Optional specific value key to use (e.g., 'ValueOptimized', 'ValueLeft').
        If not specified, uses ValueEnabled/ValueDisabled based on Enable parameter.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Group,

        [Parameter(Mandatory)]
        [string]$Setting,

        [Parameter()]
        [bool]$Enable = $true,

        [Parameter()]
        [string]$ValueKey
    )

    $definition = Get-RegistryValueDefinition -Group $Group -Setting $Setting
    if ($null -eq $definition) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.no_config_found' -Parameters @{ Group = $Group; Setting = $Setting }) -Level 'Warning'
        Add-SettingOutcome -Name "$Group.$Setting" -Succeeded $false
        return $false
    }

    # Get the registry path from the definition's Path property
    $pathKey = $definition.Path
    if (-not $pathKey) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.no_path_defined' -Parameters @{ Group = $Group; Setting = $Setting }) -Level 'Warning'
        Add-SettingOutcome -Name "$Group.$Setting" -Succeeded $false
        return $false
    }

    $registryPath = Get-SystemConfigRegistryPath -PathKey $pathKey -FallbackPath ''
    if (-not $registryPath) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.path_not_found' -Parameters @{ Path = $pathKey }) -Level 'Warning'
        Add-SettingOutcome -Name "$Group.$Setting" -Succeeded $false
        return $false
    }

    # Determine the value to set
    $value = $null
    if ($ValueKey) {
        # Use specific value key (e.g., ValueOptimized, ValueLeft, ValueCenter)
        $value = $definition.$ValueKey
    }
    else {
        # Use ValueEnabled or ValueDisabled based on Enable parameter
        $value = if ($Enable) { $definition.ValueEnabled } else { $definition.ValueDisabled }
    }

    if ($null -eq $value) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.no_value_found' -Parameters @{ Group = $Group; Setting = $Setting; Enable = $Enable; ValueKey = $ValueKey }) -Level 'Warning'
        Add-SettingOutcome -Name "$Group.$Setting" -Succeeded $false
        return $false
    }

    # Get name and type from definition
    $name = $definition.Name
    $type = $definition.Type
    if (-not $type) { $type = 'DWord' }

    $written = Set-RegistryValue -Path $registryPath -Name $name -Value $value -Type $type
    Add-SettingOutcome -Name "$Group.$Setting" -Succeeded $written
    return $written
}

# === EXPLORER CONFIGURATION ===

function Set-ExplorerConfiguration {
    <#
    .SYNOPSIS
        Configures Windows Explorer settings.
    .DESCRIPTION
        Applies Windows Explorer customizations from a profile configuration hashtable, including
        hidden files visibility, file extensions, navigation pane options, developer mode, and
        other shell preferences. Restarts Explorer to apply the changes.

    .PARAMETER Config
        Explorer configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.explorer.configuring') -Level 'Info'
    Clear-SettingOutcome

    # Show hidden files
    if ($Config.ContainsKey('ShowHiddenFiles') -and $Config.ShowHiddenFiles) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'Hidden' -Enable $true | Out-Null
    }

    # Show file extensions
    if ($Config.ContainsKey('ShowFileExtensions') -and $Config.ShowFileExtensions) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'HideFileExt' -Enable $true | Out-Null
    }

    # Navigation pane optimization - Show all folders
    if ($Config.ContainsKey('NavigationPaneOptimized') -and $Config.NavigationPaneOptimized) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'NavPaneShowAllFolders' -Enable $true | Out-Null
    }

    # Show Libraries in navigation pane
    if ($Config.ContainsKey('ShowLibraries') -and $Config.ShowLibraries) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'IsPinnedToNameSpaceTree' -Enable $true | Out-Null
    }

    # Expand to open folder (navigation pane follows current folder)
    if ($Config.ContainsKey('ExpandToOpenFolder') -and $Config.ExpandToOpenFolder) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'NavPaneExpandToCurrentFolder' -Enable $true | Out-Null
    }

    # Show sync provider notifications (availability status)
    if ($Config.ContainsKey('ShowSyncProviderNotifications') -and $Config.ShowSyncProviderNotifications) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'ShowSyncProviderNotifications' -Enable $true | Out-Null
    }

    # Show full path in title bar
    if ($Config.ContainsKey('ShowFullPathInTitleBar') -and $Config.ShowFullPathInTitleBar) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'FullPath' -Enable $true | Out-Null
    }

    # Launch folder windows in separate process
    if ($Config.ContainsKey('LaunchFolderWindowsInSeparateProcess') -and $Config.LaunchFolderWindowsInSeparateProcess) {
        Set-RegistrySettingFromConfig -Group 'Explorer' -Setting 'SeparateProcess' -Enable $true | Out-Null
    }

    # Developer mode (uses Security group)
    if ($Config.ContainsKey('DeveloperMode') -and $Config.DeveloperMode) {
        Set-RegistrySettingFromConfig -Group 'Security' -Setting 'AllowDevelopmentWithoutDevLicense' -Enable $true | Out-Null
    }

    # Restart Explorer to apply changes
    Write-Status -Message (Get-LogString -Key 'sysconfig.explorer.restarting') -Level 'Info'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    $restartDelay = Get-TimeoutValue -TimeoutKey 'ExplorerRestartDelaySeconds' -FallbackValue 2
    Start-Sleep -Seconds $restartDelay

    Complete-SystemSection -SuccessKey 'sysconfig.explorer.applied'
}

# === TASKBAR CONFIGURATION ===

function Set-TaskbarConfiguration {
    <#
    .SYNOPSIS
        Configures Windows 11 Taskbar settings.
    .DESCRIPTION
        Applies Windows 11 Taskbar customizations from a profile configuration hashtable, including
        alignment, widget visibility, search bar style, task view button, and chat icon settings
        via registry modifications.

    .PARAMETER Config
        Taskbar configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.taskbar.configuring') -Level 'Info'
    Clear-SettingOutcome

    # Disable widgets (DisableWidgets = true means we want widgets hidden = ValueDisabled)
    if ($Config.ContainsKey('DisableWidgets') -and $Config.DisableWidgets) {
        Set-RegistrySettingFromConfig -Group 'Taskbar' -Setting 'AllowNewsAndInterests' -Enable $false | Out-Null
    }

    # Taskbar alignment (uses special ValueLeft/ValueCenter)
    if ($Config.ContainsKey('StartAlignment') -and $Config.StartAlignment) {
        $valueKey = Get-ChoiceValue -Name 'StartAlignment' -Value $Config.StartAlignment -Choices $script:SettingChoices.StartAlignment
        if ($valueKey) {
            Set-RegistrySettingFromConfig -Group 'Taskbar' -Setting 'TaskbarAl' -ValueKey $valueKey | Out-Null
        }
    }

    # Search box mode (uses special ValueHidden/ValueIconOnly/ValueBox)
    if ($Config.ContainsKey('SearchMode') -and $Config.SearchMode) {
        $valueKey = Get-ChoiceValue -Name 'SearchMode' -Value $Config.SearchMode -Choices $script:SettingChoices.SearchMode
        if ($valueKey) {
            Set-RegistrySettingFromConfig -Group 'Search' -Setting 'SearchboxTaskbarMode' -ValueKey $valueKey | Out-Null
        }
    }

    # Hide Task View button (HideTaskView = true means we want it hidden = ValueDisabled)
    if ($Config.ContainsKey('HideTaskView') -and $Config.HideTaskView) {
        Set-RegistrySettingFromConfig -Group 'Taskbar' -Setting 'ShowTaskViewButton' -Enable $false | Out-Null
    }

    # Hide Chat icon (HideChat = true means we want it hidden = ValueDisabled)
    if ($Config.ContainsKey('HideChat') -and $Config.HideChat) {
        Set-RegistrySettingFromConfig -Group 'Taskbar' -Setting 'TaskbarMn' -Enable $false | Out-Null
    }

    Complete-SystemSection -SuccessKey 'sysconfig.taskbar.applied'
}

# === DNS HELPERS ===

# Adapters whose previous DNS servers are on record, by interface index
$script:RecordedDnsAdapters = New-Object 'System.Collections.Generic.HashSet[int]'
# Requested settings that were deliberately left alone
$script:SkippedSettings = New-Object 'System.Collections.Generic.List[string]'
# Failures that only Set-SystemConfiguration throws for
$script:DeferredFailures = New-Object 'System.Collections.Generic.List[string]'

function Test-DomainJoined {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PartOfDomain
}

function Get-DnsTargetAdapter {
    <#
    .SYNOPSIS
        Returns the physical and Hyper-V switch adapters that are up and have an
        IPv4 default gateway. Any other virtual adapter is left alone, so an
        unknown VPN client is never changed.
    #>
    [CmdletBinding()]
    param()

    $pattern = 'VPN|TAP-|Wintun|WireGuard|OpenVPN|Tunnel|Tailscale|ZeroTier|AnyConnect|Fortinet|PANGP|Juniper|SonicWall'
    # Host adapter of a Hyper-V switch: only an external switch carries a gateway
    $switchPattern = '^Hyper-V Virtual Ethernet Adapter'
    $settings = Get-SystemSettings
    if ($null -ne $settings -and $settings.PSObject.Properties['Network']) {
        $pattern = $settings.Network.ExcludedAdapterPattern
        $switchPattern = $settings.Network.VirtualSwitchAdapterPattern
    }
    # IANA interface types: PPP, software loopback, tunnel
    $excludedTypes = '23', '24', '131', 'Loopback'

    foreach ($adapter in @(Get-NetAdapter -ErrorAction Stop)) {
        if ($adapter.Status -ne 'Up' -or $excludedTypes -contains "$($adapter.InterfaceType)") {
            continue
        }
        $description = "$($adapter.Name)"
        if ($adapter.PSObject.Properties['InterfaceDescription']) {
            $description += " $($adapter.InterfaceDescription)"
        }
        if ($description -match $pattern) {
            continue
        }
        $physical = $adapter.PSObject.Properties['HardwareInterface'] -and $adapter.HardwareInterface
        $switchAdapter = $adapter.PSObject.Properties['InterfaceDescription'] -and $adapter.InterfaceDescription -match $switchPattern
        if (-not $physical -and -not $switchAdapter) {
            continue
        }
        $routes = @(Get-NetRoute -InterfaceIndex $adapter.InterfaceIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                Where-Object { $_.NextHop -ne '0.0.0.0' })
        if ($routes.Count -gt 0) {
            $adapter
        }
    }
}

function Get-DnsPreviousState {
    <#
    .SYNOPSIS
        Describes the current IPv4 DNS servers of one adapter and records it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        $Adapter
    )

    $servers = @(Get-DnsClientServerAddress -InterfaceIndex $Adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop |
            ForEach-Object { $_.ServerAddresses })
    $mode = Get-DnsAssignmentMode -Adapter $Adapter
    $line = Get-LogString -Key 'sysconfig.previous.dns' -Parameters @{ Adapter = $Adapter.Name; Index = $Adapter.InterfaceIndex; Servers = ($servers -join ', '); Mode = $mode }
    [void]$script:RecordedDnsAdapters.Add([int]$Adapter.InterfaceIndex)
    return $line
}

function Invoke-DnsServerAssignment {
    <#
    .SYNOPSIS
        Sets the DNS servers of the eligible adapters and records each outcome.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Requested
    )

    if (Test-DomainJoined) {
        $reason = Get-LogString -Key 'sysconfig.network.domain_joined'
        $script:SkippedSettings.Add("DnsServers ($reason)")
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_skipped' -Parameters @{ Reason = $reason }) -Level 'Warning'
        return
    }

    $list = Split-DnsServerList -Requested $Requested
    $servers = $list.Valid
    # Not thrown by the section: Set-SystemConfiguration reports these
    foreach ($entry in $list.Rejected) {
        $script:DeferredFailures.Add("DnsServers '$entry'")
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_rejected' -Parameters @{ Entry = $entry }) -Level 'Error'
    }
    if ($servers.Count -eq 0) {
        $script:DeferredFailures.Add("DnsServers ($(Get-LogString -Key 'sysconfig.network.no_valid_dns'))")
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.no_valid_dns') -Level 'Error'
        return
    }

    $adapters = @(Get-DnsTargetAdapter)
    if ($adapters.Count -eq 0) {
        Add-SettingOutcome -Name "DnsServers ($(Get-LogString -Key 'sysconfig.network.no_adapter'))" -Succeeded $false
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.no_adapter') -Level 'Warning'
        return
    }

    Write-Status -Message (Get-LogString -Key 'sysconfig.network.setting_dns' -Parameters @{ Servers = ($servers -join ', ') }) -Level 'Info'
    $successCount = 0
    foreach ($adapter in $adapters) {
        try {
            if (-not $script:RecordedDnsAdapters.Contains([int]$adapter.InterfaceIndex)) {
                Write-Status -Message (Get-DnsPreviousState -Adapter $adapter) -Level 'Info'
            }
            Set-DnsClientServerAddress -InterfaceIndex $adapter.InterfaceIndex -ServerAddresses $servers -ErrorAction Stop
            Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_configured' -Parameters @{ Adapter = $adapter.Name }) -Level 'Success'
            $successCount++
            Add-SettingOutcome -Name 'DnsServers' -Succeeded $true
        } catch {
            Add-SettingOutcome -Name "DnsServers ($($adapter.Name))" -Succeeded $false
            Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_failed' -Parameters @{ Adapter = $adapter.Name; Error = $_.Exception.Message }) -Level 'Warning'
        }
    }

    if ($successCount -gt 0) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_completed' -Parameters @{ Count = $successCount }) -Level 'Success'
    }
}

function Invoke-LowLatencyAssignment {
    <#
    .SYNOPSIS
        Sets TcpAckFrequency and TCPNoDelay on the eligible adapters.
    #>
    [CmdletBinding()]
    param()

    $adapters = @(Get-DnsTargetAdapter)
    if ($adapters.Count -eq 0) {
        Add-SettingOutcome -Name "GamingOptimizations ($(Get-LogString -Key 'sysconfig.network.no_adapter'))" -Succeeded $false
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.no_adapter') -Level 'Warning'
        return
    }

    $interfaces = Get-SystemConfigRegistryPath -PathKey 'TcpipInterfaces' -FallbackPath 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
    foreach ($adapter in $adapters) {
        if (-not $adapter.PSObject.Properties['InterfaceGuid'] -or -not $adapter.InterfaceGuid) {
            Add-SettingOutcome -Name "GamingOptimizations ($($adapter.Name))" -Succeeded $false
            continue
        }
        foreach ($setting in 'TcpAckFrequency', 'TCPNoDelay') {
            $definition = Get-RegistryValueDefinition -Group 'Network' -Setting $setting
            $written = Set-RegistryValue -Path "$interfaces\$($adapter.InterfaceGuid)" -Name $definition.Name -Value $definition.ValueOptimized -Type $definition.Type
            Add-SettingOutcome -Name "$setting ($($adapter.Name))" -Succeeded $written
        }
    }
}

function Get-SystemConfigSkipped {
    <#
    .SYNOPSIS
        Returns the requested settings that the last run left alone on purpose.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    return $script:SkippedSettings.ToArray()
}

# === ACCOUNT HELPERS ===

function Get-DeploymentAccountName {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
}

function Get-DesktopUserName {
    <#
    .SYNOPSIS
        Returns the owner of explorer.exe in this session, or $null when it
        cannot be read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $sessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        $shell = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sessionId" -ErrorAction Stop)
        if ($shell.Count -eq 0) {
            return $null
        }
        $owner = Invoke-CimMethod -InputObject $shell[0] -MethodName GetOwner -ErrorAction Stop
        if (-not $owner.User) {
            return $null
        }
        return "$($owner.Domain)\$($owner.User)"
    } catch {
        Write-Status -Message $_.Exception.Message -Level 'Verbose'
        return $null
    }
}

function Get-SystemConfigAccountWarning {
    <#
    .SYNOPSIS
        Returns a warning when the deployment account is not the desktop user.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $desktop = Get-DesktopUserName
    $account = Get-DeploymentAccountName
    if ($desktop -and $desktop -ne $account) {
        return Get-LogString -Key 'sysconfig.plan.account_mismatch' -Parameters @{ Account = $account; Desktop = $desktop }
    }
}

# === NETWORK CONFIGURATION ===

function Set-NetworkConfiguration {
    <#
    .SYNOPSIS
        Configures network settings including DNS.
    .DESCRIPTION
        Applies network configuration from a profile hashtable, including custom DNS server
        assignment on the adapters that lead to a network, and QoS bandwidth limit
        adjustments. The DNS servers of a domain-joined computer are not changed.

    .PARAMETER Config
        Network configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.network.configuring') -Level 'Info'
    Clear-SettingOutcome

    # Configure DNS servers
    if ($Config.ContainsKey('DnsServers') -and $Config.DnsServers) {
        try {
            Invoke-DnsServerAssignment -Requested $Config.DnsServers
        } catch {
            Add-SettingOutcome -Name 'DnsServers' -Succeeded $false
            Write-Status -Message (Get-LogString -Key 'sysconfig.network.dns_error' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        }
    }

    # Small packets leave without waiting (per adapter)
    if ($Config.ContainsKey('GamingOptimizations') -and $Config.GamingOptimizations) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.gaming_optimizations') -Level 'Info'
        try {
            Invoke-LowLatencyAssignment
        } catch {
            Add-SettingOutcome -Name 'GamingOptimizations' -Succeeded $false
            Write-Status -Message $_.Exception.Message -Level 'Error'
        }
    }

    # QoS optimization
    if ($Config.ContainsKey('QoSOptimization') -and $Config.QoSOptimization) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.network.qos_optimization') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Network' -Setting 'NonBestEffortLimit' -ValueKey 'ValueOptimized' | Out-Null
    }

    Complete-SystemSection -SuccessKey 'sysconfig.network.applied'
}

# === PRIVACY CONFIGURATION ===

function Set-PrivacyConfiguration {
    <#
    .SYNOPSIS
        Configures Windows privacy settings.
    .DESCRIPTION
        Applies Windows privacy customizations from a profile configuration hashtable, including
        telemetry level, advertising ID, location services, diagnostic data, and other privacy-
        related registry settings.

    .PARAMETER Config
        Privacy configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.configuring') -Level 'Info'
    Clear-SettingOutcome

    $settings = Get-SystemSettings
    $telemetryService = 'DiagTrack'
    if ($null -ne $settings -and $null -ne $settings.Services -and $settings.Services.Telemetry) {
        $telemetryService = $settings.Services.Telemetry
    }

    # Disable telemetry (DisableTelemetry = true means we want telemetry disabled = ValueDisabled)
    if ($Config.ContainsKey('DisableTelemetry') -and $Config.DisableTelemetry) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.disabling_telemetry') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'AllowTelemetry' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'AllowTelemetryUser' -Enable $false | Out-Null

        # Disable telemetry service
        try {
            if (Get-Service -Name $telemetryService -ErrorAction SilentlyContinue) {
                Set-Service -Name $telemetryService -StartupType Disabled -ErrorAction Stop
                Stop-Service -Name $telemetryService -Force -ErrorAction Stop
                Add-SettingOutcome -Name $telemetryService -Succeeded $true
            }
        }
        catch {
            Add-SettingOutcome -Name $telemetryService -Succeeded $false
            Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.telemetry_service_error' -Parameters @{ Service = $telemetryService }) -Level 'Warning'
        }
    }

    # Minimal data collection
    if ($Config.ContainsKey('MinimalDataCollection') -and $Config.MinimalDataCollection) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.minimal_data') -Level 'Info'

        # Disable advertising ID
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'AdvertisingEnabled' -Enable $false | Out-Null

        # Disable app launch tracking
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'StartTrackProgs' -Enable $false | Out-Null

        # Disable suggested content
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SubscribedContent338393' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SubscribedContent353694' -Enable $false | Out-Null
    }

    # Disable activity history
    if ($Config.ContainsKey('DisableActivityHistory') -and $Config.DisableActivityHistory) {
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'EnableActivityFeed' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'PublishUserActivities' -Enable $false | Out-Null
    }

    # Disable Cortana
    if ($Config.ContainsKey('DisableCortana') -and $Config.DisableCortana) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.disabling_cortana') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'AllowCortana' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Search' -Setting 'CortanaConsent' -Enable $false | Out-Null
    }

    # Disable consumer features (bloatware suggestions)
    # Note: DisableWindowsConsumerFeatures=1 means consumer features ARE disabled
    if ($Config.ContainsKey('DisableConsumerFeatures') -and $Config.DisableConsumerFeatures) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.disabling_consumer') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'DisableWindowsConsumerFeatures' -Enable $true | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SilentInstalledAppsEnabled' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SystemPaneSuggestionsEnabled' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'PreInstalledAppsEnabled' -Enable $false | Out-Null
    }

    # Disable Windows tips and tricks
    if ($Config.ContainsKey('DisableWindowsTips') -and $Config.DisableWindowsTips) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.privacy.disabling_tips') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SubscribedContent338389' -Enable $false | Out-Null
        Set-RegistrySettingFromConfig -Group 'Privacy' -Setting 'SoftLandingEnabled' -Enable $false | Out-Null
    }

    Complete-SystemSection -SuccessKey 'sysconfig.privacy.applied'
}

# === POWER PLAN HELPERS ===

# By its full path: a bare name would be looked for through PATH
$script:PowerCfgPath = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'powercfg.exe')

function Invoke-PowerPlanActivation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Guid
    )

    & $script:PowerCfgPath /setactive $Guid
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg.exe exit code $LASTEXITCODE"
    }
}

function Get-ActivePowerPlan {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (@(& $script:PowerCfgPath /getactivescheme) -join ' ').Trim()
}

# === PERFORMANCE CONFIGURATION ===

function Set-PerformanceConfiguration {
    <#
    .SYNOPSIS
        Configures Windows performance settings.
    .DESCRIPTION
        Applies performance optimizations from a profile configuration hashtable, including visual
        effects reduction, non-essential service disabling/demotion, power plan selection, and
        Game Mode activation.

    .PARAMETER Config
        Performance configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.performance.configuring') -Level 'Info'
    Clear-SettingOutcome

    # Disable visual effects (uses ValueBestPerformance)
    if ($Config.ContainsKey('DisableVisualEffects') -and $Config.DisableVisualEffects) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.performance.disabling_visual_effects') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Performance' -Setting 'VisualFXSetting' -ValueKey 'ValueBestPerformance' | Out-Null
    }

    # Optimize services
    if ($Config.ContainsKey('OptimizeServices') -and $Config.OptimizeServices) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.performance.optimizing_services') -Level 'Info'

        $servicesToDisable = Get-ServicesList -ListType 'ToDisable'
        $servicesToManual = Get-ServicesList -ListType 'ToManual'

        foreach ($service in $servicesToDisable) {
            try {
                $svc = Get-Service -Name $service -ErrorAction SilentlyContinue
                if ($svc -and $svc.StartType -ne 'Disabled') {
                    Set-Service -Name $service -StartupType Disabled -ErrorAction Stop
                    Write-Status -Message (Get-LogString -Key 'sysconfig.performance.service_disabled' -Parameters @{ Service = $service }) -Level 'Verbose'
                }
                if ($svc) { Add-SettingOutcome -Name $service -Succeeded $true }
            }
            catch {
                Add-SettingOutcome -Name $service -Succeeded $false
                Write-Status -Message (Get-LogString -Key 'sysconfig.performance.service_disable_failed' -Parameters @{ Service = $service }) -Level 'Warning'
            }
        }

        foreach ($service in $servicesToManual) {
            try {
                $svc = Get-Service -Name $service -ErrorAction SilentlyContinue
                if ($svc -and $svc.StartType -eq 'Automatic') {
                    Set-Service -Name $service -StartupType Manual -ErrorAction Stop
                    Write-Status -Message (Get-LogString -Key 'sysconfig.performance.service_manual' -Parameters @{ Service = $service }) -Level 'Verbose'
                }
                if ($svc) { Add-SettingOutcome -Name $service -Succeeded $true }
            }
            catch {
                Add-SettingOutcome -Name $service -Succeeded $false
                Write-Status -Message (Get-LogString -Key 'sysconfig.performance.service_modify_failed' -Parameters @{ Service = $service }) -Level 'Warning'
            }
        }
    }

    # Power plan
    if ($Config.ContainsKey('PowerPlan') -and $Config.PowerPlan) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.performance.setting_power_plan' -Parameters @{ Plan = $Config.PowerPlan }) -Level 'Info'

        try {
            $planName = Get-ChoiceValue -Name 'PowerPlan' -Value $Config.PowerPlan -Choices $script:SettingChoices.PowerPlan
            if ($planName) {
                Invoke-PowerPlanActivation -Guid (Get-PowerPlanGuid -PlanName $planName)
                Add-SettingOutcome -Name 'PowerPlan' -Succeeded $true
                Write-Status -Message (Get-LogString -Key 'sysconfig.performance.power_plan_configured') -Level 'Success'
            }
        }
        catch {
            Add-SettingOutcome -Name 'PowerPlan' -Succeeded $false
            Write-Status -Message (Get-LogString -Key 'sysconfig.performance.power_plan_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        }
    }

    # Game Mode
    if ($Config.ContainsKey('GameMode') -and $Config.GameMode) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.performance.enabling_game_mode') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Performance' -Setting 'AutoGameModeEnabled' -Enable $true | Out-Null
    }

    Complete-SystemSection -SuccessKey 'sysconfig.performance.applied'
}

# === SECURITY CONFIGURATION ===

function Set-SecurityConfiguration {
    <#
    .SYNOPSIS
        Configures Windows security settings.
    .DESCRIPTION
        Applies Windows security customizations from a profile configuration hashtable, such as UAC
        level adjustment, SmartScreen settings, and other security-related registry modifications.

    .PARAMETER Config
        Security configuration hashtable
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Status -Message (Get-LogString -Key 'sysconfig.security.configuring') -Level 'Info'
    Clear-SettingOutcome

    # Windows Defender
    if ($Config.ContainsKey('WindowsDefender')) {
        if ($Config.WindowsDefender) {
            Write-Status -Message (Get-LogString -Key 'sysconfig.security.defender_enabled') -Level 'Info'
        } else {
            Write-Status -Message (Get-LogString -Key 'sysconfig.security.defender_warning') -Level 'Warning'
        }
    }

    # Firewall
    if ($Config.ContainsKey('Firewall') -and $Config.Firewall) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.security.firewall_enabled') -Level 'Info'

        try {
            Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled True -ErrorAction Stop
            Add-SettingOutcome -Name 'Firewall' -Succeeded $true
            Write-Status -Message (Get-LogString -Key 'sysconfig.security.firewall_success') -Level 'Success'
        }
        catch {
            Add-SettingOutcome -Name 'Firewall' -Succeeded $false
            Write-Status -Message (Get-LogString -Key 'sysconfig.security.firewall_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        }
    }

    # Developer mode
    if ($Config.ContainsKey('DeveloperMode') -and $Config.DeveloperMode) {
        Write-Status -Message (Get-LogString -Key 'sysconfig.security.developer_mode') -Level 'Info'
        Set-RegistrySettingFromConfig -Group 'Security' -Setting 'AllowDevelopmentWithoutDevLicense' -Enable $true | Out-Null
    }

    Complete-SystemSection -SuccessKey 'sysconfig.security.applied'
}

# === KEY SUPPORT CHECK ===

function Get-SupportedSystemConfigKey {
    <#
    .SYNOPSIS
        Returns the supported SystemConfig keys, per section.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    $copy = [ordered]@{}
    foreach ($section in $script:SupportedSystemConfigKeys.Keys) {
        $copy[$section] = [string[]]$script:SupportedSystemConfigKeys[$section]
    }
    return $copy
}

function Test-SystemConfigKey {
    <#
    .SYNOPSIS
        Warns about SystemConfig sections and keys that are not applied.
    .DESCRIPTION
        Returns the unsupported names ('Section' or 'Section.Key'). Each one is
        reported with a warning the first time it is seen; it is never an error.

    .PARAMETER Config
        System configuration hashtable.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    foreach ($section in @($Config.Keys | Sort-Object)) {
        if (-not $script:SupportedSystemConfigKeys.Contains($section)) {
            if ($script:ReportedUnknownKeys.Add($section)) {
                Write-Status -Message (Get-LogString -Key 'sysconfig.unknown_section' -Parameters @{ Section = $section } -DefaultValue "Unknown system configuration section '{Section}': it is not applied.") -Level 'Warning'
            }
            $section
            continue
        }

        $values = $Config[$section]
        if ($values -isnot [System.Collections.IDictionary]) {
            continue
        }

        foreach ($key in @($values.Keys | Sort-Object)) {
            if ($script:SupportedSystemConfigKeys[$section] -contains $key) {
                continue
            }
            if ($script:ReportedUnknownKeys.Add("$section.$key")) {
                Write-Status -Message (Get-LogString -Key 'sysconfig.unknown_key' -Parameters @{ Section = $section; Key = $key } -DefaultValue "Unknown system configuration key '{Section}.{Key}': it is not applied.") -Level 'Warning'
            }
            "$section.$key"
        }
    }
}

# === CHANGE PLAN AND PREVIOUS STATE ===

function Test-ConfigRequest {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [string]$Section,

        [Parameter(Mandatory)]
        [string]$Key
    )

    return $Config.ContainsKey($Section) -and $Config[$Section] -is [System.Collections.IDictionary] -and
        $Config[$Section].Contains($Key) -and [bool]$Config[$Section][$Key]
}

function Get-SystemChangePlan {
    <#
    .SYNOPSIS
        Lists what Set-SystemConfiguration would change, one line per setting.
    .DESCRIPTION
        DNS servers, services and the firewall come first. Settings that change
        nothing (false, empty, or only reported) are not listed. Reads the adapters
        and the account name; changes nothing.

    .PARAMETER Config
        System configuration hashtable.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable]$Config
    )

    $first = @('Network.DnsServers', 'Performance.OptimizeServices', 'Privacy.DisableTelemetry', 'Security.Firewall')
    $names = @(foreach ($section in $script:SupportedSystemConfigKeys.Keys) {
            foreach ($key in $script:SupportedSystemConfigKeys[$section]) { "$section.$key" }
        })
    $ordered = $first + @($names | Where-Object { $first -notcontains $_ })

    $restartsExplorer = $false
    foreach ($name in $ordered) {
        $section, $key = $name -split '\.', 2
        if (-not $Config.ContainsKey($section) -or $Config[$section] -isnot [System.Collections.IDictionary]) {
            continue
        }
        if ($section -eq 'Explorer') { $restartsExplorer = $true }

        # Windows Defender is only reported, never changed
        if ($name -eq 'Security.WindowsDefender' -or -not $Config[$section].Contains($key) -or -not $Config[$section][$key]) {
            continue
        }

        $value = @($Config[$section][$key]) -join ', '
        $description = Get-LogString -Key "sysconfig.plan.$name"
        $line = "$name = $value : $description"
        if ($script:SettingChoices.ContainsKey($key) -and -not $script:SettingChoices[$key].ContainsKey("$($Config[$section][$key])")) {
            $line += " [$(Get-LogString -Key 'sysconfig.plan.invalid_value')]"
        }
        $line

        if ($name -eq 'Network.DnsServers') {
            $rejected = (Split-DnsServerList -Requested $Config[$section][$key]).Rejected
            if ($rejected.Count -gt 0) {
                "    " + (Get-LogString -Key 'sysconfig.plan.invalid_entries' -Parameters @{ Entries = ($rejected -join ', ') })
            }
            "    " + (Get-TargetAdapterSummary)
        }
        if ($name -eq 'Network.GamingOptimizations') {
            "    " + (Get-TargetAdapterSummary -IncludeDomainJoined)
        }
        if ($name -eq 'Performance.OptimizeServices') {
            "    " + (Get-LogString -Key 'sysconfig.plan.services_disabled' -Parameters @{ Services = ((Get-ServicesList -ListType 'ToDisable') -join ', ') })
            "    " + (Get-LogString -Key 'sysconfig.plan.services_manual' -Parameters @{ Services = ((Get-ServicesList -ListType 'ToManual') -join ', ') })
        }
        if ($name -eq 'Privacy.DisableTelemetry') {
            "    " + (Get-LogString -Key 'sysconfig.plan.services_disabled' -Parameters @{ Services = (Get-TelemetryServiceName) })
        }
    }

    if ($restartsExplorer) {
        Get-LogString -Key 'sysconfig.plan.explorer_restart'
    }
    Get-LogString -Key 'sysconfig.plan.account' -Parameters @{ Account = (Get-DeploymentAccountName) }
}

function Get-TargetAdapterSummary {
    <#
    .SYNOPSIS
        Says which adapters a per-adapter change would reach. Only the DNS change
        is skipped on a domain-joined computer.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [switch]$IncludeDomainJoined
    )

    try {
        if (-not $IncludeDomainJoined -and (Test-DomainJoined)) {
            return Get-LogString -Key 'sysconfig.plan.dns_domain_joined'
        }
        $names = @(Get-DnsTargetAdapter | ForEach-Object { $_.Name })
        if ($names.Count -eq 0) {
            return Get-LogString -Key 'sysconfig.plan.dns_no_adapter'
        }
        return Get-LogString -Key 'sysconfig.plan.dns_adapters' -Parameters @{ Adapters = ($names -join ', ') }
    } catch {
        return Get-LogString -Key 'sysconfig.plan.dns_unreadable' -Parameters @{ Error = $_.Exception.Message }
    }
}

function Get-TelemetryServiceName {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $settings = Get-SystemSettings
    if ($null -ne $settings -and $null -ne $settings.Services -and $settings.Services.Telemetry) {
        return $settings.Services.Telemetry
    }
    return 'DiagTrack'
}

function Get-SystemConfigPreviousState {
    <#
    .SYNOPSIS
        Describes the current DNS servers, service start types, firewall state and
        power plan that the configuration is about to change.
    .DESCRIPTION
        There is no rollback: these lines must be enough to restore by hand.
        A value that cannot be read is reported as such.

    .PARAMETER Config
        System configuration hashtable.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable]$Config
    )

    $script:RecordedDnsAdapters.Clear()
    if (Test-ConfigRequest -Config $Config -Section 'Network' -Key 'DnsServers') {
        try {
            $adapters = @(if (-not (Test-DomainJoined)) { Get-DnsTargetAdapter })
        } catch {
            $adapters = @()
            Get-LogString -Key 'sysconfig.previous.unreadable' -Parameters @{ Item = 'DNS'; Error = $_.Exception.Message }
        }
        # One adapter that cannot be read must not stop the record of the others
        foreach ($adapter in $adapters) {
            try {
                Get-DnsPreviousState -Adapter $adapter
            } catch {
                Get-LogString -Key 'sysconfig.previous.unreadable' -Parameters @{ Item = "DNS ($($adapter.Name))"; Error = $_.Exception.Message }
            }
        }
    }

    $services = @()
    if (Test-ConfigRequest -Config $Config -Section 'Performance' -Key 'OptimizeServices') {
        $services += @(Get-ServicesList -ListType 'ToDisable') + @(Get-ServicesList -ListType 'ToManual')
    }
    if (Test-ConfigRequest -Config $Config -Section 'Privacy' -Key 'DisableTelemetry') {
        $services += Get-TelemetryServiceName
    }
    foreach ($service in $services) {
        $current = Get-Service -Name $service -ErrorAction SilentlyContinue
        if ($current) {
            $startType = "$($current.StartType)"
            if ($startType -eq 'Automatic' -and (Test-ServiceDelayedStart -Name $service)) {
                $startType += " $(Get-LogString -Key 'sysconfig.previous.delayed_start')"
            }
            Get-LogString -Key 'sysconfig.previous.service' -Parameters @{ Service = $service; StartType = $startType; Status = $current.Status }
        }
    }

    if (Test-ConfigRequest -Config $Config -Section 'Security' -Key 'Firewall') {
        try {
            foreach ($firewallProfile in @(Get-NetFirewallProfile -ErrorAction Stop)) {
                Get-LogString -Key 'sysconfig.previous.firewall' -Parameters @{ Profile = $firewallProfile.Name; Enabled = $firewallProfile.Enabled }
            }
        } catch {
            Get-LogString -Key 'sysconfig.previous.unreadable' -Parameters @{ Item = 'Firewall'; Error = $_.Exception.Message }
        }
    }

    if (Test-ConfigRequest -Config $Config -Section 'Performance' -Key 'PowerPlan') {
        try {
            Get-LogString -Key 'sysconfig.previous.power_plan' -Parameters @{ Plan = (Get-ActivePowerPlan) }
        } catch {
            Get-LogString -Key 'sysconfig.previous.unreadable' -Parameters @{ Item = 'PowerPlan'; Error = $_.Exception.Message }
        }
    }
}

function Test-ServiceDelayedStart {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $values = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -ErrorAction SilentlyContinue
    return [bool]($values -and $values.PSObject.Properties['DelayedAutostart'] -and $values.DelayedAutostart -eq 1)
}

function Get-DnsAssignmentMode {
    <#
    .SYNOPSIS
        Says whether the IPv4 DNS servers of an adapter are manual or automatic.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        $Adapter
    )

    if (-not $Adapter.PSObject.Properties['InterfaceGuid']) {
        return 'unknown'
    }
    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($Adapter.InterfaceGuid)"
    $values = Get-ItemProperty -LiteralPath $path -ErrorAction SilentlyContinue
    if ($values -and $values.PSObject.Properties['NameServer'] -and $values.NameServer) {
        return 'manual'
    }
    return 'automatic (DHCP)'
}

# === MAIN CONFIGURATION FUNCTION ===

function Set-SystemConfiguration {
    <#
    .SYNOPSIS
        Applies complete system configuration from profile.
    .DESCRIPTION
        Serves as the top-level entry point for applying all system configuration sections from a
        deployment profile. Delegates to the individual configuration functions (Explorer, Taskbar,
        Privacy, Network, Performance, and Security) based on which sections are present.

    .PARAMETER Config
        System configuration hashtable from profile JSON
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    Write-Host ""
    Write-Status -Message (Get-LogString -Key 'sysconfig.title') -Level 'Info'
    Write-Host ""

    Test-SystemConfigKey -Config $Config | Out-Null
    $script:SkippedSettings.Clear()
    $script:DeferredFailures.Clear()

    $failedSections = @()
    foreach ($section in @($script:SupportedSystemConfigKeys.Keys)) {
        if (-not $Config.ContainsKey($section)) {
            continue
        }

        $sectionConfig = $Config[$section]
        if ($null -eq $sectionConfig -or ($sectionConfig -is [System.Collections.IDictionary] -and $sectionConfig.Count -eq 0)) {
            continue
        }

        # One failing section must not prevent the following ones
        $errors = @()
        $script:DeferredFailures.Clear()
        try {
            & "Set-${section}Configuration" -Config $sectionConfig
        }
        catch {
            $errors += $_.Exception.Message
        }
        $errors += $script:DeferredFailures.ToArray()

        if ($errors.Count -gt 0) {
            $failure = $errors -join ', '
            $failedSections += "$section ($failure)"
            Write-Status -Message (Get-LogString -Key 'sysconfig.section_failed' -Parameters @{ Section = $section; Error = $failure } -DefaultValue "System configuration section '{Section}' failed: {Error}") -Level 'Error'
        }
    }

    Write-Host ""
    Write-Status -Message (Get-LogString -Key 'sysconfig.restart_note') -Level 'Warning'

    if ($failedSections.Count -gt 0) {
        $message = Get-LogString -Key 'sysconfig.failed' -Parameters @{ Error = ($failedSections -join ', ') }
        Write-Status -Message $message -Level 'Error'
        throw $message
    }

    Write-Status -Message (Get-LogString -Key 'sysconfig.completed') -Level 'Success'
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Get-SystemSettings',
    'Get-SystemConfigRegistryPath',
    'Get-RegistryValueDefinition',
    'Get-PowerPlanGuid',
    'Get-ServicesList',
    'Get-TimeoutValue',
    'Set-RegistryValue',
    'Set-RegistrySettingFromConfig',
    'Set-ExplorerConfiguration',
    'Set-TaskbarConfiguration',
    'Set-NetworkConfiguration',
    'Set-PrivacyConfiguration',
    'Set-PerformanceConfiguration',
    'Set-SecurityConfiguration',
    'Set-SystemConfiguration',
    'Get-SupportedSystemConfigKey',
    'Test-SystemConfigKey',
    'Get-SystemChangePlan',
    'Get-SystemConfigPreviousState',
    'Get-SystemConfigSkipped',
    'Get-SystemConfigAccountWarning'
)
