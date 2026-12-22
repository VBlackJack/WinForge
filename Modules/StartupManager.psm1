<#
.SYNOPSIS
    WinForge - Startup Manager v3.7.2

.DESCRIPTION
    Module for managing Windows startup applications:
    - Detects startup entries (Registry, Startup folders, Task Scheduler)
    - Disables/enables startup applications
    - Lists all startup applications

.NOTES
    Author: Julien Bombled
    v3.7.2
    Requires: PowerShell 5.1+, Administrator privileges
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

# Import DirectoryConstants for centralized registry paths
$script:DirectoryConstantsPath = Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'
if (-not (Get-Command -Name Get-RegistryPath -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DirectoryConstantsPath) {
        Import-Module -Name $script:DirectoryConstantsPath -Force
    }
}

# === STARTUP LOCATIONS ===
$script:StartupLocations = @{
    CurrentUserRun = (Get-RegistryPath -PathKey 'CurrentUserRun')
    CurrentUserRunOnce = (Get-RegistryPath -PathKey 'CurrentUserRunOnce')
    LocalMachineRun = (Get-RegistryPath -PathKey 'LocalMachineRun')
    LocalMachineRunOnce = (Get-RegistryPath -PathKey 'LocalMachineRunOnce')
    # No centralized key for WOW6432Node Run path - keeping as-is
    LocalMachineRun64 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    CurrentUserStartup = [Environment]::GetFolderPath('Startup')
    CommonStartup = [Environment]::GetFolderPath('CommonStartup')
}

# === BACKUP SETTINGS ===

# Removed entries are saved below this folder of the local application data
$script:BackupRelativePath = 'WinForge\Backups\Startup'
$script:BackupTimestampFormat = 'yyyyMMdd_HHmmss'

# === HELPER FUNCTIONS ===

function Get-StartupBackupDirectory {
    <#
    .SYNOPSIS
        Returns the backup folder of the current run.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) $script:BackupRelativePath
    return Join-Path $root (Get-Date -Format $script:BackupTimestampFormat)
}

function Save-StartupBackupRecord {
    <#
    .SYNOPSIS
        Writes one backup record as a JSON file. Throws when it cannot be written.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Directory,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Record
    )

    New-Item -ItemType Directory -Path $Directory -Force -ErrorAction Stop | Out-Null
    $file = Join-Path $Directory ('{0}.json' -f [guid]::NewGuid().ToString('N'))
    ConvertTo-Json -InputObject $Record -Depth 4 | Set-Content -LiteralPath $file -Encoding UTF8 -ErrorAction Stop
}

function Disable-StartupRegistryValue {
    <#
    .SYNOPSIS
        Backs up a startup registry value, then removes it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$App,

        [Parameter(Mandatory)]
        [string]$BackupDirectory
    )

    $key = Get-Item -LiteralPath $App.Path -ErrorAction Stop
    try {
        $record = [ordered]@{
            ValueName = $App.Name
            Type      = $key.GetValueKind($App.Name).ToString()
            Data      = $key.GetValue($App.Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            Key       = $App.Path
            Date      = (Get-Date -Format 'o')
        }
    }
    finally {
        $key.Close()
    }

    Save-StartupBackupRecord -Directory $BackupDirectory -Record $record

    # DeleteValue takes the name literally, unlike Remove-ItemProperty -Name (wildcards)
    $readOnlyKey = Get-Item -LiteralPath $App.Path -ErrorAction Stop
    try {
        $writableKey = $readOnlyKey.OpenSubKey('', $true)
        try {
            $writableKey.DeleteValue($App.Name, $true)
        }
        finally {
            $writableKey.Close()
        }
    }
    finally {
        $readOnlyKey.Close()
    }
}

function Move-StartupShortcut {
    <#
    .SYNOPSIS
        Moves a startup shortcut to the backup folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$App,

        [Parameter(Mandatory)]
        [string]$BackupDirectory
    )

    $targetDirectory = Join-Path $BackupDirectory $App.Location
    $target = Join-Path $targetDirectory (Split-Path -Leaf $App.Path)

    New-Item -ItemType Directory -Path $targetDirectory -Force -ErrorAction Stop | Out-Null
    Save-StartupBackupRecord -Directory $BackupDirectory -Record ([ordered]@{
            Shortcut   = $App.Path
            BackupPath = $target
            Date       = (Get-Date -Format 'o')
        })
    Move-Item -LiteralPath $App.Path -Destination $target -ErrorAction Stop
}

function Invoke-StartupEntryRemoval {
    <#
    .SYNOPSIS
        Disables every startup entry matching a name and counts the outcomes.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$Location
    )

    $startupApps = Get-StartupApplications

    # Filter by name (supports wildcards)
    $matchingApps = @($startupApps | Where-Object { $_.Name -like $Name })

    if ($Location) {
        $matchingApps = @($matchingApps | Where-Object { $_.Location -eq $Location })
    }

    $outcome = [PSCustomObject]@{ Matched = $matchingApps.Count; Disabled = 0; Failed = 0 }

    if ($matchingApps.Count -eq 0) {
        Write-Status -Message (Get-LogString -Key 'startup.not_found' -Parameters @{ Name = $Name }) -Level 'Warning'
        return $outcome
    }

    $backupDirectory = Get-StartupBackupDirectory

    foreach ($app in $matchingApps) {
        try {
            switch ($app.Type) {
                'Registry' {
                    if ($PSCmdlet.ShouldProcess($app.Name, "Remove from registry: $($app.Path)")) {
                        Disable-StartupRegistryValue -App $app -BackupDirectory $backupDirectory
                        Write-Status -Message (Get-LogString -Key 'startup.disabled_registry' -Parameters @{ Name = $app.Name; Location = $app.Location }) -Level 'Success'
                        $outcome.Disabled++
                    }
                }
                'Shortcut' {
                    if ($PSCmdlet.ShouldProcess($app.Name, "Move shortcut to backup: $($app.Path)")) {
                        Move-StartupShortcut -App $app -BackupDirectory $backupDirectory
                        Write-Status -Message (Get-LogString -Key 'startup.disabled_shortcut' -Parameters @{ Name = $app.Name }) -Level 'Success'
                        $outcome.Disabled++
                    }
                }
                'ScheduledTask' {
                    if ($PSCmdlet.ShouldProcess($app.Name, "Disable scheduled task")) {
                        Save-StartupBackupRecord -Directory $backupDirectory -Record ([ordered]@{
                                TaskName = $app.Name
                                TaskPath = $app.Path
                                Date     = (Get-Date -Format 'o')
                            })
                        Disable-ScheduledTask -TaskName $app.Name -TaskPath $app.Path -ErrorAction Stop | Out-Null
                        Write-Status -Message (Get-LogString -Key 'startup.disabled_task' -Parameters @{ Name = $app.Name }) -Level 'Success'
                        $outcome.Disabled++
                    }
                }
            }
        }
        catch {
            $outcome.Failed++
            Write-Status -Message (Get-LogString -Key 'startup.failed_disable' -Parameters @{ Name = $app.Name; Error = $_.Exception.Message }) -Level 'Error'
        }
    }

    return $outcome
}

<#
.SYNOPSIS
    Gets all startup applications
.DESCRIPTION
    Scans registry and startup folders for applications that run at startup
.EXAMPLE
    $startupApps = Get-StartupApplications
#>
function Get-StartupApplications {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param()

    $startupApps = @()

    # Registry locations
    foreach ($location in $script:StartupLocations.Keys) {
        if ($location -like '*Startup') {
            # Startup folder
            $path = $script:StartupLocations[$location]
            if (Test-Path $path) {
                $shortcuts = Get-ChildItem -Path $path -Filter "*.lnk" -ErrorAction SilentlyContinue
                foreach ($shortcut in $shortcuts) {
                    $startupApps += [PSCustomObject]@{
                        Name = [System.IO.Path]::GetFileNameWithoutExtension($shortcut.Name)
                        Location = $location
                        Path = $shortcut.FullName
                        Type = 'Shortcut'
                        Command = $null
                    }
                }
            }
        }
        else {
            # Registry key
            $regPath = $script:StartupLocations[$location]
            if (Test-Path $regPath) {
                $items = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
                if ($items) {
                    $items.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object {
                        $startupApps += [PSCustomObject]@{
                            Name = $_.Name
                            Location = $location
                            Path = $regPath
                            Type = 'Registry'
                            Command = $_.Value
                        }
                    }
                }
            }
        }
    }

    # Task Scheduler startup tasks
    try {
        $tasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
            $_.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }
        }

        foreach ($task in $tasks) {
            $startupApps += [PSCustomObject]@{
                Name = $task.TaskName
                Location = 'TaskScheduler'
                Path = $task.TaskPath
                Type = 'ScheduledTask'
                # COM handler actions have no Execute property
                Command = if ($task.Actions[0].PSObject.Properties['Execute']) { $task.Actions[0].Execute } else { $null }
            }
        }
    }
    catch {
        Write-Status -Message (Get-LogString -Key 'startup.could_not_enum_tasks' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
    }

    return $startupApps
}

<#
.SYNOPSIS
    Disables a startup application
.DESCRIPTION
    Removes or disables a startup entry
.PARAMETER Name
    Name of the application to disable (supports wildcards). Entries under
    HKLM Run and in the common Startup folder affect every account of the PC.
.PARAMETER Location
    Specific location to target (optional). LocalMachineRun, LocalMachineRunOnce,
    LocalMachineRun64 and CommonStartup affect every account.
.NOTES
    A record is written below %LOCALAPPDATA%\WinForge\Backups\Startup before
    anything is changed. To restore: recreate the registry value from its record,
    move the shortcut back, or run Enable-ScheduledTask with the recorded name and path.
.EXAMPLE
    Disable-StartupApplication -Name "Discord"
.EXAMPLE
    Disable-StartupApplication -Name "*Battle*"
#>
function Disable-StartupApplication {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter()]
        [string]$Location
    )

    $outcome = Invoke-StartupEntryRemoval -Name $Name -Location $Location -WhatIf:$WhatIfPreference
    return $outcome.Disabled -gt 0
}

<#
.SYNOPSIS
    Disables multiple startup applications
.DESCRIPTION
    Disables a list of startup applications
.PARAMETER ApplicationNames
    Array of application names to disable (supports wildcards)
.EXAMPLE
    Disable-StartupApplications -ApplicationNames @("Discord", "Battle.net", "Steam")
#>
function Disable-StartupApplications {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ApplicationNames
    )

    Write-Status -Message (Get-LogString -Key 'startup.disabling') -Level 'Info'

    $stats = [PSCustomObject]@{
        Total    = $ApplicationNames.Count
        Disabled = 0
        NotFound = 0
        Failed   = 0
    }

    foreach ($appName in $ApplicationNames) {
        Write-Status -Message (Get-LogString -Key 'startup.processing' -Parameters @{ Name = $appName }) -Level 'Verbose'

        $outcome = Invoke-StartupEntryRemoval -Name $appName -WhatIf:$WhatIfPreference

        $stats.Disabled += $outcome.Disabled
        $stats.Failed += $outcome.Failed
        if ($outcome.Matched -eq 0) {
            $stats.NotFound++
        }
    }

    # Summary
    Write-Host ""
    Write-Status -Message (Get-LogString -Key 'startup.summary_title') -Level 'Info'
    Write-Status -Message (Get-LogString -Key 'startup.total_processed' -Parameters @{ Count = $stats.Total }) -Level 'Info'
    Write-Status -Message (Get-LogString -Key 'startup.success_disabled' -Parameters @{ Count = $stats.Disabled }) -Level 'Success'

    if ($stats.NotFound -gt 0) {
        Write-Status -Message (Get-LogString -Key 'startup.not_found_count' -Parameters @{ Count = $stats.NotFound }) -Level 'Warning'
    }
    if ($stats.Failed -gt 0) {
        Write-Status -Message (Get-LogString -Key 'startup.failed_count' -Parameters @{ Count = $stats.Failed } -DefaultValue 'Could not disable: {Count}') -Level 'Error'
    }

    return $stats
}

<#
.SYNOPSIS
    Lists all startup applications
.DESCRIPTION
    Displays all applications configured to run at startup
.EXAMPLE
    Show-StartupApplications
#>
function Show-StartupApplications {
    [CmdletBinding()]
    param()

    Write-Status -Message (Get-LogString -Key 'startup.apps_title') -Level 'Info'

    $startupApps = @(Get-StartupApplications)

    if ($startupApps.Count -eq 0) {
        Write-Status -Message (Get-LogString -Key 'startup.no_apps_found') -Level 'Info'
        return
    }

    Write-Status -Message (Get-LogString -Key 'startup.found_count' -Parameters @{ Count = $startupApps.Count }) -Level 'Info'
    Write-Host ""

    # Group by location
    $grouped = $startupApps | Group-Object -Property Location

    foreach ($group in $grouped) {
        Write-Host (Get-LogString -Key 'startup.group_header' -Parameters @{ GroupName = $group.Name }) -ForegroundColor Cyan
        foreach ($app in $group.Group) {
            Write-Host (Get-LogString -Key 'startup.app_name' -Parameters @{ Name = $app.Name }) -ForegroundColor Yellow
            if ($app.Command) {
                Write-Host (Get-LogString -Key 'startup.app_command' -Parameters @{ Command = $app.Command }) -ForegroundColor Gray
            }
            elseif ($app.Path -and $app.Type -eq 'Shortcut') {
                Write-Host (Get-LogString -Key 'startup.app_path' -Parameters @{ Path = $app.Path }) -ForegroundColor Gray
            }
        }
        Write-Host ""
    }
}

<#
.SYNOPSIS
    Applies startup blacklist from configuration file
.DESCRIPTION
    Reads startup-blacklist.json and disables configured applications
.PARAMETER ConfigPath
    Path to the startup-blacklist.json file
.EXAMPLE
    Invoke-StartupBlacklist
.EXAMPLE
    Invoke-StartupBlacklist -ConfigPath "C:\Custom\startup-blacklist.json"
#>
function Invoke-StartupBlacklist {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [string]$ConfigPath
    )

    # Default path if not specified
    if ([string]::IsNullOrEmpty($ConfigPath)) {
        $repoRoot = Split-Path $script:ModuleRoot -Parent
        $ConfigPath = Join-Path $repoRoot 'Config\startup-blacklist.json'
    }

    Write-Status -Message (Get-LogString -Key 'startup.blacklist_title') -Level 'Info'

    # Applied: the list was read and processed. Disabled and Failed count startup entries.
    $result = [PSCustomObject]@{ Applied = $false; Disabled = 0; Failed = 0 }

    # Check if config file exists
    if (-not (Test-Path $ConfigPath)) {
        Write-Status -Message (Get-LogString -Key 'startup.blacklist_not_found' -Parameters @{ Path = $ConfigPath }) -Level 'Warning'
        return $result
    }

    try {
        # Load configuration
        $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json

        # Metadata lives under _meta; both values are optional
        $metadata = if ($config.PSObject.Properties['_meta']) { $config._meta } else { $config }
        $description = if ($metadata.PSObject.Properties['description']) { $metadata.description } else { '' }
        $version = if ($metadata.PSObject.Properties['version']) { $metadata.version } else { '' }

        Write-Status -Message (Get-LogString -Key 'startup.blacklist_loaded' -Parameters @{ Description = $description }) -Level 'Info'
        Write-Status -Message (Get-LogString -Key 'startup.blacklist_version' -Parameters @{ Version = $version }) -Level 'Verbose'

        # Filter applications marked for disabling (supports both old "Enabled" and new "ShouldDisable" property names)
        $appsToDisable = @($config.DisabledApplications | Where-Object {
                ($_.PSObject.Properties['ShouldDisable'] -and $_.ShouldDisable -eq $true) -or
                ($_.PSObject.Properties['Enabled'] -and $_.Enabled -eq $true)
            })

        if ($appsToDisable.Count -eq 0) {
            Write-Status -Message (Get-LogString -Key 'startup.no_apps_configured') -Level 'Info'
            $result.Applied = $true
            return $result
        }

        Write-Status -Message (Get-LogString -Key 'startup.apps_to_disable' -Parameters @{ Count = $appsToDisable.Count }) -Level 'Info'

        # Extract just the names
        $appNames = $appsToDisable | ForEach-Object { $_.Name }

        # Show what will be disabled
        Write-Host ""
        Write-Host (Get-LogString -Key 'startup.apps_list_header') -ForegroundColor Yellow
        foreach ($app in $appsToDisable) {
            Write-Host (Get-LogString -Key 'startup.app_name' -Parameters @{ Name = $app.Name }) -ForegroundColor White
            if ($app.PSObject.Properties['Reason'] -and $app.Reason) {
                Write-Host "    $(Get-LogString -Key 'startup.app_reason' -Parameters @{ Reason = $app.Reason })" -ForegroundColor Gray
            }
        }
        Write-Host ""

        # Disable the applications
        $stats = Disable-StartupApplications -ApplicationNames $appNames -WhatIf:$WhatIfPreference

        $result.Applied = $true
        $result.Disabled = $stats.Disabled
        $result.Failed = $stats.Failed

        if ($result.Failed -eq 0) {
            Write-Status -Message (Get-LogString -Key 'startup.blacklist_applied') -Level 'Success'
        }
    }
    catch {
        Write-Status -Message (Get-LogString -Key 'startup.blacklist_error' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
    }

    return $result
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Get-StartupApplications',
    'Disable-StartupApplication',
    'Disable-StartupApplications',
    'Show-StartupApplications',
    'Invoke-StartupBlacklist'
)
