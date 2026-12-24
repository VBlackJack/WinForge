<#
.SYNOPSIS
    WinForge - Application Detection v3.7.2

.DESCRIPTION
    Application detection and installation verification functions:
    - Test-ApplicationInstalled: Main detection function with multiple methods
    - Test-ApplicationInstalledFast: Cache-based fast detection
    - Get-InstalledApplicationsCache: Build detection cache
    - Get-ApplicationsInstallationStatus: Batch detection

.NOTES
    Author: Julien Bombled
    v3.7.2

    Changelog v3.1.4:
    - Extracted from InstallationEngine.psm1 for modularity
    - Shared detection logic for sequential and parallel installations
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
# Dependencies are imported unconditionally and without -Force: a command seen from
# elsewhere may disappear later, and -Force would take the module away from others.
$script:DependencyPaths = @(
    Join-Path $script:RepositoryRoot 'Core\Core.psm1'
    Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
    Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'
    Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1'
    Join-Path $script:RepositoryRoot 'Core\PackagedProgramTrust.psm1'
    Join-Path $script:ModuleRoot 'EnvironmentDetection.psm1'
    Join-Path $script:ModuleRoot 'WingetCache.psm1'
    Join-Path $script:ModuleRoot 'DetectionAllowlist.psm1'
    Join-Path $script:ModuleRoot 'DetectionArgumentGuard.psm1'
    Join-Path $script:ModuleRoot 'DetectionRegistryGuard.psm1'
)
# Sources that a session of SYSTEM leaves out for some applications; the scheduled copy holds it too
$script:OneAccountListPath = Join-Path $script:RepositoryRoot 'Config\schedule-unsupported-apps.json'
# The profile of SYSTEM and its registry hive: what is there serves that account only
$script:SystemProfilePathPattern = '\\(System32|SysWOW64)\\config\\systemprofile\\'
$script:CurrentUserKeyPattern = '^(HKCU:|HKEY_CURRENT_USER\\)'

foreach ($dependencyPath in $script:DependencyPaths) {
    if (Test-Path -Path $dependencyPath) {
        Import-Module -Name $dependencyPath
    }
}

# A missing helper would read as "not installed": refuse to load instead.
$script:RequiredFunctions = @(
    'ConvertTo-DetectionArgumentArray'
    'Get-CachedWingetList'
    'Get-ChocolateyLibraryPath'
    'Get-ChocolateyListArguments'
    'Get-DetectionAllowlist'
    'Get-LogString'
    'Get-RegistryPath'
    'Get-RunnableChocolatey'
    'Get-RunnableWinGet'
    'Get-Timeout'
    'Invoke-NativeCommandUtf8'
    'Resolve-DetectionProgram'
    'Stop-WinGetUse'
    'Test-CommandExists'
    'Test-DetectionArgumentAllowed'
    'Test-RegistryPathAllowed'
    'Write-Status'
    'Resolve-ElevatedCommand'
)
$script:MissingFunctions = @($script:RequiredFunctions | Where-Object {
        -not (Get-Command -Name $_ -CommandType Function -ErrorAction SilentlyContinue)
    })
if ($script:MissingFunctions.Count -gt 0) {
    throw "$(Split-Path -Leaf $PSCommandPath) cannot load, missing: $($script:MissingFunctions -join ', ')"
}

# Characters that turn a detection file path into a wildcard pattern.
$script:WildcardPathPattern = '[\*\?]'

# Exit code that proves a detection command succeeded.
$script:SuccessExitCode = 0

# The column right after the exact id of a winget list, without the bound winget may
# write before it. Without a digit it is no version: Unknown, or the source name.
$script:WingetListVersionPattern = '(?im)\s{0}[ \t]+(?:[<>][ \t]*)?(\S*\d\S*)'

# Judged by their own rule at each detection, never read from the command cache.
$script:ChocolateyRuleNames = @('choco', 'choco.exe')

# Applications already said to count as not installed for want of a proof: one line for each
$script:ReportedUnproved = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

# Trailing character that turns an AppX package name into a prefix.
$script:PrefixWildcard = '*'

$script:ChocolateyIdPattern = '^[A-Za-z0-9][A-Za-z0-9._+-]*$'
# Publisher.Package: the only aliases that may be compared with winget ids.
$script:PackageIdPattern = '^[^\s\\.]+(\.[^\s\\.]+)+$'

# Detection property each method cannot be evaluated without.
$script:RequiredRuleProperties = @{
    Registry          = @('Path', 'AlternatePaths')
    File              = @('Path', 'AlternatePaths')
    Command           = @('Command')
    StoreApp          = @('PackageName')
    WindowsFeature    = @('Feature')
    WindowsCapability = @('Capability')
}

# Suffixes an installer appends to its uninstall name. They are removed from the
# installed name only, never from the catalogue name.
$script:ArchitectureToken = '(?:x64|x86|arm64|amd64|64[- ]?bit|32[- ]?bit)'
$script:LanguageToken = '[a-z]{2}-[a-z]{2,4}'
$script:InstalledNameSuffixPatterns = @(
    "\s*\((?:(?:$script:ArchitectureToken|$script:LanguageToken|user|edition)[\s,]*)+\)$",
    "\s+(?:-\s+)?$script:ArchitectureToken$",
    "\s+-\s+$script:LanguageToken$"
)
$script:InstalledVersionSuffixPattern = '^(?<stem>.*?\S)(?<separator>\s+(?:-\s+)?(?:version\s+)?v?)(?<version>\d+(?:\.\d+)+)(?:[-+][0-9a-z.]+)?$'

# Name index built over the last uninstall cache that was searched.
$script:NameIndex = $null
$script:NameIndexSource = $null

# === REGISTRY-FIRST OPTIMIZATION ===

# Script-level cache for registry apps (populated once per session)
$script:RegistryAppsCache = $null
$script:RegistryAppsCacheTime = $null
$script:RegistryAppsCacheMaxAgeMinutes = 5

function Get-OptionalPropertyValue {
    <#
    .SYNOPSIS
        Returns a property value, or $null when the property does not exist.
    .DESCRIPTION
        Uninstall registry entries omit any of their values, and reading a missing
        property throws under StrictMode.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSObject]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    # A rule built in code may be a hashtable, whose keys are not properties.
    if ($InputObject -is [System.Collections.IDictionary]) {
        return $InputObject[$Name]
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }

    return $null
}

function Get-RegistryInstalledApp {
    <#
    .SYNOPSIS
        Fast registry-based application detection.
    .DESCRIPTION
        Scans Windows uninstall registry keys to find an application by DisplayName.
        This is much faster than calling winget or choco (~20ms vs ~2s).
    .PARAMETER AppName
        The application name to search for. Suffixes such as a version or an
        architecture are ignored on the installed name; no partial match.
    .PARAMETER ExactMatch
        If true, requires the DisplayName to be equal as registered.
    .OUTPUTS
        PSCustomObject with DisplayName, Version, Publisher, InstallLocation or $null if not found.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$AppName,

        [Parameter()]
        [switch]$ExactMatch
    )

    # Refresh cache if expired or not populated
    $cacheExpired = $script:RegistryAppsCacheTime -and `
        ((Get-Date) - $script:RegistryAppsCacheTime).TotalMinutes -gt $script:RegistryAppsCacheMaxAgeMinutes

    if (-not $script:RegistryAppsCache -or $cacheExpired) {
        $script:RegistryAppsCache = @{}
        $script:RegistryAppsCacheTime = Get-Date

        $uninstallFolders = @(
            (Get-RegistryPath -PathKey 'UninstallX64'),
            (Get-RegistryPath -PathKey 'UninstallX86'),
            (Get-RegistryPath -PathKey 'UninstallCurrentUser')
        )

        $isPSCore = $PSVersionTable.PSVersion.Major -ge 7

        if ($isPSCore) {
            # No new runspace here: opening one rewrites the module path of the whole process.
            foreach ($folder in $uninstallFolders) {
                try {
                    foreach ($subKey in Get-ChildItem -LiteralPath $folder -ErrorAction SilentlyContinue) {
                        try {
                            $displayName = $subKey.GetValue('DisplayName')
                            if ($displayName) {
                                $key = ([string]$displayName).ToLowerInvariant()
                                if (-not $script:RegistryAppsCache.ContainsKey($key)) {
                                    $script:RegistryAppsCache[$key] = [PSCustomObject]@{
                                        DisplayName     = $displayName
                                        Version         = $subKey.GetValue('DisplayVersion')
                                        Publisher       = $subKey.GetValue('Publisher')
                                        InstallLocation = $subKey.GetValue('InstallLocation')
                                    }
                                }
                            }
                        } catch {
                            Write-Verbose "Skipping unreadable registry key '$($subKey.Name)': $($_.Exception.Message)"
                        } finally {
                            $subKey.Dispose()
                        }
                    }
                } catch {
                    # Permission denied or path not accessible - silently continue
                    Write-Verbose "Skipping inaccessible registry path '$folder': $($_.Exception.Message)"
                }
            }
        } else {
            # Sequential for PS5.1 compatibility
            foreach ($folder in $uninstallFolders) {
                $path = "$folder\*"
                try {
                    $entries = Get-ItemProperty -Path $path -ErrorAction SilentlyContinue
                    foreach ($entry in $entries) {
                        $displayName = Get-OptionalPropertyValue -InputObject $entry -Name 'DisplayName'
                        if ($displayName) {
                            $key = $displayName.ToLowerInvariant()
                            if (-not $script:RegistryAppsCache.ContainsKey($key)) {
                                $script:RegistryAppsCache[$key] = [PSCustomObject]@{
                                    DisplayName     = $displayName
                                    Version         = Get-OptionalPropertyValue -InputObject $entry -Name 'DisplayVersion'
                                    Publisher       = Get-OptionalPropertyValue -InputObject $entry -Name 'Publisher'
                                    InstallLocation = Get-OptionalPropertyValue -InputObject $entry -Name 'InstallLocation'
                                }
                            }
                        }
                    }
                } catch {
                    # Permission denied or path not accessible - silently continue
                    Write-Verbose "Skipping inaccessible registry path '$path': $($_.Exception.Message)"
                }
            }
        }

        if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
            Write-Verbose (Get-LogString -Key 'optimization.registry_cache_built' -Parameters @{ Count = $script:RegistryAppsCache.Count })
        }
    }

    # Search in cache
    $nameLower = $AppName.ToLowerInvariant()

    if ($ExactMatch) {
        if ($script:RegistryAppsCache.ContainsKey($nameLower)) {
            return $script:RegistryAppsCache[$nameLower]
        }
    } else {
        return Find-UninstallEntry -RegistryApps $script:RegistryAppsCache -Names @($AppName)
    }

    return $null
}

function Clear-RegistryAppsCache {
    <#
    .SYNOPSIS
        Clears the registry applications cache to force a refresh.
    .DESCRIPTION
        Invalidates the in-memory registry applications cache and its associated
        timestamp, forcing the next registry-based detection query to perform a
        fresh scan of the installed application registry keys.
    #>
    [CmdletBinding()]
    param()

    $script:RegistryAppsCache = $null
    $script:RegistryAppsCacheTime = $null
    $script:NameIndex = $null
    $script:NameIndexSource = $null

    if (Get-Command -Name 'Get-LogString' -ErrorAction SilentlyContinue) {
        Write-Verbose (Get-LogString -Key 'optimization.registry_cache_cleared')
    }
}

# === IDENTITY MATCHING ===

function ConvertTo-ComparableName {
    <#
    .SYNOPSIS
        Lower-cases a product name and collapses its spaces.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Name
    )

    if (-not $Name) { return '' }
    return ($Name -replace '\s+', ' ').Trim().ToLowerInvariant()
}

function Get-InstalledNameCandidates {
    <#
    .SYNOPSIS
        Returns the forms of an installed name that a catalogue name may equal.
    .DESCRIPTION
        The name itself, then the name without its architecture, language and user
        suffixes, and without its version number or with fewer version components
        ("Python 3.12.1 (64-bit)" also reads as "Python 3.12" and "Python").
    .PARAMETER Name
        The name an installer registered.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Name
    )

    $current = ConvertTo-ComparableName -Name $Name
    $candidates = New-Object 'System.Collections.Generic.List[string]'

    while ($current) {
        $candidates.Add($current)
        $shorter = $current

        foreach ($pattern in $script:InstalledNameSuffixPatterns) {
            $shorter = $shorter -replace $pattern, ''
            if ($shorter -ne $current) { break }
        }

        if ($shorter -eq $current -and $current -match $script:InstalledVersionSuffixPattern) {
            $shorter = $Matches['stem']
            $stem = $Matches['stem'] + $Matches['separator']
            $parts = @($Matches['version'] -split '\.')
            for ($length = $parts.Count - 1; $length -gt 0; $length--) {
                $candidates.Add($stem + ($parts[0..($length - 1)] -join '.'))
            }
        }

        if ($shorter -eq $current) { break }
        $current = $shorter.TrimEnd(' ', '-')
    }

    return $candidates.ToArray()
}

function Get-DetectionAliases {
    <#
    .SYNOPSIS
        Returns the other names and ids the catalogue declares for an application.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $detectionProperty = $Application.PSObject.Properties['Detection']
    if (-not $detectionProperty -or -not $detectionProperty.Value) { return @() }

    $aliases = Get-OptionalPropertyValue -InputObject $detectionProperty.Value -Name 'Aliases'
    return @($aliases | Where-Object { $_ })
}

function Get-DetectionStorePackageNames {
    <#
    .SYNOPSIS
        Returns the AppX package names of the Store edition of an application.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $detection = Get-OptionalPropertyValue -InputObject $Application -Name 'Detection'
    if (-not $detection) { return @() }
    return @(Get-OptionalPropertyValue -InputObject $detection -Name 'StorePackageNames' | Where-Object { $_ })
}

function Get-SourceId {
    <#
    .SYNOPSIS
        Returns one package id of an application, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter(Mandatory)]
        [ValidateSet('Winget', 'Chocolatey', 'Store')]
        [string]$Source
    )

    $sources = $Application.PSObject.Properties['Sources']
    if (-not $sources -or -not $sources.Value) { return $null }

    return Get-OptionalPropertyValue -InputObject $sources.Value -Name $Source
}

function Test-DetectionRuleEvaluable {
    <#
    .SYNOPSIS
        Returns whether an application has a detection rule that can decide presence.
    .DESCRIPTION
        False without a rule, with an unknown method, or without the value the method
        reads. Only such applications are recognised by their installed name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $detectionProperty = $Application.PSObject.Properties['Detection']
    if (-not $detectionProperty -or -not $detectionProperty.Value) { return $false }

    $method = Get-OptionalPropertyValue -InputObject $detectionProperty.Value -Name 'Method'
    if (-not $method -or -not $script:RequiredRuleProperties.ContainsKey($method)) { return $false }

    foreach ($name in $script:RequiredRuleProperties[$method]) {
        if (Get-OptionalPropertyValue -InputObject $detectionProperty.Value -Name $name) { return $true }
    }

    return $false
}

function Find-WingetListId {
    <#
    .SYNOPSIS
        Looks for a whole id in winget list output and returns the version beside it.
    .OUTPUTS
        PSCustomObject with Version, or $null when the id is not listed.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Id
    )

    if (-not $WingetList -or -not $Id) { return $null }

    $pattern = '(?<!\S)' + [regex]::Escape($Id) + '(?!\S)(?:[^\S\r\n]+(\S+))?'
    $match = [regex]::Match($WingetList, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $match.Success) { return $null }

    $version = $null
    if ($match.Groups[1].Value -match '^\d[A-Za-z0-9._+-]*$') { $version = $match.Groups[1].Value }

    return [PSCustomObject]@{ Version = $version }
}

function Test-WingetListName {
    <#
    .SYNOPSIS
        Returns whether a row of winget list carries exactly this name.
    .DESCRIPTION
        The name starts its row and is followed by the next column or by a version
        number: a part of a longer name never matches.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if (-not $WingetList) { return $false }

    return $WingetList -match ('(?m)^' + [regex]::Escape($Name) + '(?=[ \t]{2,}|[ \t]+v?\d+\.\d+|[ \t]*\r?$)')
}

function Test-AppxPackageName {
    <#
    .SYNOPSIS
        Compares an AppX package name with a catalogue value.
    .DESCRIPTION
        Names must be equal. Only a trailing '*' in the catalogue allows a prefix.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Pattern
    )

    if ($Pattern.EndsWith($script:PrefixWildcard)) {
        return $Name.StartsWith($Pattern.TrimEnd($script:PrefixWildcard), [System.StringComparison]::OrdinalIgnoreCase)
    }

    return [string]::Equals($Name, $Pattern, [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-WingetListAppxPackage {
    <#
    .SYNOPSIS
        Looks for an AppX package among the MSIX\<name>_... ids of winget list output.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter(Mandatory)]
        [string]$Pattern
    )

    if (-not $WingetList) { return $false }

    $tail = '_'
    if ($Pattern.EndsWith($script:PrefixWildcard)) { $tail = '[^\s_]*_' }

    $name = $Pattern.TrimEnd($script:PrefixWildcard)
    if ($WingetList -match ('(?<!\S)MSIX\\' + [regex]::Escape($name) + $tail)) { return $true }

    # A cut package name is neither listed nor absent: Windows is asked for it alone.
    foreach ($cut in [regex]::Matches($WingetList, "(?<!\S)MSIX\\([^\s_]+?)$([char]0x2026)")) {
        if (-not $name.StartsWith($cut.Groups[1].Value, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

        try {
            $packages = @(Get-AppxPackage -Name $Pattern -ErrorAction Stop)
        } catch {
            Write-Verbose "AppX lookup failed for $Pattern : $($_.Exception.Message)"
            return $false
        }
        return @($packages | Where-Object { $_ -and (Test-AppxPackageName -Name $_.Name -Pattern $Pattern) }).Count -gt 0
    }

    return $false
}

function Find-AppxPackage {
    <#
    .SYNOPSIS
        Returns the entry of the AppX cache whose name matches, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [hashtable]$AppxPackages,

        [Parameter(Mandatory)]
        [string]$Pattern
    )

    if (-not $AppxPackages) { return $null }

    foreach ($name in @($AppxPackages.Keys | Sort-Object)) {
        if (Test-AppxPackageName -Name $name -Pattern $Pattern) { return $AppxPackages[$name] }
    }

    return $null
}

function Get-LeftOutSource {
    <#
    .SYNOPSIS
        Names the sources that a session of SYSTEM must not use for an application.
    .DESCRIPTION
        Some sources install for the account that runs them, and report success. The list is
        oneAccountSources of Config\schedule-unsupported-apps.json. A list that is absent or
        cannot be read leaves no source out, with a warning.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $appId = Get-OptionalPropertyValue -InputObject $Application -Name 'AppId'
    if (-not $appId) {
        return
    }
    try {
        $list = Get-Content -LiteralPath $script:OneAccountListPath -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop
        $oneAccount = $list.oneAccountSources
        if (@($oneAccount.ids) -contains $appId) {
            return @($oneAccount.sources)
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'orchestrator.one_account_list_unreadable' -Parameters @{ Error = $_.Exception.Message }) -Level 'Warning'
    }
}

function Test-ForAllUsersProofOnly {
    <#
    .SYNOPSIS
        Tells whether only an installation for all users counts for an application.
    .DESCRIPTION
        True as SYSTEM for the applications of oneAccountSources. An earlier scheduled run may
        have installed one for SYSTEM alone: that copy must not read as installed, or it would
        never be installed for the users. It is left where it is.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    return (Test-SystemAccount) -and @(Get-LeftOutSource -Application $Application).Count -gt 0
}

function Test-ChocolateyPackageInstalled {
    <#
    .SYNOPSIS
        Returns whether Chocolatey holds a package with exactly this id.
    .DESCRIPTION
        Reads the library folder, so nothing is started. A folder without its package
        is a leftover of an uninstall.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Id
    )

    if ($Id -notmatch $script:ChocolateyIdPattern) { return $false }

    $library = Get-ChocolateyLibraryPath
    if (-not $library) { return $false }
    return [System.IO.File]::Exists([System.IO.Path]::Combine($library, $Id, "$Id.nupkg"))
}

function Test-WingetListTruncatedId {
    <#
    .SYNOPSIS
        Returns whether winget list cut a column that may hold this id.
    .DESCRIPTION
        Older winget versions end a cut value with an ellipsis. The id is then neither
        listed nor absent. A stem without a dot is taken for a cut name, not an id.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter(Mandatory)]
        [string]$Id
    )

    if (-not $WingetList) { return $false }

    foreach ($cut in [regex]::Matches($WingetList, "(?<!\S)(\S+?)$([char]0x2026)")) {
        $stem = $cut.Groups[1].Value
        if ($stem.Contains('.') -and $Id.StartsWith($stem, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }

    return $false
}

function Invoke-WinGetListQuery {
    <#
    .SYNOPSIS
        Runs a winget list, or returns nothing when winget gave no answer.
    .PARAMETER WinGet
        The answer of Get-RunnableWinGet: it gives the program, the scope and the time limit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$WinGet,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $response = Invoke-NativeCommandUtf8 -FilePath $WinGet.Program -ArgumentList ($ArgumentList + $WinGet.ScopeArguments) -TimeoutSeconds $WinGet.QueryTimeoutSeconds
    if ($response.PSObject.Properties['TimedOut'] -and $response.TimedOut) {
        Stop-WinGetUse -Seconds $WinGet.QueryTimeoutSeconds
        return
    }
    return $response
}

function Find-WingetId {
    <#
    .SYNOPSIS
        Looks for an id in winget list output, asking winget for it alone when the
        list cut it.
    .OUTPUTS
        PSCustomObject with Version, or $null.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Id
    )

    if (-not $Id) { return $null }

    $row = Find-WingetListId -WingetList $WingetList -Id $Id
    if ($row -or -not (Test-WingetListTruncatedId -WingetList $WingetList -Id $Id)) { return $row }

    $winget = Get-RunnableWinGet
    if (-not $winget.Program) { return $null }
    try {
        $query = Invoke-WinGetListQuery -WinGet $winget -ArgumentList @('list', '--id', $Id, '--exact', '--accept-source-agreements')
    } catch {
        Write-Verbose "Exact winget query failed for $Id : $($_.Exception.Message)"
        return $null
    }

    if (-not $query -or $query.ExitCode -ne $script:SuccessExitCode) { return $null }

    $row = Find-WingetListId -WingetList $query.Output -Id $Id
    if ($row) { return $row }

    return [PSCustomObject]@{ Version = $null }
}

function Find-ApplicationIdentifier {
    <#
    .SYNOPSIS
        Looks for an application by its exact ids: winget, Store, Chocolatey, AppX.
    .DESCRIPTION
        An exact id can turn a negative rule into a positive one (portable or
        relocated install). An AppX name is only compared with AppX packages, so an
        alias repeating the winget id of the application proves nothing about them.
    .OUTPUTS
        PSCustomObject with Version, or $null.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$WingetList,

        [Parameter()]
        [AllowNull()]
        [hashtable]$AppxPackages
    )

    $wingetId = Get-SourceId -Application $Application -Source 'Winget'
    $ids = @($wingetId, (Get-SourceId -Application $Application -Source 'Store')) +
        @(Get-DetectionAliases -Application $Application | Where-Object { $_ -match $script:PackageIdPattern })
    foreach ($id in $ids) {
        $row = Find-WingetId -WingetList $WingetList -Id $id
        if ($row) { return $row }
    }

    # A Store package name stays an AppX name even when it repeats the winget id.
    $packageNames = @(Get-DetectionAliases -Application $Application | Where-Object { $_ -ne $wingetId }) +
        @(Get-DetectionStorePackageNames -Application $Application)
    foreach ($packageName in $packageNames) {
        $package = Find-AppxPackage -AppxPackages $AppxPackages -Pattern $packageName
        if ($package) { return [PSCustomObject]@{ Version = $package.Version } }

        if (Test-WingetListAppxPackage -WingetList $WingetList -Pattern $packageName) {
            return [PSCustomObject]@{ Version = $null }
        }
    }

    $chocolateyId = Get-SourceId -Application $Application -Source 'Chocolatey'
    if ((Test-ChocolateyPackageInstalled -Id $chocolateyId) -and -not (Test-ForAllUsersProofOnly -Application $Application)) {
        return [PSCustomObject]@{ Version = $null }
    }

    return $null
}

function Find-UninstallEntry {
    <#
    .SYNOPSIS
        Returns the uninstall entry whose name equals one of the given names.
    .DESCRIPTION
        Equality only: never a prefix or a part of a name, in either direction.
    .PARAMETER RegistryApps
        Uninstall entries keyed by lower-cased display name.
    .PARAMETER Names
        Catalogue name and aliases.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [hashtable]$RegistryApps,

        [Parameter(Mandatory)]
        [string[]]$Names
    )

    if (-not $RegistryApps -or $RegistryApps.Count -eq 0) { return $null }

    if (-not [object]::ReferenceEquals($script:NameIndexSource, $RegistryApps)) {
        $index = @{}
        foreach ($key in @($RegistryApps.Keys | Sort-Object)) {
            foreach ($candidate in @(Get-InstalledNameCandidates -Name $key)) {
                # An entry carrying the name as is wins over one that needed stripping.
                if ($candidate -eq $key -or -not $index.ContainsKey($candidate)) {
                    $index[$candidate] = $RegistryApps[$key]
                }
            }
        }
        $script:NameIndex = $index
        $script:NameIndexSource = $RegistryApps
    }

    foreach ($name in $Names) {
        $comparable = ConvertTo-ComparableName -Name $name
        if ($comparable -and $script:NameIndex.ContainsKey($comparable)) {
            return $script:NameIndex[$comparable]
        }
    }

    return $null
}

# === HELPER FUNCTIONS ===

function Test-RegistryKey {
    <#
    .SYNOPSIS
        Tests if a registry key exists with security validation.
    .DESCRIPTION
        Validates the registry path against security rules before testing existence.
    .PARAMETER Path
        The registry path to test.
    .OUTPUTS
        Boolean indicating if the key exists and is allowed.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # Security: Validate path is allowed
    if (-not (Test-RegistryPathAllowed -Path $Path)) {
        Write-Status -Message (Get-LogString -Key 'detect.security.registry_path_blocked' -Parameters @{ Path = $Path }) -Level 'Warning'
        return $false
    }

    return Test-Path -Path $Path -ErrorAction SilentlyContinue
}

function Expand-DetectionPath {
    <#
    .SYNOPSIS
        Expands environment variables in detection paths with security validation.
    .DESCRIPTION
        Supports both %VAR% and $env:VAR syntax for environment variable expansion.
        Also handles common path aliases like %PROGRAMFILES%, %LOCALAPPDATA%, etc.
        Validates against path traversal attacks.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # Security: Block path traversal attempts in input
    if ($Path -match '\.\.' -or $Path -match '[\\/]\.\.[\\/]?' -or $Path -match '^\.\.') {
        Write-Status -Message (Get-LogString -Key 'detect.security.path_traversal_blocked' -Parameters @{ Path = $Path }) -Level 'Warning'
        return $null
    }

    # Expand %VAR% style environment variables only
    # Security: Do NOT use ExpandString() as it allows code injection via $() syntax
    # Only %VARNAME% format is supported for detection paths (not $env:VAR)
    $expanded = [Environment]::ExpandEnvironmentVariables($Path)

    # Security: Block $env: or $() syntax in detection paths - these indicate potential injection
    if ($expanded -match '\$env:|\$\(') {
        Write-Status -Message (Get-LogString -Key 'detect.security.variable_syntax_blocked' -Parameters @{ Path = $Path }) -Level 'Warning'
        return $null
    }

    # Security: Block path traversal attempts after expansion
    if ($expanded -match '\.\.' -or $expanded -match '[\\/]\.\.[\\/]?' -or $expanded -match '^\.\.') {
        Write-Status -Message (Get-LogString -Key 'detect.security.path_traversal_after_expansion' -Parameters @{ Path = $expanded }) -Level 'Warning'
        return $null
    }

    # Security: Ensure path is absolute (not relative)
    if (-not [System.IO.Path]::IsPathRooted($expanded)) {
        # Allow wildcards in detection paths (e.g., "C:\Program Files\*\app.exe")
        if ($expanded -notmatch '^[A-Za-z]:[\\/]') {
            Write-Status -Message (Get-LogString -Key 'detect.security.relative_path_blocked' -Parameters @{ Path = $expanded }) -Level 'Warning'
            return $null
        }
    }

    return $expanded
}

function Resolve-DetectionPath {
    <#
    .SYNOPSIS
        Returns the first detection path that exists, or $null.
    .DESCRIPTION
        Tries Detection.Path, then each entry of Detection.AlternatePaths in order.
        Every candidate goes through the same security validation. A wildcard file
        pattern resolves to the first matching file.
    .PARAMETER Detection
        The catalogue detection rule.
    .PARAMETER Method
        'File' or 'Registry'.
    .PARAMETER RequireDriveLetter
        Rejects file paths that do not start with a drive letter.
    .PARAMETER ForAllUsers
        Passes over the profile of SYSTEM and its registry hive (see Test-ForAllUsersProofOnly).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Detection,

        [Parameter(Mandatory)]
        [ValidateSet('File', 'Registry')]
        [string]$Method,

        [Parameter()]
        [switch]$RequireDriveLetter,

        [Parameter()]
        [switch]$ForAllUsers
    )

    $candidates = @()
    foreach ($propertyName in @('Path', 'AlternatePaths')) {
        $value = Get-OptionalPropertyValue -InputObject $Detection -Name $propertyName
        if ($value) {
            $candidates += @($value)
        }
    }

    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }

        if ($Method -eq 'Registry') {
            if ($ForAllUsers -and $candidate -match $script:CurrentUserKeyPattern) { continue }
            if ($candidate -notmatch '\.\.' -and (Test-RegistryKey -Path $candidate) -and
                (Test-RegistryMinimumValue -Detection $Detection -Path $candidate)) {
                return $candidate
            }
            continue
        }

        $expandedPath = Expand-DetectionPath -Path $candidate
        if (-not $expandedPath) { continue }
        if ($ForAllUsers -and $expandedPath -match $script:SystemProfilePathPattern) { continue }
        if ($RequireDriveLetter -and $expandedPath -notmatch '^[A-Za-z]:[\\/]') { continue }

        if ($expandedPath -match $script:WildcardPathPattern) {
            $file = Get-Item -Path $expandedPath -Force -ErrorAction SilentlyContinue |
                Where-Object { -not $_.PSIsContainer } |
                Select-Object -First 1
            if ($file) { return $file.FullName }
        } elseif (Test-Path -Path $expandedPath -PathType Leaf -ErrorAction SilentlyContinue) {
            return $expandedPath
        }
    }

    return $null
}

function Test-RegistryMinimumValue {
    <#
    .SYNOPSIS
        Returns whether a registry key satisfies the MinimumValue of a rule.
    .DESCRIPTION
        A rule without MinimumValue is satisfied. Otherwise the RegistryValue of the
        key must be a whole number at least equal to it: anything else is "not found".
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Detection,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $minimum = Get-OptionalPropertyValue -InputObject $Detection -Name 'MinimumValue'
    if ($null -eq $minimum) { return $true }

    $valueName = Get-OptionalPropertyValue -InputObject $Detection -Name 'RegistryValue'
    if (-not $valueName) { return $false }

    $item = Get-ItemProperty -LiteralPath $Path -Name $valueName -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $false }

    [long]$required = 0
    [long]$actual = 0
    return [long]::TryParse([string]$minimum, [ref]$required) -and
        [long]::TryParse([string]$item.$valueName, [ref]$actual) -and
        $actual -ge $required
}

function Get-InstalledAppVersion {
    <#
    .SYNOPSIS
        Gets the installed version of an application via Winget or Chocolatey.
    .DESCRIPTION
        Attempts to retrieve the currently installed version of an application by
        querying Winget first (if a WingetId is provided and winget is available),
        then falling back to Chocolatey (if a ChocolateyId is provided and choco
        is available). Returns $null if the version cannot be determined from
        either package manager.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [string]$WingetId,

        [Parameter()]
        [string]$ChocolateyId
    )

    # Try Winget first
    $winget = if ($WingetId) { Get-RunnableWinGet }
    if ($winget -and $winget.Program) {
        try {
            $result = Invoke-WinGetListQuery -WinGet $winget -ArgumentList @('list', '--id', $WingetId, '--accept-source-agreements')
            $output = if ($result) { $result.Output } else { '' }
            # The display name may contain digits, so only the column after the id is read.
            if ($output -match ($script:WingetListVersionPattern -f [regex]::Escape($WingetId))) {
                return $Matches[1]
            }
        } catch {
            Write-Verbose "Winget version detection failed for $WingetId : $($_.Exception.Message)"
        }
    }

    # Try Chocolatey: a refused or absent one leaves the version unknown
    $choco = if ($ChocolateyId) { Get-RunnableChocolatey }
    if ($choco -and $choco.Program) {
        try {
            $result = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList @(Get-ChocolateyListArguments -PackageName $ChocolateyId -Exact)
            $output = $result.Output
            if ($output -match "$([regex]::Escape($ChocolateyId))\s+([\d\.]+)") {
                return $Matches[1]
            }
        } catch {
            Write-Verbose "Chocolatey version detection failed for $ChocolateyId : $($_.Exception.Message)"
        }
    }

    return $null
}

function Wait-ForOfficeInstallation {
    <#
    .SYNOPSIS
        Waits for Office Click-to-Run installation to complete.
    .DESCRIPTION
        Office installations via winget can take a long time due to Click-to-Run
        streaming technology. This function monitors the installation progress
        and waits until completion or timeout.

        Note: OfficeClickToRun.exe is a Windows service that runs permanently,
        not just during installation. We must check for Office installation
        first, regardless of whether processes are running.
    .PARAMETER TimeoutSeconds
        Maximum time to wait for installation in seconds (default: 2700 = 45 minutes for Office).
    .PARAMETER CheckIntervalSeconds
        How often to check installation status (default: 30 seconds).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [int]$TimeoutSeconds = 2700,

        [Parameter()]
        [int]$CheckIntervalSeconds = 30
    )

    Write-Status -Message (Get-LogString -Key 'office.monitoring') -Level 'Info'

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $timeoutMs = $TimeoutSeconds * 1000

    # Registry paths that indicate Office is installed
    $officeRegistryPaths = @(
        (Get-RegistryPath -PathKey 'OfficeClickToRun'),
        # No centralized key for Office 16.0 InstallRoot sub-path - keeping as-is
        "$(Get-RegistryPath -PathKey 'OfficeInstallRoot')\16.0\Common\InstallRoot"
    )

    # Office executable paths
    $officePaths = @(
        "${env:ProgramFiles}\Microsoft Office\root\Office16\WINWORD.EXE",
        "${env:ProgramFiles(x86)}\Microsoft Office\root\Office16\WINWORD.EXE"
    )

    # Installation-specific processes (not the permanent C2R service)
    $installProcesses = @('setup', 'OfficeC2RClient')

    while ($stopwatch.ElapsedMilliseconds -lt $timeoutMs) {
        # ALWAYS check if Office is installed first (registry or files)
        # This is critical because OfficeClickToRun.exe runs as a permanent service
        foreach ($regPath in $officeRegistryPaths) {
            if (Test-Path $regPath -ErrorAction SilentlyContinue) {
                $elapsed = [math]::Round($stopwatch.Elapsed.TotalMinutes, 1)
                Write-Status -Message (Get-LogString -Key 'office.completed_registry' -Parameters @{ Minutes = $elapsed }) -Level 'Success'
                return $true
            }
        }

        foreach ($officePath in $officePaths) {
            if (Test-Path $officePath -ErrorAction SilentlyContinue) {
                $elapsed = [math]::Round($stopwatch.Elapsed.TotalMinutes, 1)
                Write-Status -Message (Get-LogString -Key 'office.completed_executable' -Parameters @{ Minutes = $elapsed }) -Level 'Success'
                return $true
            }
        }

        # Check if installation-specific processes are running (not the permanent service)
        $runningInstallProcesses = Get-Process -Name $installProcesses -ErrorAction SilentlyContinue

        if ($runningInstallProcesses) {
            $processNames = ($runningInstallProcesses | Select-Object -ExpandProperty Name -Unique) -join ', '
            Write-Status -Message (Get-LogString -Key 'office.in_progress' -Parameters @{ Processes = $processNames; Minutes = [math]::Round($stopwatch.Elapsed.TotalMinutes, 1) }) -Level 'Verbose'
        } else {
            # No install processes and Office not detected yet
            $officeDetectionTimeoutMs = (Get-Timeout -TimeoutKey 'OfficeDetection') * 1000
            if ($stopwatch.ElapsedMilliseconds -gt $officeDetectionTimeoutMs) {
                Write-Status -Message (Get-LogString -Key 'office.no_process_detected') -Level 'Warning'
                return $false
            }
        }

        Start-Sleep -Seconds $CheckIntervalSeconds
    }

    $timeoutMinutes = [math]::Round($TimeoutSeconds / 60, 1)
    Write-Status -Message (Get-LogString -Key 'office.timed_out' -Parameters @{ Minutes = $timeoutMinutes }) -Level 'Warning'
    return $false
}

# === MAIN DETECTION FUNCTIONS ===

function Test-ApplicationByName {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    if (Get-RegistryInstalledApp -AppName $Name) {
        return $true
    }

    try {
        if ((Get-RunnableWinGet).Program) {
            if (Test-WingetListName -WingetList (Get-CachedWingetList) -Name $Name) {
                return $true
            }
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'detect.winget_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
    }

    try {
        $choco = Get-RunnableChocolatey
        if ($choco.Program) {
            $result = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList @(Get-ChocolateyListArguments -PackageName $Name -Exact)
            $chocoList = $result.Output
            $chocoRow = '(?m)^' + [regex]::Escape($Name) + '(?!\S)'
            if ($chocoList -match $chocoRow -and $chocoList -notmatch '\b0 packages installed') {
                return $true
            }
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'detect.choco_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
    }

    $programFiles = @(
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        "$env:LOCALAPPDATA\Programs"
    )

    foreach ($baseDir in $programFiles) {
        if (Test-Path -Path "$baseDir\$Name") {
            return $true
        }
    }

    return $false
}

function Test-UnrunCommandProves {
    <#
    .SYNOPSIS
        Tells whether a command that is not run proves its application installed.
    .PARAMETER Judged
        The answer of Resolve-ElevatedCommand, Present or Undecided.
    .PARAMETER ExpectedText
        What the output of the command must hold. The text read from the file must begin with it.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][object]$Judged,
        [AllowNull()][AllowEmptyString()][string]$ExpectedText
    )

    if ($Judged.State -ne 'Present') { return $false }
    if (-not $ExpectedText) { return $true }
    return [bool]($Judged.Text -and $Judged.Text.StartsWith($ExpectedText, [System.StringComparison]::OrdinalIgnoreCase))
}

function Get-UnrunCommandVersion {
    <# .SYNOPSIS Reads the version of a command that is not run from the text of its file. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object]$Judged,
        [AllowNull()][AllowEmptyString()][string]$VersionRegex
    )

    if ($VersionRegex -and $Judged.Text -and $Judged.Text -match $VersionRegex) {
        if ($matches.ContainsKey(1)) { return $matches[1] }
        return $matches[0]
    }
    return $Judged.LeadingVersion
}

function Write-UnprovedApplication {
    <#
    .SYNOPSIS
        Says once that an application counts as not installed although a program of it was not run.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if ($script:ReportedUnproved.Add($Name)) {
        Write-Status -Message (Get-LogString -Key 'detect.security.not_proved' -DefaultValue '{Name} counts as not installed: a program found for it is not run in an elevated session, and nothing else shows the application.' -Parameters @{ Name = $Name }) -Level 'Warning'
    }
}

function Test-ApplicationInstalled {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $appName = $Application.Name
    $ruleEvaluated = Test-DetectionRuleEvaluable -Application $Application

    # Special case: PowerToys - Check multiple paths
    if ($appName -eq 'Microsoft PowerToys') {
        $powerToysPaths = @(
            "${env:ProgramFiles}\PowerToys\PowerToys.exe",
            "${env:LOCALAPPDATA}\PowerToys\PowerToys.exe",
            "${env:ProgramFiles(x86)}\PowerToys\PowerToys.exe"
        )

        foreach ($path in $powerToysPaths) {
            if (Test-Path $path -ErrorAction SilentlyContinue) {
                return $true
            }
        }

        if (Get-Process -Name "PowerToys" -ErrorAction SilentlyContinue) {
            return $true
        }
    }

    $winget = $null
    $detected = $false
    # A program not run or passed over left the rule undecided
    $unproved = $false
    if ($ruleEvaluated) {
        $method = $Application.Detection.Method
        $detected = $false

        switch ($method) {
            'Registry' {
                $detected = [bool](Resolve-DetectionPath -Detection $Application.Detection -Method 'Registry' `
                    -ForAllUsers:(Test-ForAllUsersProofOnly -Application $Application))
            }
            'File' {
                $detected = [bool](Resolve-DetectionPath -Detection $Application.Detection -Method 'File' `
                    -ForAllUsers:(Test-ForAllUsersProofOnly -Application $Application))
            }
            'Command' {
                try {
                    # Secure command execution - parse command into executable and arguments
                    $commandParts = $Application.Detection.Command -split '\s+', 2
                    $executable = $commandParts[0]
                    $arguments = if ($commandParts.Count -gt 1) { $commandParts[1] } else { $null }

                    # Security: Only allow whitelisted executables for command detection
                    $exeBaseName = [System.IO.Path]::GetFileName($executable).ToLower()
                    if ($exeBaseName -notin (Get-DetectionAllowlist)) {
                        Write-Status -Message (Get-LogString -Key 'detect.security.command_not_allowed' -Parameters @{ Executable = $executable }) -Level 'Verbose'
                        $detected = $false
                    }
                    # Security: arguments must be on the shared allowlist. Blocking shell
                    # metacharacters alone does not stop an allowlisted interpreter, because
                    # 'pwsh -Command Start-Process calc' contains none.
                    elseif (-not (Test-DetectionArgumentAllowed -Arguments $arguments)) {
                        Write-Status -Message (Get-LogString -Key 'detect.security.dangerous_arguments' -Parameters @{ Executable = $executable }) -Level 'Warning'
                        $detected = $false
                    }
                    # A rule that runs choco gets the judged program; a refused one is
                    # there, so it must not read as "not installed"
                    elseif (($target = Resolve-ElevatedCommand -Command $executable).State -eq 'Refused') {
                        $detected = $true
                    }
                    # Not run: the file answers, and what it cannot prove is left undecided
                    elseif ($target.State -in 'Present', 'Undecided') {
                        $expectedPattern = if ($Application.Detection.PSObject.Properties['Arguments']) { $Application.Detection.Arguments } else { $null }
                        $detected = Test-UnrunCommandProves -Judged $target -ExpectedText $expectedPattern
                        if (-not $detected) { $ruleEvaluated = $false; $unproved = $true }
                    }
                    # Validate executable exists
                    elseif ($target.Program -and (Get-Command -Name $target.Program -ErrorAction SilentlyContinue)) {
                        # Check if we need to verify output content (Arguments field contains expected pattern)
                        $expectedPattern = if ($Application.Detection.PSObject.Properties['Arguments']) { $Application.Detection.Arguments } else { $null }

                        # Security: Split arguments into array for safe execution (prevents shell interpretation)
                        $argArray = @(ConvertTo-DetectionArgumentArray -Arguments $arguments)

                        if ($expectedPattern) {
                            # Run command and capture output for pattern matching
                            # Security: Use array splatting to prevent argument injection
                            $commandResult = Invoke-NativeCommandUtf8 -FilePath $target.Program -ArgumentList $argArray
                            $output = $commandResult.Output
                            $detected = $output -match [regex]::Escape($expectedPattern)
                        } else {
                            # Only the exit code proves presence here.
                            # Start-Process would open a script such as codex.ps1 in its editor.
                            $detected = (Invoke-NativeCommandUtf8 -FilePath $target.Program -ArgumentList $argArray).ExitCode -eq $script:SuccessExitCode
                        }
                        # A program passed over may be the application: this "no" proves nothing
                        if (-not $detected -and $target.Refusal) { $ruleEvaluated = $false; $unproved = $true }
                    }
                } catch {
                    $ruleEvaluated = $false
                }
            }
            'WindowsFeature' {
                try {
                    $feature = Get-WindowsOptionalFeature -Online -FeatureName $Application.Detection.Feature -ErrorAction SilentlyContinue
                    $detected = $feature -and $feature.State -eq 'Enabled'
                } catch {
                    $ruleEvaluated = $false
                }
            }
            'WindowsCapability' {
                try {
                    $capability = Get-WindowsCapability -Online -Name "*$($Application.Detection.Capability)*" -ErrorAction SilentlyContinue
                    $detected = $capability -and $capability.State -eq 'Installed'
                } catch {
                    $ruleEvaluated = $false
                }
            }
            'StoreApp' {
                # The winget list is preferred to Get-AppxPackage, which conflicts with
                # the Appx module under PowerShell 7.
                $pattern = $Application.Detection.PackageName
                try {
                    $wingetList = ''
                    $winget = Get-RunnableWinGet
                    if ($winget.Program) {
                        $wingetList = Get-CachedWingetList
                    }
                    if ($wingetList) {
                        $detected = Test-WingetListAppxPackage -WingetList $wingetList -Pattern $pattern
                    } else {
                        $packages = @(Get-AppxPackage -Name $pattern -ErrorAction Stop)
                        $detected = @($packages | Where-Object { $_ -and (Test-AppxPackageName -Name $_.Name -Pattern $pattern) }).Count -gt 0
                    }
                } catch {
                    $ruleEvaluated = $false
                }
            }
        }
    }

    if ($detected) { return $true }

    # Exact identifiers. Only the sources that need it read the winget list.
    $wingetList = ''
    $hasListedId = (Get-SourceId -Application $Application -Source 'Store') -or
        @(Get-DetectionAliases -Application $Application).Count -gt 0 -or
        @(Get-DetectionStorePackageNames -Application $Application).Count -gt 0
    if ($hasListedId -and -not $winget) { $winget = Get-RunnableWinGet }
    if ($hasListedId -and $winget.Program) {
        try {
            $wingetList = Get-CachedWingetList
        } catch {
            Write-Verbose "Winget list unavailable for $appName : $($_.Exception.Message)"
        }
    }
    # A program that was not run proves nothing: the Store edition is then asked for by name
    $appxPackages = @{}
    if ($unproved) {
        foreach ($packageName in @(Get-DetectionStorePackageNames -Application $Application)) {
            try {
                foreach ($package in @(Get-AppxPackage -Name $packageName -ErrorAction Stop)) {
                    if ($package) { $appxPackages[$package.Name] = $package }
                }
            } catch {
                Write-Verbose "AppX lookup failed for $packageName : $($_.Exception.Message)"
            }
        }
    }
    if (Find-ApplicationIdentifier -Application $Application -WingetList $wingetList -AppxPackages $appxPackages) { return $true }

    # Winget-based fallback detection if primary method failed
    $wingetId = Get-SourceId -Application $Application -Source 'Winget'
    # A cut id was already asked for by the identifier step.
    if ($wingetId -and -not (Test-WingetListTruncatedId -WingetList $wingetList -Id $wingetId)) {
        # Asked again: a list above that gave no answer ends the use of winget
        $winget = Get-RunnableWinGet
        if ($winget.Program) {
            try {
                $wingetCommand = Invoke-WinGetListQuery -WinGet $winget -ArgumentList @('list', '--id', $wingetId, '--exact', '--accept-source-agreements')
                $wingetResult = if ($wingetCommand) { $wingetCommand.Output } else { '' }
                if ((Find-WingetListId -WingetList $wingetResult -Id $wingetId) -or
                    (Test-WingetListTruncatedId -WingetList $wingetResult -Id $wingetId)) {
                    return $true
                }
            } catch {
                # Winget fallback detection failed silently - keep original detection result
                Write-Verbose "Winget fallback detection failed for $($Application.Name): $_"
            }
        }
    }

    # Without a rule that can decide, the installed name has to be equal.
    if ($ruleEvaluated) { return $false }

    foreach ($alias in @(Get-DetectionAliases -Application $Application)) {
        if (Get-RegistryInstalledApp -AppName $alias) { return $true }
    }

    $named = Test-ApplicationByName -Name $appName
    if (-not $named -and $unproved) { Write-UnprovedApplication -Name $appName }
    return $named
}

# === CACHE-BASED FAST DETECTION ===

<#
.SYNOPSIS
    Builds a cache of installed applications for fast batch detection.

.DESCRIPTION
    Queries registry, winget, and AppX packages once and returns a cache object
    that can be used with Test-ApplicationInstalledFast for rapid detection.

.OUTPUTS
    PSCustomObject containing:
    - RegistryApps: Hashtable of DisplayName -> PSObject (Version, Publisher, InstallLocation)
    - WingetOutput: Raw winget list output string
    - AppxPackages: Hashtable of PackageName prefix -> PSObject (Version, PackageFullName)

.EXAMPLE
    $cache = Get-InstalledApplicationsCache
    # Then use Test-ApplicationInstalledFast -Application $app -Cache $cache
#>
function Get-InstalledApplicationsCache {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([switch]$Refresh)

    Write-Verbose "Building installed applications cache..."
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    # 1. Registry: Get all Win32 uninstall entries (one query)
    $registryApps = @{}
    $uninstallPaths = @(
        "$(Get-RegistryPath -PathKey 'UninstallX64')\*",
        "$(Get-RegistryPath -PathKey 'UninstallX86')\*",
        "$(Get-RegistryPath -PathKey 'UninstallCurrentUser')\*"
    )

    foreach ($path in $uninstallPaths) {
        try {
            $entries = Get-ItemProperty -Path $path -ErrorAction SilentlyContinue
            foreach ($entry in $entries) {
                $displayName = Get-OptionalPropertyValue -InputObject $entry -Name 'DisplayName'
                if ($displayName) {
                    $key = $displayName.ToLowerInvariant()
                    if (-not $registryApps.ContainsKey($key)) {
                        $registryApps[$key] = [PSCustomObject]@{
                            DisplayName     = $displayName
                            Version         = Get-OptionalPropertyValue -InputObject $entry -Name 'DisplayVersion'
                            Publisher       = Get-OptionalPropertyValue -InputObject $entry -Name 'Publisher'
                            InstallLocation = Get-OptionalPropertyValue -InputObject $entry -Name 'InstallLocation'
                            UninstallString = Get-OptionalPropertyValue -InputObject $entry -Name 'UninstallString'
                        }
                    }
                }
            }
        } catch {
            Write-Verbose "Error reading registry path $path : $_"
        }
    }

    Write-Verbose "Registry: Found $($registryApps.Count) apps"

    # 2. Winget: Get list output once (using WingetCache module)
    $wingetOutput = ""
    if ((Get-RunnableWinGet).Program) {
        try {
            $wingetOutput = Get-CachedWingetList -Force:$Refresh
        } catch {
            Write-Verbose "Error running winget list: $_"
        }
    }

    Write-Verbose "Winget: Output from cache ($($wingetOutput.Length) chars)"

    # 3. AppX: Get all Store/MSIX packages (one query)
    $appxPackages = @{}
    try {
        $packages = Get-AppxPackage -ErrorAction SilentlyContinue
        foreach ($pkg in $packages) {
            if (-not $appxPackages.ContainsKey($pkg.Name)) {
                $appxPackages[$pkg.Name] = [PSCustomObject]@{
                    Name            = $pkg.Name
                    Version         = $pkg.Version
                    PackageFullName = $pkg.PackageFullName
                    Publisher       = $pkg.Publisher
                }
            }
        }
    } catch {
        Write-Verbose "Error getting AppX packages: $_"
    }

    Write-Verbose "AppX: Found $($appxPackages.Count) packages"

    # 4. Pre-cache common command outputs (for Command detection method)
    $commandOutputs = @{}
    $commandExitCodes = @{}
    # Outputs of a program before which another one of that name was passed over
    $commandPassedOver = @{}

    $commandCacheDefinitions = @(
        @{ Name = 'dotnet'; Commands = @(
            @{ Key = 'dotnet --list-runtimes'; Args = @('--list-runtimes') }
        ) },
        @{ Name = 'java'; Commands = @(
            @{ Key = 'java -version'; Args = @('-version') }
        ) },
        @{ Name = 'python'; Commands = @(
            @{ Key = 'python --version'; Args = @('--version') }
        ) },
        @{ Name = 'node'; Commands = @(
            @{ Key = 'node --version'; Args = @('--version') }
        ) },
        @{ Name = 'git'; Commands = @(
            @{ Key = 'git --version'; Args = @('--version') }
        ) }
    )

    foreach ($definition in $commandCacheDefinitions) {
        $executable = [string]$definition.Name
        # An elevated session runs the judged program only; the rule answers for any other
        $target = Resolve-ElevatedCommand -Command $executable
        if ($target.State -ne 'Trusted' -or -not (Get-Command -Name $target.Program -ErrorAction SilentlyContinue)) {
            continue
        }

        foreach ($command in $definition.Commands) {
            try {
                $commandResult = Invoke-NativeCommandUtf8 -FilePath $target.Program -ArgumentList @($command.Args)
                if ($target.Refusal) { $commandPassedOver[$command.Key] = $true }
                $commandOutputs[$command.Key] = $commandResult.Output
                $commandExitCodes[$command.Key] = $commandResult.ExitCode
            } catch {
                Write-Verbose "Failed to cache $executable info: $($_.Exception.Message)"
            }
        }
    }

    Write-Verbose "Commands: Cached $($commandOutputs.Count) command outputs"

    $stopwatch.Stop()
    Write-Verbose "Cache built in $($stopwatch.ElapsedMilliseconds)ms"

    return [PSCustomObject]@{
        RegistryApps    = $registryApps
        WingetOutput    = $wingetOutput
        AppxPackages    = $appxPackages
        CommandOutputs  = $commandOutputs
        CommandExitCodes = $commandExitCodes
        CommandPassedOver = $commandPassedOver
        CacheBuiltAt    = [DateTime]::Now
    }
}

<#
.SYNOPSIS
    Fast application detection using pre-built cache.

.DESCRIPTION
    Checks if an application is installed using the cached data from Get-InstalledApplicationsCache.
    This is much faster than Test-ApplicationInstalled for batch operations.

.PARAMETER Application
    The application object from the database.

.PARAMETER Cache
    The cache object from Get-InstalledApplicationsCache.

.OUTPUTS
    Boolean indicating if the application is installed.
#>
function Test-ApplicationInstalledFast {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application,

        [Parameter(Mandatory)]
        [PSCustomObject]$Cache
    )

    $appName = $Application.Name
    $detected = $false
    $version = $null
    # A program not run or passed over left the rule undecided
    $unproved = $false

    $ruleEvaluated = Test-DetectionRuleEvaluable -Application $Application

    # 1. The application's own rule decides.
    if ($ruleEvaluated) {
        $method = $Application.Detection.Method

        switch ($method) {
            'Registry' {
                # The shared policy gates every candidate, so a sensitive or
                # non-allowlisted hive is never probed (I5).
                $matchedPath = Resolve-DetectionPath -Detection $Application.Detection -Method 'Registry' `
                    -ForAllUsers:(Test-ForAllUsersProofOnly -Application $Application)
                $detected = [bool]$matchedPath
                # Try to get version from registry using VersionKey if specified
                if ($detected) {
                    try {
                        $regEntry = Get-ItemProperty -Path $matchedPath -ErrorAction SilentlyContinue
                        # STRICT: read only the explicitly configured VersionKey. No lenient
                        # fallback to DisplayVersion/Version/CurrentVersion, which could read an
                        # unrelated product's value from a shared registry key (I1).
                        $versionKey = if ($Application.Detection.PSObject.Properties['VersionKey']) {
                            $Application.Detection.VersionKey
                        } else {
                            $null
                        }
                        if ($versionKey -and $regEntry.PSObject.Properties[$versionKey]) {
                            $version = $regEntry.$versionKey
                        }
                    } catch {
                        Write-Verbose "Failed to get registry version for $($Application.Name): $($_.Exception.Message)"
                    }
                }
            }
            'File' {
                $matchedPath = Resolve-DetectionPath -Detection $Application.Detection -Method 'File' `
                    -ForAllUsers:(Test-ForAllUsersProofOnly -Application $Application)
                $detected = [bool]$matchedPath
                # Try to get version from the file that matched
                if ($detected) {
                    try {
                        $fileInfo = Get-Item -LiteralPath $matchedPath -Force -ErrorAction SilentlyContinue
                        if ($fileInfo.VersionInfo.FileVersion) {
                            $version = $fileInfo.VersionInfo.FileVersion
                        }
                    } catch {
                        Write-Verbose "Failed to get file version for $($Application.Name): $($_.Exception.Message)"
                    }
                }
            }
            'StoreApp' {
                $pattern = $Application.Detection.PackageName
                $package = Find-AppxPackage -AppxPackages $Cache.AppxPackages -Pattern $pattern
                if ($package) {
                    $detected = $true
                    $version = $package.Version
                } else {
                    $detected = Test-WingetListAppxPackage -WingetList (Get-OptionalPropertyValue -InputObject $Cache -Name 'WingetOutput') -Pattern $pattern
                }
            }
            'Command' {
                # Try to use cached command output first (much faster)
                try {
                    $fullCommand = $Application.Detection.Command
                    $commandParts = $fullCommand -split '\s+', 2
                    $executable = $commandParts[0]
                    $arguments = if ($commandParts.Count -gt 1) { $commandParts[1] } else { $null }
                    $expectedPattern = if ($Application.Detection.PSObject.Properties['Arguments']) { $Application.Detection.Arguments } else { $null }
                    # Get custom VersionRegex from app config or use default
                    $versionRegex = if ($Application.Detection.PSObject.Properties['VersionRegex']) {
                        $Application.Detection.VersionRegex
                    } else {
                        '(\d+\.\d+[\.\d]*)'  # Default pattern
                    }

                    # Security: Only allow whitelisted executables for command detection
                    $exeBaseName = [System.IO.Path]::GetFileName($executable).ToLower()
                    if ($exeBaseName -notin (Get-DetectionAllowlist)) {
                        $detected = $false
                    } elseif (-not (Test-DetectionArgumentAllowed -Arguments $arguments)) {
                        # Reject before any path (cache or live exec), so a dangerous
                        # detection config is declined outright - parity with the sequential
                        # gold path. Arguments are allowlisted rather than only screened for
                        # metacharacters, because an allowlisted interpreter needs none.
                        Write-Status -Message (Get-LogString -Key 'detect.security.dangerous_arguments' -Parameters @{ Executable = $executable }) -Level 'Warning'
                        $detected = $false
                    } else {
                        # Check if this command output is cached
                        $output = $null
                        if ($Cache.CommandOutputs -and $Cache.CommandOutputs.ContainsKey($fullCommand)) {
                            $output = $Cache.CommandOutputs[$fullCommand]
                        }
                        # A cached output comes from a program the builder judged; choco is asked each time
                        $target = $null
                        if (-not $output -or $exeBaseName -in $script:ChocolateyRuleNames) {
                            $target = Resolve-ElevatedCommand -Command $executable
                        }
                        $passedOver = if ($target) {
                            [bool]$target.Refusal
                        } else {
                            $Cache.PSObject.Properties['CommandPassedOver'] -and $Cache.CommandPassedOver.ContainsKey($fullCommand)
                        }

                        if ($target -and $target.State -eq 'Refused') {
                            # There, but its version is unknown
                            $detected = $true
                        } elseif ($target -and $target.State -in 'Present', 'Undecided') {
                            $detected = Test-UnrunCommandProves -Judged $target -ExpectedText $expectedPattern
                            if ($detected) {
                                $configuredRegex = if ($Application.Detection.PSObject.Properties['VersionRegex']) { $versionRegex } else { $null }
                                $version = Get-UnrunCommandVersion -Judged $target -VersionRegex $configuredRegex
                            } else {
                                $ruleEvaluated = $false
                            }
                        } elseif ($target -and -not $target.Program) {
                            $detected = $false
                        } elseif ($output) {
                            # Use cached output
                            $versionOutput = if ($expectedPattern) {
                                (($output -join "`n") -split '\r?\n' | Where-Object { $_ -match [regex]::Escape($expectedPattern) }) -join "`n"
                            } else { $output -join "`n" }
                            if ($expectedPattern) {
                                $detected = $output -match [regex]::Escape($expectedPattern)
                                if ($detected -and $versionOutput -match $versionRegex) {
                                    $version = $matches[1]
                                }
                            } else {
                                # Without an expected pattern only a successful exit proves presence.
                                # A cache without recorded exit codes is treated as successful.
                                $exitCode = $script:SuccessExitCode
                                if ($Cache.PSObject.Properties['CommandExitCodes'] -and
                                    $Cache.CommandExitCodes.ContainsKey($fullCommand)) {
                                    $exitCode = $Cache.CommandExitCodes[$fullCommand]
                                }
                                $detected = $exitCode -eq $script:SuccessExitCode
                                # Extract version even without expected pattern
                                if ($detected -and $versionOutput -match $versionRegex) {
                                    $version = $matches[1]
                                }
                            }
                        } elseif (Get-Command -Name $target.Program -ErrorAction SilentlyContinue) {
                            # Fallback: execute command if not cached. Split arguments into
                            # an array and splat so the shell never re-interprets them (I4).
                            $argArray = @(ConvertTo-DetectionArgumentArray -Arguments $arguments)
                            $commandResult = Invoke-NativeCommandUtf8 -FilePath $target.Program -ArgumentList $argArray
                            $output = $commandResult.Output
                            $versionOutput = if ($expectedPattern) {
                                (($output -join "`n") -split '\r?\n' | Where-Object { $_ -match [regex]::Escape($expectedPattern) }) -join "`n"
                            } else { $output -join "`n" }
                            if ($expectedPattern) {
                                $detected = $output -match [regex]::Escape($expectedPattern)
                            } else {
                                $detected = $commandResult.ExitCode -eq $script:SuccessExitCode
                            }
                            # Extract version using custom regex
                            if ($detected -and $versionOutput -match $versionRegex) {
                                $version = $matches[1]
                            }
                        }
                        # A program passed over may be the application: this "no" proves nothing
                        if (-not $detected -and $passedOver) { $ruleEvaluated = $false; $unproved = $true }
                    }
                } catch {
                    $ruleEvaluated = $false
                }
            }
            'WindowsFeature' {
                try {
                    $feature = Get-WindowsOptionalFeature -Online -FeatureName $Application.Detection.Feature -ErrorAction SilentlyContinue
                    $detected = $feature -and $feature.State -eq 'Enabled'
                } catch {
                    $ruleEvaluated = $false
                }
            }
            'WindowsCapability' {
                try {
                    $capability = Get-WindowsCapability -Online -Name "*$($Application.Detection.Capability)*" -ErrorAction SilentlyContinue
                    $detected = $capability -and $capability.State -eq 'Installed'
                } catch {
                    $ruleEvaluated = $false
                }
            }
        }
    }

    # 2. An exact id finds a portable or relocated install the rule misses, and supplies
    # the version of one the rule found without.
    if (-not $detected -or -not $version) {
        $identity = Find-ApplicationIdentifier -Application $Application `
            -WingetList (Get-OptionalPropertyValue -InputObject $Cache -Name 'WingetOutput') `
            -AppxPackages (Get-OptionalPropertyValue -InputObject $Cache -Name 'AppxPackages')
        if ($identity) {
            $detected = $true
            if (-not $version) { $version = $identity.Version }
        }
    }

    # 3. An equal name, only when no rule can decide or to supply a missing version.
    if (($detected -and -not $version) -or (-not $detected -and -not $ruleEvaluated)) {
        $names = @($appName) + @(Get-DetectionAliases -Application $Application)
        $entry = Find-UninstallEntry -RegistryApps (Get-OptionalPropertyValue -InputObject $Cache -Name 'RegistryApps') -Names $names
        if ($entry) {
            $detected = $true
            if (-not $version) { $version = $entry.Version }
        } elseif (-not $detected) {
            $wingetList = Get-OptionalPropertyValue -InputObject $Cache -Name 'WingetOutput'
            $detected = @($names | Where-Object { Test-WingetListName -WingetList $wingetList -Name $_ }).Count -gt 0
        }
    }

    if (-not $detected -and $unproved) { Write-UnprovedApplication -Name $appName }

    return [PSCustomObject]@{
        IsInstalled = $detected
        Version     = $version
    }
}

<#
.SYNOPSIS
    Batch detection of multiple applications using optimized cache.

.DESCRIPTION
    Detects installation status and version for multiple applications in a single optimized operation.
    Returns a hashtable mapping AppId to status object with IsInstalled and Version.

.PARAMETER Applications
    Array of application objects from the database.

.OUTPUTS
    Hashtable mapping AppId -> PSCustomObject with IsInstalled (bool) and Version (string)
#>
function Get-ApplicationsInstallationStatus {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject[]]$Applications,
        [switch]$Refresh
    )

    Write-Host (Get-LogString -Key 'install.detection.scan_starting' -Parameters @{ Count = $Applications.Count }) -ForegroundColor Cyan

    # Build cache once
    $cache = Get-InstalledApplicationsCache -Refresh:$Refresh

    # Check all apps using cache
    $results = @{}
    $installedCount = 0

    foreach ($app in $Applications) {
        $status = Test-ApplicationInstalledFast -Application $app -Cache $cache
        $results[$app.AppId] = @{
            IsInstalled = $status.IsInstalled
            Version     = $status.Version
        }
        if ($status.IsInstalled) { $installedCount++ }
    }

    Write-Host (Get-LogString -Key 'install.detection.scan_complete' -Parameters @{ Installed = $installedCount; Total = $Applications.Count }) -ForegroundColor Green

    return $results
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    # Registry-first optimization
    'Get-RegistryInstalledApp',
    'Clear-RegistryAppsCache',
    # Helper functions
    'Test-RegistryKey',
    'Expand-DetectionPath',
    'Resolve-DetectionPath',
    # Identity matching, shared with the parallel detection
    'ConvertTo-ComparableName',
    'Get-InstalledNameCandidates',
    'Get-DetectionAliases',
    'Get-SourceId',
    'Test-DetectionRuleEvaluable',
    'Find-WingetListId',
    'Find-WingetId',
    'Test-WingetListTruncatedId',
    'Get-DetectionStorePackageNames',
    'Test-WingetListName',
    'Test-AppxPackageName',
    'Test-WingetListAppxPackage',
    'Find-AppxPackage',
    'Test-ChocolateyPackageInstalled',
    'Find-ApplicationIdentifier',
    'Get-LeftOutSource',
    'Test-ForAllUsersProofOnly',
    'Find-UninstallEntry',
    # Re-exported from WingetCache for the other package manager callers
    'Get-ChocolateyListArguments',
    'Get-InstalledAppVersion',
    'Wait-ForOfficeInstallation',
    # Main detection functions
    'Test-ApplicationByName',
    'Test-ApplicationInstalled',
    # Cache-based fast detection
    'Get-InstalledApplicationsCache',
    'Test-ApplicationInstalledFast',
    'Get-ApplicationsInstallationStatus'
)
