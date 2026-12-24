#Requires -Version 5.1

<#
.SYNOPSIS
    WinForge - Stops a program and what it started

.DESCRIPTION
    Loaded with a dot by Modules/Prerequisites.psm1 and Modules/InstallationMethods.psm1.
    A script and not a module, so that each of them has the function in its own scope:
    nothing is exported, and what replaces Get-CimInstance in a module also applies to it.

.NOTES
    Author: Julien Bombled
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

# How far the start time of a process may be from the one that the list of processes gives
$script:ProcessStartToleranceTicks = [TimeSpan]::TicksPerMillisecond
# Stopping a program that does not end must not hang on the list of processes itself
$script:ProcessListTimeoutSeconds = 30
# How long a process that refused to be stopped may take to end by itself
$script:ProcessStopWaitMilliseconds = 200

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
                if (-not $parent.WaitForExit($script:ProcessStopWaitMilliseconds)) { $complete = $false }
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
