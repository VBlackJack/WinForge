<#
.SYNOPSIS
    WinForge - Parallel Detection v3.7.2

.DESCRIPTION
    Lightweight detection module optimized for parallel job execution.
    Reduces memory footprint by avoiding string duplication of detection logic.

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

# === CONFIGURATION ===

$script:ModuleRoot = Split-Path -Parent $PSCommandPath
$script:RepositoryRoot = Split-Path $script:ModuleRoot -Parent

# Dependencies are imported unconditionally and without -Force: a command seen from
# elsewhere may disappear later, and -Force would take the module away from others.
$script:DependencyPaths = @(
    Join-Path $script:RepositoryRoot 'Core\Core.psm1'
    Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1'
    Join-Path $script:ModuleRoot 'DetectionAllowlist.psm1'
    Join-Path $script:ModuleRoot 'DetectionArgumentGuard.psm1'
    Join-Path $script:ModuleRoot 'DetectionRegistryGuard.psm1'
    Join-Path $script:ModuleRoot 'ApplicationDetection.psm1'
)
foreach ($dependencyPath in $script:DependencyPaths) {
    if (Test-Path -Path $dependencyPath) {
        Import-Module -Name $dependencyPath
    }
}

# A missing helper would read as "not installed": refuse to load instead.
$script:RequiredFunctions = @(
    'ConvertTo-DetectionArgumentArray'
    'Find-ApplicationIdentifier'
    'Find-WingetId'
    'Get-DetectionAliases'
    'Get-DetectionAllowlist'
    'Get-DetectionStorePackageNames'
    'Get-RegistryInstalledApp'
    'Get-SourceId'
    'Invoke-NativeCommandUtf8'
    'Resolve-DetectionProgram'
    'Resolve-DetectionPath'
    'Test-ForAllUsersProofOnly'
    'Test-AppxPackageName'
    'Test-DetectionArgumentAllowed'
    'Test-DetectionRuleEvaluable'
    'Test-WingetListAppxPackage'
    'Test-WingetListName'
)
$script:MissingFunctions = @($script:RequiredFunctions | Where-Object {
        -not (Get-Command -Name $_ -CommandType Function -ErrorAction SilentlyContinue)
    })
if ($script:MissingFunctions.Count -gt 0) {
    throw "$(Split-Path -Leaf $PSCommandPath) cannot load, missing: $($script:MissingFunctions -join ', ')"
}

# Special-case detections: applications that require bespoke detection logic
# instead of (or before) the generic Detection config / winget fallback.
# Keyed by the application's Name property.
$script:SpecialCaseDetections = @{
    PowerToysAppName    = 'Microsoft PowerToys'
    PowerToysExePaths   = @(
        "${env:ProgramFiles}\PowerToys\PowerToys.exe",
        "${env:LOCALAPPDATA}\PowerToys\PowerToys.exe",
        "${env:ProgramFiles(x86)}\PowerToys\PowerToys.exe"
    )
    PowerToysProcessName = 'PowerToys'
    QuickAssistAppName   = 'Microsoft Quick Assist'
    QuickAssistPackage   = 'MicrosoftCorporationII.QuickAssist'
}

# === DETECTION FUNCTIONS ===

function Test-AppInstalledParallel {
    <#
    .SYNOPSIS
        Fast application detection for parallel installation jobs.
    .DESCRIPTION
        Lightweight detection function optimized for parallel execution.
        Supports multiple detection methods: Registry, File, Command, WindowsFeature, etc.
    .PARAMETER App
        Application object with Detection configuration.
    .PARAMETER WingetListCache
        Optional pre-cached winget list output to avoid redundant CLI calls.
    .OUTPUTS
        Boolean indicating if application is installed.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$App,

        [Parameter()]
        [string]$WingetListCache
    )

    $appName = $App.Name

    # === SPECIAL CASES ===

    # PowerToys detection
    if ($appName -eq $script:SpecialCaseDetections.PowerToysAppName) {
        foreach ($p in $script:SpecialCaseDetections.PowerToysExePaths) {
            if (Test-Path $p -ErrorAction SilentlyContinue) { return $true }
        }
        if (Get-Process -Name $script:SpecialCaseDetections.PowerToysProcessName -ErrorAction SilentlyContinue) { return $true }
    }

    # Quick Assist detection
    if ($appName -eq $script:SpecialCaseDetections.QuickAssistAppName) {
        try {
            $pkg = Get-AppxPackage -Name $script:SpecialCaseDetections.QuickAssistPackage -ErrorAction SilentlyContinue
            if ($pkg) { return $true }
        } catch {
            Write-Verbose "Quick Assist detection failed: $($_.Exception.Message)"
        }
    }

    # === THE APPLICATION'S OWN RULE ===

    $ruleEvaluated = Test-DetectionRuleEvaluable -Application $App
    if ($ruleEvaluated) {
        $detected = switch ($App.Detection.Method) {
            'Registry' { Test-RegistryDetection -Detection $App.Detection -ForAllUsers:(Test-ForAllUsersProofOnly -Application $App) }
            'File' { Test-FileDetection -Detection $App.Detection -ForAllUsers:(Test-ForAllUsersProofOnly -Application $App) }
            'Command' { Test-CommandDetection -Detection $App.Detection }
            'WindowsFeature' { Test-WindowsFeatureDetection -Detection $App.Detection }
            'WindowsCapability' { Test-WindowsCapabilityDetection -Detection $App.Detection }
            'StoreApp' { Test-StoreAppRule -App $App -WingetListCache $WingetListCache }
        }
        if ($detected) { return $true }
    }

    # === EXACT IDENTIFIERS ===

    $list = $WingetListCache
    $hasListedId = (Get-SourceId -Application $App -Source 'Winget') -or
        (Get-SourceId -Application $App -Source 'Store') -or
        @(Get-DetectionAliases -Application $App).Count -gt 0 -or
        @(Get-DetectionStorePackageNames -Application $App).Count -gt 0
    if (-not $list -and $hasListedId) {
        $list = Get-ParallelWingetList
    }
    if (Find-ApplicationIdentifier -Application $App -WingetList $list) { return $true }

    # === EQUAL NAME, ONLY WHEN NO RULE CAN DECIDE ===

    if ($ruleEvaluated) { return $false }

    if (-not $list) { $list = Get-ParallelWingetList }
    foreach ($name in @($appName) + @(Get-DetectionAliases -Application $App)) {
        if (Get-RegistryInstalledApp -AppName $name) { return $true }
        if (Test-WingetListName -WingetList $list -Name $name) { return $true }
    }

    return $false
}

function Get-ParallelWingetList {
    <#
    .SYNOPSIS
        Returns winget list output, or an empty string when it cannot be read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (-not (Get-Command -Name 'winget' -ErrorAction SilentlyContinue)) { return '' }

    try {
        return (Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList @('list', '--accept-source-agreements')).Output
    } catch {
        Write-Verbose "Winget list failed: $($_.Exception.Message)"
        return ''
    }
}

function Test-RegistryDetection {
    <#
    .SYNOPSIS
        Tests if an application is detected via registry path lookup.
    .DESCRIPTION
        Checks whether a registry path specified in the detection metadata exists on the system.
        Includes security validation to block path traversal patterns before accessing the registry.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [PSCustomObject]$Detection,
        [switch]$ForAllUsers
    )

    return [bool](Resolve-DetectionPath -Detection $Detection -Method 'Registry' -ForAllUsers:$ForAllUsers)
}

function Test-FileDetection {
    <#
    .SYNOPSIS
        Tests if an application is detected via file path existence check.
    .DESCRIPTION
        Verifies whether a file exists at the path specified in the detection metadata, with support
        for environment variable expansion and wildcard paths. Enforces security checks including
        path traversal prevention and absolute path requirements.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [PSCustomObject]$Detection,
        [switch]$ForAllUsers
    )

    return [bool](Resolve-DetectionPath -Detection $Detection -Method 'File' -RequireDriveLetter -ForAllUsers:$ForAllUsers)
}

function Test-CommandDetection {
    <#
    .SYNOPSIS
        Tests if an application is detected via command availability or execution.
    .DESCRIPTION
        Determines whether an application is present by verifying command availability and optionally
        running it to check output against an expected pattern. Only whitelisted executables are
        permitted for security.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([PSCustomObject]$Detection)

    try {
        $parts = $Detection.Command -split '\s+', 2
        $exe = $parts[0]
        $cmdArgs = if ($parts.Count -gt 1) { $parts[1] } else { $null }

        # Security: Validate executable is whitelisted
        $exeBaseName = [System.IO.Path]::GetFileName($exe).ToLower()
        if ($exeBaseName -notin (Get-DetectionAllowlist)) {
            return $false
        }

        # Security: arguments must be on the shared allowlist, via the same guard the
        # sequential gold path uses. Screening metacharacters alone does not stop an
        # allowlisted interpreter, which needs none to execute arbitrary code.
        if (-not (Test-DetectionArgumentAllowed -Arguments $cmdArgs)) {
            return $false
        }

        # A rule that runs choco gets the judged program; a refused one is there
        $target = Resolve-DetectionProgram -FilePath $exe
        if ($target.Refusal) {
            return $true
        }

        # Verify command exists
        if (-not $target.Program -or -not (Get-Command -Name $target.Program -ErrorAction SilentlyContinue)) {
            return $false
        }
        $exe = $target.Program

        # Check with expected pattern if provided
        $expectedPattern = if ($Detection.PSObject.Properties['Arguments']) { $Detection.Arguments } else { $null }

        # Security: split arguments into an array for safe execution (no shell
        # re-interpretation), matching the sequential gold path.
        $argArray = @(ConvertTo-DetectionArgumentArray -Arguments $cmdArgs)

        if ($expectedPattern) {
            $result = Invoke-NativeCommandUtf8 -FilePath $exe -ArgumentList $argArray
            $output = $result.Output
            return $output -match [regex]::Escape($expectedPattern)
        } else {
            # Start-Process would open a script such as codex.ps1 in its editor.
            return (Invoke-NativeCommandUtf8 -FilePath $exe -ArgumentList $argArray).ExitCode -eq 0
        }
    } catch {
        return $false
    }
}

function Test-WindowsFeatureDetection {
    <#
    .SYNOPSIS
        Tests if a Windows optional feature is enabled.
    .DESCRIPTION
        Queries Windows optional features to determine whether the specified feature is currently
        enabled on the system. Returns false if the feature is not found or not enabled.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([PSCustomObject]$Detection)

    try {
        $feature = Get-WindowsOptionalFeature -Online -FeatureName $Detection.Feature -ErrorAction SilentlyContinue
        return $feature -and $feature.State -eq 'Enabled'
    } catch {
        return $false
    }
}

function Test-WindowsCapabilityDetection {
    <#
    .SYNOPSIS
        Tests if a Windows capability is installed.
    .DESCRIPTION
        Queries Windows capabilities to determine whether the specified capability is installed
        on the system. Uses wildcard matching on the capability name for flexible detection.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([PSCustomObject]$Detection)

    try {
        # I6: filter and suppress errors on Get-WindowsCapability itself (the -Name
        # wildcard), not on a downstream Where-Object where -ErrorAction is a no-op.
        $capability = Get-WindowsCapability -Online -Name "*$($Detection.Capability)*" -ErrorAction SilentlyContinue
        return $capability -and $capability.State -eq 'Installed'
    } catch {
        return $false
    }
}

function Test-StoreAppDetection {
    <#
    .SYNOPSIS
        Tests if an application is detected via Microsoft Store or Winget listing.
    .DESCRIPTION
        Checks whether an application appears in the Winget list output, using either a provided
        cache string or by querying Winget directly. Supports matching by Winget ID, Chocolatey
        package name, or application display name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [PSCustomObject]$App,
        [string]$WingetListCache
    )

    $list = $WingetListCache
    if (-not $list -and (Get-Command -Name 'winget' -ErrorAction SilentlyContinue)) {
        try {
            $result = Invoke-NativeCommandUtf8 -FilePath 'winget' -ArgumentList @('list', '--accept-source-agreements')
            $list = $result.Output
        } catch {
            return $false
        }
    }

    if (-not $list) { return $false }

    # Check by Store ID
    $storeId = $null
    if ($App.PSObject.Properties['Sources'] -and $App.Sources -and $App.Sources.PSObject.Properties['Store']) {
        $storeId = $App.Sources.Store
    }

    if ($storeId -and $list -match [regex]::Escape($storeId)) {
        if ($list -notmatch "No installed package") {
            return $true
        }
    }

    # Check by PackageName, which an entry saved by the editor may not hold
    $detection = $App.PSObject.Properties['Detection']
    $packageName = if ($detection -and $detection.Value) { $detection.Value.PSObject.Properties['PackageName'] }
    if ($packageName -and $packageName.Value -and $list -match [regex]::Escape($packageName.Value)) {
        return $true
    }

    return $false
}

function Test-StoreAppRule {
    <#
    .SYNOPSIS
        Evaluates a StoreApp rule: the Store id as a whole id, the package name as an
        AppX package only, never as a winget id.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$App,

        [Parameter()]
        [AllowEmptyString()]
        [string]$WingetListCache
    )

    $list = $WingetListCache
    if (-not $list) { $list = Get-ParallelWingetList }

    if (Find-WingetId -WingetList $list -Id (Get-SourceId -Application $App -Source 'Store')) {
        return $true
    }

    $pattern = $App.Detection.PackageName
    if ($list) {
        return Test-WingetListAppxPackage -WingetList $list -Pattern $pattern
    }

    try {
        $packages = @(Get-AppxPackage -Name $pattern -ErrorAction Stop)
        return @($packages | Where-Object { $_ -and (Test-AppxPackageName -Name $_.Name -Pattern $pattern) }).Count -gt 0
    } catch {
        Write-Verbose "AppX lookup failed for $pattern : $($_.Exception.Message)"
        return $false
    }
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Test-AppInstalledParallel',
    'Test-RegistryDetection',
    'Test-FileDetection',
    'Test-CommandDetection',
    'Test-WindowsFeatureDetection',
    'Test-WindowsCapabilityDetection',
    'Test-StoreAppDetection'
)
