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

# Each scenario runs in a child process: modules already loaded by other test
# files would otherwise supply the helpers a detection module failed to import.

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    $script:Engine = (Get-Process -Id $PID).Path

    function Invoke-InCleanProcess {
        param([string]$Scenario)

        $path = Join-Path $TestDrive ([guid]::NewGuid().ToString() + '.ps1')
        $header = @'
$ErrorActionPreference = 'Stop'
$env:LOCALAPPDATA = '{1}'
$applicationModule = '{0}\Modules\ApplicationDetection.psm1'
$parallelModule = '{0}\Modules\ParallelDetection.psm1'
# A rule that needs the command helpers: it answers False when one of them is gone.
$app = [PSCustomObject]@{{ Name = 'D'; Detection = [PSCustomObject]@{{ Method = 'Command'; Command = 'git --version' }} }}
'@ -f $script:Root, $TestDrive
        Set-Content -Path $path -Value ($header + "`n" + $Scenario) -Encoding UTF8
        $output = & $script:Engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $path 2>&1
        return ($output | Out-String).Trim() -replace '\s+', ' '
    }

    $script:AskParallel = 'Test-AppInstalledParallel -App $app'
    $script:AskApplication = 'Test-ApplicationInstalled -App $app'
}

Describe 'Detection modules imported in a clean process' {
    It '<Name>' -ForEach @(
        @{ Name = 'ParallelDetection alone'; Imports = @('$parallelModule'); Ask = @('AskParallel') }
        @{ Name = 'ApplicationDetection alone'; Imports = @('$applicationModule'); Ask = @('AskApplication') }
        @{ Name = 'ParallelDetection twice'; Imports = @('$parallelModule', '$parallelModule'); Ask = @('AskParallel') }
        @{ Name = 'ApplicationDetection twice'; Imports = @('$applicationModule', '$applicationModule'); Ask = @('AskApplication') }
        @{ Name = 'Application then Parallel'; Imports = @('$applicationModule', '$parallelModule'); Ask = @('AskApplication', 'AskParallel') }
        @{ Name = 'Parallel then Application'; Imports = @('$parallelModule', '$applicationModule'); Ask = @('AskApplication', 'AskParallel') }
        @{ Name = 'both, each one twice'; Imports = @('$parallelModule', '$applicationModule', '$parallelModule', '$applicationModule'); Ask = @('AskApplication', 'AskParallel') }
    ) {
        $lines = @($Imports | ForEach-Object { "Import-Module $_ -Force" })
        $lines += @($Ask | ForEach-Object { Get-Variable -Name $_ -Scope Script -ValueOnly })
        $expected = @($Ask | ForEach-Object { 'True' }) -join ' '

        Invoke-InCleanProcess ($lines -join "`n") | Should -Be $expected
    }

    It 'works in a parallel runspace, <Name>' -Skip:($PSVersionTable.PSVersion.Major -lt 7) -ForEach @(
        @{ Name = 'ParallelDetection alone'; First = 'parallelModule'; Second = 'parallelModule'; Ask = 'Test-AppInstalledParallel' }
        @{ Name = 'ApplicationDetection alone'; First = 'applicationModule'; Second = 'applicationModule'; Ask = 'Test-ApplicationInstalled' }
        @{ Name = 'Application then Parallel'; First = 'applicationModule'; Second = 'parallelModule'; Ask = 'Test-AppInstalledParallel' }
        @{ Name = 'Parallel then Application'; First = 'parallelModule'; Second = 'applicationModule'; Ask = 'Test-ApplicationInstalled' }
    ) {
        $scenario = '1 | ForEach-Object -Parallel {{ Import-Module $using:{0} -Force; Import-Module $using:{1} -Force; {2} -App $using:app }}' -f $First, $Second, $Ask

        Invoke-InCleanProcess $scenario | Should -Be 'True'
    }

    It '<Module> refuses to load without a helper it needs' -ForEach @(
        @{ Module = 'ApplicationDetection' }
        @{ Module = 'ParallelDetection' }
    ) {
        $copy = Join-Path $TestDrive "broken-$Module"
        foreach ($folder in 'Core', 'Modules', 'Config') {
            Copy-Item -Path (Join-Path $script:Root $folder) -Destination (Join-Path $copy $folder) -Recurse
        }
        Remove-Item -Path (Join-Path $copy 'Modules\DetectionArgumentGuard.psm1')

        Invoke-InCleanProcess "Import-Module '$copy\Modules\$Module.psm1' -Force" |
            Should -Match 'cannot load, missing: .*Test-DetectionArgumentAllowed'
    }
}

Describe 'Modules that run Chocolatey, each imported in a clean process' {
    It 'reaches the trust check from <Module>' -ForEach @(
        @{ Module = 'ApplicationDatabase'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'ApplicationDetection'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'InstallationMethods'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'InstallationOrchestrator'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'ParallelDetection'; Function = 'Resolve-DetectionProgram' }
        @{ Module = 'Prerequisites'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'SourceHealthCheck'; Function = 'Get-RunnableChocolatey' }
        @{ Module = 'WingetCache'; Function = 'Get-RunnableChocolatey' }
    ) {
        # Judged for real when the session is elevated; no program is run
        $call = if ($Function -eq 'Resolve-DetectionProgram') { "$Function -FilePath 'choco'" } else { $Function }
        $scenario = "Import-Module '$script:Root\Modules\$Module.psm1' -Force`n" +
            "& (Get-Module $Module) { `$answer = $call; `$answer.PSObject.Properties.Name -join ',' }"

        Invoke-InCleanProcess $scenario | Should -BeLike '*Program,Refusal'
    }
}

Describe 'The orchestrator imported in a clean process' {
    It 'reaches the question of who holds a Chocolatey package' {
        $scenario = "Import-Module '$script:Root\Modules\InstallationOrchestrator.psm1' -Force`n" +
            "& (Get-Module InstallationOrchestrator) { [bool](Get-Command Test-ChocolateyPackageInstalled -ErrorAction SilentlyContinue) }"

        Invoke-InCleanProcess $scenario | Should -BeLike '*True'
    }
}
