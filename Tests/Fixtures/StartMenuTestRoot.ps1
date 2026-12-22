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

# Redirects the StartMenuPinning backup folders to a temporary root. The module reads the
# global variable when it is imported, so enable the root before importing it.

function Enable-StartMenuTestRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $path = Join-Path ([System.IO.Path]::GetTempPath()) "WinForgeStartMenuTest_$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -Path $path -ItemType Directory -ErrorAction Stop
    Set-Variable -Name 'WinForgeStartMenuBackupRoot' -Scope Global -Value $path
    return $path
}

function Disable-StartMenuTestRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    Remove-Variable -Name 'WinForgeStartMenuBackupRoot' -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    }
}
