<#
.SYNOPSIS
    WinForge - Installation Methods v3.7.2

.DESCRIPTION
    Individual installation method implementations:
    - Install-ViaWinget: Winget package installation with retry logic
    - Install-ViaChocolatey: Chocolatey package installation with retry logic
    - Install-ViaStore: Microsoft Store app installation
    - Install-ViaDirectDownload: Direct URL download and installation
    - Install-WindowsFeature: Windows Optional Feature enablement
    - Install-WindowsCapability: Windows Capability installation

.NOTES
    Author: Julien Bombled
    v3.7.2

    Changelog v3.1.4:
    - Extracted from InstallationEngine.psm1 for modularity
    - Shared installation logic for sequential and parallel installations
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
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
$script:EnvironmentDetectionPath = Join-Path $script:ModuleRoot 'EnvironmentDetection.psm1'
$script:FeatureFlagsPath = Join-Path $script:RepositoryRoot 'Core\FeatureFlags.psm1'
$script:DirectoryConstantsPath = Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'

if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Invoke-NativeCommandUtf8 -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:CoreModulePath) {
        Import-Module -Name $script:CoreModulePath -Force
    }
}

# Import Localization module for i18n support
if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        Import-Module -Name $script:LocalizationModulePath -Force
    }
}

# Import EnvironmentDetection for sandbox detection
if (-not (Get-Command -Name Test-IsWindowsSandbox -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:EnvironmentDetectionPath) {
        Import-Module -Name $script:EnvironmentDetectionPath -Force
    }
}

# Import FeatureFlags for security controls (checksum validation, URL whitelisting)
if (-not (Get-Command -Name Test-FeatureEnabled -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:FeatureFlagsPath) {
        Import-Module -Name $script:FeatureFlagsPath -Force
    }
}

# Import DirectoryConstants for known shell folder paths
if (-not (Get-Command -Name Get-ShellFolder -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Get-ExitCodes -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DirectoryConstantsPath) {
        Import-Module -Name $script:DirectoryConstantsPath -Force
    }
}

# Import DownloadValidation for the shared fail-closed validation policy resolver
$script:DownloadValidationPath = Join-Path $script:ModuleRoot 'DownloadValidation.psm1'
if (-not (Get-Command -Name Resolve-DirectDownloadValidationMode -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DownloadValidationPath) {
        Import-Module -Name $script:DownloadValidationPath -Force
    }
}

# Import ApplicationDetection for version detection
$script:ApplicationDetectionPath = Join-Path $script:ModuleRoot 'ApplicationDetection.psm1'
if (-not (Get-Command -Name Get-InstalledAppVersion -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Get-ChocolateyListArguments -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:ApplicationDetectionPath) {
        Import-Module -Name $script:ApplicationDetectionPath -Force
    }
}

# Only a judged choco is run
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1') -ErrorAction Stop
# Only a judged winget is run by SYSTEM
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\PackagedProgramTrust.psm1') -ErrorAction Stop
# Installers are prepared where only administrators can change them
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\DirectoryTrust.psm1') -ErrorAction Stop
# Stops a program with everything that it started. A dot alone would go on without the file
try { . (Join-Path $script:RepositoryRoot 'Core\ProcessTree.ps1') } catch { throw }

# === TIMEOUT CONFIGURATION ===
# A retry after a busy installer needs at least this long, or it is only killed.
$script:MinimumRetrySeconds = 60
$script:DefaultOfficeInstallTimeoutSeconds = 2700
$script:CurlConnectTimeoutSeconds = 30
# A download that receives nothing for this long is given up. It never limits the total time.
$script:DownloadSilenceTimeoutSeconds = 120
# Lowest speed, in bytes per second, under which curl counts a transfer as silent
$script:CurlSilenceSpeedBytesPerSecond = 1
# Wait between two BITS retries, 60 at least. BITS wants its retry time-out no shorter.
$script:BitsRetryIntervalSeconds = 60
# Time given to a window asked to close
$script:InstallerCloseWaitMilliseconds = 5000
# Time given to a stopped installer to be gone
$script:InstallerEndWaitMilliseconds = 3000

# === EXIT CODE CLASSES (values come from Core\DirectoryConstants.psm1) ===
$script:WingetCodes = Get-ExitCodes -Manager 'Winget'
$script:GeneralCodes = Get-ExitCodes -Manager 'General'

# Windows Installer style results: success that still needs a restart, and "busy".
$script:InstallerRestartExitCodes = @($script:GeneralCodes.RebootRequired, $script:GeneralCodes.RebootInitiated)
$script:InstallerBusyExitCodes = @($script:GeneralCodes.InstallInProgress)
$script:InstallBusyRetryDelaysSeconds = @(15, 30, 60)

$script:WingetRestartExitCodes = @($script:WingetCodes.RebootRequiredToFinish, $script:WingetCodes.RebootInitiated) + $script:InstallerRestartExitCodes
$script:WingetBusyExitCodes = @($script:WingetCodes.InstallInProgress) + $script:InstallerBusyExitCodes
$script:WingetAlreadyInstalledExitCodes = @(
    $script:WingetCodes.PackageAlreadyInstalled,
    $script:WingetCodes.InstallerAlreadyInstalled,
    $script:WingetCodes.UpdateNotApplicable,
    $script:WingetCodes.UpgradeVersionNotNewer
)
$script:WingetTransientExitCodes = @(
    $script:WingetCodes.DownloadFailed,
    $script:WingetCodes.DownloadSizeMismatch,
    $script:WingetCodes.NoNetwork
)
# Known failures: listing the package afterwards could only report an older copy as a success.
$script:WingetFinalFailureExitCodes = @(
    $script:WingetCodes.NoPackageFound,
    $script:WingetCodes.NoApplicableInstaller,
    $script:WingetCodes.PackageInUse,
    $script:WingetCodes.FileInUse,
    $script:WingetCodes.PackageInUseByApplication,
    $script:WingetCodes.Downgrade,
    $script:WingetCodes.BlockedByPolicy,
    $script:WingetCodes.ArchiveExtractFailed
)

# Import TimeoutSettings module for centralized timeout configuration
$script:TimeoutSettingsPath = Join-Path $script:RepositoryRoot 'Core\TimeoutSettings.psm1'
if (Test-Path -Path $script:TimeoutSettingsPath) {
    Import-Module -Name $script:TimeoutSettingsPath -ErrorAction SilentlyContinue
}

# TEMP of the installers started by the current direct download, or $null to inherit it
$script:InstallerTemporaryFolder = $null

# Time budget of one application, all package manager attempts included. It is the slowest
# configured install timeout (45 minutes by default), so a long install still finishes and
# the total stays below the GUI limit, which is that value plus 150 seconds of headroom.
# Nothing else is started after a timeout: the first installer may still be running.

function Get-InstallTimeBudget {
    <#
    .SYNOPSIS
        Returns the number of seconds one application may spend installing or upgrading.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()

    if (Get-Command -Name Get-InstallationTimeout -ErrorAction SilentlyContinue) {
        return [int][Math]::Max((Get-InstallationTimeout -AppName ''), (Get-InstallationTimeout -AppName 'Office'))
    }
    return $script:DefaultOfficeInstallTimeoutSeconds
}

function Get-SecondsLeft {
    <#
    .SYNOPSIS
        Returns the whole seconds left before a deadline, never less than one.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [datetime]$Deadline
    )

    return [int][Math]::Max(1, [Math]::Ceiling(($Deadline - [datetime]::UtcNow).TotalSeconds))
}

function Test-NativeCommandTimedOut {
    <#
    .SYNOPSIS
        Tells whether a native command result comes from a command that was killed on timeout.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [object]$Response
    )

    if ($Response -is [System.Collections.IDictionary]) {
        return [bool]($Response.Contains('TimedOut') -and $Response['TimedOut'])
    }
    return [bool]($Response.PSObject.Properties['TimedOut'] -and $Response.TimedOut)
}

# === INSTALL OUTCOME ===
# The install functions return a boolean; the details of the last call are kept here.

function Clear-InstallOutcome {
    <#
    .SYNOPSIS
        Clears the details recorded for the last installation call.
    #>
    [CmdletBinding()]
    param()

    $script:LastInstallOutcome = @{
        ExitCode = $null
        RestartRequired = $false
        AlreadyInstalled = $false
        Reason = ''
        StopSequence = $false
    }
}

function Save-InstallOutcome {
    <#
    .SYNOPSIS
        Records the details of the current installation call.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [object]$ExitCode = $null,

        [Parameter()]
        [switch]$RestartRequired,

        [Parameter()]
        [switch]$AlreadyInstalled,

        [Parameter()]
        [string]$Reason = '',

        # No other source may be tried: an installer may still be running.
        [Parameter()]
        [switch]$StopSequence
    )

    $script:LastInstallOutcome = @{
        ExitCode = $ExitCode
        RestartRequired = $RestartRequired.IsPresent
        AlreadyInstalled = $AlreadyInstalled.IsPresent
        Reason = $Reason
        StopSequence = $StopSequence.IsPresent
    }
}

function Get-LastInstallOutcome {
    <#
    .SYNOPSIS
        Returns a copy of the details recorded by the last installation call.
    .OUTPUTS
        [hashtable] ExitCode, RestartRequired, AlreadyInstalled, Reason, StopSequence.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    return $script:LastInstallOutcome.Clone()
}

Clear-InstallOutcome

function Write-InstallFailure {
    <#
    .SYNOPSIS
        Reports a failed installation call and keeps the reason for the caller.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [object]$ExitCode = $null,

        [Parameter()]
        [switch]$StopSequence
    )

    Save-InstallOutcome -ExitCode $ExitCode -Reason $Message -StopSequence:$StopSequence
    Write-Output "[WARNING] $Message"
    Write-Status -Message $Message -Level 'Warning'
}

function Invoke-WhenInstallerIdle {
    <#
    .SYNOPSIS
        Runs an installer command again while another installation holds the system.
    .DESCRIPTION
        Returns the last response; its ExitCode is still a busy code when the
        other installation never finished within the retry delays.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Command,

        [Parameter(Mandatory)]
        [int[]]$BusyExitCodes,

        # No retry starts with less than the minimum left: the busy result is returned instead.
        [Parameter()]
        [datetime]$RetryDeadline = [datetime]::MaxValue
    )

    $response = & $Command
    foreach ($delaySeconds in $script:InstallBusyRetryDelaysSeconds) {
        if ($BusyExitCodes -notcontains $response.ExitCode) { break }
        if (($RetryDeadline - [datetime]::UtcNow).TotalSeconds - $delaySeconds -lt $script:MinimumRetrySeconds) { break }
        Write-Status -Message (Get-LogString -Key 'install.method.installer_busy_retry' -Parameters @{ Delay = $delaySeconds }) -Level 'Warning'
        Start-Sleep -Seconds $delaySeconds
        $response = & $Command
    }
    return $response
}

function Test-InstallerExitCode {
    <#
    .SYNOPSIS
        Classifies the exit code of a direct installer and records the outcome.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [int]$ExitCode
    )

    if ($ExitCode -eq 0) {
        Save-InstallOutcome -ExitCode $ExitCode
        return $true
    }
    if ($script:InstallerRestartExitCodes -contains $ExitCode) {
        Save-InstallOutcome -ExitCode $ExitCode -RestartRequired
        return $true
    }

    $reason = ''
    if ($script:InstallerBusyExitCodes -contains $ExitCode) {
        $reason = Get-LogString -Key 'install.method.installer_busy'
        Write-Status -Message $reason -Level 'Warning'
    }
    Save-InstallOutcome -ExitCode $ExitCode -Reason $reason
    return $false
}

# === PERFORMANCE OPTIMIZATION: CACHED CONFIGURATION ===

# Cached download sources configuration (session-scoped)
$script:DownloadSourcesCache = $null
$script:DownloadSourcesCacheTime = $null

# Cached trusted domains as HashSet for O(1) lookup
$script:TrustedDomainsHashSet = $null

function script:Get-CachedDownloadSources {
    <#
    .SYNOPSIS
        Gets cached download sources configuration.
    .DESCRIPTION
        Loads Config/download-sources.json once and caches for session.
    #>
    [CmdletBinding()]
    param()

    if ($null -ne $script:DownloadSourcesCache) {
        return $script:DownloadSourcesCache
    }

    $configPath = Join-Path $script:RepositoryRoot 'Config\download-sources.json'
    if (Test-Path -Path $configPath -ErrorAction SilentlyContinue) {
        try {
            $script:DownloadSourcesCache = Get-Content -Path $configPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $script:DownloadSourcesCacheTime = Get-Date
            Write-Verbose "Cached download-sources.json configuration"
        } catch {
            Write-Verbose "Could not load download sources config: $($_.Exception.Message)"
            $script:DownloadSourcesCache = $null
        }
    }

    return $script:DownloadSourcesCache
}

function script:Get-TrustedDomainsHashSet {
    <#
    .SYNOPSIS
        Gets trusted domains as HashSet for O(1) lookup performance.
    .DESCRIPTION
        Builds and caches a HashSet of trusted domains for fast validation.
    #>
    [CmdletBinding()]
    param()

    if ($null -ne $script:TrustedDomainsHashSet) {
        return $script:TrustedDomainsHashSet
    }

    # Load from config
    $config = Get-CachedDownloadSources
    $configTrustedDomains = @()
    if ($config -and $config.trustedDomains -and $config.trustedDomains.domains) {
        $configTrustedDomains = @($config.trustedDomains.domains)
    }

    # Fallback whitelist (common trusted CDNs and vendors)
    $fallbackDomains = @(
        # Microsoft ecosystem
        'microsoft.com', 'windows.com', 'windowsupdate.com', 'azure.com', 'azureedge.net',
        'office.com', 'visualstudio.com', 'visualstudio.microsoft.com',
        # Code hosting
        'github.com', 'githubusercontent.com', 'githubassets.com', 'gitlab.com',
        # CDNs
        'akamai.net', 'akamaized.net', 'cloudflare.com', 'cloudfront.net',
        'fastly.net', 'jsdelivr.net', 'amazonaws.com', 'steamstatic.com',
        # Common vendors
        'chocolatey.org', 'community.chocolatey.org'
    )

    # Merge and deduplicate
    $allDomains = @()
    if ($configTrustedDomains.Count -gt 0) {
        $allDomains += $configTrustedDomains
    }
    $allDomains += $fallbackDomains

    # Build HashSet with case-insensitive comparison for O(1) lookup
    $script:TrustedDomainsHashSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )

    foreach ($domain in $allDomains) {
        $null = $script:TrustedDomainsHashSet.Add($domain.ToLowerInvariant())
    }

    Write-Verbose "Built trusted domains HashSet with $($script:TrustedDomainsHashSet.Count) entries"
    return $script:TrustedDomainsHashSet
}

function script:Test-TrustedDomain {
    <#
    .SYNOPSIS
        Fast O(1) trusted domain validation using HashSet.
    .DESCRIPTION
        Validates a given hostname against the trusted domains HashSet using
        exact match first, then iteratively checking parent domains to support
        subdomain matching. Returns $true if any match is found.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$HostName
    )

    $trustedDomains = Get-TrustedDomainsHashSet
    $hostLower = $HostName.ToLowerInvariant()

    # Exact match
    if ($trustedDomains.Contains($hostLower)) {
        return $true
    }

    # Subdomain match - check parent domains
    $parts = $hostLower.Split('.')
    for ($i = 1; $i -lt $parts.Count; $i++) {
        $parentDomain = ($parts[$i..($parts.Count - 1)]) -join '.'
        if ($trustedDomains.Contains($parentDomain)) {
            return $true
        }
    }

    return $false
}

# === SECURITY FUNCTIONS ===

function Test-SafeExtractPath {
    <#
    .SYNOPSIS
        Validates extracted file paths to prevent Zip Slip attacks.
    .DESCRIPTION
        Ensures that extracted file paths don't escape the target directory
        through path traversal attacks (e.g., ../../../etc/passwd).
    .PARAMETER ExtractedPath
        The full path of an extracted file.
    .PARAMETER TargetDirectory
        The intended extraction directory.
    .OUTPUTS
        Boolean indicating if the path is safe.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$ExtractedPath,

        [Parameter(Mandatory)]
        [string]$TargetDirectory
    )

    try {
        # Resolve both paths to their absolute canonical forms
        $canonicalTarget = [System.IO.Path]::GetFullPath($TargetDirectory).TrimEnd([System.IO.Path]::DirectorySeparatorChar)
        $canonicalExtracted = [System.IO.Path]::GetFullPath($ExtractedPath)

        # Verify the extracted path starts with the target directory
        if (-not $canonicalExtracted.StartsWith($canonicalTarget + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            Write-Status -Message (Get-LogString -Key 'security.archive.path_traversal_blocked' -Parameters @{ Path = $ExtractedPath }) -Level 'Warning'
            return $false
        }

        # Additional check for symbolic links (Windows)
        if ([System.IO.File]::Exists($ExtractedPath)) {
            $fileInfo = [System.IO.FileInfo]::new($ExtractedPath)
            if ($fileInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Write-Status -Message (Get-LogString -Key 'security.archive.symlink_blocked' -Parameters @{ Path = $ExtractedPath }) -Level 'Warning'
                return $false
            }
        }

        return $true
    } catch {
        Write-Status -Message (Get-LogString -Key 'security.archive.path_validation_error' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        return $false
    }
}

function Expand-ArchiveSafe {
    <#
    .SYNOPSIS
        Safely extracts a ZIP archive with Zip Slip protection.
    .DESCRIPTION
        Extracts files while validating each extracted path to prevent
        path traversal attacks. Blocks dangerous file types by default.
    .PARAMETER Path
        Path to the ZIP archive.
    .PARAMETER DestinationPath
        Target extraction directory.
    .PARAMETER AllowDangerousExtensions
        If specified, allows extraction of potentially dangerous file types.
        WARNING: Use only for trusted archives.
    .OUTPUTS
        Boolean indicating successful extraction.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$DestinationPath,

        [Parameter()]
        [switch]$AllowDangerousExtensions
    )

    # Security: List of extensions that can execute code
    $dangerousExtensions = @('.ps1', '.psm1', '.psd1', '.bat', '.cmd', '.vbs', '.js', '.dll', '.exe', '.msi', '.scr', '.hta')

    try {
        # Create destination if not exists
        if (-not (Test-Path $DestinationPath)) {
            New-Item -Path $DestinationPath -ItemType Directory -Force | Out-Null
        }

        $canonicalDest = [System.IO.Path]::GetFullPath($DestinationPath)

        # Use .NET ZipFile for entry-by-entry validation
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

        $archive = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try {
            # Security: PRE-EXTRACTION VALIDATION - Check ALL entries before extracting ANY
            $entriesToExtract = @()

            foreach ($entry in $archive.Entries) {
                # Skip directories
                if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                    continue
                }

                # Security: Check for symlink/reparse point indicators in external attributes
                # Unix symlinks have mode 0xA000 in upper 16 bits of ExternalAttributes
                $unixMode = ($entry.ExternalAttributes -shr 16) -band 0xFFFF
                $isSymlink = ($unixMode -band 0xA000) -eq 0xA000
                if ($isSymlink) {
                    Write-Status -Message (Get-LogString -Key 'security.archive.symlink_detected' -Parameters @{ Entry = $entry.FullName }) -Level 'Error'
                    return $false
                }

                # Calculate intended extraction path
                $entryPath = Join-Path $canonicalDest $entry.FullName
                $entryFullPath = [System.IO.Path]::GetFullPath($entryPath)

                # Validate path doesn't escape destination (Zip Slip prevention)
                if (-not $entryFullPath.StartsWith($canonicalDest + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                    Write-Status -Message (Get-LogString -Key 'security.archive.zip_slip_detected' -Parameters @{ Entry = $entry.FullName }) -Level 'Error'
                    return $false
                }

                # Check for dangerous file extensions
                $extension = [System.IO.Path]::GetExtension($entry.FullName).ToLower()
                if ($extension -in $dangerousExtensions) {
                    if (-not $AllowDangerousExtensions) {
                        Write-Status -Message (Get-LogString -Key 'security.archive.dangerous_filetype_blocked' -Parameters @{ Entry = $entry.FullName }) -Level 'Error'
                        return $false
                    }
                    Write-Status -Message (Get-LogString -Key 'security.archive.dangerous_filetype_warning' -Parameters @{ Entry = $entry.FullName }) -Level 'Warning'
                }

                # Entry passed all security checks - add to extraction list
                $entriesToExtract += @{ Entry = $entry; DestPath = $entryFullPath }
            }

            # All entries validated - proceed with extraction
            foreach ($item in $entriesToExtract) {
                $entryDir = [System.IO.Path]::GetDirectoryName($item.DestPath)
                if (-not (Test-Path $entryDir)) {
                    New-Item -Path $entryDir -ItemType Directory -Force | Out-Null
                }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($item.Entry, $item.DestPath, $true)

                # Post-extraction: Verify no symlink was created (defense in depth)
                if (Test-Path $item.DestPath) {
                    $fileAttribs = (Get-Item $item.DestPath -Force).Attributes
                    if ($fileAttribs -band [System.IO.FileAttributes]::ReparsePoint) {
                        Remove-Item $item.DestPath -Force -ErrorAction SilentlyContinue
                        Write-Status -Message (Get-LogString -Key 'security.archive.symlink_removed' -Parameters @{ Path = $item.DestPath }) -Level 'Warning'
                    }
                }
            }
            return $true
        } finally {
            $archive.Dispose()
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'security.archive.extraction_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        return $false
    }
}

# === HELPER FUNCTIONS ===

function Test-InternalAddress {
    <#
    .SYNOPSIS
        Tests if a host resolves to an internal/private IP address.
    .DESCRIPTION
        Detects localhost, private IP ranges (RFC1918), and link-local addresses
        to prevent SSRF attacks targeting internal services.
    .PARAMETER Host
        The hostname or IP address to check.
    .OUTPUTS
        Boolean indicating if address is internal.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$HostName
    )

    # Block localhost variations
    $localhostPatterns = @('localhost', 'localhost.localdomain', '127.0.0.1', '::1', '0.0.0.0')
    if ($HostName.ToLower() -in $localhostPatterns -or $HostName.ToLower().EndsWith('.local')) {
        return $true
    }

    # Try to resolve the hostname to IP addresses
    try {
        $addresses = [System.Net.Dns]::GetHostAddresses($HostName)
    } catch {
        # If resolution fails, allow (will fail at download anyway)
        return $false
    }

    foreach ($addr in $addresses) {
        $bytes = $addr.GetAddressBytes()

        if ($addr.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            # IPv4 checks
            $first = $bytes[0]
            $second = $bytes[1]

            # 127.0.0.0/8 - Loopback
            if ($first -eq 127) { return $true }

            # 10.0.0.0/8 - Private Class A
            if ($first -eq 10) { return $true }

            # 172.16.0.0/12 - Private Class B (172.16.x.x - 172.31.x.x)
            if ($first -eq 172 -and $second -ge 16 -and $second -le 31) { return $true }

            # 192.168.0.0/16 - Private Class C
            if ($first -eq 192 -and $second -eq 168) { return $true }

            # 169.254.0.0/16 - Link-local
            if ($first -eq 169 -and $second -eq 254) { return $true }

            # 0.0.0.0/8 - This network
            if ($first -eq 0) { return $true }
        }
        elseif ($addr.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
            # IPv6 checks
            if ($addr.IsIPv6LinkLocal) { return $true }
            if ($addr.IsIPv6SiteLocal) { return $true }

            # ::1 - Loopback
            if ($bytes.Length -eq 16 -and
                $bytes[0..14] -join '' -eq ([byte[]]::new(15) -join '') -and
                $bytes[15] -eq 1) {
                return $true
            }

            # fc00::/7 - Unique local address
            if (($bytes[0] -band 0xFE) -eq 0xFC) { return $true }
        }
    }

    return $false
}

function Test-ValidDownloadUrl {
    <#
    .SYNOPSIS
        Validates download URL for security and format
    .DESCRIPTION
        Validates URL structure, blocks internal/private IP addresses (SSRF protection),
        and checks against trusted domain whitelist.
        Loads trusted domains from Config/download-sources.json if available.
    .PARAMETER Url
        The URL to validate.
    .PARAMETER AllowUntrusted
        If specified, allows non-whitelisted domains (logs warning but returns true).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Url,

        [Parameter()]
        [switch]$AllowUntrusted
    )

    # Check URL format (must be HTTP/HTTPS)
    if (-not ($Url -match '^https?://')) {
        Write-Status -Message (Get-LogString -Key 'download.invalid_protocol' -Parameters @{ Url = $Url }) -Level 'Verbose'
        return $false
    }

    # Validate URI structure
    try {
        $uri = [System.Uri]$Url
        if ($uri.Scheme -notin @('http', 'https')) {
            Write-Status -Message (Get-LogString -Key 'download.invalid_scheme' -Parameters @{ Scheme = $uri.Scheme }) -Level 'Verbose'
            return $false
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'download.malformed_url' -Parameters @{ Url = $Url }) -Level 'Verbose'
        return $false
    }

    # SSRF Protection: Block internal/private IP addresses
    if (Test-InternalAddress -Host $uri.Host) {
        Write-Status -Message (Get-LogString -Key 'security.download.internal_address_blocked' -Parameters @{ Host = $uri.Host }) -Level 'Error'
        return $false
    }

    # Allow all external domains when URL whitelisting is disabled
    $whitelistingEnabled = $true
    if (Get-Command -Name Test-FeatureEnabled -ErrorAction SilentlyContinue) {
        $whitelistingEnabled = Test-FeatureEnabled -FeatureName 'urlWhitelisting'
    }
    if (-not $whitelistingEnabled) {
        return $true
    }

    # Use cached HashSet for O(1) domain validation
    $domainMatched = Test-TrustedDomain -Host $uri.Host

    if (-not $domainMatched) {
        if ($AllowUntrusted) {
            Write-Status -Message (Get-LogString -Key 'download.non_whitelisted' -Parameters @{ Host = $uri.Host }) -Level 'Warning'
            return $true
        } else {
            Write-Status -Message (Get-LogString -Key 'security.download.untrusted_domain_blocked' -Parameters @{ Host = $uri.Host }) -Level 'Warning'
            return $false
        }
    }

    return $true
}

function Start-ProcessWithTimeout {
    <#
    .SYNOPSIS
        Starts a process with timeout protection.
    .DESCRIPTION
        Launches an external process and waits for it to exit within the
        specified timeout. If the timeout is exceeded, attempts a graceful
        shutdown via CloseMainWindow before resorting to forceful termination
        of the process and of the programs that it started, as far as
        Stop-ProcessTree can trace them.
    #>
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter()]
        [string[]]$ArgumentList,

        [Parameter()]
        [int]$TimeoutSeconds = 600,

        [Parameter()]
        [switch]$NoNewWindow,

        [Parameter()]
        [switch]$PassThru
    )

    try {
        # By its bare name, Start-Process would look for it through PATH before System32
        if ($FilePath -eq 'msiexec.exe') {
            $FilePath = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'msiexec.exe')
        }

        $processParams = @{
            FilePath = $FilePath
            NoNewWindow = $NoNewWindow.IsPresent
            PassThru = $true
        }

        if ($ArgumentList) {
            $processParams['ArgumentList'] = $ArgumentList
        }

        $process = if ($script:InstallerTemporaryFolder) {
            # Given to the child alone: parallel installations share the environment of this process
            $startInfo = [System.Diagnostics.ProcessStartInfo]::new($FilePath, ($ArgumentList -join ' '))
            $startInfo.UseShellExecute = $false
            $startInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
            $startInfo.EnvironmentVariables['TEMP'] = $script:InstallerTemporaryFolder
            $startInfo.EnvironmentVariables['TMP'] = $script:InstallerTemporaryFolder
            [System.Diagnostics.Process]::Start($startInfo)
        } else {
            Start-Process @processParams
        }
        # Asked for at once: without it, Windows PowerShell gives no exit code
        if ($process -is [System.Diagnostics.Process]) { $null = $process.Handle }

        # Wait for process with timeout
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            Write-Status -Message (Get-LogString -Key 'download.process_timeout' -Parameters @{ Seconds = $TimeoutSeconds }) -Level 'Warning'

            # Graceful termination: Try CloseMainWindow first
            $gracefulClosed = $false
            try {
                if ($process.CloseMainWindow()) {
                    # Wait a moment for the graceful close
                    $gracefulClosed = $process.WaitForExit($script:InstallerCloseWaitMilliseconds)
                    if ($gracefulClosed) {
                        Write-Status -Message (Get-LogString -Key 'install.method.process.graceful_terminated') -Level 'Info'
                    }
                }
            } catch {
                Write-Status -Message (Get-LogString -Key 'install.method.process.close_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
            }

            # Forceful termination if graceful failed, with everything that the installer started
            if (-not $gracefulClosed) {
                Write-Status -Message (Get-LogString -Key 'install.method.process.force_kill') -Level 'Warning'
                $stopped = $false
                try {
                    $stopped = Stop-ProcessTree -Process $process
                    # The caller removes the file of the installer next
                    $null = $process.WaitForExit($script:InstallerEndWaitMilliseconds)
                } catch {
                    # Not rethrown: only a time limit keeps the caller from starting a second copy
                    Write-Verbose "Process $($process.Id) was not stopped: $($_.Exception.Message)"
                }
                if (-not $stopped) {
                    Write-Status -Message (Get-LogString -Key 'install.method.process.not_stopped' -Parameters @{ Program = [System.IO.Path]::GetFileName($FilePath); Id = $process.Id }) -Level 'Warning'
                }
            }

            throw [System.TimeoutException]::new((Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $TimeoutSeconds }))
        }

        # A program that ends before its handle is read has no exit code in Windows PowerShell
        $process.Refresh()

        $exitCode = $process.ExitCode
        if ($null -eq $exitCode) {
            Write-Status -Message (Get-LogString -Key 'install.method.process.exit_code_unknown' -Parameters @{ Program = [System.IO.Path]::GetFileName($FilePath) }) -Level 'Warning'
            $exitCode = -1
        }

        if ($PassThru) {
            # Create a wrapper object with guaranteed ExitCode
            return [PSCustomObject]@{
                ExitCode = $exitCode
                Id = $process.Id
                HasExited = $process.HasExited
            }
        }

        return $exitCode
    } catch {
        Write-Status -Message (Get-LogString -Key 'download.process_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        throw
    }
}

function ConvertTo-NormalizedPublisherName {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }

    $normalized = $Value.Trim()
    if ($normalized -match '^\s*(CN|O|OU)\s*=\s*(.+?)\s*$') {
        $normalized = $Matches[2]
    }

    $normalized = $normalized.Trim().Trim('"')
    $normalized = $normalized -replace '\\,', ','
    $normalized = $normalized -replace '\\"', '"'
    $normalized = $normalized -replace '\\\\', '\'
    $normalized = $normalized -replace '\s+', ' '

    return $normalized.Trim().ToLowerInvariant()
}

function ConvertTo-PublisherExpectation {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$ExpectedPublisher
    )

    $attribute = $null
    $value = $ExpectedPublisher

    if ($ExpectedPublisher -match '^\s*(CN|O|OU)\s*=\s*(.+?)\s*$') {
        $attribute = $Matches[1].ToUpperInvariant()
        $value = $Matches[2]
    }

    return @{
        Attribute = $attribute
        NormalizedValue = ConvertTo-NormalizedPublisherName -Value $value
    }
}

function Get-CertificateSubjectPublisherValues {
    [CmdletBinding()]
    [OutputType([array])]
    param(
        [AllowNull()]
        [string]$Subject
    )

    if ([string]::IsNullOrWhiteSpace($Subject)) {
        return @()
    }

    $values = @()
    $subjectParts = [regex]::Split($Subject, '(?<!\\),')
    foreach ($part in $subjectParts) {
        if ($part -match '^\s*([A-Za-z][A-Za-z0-9]*)\s*=\s*(.*?)\s*$') {
            $attribute = $Matches[1].ToUpperInvariant()
            if ($attribute -notin @('CN', 'O', 'OU')) {
                continue
            }

            $rawValue = $Matches[2].Trim().Trim('"')
            $rawValue = $rawValue -replace '\\,', ','
            $rawValue = $rawValue -replace '\\"', '"'
            $rawValue = $rawValue -replace '\\\\', '\'

            $values += [PSCustomObject]@{
                Attribute = $attribute
                Value = $rawValue
                NormalizedValue = ConvertTo-NormalizedPublisherName -Value $rawValue
            }
        }
    }

    return $values
}

function Test-InstallerSignature {
    <#
    .SYNOPSIS
        Validates an installer Authenticode signature against an expected publisher.
    .DESCRIPTION
        Fails closed for missing, invalid, mismatched, or unreadable signatures.
        Publisher matching is exact against certificate subject CN/O/OU values.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [string]$ExpectedPublisher
    )

    try {
        $signature = Get-AuthenticodeSignature -FilePath $FilePath
    } catch {
        Write-Status -Message (Get-LogString -Key 'download.signature.error' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        return $false
    }

    if ($signature.Status -ne 'Valid') {
        Write-Status -Message (Get-LogString -Key 'download.signature.invalid' -Parameters @{ Status = $signature.Status }) -Level 'Error'
        return $false
    }

    $subject = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { $null }
    $expectation = ConvertTo-PublisherExpectation -ExpectedPublisher $ExpectedPublisher
    $subjectPublisherValues = @(Get-CertificateSubjectPublisherValues -Subject $subject)

    $publisherMatches = @(
        $subjectPublisherValues | Where-Object {
            $_.NormalizedValue -eq $expectation.NormalizedValue -and
            (-not $expectation.Attribute -or $_.Attribute -eq $expectation.Attribute)
        }
    )

    if ($publisherMatches.Count -gt 0) {
        Write-Status -Message (Get-LogString -Key 'download.signature.valid' -Parameters @{ Publisher = $ExpectedPublisher }) -Level 'Success'
        return $true
    }

    if ($subjectPublisherValues.Count -eq 0 -and (ConvertTo-NormalizedPublisherName -Value $subject) -eq $expectation.NormalizedValue) {
        Write-Status -Message (Get-LogString -Key 'download.signature.valid' -Parameters @{ Publisher = $ExpectedPublisher }) -Level 'Success'
        return $true
    }

    Write-Status -Message (Get-LogString -Key 'download.signature.publisher_mismatch' -Parameters @{ Expected = $ExpectedPublisher; Got = $subject }) -Level 'Error'
    return $false
}

function Get-DownloadSilenceParameter {
    <#
    .SYNOPSIS
        Returns the Invoke-WebRequest parameters that give a silent download up.
    .PARAMETER TimeoutSeconds
        The time budget of the download. The wait for an answer never exceeds it.
    .OUTPUTS
        [hashtable] Parameters to splat on Invoke-WebRequest.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [int]$TimeoutSeconds
    )

    # Here -TimeoutSec bounds only the wait for the answer to start, not a body that keeps coming.
    $parameters = @{ TimeoutSec = [Math]::Min($TimeoutSeconds, $script:DownloadSilenceTimeoutSeconds) }
    # It does not end a body that stops halfway. PowerShell before 7.4 lacks the parameter that does.
    if ((Get-Command -Name Invoke-WebRequest).Parameters.ContainsKey('OperationTimeoutSeconds')) {
        $parameters['OperationTimeoutSeconds'] = $script:DownloadSilenceTimeoutSeconds
    }
    return $parameters
}

function Invoke-FileDownloadWithProgress {
    <#
    .SYNOPSIS
        Downloads file with progress reporting, streaming, and optional checksum validation.
    .DESCRIPTION
        Performs an HTTP download using streaming to minimize memory usage, with
        periodic progress logging. Supports an optional SHA256 checksum parameter
        to verify file integrity after download. Automatically cleans up partial
        downloads on failure.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Url,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$OutputPath,

        [Parameter()]
        [ValidateRange(1, 7200)]
        [int]$TimeoutSeconds = 1800,  # 30 minutes for large files

        [Parameter()]
        [string]$ExpectedSHA256 = $null  # Optional SHA256 checksum for validation
    )

    # Security: Validate URL format before any processing
    # Block command injection characters that could be dangerous in URLs passed to external tools
    # Note: '&' is allowed as it's a valid query string separator in URLs
    $dangerousChars = @(';', '|', '`', '$', '(', ')', '<', '>', '"', "'", "`n", "`r", [char]0)
    foreach ($char in $dangerousChars) {
        if ($Url.Contains($char)) {
            Write-Status -Message (Get-LogString -Key 'security.download.dangerous_character' -Parameters @{ Character = $char }) -Level 'Error'
            return $false
        }
    }

    # Validate URL structure
    try {
        $uri = [System.Uri]$Url
        if ($uri.Scheme -notin @('http', 'https')) {
            Write-Status -Message (Get-LogString -Key 'security.download.invalid_scheme' -Parameters @{ Scheme = $uri.Scheme }) -Level 'Error'
            return $false
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'security.download.malformed_url' -Parameters @{ Url = $Url }) -Level 'Error'
        return $false
    }

    # Ensure TLS 1.2 is enabled (required by many modern servers)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $downloadSuccess = $false

    # Method 1: Try Invoke-WebRequest (modern, secure, better redirect handling)
    try {
        Write-Output "[INFO] $(Get-LogString -Key 'download.method.invoke_webrequest')"
        Write-Status -Message (Get-LogString -Key 'download.method.invoke_webrequest') -Level 'Verbose'

        # Disable progress bar for faster download
        $ProgressPreference = 'SilentlyContinue'

        # Use browser-like headers to avoid blocks
        $headers = @{
            'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
            'Accept' = 'text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8'
            'Accept-Language' = 'en-US,en;q=0.5'
        }

        $silenceParameters = Get-DownloadSilenceParameter -TimeoutSeconds $TimeoutSeconds

        $response = Invoke-WebRequest -Uri $Url -OutFile $OutputPath -Headers $headers -UseBasicParsing -ErrorAction Stop -PassThru @silenceParameters

        if ($response.StatusCode -ge 400) {
            Write-Output "[WARNING] $(Get-LogString -Key 'download.method.http_error' -Parameters @{ StatusCode = $response.StatusCode })"
            Write-Status -Message (Get-LogString -Key 'download.method.http_error' -Parameters @{ StatusCode = $response.StatusCode }) -Level 'Warning'
            if (Test-Path -Path $OutputPath) {
                Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
            }
        }
        elseif ((Test-Path -Path $OutputPath) -and (Get-Item -Path $OutputPath).Length -gt 0) {
            $downloadSuccess = $true
            Write-Output "[SUCCESS] $(Get-LogString -Key 'download.method.completed')"
            Write-Status -Message (Get-LogString -Key 'download.method.completed') -Level 'Verbose'
        }
        else {
            Write-Output "[WARNING] $(Get-LogString -Key 'download.method.empty_or_missing')"
        }
    } catch {
        Write-Output "[WARNING] $(Get-LogString -Key 'download.method.webrequest_failed_curl')"
        Write-Status -Message (Get-LogString -Key 'download.method.webrequest_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
        # Clean up any partial file
        if (Test-Path -Path $OutputPath) {
            Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
        }
    }

    # Method 2: Try curl.exe (built into Windows 10/11, handles redirects well)
    if (-not $downloadSuccess) {
        if (Test-Path -Path $OutputPath) {
            Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
        }
        try {
            $curlPath = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'curl.exe')
            if (Test-Path $curlPath) {
                Write-Output "[INFO] $(Get-LogString -Key 'download.method.curl')"
                Write-Status -Message (Get-LogString -Key 'download.method.curl') -Level 'Verbose'
                # Security: Use Start-Process with ArgumentList array to prevent command injection
                # Each argument is passed separately, preventing shell interpretation
                # Build curl arguments - User-Agent must be quoted due to spaces
                $userAgent = '"Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0.0.0"'
                $curlArgs = @(
                    # First, or ignored: the user's .curlrc could name files to write as administrator
                    '-q'
                    '-L'                          # Follow redirects
                    '-o', "`"$OutputPath`""       # Output file (quoted for paths with spaces)
                    '-A', $userAgent              # User agent (pre-quoted)
                    '--connect-timeout', $script:CurlConnectTimeoutSeconds.ToString()     # Connection timeout
                    '--max-time', $TimeoutSeconds.ToString()  # Max total time
                    '--speed-limit', $script:CurlSilenceSpeedBytesPerSecond.ToString()  # Give up on silence
                    '--speed-time', $script:DownloadSilenceTimeoutSeconds.ToString()
                    '--fail'                      # Fail on HTTP errors
                    '--silent'                    # Silent mode
                    '--show-error'                # But show errors
                    "`"$Url`""                    # The URL (quoted for special characters)
                )
                $curlProcess = Start-Process -FilePath $curlPath -ArgumentList $curlArgs -NoNewWindow -Wait -PassThru
                if ($curlProcess.ExitCode -eq 0 -and (Test-Path -Path $OutputPath) -and (Get-Item -Path $OutputPath).Length -gt 0) {
                    $downloadSuccess = $true
                    Write-Output "[SUCCESS] $(Get-LogString -Key 'download.method.completed')"
                } else {
                    Write-Output "[WARNING] $(Get-LogString -Key 'download.method.curl_exit_code' -Parameters @{ ExitCode = $curlProcess.ExitCode })"
                }
            }
        } catch {
            Write-Output "[WARNING] $(Get-LogString -Key 'download.method.curl_failed' -Parameters @{ Error = $_.Exception.Message })"
            Write-Status -Message (Get-LogString -Key 'download.method.curl_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
        }
    }

    # Method 4: Last resort - Start-BitsTransfer (BITS service)
    if (-not $downloadSuccess) {
        if (Test-Path -Path $OutputPath) {
            Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
        }
        try {
            Write-Output "[INFO] $(Get-LogString -Key 'download.method.bits')"
            Write-Status -Message (Get-LogString -Key 'download.method.bits') -Level 'Verbose'
            Start-BitsTransfer -Source $Url -Destination $OutputPath -MaxDownloadTime $TimeoutSeconds -RetryInterval $script:BitsRetryIntervalSeconds -RetryTimeout $script:DownloadSilenceTimeoutSeconds -ErrorAction Stop
            if ((Test-Path -Path $OutputPath) -and (Get-Item -Path $OutputPath).Length -gt 0) {
                $downloadSuccess = $true
                Write-Output "[SUCCESS] $(Get-LogString -Key 'download.method.completed')"
            }
        } catch {
            Write-Output "[ERROR] $(Get-LogString -Key 'download.method.bits_failed')"
            Write-Status -Message (Get-LogString -Key 'download.method.bits_failed_detail' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
        }
    }

    if (-not $downloadSuccess) {
        Write-Output "[ERROR] $(Get-LogString -Key 'download.method.all_exhausted')"
        Write-Status -Message (Get-LogString -Key 'download.method.all_exhausted') -Level 'Error'
        return $false
    }

    # Verify file exists and has content
    if (-not (Test-Path -Path $OutputPath)) {
        Write-Status -Message (Get-LogString -Key 'download.file_not_found') -Level 'Error'
        return $false
    }

    $fileSize = (Get-Item -Path $OutputPath).Length
    if ($fileSize -eq 0) {
        Write-Status -Message (Get-LogString -Key 'download.download_failed' -Parameters @{ Error = 'Downloaded file is empty' }) -Level 'Error'
        Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
        return $false
    }

    Write-Status -Message (Get-LogString -Key 'download.method.completed_size' -Parameters @{ Size = $fileSize }) -Level 'Verbose'

    # SHA256 checksum validation via the shared enforcement helper
    # (DownloadValidation\Assert-FileChecksum), so the comparison rule cannot drift
    # between the sequential and parallel installation paths.
    if ($ExpectedSHA256) {
        Write-Status -Message (Get-LogString -Key 'download.validating_checksum') -Level 'Verbose'

        if (-not (Assert-FileChecksum -Path $OutputPath -ExpectedSHA256 $ExpectedSHA256)) {
            $fileHash = (Get-FileHash -Path $OutputPath -Algorithm SHA256).Hash
            Write-Status -Message (Get-LogString -Key 'download.checksum_failed' -Parameters @{ Expected = $ExpectedSHA256; Got = $fileHash }) -Level 'Error'
            Write-Status -Message (Get-LogString -Key 'download.removing_corrupted') -Level 'Warning'
            Remove-Item -Path $OutputPath -Force -ErrorAction SilentlyContinue
            return $false
        }

        Write-Status -Message (Get-LogString -Key 'download.checksum_passed' -Parameters @{ Hash = $ExpectedSHA256 }) -Level 'Success'
    }

    return $true
}

# Note: Format-FileSize is provided by Core.psm1 (imported above)
# This module uses the centralized version that supports TB formatting

# === PACKAGE MANAGER INSTALLATION METHODS ===

function Get-ChocolateyInstalledVersion {
    <#
    .SYNOPSIS
        Returns the version Chocolatey has installed locally, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageName,

        [Parameter(Mandatory)]
        [int]$TimeoutSeconds,

        # The judged choco
        [Parameter(Mandatory)]
        [string]$Program
    )

    try {
        $listArguments = @(Get-ChocolateyListArguments -PackageName $PackageName -Exact)
        $list = Invoke-NativeCommandUtf8 -FilePath $Program -ArgumentList $listArguments -TimeoutSeconds $TimeoutSeconds
        $packageLine = '(?im)^\s*' + [regex]::Escape($PackageName) + '[\s|]+(\d[^\s|]*)'
        if ($list.Output -match $packageLine) {
            return $Matches[1]
        }
    } catch {
        Write-Verbose "Chocolatey local list failed for $PackageName : $($_.Exception.Message)"
    }
    return $null
}

# winget prints the versions below a rule of dashes, the latest first. A shorter run is its spinner
$script:WingetRulePattern = '^\s*-{3,}\s*$'
$script:WingetVersionPattern = '^[A-Za-z0-9][A-Za-z0-9._+ -]*$'

function Get-WinGetQuerySeconds {
    <#
    .SYNOPSIS
        Returns the time a query of winget gets: its own limit, within what is left.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [object]$WinGet,

        [Parameter(Mandatory)]
        [datetime]$Deadline
    )

    $left = Get-SecondsLeft -Deadline $Deadline
    if ($WinGet.QueryTimeoutSeconds -le 0) { return $left }
    return [Math]::Min($WinGet.QueryTimeoutSeconds, $left)
}

function Get-WingetLatestVersion {
    <#
    .SYNOPSIS
        Asks winget for the latest version of a package.
    .DESCRIPTION
        An installation for all accounts names its version: without one, winget takes an older
        version that has a machine installer and says nothing about it.
    .OUTPUTS
        [pscustomobject] Version is empty when winget did not give it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$WinGet,

        [Parameter(Mandatory)]
        [string]$PackageId,

        [Parameter(Mandatory)]
        [datetime]$Deadline
    )

    $seconds = Get-WinGetQuerySeconds -WinGet $WinGet -Deadline $Deadline
    $showArguments = @('show', '--id', $PackageId, '--exact', '--source', 'winget', '--versions', '--accept-source-agreements')
    $response = Invoke-NativeCommandUtf8 -FilePath $WinGet.Program -ArgumentList $showArguments -TimeoutSeconds $seconds
    $answer = [pscustomobject]@{
        Version  = $null
        ExitCode = $response.ExitCode
        TimedOut = (Test-NativeCommandTimedOut -Response $response)
        Seconds  = $seconds
    }
    if ($answer.TimedOut -or $answer.ExitCode -ne 0) { return $answer }

    $lines = @([string]$response.Output -split '\r\n|\n|\r')
    for ($index = 0; $index -lt $lines.Count - 1; $index++) {
        if ($lines[$index] -notmatch $script:WingetRulePattern) { continue }
        $version = $lines[$index + 1].Trim()
        if ($version -match $script:WingetVersionPattern) { $answer.Version = $version }
        break
    }
    return $answer
}

function Get-WingetInstalledVersion {
    <#
    .SYNOPSIS
        Returns the installed version winget lists right after the exact package id, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageId,

        # The answer of Get-RunnableWinGet
        [Parameter(Mandatory)]
        [object]$WinGet,

        [Parameter(Mandatory)]
        [datetime]$Deadline
    )

    $seconds = Get-WinGetQuerySeconds -WinGet $WinGet -Deadline $Deadline
    $listArguments = @('list', '--id', $PackageId, '--exact', '--accept-source-agreements') + $WinGet.ScopeArguments
    $list = Invoke-NativeCommandUtf8 -FilePath $WinGet.Program -ArgumentList $listArguments -TimeoutSeconds $seconds
    if ($WinGet.MachineScope -and (Test-NativeCommandTimedOut -Response $list)) {
        # A query cut to the time left of one application says nothing about winget itself
        if ($seconds -ge $WinGet.QueryTimeoutSeconds) { Stop-WinGetUse -Seconds $seconds }
        return $null
    }
    # The display name may contain digits, so only the column after the id is read.
    if ($list.Output -match ('(?im)\s' + [regex]::Escape($PackageId) + '\s+(\S+)')) {
        return $Matches[1]
    }
    return $null
}

function Install-ViaWinget {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageId,

        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._+-]*$')]
        [string]$Version,

        [Parameter()]
        [switch]$Silent,

        [Parameter()]
        [switch]$ForceHashMismatch,

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2,

        # Forced reinstall: an installed copy must not turn the call into a no-op.
        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome

    $winget = Get-RunnableWinGet
    if (-not $winget.Program) {
        if ($winget.Refusal) {
            Write-InstallFailure -Message $winget.Refusal
        } elseif ($winget.MachineScope) {
            Write-InstallFailure -Message (Get-LogString -Key 'install.method.winget_absent_for_system' -DefaultValue 'WinGet is not on this PC for the SYSTEM account. App Installer arrives after the first sign-in to Windows, or from the Microsoft Store.')
        } else {
            Write-Status -Message (Get-LogString -Key 'install.method.winget_unavailable') -Level 'Verbose'
        }
        return $false
    }

    # Silent installation by default (unless explicitly set to $false)
    $isSilent = -not $PSBoundParameters.ContainsKey('Silent') -or $Silent.IsPresent

    $arguments = @(
        'install',
        '--id', $PackageId,
        '--source', 'winget',
        '--accept-package-agreements',
        '--accept-source-agreements'
    )
    # Installing must never silently upgrade a copy that is already there.
    if (-not $Force) { $arguments += '--no-upgrade' }

    if ($Version) { $arguments += @('--exact', '--version', $Version) }
    # For all accounts: the package by its exact id, and always a version, read below if not given
    if ($winget.MachineScope) {
        if (-not $Version) { $arguments += '--exact' }
        $arguments += $winget.ScopeArguments
    }
    $versionNeeded = $winget.MachineScope -and -not $Version
    if ($isSilent) {
        $arguments += '--silent'
    }

    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

    # Retry logic with exponential backoff
    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        try {
            if ($attempt -eq 1) {
                Write-Output "[INFO] $(Get-LogString -Key 'install.method.winget' -Parameters @{ PackageId = $PackageId })"
                Write-Status -Message (Get-LogString -Key 'install.method.winget' -Parameters @{ PackageId = $PackageId }) -Level 'Info'
            } else {
                Write-Output "[INFO] $(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }) - Winget: $PackageId"
                Write-Status -Message "$(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }) - Winget: $PackageId" -Level 'Info'
            }

            if ($versionNeeded) {
                $latest = Get-WingetLatestVersion -WinGet $winget -PackageId $PackageId -Deadline $deadline
                if ($latest.TimedOut) {
                    if ($latest.Seconds -ge $winget.QueryTimeoutSeconds) { Stop-WinGetUse -Seconds $latest.Seconds }
                    Write-InstallFailure -ExitCode $latest.ExitCode -Message (Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $latest.Seconds })
                    return $false
                }
                if ($script:WingetTransientExitCodes -contains $latest.ExitCode) {
                    if ($attempt -lt $MaxRetries) {
                        $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)  # Exponential backoff
                        $transientMsg = Get-LogString -Key 'install.method.transient_error' -Parameters @{ ExitCode = $latest.ExitCode; Delay = $delay }
                        Write-Output "[WARNING] $transientMsg"
                        Write-Status -Message $transientMsg -Level 'Warning'
                        Start-Sleep -Seconds $delay
                        continue
                    }
                    Write-InstallFailure -ExitCode $latest.ExitCode -Message (Get-LogString -Key 'install.method.winget_failed_attempts' -Parameters @{ Attempts = $MaxRetries; ExitCode = $latest.ExitCode })
                    return $false
                }
                if (-not $latest.Version) {
                    Write-InstallFailure -ExitCode $latest.ExitCode -Message (Get-LogString -Key 'install.method.winget_latest_unknown' -DefaultValue 'WinGet did not give the latest version of {PackageId} (exit code: {ExitCode})' -Parameters @{ PackageId = $PackageId; ExitCode = $latest.ExitCode })
                    return $false
                }
                # Not a locked version: it takes no part in the comparisons below
                $arguments += @('--version', $latest.Version)
                $versionNeeded = $false
            }

            # The exit code decides: winget output is localized.
            $wingetResult = Invoke-WhenInstallerIdle -BusyExitCodes $script:WingetBusyExitCodes -RetryDeadline $deadline -Command {
                Invoke-NativeCommandUtf8 -FilePath $winget.Program -ArgumentList $arguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            $exitCode = $wingetResult.ExitCode
            $attemptInfo = if ($attempt -gt 1) { " ($(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }))" } else { "" }

            if (Test-NativeCommandTimedOut -Response $wingetResult) {
                Write-InstallFailure -ExitCode $exitCode -StopSequence -Message (Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $TimeoutSeconds })
                return $false
            }

            $restartRequired = $script:WingetRestartExitCodes -contains $exitCode
            $alreadyInstalled = $script:WingetAlreadyInstalledExitCodes -contains $exitCode
            if ($exitCode -eq 0 -or $restartRequired -or $alreadyInstalled) {
                Save-InstallOutcome -ExitCode $exitCode -RestartRequired:$restartRequired -AlreadyInstalled:$alreadyInstalled
                $observedVersion = Get-InstalledAppVersion -WingetId $PackageId
                # A source lock is only met by the locked version itself.
                if ($alreadyInstalled -and $Version) {
                    $observedVersion = Get-WingetInstalledVersion -PackageId $PackageId -WinGet $winget -Deadline $deadline
                }
                if ($alreadyInstalled -and $Version -and $observedVersion -cne $Version) {
                    Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.locked_version_mismatch' -Parameters @{ PackageId = $PackageId; Required = $Version; Installed = $(if ($observedVersion) { $observedVersion } else { '?' }) })
                    return $false
                }
                $versionInfo = if ($observedVersion) { " v$observedVersion" } else { "" }
                $messageKey = if ($alreadyInstalled) { 'install.method.winget_already_installed' } else { 'install.method.winget_success' }
                $successMsg = Get-LogString -Key $messageKey -Parameters @{ PackageId = $PackageId; Version = $versionInfo; Attempt = $attemptInfo }
                Write-Output "[SUCCESS] $successMsg"
                Write-Status -Message $successMsg -Level 'Success'
                if ($restartRequired) {
                    Write-Status -Message (Get-LogString -Key 'install.method.restart_required' -Parameters @{ PackageId = $PackageId }) -Level 'Warning'
                }
                return $true
            }

            if ($script:WingetBusyExitCodes -contains $exitCode) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.installer_busy')
                return $false
            }

            if ($exitCode -eq $script:WingetCodes.RebootRequiredForInstall) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.reboot_before_install' -Parameters @{ PackageId = $PackageId })
                return $false
            }

            if ($exitCode -eq $script:WingetCodes.InstallerHashMismatch) {
                $shouldForce = $ForceHashMismatch.IsPresent -or (Test-FeatureEnabled -FeatureName 'wingetForceOnHashMismatch')

                if ($shouldForce) {
                    # Retry with --force to bypass hash validation
                    $retryMsg = Get-LogString -Key 'install.method.winget_hash_mismatch_retrying_force' -Parameters @{ PackageId = $PackageId }
                    Write-Output "[WARNING] $retryMsg"
                    Write-Status -Message $retryMsg -Level 'Warning'

                    $forceArguments = $arguments + @('--force')
                    $forceResult = Invoke-WhenInstallerIdle -BusyExitCodes $script:WingetBusyExitCodes -RetryDeadline $deadline -Command {
                        Invoke-NativeCommandUtf8 -FilePath $winget.Program -ArgumentList $forceArguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
                    }
                    $forceExitCode = $forceResult.ExitCode
                    if (Test-NativeCommandTimedOut -Response $forceResult) {
                        Write-InstallFailure -ExitCode $forceExitCode -StopSequence -Message (Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $TimeoutSeconds })
                        return $false
                    }
                    $forceRestart = $script:WingetRestartExitCodes -contains $forceExitCode
                    $forceAlreadyInstalled = $script:WingetAlreadyInstalledExitCodes -contains $forceExitCode

                    if ($forceExitCode -eq 0 -or $forceRestart -or $forceAlreadyInstalled) {
                        Save-InstallOutcome -ExitCode $forceExitCode -RestartRequired:$forceRestart -AlreadyInstalled:$forceAlreadyInstalled
                        $observedVersion = Get-InstalledAppVersion -WingetId $PackageId
                        if ($forceAlreadyInstalled -and $Version) {
                            $observedVersion = Get-WingetInstalledVersion -PackageId $PackageId -WinGet $winget -Deadline $deadline
                        }
                        if ($forceAlreadyInstalled -and $Version -and $observedVersion -cne $Version) {
                            Write-InstallFailure -ExitCode $forceExitCode -Message (Get-LogString -Key 'install.method.locked_version_mismatch' -Parameters @{ PackageId = $PackageId; Required = $Version; Installed = $(if ($observedVersion) { $observedVersion } else { '?' }) })
                            return $false
                        }
                        $versionInfo = if ($observedVersion) { " v$observedVersion" } else { "" }
                        $forceSuccessMsg = Get-LogString -Key 'install.method.winget_force_success' -Parameters @{ PackageId = $PackageId; Version = $versionInfo }
                        Write-Output "[SUCCESS] $forceSuccessMsg"
                        Write-Status -Message $forceSuccessMsg -Level 'Success'
                        return $true
                    }

                    Write-InstallFailure -ExitCode $forceExitCode -Message (Get-LogString -Key 'install.method.winget_force_failed' -Parameters @{ PackageId = $PackageId; ExitCode = $forceExitCode })
                    return $false
                }

                # Default: fail fast without --force
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.winget_hash_mismatch' -Parameters @{ PackageId = $PackageId })
                return $false
            }

            if ($script:WingetTransientExitCodes -contains $exitCode) {
                if ($attempt -lt $MaxRetries) {
                    $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)  # Exponential backoff
                    $transientMsg = Get-LogString -Key 'install.method.transient_error' -Parameters @{ ExitCode = $exitCode; Delay = $delay }
                    Write-Output "[WARNING] $transientMsg"
                    Write-Status -Message $transientMsg -Level 'Warning'
                    Start-Sleep -Seconds $delay
                    continue
                }
                # Last attempt with transient error - don't verify (could detect old install), just fail
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.winget_failed_attempts' -Parameters @{ Attempts = $MaxRetries; ExitCode = $exitCode })
                return $false
            }

            if ($script:WingetFinalFailureExitCodes -contains $exitCode) {
                $reason = if ($winget.MachineScope -and $exitCode -eq $script:WingetCodes.NoApplicableInstaller) {
                    Get-LogString -Key 'install.method.winget_no_machine_installer' -DefaultValue 'WinGet has no installer of {PackageId} for all the users of this PC' -Parameters @{ PackageId = $PackageId }
                } elseif ($winget.MachineScope -and $exitCode -eq $script:WingetCodes.ArchiveExtractFailed) {
                    Get-LogString -Key 'install.method.winget_archive_as_system' -DefaultValue 'WinGet could not extract the archive of {PackageId}; it cannot extract ZIP packages for the SYSTEM account. Install it from the application or the command line' -Parameters @{ PackageId = $PackageId }
                } else {
                    Get-LogString -Key 'install.method.winget_failed' -Parameters @{ ExitCode = $exitCode }
                }
                Write-InstallFailure -ExitCode $exitCode -Message $reason
                return $false
            }

            # A forced reinstall that failed leaves the old copy listed: that proves nothing.
            if ($Force) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.winget_failed' -Parameters @{ ExitCode = $exitCode })
                return $false
            }

            # Post-install verification: Check if package is actually installed despite non-zero exit code
            # This handles cases where winget returns unexpected exit codes but installation succeeded
            Write-Output "[INFO] $(Get-LogString -Key 'install.method.verifying')"
            $verify = @{
                FilePath     = $winget.Program
                ArgumentList = @('list', '--id', $PackageId, '--exact', '--source', 'winget', '--accept-source-agreements') + $winget.ScopeArguments
            }
            if ($winget.MachineScope) { $verify.TimeoutSeconds = Get-WinGetQuerySeconds -WinGet $winget -Deadline $deadline }
            $verifyCommand = Invoke-NativeCommandUtf8 @verify
            if ($winget.MachineScope -and (Test-NativeCommandTimedOut -Response $verifyCommand) -and
                $verify.TimeoutSeconds -ge $winget.QueryTimeoutSeconds) {
                Stop-WinGetUse -Seconds $verify.TimeoutSeconds
            }
            $verifyResult = $verifyCommand.Output
            if ($verifyResult -match [regex]::Escape($PackageId) -and $verifyResult -notmatch "No installed package") {
                Save-InstallOutcome -ExitCode $exitCode
                $observedVersion = Get-InstalledAppVersion -WingetId $PackageId
                $versionInfo = if ($observedVersion) { " v$observedVersion" } else { "" }
                $verifiedMsg = Get-LogString -Key 'install.method.winget_verified' -Parameters @{ PackageId = $PackageId; Version = $versionInfo; Attempt = $attemptInfo }
                Write-Output "[SUCCESS] $verifiedMsg"
                Write-Status -Message $verifiedMsg -Level 'Success'
                return $true
            }

            Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.winget_failed' -Parameters @{ ExitCode = $exitCode })
            return $false

        } catch {
            if ($attempt -lt $MaxRetries) {
                $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)  # Exponential backoff
                $retryMsg = Get-LogString -Key 'install.method.winget_error_retry' -Parameters @{ Error = $_.Exception.Message; Delay = $delay }
                Write-Output "[WARNING] $retryMsg"
                Write-Status -Message $retryMsg -Level 'Warning'
                Start-Sleep -Seconds $delay
                continue
            } else {
                $wingetErrorMsg = Get-LogString -Key 'install.method.winget_error_final' -Parameters @{ Attempts = $MaxRetries; Error = $_.Exception.Message }
                Write-Output "[ERROR] $wingetErrorMsg"
                Write-Status -Message $wingetErrorMsg -Level 'Verbose'
                return $false
            }
        }
    }

    return $false
}

function Install-ViaChocolatey {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageName,

        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._+-]*$')]
        [string]$Version,

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2,

        # Forced reinstall: Chocolatey does nothing for a present package without --force.
        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome

    if (-not (Test-CommandExists -Name 'choco')) {
        Write-Status -Message (Get-LogString -Key 'install.method.choco_unavailable') -Level 'Verbose'
        return $false
    }

    $choco = Get-RunnableChocolatey
    if ($choco.Refusal) {
        Write-InstallFailure -Message $choco.Refusal
        return $false
    }
    if (-not $choco.Program) {
        Write-Status -Message (Get-LogString -Key 'install.method.choco_unavailable') -Level 'Verbose'
        return $false
    }

    $arguments = @(
        'install', $PackageName,
        '-y',
        '--no-progress'
    )
    if ($Version) { $arguments += @('--version', $Version) }
    if ($Force) { $arguments += '--force' }

    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

    # A package Chocolatey already has was not installed by this run: rollback must not remove it.
    $wasPresent = [bool](Get-ChocolateyInstalledVersion -Program $choco.Program -PackageName $PackageName -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline))

    # Retry logic with exponential backoff
    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        try {
            if ($attempt -eq 1) {
                Write-Output "[INFO] $(Get-LogString -Key 'install.method.chocolatey' -Parameters @{ PackageId = $PackageName })"
                Write-Status -Message (Get-LogString -Key 'install.method.chocolatey' -Parameters @{ PackageId = $PackageName }) -Level 'Info'
            } else {
                Write-Output "[INFO] $(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }) - Chocolatey: $PackageName"
                Write-Status -Message "$(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }) - Chocolatey: $PackageName" -Level 'Info'
            }

            $chocoResult = Invoke-WhenInstallerIdle -BusyExitCodes $script:InstallerBusyExitCodes -RetryDeadline $deadline -Command {
                Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList $arguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            $exitCode = $chocoResult.ExitCode
            $attemptInfo = if ($attempt -gt 1) { " ($(Get-LogString -Key 'install.retry.attempt' -Parameters @{ Current = $attempt; Max = $MaxRetries }))" } else { "" }

            if (Test-NativeCommandTimedOut -Response $chocoResult) {
                Write-InstallFailure -ExitCode $exitCode -StopSequence -Message (Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $TimeoutSeconds })
                return $false
            }

            # 3010 and 1641 mean installed, restart pending.
            $restartRequired = $script:InstallerRestartExitCodes -contains $exitCode
            if ($exitCode -eq 0 -or $restartRequired) {
                Save-InstallOutcome -ExitCode $exitCode -RestartRequired:$restartRequired -AlreadyInstalled:$wasPresent
                $observedVersion = Get-InstalledAppVersion -ChocolateyId $PackageName
                if ($wasPresent -and $Version) {
                    $presentVersion = Get-ChocolateyInstalledVersion -Program $choco.Program -PackageName $PackageName -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
                    if ($presentVersion -cne $Version) {
                        Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.locked_version_mismatch' -Parameters @{ PackageId = $PackageName; Required = $Version; Installed = $(if ($presentVersion) { $presentVersion } else { '?' }) })
                        return $false
                    }
                }
                $versionInfo = if ($observedVersion) { " v$observedVersion" } else { "" }
                $successKey = if ($wasPresent -and -not $Force) { 'install.method.choco_already_installed' } else { 'install.method.choco_success' }
                $chocoSuccessMsg = Get-LogString -Key $successKey -Parameters @{ PackageName = $PackageName; Version = $versionInfo; Attempt = $attemptInfo }
                Write-Output "[SUCCESS] $chocoSuccessMsg"
                Write-Status -Message $chocoSuccessMsg -Level 'Success'
                if ($restartRequired) {
                    Write-Status -Message (Get-LogString -Key 'install.method.restart_required' -Parameters @{ PackageId = $PackageName }) -Level 'Warning'
                }
                return $true
            }

            if ($script:InstallerBusyExitCodes -contains $exitCode) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.installer_busy')
                return $false
            }

            # A package that was already listed cannot show that this run installed anything.
            if ($wasPresent) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.choco_failed' -Parameters @{ ExitCode = $exitCode })
                return $false
            }

            # Post-install verification: Check if package is actually installed despite non-zero exit code
            # Chocolatey may return non-zero codes even when installation succeeded
            Write-Output "[INFO] $(Get-LogString -Key 'install.method.verifying')"
            $listArguments = @(Get-ChocolateyListArguments -PackageName $PackageName -Exact)
            $chocoListResult = Invoke-NativeCommandUtf8 -FilePath $choco.Program -ArgumentList $listArguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            $chocoList = $chocoListResult.Output
            if ($chocoList -match [regex]::Escape($PackageName) -and $chocoList -notmatch "\b0 packages installed") {
                Save-InstallOutcome -ExitCode $exitCode
                $observedVersion = Get-InstalledAppVersion -ChocolateyId $PackageName
                $versionInfo = if ($observedVersion) { " v$observedVersion" } else { "" }
                $chocoVerifiedMsg = Get-LogString -Key 'install.method.choco_verified' -Parameters @{ PackageName = $PackageName; Version = $versionInfo; Attempt = $attemptInfo }
                Write-Output "[SUCCESS] $chocoVerifiedMsg"
                Write-Status -Message $chocoVerifiedMsg -Level 'Success'
                return $true
            }

            Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.choco_failed' -Parameters @{ ExitCode = $exitCode })
            return $false

        } catch {
            if ($attempt -lt $MaxRetries) {
                $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)  # Exponential backoff
                $chocoRetryMsg = Get-LogString -Key 'install.method.choco_error_retry' -Parameters @{ Error = $_.Exception.Message; Delay = $delay }
                Write-Output "[WARNING] $chocoRetryMsg"
                Write-Status -Message $chocoRetryMsg -Level 'Warning'
                Start-Sleep -Seconds $delay
                continue
            } else {
                $chocoErrorMsg = Get-LogString -Key 'install.method.choco_error_final' -Parameters @{ Attempts = $MaxRetries; Error = $_.Exception.Message }
                Write-Output "[ERROR] $chocoErrorMsg"
                Write-Status -Message $chocoErrorMsg -Level 'Verbose'
                return $false
            }
        }
    }

    return $false
}

function Install-ViaStore {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[a-zA-Z0-9._-]+$')]
        [string]$ProductId,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome

    # Check for Windows Sandbox - Store is unavailable
    if (Test-IsWindowsSandbox) {
        Write-Output "[WARNING] $(Get-LogString -Key 'install.method.store_unavailable_sandbox' -Parameters @{ ProductId = $ProductId })"
        Write-Status -Message (Get-LogString -Key 'install.method.store_unavailable_sandbox' -Parameters @{ ProductId = $ProductId }) -Level 'Warning'
        return $false
    }

    $winget = Get-RunnableWinGet
    if ($winget.MachineScope) {
        Write-InstallFailure -Message (Get-LogString -Key 'install.method.store_needs_account' -DefaultValue 'The Microsoft Store installs {ProductId} for one account; a deployment run by SYSTEM cannot use it' -Parameters @{ ProductId = $ProductId })
        return $false
    }

    try {
        Write-Output "[INFO] $(Get-LogString -Key 'install.method.store' -Parameters @{ AppName = $ProductId })"
        Write-Status -Message (Get-LogString -Key 'install.method.store' -Parameters @{ AppName = $ProductId }) -Level 'Info'

        if ($winget.Program) {
            $arguments = @(
                'install',
                '--id', $ProductId,
                '--source', 'msstore',
                '--accept-package-agreements',
                '--accept-source-agreements',
                '--silent'
            )
            # Installing must never silently upgrade a copy that is already there.
            if (-not $Force) { $arguments += '--no-upgrade' }

            # The exit code decides: winget output is localized.
            if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
            $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
            $storeResult = Invoke-WhenInstallerIdle -BusyExitCodes $script:WingetBusyExitCodes -RetryDeadline $deadline -Command {
                Invoke-NativeCommandUtf8 -FilePath $winget.Program -ArgumentList $arguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            $exitCode = $storeResult.ExitCode
            # A manual install from the Store window cannot help with a timed out command.
            if (Test-NativeCommandTimedOut -Response $storeResult) {
                Write-InstallFailure -ExitCode $exitCode -StopSequence -Message (Get-LogString -Key 'install.method.process.timed_out' -Parameters @{ Seconds = $TimeoutSeconds })
                return $false
            }
            $restartRequired = $script:WingetRestartExitCodes -contains $exitCode
            $alreadyInstalled = $script:WingetAlreadyInstalledExitCodes -contains $exitCode
            Save-InstallOutcome -ExitCode $exitCode -RestartRequired:$restartRequired -AlreadyInstalled:$alreadyInstalled

            if ($exitCode -eq 0 -or $restartRequired -or $alreadyInstalled) {
                $version = Get-InstalledAppVersion -WingetId $ProductId
                $versionInfo = if ($version) { " v$version" } else { "" }
                $storeSuccessMsg = if ($alreadyInstalled) {
                    Get-LogString -Key 'install.method.winget_already_installed' -Parameters @{ PackageId = $ProductId; Version = $versionInfo; Attempt = '' }
                } else {
                    Get-LogString -Key 'install.method.store_success' -Parameters @{ ProductId = $ProductId; Version = $versionInfo }
                }
                Write-Output "[SUCCESS] $storeSuccessMsg"
                Write-Status -Message $storeSuccessMsg -Level 'Success'
                if ($restartRequired) {
                    Write-Status -Message (Get-LogString -Key 'install.method.restart_required' -Parameters @{ PackageId = $ProductId }) -Level 'Warning'
                }
                return $true
            }

            # A manual install from the Store window cannot help with these.
            if ($script:WingetBusyExitCodes -contains $exitCode) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.installer_busy')
                return $false
            }
            if ($exitCode -eq $script:WingetCodes.RebootRequiredForInstall) {
                Write-InstallFailure -ExitCode $exitCode -Message (Get-LogString -Key 'install.method.reboot_before_install' -Parameters @{ PackageId = $ProductId })
                return $false
            }
        }

        Start-Process "ms-windows-store://pdp/?ProductId=$ProductId"
        Write-Output "[WARNING] $(Get-LogString -Key 'install.method.store_manual_required')"
        Write-Status -Message (Get-LogString -Key 'install.method.store_manual_required') -Level 'Warning'
        return $false

    } catch {
        $storeErrorMsg = Get-LogString -Key 'install.method.store_error' -Parameters @{ Error = $_.Exception.Message }
        Write-Output "[ERROR] $storeErrorMsg"
        Write-Status -Message $storeErrorMsg -Level 'Verbose'
        return $false
    }
}

# === DIRECT DOWNLOAD HELPER FUNCTIONS ===

function Install-MsiPackage {
    <#
    .SYNOPSIS
        Installs an MSI package silently.
    .DESCRIPTION
        Runs msiexec.exe with the /qn (quiet, no UI) and /norestart flags to
        perform a silent MSI installation. Uses Start-ProcessWithTimeout to
        enforce the given time limit and reports the exit code.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$InstallerPath,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome
    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    Write-Output "[INFO] $(Get-LogString -Key 'install.method.msi_installing')"
    $arguments = @('/i', "`"$InstallerPath`"", '/qn', '/norestart')
    try {
        $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:InstallerBusyExitCodes -RetryDeadline $deadline -Command {
            Start-ProcessWithTimeout -FilePath 'msiexec.exe' -ArgumentList $arguments -NoNewWindow -PassThru -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
        }
    } catch [System.TimeoutException] {
        Write-InstallFailure -StopSequence -Message $_.Exception.Message
        return $false
    }
    $succeeded = Test-InstallerExitCode -ExitCode $process.ExitCode
    if ($succeeded) {
        Write-Output "[SUCCESS] $(Get-LogString -Key 'install.method.msi_success')"
    } else {
        Write-Output "[WARNING] $(Get-LogString -Key 'install.method.msi_exit_code' -Parameters @{ ExitCode = $process.ExitCode })"
    }
    return $succeeded
}

function Install-ExePackage {
    <#
    .SYNOPSIS
        Installs an EXE package with custom or auto-detected silent switches.
    .DESCRIPTION
        Executes an EXE installer using either the provided custom arguments or,
        if none are specified, iterates through common silent switches (/S,
        /SILENT, /VERYSILENT, /quiet, /qn) until one succeeds. Returns $true
        on a zero exit code.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$InstallerPath,

        [Parameter()]
        [string]$CustomArguments = $null,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome
    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

    if ($CustomArguments) {
        Write-Output "[INFO] $(Get-LogString -Key 'install.method.exe_custom_args' -Parameters @{ Arguments = $CustomArguments })"
        Write-Status -Message (Get-LogString -Key 'install.method.exe_executing' -Parameters @{ Path = $InstallerPath; Arguments = $CustomArguments }) -Level 'Info'
        try {
            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:InstallerBusyExitCodes -RetryDeadline $deadline -Command {
                Start-ProcessWithTimeout -FilePath $InstallerPath -ArgumentList $CustomArguments -NoNewWindow -PassThru -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            Write-Status -Message (Get-LogString -Key 'install.method.exe_exit_code' -Parameters @{ ExitCode = $process.ExitCode }) -Level 'Info'
            $succeeded = Test-InstallerExitCode -ExitCode $process.ExitCode
            if ($succeeded) {
                Write-Output "[SUCCESS] $(Get-LogString -Key 'install.method.exe_success')"
            } else {
                Write-Output "[WARNING] $(Get-LogString -Key 'install.method.exe_exit_code' -Parameters @{ ExitCode = $process.ExitCode })"
                Write-Status -Message (Get-LogString -Key 'install.method.exe_nonzero_exit' -Parameters @{ ExitCode = $process.ExitCode }) -Level 'Warning'
            }
            return $succeeded
        } catch [System.TimeoutException] {
            Write-InstallFailure -StopSequence -Message $_.Exception.Message
            return $false
        } catch {
            $exeFailMsg = Get-LogString -Key 'install.method.exe_failed' -Parameters @{ Error = $_.Exception.Message }
            Write-Output "[ERROR] $exeFailMsg"
            Write-Status -Message $exeFailMsg -Level 'Error'
            return $false
        }
    }

    Write-Output "[INFO] $(Get-LogString -Key 'install.method.exe_trying_silent')"
    # Try common silent switches
    $silentSwitches = @('/S', '/SILENT', '/VERYSILENT', '/quiet', '/qn')
    foreach ($silentSwitch in $silentSwitches) {
        try {
            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:InstallerBusyExitCodes -RetryDeadline $deadline -Command {
                Start-ProcessWithTimeout -FilePath $InstallerPath -ArgumentList $silentSwitch -NoNewWindow -PassThru -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            if (Test-InstallerExitCode -ExitCode $process.ExitCode) {
                Write-Output "[SUCCESS] $(Get-LogString -Key 'install.method.exe_switch_success' -Parameters @{ Switch = $silentSwitch })"
                return $true
            }
            if ($script:InstallerBusyExitCodes -contains $process.ExitCode) {
                # Another switch cannot help while the installer service is taken.
                return $false
            }
        } catch [System.TimeoutException] {
            # The installer may still be running: another switch would start a second copy.
            Write-InstallFailure -StopSequence -Message $_.Exception.Message
            return $false
        } catch {
            continue
        }
    }

    Write-Output "[WARNING] $(Get-LogString -Key 'install.method.exe_no_silent_switch')"
    return $false
}

function Install-ZipPackage {
    <#
    .SYNOPSIS
        Extracts and installs a ZIP package (installer or portable).
    .DESCRIPTION
        Extracts the contents of a ZIP archive to a temporary directory using
        Zip Slip-safe extraction, then searches for a nested installer (MSI or
        EXE) to run. If no installer is found, treats the archive as a portable
        application and copies it to the detection path or Program Files.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$InstallerPath,

        [Parameter()]
        [string]$TempDir,

        [Parameter()]
        [string]$CustomArguments = $null,

        [Parameter()]
        [string]$DetectionPath = $null,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome
    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    Write-Status -Message (Get-LogString -Key 'install.method.zip_extracting') -Level 'Info'
    $extractPath = Join-Path $TempDir "extracted"

    # Use safe extraction with path traversal validation
    $extractResult = Expand-ArchiveSafe -Path $InstallerPath -DestinationPath $extractPath -AllowDangerousExtensions
    if (-not $extractResult) {
        Write-Status -Message (Get-LogString -Key 'install.method.zip_security_failed') -Level 'Error'
        return $false
    }

    # Check if ZIP contains an installer (setup.exe/install.exe)
    $setupExe = Get-ChildItem -Path $extractPath -Filter *.exe -Recurse |
        Where-Object { $_.Name -match 'setup|install' } |
        Select-Object -First 1

    if ($setupExe) {
        Write-Status -Message (Get-LogString -Key 'install.method.zip_executing_installer' -Parameters @{ FileName = $setupExe.Name }) -Level 'Info'
        try {
            $installerArguments = if ($CustomArguments) { $CustomArguments } else { '/S' }
            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:InstallerBusyExitCodes -RetryDeadline $deadline -Command {
                Start-ProcessWithTimeout -FilePath $setupExe.FullName -ArgumentList $installerArguments -NoNewWindow -PassThru -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline)
            }
            return (Test-InstallerExitCode -ExitCode $process.ExitCode)
        } catch [System.TimeoutException] {
            Write-InstallFailure -StopSequence -Message $_.Exception.Message
            return $false
        } catch {
            Write-Status -Message (Get-LogString -Key 'install.method.zip_installer_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
            return $false
        }
    }

    # ZIP contains portable tools - deploy to destination
    Write-Status -Message (Get-LogString -Key 'install.method.zip_deploying_portable') -Level 'Info'

    # Not the environment variable, which a user can set: this session writes there
    $programFiles = Get-ProgramFilesDirectory
    $destinationPath = $null
    if ($DetectionPath) {
        $trustedDetectionPath = $DetectionPath -replace '%ProgramFiles%', $programFiles.Replace('$', '$$')
        $expandedDetectionPath = [Environment]::ExpandEnvironmentVariables($trustedDetectionPath)
        $destinationPath = Split-Path $expandedDetectionPath -Parent
        Write-Status -Message (Get-LogString 'install.method.debug.direct_path_verbose' -Parameters @{ Path = $DetectionPath }) -Level 'Verbose'
    }

    if (-not $destinationPath) {
        $destinationPath = Join-Path $programFiles ([System.IO.Path]::GetFileNameWithoutExtension($InstallerPath))
    }

    Write-Status -Message (Get-LogString -Key 'install.method.zip_deploying_to' -Parameters @{ Path = $destinationPath }) -Level 'Info'

    if (-not (Test-Path $destinationPath)) {
        New-Item -Path $destinationPath -ItemType Directory -Force | Out-Null
    }

    $copySourcePath = $extractPath
    $topLevelItems = @(Get-ChildItem -Path $extractPath -Force)
    $topLevelDirectories = @($topLevelItems | Where-Object { $_.PSIsContainer })
    $topLevelFiles = @($topLevelItems | Where-Object { -not $_.PSIsContainer })

    if ($topLevelDirectories.Count -eq 1 -and $topLevelFiles.Count -eq 0) {
        $copySourcePath = $topLevelDirectories[0].FullName
    }

    Copy-Item -Path (Join-Path $copySourcePath '*') -Destination $destinationPath -Recurse -Force
    Write-Status -Message (Get-LogString -Key 'install.method.zip_deployed_success') -Level 'Success'
    return $true
}

function Install-ViaDirectDownload {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Url,

        [Parameter()]
        [ValidateSet('exe', 'msi', 'zip', 'auto')]
        [string]$InstallerType = 'auto',

        [Parameter()]
        [string]$CustomArguments = $null,

        [Parameter()]
        [string]$DetectionPath = $null,

        [Parameter()]
        [string]$ExpectedSHA256 = $null,  # Optional SHA256 checksum

        [Parameter()]
        [string]$ExpectedPublisher = $null,

        [Parameter()]
        [int]$TimeoutSeconds = 0
    )

    Clear-InstallOutcome
    if ($TimeoutSeconds -le 0) { $TimeoutSeconds = Get-InstallTimeBudget }
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    Write-Verbose (Get-LogString 'install.method.debug.attempting_direct' -Parameters @{ Url = $Url })
    Write-Verbose (Get-LogString 'install.method.debug.direct_custom_args_status' -Parameters @{ Arguments = $CustomArguments })

    $tempDir = $null
    try {
        # Validate URL before download
        if (-not (Test-ValidDownloadUrl -Url $Url)) {
            Write-Status -Message (Get-LogString 'install.method.direct_invalid_url' -Parameters @{ Url = $Url }) -Level 'Error'
            return $false
        }

        # Security: fail closed before downloading. The shared resolver owns the
        # decision (block / skip / validate); refuse here when no control and no
        # opt-out are present, rather than fetch a binary we could not validate.
        $validationMode = Resolve-DirectDownloadValidationMode -ExpectedSHA256 $ExpectedSHA256 -ExpectedPublisher $ExpectedPublisher
        if ($validationMode -eq 'None') {
            Write-Status -Message (Get-LogString 'download.validation.required') -Level 'Error'
            return $false
        }

        # Post-download mechanic: enforce a real checksum when present. SKIP_VALIDATION
        # is never forwarded to the hash compare.
        $hasChecksum = $ExpectedSHA256 -and ($ExpectedSHA256 -ne 'SKIP_VALIDATION')

        Write-Status -Message (Get-LogString 'install.method.direct_downloading' -Parameters @{ Url = $Url }) -Level 'Info'

        try {
            $tempDir = New-ProtectedStagingDirectory -FallbackRoot (Get-ShellFolder -FolderType 'Temp')
        } catch [System.UnauthorizedAccessException] {
            Write-InstallFailure -Message $_.Exception.Message
            return $false
        }
        Write-Verbose (Get-LogString 'install.method.debug.direct_path_verbose' -Parameters @{ Path = $tempDir })

        # Extract filename from URL, handling query parameters properly
        # URLs like: https://example.com/getInstaller?os=win&installer=Setup.exe
        $filename = $null
        Write-Verbose (Get-LogString 'install.method.debug.attempting_direct' -Parameters @{ Url = $Url })
        try {
            $uri = [System.Uri]::new($Url)
            Write-Verbose "URI parsed - Query: $($uri.Query)"

            # First try: parse query string for common filename parameters
            if ($uri.Query) {
                # Manual query string parsing (no dependency on System.Web)
                $queryString = $uri.Query.TrimStart('?')
                $queryPairs = $queryString -split '&'
                foreach ($pair in $queryPairs) {
                    $parts = $pair -split '=', 2
                    if ($parts.Count -eq 2) {
                        $paramName = [System.Uri]::UnescapeDataString($parts[0]).ToLower()
                        $paramValue = [System.Uri]::UnescapeDataString($parts[1])
                        if ($paramName -in @('installer', 'file', 'filename', 'name', 'download')) {
                            if ($paramValue -match '\.(exe|msi|zip)$') {
                                $filename = [System.IO.Path]::GetFileName($paramValue)
                                break
                            }
                        }
                    }
                }
            }

            # Second try: use the last path segment (without query string)
            if (-not $filename) {
                $pathSegment = $uri.Segments[-1]
                if ($pathSegment -and $pathSegment -match '\.(exe|msi|zip)$') {
                    $filename = $pathSegment
                }
            }
        } catch {
            # Fallback: simple string parsing - remove everything after ?
            $filename = ($Url -split '\?')[0]
            $filename = $filename.Substring($filename.LastIndexOf('/') + 1)
        }

        # Final fallback: generate a unique filename if extraction failed or contains invalid chars
        if ([string]::IsNullOrWhiteSpace($filename) -or $filename -notmatch '\.(exe|msi|zip)$' -or $filename -match '[?&=<>:"|*]') {
            $filename = "installer_$([guid]::NewGuid().ToString('N')).exe"
        }

        $installerPath = Join-Path -Path $tempDir -ChildPath $filename
        Write-Verbose (Get-LogString 'install.method.debug.installer_filename' -Parameters @{ Filename = $filename })
        Write-Verbose (Get-LogString 'install.method.debug.direct_path_verbose' -Parameters @{ Path = $installerPath })

        # Use streaming download with optional checksum validation
        $downloadParams = @{
            Url = $Url
            OutputPath = $installerPath
            # The download helper accepts at most two hours.
            TimeoutSeconds = [Math]::Min(7200, (Get-SecondsLeft -Deadline $deadline))
        }

        # SKIP_VALIDATION is an explicit opt-out: never forward it to the hash compare.
        if ($hasChecksum) {
            $downloadParams['ExpectedSHA256'] = $ExpectedSHA256
            Write-Verbose (Get-LogString 'install.method.direct_checksum_enabled')
            Write-Status -Message (Get-LogString 'install.method.direct_checksum_enabled') -Level 'Info'
        }

        Write-Host ('[STATUS] ' + (Get-LogString 'install.method.direct_downloading' -Parameters @{ Url = $Url }))
        # The helper emits log lines before its boolean: only that final boolean counts.
        $downloadOutput = @(Invoke-FileDownloadWithProgress @downloadParams)
        $downloadSuccess = $downloadOutput.Count -gt 0 -and $downloadOutput[-1] -is [bool] -and $downloadOutput[-1]

        if (-not $downloadSuccess -or -not (Test-Path -Path $installerPath)) {
            Write-Verbose (Get-LogString 'install.method.debug.direct_download_failed_verbose')
            Write-Status -Message (Get-LogString 'install.method.debug.direct_download_failed_verbose') -Level 'Error'
            return $false
        }

        $fileSize = Format-FileSize -Bytes (Get-Item $installerPath).Length
        Write-Verbose (Get-LogString 'install.method.debug.direct_downloaded_verbose' -Parameters @{ Size = $fileSize })
        Write-Status -Message (Get-LogString 'install.method.direct_downloaded' -Parameters @{ Size = $fileSize }) -Level 'Info'

        if ($ExpectedPublisher) {
            if (-not (Test-InstallerSignature -FilePath $installerPath -ExpectedPublisher $ExpectedPublisher)) {
                Remove-Item -Path $installerPath -Force -ErrorAction SilentlyContinue
                return $false
            }
        }

        if ($InstallerType -eq 'auto') {
            $InstallerType = switch -Regex ($filename) {
                '\.msi$' { 'msi' }
                '\.zip$' { 'zip' }
                default  { 'exe' }
            }
        }

        Write-Verbose (Get-LogString 'install.method.debug.direct_running_verbose' -Parameters @{ Type = $InstallerType })
        Write-Status -Message (Get-LogString 'install.method.direct_running_installer' -Parameters @{ Type = $InstallerType; FileName = $filename }) -Level 'Info'
        Write-Status -Message (Get-LogString 'install.method.debug.direct_custom_args_status' -Parameters @{ Arguments = $CustomArguments }) -Level 'Verbose'
        Write-Status -Message (Get-LogString 'install.method.debug.direct_path_exists' -Parameters @{ Exists = "$(Test-Path $installerPath)" }) -Level 'Verbose'

        # An installer killed in the middle of its work is worse than one never started.
        if (($deadline - [datetime]::UtcNow).TotalSeconds -lt $script:MinimumRetrySeconds) {
            Write-InstallFailure -Message (Get-LogString -Key 'install.method.time_budget_exhausted')
            return $false
        }

        # An installer unpacks into TEMP and runs what it unpacked. In an elevated session that
        # folder must be protected too, else the swap is only moved one step further.
        if ((Split-Path $tempDir -Leaf) -like 'WinForge-staging-*') {
            $temporaryRoot = $tempDir
            # A program an EXE leaves running keeps this TEMP, and nothing tells reliably that
            # none does. It gets a folder of its own, not removed here: a later run removes it
            # after a day. msiexec leaves nothing behind.
            if ($InstallerType -ne 'msi') {
                try {
                    # What stays there is not readable by every user of the PC
                    $temporaryRoot = New-ProtectedStagingDirectory -FallbackRoot (Get-ShellFolder -FolderType 'Temp') -Private
                } catch [System.UnauthorizedAccessException] {
                    Write-InstallFailure -Message $_.Exception.Message
                    return $false
                }
            }
            $script:InstallerTemporaryFolder = Join-Path $temporaryRoot 'temp'
            $null = [System.IO.Directory]::CreateDirectory($script:InstallerTemporaryFolder)
        }

        Write-Host ('[STATUS] ' + (Get-LogString 'install.method.direct_running_installer' -Parameters @{ Type = $InstallerType; FileName = $filename }))
        # Install using appropriate method (delegated to helper functions)
        # Note: Helper functions output strings AND return boolean, so we must extract the boolean
        $installOutput = switch ($InstallerType) {
            'msi' { Install-MsiPackage -InstallerPath $installerPath -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline) }
            'exe' { Install-ExePackage -InstallerPath $installerPath -CustomArguments $CustomArguments -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline) }
            'zip' { Install-ZipPackage -InstallerPath $installerPath -TempDir $tempDir -CustomArguments $CustomArguments -DetectionPath $DetectionPath -TimeoutSeconds (Get-SecondsLeft -Deadline $deadline) }
            default { $false }
        }

        # Extract the boolean return value from the output (last boolean in the stream)
        Write-Status -Message (Get-LogString 'install.method.debug.direct_output_type' -Parameters @{ Type = $installOutput.GetType().Name; Count = "$(if ($installOutput -is [array]) { $installOutput.Count } else { 1 })" }) -Level 'Verbose'
        $installed = if ($installOutput -is [bool]) {
            $installOutput
        } elseif ($installOutput -is [array]) {
            $boolResult = $installOutput | Where-Object { $_ -is [bool] } | Select-Object -Last 1
            Write-Status -Message (Get-LogString 'install.method.debug.direct_extracted_bool' -Parameters @{ Result = "$boolResult" }) -Level 'Verbose'
            if ($null -ne $boolResult) { $boolResult } else { $false }
        } else {
            $false
        }
        Write-Status -Message (Get-LogString 'install.method.debug.direct_final_result' -Parameters @{ Result = "$installed" }) -Level 'Verbose'

        if ($installed -eq $true) {
            Write-Verbose (Get-LogString 'install.method.debug.direct_success_verbose')
            Write-Status -Message (Get-LogString 'install.method.direct_success') -Level 'Success'
        } else {
            Write-Verbose (Get-LogString 'install.method.debug.direct_failed_verbose')
            Write-Status -Message (Get-LogString 'install.method.direct_failed') -Level 'Verbose'
        }

        return $installed

    } catch {
        Write-Verbose (Get-LogString 'install.method.debug.direct_error_verbose' -Parameters @{ Error = $_.Exception.Message })
        Write-Status -Message (Get-LogString 'install.method.direct_error' -Parameters @{ Error = $_.Exception.Message }) -Level 'Verbose'
        return $false
    } finally {
        $script:InstallerTemporaryFolder = $null
        Remove-ProtectedStagingDirectory -Path $tempDir
    }
}

# === WINDOWS FEATURE/CAPABILITY INSTALLATION ===

function Install-WindowsFeature {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$FeatureName
    )

    try {
        Write-Status -Message (Get-LogString -Key 'install.method.feature' -Parameters @{ Feature = $FeatureName }) -Level 'Info'

        $feature = Get-WindowsOptionalFeature -Online -FeatureName $FeatureName -ErrorAction Stop

        if ($feature.State -eq 'Enabled') {
            Write-Status -Message (Get-LogString -Key 'install.method.feature_already_enabled' -Parameters @{ Feature = $FeatureName }) -Level 'Success'
            return $true
        }

        $servicingResult = Enable-WindowsOptionalFeature -Online -FeatureName $FeatureName -NoRestart -ErrorAction Stop
        $restartRequired = $null -ne $servicingResult -and $null -ne $servicingResult.PSObject.Properties['RestartNeeded'] -and [bool]$servicingResult.RestartNeeded
        Save-InstallOutcome -RestartRequired:$restartRequired

        Write-Status -Message (Get-LogString -Key 'install.method.feature_enabled' -Parameters @{ Feature = $FeatureName }) -Level 'Success'
        return $true

    } catch {
        Write-Status -Message (Get-LogString -Key 'install.method.feature_failed' -Parameters @{ Feature = $FeatureName; Error = $_.Exception.Message }) -Level 'Error'
        return $false
    }
}

function Install-WindowsCapability {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$CapabilityName
    )

    try {
        Write-Status -Message (Get-LogString -Key 'install.method.capability' -Parameters @{ Capability = $CapabilityName }) -Level 'Info'

        $capabilities = Get-WindowsCapability -Online | Where-Object { $_.Name -like "*$CapabilityName*" }

        if ($null -eq $capabilities -or $capabilities.Count -eq 0) {
            Write-Status -Message (Get-LogString -Key 'install.method.capability_not_found' -Parameters @{ Capability = $CapabilityName }) -Level 'Error'
            return $false
        }

        $capability = if ($capabilities -is [array]) { $capabilities[0] } else { $capabilities }

        if ($capability.State -eq 'Installed') {
            Write-Status -Message (Get-LogString -Key 'install.method.capability_already_installed' -Parameters @{ Capability = $CapabilityName }) -Level 'Success'
            return $true
        }

        Write-Status -Message (Get-LogString -Key 'install.method.capability_installing' -Parameters @{ Capability = $capability.Name }) -Level 'Verbose'
        $servicingResult = Add-WindowsCapability -Online -Name $capability.Name -ErrorAction Stop
        $restartRequired = $null -ne $servicingResult -and $null -ne $servicingResult.PSObject.Properties['RestartNeeded'] -and [bool]$servicingResult.RestartNeeded
        Save-InstallOutcome -RestartRequired:$restartRequired

        Write-Status -Message (Get-LogString -Key 'install.method.capability_success' -Parameters @{ Capability = $CapabilityName }) -Level 'Success'
        return $true

    } catch {
        Write-Status -Message (Get-LogString -Key 'install.method.capability_failed' -Parameters @{ Capability = $CapabilityName; Error = $_.Exception.Message }) -Level 'Error'
        return $false
    }
}

# === ORCHESTRATION HELPERS ===

function Invoke-CustomInstallMethod {
    <#
    .SYNOPSIS
        Handles custom installation methods (WindowsFeature, WindowsCapability).
    .DESCRIPTION
        Routes applications with non-standard install methods to the appropriate
        Windows API. Supports WindowsFeature (via DISM/Enable-WindowsOptionalFeature)
        and WindowsCapability (via Add-WindowsCapability), returning a standardized
        result hashtable with success status and localized messages.
    .PARAMETER Application
        The application object with InstallMethod property.

    .OUTPUTS
        [hashtable] Installation result
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Application
    )

    $result = @{
        ApplicationName = $Application.Name
        Success = $false
        AlreadyInstalled = $false
        Method = $null
        Message = ''
        RestartRequired = $false
        ExitCode = $null
    }

    $installMethod = $Application.InstallMethod
    Clear-InstallOutcome

    # Each method reads one value of the detection rule, which an edited entry may not have
    $property = @{ WindowsFeature = 'Feature'; WindowsCapability = 'Capability' }[[string]$installMethod]
    $target = $null
    if ($property) {
        $detection = $Application.PSObject.Properties['Detection']
        if ($detection -and $detection.Value -and $detection.Value.PSObject.Properties[$property]) {
            $target = $detection.Value.$property
        }
        if (-not $target) {
            $result.Method = $installMethod
            $result.Message = Get-LogString -Key 'install.method.custom_missing_rule' -Parameters @{ Method = $installMethod; Property = $property }
            Write-Status -Message $result.Message -Level 'Error'
            return $result
        }
    }

    switch ($installMethod) {
        'WindowsFeature' {
            $installed = Install-WindowsFeature -FeatureName $target
            $result.Method = 'WindowsFeature'
            if ($installed) {
                $result.Success = $true
                $result.Message = Get-LogString -Key 'install.method.custom_installed' -Parameters @{ Method = 'WindowsFeature' }
            } else {
                $result.Message = Get-LogString -Key 'install.method.custom_failed' -Parameters @{ Method = 'WindowsFeature' }
            }
        }
        'WindowsCapability' {
            $installed = Install-WindowsCapability -CapabilityName $target
            $result.Method = 'WindowsCapability'
            if ($installed) {
                $result.Success = $true
                $result.Message = Get-LogString -Key 'install.method.custom_installed' -Parameters @{ Method = 'WindowsCapability' }
            } else {
                $result.Message = Get-LogString -Key 'install.method.custom_failed' -Parameters @{ Method = 'WindowsCapability' }
            }
        }
        default {
            $result.Message = Get-LogString -Key 'install.method.custom_unknown' -Parameters @{ Method = $installMethod }
        }
    }

    $result.RestartRequired = (Get-LastInstallOutcome).RestartRequired

    return $result
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    # Helper functions
    'Test-ValidDownloadUrl',
    'Start-ProcessWithTimeout',
    'Test-InstallerSignature',
    'Invoke-FileDownloadWithProgress',
    'Format-FileSize',
    'Get-DownloadSilenceParameter',
    # Package manager methods
    'Install-ViaWinget',
    'Install-ViaChocolatey',
    'Install-ViaStore',
    # Direct download methods
    'Install-MsiPackage',
    'Install-ExePackage',
    'Install-ZipPackage',
    'Install-ViaDirectDownload',
    # Windows feature/capability
    'Install-WindowsFeature',
    'Install-WindowsCapability',
    # Orchestration helpers
    'Invoke-CustomInstallMethod',
    'Clear-InstallOutcome',
    'Get-LastInstallOutcome',
    'Invoke-WhenInstallerIdle',
    'Get-InstallTimeBudget',
    'Get-SecondsLeft',
    'Test-NativeCommandTimedOut'
)
