<#
.SYNOPSIS
    WinForge - Update Manager v3.7.2

.DESCRIPTION
    Provides version comparison and the caches of the winget updates:
    - Current WinForge version
    - Semantic version comparison
    - Batch cache of the available winget updates

.NOTES
    Author: Julien Bombled
    v3.7.2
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
$script:VersionPath = Join-Path $script:RepositoryRoot 'Config\version.json'

# Import Core module for logging
if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Invoke-NativeCommandUtf8 -ErrorAction SilentlyContinue)) {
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

# === BATCH UPDATE CACHE ===
# Caches winget upgrade results to avoid multiple CLI calls
$script:BatchUpdateCache = @{}
$script:BatchUpdateCacheTime = $null
$script:BatchUpdateCacheMaxAgeMinutes = 10

# === VERSION FUNCTIONS ===

function Get-CurrentVersion {
    <#
    .SYNOPSIS
        Gets the current installed version.
    .DESCRIPTION
        Reads the framework version from the Config/version.json file and returns it as a string.
        Returns '0.0.0' if the version file is missing or cannot be parsed.

    .OUTPUTS
        String containing the version number.

    .EXAMPLE
        $version = Get-CurrentVersion
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-Path $script:VersionPath) {
        try {
            $versionJson = Get-Content $script:VersionPath -Raw | ConvertFrom-Json
            return $versionJson.Version
        } catch {
            Write-Verbose "Failed to read version file: $($_.Exception.Message)"
        }
    }

    return '0.0.0'
}

function Compare-SemanticVersions {
    <#
    .SYNOPSIS
        Compares two semantic version strings.

    .DESCRIPTION
        Compares semantic versions and WinForge calendar versions.
        Returns: -1 if Version1 < Version2, 0 if equal, 1 if Version1 > Version2

    .PARAMETER Version1
        First version to compare.

    .PARAMETER Version2
        Second version to compare.

    .OUTPUTS
        Integer: -1, 0, or 1

    .EXAMPLE
        Compare-SemanticVersions -Version1 '3.1.4' -Version2 '3.2.0'  # Returns -1
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Version1,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Version2
    )

    # Handle null/empty versions gracefully
    # Empty/null is considered "older" than any version
    if ([string]::IsNullOrWhiteSpace($Version1) -and [string]::IsNullOrWhiteSpace($Version2)) {
        return 0
    }
    if ([string]::IsNullOrWhiteSpace($Version1)) {
        return -1
    }
    if ([string]::IsNullOrWhiteSpace($Version2)) {
        return 1
    }

    # Remove 'v' or 'V' prefix if present (case insensitive)
    $v1 = $Version1 -replace '^[vV]', ''
    $v2 = $Version2 -replace '^[vV]', ''

    # Remove build metadata (+xyz) as it doesn't affect precedence per SemVer spec
    $v1 = $v1 -replace '\+.*$', ''
    $v2 = $v2 -replace '\+.*$', ''

    # Extract prerelease suffix
    $v1Parts = $v1 -split '-', 2
    $v2Parts = $v2 -split '-', 2

    $v1Core = $v1Parts[0]
    $v2Core = $v2Parts[0]
    $v1Pre = if ($v1Parts.Count -gt 1) { $v1Parts[1] } else { $null }
    $v2Pre = if ($v2Parts.Count -gt 1) { $v2Parts[1] } else { $null }

    # Normalize Heimdall-style calendar tags so YYYY.MMDDxx and YYYYMMDDxx compare identically.
    foreach ($versionCoreRef in @([ref]$v1Core, [ref]$v2Core)) {
        if ($versionCoreRef.Value -match '^(?<year>\d{4})\.(?<mmddseq>\d{6})$') {
            $versionCoreRef.Value = "$($Matches.year)$($Matches.mmddseq)"
        }
    }

    # Parse version numbers safely (handle invalid input gracefully)
    $v1NumsList = [System.Collections.ArrayList]::new()
    $v2NumsList = [System.Collections.ArrayList]::new()

    foreach ($part in ($v1Core -split '\.')) {
        $num = 0
        if ([int]::TryParse($part, [ref]$num)) {
            [void]$v1NumsList.Add($num)
        } else {
            # Invalid part - treat as 0
            [void]$v1NumsList.Add(0)
        }
    }

    foreach ($part in ($v2Core -split '\.')) {
        $num = 0
        if ([int]::TryParse($part, [ref]$num)) {
            [void]$v2NumsList.Add($num)
        } else {
            [void]$v2NumsList.Add(0)
        }
    }

    # Convert to arrays
    $v1Nums = @($v1NumsList)
    $v2Nums = @($v2NumsList)

    # Pad to at least 3 elements, but support 4-part Windows versions
    $maxParts = [Math]::Max([Math]::Max($v1Nums.Count, $v2Nums.Count), 3)
    while ($v1Nums.Count -lt $maxParts) { $v1Nums += 0 }
    while ($v2Nums.Count -lt $maxParts) { $v2Nums += 0 }

    # Compare all version parts
    for ($i = 0; $i -lt $maxParts; $i++) {
        if ($v1Nums[$i] -gt $v2Nums[$i]) { return 1 }
        if ($v1Nums[$i] -lt $v2Nums[$i]) { return -1 }
    }

    # If core versions are equal, compare prerelease
    # No prerelease > with prerelease (e.g., 1.0.0 > 1.0.0-beta)
    if (-not $v1Pre -and $v2Pre) { return 1 }
    if ($v1Pre -and -not $v2Pre) { return -1 }
    if ($v1Pre -and $v2Pre) {
        return [string]::Compare($v1Pre, $v2Pre, $true)
    }

    return 0
}

function Test-IsNewerVersion {
    <#
    .SYNOPSIS
        Compares two version strings and returns true if $Available is newer than $Current.
    .DESCRIPTION
        Uses Compare-SemanticVersions for normalized version comparison.
        Handles common edge cases like "v1.0" vs "1.0", missing patch versions,
        prerelease suffixes, and equivalent trailing-zero forms like "2.7.3" vs "2.7.3.0".
    .PARAMETER Current
        The currently installed version string.
    .PARAMETER Available
        The available/new version string to compare against.
    .OUTPUTS
        Boolean - true if Available > Current, false otherwise.
    .EXAMPLE
        Test-IsNewerVersion -Current "1.0" -Available "1.0.1"  # Returns $true
        Test-IsNewerVersion -Current "v2.0.0" -Available "1.9.9"  # Returns $false
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Current,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Available
    )

    # Handle null/empty cases
    if ([string]::IsNullOrWhiteSpace($Current)) { return $true }
    if ([string]::IsNullOrWhiteSpace($Available)) { return $false }

    return (Compare-SemanticVersions -Version1 $Available -Version2 $Current) -gt 0
}

function Get-WingetUpdatesBatch {
    <#
    .SYNOPSIS
        Fetches all available winget updates in a single CLI call and caches the results.
    .DESCRIPTION
        Runs 'winget upgrade --include-unknown' once and parses the output to build
        a cache of all available updates. This is much more efficient than checking
        each application individually (~3s total vs ~2s per app).
    .PARAMETER Force
        Force cache refresh even if not expired.
    .OUTPUTS
        Hashtable mapping PackageId -> PSCustomObject with Name, CurrentVersion, AvailableVersion.
    .EXAMPLE
        $updates = Get-WingetUpdatesBatch
        if ($updates.ContainsKey('Microsoft.VisualStudioCode')) {
            Write-Host "VS Code update available: $($updates['Microsoft.VisualStudioCode'].AvailableVersion)"
        }
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [switch]$Force
    )

    # Check cache validity
    $cacheExpired = $script:BatchUpdateCacheTime -and `
        ((Get-Date) - $script:BatchUpdateCacheTime).TotalMinutes -gt $script:BatchUpdateCacheMaxAgeMinutes

    if (-not $Force -and $script:BatchUpdateCache.Count -gt 0 -and -not $cacheExpired) {
        if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
            Write-Verbose (Get-LogString -Key 'optimization.batch_cache_hit' -Parameters @{ Count = $script:BatchUpdateCache.Count })
        }
        return $script:BatchUpdateCache
    }

    # Clear and rebuild cache
    $script:BatchUpdateCache = @{}
    $script:BatchUpdateCacheTime = Get-Date

    if (-not (Get-Command -Name 'winget' -ErrorAction SilentlyContinue)) {
        Write-Verbose "Winget not available, returning empty cache"
        return $script:BatchUpdateCache
    }

    if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
        Write-Status -Message (Get-LogString -Key 'optimization.batch_cache_building') -Level 'Info'
    }

    try {
        # Run winget upgrade once to get all available updates
        $result = Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList @('upgrade', '--include-unknown', '--accept-source-agreements')
        $output = $result.Output

        # Parse the output - format is typically:
        # Name                            Id                           Version      Available      Source
        # ----------------------------------------------------------------------------------------------------------
        # Application Name                Publisher.AppName            1.0.0        1.1.0          winget

        $lines = $output -split "`n"
        $headerFound = $false
        $columnPositions = @{}

        foreach ($line in $lines) {
            # Skip empty lines
            if ([string]::IsNullOrWhiteSpace($line)) { continue }

            # Detect header line (contains "Name", "Id", "Version", "Available")
            if (-not $headerFound -and $line -match 'Name\s+Id\s+Version\s+Available') {
                $headerFound = $true
                # Parse column positions from header
                $columnPositions['Name'] = $line.IndexOf('Name')
                $columnPositions['Id'] = $line.IndexOf('Id')
                $columnPositions['Version'] = $line.IndexOf('Version')
                $columnPositions['Available'] = $line.IndexOf('Available')
                $columnPositions['Source'] = $line.IndexOf('Source')
                continue
            }

            # Skip separator line
            if ($line -match '^-+$' -or $line -match '^[-\s]+$') { continue }

            # Skip footer lines
            if ($line -match 'upgrades? available' -or $line -match 'winget upgrade') { continue }

            # Parse data lines (only if header was found and line is long enough)
            if ($headerFound -and $line.Length -gt 20) {
                try {
                    # Use column positions to extract data
                    $idStart = $columnPositions['Id']
                    $versionStart = $columnPositions['Version']
                    $availableStart = $columnPositions['Available']
                    $sourceStart = if ($columnPositions['Source'] -gt 0) { $columnPositions['Source'] } else { $line.Length }

                    if ($idStart -ge 0 -and $versionStart -gt $idStart -and $availableStart -gt $versionStart) {
                        $name = $line.Substring(0, $idStart).Trim()
                        $id = $line.Substring($idStart, $versionStart - $idStart).Trim()
                        $currentVersion = $line.Substring($versionStart, $availableStart - $versionStart).Trim()
                        $availableVersion = $line.Substring($availableStart, [Math]::Min($sourceStart - $availableStart, $line.Length - $availableStart)).Trim()

                        # Validate we have an ID and versions
                        if ($id -match '\.' -and $availableVersion -match '[\d\.]') {
                            $script:BatchUpdateCache[$id] = [PSCustomObject]@{
                                Name             = $name
                                PackageId        = $id
                                CurrentVersion   = $currentVersion
                                AvailableVersion = $availableVersion
                            }
                        }
                    }
                } catch {
                    # Line parsing failed - skip this line
                    Write-Verbose "Failed to parse line: $line"
                }
            }
        }

        if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
            Write-Status -Message (Get-LogString -Key 'optimization.batch_cache_built' -Parameters @{ Count = $script:BatchUpdateCache.Count }) -Level 'Success'
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'update.batch_cache_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Warning'
    }

    return $script:BatchUpdateCache
}

function Get-ApplicationUpdateStatus {
    <#
    .SYNOPSIS
        Checks if an application has an update available using the batch cache.
    .DESCRIPTION
        Uses the batch update cache to efficiently check update status without
        making additional CLI calls. Falls back to direct winget query if needed.
    .PARAMETER WingetId
        The Winget package ID to check.
    .PARAMETER CurrentVersion
        Optional current version for comparison (uses cache version if not provided).
    .OUTPUTS
        PSCustomObject with HasUpdate, CurrentVersion, AvailableVersion, or $null if not found.
    .EXAMPLE
        $status = Get-ApplicationUpdateStatus -WingetId 'Microsoft.VisualStudioCode'
        if ($status.HasUpdate) {
            Write-Host "Update available: $($status.AvailableVersion)"
        }
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$WingetId,

        [Parameter()]
        [string]$CurrentVersion,

        [Parameter()]
        [switch]$Force
    )

    # Ensure batch cache is populated
    $cache = Get-WingetUpdatesBatch -Force:$Force

    # Check if app is in the update cache
    if ($cache.ContainsKey($WingetId)) {
        $cacheEntry = $cache[$WingetId]

        # Use provided current version or cache version
        $installedVersion = if ($CurrentVersion) { $CurrentVersion } else { $cacheEntry.CurrentVersion }

        return [PSCustomObject]@{
            HasUpdate        = Test-IsNewerVersion -Current $installedVersion -Available $cacheEntry.AvailableVersion
            PackageId        = $WingetId
            Name             = $cacheEntry.Name
            CurrentVersion   = $installedVersion
            AvailableVersion = $cacheEntry.AvailableVersion
            Source           = 'BatchCache'
        }
    }

    # App not in update cache - no update available (or not installed via winget)
    return [PSCustomObject]@{
        HasUpdate        = $false
        PackageId        = $WingetId
        Name             = $null
        CurrentVersion   = $CurrentVersion
        AvailableVersion = $null
        Source           = 'BatchCache'
    }
}

function Clear-BatchUpdateCache {
    <#
    .SYNOPSIS
        Clears the batch update cache to force a refresh.
    .DESCRIPTION
        Resets the in-memory batch update cache and its associated timestamp, forcing subsequent
        calls to re-query package managers for the latest available updates.
    #>
    [CmdletBinding()]
    param()

    $script:BatchUpdateCache = @{}
    $script:BatchUpdateCacheTime = $null

    if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
        Write-Verbose (Get-LogString -Key 'optimization.batch_cache_cleared')
    }
}

function Clear-WingetUpdatesCache {
    <#
    .SYNOPSIS
        Clears cached Winget update scan results.
    .DESCRIPTION
        Public semantic wrapper used by GUI refresh and post-operation invalidation paths.
        Kept separate from Clear-BatchUpdateCache so callers do not need to know the
        internal cache implementation name.
    #>
    [CmdletBinding()]
    param()

    Clear-BatchUpdateCache
}

# === MODULE EXPORTS ===
Export-ModuleMember -Function @(
    # Version functions
    'Get-CurrentVersion',
    'Compare-SemanticVersions',
    'Test-IsNewerVersion',
    # Batch update cache (optimization)
    'Get-WingetUpdatesBatch',
    'Get-ApplicationUpdateStatus',
    'Clear-BatchUpdateCache',
    'Clear-WingetUpdatesCache'
)
