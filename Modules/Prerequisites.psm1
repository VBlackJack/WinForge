<#
.SYNOPSIS
    WinForge - Prerequisites installation module v3.7.2

.DESCRIPTION
    Handles installation of system prerequisites with environment refresh:
    - PowerShell 7
    - Chocolatey
    - Winget
    - .NET Desktop runtimes named by the application catalogue
    - Visual C++ redistributables (2015-2022)
    - Java runtime
    - Environment variable refresh

.NOTES
    Author: Julien Bombled
    v3.7.2
    Fixed: Write-Status empty strings handling
    Fixed: Chocolatey installation arguments
    All bugs from deployment test have been corrected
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
$script:LocalizationModulePath = Join-Path $script:RepositoryRoot 'Core\Localization.psm1'
$script:ExceptionsModulePath = Join-Path $script:RepositoryRoot 'Core\WinForgeExceptions.psm1'

if (-not (Get-Command -Name New-InstallationException -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:ExceptionsModulePath) {
        Import-Module -Name $script:ExceptionsModulePath -Force
    }
}

# Use centralized module loader for core dependencies
$script:ModuleLoaderPath = Join-Path $script:RepositoryRoot 'Core\ModuleLoader.psm1'
if (Test-Path -Path $script:ModuleLoaderPath) {
    Import-Module -Name $script:ModuleLoaderPath
    $null = Initialize-WinForgeModule
} else {
    # Fallback: direct import if ModuleLoader not available
    $script:CoreModulePath = Join-Path $script:RepositoryRoot 'Core\Core.psm1'
    if (-not (Get-Command -Name Write-Status -ErrorAction SilentlyContinue)) {
        if (Test-Path -Path $script:CoreModulePath) {
            Import-Module -Name $script:CoreModulePath -Force
        } else {
            throw (New-InstallationException -Message 'Core module is required before loading Prerequisites.psm1' -AppName 'Prerequisites')
        }
    }
}

if (-not (Get-Command -Name Get-LogString -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:LocalizationModulePath) {
        Import-Module -Name $script:LocalizationModulePath -Force -ErrorAction SilentlyContinue
    }
}

# Import DirectoryConstants for centralized registry paths
$script:DirectoryConstantsPath = Join-Path $script:RepositoryRoot 'Core\DirectoryConstants.psm1'
if (-not (Get-Command -Name Get-RegistryPath -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Get-ExitCodes -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DirectoryConstantsPath) {
        Import-Module -Name $script:DirectoryConstantsPath -Force
    }
}

# Import DownloadValidation for shared direct-download checksum enforcement
$script:DownloadValidationPath = Join-Path $script:ModuleRoot 'DownloadValidation.psm1'
if (-not (Get-Command -Name Assert-FileChecksum -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:DownloadValidationPath) {
        Import-Module -Name $script:DownloadValidationPath -Force
    }
}

# Import InstallationMethods for shared Authenticode signature validation
$script:InstallationMethodsPath = Join-Path $script:ModuleRoot 'InstallationMethods.psm1'
if (-not (Get-Command -Name Test-InstallerSignature -ErrorAction SilentlyContinue)) {
    if (Test-Path -Path $script:InstallationMethodsPath) {
        Import-Module -Name $script:InstallationMethodsPath -Force
    }
}

Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\ChocolateyTrust.psm1')
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\PackagedProgramTrust.psm1')
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\TimeoutSettings.psm1')
# Installers are prepared where only administrators can change them
Import-Module -Name (Join-Path $script:RepositoryRoot 'Core\DirectoryTrust.psm1')

# Accounts granted read and run on the install folder
$script:UsersSid = 'S-1-5-32-545'

# Exit codes of winget, Chocolatey and msiexec that leave the software installed.
$script:WingetExitCodes = Get-ExitCodes -Manager 'Winget'
$script:GeneralExitCodes = Get-ExitCodes -Manager 'General'
$script:InstalledExitCodes = @(
    $script:GeneralExitCodes.Success,
    $script:GeneralExitCodes.RebootRequired,
    $script:GeneralExitCodes.RebootInitiated,
    $script:WingetExitCodes.RebootRequiredToFinish,
    $script:WingetExitCodes.RebootInitiated,
    $script:WingetExitCodes.PackageAlreadyInstalled,
    $script:WingetExitCodes.InstallerAlreadyInstalled,
    $script:WingetExitCodes.UpdateNotApplicable,
    $script:WingetExitCodes.UpgradeVersionNotNewer
)

# === CONFIGURATION PATHS ===
$script:DownloadSourcesPath = Join-Path $script:RepositoryRoot 'Config\download-sources.json'

# Where Windows keeps the PATH of the machine
$script:MachineEnvironmentKeyPath = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
$script:MachinePathName = 'Path'
# No variable has this name: removing it changes nothing, and .NET then tells running programs
# that the environment changed
$script:EnvironmentNoticeVariable = 'WinForgeEnvironmentNotice'

# Default location of PowerShell 7 below Program Files
$script:PowerShell7RelativePath = 'PowerShell\7\pwsh.exe'
# The installer of WinGet that goes to Program Files: from 7.7 the default is an MSIX package,
# installed for one account only, which a schedule cannot use
$script:PowerShell7InstallerType = 'wix'
# How far the start time of a process may be from the one that the list of processes gives
$script:ProcessStartToleranceTicks = [TimeSpan]::TicksPerMillisecond
$script:ProcessWaitStepMilliseconds = 200
# Stopping a program that does not end must not hang on the list of processes itself
$script:ProcessListTimeoutSeconds = 30

# The setup of Chocolatey reloads these from the registry: WinGet is refused in the folder of the machine
$script:TemporaryFolderVariables = @('TEMP', 'TMP')

# Catalogue entries that describe the runtime base of a fresh PC
$script:ApplicationDatabasePath = Join-Path $script:RepositoryRoot 'Apps\Database\applications.json'
$script:RuntimeBaseTag = 'runtime-base'
$script:DotNetTag = 'dotnet'
$script:SupportDateFormat = 'yyyy-MM-dd'

# === DOWNLOAD SOURCES CONFIGURATION ===
$script:DownloadSources = $null

function Get-DownloadSources {
    <#
    .SYNOPSIS
        Loads download sources configuration from JSON file.
    .DESCRIPTION
        Reads and caches the download-sources.json configuration file, which contains URLs and
        version information for prerequisite installers.
    .OUTPUTS
        Hashtable containing download URLs and configuration
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    if ($null -eq $script:DownloadSources) {
        if (Test-Path -Path $script:DownloadSourcesPath) {
            try {
                $content = Get-Content -Path $script:DownloadSourcesPath -Raw -Encoding UTF8
                # PS5.1 compatible: don't use -AsHashtable, dot notation works with PSCustomObject
                $script:DownloadSources = $content | ConvertFrom-Json -ErrorAction Stop
            }
            catch {
                throw (Get-LogString -Key 'prerequisites.config.load_failed' -Parameters @{ Error = $_.Exception.Message })
            }
        }
        else {
            throw (Get-LogString -Key 'prerequisites.config.not_found' -Parameters @{ Path = $script:DownloadSourcesPath })
        }
    }

    return $script:DownloadSources
}

# === ENVIRONMENT REFRESH ===

# Name a folder an elevated process installs to, or runs code from: never the user's value
$script:MachineOnlyVariables = @(
    'ChocolateyInstall', 'ProgramFiles', 'ProgramFiles(x86)', 'CommonProgramFiles', 'PSModulePath'
)

function Select-EnvironmentValue {
    <#
    .SYNOPSIS
        Chooses between the machine and the user value of an environment variable.
    .DESCRIPTION
        The user value wins, except for the variables that name a folder an elevated process
        installs to, or runs code from: a standard user must not choose it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][AllowEmptyString()][string]$MachineValue,
        [AllowNull()][AllowEmptyString()][string]$UserValue
    )

    if ($UserValue -and $script:MachineOnlyVariables -notcontains $Name) { return $UserValue }
    return $MachineValue
}

function Set-RefreshedEnvironmentValue {
    <#
    .SYNOPSIS
        Gives a variable of this process the value read from the registry.
    .DESCRIPTION
        ChocolateyInstall takes the machine value, or is removed: the value this process
        inherited may be the user's.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][AllowEmptyString()][string]$MachineValue,
        [AllowNull()][AllowEmptyString()][string]$UserValue
    )

    $value = Select-EnvironmentValue -Name $Name -MachineValue $MachineValue -UserValue $UserValue
    if ($value) {
        [System.Environment]::SetEnvironmentVariable($Name, $value, 'Process')
    } elseif ($Name -eq 'ChocolateyInstall') {
        [System.Environment]::SetEnvironmentVariable($Name, $null, 'Process')
    }
}

function Update-EnvironmentPath {
    <#
    .SYNOPSIS
        Refreshes environment variables from registry without restarting session.

    .DESCRIPTION
        Reloads PATH and other environment variables from:
        - Machine-level (HKLM)
        - User-level (HKCU)
        - Session-level (Process)
    #>
    [CmdletBinding()]
    param()

    try {
        Write-Verbose "Refreshing environment variables..."

        # Get Machine PATH
        $machinePath = [System.Environment]::GetEnvironmentVariable('PATH', 'Machine')

        # Get User PATH
        $userPath = [System.Environment]::GetEnvironmentVariable('PATH', 'User')

        # Combine and set Process PATH (PS 5.1 compatible)
        $combinedPath = (@($machinePath, $userPath) | Where-Object { $_ }) -join ';'
        [System.Environment]::SetEnvironmentVariable('PATH', $combinedPath, 'Process')

        # Update $env:PATH
        $env:PATH = $combinedPath

        # Refresh other common environment variables. Not PSModulePath: the value of the machine
        # lacks the folders of this host, and an elevated run has set its own at its start
        $envVars = @(
            'ChocolateyInstall',
            'JAVA_HOME',
            'DOTNET_ROOT',
            'ProgramFiles',
            'ProgramFiles(x86)',
            'CommonProgramFiles'
        )

        foreach ($varName in $envVars) {
            $machineValue = [System.Environment]::GetEnvironmentVariable($varName, 'Machine')
            $userValue = [System.Environment]::GetEnvironmentVariable($varName, 'User')

            Set-RefreshedEnvironmentValue -Name $varName -MachineValue $machineValue -UserValue $userValue
        }

        Write-Verbose "Environment variables refreshed successfully"
        return $true
    } catch {
        Write-Verbose "Error refreshing environment: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-EnvironmentRefresh {
    <#
    .SYNOPSIS
        Forces a complete environment refresh including PATH discovery.
    .DESCRIPTION
        Performs a full environment variable reload from the registry (machine and user scopes),
        and rebuilds the PATH. PowerShell looks PATH up at each call, so there is no command
        cache to refresh. Use this after installing a new tool to make it immediately
        available in the current session.
    #>
    [CmdletBinding()]
    param()

    Update-EnvironmentPath | Out-Null

    # Refresh PowerShell's command cache
    $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
                [System.Environment]::GetEnvironmentVariable('Path', 'User')

    Write-Status -Message (Get-LogString -Key 'prerequisites.environment.refreshed') -Level 'Success'
}

# === HELPER FUNCTIONS ===

function Test-CommandAvailable {
    <#
    .SYNOPSIS
        Tests if a command is available in the current session.
    .DESCRIPTION
        Checks whether a command (cmdlet, function, alias, or executable) with the given name
        exists in the current PowerShell session using Get-Command.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    return $null -ne (Get-Command -Name $Name -ErrorAction SilentlyContinue)
}

function Test-WinGetByNameAllowed {
    <#
    .SYNOPSIS
        Says whether winget may be started by its name.
    .DESCRIPTION
        Not as SYSTEM, which would run whatever PATH gives. The judged program is not used
        here: the C++ runtime it needs is one of the things these installations bring.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (-not (Test-SystemAccount)) -and (Test-CommandAvailable -Name 'winget')
}

function Get-NativeVersionText {
    <#
    .SYNOPSIS
        Returns what a native command says about its version, or $null when it cannot.
    .DESCRIPTION
        Reads both streams: Java writes its version on the error stream. $null means the
        command is absent or ended with another code than zero.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    try {
        $result = Invoke-NativeCommandUtf8 -FilePath $FilePath -ArgumentList $ArgumentList
    } catch {
        Write-Verbose "Cannot run $FilePath : $($_.Exception.Message)"
        return $null
    }
    if ($result.ExitCode -ne 0) {
        return $null
    }
    return $result.Output.Trim()
}

function Get-RuntimeVersionText {
    <#
    .SYNOPSIS
        Says whether dotnet or java is there and what it says about its version.
    .DESCRIPTION
        An elevated session runs the judged program only. One that is there and is not run, or
        that was passed over before one answering no, counts as installed and not run: the text
        then comes from its file, and may be empty.
    .PARAMETER UnrunText
        What of the file of a program not run is returned.
    .OUTPUTS
        [pscustomobject] Installed, NotRun, Text, and Refusal which says why a program is not run.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][ValidateSet('Text', 'LeadingVersion')][string]$UnrunText
    )

    $result = [pscustomobject]@{ Installed = $false; NotRun = $false; Text = $null; Refusal = $null }
    $target = Resolve-ElevatedCommand -Command $Name
    if ($target.State -eq 'Absent') { return $result }
    $result.Refusal = $target.Refusal
    if ($target.State -eq 'Trusted') {
        $result.Text = Get-NativeVersionText -FilePath $target.Program -ArgumentList $ArgumentList
        $result.Installed = $null -ne $result.Text
        if ($result.Installed -or -not $target.Refusal) { return $result }
    } else {
        $result.Text = $target.$UnrunText
    }
    $result.Installed = $true
    $result.NotRun = $true
    return $result
}

function Stop-ProcessTree {
    <#
    .SYNOPSIS
        Stops a process that was started here, and the processes that it started.
    .DESCRIPTION
        Windows uses process ids again, so an id alone never decides. Each Process object keeps
        its handle until the walk is over, so that no id of the tree is given away meanwhile.
        Nothing is thrown: a process that cannot be judged is left alone.
    .OUTPUTS
        [bool] Whether every list was read and every process of the tree is stopped or gone.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)

    $complete = $true
    $held = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
    $pending = [System.Collections.Generic.Queue[System.Diagnostics.Process]]::new()
    $pending.Enqueue($Process)
    while ($pending.Count) {
        $parent = $pending.Dequeue()
        try {
            $parentStart = $parent.StartTime
            # Stopped before its children are listed, so that it cannot start new ones
            try {
                $parent.Kill()
            } catch {
                # Refused also for one that is ending: only one that stays is a failure
                if (-not $parent.WaitForExit($script:ProcessWaitStepMilliseconds)) { $complete = $false }
                Write-Verbose "Process $($parent.Id) was not stopped: $($_.Exception.Message)"
            }
            if ($null -eq $parentStart) {
                $complete = $false
                continue
            }
            $children = Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$($parent.Id)" -OperationTimeoutSec $script:ProcessListTimeoutSeconds -ErrorAction Stop
            foreach ($child in @($children)) {
                # Older than its parent: of an earlier holder of the id, so no circle passes.
                # Later than now: the clock was set back, and the comparison says nothing
                if (-not ($child.CreationDate -gt $parentStart) -or $child.CreationDate -gt (Get-Date)) { continue }
                try {
                    $candidate = [System.Diagnostics.Process]::GetProcessById($child.ProcessId)
                    $held.Add($candidate)
                    # The handle first: the id then stays with the process whose start is read
                    $null = $candidate.Handle
                    $start = $candidate.StartTime
                    if ($null -eq $start) {
                        if (-not $candidate.HasExited) { $complete = $false }
                    } elseif ([Math]::Abs(($start - $child.CreationDate).Ticks) -le $script:ProcessStartToleranceTicks) {
                        $pending.Enqueue($candidate)
                    }
                } catch [System.ArgumentException] {
                    Write-Verbose "Process $($child.ProcessId) has ended"
                } catch {
                    $complete = $false
                    Write-Verbose "Process $($child.ProcessId) is left alone: $($_.Exception.Message)"
                }
            }
        } catch {
            $complete = $false
            Write-Verbose "Process tree not fully stopped: $($_.Exception.Message)"
        }
    }
    foreach ($candidate in $held) { $candidate.Dispose() }
    return $complete
}

function Invoke-LimitedProcess {
    <#
    .SYNOPSIS
        Runs a program and stops it, with what it started, when it does not end in time.
    .OUTPUTS
        [pscustomobject] ExitCode, and Stopped which says that the limit was reached.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [Parameter(Mandatory)][timespan]$Limit
    )

    # -Wait would also wait for every program that this one leaves running
    $process = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -NoNewWindow -PassThru
    # Asked for at once: without it, Windows PowerShell gives no exit code
    $null = $process.Handle
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    # In steps: PowerShell can only be stopped between two of them
    while (-not $process.WaitForExit($script:ProcessWaitStepMilliseconds)) {
        if ($watch.Elapsed -lt $Limit) { continue }

        $parameters = @{ Program = [System.IO.Path]::GetFileName($FilePath); Minutes = [Math]::Ceiling($Limit.TotalMinutes) }
        $message = if (Stop-ProcessTree -Process $process) {
            Get-LogString -Key 'prerequisites.source_stopped' -DefaultValue '{Program} did not end within {Minutes} minutes and was stopped. WinForge tries the next source, if there is one.' -Parameters $parameters
        } else {
            Get-LogString -Key 'prerequisites.source_not_stopped' -DefaultValue '{Program} did not end within {Minutes} minutes and could not be stopped completely. WinForge tries the next source, if there is one.' -Parameters $parameters
        }
        Write-Status -Message $message -Level 'Warning'
        return [pscustomobject]@{ ExitCode = $null; Stopped = $true }
    }
    return [pscustomobject]@{ ExitCode = $process.ExitCode; Stopped = $false }
}

function Invoke-ExternalProcess {
    <#
    .SYNOPSIS
        Executes an external process with error handling.
    .DESCRIPTION
        Launches an external executable with the specified arguments, waits for completion, and
        returns a boolean indicating success based on the exit code. Optionally refreshes
        environment variables after the process exits.
    .PARAMETER TimeoutSeconds
        Time after which the program and what it started are stopped, and $false is returned.
        With a limit, a program that it leaves running is not waited for. 0 sets no limit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [string[]]$ArgumentList,

        [switch]$RefreshEnvironment,

        [int]$TimeoutSeconds = 0
    )

    try {
        # By its bare name, Start-Process would look for it through PATH before System32
        if ($FilePath -eq 'msiexec.exe') {
            $FilePath = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'msiexec.exe')
        }

        if ($TimeoutSeconds -eq 0) {
            $process = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -Wait -NoNewWindow -PassThru
        } else {
            $limit = [TimeSpan]::FromSeconds($TimeoutSeconds)
            # A source stopped at its limit can leave the Windows Installer at work on its
            # package: the next one waits for it. A stopped run has no code, so is not run again
            $process = Invoke-WhenInstallerIdle -BusyExitCodes $script:GeneralExitCodes.InstallInProgress -Command {
                Invoke-LimitedProcess -FilePath $FilePath -ArgumentList $ArgumentList -Limit $limit
            }
            if ($process.Stopped) { return $false }
        }

        if ($RefreshEnvironment) {
            Invoke-EnvironmentRefresh
        }

        if ($script:InstalledExitCodes -contains $process.ExitCode) {
            return $true
        }

        Write-Verbose "Process $FilePath exited with code $($process.ExitCode)"
        return $false
    } catch {
        Write-Verbose "Failed to start process $FilePath : $($_.Exception.Message)"
        return $false
    }
}

# === CHOCOLATEY INSTALLATION ===

function Get-ChocolateyInstallFolder {
    <#
    .SYNOPSIS
        Returns the folder Chocolatey is installed to: the machine setting, else ProgramData.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()]
        [string]$MachineValue = [Environment]::GetEnvironmentVariable('ChocolateyInstall', 'Machine')
    )

    if ($MachineValue) { return [System.IO.Path]::GetFullPath($MachineValue) }
    return Join-Path (Get-ProgramDataDirectory) 'chocolatey'
}

function New-ChocolateyDirectory {
    <#
    .SYNOPSIS
        Creates the install folder already protected, so that nobody can prepare it meanwhile.
    .DESCRIPTION
        The security descriptor is part of the creation call: Administrators and SYSTEM have
        full control, users read and run, as in a default Chocolatey installation. A folder
        that appeared in the meantime is left unchanged: the caller judges it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    New-ProtectedDirectory -Path $Path -ReadAndExecuteSid $script:UsersSid
}

function Open-MachineEnvironmentKey {
    <# .SYNOPSIS Opens for writing the registry key of the machine environment variables. #>
    [CmdletBinding()]
    [OutputType([Microsoft.Win32.RegistryKey])]
    param()

    return [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($script:MachineEnvironmentKeyPath, $true)
}

function Send-EnvironmentChangeNotice {
    <# .SYNOPSIS Tells running programs that the machine environment changed. #>
    [CmdletBinding()]
    param()

    # A $null given by PowerShell arrives empty, which newer .NET would store as a variable
    [Environment]::SetEnvironmentVariable($script:EnvironmentNoticeVariable, [NullString]::Value, 'Machine')
}

function Add-ChocolateyPathEntry {
    <#
    .SYNOPSIS
        Appends a folder to the PATH of an environment key when no Chocolatey is found through it.
    .DESCRIPTION
        The same lookup as the one that finds the program to run decides. A folder that is
        already a clean entry is not appended again, even without a program in it. The value is
        written back as it was stored: %VARIABLE% entries stay unexpanded and its kind is kept.
    .OUTPUTS
        [bool] Whether the value was written.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][Microsoft.Win32.RegistryKey]$Key,
        [Parameter(Mandatory)][string]$Folder
    )

    $name = $script:MachinePathName
    $expanded = [string]$Key.GetValue($name, '')
    if (Get-ChocolateyCommandPath -SearchPath $expanded) { return $false }
    # Without a program in it, each run would otherwise make the PATH longer
    foreach ($entry in ($expanded -split ';')) {
        if ($entry -ceq $entry.Trim() -and $entry.TrimEnd('\') -eq $Folder.TrimEnd('\')) { return $false }
    }

    $stored = [string]$Key.GetValue($name, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $kind = if ($Key.GetValueNames() -contains $name) {
        $Key.GetValueKind($name)
    } else {
        [Microsoft.Win32.RegistryValueKind]::ExpandString
    }
    $value = if ($stored) { "$($stored.TrimEnd(';'));$Folder" } else { $Folder }
    $Key.SetValue($name, $value, $kind)
    return $true
}

function Add-ChocolateyToMachinePath {
    <# .SYNOPSIS Makes sure the machine PATH leads to Chocolatey. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Folder)

    $key = Open-MachineEnvironmentKey
    try {
        if (Add-ChocolateyPathEntry -Key $key -Folder $Folder) { Send-EnvironmentChangeNotice }
    } finally {
        $key.Dispose()
    }
}

function Install-Chocolatey {
    <#
    .SYNOPSIS
        Installs Chocolatey package manager.
    .DESCRIPTION
        Uses manual installation method to avoid dependency on Microsoft.PowerShell.Archive
        module which may not be available on fresh Windows 11 installations.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    $chocolateyAvailable = Test-CommandAvailable -Name 'choco'

    if ($chocolateyAvailable -and -not $Force) {
        $choco = Get-RunnableChocolatey
        if ($choco.Refusal) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.install_failed' -Parameters @{ Error = $choco.Refusal }) -Level 'Error'
            throw (New-InstallationException -Message "Chocolatey installation failed: $($choco.Refusal)" -AppName 'Chocolatey')
        }
        # Found only through a PATH entry that is not followed: as absent, so install
        if ($choco.Program) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.already_installed') -Level 'Info'
            return $true
        }
    }

    try {
        Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.installing') -Level 'Info'

        Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072

        # Load .NET compression assembly for ZIP extraction
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

        # Define installation paths
        $chocoInstallPath = Get-ChocolateyInstallFolder
        # Refuse a prepared folder before anything is downloaded. Also with -Force: choco may come
        # from elsewhere than the folder about to be used.
        Assert-ChocolateyDirectoryTrusted -Path $chocoInstallPath
        # The setup script runs from there: nobody else may change it after its check
        $chocoTempPath = New-ProtectedStagingDirectory -FallbackRoot (Get-ShellFolder -FolderType 'Temp')

        try {
            # Download latest Chocolatey nupkg
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.downloading') -Level 'Info'
            $chocoNupkg = Join-Path $chocoTempPath 'chocolatey.nupkg'
            $sources = Get-DownloadSources
            $chocoUrl = $sources.prerequisites.chocolatey.downloadUrl

            # Use Invoke-WebRequest instead of deprecated WebClient for better security
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $ProgressPreference = 'SilentlyContinue'  # Disable progress bar for faster download
            Invoke-WebRequest -Uri $chocoUrl -OutFile $chocoNupkg -UseBasicParsing -TimeoutSec (Get-DownloadTimeout) -ErrorAction Stop

            # Extract nupkg (it's just a ZIP file)
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.extracting') -Level 'Info'
            $chocoExtractPath = Join-Path $chocoTempPath 'chocolatey'
            [System.IO.Compression.ZipFile]::ExtractToDirectory($chocoNupkg, $chocoExtractPath)

            # Find and run chocolateyInstall.ps1
            $installScript = Join-Path $chocoExtractPath 'tools\chocolateyInstall.ps1'
            if (-not (Test-Path $installScript)) {
                throw (New-InstallationException -Message "chocolateyInstall.ps1 not found in package" -AppName 'Chocolatey')
            }

            $expectedPublisher = $sources.prerequisites.chocolatey.expectedPublisher
            if ([string]::IsNullOrWhiteSpace($expectedPublisher) -or -not (Test-InstallerSignature -FilePath $installScript -ExpectedPublisher $expectedPublisher)) {
                throw (New-InstallationException -Message (Get-LogString -Key 'prerequisites.chocolatey.signature_failed' -Parameters @{ Path = $installScript; ExpectedPublisher = $expectedPublisher }) -AppName 'Chocolatey')
            }

            # Set environment variable for Chocolatey install path
            $env:ChocolateyInstall = $chocoInstallPath

            # Create Chocolatey directory structure
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.setup_dirs') -Level 'Info'
            $chocoLibPath = Join-Path $chocoInstallPath 'lib'
            $chocoBinPath = Join-Path $chocoInstallPath 'bin'
            # The download left time to create the folder: protect it at creation, then judge it
            Assert-ChocolateyDirectoryTrusted -Path $chocoInstallPath
            if (-not (Test-Path -LiteralPath $chocoInstallPath)) { New-ChocolateyDirectory -Path $chocoInstallPath }
            # A folder found there is judged like any other, and a vanished one is refused
            Assert-ChocolateyDirectoryTrusted -Path $chocoInstallPath -MustExist
            New-Item -ItemType Directory -Path $chocoLibPath -Force | Out-Null
            New-Item -ItemType Directory -Path $chocoBinPath -Force | Out-Null

            # Copy chocolatey package to lib folder
            $chocoLibChoco = Join-Path $chocoLibPath 'chocolatey'
            if (Test-Path $chocoLibChoco) {
                Remove-Item $chocoLibChoco -Recurse -Force
            }
            Copy-Item $chocoExtractPath -Destination $chocoLibChoco -Recurse

            # Run the chocolatey install script
            Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.running_setup') -Level 'Info'
            $temporaryFolders = @{}
            foreach ($name in $script:TemporaryFolderVariables) {
                $temporaryFolders[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            }
            try {
                & $installScript
            } finally {
                foreach ($name in $script:TemporaryFolderVariables) {
                    # Removed, not set to $null: newer .NET would keep an empty variable
                    if ($null -eq $temporaryFolders[$name]) {
                        Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
                    } else {
                        [Environment]::SetEnvironmentVariable($name, $temporaryFolders[$name], 'Process')
                    }
                }
            }

            # Add Chocolatey to PATH unless the machine PATH already leads to it
            Add-ChocolateyToMachinePath -Folder $chocoBinPath

            # Update current session PATH
            $env:Path = "$env:Path;$chocoBinPath"

        } finally {
            Remove-ProtectedStagingDirectory -Path $chocoTempPath
        }

        # Refresh environment after installation
        Invoke-EnvironmentRefresh

    } catch {
        Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.install_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        throw (New-InstallationException -Message "Chocolatey installation failed: $($_.Exception.Message)" -AppName 'Chocolatey')
    }

    if (Test-CommandAvailable -Name 'choco') {
        Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.installed_success') -Level 'Success'
        return $true
    }

    Write-Status -Message (Get-LogString -Key 'prerequisites.chocolatey.install_failed_unknown') -Level 'Error'
    return $false
}

# === POWERSHELL 7 INSTALLATION ===

function Write-PowerShell7RestartNotice {
    <# .SYNOPSIS Says, in a Windows PowerShell session only, that it does not become PowerShell 7. #>
    [CmdletBinding()]
    param()

    if ($PSVersionTable.PSVersion.Major -lt 7) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.restart_required') -Level 'Warning'
    }
}

function Test-PowerShell7Session {
    <# .SYNOPSIS Says whether this session itself runs PowerShell 7 or later. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return $PSVersionTable.PSVersion.Major -ge 7
}

function Get-PowerShell7ProgramFilesPath {
    <# .SYNOPSIS Returns where PowerShell 7 is when it is installed for all users. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Not the environment variable, which a user can set: an elevated session runs this file
    return Join-Path -Path (Get-ProgramFilesDirectory) -ChildPath $script:PowerShell7RelativePath
}

function Test-PowerShell7InProgramFiles {
    <# .SYNOPSIS Says whether PowerShell 7 is installed for all users. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return Test-Path -LiteralPath (Get-PowerShell7ProgramFilesPath) -PathType Leaf
}

function Write-PowerShell7MissingMessage {
    <# .SYNOPSIS Says that no source left PowerShell 7 in Program Files. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Warning', 'Error')][string]$Level)

    if (Test-PowerShell7InProgramFiles) { return }
    Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.install_failed_machine' -DefaultValue 'PowerShell 7 is not in {Path} after every source was tried. WinForge works without it. To get it, install PowerShell 7 for all users.' -Parameters @{ Path = Get-PowerShell7ProgramFilesPath }) -Level $Level
}

function Complete-PowerShell7Installation {
    <#
    .SYNOPSIS
        Judges a source that says it succeeded, by what it left in Program Files.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Source)

    if (Test-PowerShell7InProgramFiles) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.completed') -Level 'Success'
        Write-PowerShell7RestartNotice
        return $true
    }

    Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.not_in_program_files' -DefaultValue '{Source} did not put PowerShell 7 in {Path}: the next source is tried' -Parameters @{ Source = $Source; Path = Get-PowerShell7ProgramFilesPath }) -Level 'Warning'
    return $false
}

function Install-PowerShell7 {
    <#
    .SYNOPSIS
        Installs or upgrades to PowerShell 7.
    .DESCRIPTION
        Installs PowerShell 7 using a prioritized method chain: Winget first, then Chocolatey,
        and finally a direct MSI download as a last resort. A source succeeds only when it says
        so and PowerShell 7 is then in Program Files. Without the Force switch, skips
        installation when Program Files has it and the session runs PowerShell 7+ or is SYSTEM.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    # A schedule of SYSTEM can start in Windows PowerShell: it would ask for it again at each run
    if (-not $Force -and (Test-SystemAccount) -and (Test-PowerShell7InProgramFiles)) {
        $version = Get-PowerShell7FileVersion -Path (Get-PowerShell7ProgramFilesPath)
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.already_installed' -Parameters @{ Version = $version }) -Level 'Info'
        return $true
    }

    # A session of the MSIX package or of a portable copy is version 7 too: only the copy of
    # Program Files serves schedules
    if (-not $Force -and (Test-PowerShell7Session) -and (Test-PowerShell7InProgramFiles)) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.already_installed' -Parameters @{ Version = $PSVersionTable.PSVersion }) -Level 'Info'
        return $true
    }

    Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.installing') -Level 'Info'

    # Try Winget first
    if (Test-WinGetByNameAllowed) {
        try {
            $arguments = @('install', '--id', 'Microsoft.PowerShell', '--exact', '--source', 'winget',
                '--installer-type', $script:PowerShell7InstallerType, '--silent', '--accept-package-agreements', '--accept-source-agreements')
            if ($Force) { $arguments += '--force' }

            if ((Invoke-ExternalProcess -FilePath 'winget' -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment) -and (Complete-PowerShell7Installation -Source 'WinGet')) {
                return $true
            }
        } catch {
            Write-Verbose "Winget installation failed: $($_.Exception.Message)"
        }
    }

    # Try Chocolatey as fallback
    $choco = (Get-RunnableChocolatey).Program
    if ($choco) {
        try {
            $arguments = @('install', 'powershell-core', '-y', '--no-progress')
            if ($Force) { $arguments += '--force' }

            if ((Invoke-ExternalProcess -FilePath $choco -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation PowerShell7Chocolatey) -RefreshEnvironment) -and (Complete-PowerShell7Installation -Source 'Chocolatey')) {
                return $true
            }
        } catch {
            Write-Verbose "Chocolatey installation failed: $($_.Exception.Message)"
        }
    }

    # Direct download as last resort
    $stagingPath = $null
    try {
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.direct_download') -Level 'Info'

        $sources = Get-DownloadSources
        $downloadUrl = $sources.prerequisites.powershell7.downloadUrl
        $expectedHash = $sources.prerequisites.powershell7.sha256
        $fileName = [System.IO.Path]::GetFileName($downloadUrl)
        $stagingPath = New-ProtectedStagingDirectory -FallbackRoot (Get-ShellFolder -FolderType 'Temp')
        $tempPath = Join-Path -Path $stagingPath -ChildPath $fileName

        # The progress bar of Windows PowerShell makes the download many times longer
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $downloadUrl -OutFile $tempPath -UseBasicParsing -TimeoutSec (Get-DownloadTimeout)

        # SHA256 checksum validation
        if ($expectedHash -and $expectedHash -ne 'SKIP_VALIDATION') {
            Write-Status -Message (Get-LogString -Key 'download.validating_checksum') -Level 'Info'
            if (-not (Assert-FileChecksum -Path $tempPath -ExpectedSHA256 $expectedHash)) {
                $actualHash = (Get-FileHash -Path $tempPath -Algorithm SHA256).Hash
                throw (New-InstallationException -Message (Get-LogString -Key 'download.checksum_failed' -Parameters @{ Expected = $expectedHash; Got = $actualHash }) -AppName 'PowerShell 7')
            }

            $actualHash = (Get-FileHash -Path $tempPath -Algorithm SHA256).Hash
            Write-Status -Message (Get-LogString -Key 'download.checksum_passed' -Parameters @{ Hash = $actualHash }) -Level 'Success'
        }

        $arguments = @('/i', "`"$tempPath`"", '/qn', '/norestart', 'ADD_PATH=1', 'ENABLE_MU=1')
        if ((Invoke-ExternalProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment) -and
            (Complete-PowerShell7Installation -Source 'MSI')) {
            return $true
        }
    } catch {
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.install_failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        # The error above is the one of this run: what it means for schedules is added to it
        Write-PowerShell7MissingMessage -Level 'Warning'
        return $false
    } finally {
        Remove-ProtectedStagingDirectory -Path $stagingPath
    }

    if (Test-PowerShell7InProgramFiles) {
        # An old copy is there: only the failure of this run is left to say
        Write-Status -Message (Get-LogString -Key 'prerequisites.powershell.install_failed_unknown') -Level 'Error'
    } else {
        Write-PowerShell7MissingMessage -Level 'Error'
    }
    return $false
}

# === .NET RUNTIME INSTALLATION ===

function Get-DefaultDotNetRuntime {
    <#
    .SYNOPSIS
        Returns the .NET runtimes of the catalogue that are installed without being asked for.
    .DESCRIPTION
        An entry qualifies when it belongs to the runtime base, is a .NET runtime, is
        required by default and its vendor still supports it on the given day.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [datetime]$Today
    )

    try {
        $catalogue = Get-Content -LiteralPath $script:ApplicationDatabasePath -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw (Get-LogString -Key 'prerequisites.config.load_failed' -Parameters @{ Error = $_.Exception.Message })
    }

    foreach ($application in $catalogue.Applications.PSObject.Properties) {
        $entry = $application.Value
        $names = @($entry.PSObject.Properties.Name)
        if ($names -notcontains 'Tags' -or
            @($entry.Tags) -notcontains $script:RuntimeBaseTag -or
            @($entry.Tags) -notcontains $script:DotNetTag -or
            $names -notcontains 'DefaultRequired' -or
            -not $entry.DefaultRequired) {
            continue
        }

        if ($names -contains 'EndOfSupport' -and $entry.EndOfSupport) {
            $lastDay = [datetime]::ParseExact($entry.EndOfSupport, $script:SupportDateFormat,
                [System.Globalization.CultureInfo]::InvariantCulture)
            if ($Today.Date -gt $lastDay) {
                continue
            }
        }

        # An entry saved by an older editor lacks the sources it has none for
        $sources = if ($names -contains 'Sources') { $entry.Sources }
        $ids = @{}
        foreach ($source in 'Winget', 'Chocolatey') {
            $property = if ($sources) { $sources.PSObject.Properties[$source] }
            $ids[$source] = if ($property) { $property.Value }
        }

        @{
            Name         = $entry.Name
            WingetId     = $ids['Winget']
            ChocolateyId = $ids['Chocolatey']
        }
    }
}

function Install-DotNetRuntime {
    <#
    .SYNOPSIS
        Installs the supported .NET runtimes that the catalogue requires by default.
    .DESCRIPTION
        Reads the runtime base of the application catalogue and installs, with Winget or
        Chocolatey, each .NET runtime that is required by default and still supported.
        Older runtimes are installed only when a profile names them.
    .PARAMETER Force
        Installs again a runtime that is already there.
    .PARAMETER Today
        Day against which the end of support is judged.
    #>
    [CmdletBinding()]
    param(
        [switch]$Force,

        [datetime]$Today = (Get-Date)
    )

    $runtimes = @(Get-DefaultDotNetRuntime -Today $Today)
    if ($runtimes.Count -eq 0) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.dotnet.none_supported') -Level 'Warning'
        return $false
    }

    $allSucceeded = $true

    foreach ($runtime in $runtimes) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.dotnet.installing' -Parameters @{ Name = $runtime.Name }) -Level 'Info'
        $installed = $false

        # Try Winget first
        if ($runtime.WingetId -and (Test-WinGetByNameAllowed)) {
            $arguments = @('install', '--id', $runtime.WingetId, '--silent', '--accept-package-agreements', '--accept-source-agreements')
            if ($Force) { $arguments += '--force' }

            $installed = Invoke-ExternalProcess -FilePath 'winget' -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment
        }

        # Try Chocolatey as fallback
        $choco = if ((-not $installed) -and $runtime.ChocolateyId) { (Get-RunnableChocolatey).Program }
        if ($choco) {
            $arguments = @('install', $runtime.ChocolateyId, '-y', '--no-progress')
            if ($Force) { $arguments += '--force' }

            $installed = Invoke-ExternalProcess -FilePath $choco -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment
        }

        if ($installed) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.dotnet.installed_success' -Parameters @{ Name = $runtime.Name }) -Level 'Success'
        } else {
            Write-Status -Message (Get-LogString -Key 'prerequisites.dotnet.install_failed' -Parameters @{ Name = $runtime.Name }) -Level 'Warning'
            $allSucceeded = $false
        }
    }

    # Final environment refresh after all runtimes
    Invoke-EnvironmentRefresh

    return $allSucceeded
}

# === VISUAL C++ REDISTRIBUTABLES ===

function Install-VCRedist {
    <#
    .SYNOPSIS
        Installs Visual C++ redistributables (2015-2022, all architectures).
    .DESCRIPTION
        Installs the Visual C++ 2015-2022 redistributable packages for both x64 and x86
        architectures using Chocolatey (preferred) or Winget as a fallback. These runtimes
        are required by many Windows desktop applications.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    $vcRedists = @(
        @{
            Name = 'Visual C++ 2015-2022 x64'
            ChocolateyId = 'vcredist2015'
            WingetId = 'Microsoft.VCRedist.2015+.x64'
        },
        @{
            Name = 'Visual C++ 2015-2022 x86'
            ChocolateyId = 'vcredist2015'
            WingetId = 'Microsoft.VCRedist.2015+.x86'
        }
    )

    $allSucceeded = $true

    foreach ($vcRedist in $vcRedists) {
        Write-Status -Message (Get-LogString -Key 'prerequisites.vcredist.installing' -Parameters @{ Name = $vcRedist.Name }) -Level 'Info'
        $installed = $false

        # Try Chocolatey first (more reliable for VCRedist)
        $choco = (Get-RunnableChocolatey).Program
        if ($choco) {
            # FIXED: Removed malformed --params argument
            $arguments = @('install', $vcRedist.ChocolateyId, '-y', '--no-progress')
            if ($Force) { $arguments += '--force' }

            $installed = Invoke-ExternalProcess -FilePath $choco -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer)
        }

        # Try Winget as fallback
        if ((-not $installed) -and (Test-WinGetByNameAllowed)) {
            $arguments = @('install', '--id', $vcRedist.WingetId, '--silent', '--accept-package-agreements', '--accept-source-agreements')
            if ($Force) { $arguments += '--force' }

            $installed = Invoke-ExternalProcess -FilePath 'winget' -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer)
        }

        if ($installed) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.vcredist.installed_success' -Parameters @{ Name = $vcRedist.Name }) -Level 'Success'
        } else {
            Write-Status -Message (Get-LogString -Key 'prerequisites.vcredist.install_failed' -Parameters @{ Name = $vcRedist.Name }) -Level 'Warning'
            $allSucceeded = $false
        }
    }

    return $allSucceeded
}

# === JAVA RUNTIME INSTALLATION ===

function Get-JavaHomeValue {
    <# .SYNOPSIS Returns JAVA_HOME as one scope of the registry holds it. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Machine', 'User')][string]$Scope)

    return [System.Environment]::GetEnvironmentVariable('JAVA_HOME', $Scope)
}

function Install-JavaRuntime {
    <#
    .SYNOPSIS
        Installs Java runtime environment (Eclipse Temurin JRE).
        Version is configured in Config/download-sources.json.
    .DESCRIPTION
        Installs the Eclipse Temurin JRE using Winget or Chocolatey as available. The target
        version is defined in the download-sources.json configuration file rather than being
        hardcoded in the script.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    # Check if Java is already installed
    $detected = Get-RuntimeVersionText -Name 'java' -ArgumentList '-version' -UnrunText 'Text'
    if ($detected.Installed -and -not $Force) {
        if ($detected.NotRun) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.java.present_not_run' -Parameters @{ Refusal = $detected.Refusal }) -Level 'Warning'
        } else {
            Write-Status -Message (Get-LogString -Key 'prerequisites.java.already_installed') -Level 'Info'
            Write-Verbose "Detected: $($detected.Text)"
        }
        return $true
    }

    Write-Status -Message (Get-LogString -Key 'prerequisites.java.installing') -Level 'Info'
    $installed = $false

    # Get Java configuration from download-sources.json
    $sources = Get-DownloadSources
    $javaConfig = $sources.prerequisites.java
    $javaWingetId = if ($javaConfig -and $javaConfig.wingetId) { $javaConfig.wingetId } else { 'EclipseAdoptium.Temurin.21.JRE' }
    $javaVersion = if ($javaConfig -and $javaConfig.version) { $javaConfig.version } else { '21' }

    # Try Winget first
    if (Test-WinGetByNameAllowed) {
        $arguments = @('install', '--id', $javaWingetId, '--silent', '--accept-package-agreements', '--accept-source-agreements')
        if ($Force) { $arguments += '--force' }

        $installed = Invoke-ExternalProcess -FilePath 'winget' -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment
    }

    # Try Chocolatey as fallback (using version from config)
    $choco = if (-not $installed) { (Get-RunnableChocolatey).Program }
    if ($choco) {
        $chocoPackage = "temurin${javaVersion}jre"
        $arguments = @('install', $chocoPackage, '-y', '--no-progress')
        if ($Force) { $arguments += '--force' }

        $installed = Invoke-ExternalProcess -FilePath $choco -ArgumentList $arguments -TimeoutSeconds (Get-PrerequisiteTimeout -Operation Installer) -RefreshEnvironment
    }

    if ($installed) {
        # Refresh environment to get JAVA_HOME
        Invoke-EnvironmentRefresh

        # Explicitly add JAVA_HOME\bin to PATH if JAVA_HOME is set
        $javaHome = Get-JavaHomeValue -Scope 'Machine'
        # In an elevated session, the value of the user adds no folder to PATH
        if (-not $javaHome -and -not (Test-ProgramJudgementRequired)) {
            $javaHome = Get-JavaHomeValue -Scope 'User'
        }

        if ($javaHome -and (Test-Path $javaHome)) {
            $javaBinPath = Join-Path $javaHome 'bin'
            if ((Test-Path $javaBinPath) -and ($env:PATH -notlike "*$javaBinPath*")) {
                $env:PATH = "$javaBinPath;$env:PATH"
                [System.Environment]::SetEnvironmentVariable('PATH', $env:PATH, 'Process')
                Write-Verbose "Added Java bin to PATH: $javaBinPath"
            }
            # Also set JAVA_HOME in process environment
            $env:JAVA_HOME = $javaHome
        }

        # Verify installation
        $verified = Get-RuntimeVersionText -Name 'java' -ArgumentList '-version' -UnrunText 'Text'
        if ($verified.Installed) {
            if ($verified.NotRun) {
                Write-Status -Message (Get-LogString -Key 'prerequisites.java.installed_not_run' -Parameters @{ Refusal = $verified.Refusal }) -Level 'Warning'
            } else {
                Write-Status -Message (Get-LogString -Key 'prerequisites.java.installed_verified') -Level 'Success'
            }
            return $true
        }
    }

    Write-Status -Message (Get-LogString -Key 'prerequisites.java.install_failed') -Level 'Warning'
    return $false
}

# === PREREQUISITES TEST ===

function Get-PowerShell7ExecutablePath {
    <#
    .SYNOPSIS
        Returns the path of the installed PowerShell 7 executable, or $null.
    .DESCRIPTION
        Independent of the host running this session, so that a Windows PowerShell
        session also sees an installed PowerShell 7. It tells that one is installed and
        which version: what is found through PATH is never started.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-PowerShell7InProgramFiles) {
        return Get-PowerShell7ProgramFilesPath
    }

    $command = Get-Command -Name 'pwsh.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) {
        return $command.Source
    }

    return $null
}

function Get-PowerShell7FileVersion {
    <#
    .SYNOPSIS
        Returns the version written in the PowerShell 7 executable, without running it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $information = (Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue).VersionInfo
    if ($information -and $information.ProductMajorPart -gt 0) {
        return '{0}.{1}.{2}' -f $information.ProductMajorPart, $information.ProductMinorPart, $information.ProductBuildPart
    }
    return 'Unknown'
}

function Test-Prerequisites {
    <#
    .SYNOPSIS
        Tests if prerequisites are installed and returns detailed status.
    .DESCRIPTION
        Checks for the presence and version of each system prerequisite (Chocolatey, PowerShell 7,
        Winget, .NET runtimes, VC++ redistributables, and Java) and returns an ordered dictionary
        with per-prerequisite installation status and version information.

    .OUTPUTS
        [System.Collections.Specialized.OrderedDictionary] Dictionary of prerequisites status
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    # Refresh environment before testing
    Invoke-EnvironmentRefresh

    $choco = Get-RunnableChocolatey

    $chocoVersion = if ($choco.Program) {
        $text = Get-NativeVersionText -FilePath $choco.Program -ArgumentList '--version'
        if ($null -ne $text) { @($text -split '\r?\n')[0] } else { 'Unknown' }
    } elseif ($choco.Refusal) {
        'Refused'
    } else {
        'Not installed'
    }

    $winget = Get-RunnableWinGet
    $wingetVersion = if ($winget.Program) {
        $text = Get-NativeVersionText -FilePath $winget.Program -ArgumentList '--version'
        if ($null -ne $text) { $text } else { 'Unknown' }
    } elseif ($winget.Refusal) {
        'Refused'
    } else {
        'Not installed'
    }

    # A Windows PowerShell session reports the PowerShell 7 of the machine, not its own version
    $powerShell7Path = Get-PowerShell7ExecutablePath
    $hostIsPowerShell7 = $PSVersionTable.PSVersion.Major -ge 7
    $powerShell7Version = if ($hostIsPowerShell7 -or -not $powerShell7Path) {
        $PSVersionTable.PSVersion.ToString()
    } else {
        Get-PowerShell7FileVersion -Path $powerShell7Path
    }

    # An elevated deployment restarts in this one: never what PATH gives
    $restartPath = $null
    if (Test-PowerShell7InProgramFiles) { $restartPath = Get-PowerShell7ProgramFilesPath }

    $results = [ordered]@{
        Chocolatey = @{
            Installed = [bool]($choco.Program -or $choco.Refusal)
            Refused = [bool]$choco.Refusal
            Version = $chocoVersion
        }
        PowerShell7 = @{
            Installed = $hostIsPowerShell7 -or [bool]$powerShell7Path
            Version = $powerShell7Version
            ExecutablePath = $restartPath
        }
        Winget = @{
            Installed = [bool]($winget.Program -or $winget.Refusal)
            Refused = [bool]$winget.Refusal
            Version = $wingetVersion
        }
        DotNet = @{
            Installed = $false
            NotRun = $false
            Version = 'Not found'
        }
        DotNetFramework = @{
            Installed = $false
            Version = 'Not found'
        }
        Java = @{
            Installed = $false
            NotRun = $false
            Version = 'Not found'
        }
        VCRedist = @{
            Installed = $false
            Version = 'Unknown'
        }
    }

    # Check .NET Core
    $dotnetInfo = Get-RuntimeVersionText -Name 'dotnet' -ArgumentList '--list-runtimes' -UnrunText 'LeadingVersion'
    if ($dotnetInfo.Installed) {
        $results['DotNet'].Installed = $true
        $results['DotNet'].NotRun = $dotnetInfo.NotRun
        $results['DotNet'].Version = if ($dotnetInfo.NotRun -and -not $dotnetInfo.Text) { 'Unknown' } else { $dotnetInfo.Text }
    }

    # Check .NET Framework
    try {
        $fxVersion = Get-ItemProperty -Path (Get-RegistryPath -PathKey 'DotNetFramework') -ErrorAction Stop
        if ($fxVersion.Release) {
            $results['DotNetFramework'].Installed = $true
            $results['DotNetFramework'].Version = "4.8.1 (Release: $($fxVersion.Release))"
        }
    } catch {
        Write-Verbose ".NET Framework version not detected"
    }

    # Check Java
    $javaInfo = Get-RuntimeVersionText -Name 'java' -ArgumentList '-version' -UnrunText 'Text'
    if ($javaInfo.Installed) {
        $results['Java'].Installed = $true
        $results['Java'].NotRun = $javaInfo.NotRun
        $results['Java'].Version = if ($javaInfo.NotRun -and -not $javaInfo.Text) { 'Unknown' } else { @($javaInfo.Text -split '\r?\n')[0].TrimEnd() }
    }

    # Check VC++ Redist
    $vcRedistKeys = @(
        (Get-RegistryPath -PathKey 'VCRedistX64'),
        (Get-RegistryPath -PathKey 'VCRedistX86')
    )

    foreach ($key in $vcRedistKeys) {
        if (Test-Path $key) {
            $vcInfo = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
            if ($vcInfo) {
                $results['VCRedist'].Installed = $true
                $results['VCRedist'].Version = "2015-2022 ($($vcInfo.Version))"
                break
            }
        }
    }

    return $results
}

# === MAIN INSTALLATION WORKFLOW ===

function Start-PrerequisitesInstallation {
    <#
    .SYNOPSIS
        Installs the tools and runtimes of a fresh PC with automatic environment refresh.
    .DESCRIPTION
        Orchestrates the installation workflow: installs Chocolatey, PowerShell 7, the default
        .NET runtimes, the VC++ redistributables and Java in sequence, refreshing the environment
        after each stage. A failing step is logged and does not stop the following ones.
        Returns an ordered dictionary with the final status of each prerequisite and a
        FailedSteps list. Throws only when no step could run at all.
    .PARAMETER Force
        Installs again what is already there.
    .PARAMETER ToolsOnly
        Installs Chocolatey and PowerShell 7 only. The runtimes are then chosen one by one.
    #>
    [CmdletBinding()]
    param(
        [switch]$Force,

        [switch]$ToolsOnly
    )

    Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.starting') -Level 'Info'

    try {
        $steps = @(
            @{ Name = 'Chocolatey'; Action = {
                    # Package managers first: the later steps use them.
                    $installed = Install-Chocolatey -Force:$Force
                    Invoke-EnvironmentRefresh
                    $installed
                } },
            @{ Name = 'PowerShell7'; Action = { Install-PowerShell7 -Force:$Force } },
            @{ Name = 'DotNet'; Action = {
                    Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.installing_runtimes') -Level 'Info'
                    Install-DotNetRuntime -Force:$Force
                } },
            @{ Name = 'VCRedist'; Action = { Install-VCRedist -Force:$Force } },
            @{ Name = 'Java'; Action = { Install-JavaRuntime -Force:$Force } }
        )

        $reportedKeys = $null
        if ($ToolsOnly) {
            $toolSteps = @('Chocolatey', 'PowerShell7')
            $steps = @($steps | Where-Object { $toolSteps -contains $_.Name })
            $reportedKeys = $toolSteps + 'Winget'
        }

        $failedSteps = @()
        $errorMessages = @()
        foreach ($step in $steps) {
            try {
                $output = @(& $step.Action)
                if ($output.Count -gt 0 -and $output[-1] -is [bool] -and -not $output[-1]) {
                    $failedSteps += $step.Name
                    Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.step_incomplete' -Parameters @{ Step = $step.Name }) -Level 'Warning'
                }
            } catch {
                $failedSteps += $step.Name
                $errorMessages += $_.Exception.Message
                Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.step_failed' -Parameters @{ Step = $step.Name; Error = $_.Exception.Message }) -Level 'Warning'
            }
        }

        if ($errorMessages.Count -eq $steps.Count) {
            throw ($errorMessages -join '; ')
        }

        # Final environment refresh
        Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.final_refresh') -Level 'Info'
        Invoke-EnvironmentRefresh

        # Test and report results
        $results = Test-Prerequisites

        Write-Host ""
        Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.summary_title') -Level 'Info'

        foreach ($key in $results.Keys) {
            if ($reportedKeys -and $reportedKeys -notcontains $key) { continue }
            $refused = [bool]$results[$key]['Refused']
            $notRun = [bool]$results[$key]['NotRun']
            $status = if ($refused) { '[REFUSED]' } elseif ($notRun) { '[NOT RUN]' } elseif ($results[$key].Installed) { '[OK]' } else { '[MISSING]' }
            $statusLevel = if ($results[$key].Installed -and -not ($refused -or $notRun)) { 'Success' } else { 'Warning' }
            $line = "$status $key : $($results[$key].Version)"
            if ($key -eq 'PowerShell7' -and $results[$key].Installed -and $PSVersionTable.PSVersion.Major -lt 7) {
                $line += ' ' + (Get-LogString -Key 'prerequisites.powershell.host_is_older' -Parameters @{ Version = $PSVersionTable.PSVersion.ToString() })
            }
            Write-Status -Message $line -Level $statusLevel
        }

        if ($failedSteps.Count -gt 0) {
            Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.completed_with_failures' -Parameters @{ Steps = ($failedSteps -join ', ') }) -Level 'Warning'
        } else {
            Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.completed') -Level 'Success'
        }

        $results['FailedSteps'] = [string[]]$failedSteps
        return $results
    } catch {
        Write-Status -Message (Get-LogString -Key 'prerequisites.workflow.failed' -Parameters @{ Error = $_.Exception.Message }) -Level 'Error'
        throw
    }
}

# === MODULE EXPORTS ===

Export-ModuleMember -Function @(
    'Install-Chocolatey',
    'Install-PowerShell7',
    'Install-DotNetRuntime',
    'Install-VCRedist',
    'Install-JavaRuntime',
    'Test-Prerequisites',
    'Start-PrerequisitesInstallation',
    'Update-EnvironmentPath',
    'Invoke-EnvironmentRefresh'
)
