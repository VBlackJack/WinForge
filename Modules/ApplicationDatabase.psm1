<#
.SYNOPSIS
    WinForge - Application Database v3.7.2

.DESCRIPTION
    Module for interacting with the centralized application database:
    - Database loading and caching
    - Application search and filtering
    - File watcher for automatic reload
    - Category and source management

.NOTES
    Author: Julien Bombled
    v3.7.2
    Last Updated: 2025-10-06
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

# Import Core module for native command output handling.
if (-not (Get-Command -Name Invoke-NativeCommandUtf8 -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:CoreModulePath) {
        Import-Module -Name $script:CoreModulePath -Force
    }
}

# Import Localization module for i18n support (optional - don't fail if not available)
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        try {
            Import-Module -Name $script:LocalizationModulePath -Force -ErrorAction SilentlyContinue
        } catch {
            Write-Verbose (Get-LogString 'database.localization.import_failed' @{ Error = $PSItem.Exception.Message })
        }
    }
}

# Import DirectoryConstants for path management
$script:DirectoryConstantsPath = Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'
if (-not (Get-Command -Name Get-WinForgeDirectory -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DirectoryConstantsPath) {
        Import-Module -Name $script:DirectoryConstantsPath -Force
    }
}

# Only a judged choco is run
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1') -ErrorAction Stop

# Use $script:ModuleRoot for consistent path resolution
$Script:DatabasePath = Join-Path $script:RepositoryRoot 'Apps\Database\applications.json'
$Script:RemovedApplicationsPath = Join-Path $script:RepositoryRoot 'Config\removed-applications.json'
$Script:DatabaseCache = $null
$Script:DatabaseLastModified = $null
$Script:FileWatcher = $null
$Script:FileWatcherEnabled = $false

# Bounds of DefaultPriority, as declared by Schemas/applications-database.schema.json
$script:MinimumPriority = 1
$script:MaximumPriority = 255

# Entries installed this way enable a Windows feature and have no package source
$script:WindowsFeatureInstallMethod = 'WindowsFeature'

# Catalogue tag of a runtime that other programs of the PC may use: a rollback keeps it
$script:SharedRuntimeTag = 'runtime-base'

# Optional fields an edit may set or clear
$script:ClearableOptionalProperties = @('InstallArguments', 'PreferredUpdateSource')

# === FILE WATCHER FUNCTIONS ===

function Enable-DatabaseFileWatcher {
    <#
    .SYNOPSIS
        Enables automatic database reload when the file changes.
    .DESCRIPTION
        Sets up a FileSystemWatcher to monitor the applications.json file
        and automatically invalidate the cache when changes are detected.
    #>
    [CmdletBinding()]
    param()

    if ($Script:FileWatcherEnabled) {
        Write-Verbose (Get-LogString 'database.filewatcher.already_enabled')
        return
    }

    try {
        $databaseDir = Split-Path $Script:DatabasePath -Parent
        $databaseFile = Split-Path $Script:DatabasePath -Leaf

        $Script:FileWatcher = New-Object System.IO.FileSystemWatcher
        $Script:FileWatcher.Path = $databaseDir
        $Script:FileWatcher.Filter = $databaseFile
        $Script:FileWatcher.NotifyFilter = [System.IO.NotifyFilters]::LastWrite -bor [System.IO.NotifyFilters]::Size
        $Script:FileWatcher.EnableRaisingEvents = $true

        # Register event handler for file changes
        Register-ObjectEvent -InputObject $Script:FileWatcher -EventName Changed -Action {
            $Script:DatabaseCache = $null
            Write-Verbose (Get-LogString 'database.filewatcher.cache_invalidated')
        } -SourceIdentifier 'WinForge.DatabaseWatcher' | Out-Null

        $Script:FileWatcherEnabled = $true
        Write-Verbose (Get-LogString 'database.filewatcher.enabled' @{ Path = $Script:DatabasePath })
    } catch {
        Write-Warning (Get-LogString 'database.filewatcher.enable_failed' @{ Error = $_.Exception.Message })
    }
}

function Disable-DatabaseFileWatcher {
    <#
    .SYNOPSIS
        Disables the database file watcher.
    .DESCRIPTION
        Unregisters the file system watcher event, disposes the watcher instance,
        and resets the watcher state. Silently handles cases where the watcher
        is already disabled or was never enabled.
    #>
    [CmdletBinding()]
    param()

    if (-not $Script:FileWatcherEnabled) {
        return
    }

    try {
        Unregister-Event -SourceIdentifier 'WinForge.DatabaseWatcher' -ErrorAction SilentlyContinue
        if ($Script:FileWatcher) {
            $Script:FileWatcher.EnableRaisingEvents = $false
            $Script:FileWatcher.Dispose()
            $Script:FileWatcher = $null
        }
        $Script:FileWatcherEnabled = $false
        Write-Verbose (Get-LogString 'database.filewatcher.disabled')
    } catch {
        Write-Warning (Get-LogString 'database.filewatcher.disable_failed' @{ Error = $_.Exception.Message })
    }
}

function Test-DatabaseFileChanged {
    <#
    .SYNOPSIS
        Checks if the database file has been modified since last load.
    .DESCRIPTION
        Compares the current LastWriteTime of the database JSON file against the
        timestamp recorded during the last load. Returns $false if the file does
        not exist or has never been loaded.
    .OUTPUTS
        Boolean indicating if file has changed.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-Path $Script:DatabasePath)) {
        return $false
    }

    $currentModified = (Get-Item $Script:DatabasePath).LastWriteTime
    if ($null -eq $Script:DatabaseLastModified) {
        return $false
    }

    return ($currentModified -gt $Script:DatabaseLastModified)
}

function Clear-DatabaseCache {
    <#
    .SYNOPSIS
        Clears the database cache, forcing a reload on next access.
    .DESCRIPTION
        Resets both the in-memory database cache and the last-modified timestamp,
        ensuring the next call to load the application database will re-read
        from disk rather than returning stale cached data.
    #>
    [CmdletBinding()]
    param()

    $Script:DatabaseCache = $null
    $Script:DatabaseLastModified = $null
    Write-Verbose (Get-LogString 'database.cache.cleared')
}

<#
.SYNOPSIS
    Loads the application database from JSON file
.DESCRIPTION
    Reads and caches the centralized application database
.EXAMPLE
    $db = Get-ApplicationDatabase
#>
function Get-ApplicationDatabase {
    [CmdletBinding()]
    param(
        [Parameter()]
        [switch]$ForceReload
    )

    try {
        # Check if reload is needed (manual or file watcher triggered)
        if ($ForceReload) {
            $Script:DatabaseCache = $null
        }

        # Return cached version if available
        if ($null -ne $Script:DatabaseCache) {
            return $Script:DatabaseCache
        }

        if (-not (Test-Path $Script:DatabasePath)) {
            throw (New-ValidationException -Message (Get-LogString 'database.load.not_found' @{ Path = $Script:DatabasePath }))
        }

        $jsonContent = Get-Content -Path $Script:DatabasePath -Raw -Encoding UTF8
        $Script:DatabaseCache = $jsonContent | ConvertFrom-Json
        $Script:DatabaseLastModified = (Get-Item $Script:DatabasePath).LastWriteTime

        # PS5.1 compatible: PSCustomObject doesn't have .Count, use Measure-Object
        $appCount = ($Script:DatabaseCache.Applications.PSObject.Properties | Measure-Object).Count
        Write-Verbose (Get-LogString 'database.load.success' @{ Count = $appCount })

        return $Script:DatabaseCache
    }
    catch {
        Write-Error (Get-LogString 'database.load.failed' @{ Error = $_ })
        return $null
    }
}

<#
.SYNOPSIS
    Gets an application by its ID from the database
.DESCRIPTION
    Retrieves application information from the centralized database
.PARAMETER AppId
    The unique identifier for the application (e.g., "GoogleChrome", "VSCode")
.EXAMPLE
    $app = Get-ApplicationById -AppId "GoogleChrome"
#>
function Get-ApplicationById {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppId
    )

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return $null
    }

    $app = $database.Applications.PSObject.Properties | Where-Object { $_.Name -eq $AppId } | Select-Object -ExpandProperty Value -First 1

    if ($null -eq $app) {
        Write-Warning (Get-LogString 'database.application.not_found' @{ AppId = $AppId })
        return $null
    }

    # Add the AppId to the returned object
    $app | Add-Member -NotePropertyName "AppId" -NotePropertyValue $AppId -Force

    return $app
}

<#
.SYNOPSIS
    Reads what is known of an application the catalogue no longer offers
.DESCRIPTION
    To call only after a catalogue miss: a catalogue the user changed or imported may still
    hold the entry. A catalogue that cannot be read makes every lookup miss, so nothing is
    given then. An identifier that is not listed, an absent file and a file that cannot
    be read all give nothing, so that the caller keeps its generic message. The replacement
    is only reported, never substituted.
.PARAMETER AppId
    Identifier that was not found in the catalogue
.PARAMETER Path
    List to read, Config\removed-applications.json by default
.OUTPUTS
    [PSCustomObject] AppId, Name, Reason (code), Replacement (display name or empty),
    Description (English sentence part: reason and replacement), or nothing
.EXAMPLE
    Get-RemovedApplication -AppId 'FileZilla'
#>
function Get-RemovedApplication {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId,

        [Parameter()]
        [string]$Path = $Script:RemovedApplicationsPath
    )

    $database = Get-ApplicationDatabase -ErrorAction SilentlyContinue
    if ($null -eq $database -or -not $database.PSObject.Properties['Applications'] -or
        @($database.Applications.PSObject.Properties).Count -eq 0) {
        return
    }

    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            return
        }
        $list = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        $property = $list.applications.PSObject.Properties[$AppId]
        if ($null -eq $property) {
            return
        }
        $entry = $property.Value
        $name = [string]$entry.name
        $reason = [string]$entry.reason
        $replacementId = if ($entry.PSObject.Properties['replacement']) { [string]$entry.replacement } else { '' }
    }
    catch {
        Write-Verbose "Removed application list not readable: $($_.Exception.Message)"
        return
    }

    # An unknown code has no text to show
    $reasonText = Get-LogString -Key "removedApplications.reason.$reason" -DefaultValue ' '
    if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($reasonText)) {
        return
    }

    $replacement = ''
    if ($replacementId) {
        $replacement = $replacementId
        if ($database.Applications.PSObject.Properties[$replacementId]) {
            $replacement = [string]$database.Applications.$replacementId.Name
        }
    }

    $description = $reasonText
    if ($replacement) {
        $description = Get-LogString -Key 'removedApplications.withReplacement' -Parameters @{ Reason = $reasonText; Replacement = $replacement }
    }

    return [PSCustomObject]@{
        AppId = $property.Name
        Name = $name
        Reason = $reason
        Replacement = $replacement
        Description = $description
    }
}

<#
.SYNOPSIS
    Tells whether an application is a shared runtime, which a rollback keeps
.DESCRIPTION
    Looks the application up in the catalogue by its ID. A rollback record carries no ID,
    so it is matched by name, or by the package identifier of its installation method.
    A catalogue that cannot be read answers false.
.PARAMETER AppId
    Catalogue identifier of the application
.PARAMETER Name
    Application name, as recorded for a rollback
.PARAMETER Method
    Installation method of the recorded package
.PARAMETER Identifier
    Package identifier for that method
.EXAMPLE
    Test-SharedRuntimeApplication -AppId 'VCRedist'
#>
function Test-SharedRuntimeApplication {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [string]$AppId,

        [Parameter()]
        [string]$Name,

        [Parameter()]
        [string]$Method,

        [Parameter()]
        [string]$Identifier
    )

    try {
        # An unreadable catalogue must not stop the rollback
        $database = Get-ApplicationDatabase -ErrorAction SilentlyContinue
        if ($null -eq $database) {
            return $false
        }

        # An ID names its entry: no need to scan the others
        $entries = if ($AppId) { $database.Applications.PSObject.Properties[$AppId] } else { $database.Applications.PSObject.Properties }
        foreach ($entry in @($entries | Where-Object { $null -ne $_ })) {
            if (@(Get-ObjectPropertyValue -InputObject $entry.Value -PropertyName 'Tags') -notcontains $script:SharedRuntimeTag) {
                continue
            }
            if ($AppId -or ($Name -and (Get-ObjectPropertyValue -InputObject $entry.Value -PropertyName 'Name') -eq $Name)) {
                return $true
            }
            $sources = Get-ObjectPropertyValue -InputObject $entry.Value -PropertyName 'Sources'
            if ($Method -and $Identifier -and $sources -and
                (Get-ObjectPropertyValue -InputObject $sources -PropertyName $Method) -eq $Identifier) {
                return $true
            }
        }
    } catch {
        Write-Verbose (Get-LogString 'database.load.failed' @{ Error = $_.Exception.Message })
    }
    return $false
}

<#
.SYNOPSIS
    Gets all applications from the database
.DESCRIPTION
    Returns all applications in the database, optionally filtered by category or tag
.PARAMETER Category
    Filter by category (e.g., "Browser", "Development", "Gaming")
.PARAMETER Tag
    Filter by tag (e.g., "essential", "popular", "open-source")
.PARAMETER Verified
    Only return verified applications
.EXAMPLE
    $allApps = Get-AllApplications
.EXAMPLE
    $browsers = Get-AllApplications -Category "Browser"
.EXAMPLE
    $essentialApps = Get-AllApplications -Tag "essential"
#>
function Get-AllApplications {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$Category,

        [Parameter(Mandatory = $false)]
        [string]$Tag,

        [Parameter(Mandatory = $false)]
        [switch]$Verified
    )

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return @()
    }

    $apps = New-Object 'System.Collections.Generic.List[object]'

    foreach ($prop in $database.Applications.PSObject.Properties) {
        $app = $prop.Value
        $app | Add-Member -NotePropertyName "AppId" -NotePropertyValue $prop.Name -Force

        # Apply filters
        $include = $true

        if ($Category -and $app.Category -ne $Category) {
            $include = $false
        }

        # An entry may omit these two, and reading a missing property throws under StrictMode
        if ($Tag -and (Get-ObjectPropertyValue -InputObject $app -PropertyName 'Tags') -notcontains $Tag) {
            $include = $false
        }

        if ($Verified -and -not (Get-ObjectPropertyValue -InputObject $app -PropertyName 'Verified')) {
            $include = $false
        }

        if ($include) {
            $apps.Add($app) | Out-Null
        }
    }

    return $apps.ToArray()
}

<#
.SYNOPSIS
    Searches for applications by name
.DESCRIPTION
    Performs a case-insensitive search for applications matching the search term
.PARAMETER SearchTerm
    The search term to match against application names
.EXAMPLE
    $results = Search-Applications -SearchTerm "chrome"
#>
function Search-Applications {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SearchTerm
    )

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return @()
    }

    $results = New-Object 'System.Collections.Generic.List[object]'

    foreach ($prop in $database.Applications.PSObject.Properties) {
        $app = $prop.Value

        if ($app.Name -like "*$SearchTerm*") {
            $app | Add-Member -NotePropertyName "AppId" -NotePropertyValue $prop.Name -Force
            $results.Add($app) | Out-Null
        }
    }

    return $results.ToArray()
}

<#
.SYNOPSIS
    Converts a database application to profile format
.DESCRIPTION
    Converts an application from the database format to the profile JSON format
.PARAMETER App
    The application object from the database
.PARAMETER Priority
    The priority to assign to the application
.PARAMETER Required
    Whether the application is required
.EXAMPLE
    $profileApp = ConvertTo-ProfileApplication -App $dbApp -Priority 10 -Required $true
#>
function ConvertTo-ProfileApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$App,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Priority = $null,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Required = $null
    )

    # Use defaults from database if not specified
    # Allow explicit Priority = 0 (highest priority), only use default if truly not specified
    # Use [object] type with $null default to avoid PowerShell auto-coercion (int→0, bool→$false)
    if ($null -eq $Priority) {
        $Priority = $App.DefaultPriority
    } else {
        # Validate Priority is numeric
        if ($Priority -isnot [int] -and $Priority -isnot [long]) {
            try {
                $Priority = [int]$Priority
            } catch {
                throw (New-ValidationException -Message (Get-LogString 'database.validation.priority_invalid' @{ Value = $Priority; Type = $Priority.GetType().Name }))
            }
        }
    }

    if ($null -eq $Required) {
        $Required = $App.DefaultRequired
    } else {
        # Validate Required is boolean or convertible to boolean
        if ($Required -isnot [bool]) {
            # Support numeric boolean: 0 = false, non-zero = true (common in JSON)
            if ($Required -is [int] -or $Required -is [long] -or $Required -is [byte]) {
                $Required = [bool]$Required
            } else {
                # Try string parsing: "true", "false", "0", "1"
                try {
                    if ($Required -match '^\s*(0|1)\s*$') {
                        $Required = [bool][int]$Required
                    } else {
                        $Required = [bool]::Parse($Required)
                    }
                } catch {
                    throw (New-ValidationException -Message (Get-LogString 'database.validation.required_invalid' @{ Value = $Required; Type = $Required.GetType().Name }))
                }
            }
        }
    }

    $profileApp = [PSCustomObject]@{
        AppId                    = $App.AppId
        Name                     = $App.Name
        Priority                 = $Priority
        Required                 = $Required
        Category                 = $App.Category
        Sources                  = $App.Sources
        Detection                = $App.Detection
        EnvironmentRestrictions  = $App.EnvironmentRestrictions
    }

    # Add optional fields if they exist (PS5.1 compatible: check property existence first)
    if ($null -ne $App.PSObject.Properties['InstallMethod'] -and $App.InstallMethod) {
        $profileApp | Add-Member -NotePropertyName "InstallMethod" -NotePropertyValue $App.InstallMethod
    }

    if ($null -ne $App.PSObject.Properties['InstallArguments'] -and $App.InstallArguments) {
        $profileApp | Add-Member -NotePropertyName "InstallArguments" -NotePropertyValue $App.InstallArguments
    }

    if ($null -ne $App.PSObject.Properties['InstallationOptions'] -and $App.InstallationOptions) {
        $profileApp | Add-Member -NotePropertyName "InstallationOptions" -NotePropertyValue $App.InstallationOptions
    }

    if ($null -ne $App.PSObject.Properties['Notes'] -and $App.Notes) {
        $profileApp | Add-Member -NotePropertyName "Notes" -NotePropertyValue $App.Notes
    }

    foreach ($optionalField in @('SourceEvidence', 'SourceLock', 'ManualInstallOnly', 'InstallNotes')) {
        if ($App.PSObject.Properties[$optionalField]) {
            $profileApp | Add-Member -NotePropertyName $optionalField -NotePropertyValue $App.$optionalField
        }
    }
    return $profileApp
}

<#
.SYNOPSIS
    Gets all available categories
.DESCRIPTION
    Returns all categories defined in the database
.EXAMPLE
    $categories = Get-ApplicationCategories
#>
function Get-ApplicationCategories {
    [CmdletBinding()]
    param()

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return @()
    }

    return $database.Categories.PSObject.Properties | ForEach-Object {
        $category = $_.Value
        $category | Add-Member -NotePropertyName "CategoryId" -NotePropertyValue $_.Name -Force
        $category
    }
}

<#
.SYNOPSIS
    Gets all available tags
.DESCRIPTION
    Returns all tags defined in the database
.EXAMPLE
    $tags = Get-ApplicationTags
#>
function Get-ApplicationTags {
    [CmdletBinding()]
    param()

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return @()
    }

    return $database.Tags.PSObject.Properties | ForEach-Object {
        [PSCustomObject]@{
            Tag         = $_.Name
            Description = $_.Value
        }
    }
}

<#
.SYNOPSIS
    Validates that all Winget IDs in the database are available
.DESCRIPTION
    Checks each application's Winget ID against the Winget repository
.PARAMETER UpdateDatabase
    If specified, updates the LastVerified and Verified fields in the database
.EXAMPLE
    $results = Test-ApplicationSources
#>
function Test-ApplicationSources {
    [CmdletBinding()]
    param()

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        Write-Error (Get-LogString 'database.validate.not_loaded')
        return
    }

    $results = @()
    $totalApps = ($database.Applications.PSObject.Properties | Measure-Object).Count
    $current = 0
    # Asked once for the whole run
    $choco = Get-RunnableChocolatey

    foreach ($prop in $database.Applications.PSObject.Properties) {
        $current++
        $app = $prop.Value
        $appId = $prop.Name

        Write-Progress -Activity (Get-LogString 'database.validate.progress_activity') -Status (Get-LogString 'database.validate.progress_status' @{ AppName = $app.Name; Current = $current; Total = $totalApps }) -PercentComplete (($current / $totalApps) * 100)

        $result = [PSCustomObject]@{
            AppId       = $appId
            Name        = $app.Name
            WingetValid = $null
            ChocoValid  = $null
            StoreValid  = $null
            AllValid    = $false
            Errors      = @()
        }

        # Added and imported entries omit the sources they do not use
        $sources = Get-ObjectPropertyValue -InputObject $app -PropertyName 'Sources'
        $wingetId = Get-ObjectPropertyValue -InputObject $sources -PropertyName 'Winget'
        $chocoId = Get-ObjectPropertyValue -InputObject $sources -PropertyName 'Chocolatey'
        $directUrl = Get-ObjectPropertyValue -InputObject $sources -PropertyName 'DirectUrl'

        # Test Winget
        if ($wingetId) {
            try {
                $wingetResult = Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList @('search', '--id', $wingetId, '--exact')
                $wingetTest = $wingetResult.Output
                # Winget returns 0 even when ID not found, must check output content
                $result.WingetValid = ($wingetResult.ExitCode -eq 0 -and $wingetTest -match [regex]::Escape($wingetId))
                if (-not $result.WingetValid) {
                    $result.Errors += (Get-LogString 'database.validate.winget_not_found' @{ WingetId = $wingetId })
                }
            }
            catch {
                $result.WingetValid = $false
                $result.Errors += (Get-LogString 'database.validate.winget_test_failed' @{ Error = $_ })
            }
        }
        else {
            $result.WingetValid = $null
        }

        # Test Chocolatey
        if ($chocoId -and $choco.Refusal) {
            # Not checked: the package is neither found nor missing
            $result.ChocoValid = $null
            $result.Errors += $choco.Refusal
        }
        elseif ($chocoId) {
            try {
                if (-not $choco.Program) { throw (Get-LogString 'install.method.choco_unavailable') }
                $chocoResult = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList @('search', $chocoId, '--exact', '--limit-output')
                $chocoTest = $chocoResult.Output
                $result.ChocoValid = ($chocoResult.ExitCode -eq 0 -and $chocoTest)
                if (-not $result.ChocoValid) {
                    $result.Errors += (Get-LogString 'database.validate.choco_not_found' @{ ChocoId = $chocoId })
                }
            }
            catch {
                $result.ChocoValid = $false
                $result.Errors += (Get-LogString 'database.validate.choco_test_failed' @{ Error = $_ })
            }
        }
        else {
            $result.ChocoValid = $null
        }

        # Store validation would require different approach (not implemented here)
        $result.StoreValid = $null

        # Determine if all sources are valid
        $hasAnySource = ($result.WingetValid -eq $true) -or ($result.ChocoValid -eq $true) -or $directUrl
        $result.AllValid = $hasAnySource

        $results += $result
    }

    Write-Progress -Activity "Validating Application Sources" -Completed

    return $results
}

<#
.SYNOPSIS
    Refreshes the database cache
.DESCRIPTION
    Clears the cached database and reloads it from disk
.EXAMPLE
    Reset-DatabaseCache
#>
function Reset-DatabaseCache {
    [CmdletBinding()]
    param()

    $Script:DatabaseCache = $null
    Write-Verbose (Get-LogString 'database.cache.cleared')
}

function Get-SourceCount {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Applications,

        [Parameter(Mandatory)]
        [string]$Source
    )

    return @($Applications | Where-Object {
            $sources = Get-ObjectPropertyValue -InputObject $_ -PropertyName 'Sources'
            Get-ObjectPropertyValue -InputObject $sources -PropertyName $Source
        }).Count
}

<#
.SYNOPSIS
    Gets database statistics
.DESCRIPTION
    Returns statistics about the application database
.EXAMPLE
    Get-DatabaseStatistics
#>
function Get-DatabaseStatistics {
    [CmdletBinding()]
    param()

    $database = Get-ApplicationDatabase
    if ($null -eq $database) {
        return $null
    }

    $allApplications = @(Get-AllApplications)

    $stats = [PSCustomObject]@{
        DatabaseVersion    = $database.DatabaseVersion
        LastUpdated        = $database.LastUpdated
        TotalApplications  = $database.TotalApplications
        TotalCategories    = ($database.Categories.PSObject.Properties | Measure-Object).Count
        TotalTags          = ($database.Tags.PSObject.Properties | Measure-Object).Count
        VerifiedApps       = ($allApplications | Where-Object { Get-ObjectPropertyValue -InputObject $_ -PropertyName 'Verified' } | Measure-Object).Count
        AppsWithWinget     = Get-SourceCount -Applications $allApplications -Source 'Winget'
        AppsWithChocolatey = Get-SourceCount -Applications $allApplications -Source 'Chocolatey'
        AppsWithStore      = Get-SourceCount -Applications $allApplications -Source 'Store'
        AppsWithDirectUrl  = Get-SourceCount -Applications $allApplications -Source 'DirectUrl'
    }

    return $stats
}

<#
.SYNOPSIS
    Gets dependencies for an application
.DESCRIPTION
    Returns the list of application dependencies with their metadata
.PARAMETER AppId
    The application ID to get dependencies for
.PARAMETER DependencyType
    Filter by dependency type: Required, Optional, Recommended, or All (default)
.EXAMPLE
    $deps = Get-ApplicationDependencies -AppId 'VSCode'
    $reqDeps = Get-ApplicationDependencies -AppId 'VSCode' -DependencyType 'Required'
#>
function Get-ApplicationDependencies {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId,

        [Parameter()]
        [ValidateSet('Required', 'Optional', 'Recommended', 'All')]
        [string]$DependencyType = 'All'
    )

    $app = Get-ApplicationById -AppId $AppId
    if ($null -eq $app) {
        Write-Warning (Get-LogString 'database.application.not_found_short' @{ AppId = $AppId })
        return @()
    }

    # Check if Dependencies property exists
    if ($null -eq $app.PSObject.Properties['Dependencies'] -or $null -eq $app.Dependencies) {
        return @()
    }

    $dependencies = @($app.Dependencies)

    # Filter by type if specified
    if ($DependencyType -ne 'All') {
        $dependencies = @($dependencies | Where-Object { $_.Type -eq $DependencyType.ToLower() })
    }

    # Resolve dependency details
    $resolvedDeps = foreach ($dep in $dependencies) {
        $depApp = Get-ApplicationById -AppId $dep.AppId
        [PSCustomObject]@{
            AppId       = $dep.AppId
            Name        = if ($depApp) { $depApp.Name } else { $dep.AppId }
            Type        = $dep.Type
            MinVersion  = $dep.MinVersion
            Reason      = $dep.Reason
            Resolved    = ($null -ne $depApp)
            Category    = if ($depApp) { $depApp.Category } else { $null }
        }
    }

    return $resolvedDeps
}

<#
.SYNOPSIS
    Resolves all dependencies for a list of applications
.DESCRIPTION
    Returns a sorted list of applications with dependencies resolved in correct installation order
.PARAMETER AppIds
    Array of application IDs to resolve
.PARAMETER IncludeOptional
    If specified, includes optional dependencies
.EXAMPLE
    $orderedApps = Resolve-ApplicationDependencies -AppIds @('VSCode', 'Docker')
#>
function Resolve-ApplicationDependencies {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string[]]$AppIds,

        [Parameter()]
        [switch]$IncludeOptional
    )

    $resolved = [System.Collections.Generic.HashSet[string]]::new()
    $result = [System.Collections.Generic.List[string]]::new()
    $visiting = [System.Collections.Generic.HashSet[string]]::new()

    function Resolve-Single {
        param([string]$Id)

        if ($resolved.Contains($Id)) {
            return
        }

        if ($visiting.Contains($Id)) {
            Write-Warning (Get-LogString 'database.dependency.circular_detected' @{ AppId = $Id })
            return
        }

        [void]$visiting.Add($Id)

        # Get dependencies
        $depTypes = @('Required', 'Recommended')
        if ($IncludeOptional) {
            $depTypes += 'Optional'
        }

        $deps = Get-ApplicationDependencies -AppId $Id -DependencyType 'All' |
            Where-Object { $_.Type -in $depTypes.ToLower() }

        foreach ($dep in $deps) {
            if ($dep.Resolved) {
                Resolve-Single -Id $dep.AppId
            }
        }

        [void]$visiting.Remove($Id)
        [void]$resolved.Add($Id)
        [void]$result.Add($Id)
    }

    foreach ($appId in $AppIds) {
        Resolve-Single -Id $appId
    }

    return $result.ToArray()
}

<#
.SYNOPSIS
    Checks if dependencies are satisfied for an application
.DESCRIPTION
    Verifies that all required dependencies for an application are present in a given list
.PARAMETER AppId
    The application ID to check
.PARAMETER InstalledAppIds
    List of AppIds that are already installed or selected
.EXAMPLE
    $satisfied = Test-DependenciesSatisfied -AppId 'VSCode' -InstalledAppIds @('Git', 'NodeJS')
#>
function Test-DependenciesSatisfied {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId,

        [Parameter(Mandatory)]
        [string[]]$InstalledAppIds
    )

    $deps = @(Get-ApplicationDependencies -AppId $AppId -DependencyType 'Required')

    $missing = @($deps | Where-Object { $_.AppId -notin $InstalledAppIds })

    return [PSCustomObject]@{
        AppId           = $AppId
        Satisfied       = ($missing.Count -eq 0)
        TotalRequired   = $deps.Count
        MissingCount    = $missing.Count
        MissingDeps     = $missing
    }
}

# === DATABASE MODIFICATION FUNCTIONS ===

function Get-ObjectPropertyValue {
    param(
        [Parameter()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter()]
        [object]$DefaultValue = $null
    )

    if ($null -eq $InputObject) {
        return $DefaultValue
    }

    # A [PSCustomObject] parameter also lets a hashtable through, whose keys are not properties.
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($PropertyName)) { return $InputObject[$PropertyName] }
        return $DefaultValue
    }

    $property = $InputObject.PSObject.Properties[$PropertyName]
    if ($null -eq $property) {
        return $DefaultValue
    }

    return $property.Value
}

function Copy-JsonObject {
    param(
        [Parameter()]
        [object]$InputObject
    )

    if ($null -eq $InputObject) {
        return $null
    }

    return $InputObject | ConvertTo-Json -Depth 20 | ConvertFrom-Json
}

function Set-JsonObjectProperty {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$InputObject,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter()]
        [object]$Value
    )

    if ($InputObject.PSObject.Properties[$PropertyName]) {
        $InputObject.$PropertyName = $Value
        return
    }

    $InputObject | Add-Member -NotePropertyName $PropertyName -NotePropertyValue $Value
}

function Remove-NullJsonProperties {
    param(
        [Parameter()]
        [object]$InputObject
    )

    if ($null -eq $InputObject) {
        return
    }

    if ($InputObject -is [System.Array]) {
        foreach ($item in $InputObject) {
            Remove-NullJsonProperties -InputObject $item
        }
        return
    }

    if ($InputObject -isnot [PSCustomObject]) {
        return
    }

    foreach ($property in @($InputObject.PSObject.Properties)) {
        if ($null -eq $property.Value) {
            $InputObject.PSObject.Properties.Remove($property.Name)
            continue
        }

        Remove-NullJsonProperties -InputObject $property.Value
    }
}

function ConvertTo-ComparableApplicationJson {
    param(
        [Parameter()]
        [object]$InputObject
    )

    $copy = Copy-JsonObject -InputObject $InputObject
    Remove-NullJsonProperties -InputObject $copy
    return $copy | ConvertTo-Json -Depth 20 -Compress
}

# The installation engine reads the four source keys directly, under StrictMode: an entry
# that omits one cannot be installed. Unused keys are stored as null, as supplied entries do.
function Complete-ApplicationSources {
    param(
        [Parameter()]
        [object]$Sources
    )

    $complete = if ($Sources -is [PSCustomObject]) { $Sources } else { [PSCustomObject]@{} }
    foreach ($name in @('Winget', 'Chocolatey', 'Store', 'DirectUrl')) {
        if (-not $complete.PSObject.Properties[$name]) {
            $complete | Add-Member -NotePropertyName $name -NotePropertyValue $null
        }
    }

    return $complete
}

# JSON reads 12 as an integer and 12.0, as some editors write it, as a fraction type.
function Test-WholeNumber {
    param([Parameter(Mandatory)][AllowNull()][object]$Value)

    if ($Value -is [int] -or $Value -is [long]) { return $true }
    return ($Value -is [double] -or $Value -is [decimal]) -and [Math]::Floor($Value) -eq $Value
}

# An imported file holds only the fields its writer used, while the catalogue readers
# expect the others. Values the file does hold are kept.
function Complete-ApplicationEntry {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Entry
    )

    $defaults = [ordered]@{
        Description             = ''
        DefaultPriority         = 50
        DefaultRequired         = $false
        Detection               = $null
        EnvironmentRestrictions = @()
        Tags                    = @()
        LastVerified            = ''
        Verified                = $false
        Homepage                = ''
    }

    foreach ($name in $defaults.Keys) {
        if ($null -eq (Get-ObjectPropertyValue -InputObject $Entry -PropertyName $name)) {
            $Entry | Add-Member -NotePropertyName $name -NotePropertyValue $defaults[$name] -Force
        }
    }

    if (Test-WholeNumber -Value $Entry.DefaultPriority) {
        $Entry.DefaultPriority = [int]$Entry.DefaultPriority
    }

    $sources = Complete-ApplicationSources -Sources (Get-ObjectPropertyValue -InputObject $Entry -PropertyName 'Sources')

    # Older editors stored the hash as SHA256 only, which the engine does not enforce.
    $legacyHash = [string](Get-ObjectPropertyValue -InputObject $sources -PropertyName 'SHA256')
    if ($legacyHash -match '^[A-Fa-f0-9]{64}$' -and
        -not (Get-ObjectPropertyValue -InputObject $sources -PropertyName 'ExpectedSHA256')) {
        $sources | Add-Member -NotePropertyName 'ExpectedSHA256' -NotePropertyValue $legacyHash -Force
    }

    $Entry | Add-Member -NotePropertyName 'Sources' -NotePropertyValue $sources -Force
}

function New-ApplicationDatabaseEntry {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [object]$ExistingApplication
    )

    # A new entry keeps every field it is given: a duplicate carries some that no editor shows
    $entry = if ($null -ne $ExistingApplication) {
        Copy-JsonObject -InputObject $ExistingApplication
    }
    else {
        Copy-JsonObject -InputObject $Application
    }

    if ($entry.PSObject.Properties['AppId']) {
        $entry.PSObject.Properties.Remove('AppId')
    }

    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Name' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Name' -DefaultValue '')
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Category' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Category' -DefaultValue '')
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Description' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Description' -DefaultValue '')
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Sources' -Value (Complete-ApplicationSources -Sources (Copy-JsonObject -InputObject (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Sources')))
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Detection' -Value (Copy-JsonObject -InputObject (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Detection'))
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'DefaultPriority' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'DefaultPriority' -DefaultValue 50)
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'DefaultRequired' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'DefaultRequired' -DefaultValue $false)
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'EnvironmentRestrictions' -Value @(Get-ObjectPropertyValue -InputObject $Application -PropertyName 'EnvironmentRestrictions' -DefaultValue @())
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Tags' -Value @(Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Tags' -DefaultValue @())

    $lastVerified = Get-ObjectPropertyValue -InputObject $Application -PropertyName 'LastVerified'
    if ([string]::IsNullOrWhiteSpace([string]$lastVerified)) {
        $lastVerified = Get-ObjectPropertyValue -InputObject $ExistingApplication -PropertyName 'LastVerified'
    }
    if ([string]::IsNullOrWhiteSpace([string]$lastVerified)) {
        $lastVerified = (Get-Date).ToString('yyyy-MM-dd')
    }
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'LastVerified' -Value $lastVerified

    $verified = Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Verified' -DefaultValue (Get-ObjectPropertyValue -InputObject $ExistingApplication -PropertyName 'Verified' -DefaultValue $false)
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Verified' -Value ([bool]$verified)
    Set-JsonObjectProperty -InputObject $entry -PropertyName 'Homepage' -Value (Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Homepage' -DefaultValue '')

    # A property the caller did not send keeps its stored value; a blank one clears it.
    foreach ($name in $script:ClearableOptionalProperties) {
        $property = $Application.PSObject.Properties[$name]
        if ($null -eq $property) { continue }

        if (-not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            Set-JsonObjectProperty -InputObject $entry -PropertyName $name -Value $property.Value
        }
        elseif ($null -eq $ExistingApplication -or -not [string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue -InputObject $entry -PropertyName $name))) {
            $entry.PSObject.Properties.Remove($name)
        }
    }

    return $entry
}

function Test-Utf8Bom {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path $Path)) {
        return $false
    }

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        if ($stream.Length -lt 3) {
            return $false
        }

        $buffer = [byte[]]::new(3)
        $read = $stream.Read($buffer, 0, 3)
        return $read -eq 3 -and $buffer[0] -eq 0xEF -and $buffer[1] -eq 0xBB -and $buffer[2] -eq 0xBF
    }
    finally {
        $stream.Dispose()
    }
}

function Write-Utf8JsonFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Content,

        [Parameter(Mandatory)]
        [bool]$EmitBom
    )

    $encoding = [System.Text.UTF8Encoding]::new($EmitBom)
    $normalizedContent = $Content -replace "`r?`n", "`r`n"
    [System.IO.File]::WriteAllText($Path, $normalizedContent, $encoding)
}

<#
.SYNOPSIS
    Saves the application database to disk
.DESCRIPTION
    Writes the application database to the JSON file with optional backup
.PARAMETER Applications
    Hashtable of applications to save
.PARAMETER CreateBackup
    If specified, creates a timestamped backup before saving
.EXAMPLE
    Save-ApplicationDatabase -Applications $apps -CreateBackup
#>
function Save-ApplicationDatabase {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Applications,

        [Parameter()]
        [switch]$CreateBackup
    )

    try {
        # Create backup if requested
        $backupPath = $null
        if ($CreateBackup) {
            $backupPath = New-DatabaseBackup
        }

        # Load current database to preserve metadata
        $database = Get-ApplicationDatabase -ForceReload
        if ($null -eq $database) {
            # Create new database structure
            $database = [PSCustomObject]@{
                '$schema' = 'https://json-schema.org/draft-07/schema#'
                DatabaseVersion = '3.7.2'
                LastUpdated = (Get-Date).ToString('yyyy-MM-dd')
                TotalApplications = $Applications.Count
                Applications = [PSCustomObject]@{}
            }
        }

        # Update applications
        $appsObject = [PSCustomObject]@{}
        foreach ($key in $Applications.Keys) {
            $appsObject | Add-Member -NotePropertyName $key -NotePropertyValue $Applications[$key]
        }

        # Update database metadata
        $database.Applications = $appsObject
        $database.TotalApplications = $Applications.Count
        $database.LastUpdated = (Get-Date).ToString('yyyy-MM-dd')

        # Convert to JSON with proper formatting
        $jsonContent = $database | ConvertTo-Json -Depth 10

        # Write to temp file first (atomic write)
        $tempPath = "$Script:DatabasePath.tmp"
        $emitBom = Test-Utf8Bom -Path $Script:DatabasePath
        Write-Utf8JsonFile -Path $tempPath -Content $jsonContent -EmitBom $emitBom

        # Replace original file
        Move-Item -Path $tempPath -Destination $Script:DatabasePath -Force

        # Clear cache
        Clear-DatabaseCache

        return [PSCustomObject]@{
            Success = $true
            BackupPath = $backupPath
            ApplicationCount = $Applications.Count
            Error = $null
        }
    }
    catch {
        # Clean up temp file if exists
        if (Test-Path "$Script:DatabasePath.tmp") {
            Remove-Item "$Script:DatabasePath.tmp" -Force -ErrorAction SilentlyContinue
        }

        return [PSCustomObject]@{
            Success = $false
            Error = $_.Exception.Message
            BackupPath = $backupPath
        }
    }
}

<#
.SYNOPSIS
    Creates a backup of the application database
.DESCRIPTION
    Creates a timestamped backup of the current database and manages backup rotation
.PARAMETER MaxBackups
    Maximum number of backups to keep (default: 10)
.OUTPUTS
    Path to the created backup file
.EXAMPLE
    $backupPath = New-DatabaseBackup
#>
function New-DatabaseBackup {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [int]$MaxBackups = 10
    )

    try {
        # Get backup directory
        $backupDir = Join-Path (Get-WinForgeDirectory -DirectoryType 'Backups') 'Database'
        if (-not (Test-Path $backupDir)) {
            New-Item -Path $backupDir -ItemType Directory -Force | Out-Null
        }

        # Create backup filename with timestamp
        $timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $backupFileName = "applications-$timestamp.json"
        $backupPath = Join-Path $backupDir $backupFileName

        # Copy current database to backup
        if (Test-Path $Script:DatabasePath) {
            Copy-Item -Path $Script:DatabasePath -Destination $backupPath -Force
            Write-Verbose (Get-LogString 'database.backup.created' @{ Path = $backupPath })
        }

        # Rotate old backups
        $backups = @(Get-ChildItem -Path $backupDir -Filter 'applications-*.json' |
            Sort-Object LastWriteTime -Descending)

        if ($backups.Count -gt $MaxBackups) {
            $toDelete = $backups | Select-Object -Skip $MaxBackups
            foreach ($old in $toDelete) {
                Remove-Item $old.FullName -Force
                Write-Verbose (Get-LogString 'database.backup.removed_old' @{ FileName = $old.Name })
            }
        }

        return $backupPath
    }
    catch {
        Write-Warning (Get-LogString 'database.backup.create_failed' @{ Error = $_.Exception.Message })
        return $null
    }
}

<#
.SYNOPSIS
    Gets all available database backups
.DESCRIPTION
    Returns a list of all available database backups with metadata
.OUTPUTS
    Array of backup objects with Path, Date, and Size properties
.EXAMPLE
    $backups = Get-DatabaseBackups
#>
function Get-DatabaseBackups {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param()

    $backupDir = Join-Path (Get-WinForgeDirectory -DirectoryType 'Backups') 'Database'

    if (-not (Test-Path $backupDir)) {
        return @()
    }

    $backups = Get-ChildItem -Path $backupDir -Filter 'applications-*.json' |
        Sort-Object LastWriteTime -Descending |
        ForEach-Object {
            [PSCustomObject]@{
                Path = $_.FullName
                FileName = $_.Name
                Date = $_.LastWriteTime
                Size = $_.Length
                SizeFormatted = if ($_.Length -ge 1MB) {
                    "{0:N2} MB" -f ($_.Length / 1MB)
                } elseif ($_.Length -ge 1KB) {
                    "{0:N2} KB" -f ($_.Length / 1KB)
                } else {
                    "{0} bytes" -f $_.Length
                }
            }
        }

    return @($backups)
}

<#
.SYNOPSIS
    Restores the database from a backup
.DESCRIPTION
    Restores the application database from a specified backup file
.PARAMETER BackupPath
    Path to the backup file to restore
.PARAMETER CreateBackupFirst
    If specified, creates a backup of current state before restoring
.OUTPUTS
    Result object with Success and message
.EXAMPLE
    Restore-DatabaseFromBackup -BackupPath 'C:\...\applications-20260203-120000.json'
#>
function Restore-DatabaseFromBackup {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$BackupPath,

        [Parameter()]
        [switch]$CreateBackupFirst
    )

    try {
        # Validate backup file exists
        if (-not (Test-Path $BackupPath)) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.backup.file_not_found' @{ Path = $BackupPath })
            }
        }

        # Validate backup file is valid JSON
        $backupContent = Get-Content -Path $BackupPath -Raw -Encoding UTF8
        try {
            $null = $backupContent | ConvertFrom-Json
        }
        catch {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.backup.invalid_format' @{ Error = $_.Exception.Message })
            }
        }

        # Create backup of current state if requested
        $currentBackup = $null
        if ($CreateBackupFirst -and (Test-Path $Script:DatabasePath)) {
            $currentBackup = New-DatabaseBackup
        }

        # Copy backup to database location
        Copy-Item -Path $BackupPath -Destination $Script:DatabasePath -Force

        # Clear cache to reload
        Clear-DatabaseCache

        return [PSCustomObject]@{
            Success = $true
            RestoredFrom = $BackupPath
            PreviousStateBackup = $currentBackup
            Message = (Get-LogString 'database.backup.restore_success')
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Error = $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Cleans up old database backups
.DESCRIPTION
    Removes old backups beyond the specified limit
.PARAMETER MaxBackups
    Maximum number of backups to keep (default: 10)
.OUTPUTS
    Number of backups deleted
.EXAMPLE
    Invoke-BackupRotation -MaxBackups 5
#>
function Invoke-BackupRotation {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter()]
        [int]$MaxBackups = 10
    )

    $backupDir = Join-Path (Get-WinForgeDirectory -DirectoryType 'Backups') 'Database'

    if (-not (Test-Path $backupDir)) {
        return 0
    }

    $backups = @(Get-ChildItem -Path $backupDir -Filter 'applications-*.json' |
        Sort-Object LastWriteTime -Descending)

    $deletedCount = 0

    if ($backups.Count -gt $MaxBackups) {
        $toDelete = $backups | Select-Object -Skip $MaxBackups
        foreach ($old in $toDelete) {
            Remove-Item $old.FullName -Force
            $deletedCount++
            Write-Verbose (Get-LogString 'database.backup.removed_old' @{ FileName = $old.Name })
        }
    }

    return $deletedCount
}

<#
.SYNOPSIS
    Validates an application configuration
.DESCRIPTION
    Validates an application object against required fields and format rules
.PARAMETER Application
    The application object to validate
.PARAMETER IsNew
    If true, validates that AppId doesn't already exist
.OUTPUTS
    Validation result object with IsValid and Errors properties
.EXAMPLE
    $result = Test-ApplicationConfiguration -Application $app -IsNew
#>
function Test-ApplicationConfiguration {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [switch]$IsNew
    )

    $errors = @()

    # Stored and imported entries omit the fields they do not use, and reading a missing
    # property throws under StrictMode: every field is read through the helper.
    $appId = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'AppId')
    $name = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Name')
    $category = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Category')
    $homepage = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Homepage')
    $priority = Get-ObjectPropertyValue -InputObject $Application -PropertyName 'DefaultPriority'
    $sources = Get-ObjectPropertyValue -InputObject $Application -PropertyName 'Sources'
    $directUrl = [string](Get-ObjectPropertyValue -InputObject $sources -PropertyName 'DirectUrl')

    # Validate AppId
    if ([string]::IsNullOrWhiteSpace($appId)) {
        $errors += [PSCustomObject]@{ Field = 'AppId'; Message = (Get-LogString 'database.validation.appid_required') }
    }
    elseif ($appId -notmatch '^[A-Za-z0-9][A-Za-z0-9\.\-_]*$') {
        $errors += [PSCustomObject]@{ Field = 'AppId'; Message = (Get-LogString 'database.validation.appid_format') }
    }
    elseif ($IsNew) {
        # Check uniqueness for new applications
        $existing = Get-ApplicationById -AppId $appId
        if ($null -ne $existing) {
            $errors += [PSCustomObject]@{ Field = 'AppId'; Message = (Get-LogString 'database.validation.appid_exists' @{ AppId = $appId }) }
        }
    }

    # Validate Name
    if ([string]::IsNullOrWhiteSpace($name)) {
        $errors += [PSCustomObject]@{ Field = 'Name'; Message = (Get-LogString 'database.validation.name_required') }
    }

    # Validate Category
    if ([string]::IsNullOrWhiteSpace($category)) {
        $errors += [PSCustomObject]@{ Field = 'Category'; Message = (Get-LogString 'database.validation.category_required') }
    }

    # Validate Sources
    $hasSources = $false
    foreach ($sourceName in @('Winget', 'Chocolatey', 'Store', 'DirectUrl')) {
        if (-not [string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue -InputObject $sources -PropertyName $sourceName))) {
            $hasSources = $true
        }
    }

    $installMethod = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'InstallMethod')
    if (-not $hasSources -and $installMethod -ne $script:WindowsFeatureInstallMethod) {
        $errors += [PSCustomObject]@{ Field = 'Sources'; Message = (Get-LogString 'database.validation.source_required') }
    }

    # Validate DirectUrl format if provided
    if (-not [string]::IsNullOrWhiteSpace($directUrl) -and $directUrl -notmatch '^https?://') {
        $errors += [PSCustomObject]@{ Field = 'Sources.DirectUrl'; Message = (Get-LogString 'database.validation.directurl_format') }
    }

    # Validate Homepage format if provided
    if (-not [string]::IsNullOrWhiteSpace($homepage) -and $homepage -notmatch '^https?://') {
        $errors += [PSCustomObject]@{ Field = 'Homepage'; Message = (Get-LogString 'database.validation.homepage_format') }
    }

    # The page reads these as text and as a whole number: any other type is refused.
    foreach ($listName in @('Tags', 'EnvironmentRestrictions')) {
        $items = Get-ObjectPropertyValue -InputObject $Application -PropertyName $listName
        if ($null -ne $items -and @(@($items) | Where-Object { $_ -isnot [string] }).Count -gt 0) {
            $errors += [PSCustomObject]@{ Field = $listName; Message = (Get-LogString 'database.validation.list_text' @{ Name = $listName }) }
        }
    }

    # Validate Priority
    if ($null -ne $priority -and -not (Test-WholeNumber -Value $priority)) {
        $errors += [PSCustomObject]@{ Field = 'DefaultPriority'; Message = (Get-LogString 'database.validation.priority_invalid' @{ Value = $priority; Type = $priority.GetType().Name }) }
    }
    elseif ($priority -and ($priority -lt $script:MinimumPriority -or $priority -gt $script:MaximumPriority)) {
        $errors += [PSCustomObject]@{ Field = 'DefaultPriority'; Message = (Get-LogString 'database.validation.priority_range' @{ Minimum = $script:MinimumPriority; Maximum = $script:MaximumPriority }) }
    }

    return [PSCustomObject]@{
        IsValid = ($errors.Count -eq 0)
        Errors = $errors
    }
}

<#
.SYNOPSIS
    Adds or updates an application in the database
.DESCRIPTION
    Adds a new application or updates an existing one in the database
.PARAMETER Application
    The application object to save
.PARAMETER Force
    If specified, skips validation
.EXAMPLE
    Set-Application -Application $app
#>
function Set-Application {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [switch]$Force
    )

    $existing = $null

    # Validate unless Force
    if (-not $Force) {
        $requestedId = [string](Get-ObjectPropertyValue -InputObject $Application -PropertyName 'AppId')
        if (-not [string]::IsNullOrWhiteSpace($requestedId)) {
            $existing = Get-ApplicationById -AppId $requestedId
        }
        $validation = Test-ApplicationConfiguration -Application $Application -IsNew:($null -eq $existing)

        if (-not $validation.IsValid) {
            return [PSCustomObject]@{
                Success = $false
                Errors = $validation.Errors
            }
        }
    }

    try {
        # Load current database
        $database = Get-ApplicationDatabase -ForceReload
        if ($null -eq $database) {
            return [PSCustomObject]@{
                Success = $false
                Errors = @([PSCustomObject]@{ Field = 'Database'; Message = (Get-LogString 'database.load.failed_short') })
            }
        }

        # Convert applications to hashtable for manipulation
        $apps = [ordered]@{}
        foreach ($prop in $database.Applications.PSObject.Properties) {
            $apps[$prop.Name] = $prop.Value
        }

        $appToSave = New-ApplicationDatabaseEntry -Application $Application -ExistingApplication $existing

        if ($null -ne $existing) {
            $existingToCompare = New-ApplicationDatabaseEntry -Application $existing -ExistingApplication $existing
            $existingJson = ConvertTo-ComparableApplicationJson -InputObject $existingToCompare
            $newJson = ConvertTo-ComparableApplicationJson -InputObject $appToSave

            if ($existingJson -eq $newJson) {
                return [PSCustomObject]@{
                    Success = $true
                    IsNew = $false
                    BackupPath = $null
                    Errors = @()
                }
            }
        }

        if ($apps.Contains($Application.AppId)) {
            Remove-StaleChecksum -Entry $appToSave -StoredEntry $apps[$Application.AppId]
        }

        # Add or update
        $apps[$Application.AppId] = $appToSave

        # Save database
        $result = Save-ApplicationDatabase -Applications $apps -CreateBackup
        $saveError = if ($result.PSObject.Properties['Error']) { $result.Error } else { $null }

        return [PSCustomObject]@{
            Success = $result.Success
            IsNew = ($null -eq $existing)
            BackupPath = $result.BackupPath
            Errors = if ($saveError) { @([PSCustomObject]@{ Field = 'Save'; Message = $saveError }) } else { @() }
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Errors = @([PSCustomObject]@{ Field = 'Exception'; Message = $_.Exception.Message })
        }
    }
}

<#
.SYNOPSIS
    Drops the expected checksum of a file the entry no longer downloads.
.DESCRIPTION
    A checksum belongs to the file behind its URL: when DirectUrl changes and the
    checksum does not, keeping it would make the engine refuse the new file.
#>
function Remove-StaleChecksum {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Entry,

        [Parameter(Mandatory)]
        [PSCustomObject]$StoredEntry
    )

    $sources = Get-ObjectPropertyValue -InputObject $Entry -PropertyName 'Sources' -DefaultValue $null
    $stored = Get-ObjectPropertyValue -InputObject $StoredEntry -PropertyName 'Sources' -DefaultValue $null
    if ($null -eq $sources -or $null -eq $stored) {
        return
    }

    $url = [string](Get-ObjectPropertyValue -InputObject $sources -PropertyName 'DirectUrl' -DefaultValue '')
    $storedUrl = [string](Get-ObjectPropertyValue -InputObject $stored -PropertyName 'DirectUrl' -DefaultValue '')
    if ($url -ceq $storedUrl) {
        return
    }

    # The editor writes the hash under both names; only ExpectedSHA256 is enforced.
    $hashNames = @('ExpectedSHA256', 'SHA256')
    $storedHashes = @($hashNames |
        ForEach-Object { [string](Get-ObjectPropertyValue -InputObject $stored -PropertyName $_ -DefaultValue '') } |
        Where-Object { $_ })
    foreach ($name in $hashNames) {
        $property = $sources.PSObject.Properties[$name]
        if ($property -and $storedHashes -contains [string]$property.Value) {
            $sources.PSObject.Properties.Remove($name)
        }
    }
}

<#
.SYNOPSIS
    Removes an application from the database
.DESCRIPTION
    Deletes an application from the database by its ID
.PARAMETER AppId
    The application ID to remove
.EXAMPLE
    Remove-Application -AppId 'MyApp'
#>
function Remove-Application {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId
    )

    try {
        # Verify application exists
        $existing = Get-ApplicationById -AppId $AppId
        if ($null -eq $existing) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.application.not_found' @{ AppId = $AppId })
            }
        }

        # Load current database
        $database = Get-ApplicationDatabase -ForceReload
        if ($null -eq $database) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.load.failed_short')
            }
        }

        # Convert to hashtable and remove
        $apps = [ordered]@{}
        foreach ($prop in $database.Applications.PSObject.Properties) {
            if ($prop.Name -ne $AppId) {
                $apps[$prop.Name] = $prop.Value
            }
        }

        # Save database
        $result = Save-ApplicationDatabase -Applications $apps -CreateBackup
        $saveError = if ($result.PSObject.Properties['Error']) { $result.Error } else { $null }

        return [PSCustomObject]@{
            Success = $result.Success
            RemovedAppId = $AppId
            BackupPath = $result.BackupPath
            Error = $saveError
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Error = $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Puts a stored entry back exactly as it was
.DESCRIPTION
    Set-Application rebuilds an entry from the fields it manages. Undo and redo need
    the whole entry, so it is written back as given.
.PARAMETER AppId
    The application ID of the entry
.PARAMETER Entry
    The entry as the catalogue held it
.PARAMETER Replace
    Overwrites the entry now held under the ID, to undo or redo an edit
.EXAMPLE
    Restore-Application -AppId 'MyApp' -Entry $storedEntry
#>
function Restore-Application {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId,

        [Parameter(Mandatory)]
        [PSCustomObject]$Entry,

        [Parameter()]
        [switch]$Replace
    )

    try {
        $database = Get-ApplicationDatabase -ForceReload
        if ($null -eq $database) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.load.failed_short')
            }
        }

        $apps = [ordered]@{}
        foreach ($prop in $database.Applications.PSObject.Properties) {
            $apps[$prop.Name] = $prop.Value
        }

        # An application added since under the same ID is not overwritten
        if (-not $Replace -and $apps.Contains($AppId)) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.validation.appid_exists' @{ AppId = $AppId })
            }
        }

        $apps[$AppId] = $Entry
        $result = Save-ApplicationDatabase -Applications $apps -CreateBackup

        return [PSCustomObject]@{
            Success = $result.Success
            Error = Get-ObjectPropertyValue -InputObject $result -PropertyName 'Error'
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Error = $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Imports applications from a JSON file
.DESCRIPTION
    Imports applications from an external JSON file into the database
.PARAMETER Path
    Path to the JSON file to import
.PARAMETER Mode
    Import mode: Merge (skip duplicates), Replace (overwrite duplicates), or ReplaceAll
.EXAMPLE
    Import-ApplicationsFromFile -Path 'C:\apps.json' -Mode Merge
#>
function Import-ApplicationsFromFile {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter()]
        [ValidateSet('Merge', 'Replace', 'ReplaceAll')]
        [string]$Mode = 'Merge'
    )

    try {
        if (-not (Test-Path $Path)) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.import.file_not_found' @{ Path = $Path })
            }
        }

        # Read import file
        $importContent = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $importApps = Get-ObjectPropertyValue -InputObject $importContent -PropertyName 'Applications'

        if ($null -eq $importApps) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.import.no_applications')
            }
        }

        # Without the current catalogue, saving would keep the imported applications only.
        # The reason is returned, so the loader's own error record is not wanted.
        $database = Get-ApplicationDatabase -ForceReload -ErrorAction SilentlyContinue
        if ($null -eq $database) {
            return [PSCustomObject]@{
                Success = $false
                Error = (Get-LogString 'database.load.failed_short')
            }
        }

        # Read in every mode: a file that holds no catalogue fails here, before any write
        $storedApps = @($database.Applications.PSObject.Properties)
        $apps = [ordered]@{}
        if ($Mode -ne 'ReplaceAll') {
            foreach ($prop in $storedApps) {
                $apps[$prop.Name] = $prop.Value
            }
        }

        # Process imports
        $added = 0
        $updated = 0
        $skipped = 0
        $errors = @()

        foreach ($prop in $importApps.PSObject.Properties) {
            $appId = $prop.Name
            $app = $prop.Value

            # Each entry is judged alone: a malformed one must not stop the others
            $reasons = @()
            try {
                if ($app -isnot [PSCustomObject]) {
                    $reasons = @(Get-LogString 'database.import.not_an_object')
                }
                else {
                    $app | Add-Member -NotePropertyName 'AppId' -NotePropertyValue $appId -Force
                    $validation = Test-ApplicationConfiguration -Application $app
                    if (-not $validation.IsValid) {
                        $reasons = @($validation.Errors.Message)
                    }
                }
            }
            catch {
                $reasons = @($_.Exception.Message)
            }

            if ($reasons.Count -gt 0) {
                $errors += Get-LogString 'database.import.invalid_entry' @{ AppId = $appId; Reasons = ($reasons -join ', ') }
                $skipped++
                continue
            }

            Complete-ApplicationEntry -Entry $app

            $exists = $apps.Contains($appId)

            if ($exists) {
                if ($Mode -eq 'Merge') {
                    $skipped++
                }
                else {
                    $apps[$appId] = $app
                    $updated++
                }
            }
            else {
                $apps[$appId] = $app
                $added++
            }
        }

        # Replacing everything with nothing would empty the catalogue
        if ($Mode -eq 'ReplaceAll' -and $apps.Count -eq 0) {
            return [PSCustomObject]@{
                Success = $false
                Added = 0
                Updated = 0
                Skipped = $skipped
                Errors = $errors
                Error = (Get-LogString 'database.import.nothing_accepted')
            }
        }

        # Save database
        $result = Save-ApplicationDatabase -Applications $apps -CreateBackup

        return [PSCustomObject]@{
            Success = $result.Success
            Added = $added
            Updated = $updated
            Skipped = $skipped
            Errors = $errors
            BackupPath = $result.BackupPath
            Error = Get-ObjectPropertyValue -InputObject $result -PropertyName 'Error'
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Error = $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Exports applications to a JSON file
.DESCRIPTION
    Exports selected applications to a JSON file
.PARAMETER AppIds
    Array of application IDs to export
.PARAMETER Path
    Destination file path
.EXAMPLE
    Export-ApplicationsToFile -AppIds @('Chrome', 'Firefox') -Path 'C:\export.json'
#>
function Export-ApplicationsToFile {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string[]]$AppIds,

        [Parameter(Mandatory)]
        [string]$Path
    )

    try {
        $database = Get-ApplicationDatabase
        if ($null -eq $database) {
            Write-Error (Get-LogString 'database.load.failed_short')
            return $false
        }

        # Build export object
        $exportApps = [PSCustomObject]@{}

        foreach ($appId in $AppIds) {
            $prop = $database.Applications.PSObject.Properties | Where-Object { $_.Name -eq $appId }
            if ($prop) {
                $exportApps | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
            }
        }

        $export = [PSCustomObject]@{
            ExportDate = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            ExportedFrom = 'WinForge'
            ApplicationCount = ($exportApps.PSObject.Properties | Measure-Object).Count
            Applications = $exportApps
        }

        $export | ConvertTo-Json -Depth 10 | Out-File -FilePath $Path -Encoding UTF8

        return $true
    }
    catch {
        Write-Error (Get-LogString 'database.export.failed' @{ Error = $_.Exception.Message })
        return $false
    }
}

# Export module members
Export-ModuleMember -Function @(
    'Get-ApplicationDatabase',
    'Get-ApplicationById',
    'Get-RemovedApplication',
    'Test-SharedRuntimeApplication',
    'Get-AllApplications',
    'Search-Applications',
    'ConvertTo-ProfileApplication',
    'Get-ApplicationCategories',
    'Get-ApplicationTags',
    'Test-ApplicationSources',
    'Reset-DatabaseCache',
    'Get-DatabaseStatistics',
    # Dependency management
    'Get-ApplicationDependencies',
    'Resolve-ApplicationDependencies',
    'Test-DependenciesSatisfied',
    # Database modification
    'Save-ApplicationDatabase',
    'New-DatabaseBackup',
    'Test-ApplicationConfiguration',
    'Set-Application',
    'Remove-Application',
    'Restore-Application',
    'Import-ApplicationsFromFile',
    'Export-ApplicationsToFile',
    # Backup management
    'Get-DatabaseBackups',
    'Restore-DatabaseFromBackup',
    'Invoke-BackupRotation',
    # File watcher
    'Enable-DatabaseFileWatcher',
    'Disable-DatabaseFileWatcher',
    'Clear-DatabaseCache'
)
