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

# The acceptance scripts install software: they are never run here. Only their functions
# are loaded from the syntax tree.
BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent

    function script:Get-ScriptAst {
        param([string]$Name)
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "Tools\$Name"), [ref]$tokens, [ref]$errors)
        if (@($errors).Count) { throw "$Name does not parse: $($errors[0].Message)" }
        return $ast
    }

    function script:Get-FunctionSource {
        param([string]$ScriptName, [string[]]$Name)
        $ast = script:Get-ScriptAst $ScriptName
        foreach ($wanted in $Name) {
            $definition = $ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $wanted
                }, $true)
            if (-not $definition) { throw "Function not found: $wanted" }
            $definition.Extent.Text
        }
    }

    $release = script:Get-FunctionSource 'Test-ReleaseAcceptance.ps1' 'Test-AcceptanceHostAllowed', 'Get-AcceptanceApplication',
    'New-AcceptanceProfile', 'New-AcceptanceReport', 'Add-AcceptanceCheck', 'Invoke-AcceptanceCheck', 'Test-AcceptancePassed',
    'ConvertTo-AcceptanceSummary', 'Get-AcceptanceErrorLine', 'Save-AcceptanceReport', 'Get-PrerequisiteProblemLine',
    'Get-DownloadFolder', 'Get-DownloadPlace', 'Get-StagingSecurityProblem', 'Test-WindowsPowerShellLog', 'Format-DeploymentDuration'
    $guest = script:Get-FunctionSource 'Test-GuestAcceptance.ps1' 'Test-GuestAcceptanceHost'
    . ([scriptblock]::Create((@($release) + @($guest)) -join "`n"))
}

Describe 'Release acceptance guard' {
    It 'answers <Expected> for <Label>' -ForEach @(
        @{ Label = 'a normal PC'; Actions = ''; Runner = ''; Name = ''; Expected = $false }
        @{ Label = 'GITHUB_ACTIONS alone'; Actions = 'true'; Runner = ''; Name = ''; Expected = $false }
        @{ Label = 'RUNNER_ENVIRONMENT alone'; Actions = ''; Runner = 'github-hosted'; Name = ''; Expected = $false }
        @{ Label = 'a self-hosted runner'; Actions = 'true'; Runner = 'self-hosted'; Name = ''; Expected = $false }
        @{ Label = 'a GitHub-hosted runner'; Actions = 'true'; Runner = 'github-hosted'; Name = ''; Expected = $true }
        @{ Label = 'this computer named'; Actions = ''; Runner = ''; Name = 'lab-pc'; Expected = $true }
        @{ Label = 'another computer named'; Actions = ''; Runner = ''; Name = 'OTHER'; Expected = $false }
        @{ Label = 'another computer named on a runner'; Actions = 'true'; Runner = 'github-hosted'; Name = 'OTHER'; Expected = $false }
    ) {
        Test-AcceptanceHostAllowed -GitHubActions $Actions -RunnerEnvironment $Runner -ExpectedComputerName $Name -ComputerName 'LAB-PC' |
            Should -Be $Expected
    }

    It 'stops the script before anything else when the host is refused' {
        $ast = script:Get-ScriptAst 'Test-ReleaseAcceptance.ps1'
        $statements = @($ast.EndBlock.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] })
        $guard = @($statements | Where-Object { $_.Extent.Text -match '^if \(-not \(Test-AcceptanceHostAllowed' })
        $guard.Count | Should -Be 1
        $guard[0].Extent.Text | Should -Match 'throw '
        # Only settings and constants may come before the guard
        $before = @($statements | Where-Object { $_.Extent.StartOffset -lt $guard[0].Extent.StartOffset })
        @($before | Where-Object { $_ -isnot [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Extent.Text -notmatch '^Set-StrictMode ' }).Count |
            Should -Be 0
    }
}

Describe 'Guest acceptance guard' {
    It 'answers <Expected> for <Label>' -ForEach @(
        @{ Label = 'a named VMware guest'; Name = 'LAB'; Model = 'VMware Virtual Platform'; Actions = ''; Runner = ''; Expected = $true }
        @{ Label = 'another VMware guest'; Name = 'OTHER'; Model = 'VMware Virtual Platform'; Actions = ''; Runner = ''; Expected = $false }
        @{ Label = 'a normal PC'; Name = 'LAB'; Model = 'Laptop 14'; Actions = ''; Runner = ''; Expected = $false }
        @{ Label = 'GITHUB_ACTIONS alone'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = 'true'; Runner = ''; Expected = $false }
        @{ Label = 'RUNNER_ENVIRONMENT alone'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = ''; Runner = 'github-hosted'; Expected = $false }
        @{ Label = 'a named GitHub-hosted runner'; Name = 'LAB'; Model = 'Virtual Machine'; Actions = 'true'; Runner = 'github-hosted'; Expected = $true }
        @{ Label = 'a runner under another name'; Name = 'OTHER'; Model = 'Virtual Machine'; Actions = 'true'; Runner = 'github-hosted'; Expected = $false }
    ) {
        Test-GuestAcceptanceHost -ComputerName 'LAB' -ExpectedComputerName $Name -Model $Model -GitHubActions $Actions -RunnerEnvironment $Runner |
            Should -Be $Expected
    }
}

Describe 'Acceptance profile' {
    BeforeAll {
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'appdata'
        $null = New-Item -ItemType Directory -Force $env:LOCALAPPDATA
        $script:Applications = @(Get-AcceptanceApplication -DirectUrl 'https://github.com/o/r/releases/download/v1/a.msi' -Sha256 ('A' * 64))
        $folder = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'acceptance profile')
        $script:ProfilePath = Join-Path $folder 'ReleaseAcceptance.json'
        New-AcceptanceProfile -Application $script:Applications -DnsServers '9.9.9.9' |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:ProfilePath -Encoding utf8
        Import-Module (Join-Path $script:RepoRoot 'Modules\ProfileManager.psm1') -Force
        $script:Loaded = Get-DeploymentProfile -ProfileName $script:ProfilePath -ProfilesDirectory (Split-Path $script:ProfilePath -Parent)
    }

    AfterAll {
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    It 'loads by full path with its three applications and its system settings' {
        @($script:Loaded.Applications).Count | Should -Be 3
        $script:Loaded.SystemConfig.Keys | Should -Contain 'Network'
    }

    It 'leaves <Name> the source <Source> only' -ForEach @(
        @{ Name = 'Notepad++'; Source = 'Winget' }
        @{ Name = 'WinMerge'; Source = 'Chocolatey' }
        @{ Name = 'WinDirStat'; Source = 'DirectUrl' }
    ) {
        $application = @($script:Loaded.Applications | Where-Object Name -EQ $Name)[0]
        $set = @('Winget', 'Chocolatey', 'Store', 'DirectUrl' | Where-Object { $application.Sources.$_ })
        $set | Should -Be @($Source)
        $application.Detection.Path | Should -Not -BeNullOrEmpty
    }

    It 'keeps the checksum of the direct download' {
        $application = @($script:Loaded.Applications | Where-Object Name -EQ 'WinDirStat')[0]
        $application.Sources.ExpectedSHA256 | Should -Be ('A' * 64)
    }

    It 'downloads from a domain the engine trusts' {
        $text = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Tools\Test-ReleaseAcceptance.ps1') -Raw
        $text -match "DirectDownloadUrl = 'https://([^/]+)/" | Should -BeTrue
        $trusted = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Config\download-sources.json') -Raw | ConvertFrom-Json).trustedDomains.domains
        $trusted | Should -Contain $Matches[1]
    }
}

Describe 'Acceptance report' {
    It 'keeps checking after a failure and then fails' {
        $report = New-AcceptanceReport
        Invoke-AcceptanceCheck $report 'first' { throw 'broken | here' }
        Invoke-AcceptanceCheck $report 'second' { 'fine' }
        $report.Checks.Count | Should -Be 2
        $report.Checks[1].Passed | Should -BeTrue
        Test-AcceptancePassed -Report $report | Should -BeFalse
        $summary = (ConvertTo-AcceptanceSummary -Report $report) -join "`n"
        $summary | Should -Match '2 checks, 1 failed'
        $summary | Should -Match '\| \*\*FAIL\*\* \| first \| broken / here \|'
    }

    It 'passes only when at least one check ran and none failed' {
        $report = New-AcceptanceReport
        Test-AcceptancePassed -Report $report | Should -BeFalse
        Invoke-AcceptanceCheck $report 'only' { }
        Test-AcceptancePassed -Report $report | Should -BeTrue
    }

    It 'ignores the zero count of the summary and keeps real errors' {
        $lines = @(
            '[2026-01-01 10:00:00] [Error]   Failed: 0'
            '[2026-01-01 10:00:00] [Error]   Failed: 2'
            '[2026-01-01 10:00:00] [Error] Exit code: 0'
            '[2026-01-01 10:00:00] [ERROR] Download failed'
            '[2026-01-01 10:00:00] [Info] fine'
            ''
        )
        @(Get-AcceptanceErrorLine -Line $lines) | Should -Be $lines[1..3]
    }
}

Describe 'Acceptance evidence' {
    It 'writes the report after each check' {
        $path = Join-Path $TestDrive 'report.json'
        $report = New-AcceptanceReport -Path $path
        Invoke-AcceptanceCheck $report 'first' { }
        @((Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).Checks).Count | Should -Be 1
    }

    It 'sees a prerequisite step that failed with a warning' {
        $lines = @(
            '[x] [Warning] Prerequisite step Java did not complete; continuing.'
            '[x] [Warning] Prerequisite step DotNet failed: boom; continuing.'
            '[x] [Warning] Prerequisite installation finished with failed steps: Java'
            '[x] [Warning] Some prerequisite steps failed: Java. The deployment continues.'
            '[x] [Success] Prerequisite installation workflow completed'
            '[x] [Warning] Restarting the deployment in PowerShell 7: pwsh.exe'
        )
        @(Get-PrerequisiteProblemLine -Line $lines) | Should -Be $lines[0..3]
    }

    It 'recognises the download folders of the engine and no other' {
        $ast = script:Get-ScriptAst 'Test-ReleaseAcceptance.ps1'
        $assignment = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$DownloadSourcePattern' }, $true)
        $pattern = $assignment.Right.Expression.Value
        $id = '0' * 32
        "C:\Temp\WinForge_$id\" | Should -Match $pattern
        "C:\ProgramData\WinForge-staging\WinForge-staging-$id\" | Should -Match $pattern
        'C:\Users\x\AppData\Local\Temp\WinGet\WinDirStat\' | Should -Not -Match $pattern
    }
}

Describe 'Download places and staging folder' {
    BeforeAll {
        # The constants the functions read, taken from the script
        $ast = script:Get-ScriptAst 'Test-ReleaseAcceptance.ps1'
        foreach ($name in 'DownloadFolderPattern', 'StagingRootName', 'WindowsPowerShellHeader', 'AdministratorsSid', 'UserSids', 'WriteRightsMask') {
            $assignment = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq "`$$name" }, $true)
            . ([scriptblock]::Create($assignment.Extent.Text))
        }
        $script:Id = '0' * 32
    }

    It 'names the place of <Folder> as <Expected>' -ForEach @(
        @{ Folder = 'C:\Temp\WinForge_{0}\'; Expected = 'TEMP' }
        @{ Folder = 'C:\Program Files\WinForge-staging\WinForge-staging-{0}\'; Expected = 'Program Files' }
        @{ Folder = 'C:\ProgramData\WinForge-staging\WinForge-staging-{0}'; Expected = 'ProgramData' }
        @{ Folder = 'C:\Users\Public\WinForge_{0}\'; Expected = $null }
        @{ Folder = 'C:\Temp\WinGet\'; Expected = $null }
        @{ Folder = ''; Expected = $null }
    ) {
        $roots = [ordered]@{ 'TEMP' = 'C:\Temp'; 'ProgramData' = 'C:\ProgramData'; 'Program Files' = 'C:\Program Files' }
        Get-DownloadPlace -Folder ($Folder -f $script:Id) -Root $roots | Should -Be $Expected
    }

    It 'lists the download folders of both ages below each root' {
        $root = Join-Path $TestDrive 'roots'
        $old = New-Item -ItemType Directory -Force (Join-Path $root "temp\WinForge_$($script:Id)")
        $new = New-Item -ItemType Directory -Force (Join-Path $root "programs\WinForge-staging\WinForge-staging-$($script:Id)")
        $null = New-Item -ItemType Directory -Force (Join-Path $root 'temp\other')
        $found = @(Get-DownloadFolder -Root (Join-Path $root 'temp'), (Join-Path $root 'programs'), (Join-Path $root 'absent'))
        $found | Should -Be @($old.FullName, $new.FullName)
    }

    It 'finds <Count> problems in <Label>' -ForEach @(
        @{ Label = 'a closed folder'; Sddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)'; Count = 0 }
        @{ Label = 'a folder Users may add files to'; Sddl = 'O:BAD:P(A;OICI;FA;;;BA)(A;CI;0x100116;;;BU)'; Count = 1 }
        @{ Label = 'a folder everyone controls'; Sddl = 'O:BAD:P(A;OICI;GA;;;WD)'; Count = 1 }
        @{ Label = 'a folder owned by a user'; Sddl = 'O:BUD:P(A;OICI;FA;;;BA)'; Count = 1 }
    ) {
        $security = [System.Security.AccessControl.DirectorySecurity]::new()
        $security.SetSecurityDescriptorSddlForm($Sddl)
        @(Get-StagingSecurityProblem -Security $security).Count | Should -Be $Count
    }

    It 'tells the log of Windows PowerShell from the one of PowerShell 7' {
        Test-WindowsPowerShellLog -Line 'x', 'PowerShell: 5.1.26100.1' | Should -BeTrue
        Test-WindowsPowerShellLog -Line 'PowerShell: 7.6.1', '[x] [Info] PowerShell version: 5.1' | Should -BeFalse
    }

    It 'writes a duration in hours, minutes and seconds' {
        Format-DeploymentDuration -Label 'deployment' -Duration ([timespan]::FromSeconds(605)) |
            Should -Be "Duration of the deployment 'deployment': 00:10:05"
    }
}

Describe 'Guest acceptance root' {
    It 'refuses an empty root instead of testing the checkout' {
        $ast = script:Get-ScriptAst 'Test-GuestAcceptance.ps1'
        $parameter = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'RootPath' }
        $parameter.Attributes.TypeName.Name | Should -Contain 'ValidateNotNullOrEmpty'
    }
}

Describe 'Downloaded release extraction' {
    BeforeAll {
        $script:Expand = Join-Path $script:RepoRoot 'Tools\Expand-DownloadedRelease.ps1'
        $source = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'payload\Modules')
        Set-Content -LiteralPath (Join-Path $source 'a.psm1') -Value 'a'
        $script:Artifact = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'artifact')
        $script:Zip = Join-Path $script:Artifact 'WinForge_v1.zip'
        Compress-Archive -Path (Join-Path $TestDrive 'payload\*') -DestinationPath $script:Zip
        $script:Hash = (Get-FileHash -LiteralPath $script:Zip -Algorithm SHA256).Hash
    }

    It 'refuses an archive that differs from its checksum' {
        Set-Content -LiteralPath "$($script:Zip).sha256" -Value "$('0' * 64)  WinForge_v1.zip"
        $destination = Join-Path $TestDrive 'refused'
        { & $script:Expand -ArtifactDirectory $script:Artifact -Destination $destination } | Should -Throw '*Checksum mismatch*'
        $destination | Should -Not -Exist
    }

    It 'marks every extracted file as downloaded, into a path with a space' {
        Set-Content -LiteralPath "$($script:Zip).sha256" -Value "$($script:Hash)  WinForge_v1.zip"
        $destination = Join-Path $TestDrive 'release package'
        $null = & $script:Expand -ArtifactDirectory $script:Artifact -Destination $destination
        Get-Content -LiteralPath (Join-Path $destination 'Modules\a.psm1') -Stream 'Zone.Identifier' -Raw | Should -Match 'ZoneId=3'
    }
}
