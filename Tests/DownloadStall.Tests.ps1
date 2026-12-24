<#
.SYNOPSIS
    Pester tests for a download that stops receiving data.

.DESCRIPTION
    A server on 127.0.0.1 sends nothing at all, or the headers and a few bytes then nothing,
    or a slow but steady answer. The silence allowed by the module is lowered to a few seconds.
    The server closes every silent connection after a while, so no case can hang.

.NOTES
    Author: Julien Bombled
    Requires: Pester v5+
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

BeforeDiscovery {
    $script:HasSilenceTimeout = (Get-Command -Name Invoke-WebRequest).Parameters.ContainsKey('OperationTimeoutSeconds')
}

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop

    $script:AllowedSilenceSeconds = 4
    # The server gives a silent connection up after this long, which ends a case on code that waits
    $script:ServerSilenceSeconds = 25
    $script:GiveUpLimitSeconds = 18
    $script:SteadyChunks = 8
    $script:SteadyChunkBytes = 100

    $script:Listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $script:Listener.Start()
    $script:BaseUrl = "http://127.0.0.1:$($script:Listener.LocalEndpoint.Port)"
    $script:ServerState = [hashtable]::Synchronized(@{ Stop = $false })

    $script:Server = [powershell]::Create()
    $null = $script:Server.AddScript({
            param($Listener, $State, $SilenceSeconds, $Chunks, $ChunkBytes)

            $open = [System.Collections.ArrayList]::new()
            while (-not $State.Stop) {
                if ($Listener.Pending()) {
                    try {
                        $client = $Listener.AcceptTcpClient()
                        $stream = $client.GetStream()
                        $stream.ReadTimeout = 5000
                        $buffer = [byte[]]::new(8192)
                        $request = ''
                        while ($request -notmatch "`r`n`r`n") {
                            $read = $stream.Read($buffer, 0, $buffer.Length)
                            if ($read -le 0) { break }
                            $request += [System.Text.Encoding]::ASCII.GetString($buffer, 0, $read)
                        }
                        $steady = $request -match '^GET /steady'
                        $mute = $request -match '^GET /nothing'
                        $length = if ($steady) { $Chunks * $ChunkBytes } else { 1000 }
                        $head = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/octet-stream`r`nContent-Length: $length`r`nConnection: close`r`n`r`n")
                        if (-not $mute) { $stream.Write($head, 0, $head.Length) }
                        if (-not $steady -and -not $mute) { $stream.Write([byte[]](1, 2, 3), 0, 3) }
                        $null = $open.Add(@{ Client = $client; Stream = $stream; Steady = $steady; Sent = 0
                                Next = [datetime]::UtcNow; End = [datetime]::UtcNow.AddSeconds($SilenceSeconds) })
                    } catch {
                        Write-Verbose $_.Exception.Message
                    }
                }
                foreach ($item in @($open)) {
                    $done = $false
                    try {
                        if (-not $item.Steady) {
                            $done = [datetime]::UtcNow -ge $item.End
                        } elseif ([datetime]::UtcNow -ge $item.Next) {
                            $item.Stream.Write([byte[]]::new($ChunkBytes), 0, $ChunkBytes)
                            $item.Sent++
                            $item.Next = [datetime]::UtcNow.AddSeconds(1)
                            $done = $item.Sent -ge $Chunks
                        }
                    } catch {
                        $done = $true
                    }
                    if ($done) {
                        $item.Client.Close()
                        $open.Remove($item)
                    }
                }
                Start-Sleep -Milliseconds 50
            }
            foreach ($item in $open) { $item.Client.Close() }
        }).AddArgument($script:Listener).AddArgument($script:ServerState).AddArgument($script:ServerSilenceSeconds).AddArgument($script:SteadyChunks).AddArgument($script:SteadyChunkBytes)
    $script:ServerHandle = $script:Server.BeginInvoke()

    function script:Set-AllowedSilence {
        param([int]$Seconds)
        & (Get-Module -Name InstallationMethods) { param($value) $script:DownloadSilenceTimeoutSeconds = $value } $Seconds
    }

    function script:Invoke-TimedDownload {
        param([string]$Path, [string]$Name)

        $file = Join-Path $TestDrive $Name
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $output = @(Invoke-FileDownloadWithProgress -Url "$script:BaseUrl/$Path" -OutputPath $file -TimeoutSeconds 60)
        [pscustomobject]@{ Result = $output[-1]; Seconds = $watch.Elapsed.TotalSeconds; File = $file }
    }
}

AfterAll {
    if ($script:ServerState) { $script:ServerState.Stop = $true }
    if ($script:Server) {
        if (-not $script:ServerHandle.AsyncWaitHandle.WaitOne(10000)) { $script:Server.Stop() }
        $script:Server.Dispose()
    }
    if ($script:Listener) { $script:Listener.Stop() }
}

Describe 'A download that stops receiving data' {
    BeforeEach {
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Start-BitsTransfer { throw 'no transfer' } -ModuleName InstallationMethods
        script:Set-AllowedSilence -Seconds $script:AllowedSilenceSeconds
    }

    It 'is given up by Invoke-WebRequest, and its partial file is removed' -Skip:(-not $script:HasSilenceTimeout) {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 28 } } -ModuleName InstallationMethods

        $download = script:Invoke-TimedDownload -Path 'silent' -Name 'webrequest.bin'

        $download.Seconds | Should -BeLessThan $script:GiveUpLimitSeconds
        $download.Result | Should -BeFalse
        $download.File | Should -Not -Exist
    }

    It 'is given up by Invoke-WebRequest when no answer ever starts' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 28 } } -ModuleName InstallationMethods

        $download = script:Invoke-TimedDownload -Path 'nothing' -Name 'nothing.bin'

        $download.Seconds | Should -BeLessThan $script:GiveUpLimitSeconds
        $download.Result | Should -BeFalse
        $download.File | Should -Not -Exist
    }

    It 'is given up by curl, and its partial file is removed' {
        Mock Invoke-WebRequest { throw 'dead link' } -ModuleName InstallationMethods

        $download = script:Invoke-TimedDownload -Path 'silent' -Name 'curl.bin'

        $download.Seconds | Should -BeLessThan $script:GiveUpLimitSeconds
        $download.Result | Should -BeFalse
        $download.File | Should -Not -Exist
    }

    It 'goes on with Invoke-WebRequest when slow but steady, longer than the allowed silence' {
        Mock Start-Process { throw 'curl is not expected' } -ModuleName InstallationMethods

        $download = script:Invoke-TimedDownload -Path 'steady' -Name 'steady-webrequest.bin'

        $download.Result | Should -BeTrue
        $download.Seconds | Should -BeGreaterThan $script:AllowedSilenceSeconds
        (Get-Item -LiteralPath $download.File).Length | Should -Be ($script:SteadyChunks * $script:SteadyChunkBytes)
    }

    It 'goes on with curl when slow but steady, longer than the allowed silence' {
        Mock Invoke-WebRequest { throw 'dead link' } -ModuleName InstallationMethods

        $download = script:Invoke-TimedDownload -Path 'steady' -Name 'steady-curl.bin'

        $download.Result | Should -BeTrue
        $download.Seconds | Should -BeGreaterThan $script:AllowedSilenceSeconds
        (Get-Item -LiteralPath $download.File).Length | Should -Be ($script:SteadyChunks * $script:SteadyChunkBytes)
    }
}

Describe 'The limits given to curl and BITS' {
    BeforeAll {
        # A fresh module, with the silence it ships with
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        Mock Write-Status {} -ModuleName InstallationMethods
        Mock Invoke-WebRequest { throw 'dead link' } -ModuleName InstallationMethods
        Mock Start-Process { [pscustomobject]@{ ExitCode = 28 } } -ModuleName InstallationMethods
        Mock Start-BitsTransfer { throw 'no transfer' } -ModuleName InstallationMethods

        $null = Invoke-FileDownloadWithProgress -Url 'https://github.com/fixture/setup.exe' -OutputPath (Join-Path $TestDrive 'setup.exe') -TimeoutSeconds 600
    }

    It 'makes curl give up after 120 silent seconds and keeps its total limit' {
        Should -Invoke Start-Process -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $line = $ArgumentList -join ' '
            $ArgumentList[0] -ceq '-q' -and $line -like '*--max-time 600 *' -and $line -like '*--speed-limit 1 --speed-time 120 *'
        }
    }

    It 'bounds the BITS transfer and its retries' {
        Should -Invoke Start-BitsTransfer -ModuleName InstallationMethods -Times 1 -Exactly -ParameterFilter {
            $MaxDownloadTime -eq 600 -and $RetryInterval -eq 60 -and $RetryTimeout -eq 120
        }
    }
}

Describe 'The limits of the prerequisite downloads' {
    BeforeAll {
        Remove-Module -Name InstallationMethods -Force -ErrorAction SilentlyContinue
        Import-Module (Join-Path $script:Root 'Modules\InstallationMethods.psm1') -Force -ErrorAction Stop
        Import-Module (Join-Path $script:Root 'Modules\Prerequisites.psm1') -Force -ErrorAction Stop
    }

    BeforeEach {
        $script:Limits = $null
        Mock Write-Status {} -ModuleName Prerequisites
        Mock Set-ExecutionPolicy {} -ModuleName Prerequisites
        Mock Test-CommandAvailable { $false } -ModuleName Prerequisites
        Mock Get-RunnableChocolatey { [pscustomobject]@{ Program = $null; Refusal = $null } } -ModuleName Prerequisites
        Mock Test-PowerShell7InProgramFiles { $false } -ModuleName Prerequisites
        Mock Invoke-ExternalProcess { $false } -ModuleName Prerequisites
        Mock Get-ChocolateyInstallFolder { Join-Path $TestDrive 'chocolatey' } -ModuleName Prerequisites
        Mock Assert-ChocolateyDirectoryTrusted {} -ModuleName Prerequisites
        Mock New-ProtectedStagingDirectory { (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName } -ModuleName Prerequisites
        Mock Remove-ProtectedStagingDirectory {} -ModuleName Prerequisites
        Mock Get-DownloadTimeout { 600 } -ModuleName Prerequisites
        Mock Get-DownloadSources {
            [pscustomobject]@{ prerequisites = [pscustomobject]@{
                    chocolatey = [pscustomobject]@{ downloadUrl = 'https://example.invalid/choco'; expectedPublisher = 'none' }
                    powershell7 = [pscustomobject]@{ downloadUrl = 'https://example.invalid/ps.msi'; sha256 = 'SKIP_VALIDATION' } } }
        } -ModuleName Prerequisites
        Mock Invoke-WebRequest {
            # PowerShell 7.4 renamed -TimeoutSec and kept the old name as an alias
            $wait = if (Test-Path Variable:ConnectionTimeoutSeconds) { $ConnectionTimeoutSeconds } else { $TimeoutSec }
            $script:Limits = @{ TimeoutSec = $wait; Operation = $OperationTimeoutSeconds }
            throw 'no download in tests'
        } -ModuleName Prerequisites
        $script:Run = {
            param($Name)
            if ($Name -eq 'Chocolatey') { try { $null = Install-Chocolatey -Force } catch { Write-Verbose $_.Exception.Message } }
            else { $null = Install-PowerShell7 -Force }
        }
    }

    It 'bound the download of <_>' -ForEach @('Chocolatey', 'PowerShell 7') {
        & $script:Run $_

        $script:Limits.TimeoutSec | Should -Be 120
        if ((Get-Command -Name Invoke-WebRequest).Parameters.ContainsKey('OperationTimeoutSeconds')) {
            $script:Limits.Operation | Should -Be 120
        }
    }

    It 'bound the download of <_> on a PowerShell without the operation timeout' -ForEach @('Chocolatey', 'PowerShell 7') {
        Mock Get-Command { [pscustomobject]@{ Parameters = @{} } } -ModuleName InstallationMethods -ParameterFilter { $Name -eq 'Invoke-WebRequest' }

        & $script:Run $_

        $script:Limits.TimeoutSec | Should -Be 120
        $script:Limits.Operation | Should -BeNullOrEmpty
    }

    It 'never waits for an answer longer than the budget of the download' {
        (Get-DownloadSilenceParameter -TimeoutSeconds 30).TimeoutSec | Should -Be 30
    }
}
