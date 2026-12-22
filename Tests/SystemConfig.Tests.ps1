<#
.SYNOPSIS
    Pester tests for SystemConfig module

.DESCRIPTION
    Comprehensive unit tests for WinForge SystemConfig v2.5.0
    Tests system configuration functions for Explorer, Taskbar, Network, etc.

.NOTES
    Author: Julien Bombled
    Version: 2.5.0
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

BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\Modules'
    $script:SysConfigPath = Join-Path $script:ModuleRoot 'SystemConfig.psm1'
    $script:CorePath = Join-Path $PSScriptRoot '..\Core\Core.psm1'

    # Import Localization first (provides Get-LocalizedString / t alias)
    $script:LocalizationPath = Join-Path $PSScriptRoot '..\Core\Localization.psm1'
    if (Test-Path $script:LocalizationPath) {
        Import-Module $script:LocalizationPath -Force -ErrorAction Stop
        Initialize-Localization -Locale 'en'
    }

    # Import Core (provides Write-Status)
    if (Test-Path $script:CorePath) {
        Import-Module $script:CorePath -Force -ErrorAction Stop
    }

    Import-Module $script:SysConfigPath -Force -ErrorAction Stop
}

Describe 'SystemConfig Module' {
    Context 'Module Loading' {
        It 'Should load without errors' {
            { Import-Module $script:SysConfigPath -Force } | Should -Not -Throw
        }

        It 'Should export Set-RegistryValue function' {
            Get-Command Set-RegistryValue -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-ExplorerConfiguration function' {
            Get-Command Set-ExplorerConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-TaskbarConfiguration function' {
            Get-Command Set-TaskbarConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-NetworkConfiguration function' {
            Get-Command Set-NetworkConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-PrivacyConfiguration function' {
            Get-Command Set-PrivacyConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-PerformanceConfiguration function' {
            Get-Command Set-PerformanceConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-SecurityConfiguration function' {
            Get-Command Set-SecurityConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'Should export Set-SystemConfiguration function' {
            Get-Command Set-SystemConfiguration -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Set-RegistryValue' {
        It 'Should have required parameters' {
            $cmd = Get-Command Set-RegistryValue
            $cmd.Parameters.ContainsKey('Path') | Should -BeTrue
            $cmd.Parameters.ContainsKey('Name') | Should -BeTrue
            $cmd.Parameters.ContainsKey('Value') | Should -BeTrue
        }

        It 'Should have Type parameter with valid set' {
            $cmd = Get-Command Set-RegistryValue
            $cmd.Parameters.ContainsKey('Type') | Should -BeTrue
        }

        It 'Should return boolean' {
            # Test in a safe HKCU location
            $testPath = 'HKCU:\Software\WinForgeTest'
            try {
                $result = Set-RegistryValue -Path $testPath -Name 'TestValue' -Value 1 -Type DWord
                $result | Should -BeOfType [bool]
            }
            finally {
                Remove-Item $testPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should create registry path if not exists' {
            $testPath = "HKCU:\Software\WinForgeTest_$(Get-Random)"
            try {
                Set-RegistryValue -Path $testPath -Name 'TestValue' -Value 1 -Type DWord
                Test-Path $testPath | Should -BeTrue
            }
            finally {
                Remove-Item $testPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should set DWORD values correctly' {
            $testPath = "HKCU:\Software\WinForgeTest_$(Get-Random)"
            try {
                Set-RegistryValue -Path $testPath -Name 'DWordTest' -Value 42 -Type DWord
                $value = Get-ItemProperty -Path $testPath -Name 'DWordTest'
                $value.DWordTest | Should -Be 42
            }
            finally {
                Remove-Item $testPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should set String values correctly' {
            $testPath = "HKCU:\Software\WinForgeTest_$(Get-Random)"
            try {
                Set-RegistryValue -Path $testPath -Name 'StringTest' -Value 'TestString' -Type String
                $value = Get-ItemProperty -Path $testPath -Name 'StringTest'
                $value.StringTest | Should -Be 'TestString'
            }
            finally {
                Remove-Item $testPath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Set-ExplorerConfiguration' {
        BeforeEach {
            Mock Set-RegistrySettingFromConfig { return $true } -ModuleName SystemConfig
            Mock Stop-Process { } -ModuleName SystemConfig
            Mock Start-Sleep { } -ModuleName SystemConfig
        }

        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-ExplorerConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            # Empty config should not throw
            { Set-ExplorerConfiguration -Config @{} } | Should -Not -Throw
            Should -Invoke Stop-Process -ModuleName SystemConfig -Times 1 -Exactly
        }

        It 'Should process ShowHiddenFiles setting' {
            $config = @{ ShowHiddenFiles = $false }
            { Set-ExplorerConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-RegistrySettingFromConfig -ModuleName SystemConfig -Times 0 -ParameterFilter {
                $Group -eq 'Explorer' -and $Setting -eq 'Hidden'
            }

            $config = @{ ShowHiddenFiles = $true }
            { Set-ExplorerConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-RegistrySettingFromConfig -ModuleName SystemConfig -Times 1 -ParameterFilter {
                $Group -eq 'Explorer' -and $Setting -eq 'Hidden' -and $Enable -eq $true
            }
        }

        It 'Should process ShowFileExtensions setting' {
            $config = @{ ShowFileExtensions = $false }
            { Set-ExplorerConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-RegistrySettingFromConfig -ModuleName SystemConfig -Times 0 -ParameterFilter {
                $Group -eq 'Explorer' -and $Setting -eq 'HideFileExt'
            }

            $config = @{ ShowFileExtensions = $true }
            { Set-ExplorerConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-RegistrySettingFromConfig -ModuleName SystemConfig -Times 1 -ParameterFilter {
                $Group -eq 'Explorer' -and $Setting -eq 'HideFileExt' -and $Enable -eq $true
            }
        }
    }

    Context 'Set-TaskbarConfiguration' {
        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-TaskbarConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            { Set-TaskbarConfiguration -Config @{} } | Should -Not -Throw
        }
    }

    Context 'Set-NetworkConfiguration' {
        BeforeEach {
            Mock Get-NetAdapter {
                @(
                    [PSCustomObject]@{
                        Name = 'Mock Ethernet'
                        Status = 'Up'
                        InterfaceType = 'Ethernet'
                        InterfaceIndex = 12
                        HardwareInterface = $true
                    }
                )
            } -ModuleName SystemConfig

            Mock Set-DnsClientServerAddress { } -ModuleName SystemConfig
            Mock Set-RegistrySettingFromConfig { return $true } -ModuleName SystemConfig
            Mock Test-DomainJoined { $false } -ModuleName SystemConfig
            Mock Get-NetRoute { [PSCustomObject]@{ NextHop = '192.0.2.254' } } -ModuleName SystemConfig
            Mock Get-DnsClientServerAddress { [PSCustomObject]@{ ServerAddresses = @('192.0.2.1') } } -ModuleName SystemConfig
        }

        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-NetworkConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            { Set-NetworkConfiguration -Config @{} } | Should -Not -Throw
        }

        It 'Should handle DNS configuration with valid IPs' {
            # Just test parsing, not actual application (requires admin)
            $config = @{ DnsServers = @('8.8.8.8', '8.8.4.4') }
            { Set-NetworkConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-DnsClientServerAddress -ModuleName SystemConfig -Times 1 -Exactly -ParameterFilter {
                $InterfaceIndex -eq 12 -and @($ServerAddresses).Count -eq 2
            }
        }

        It 'Should handle DNS configuration with string format' {
            $config = @{ DnsServers = '8.8.8.8,8.8.4.4' }
            { Set-NetworkConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-DnsClientServerAddress -ModuleName SystemConfig -Times 1 -Exactly -ParameterFilter {
                $InterfaceIndex -eq 12 -and @($ServerAddresses).Count -eq 2
            }
        }

        It 'Should handle invalid DNS gracefully' {
            $config = @{ DnsServers = @('invalid') }
            { Set-NetworkConfiguration -Config $config } | Should -Not -Throw
            Should -Invoke Set-DnsClientServerAddress -ModuleName SystemConfig -Times 0 -Exactly
        }
    }

    Context 'Set-PrivacyConfiguration' {
        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-PrivacyConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            { Set-PrivacyConfiguration -Config @{} } | Should -Not -Throw
        }
    }

    Context 'Set-PerformanceConfiguration' {
        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-PerformanceConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            { Set-PerformanceConfiguration -Config @{} } | Should -Not -Throw
        }
    }

    Context 'Set-SecurityConfiguration' {
        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-SecurityConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should handle empty configuration' {
            { Set-SecurityConfiguration -Config @{} } | Should -Not -Throw
        }
    }

    Context 'Set-SystemConfiguration' {
        It 'Should accept Config parameter' {
            $cmd = Get-Command Set-SystemConfiguration
            $cmd.Parameters.ContainsKey('Config') | Should -BeTrue
        }

        It 'Should have CmdletBinding' {
            $cmd = Get-Command Set-SystemConfiguration
            $cmd.CmdletBinding | Should -BeTrue
        }
    }
}

Describe 'SystemConfig Integration Tests' {
    Context 'Registry Operations' {
        It 'Should perform multiple registry operations safely' {
            $testPath = "HKCU:\Software\WinForgeMultiTest_$(Get-Random)"
            try {
                Set-RegistryValue -Path $testPath -Name 'Value1' -Value 1 -Type DWord
                Set-RegistryValue -Path $testPath -Name 'Value2' -Value 2 -Type DWord
                Set-RegistryValue -Path $testPath -Name 'Value3' -Value 'test' -Type String

                $values = Get-ItemProperty -Path $testPath
                $values.Value1 | Should -Be 1
                $values.Value2 | Should -Be 2
                $values.Value3 | Should -Be 'test'
            }
            finally {
                Remove-Item $testPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'SystemConfig section handling' {
    BeforeEach {
        foreach ($section in 'Explorer', 'Taskbar', 'Network', 'Privacy', 'Performance', 'Security') {
            Mock -ModuleName SystemConfig -CommandName "Set-${section}Configuration" -MockWith { }
        }
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }
    }

    It 'Accepts a configuration with missing sections' {
        Set-StrictMode -Version Latest
        { Set-SystemConfiguration -Config @{ Privacy = @{ DisableTelemetry = $true } } } | Should -Not -Throw

        Should -Invoke -ModuleName SystemConfig -CommandName Set-PrivacyConfiguration -Times 1 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-ExplorerConfiguration -Times 0 -Exactly
    }

    It 'Runs the following sections after a failing one and reports the failure' {
        Mock -ModuleName SystemConfig -CommandName Set-TaskbarConfiguration -MockWith { throw 'boom' }

        { Set-SystemConfiguration -Config @{ Taskbar = @{ HideChat = $true }; Security = @{ Firewall = $true } } } |
            Should -Throw -ExpectedMessage '*Taskbar*'

        Should -Invoke -ModuleName SystemConfig -CommandName Set-SecurityConfiguration -Times 1 -Exactly
    }

    It 'Warns once about unknown sections and keys without failing' {
        $config = @{ Compliance = @{ LogRetentionDays = 90 }; Security = @{ EnableBitLocker = $true; Firewall = $true } }

        { Set-SystemConfiguration -Config $config } | Should -Not -Throw
        { Set-SystemConfiguration -Config $config } | Should -Not -Throw

        Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 1 -Exactly -ParameterFilter {
            $Level -eq 'Warning' -and $Message -like '*Security.EnableBitLocker*' }
        Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 1 -Exactly -ParameterFilter {
            $Level -eq 'Warning' -and $Message -like "*section 'Compliance'*" }
    }

    It 'Supports every key of every shipped profile' {
        $supported = Get-SupportedSystemConfigKey
        $unsupported = foreach ($file in Get-ChildItem -Path (Join-Path $PSScriptRoot '..\Profiles') -Filter '*.json') {
            $profileData = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not $profileData.PSObject.Properties['SystemConfig']) { continue }
            foreach ($section in $profileData.SystemConfig.PSObject.Properties) {
                foreach ($key in $section.Value.PSObject.Properties) {
                    if (-not $supported.Contains($section.Name) -or $supported[$section.Name] -notcontains $key.Name) {
                        "$($file.BaseName): $($section.Name).$($key.Name)"
                    }
                }
            }
        }

        @($unsupported) | Should -BeNullOrEmpty
    }

    It 'Lists only keys that the module reads' {
        $source = Get-Content -LiteralPath $script:SysConfigPath -Raw
        $supported = Get-SupportedSystemConfigKey
        foreach ($section in $supported.Keys) {
            foreach ($key in $supported[$section]) {
                $source | Should -Match "ContainsKey\('$key'\)"
            }
        }
    }
}

Describe 'SystemConfig values that change nothing' {
    It 'Sets no DNS server and touches no service for an empty list and a false switch' {
        Mock -ModuleName SystemConfig -CommandName Get-NetAdapter -MockWith { throw 'must not be called' }
        Mock -ModuleName SystemConfig -CommandName Get-Service -MockWith { throw 'must not be called' }
        Mock -ModuleName SystemConfig -CommandName Set-Service -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }

        Set-NetworkConfiguration -Config @{ DnsServers = @() }
        Set-PerformanceConfiguration -Config @{ OptimizeServices = $false }

        Should -Invoke -ModuleName SystemConfig -CommandName Get-NetAdapter -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Get-Service -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-Service -Times 0 -Exactly
    }
}

Describe 'SystemConfig applies, reports and records' {
    BeforeAll {
        # Every command that would touch this machine is mocked
        $script:AllSettings = @{
            Explorer    = @{ ShowHiddenFiles = $true; ShowLibraries = $true; DeveloperMode = $true }
            Taskbar     = @{ DisableWidgets = $true; StartAlignment = 'left'; SearchMode = 'hidden' }
            Network     = @{ QoSOptimization = $true }
            Privacy     = @{ MinimalDataCollection = $true; DisableActivityHistory = $true }
            Performance = @{ DisableVisualEffects = $true; GameMode = $true }
            Security    = @{ DeveloperMode = $true }
        }
    }

    BeforeEach {
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-RegistryValue -MockWith { $true }
        Mock -ModuleName SystemConfig -CommandName Stop-Process -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-Service -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Stop-Service -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-NetFirewallProfile -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Invoke-PowerPlanActivation -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Get-ActivePowerPlan -MockWith { 'plan-guid' }
        Mock -ModuleName SystemConfig -CommandName Get-Service -MockWith { [pscustomobject]@{ Name = $Name; StartType = 'Automatic'; Status = 'Running' } }
        Mock -ModuleName SystemConfig -CommandName Get-NetAdapter -MockWith { [pscustomobject]@{ Name = 'Lab'; Status = 'Up'; InterfaceType = 6; InterfaceIndex = 12; InterfaceGuid = '{0}'; HardwareInterface = $true } }
        Mock -ModuleName SystemConfig -CommandName Get-DnsClientServerAddress -MockWith { [pscustomobject]@{ ServerAddresses = @('192.0.2.1') } }
        Mock -ModuleName SystemConfig -CommandName Get-NetFirewallProfile -MockWith { [pscustomobject]@{ Name = 'Public'; Enabled = 'False' } }
        Mock -ModuleName SystemConfig -CommandName Test-DomainJoined -MockWith { $false }
        Mock -ModuleName SystemConfig -CommandName Get-NetRoute -MockWith { [pscustomobject]@{ NextHop = '192.0.2.254' } }
        Mock -ModuleName SystemConfig -CommandName Test-ServiceDelayedStart -MockWith { $false }
    }

    It 'Writes the real registry settings of the <Section> section' -ForEach @(
        @{ Section = 'Explorer' }, @{ Section = 'Taskbar' }, @{ Section = 'Network' },
        @{ Section = 'Privacy' }, @{ Section = 'Performance' }, @{ Section = 'Security' }
    ) {
        { Set-SystemConfiguration -Config @{ $Section = $script:AllSettings[$Section] } } | Should -Not -Throw

        Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -ParameterFilter { $Path -like 'HK*:\*' }
    }

    It 'Fails a section whose write fails, names the setting and logs no success' {
        Mock -ModuleName SystemConfig -CommandName Set-RegistryValue -MockWith { $false }

        { Set-SystemConfiguration -Config @{ Taskbar = @{ DisableWidgets = $true } } } |
            Should -Throw -ExpectedMessage '*Taskbar.AllowNewsAndInterests*'

        Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 0 -Exactly -ParameterFilter { $Message -eq 'Taskbar configuration applied' }
    }

    It 'Logs no success for a section that applied nothing' {
        Set-PrivacyConfiguration -Config @{ DisableTelemetry = $false }

        Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 0 -Exactly -ParameterFilter { $Level -eq 'Success' }
    }

    It 'Lists DNS, services and firewall first, with the service names, and changes nothing' {
        $config = @{
            Explorer    = @{ ShowHiddenFiles = $true; ShowFileExtensions = $false }
            Network     = @{ DnsServers = @('9.9.9.9', '1.1.1.1') }
            Performance = @{ OptimizeServices = $true }
            Security    = @{ Firewall = $true; WindowsDefender = $true }
        }

        $plan = @(Get-SystemChangePlan -Config $config)

        $plan[0] | Should -BeLike 'Network.DnsServers = 9.9.9.9, 1.1.1.1 : *'
        $plan[2] | Should -BeLike 'Performance.OptimizeServices = True : *'
        $plan[3] | Should -BeLike '*MapsBroker*XblAuthManager*'
        $plan[4] | Should -BeLike '*WSearch*SysMain*'
        $plan[5] | Should -BeLike 'Security.Firewall = True : *'
        $plan[6] | Should -BeLike 'Explorer.ShowHiddenFiles = True : *'
        $plan -join ' ' | Should -Not -Match 'ShowFileExtensions|WindowsDefender|\[sysconfig'
        Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-Service -Times 0 -Exactly
    }

    It 'Has a plain-words description of every applied key in both languages' {
        $supported = Get-SupportedSystemConfigKey
        foreach ($language in 'en', 'fr') {
            $locale = Get-Content -LiteralPath (Join-Path $PSScriptRoot "..\Config\Locales\$language.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($section in $supported.Keys) {
                foreach ($key in ($supported[$section] | Where-Object { $_ -ne 'WindowsDefender' })) {
                    $locale.sysconfig.plan.$section.$key | Should -Not -BeNullOrEmpty -Because "$language $section.$key"
                }
            }
        }
    }

    It 'Records DNS per adapter, service start types and the firewall before any change' {
        $config = @{ Network = @{ DnsServers = @('9.9.9.9') }; Performance = @{ OptimizeServices = $true }; Security = @{ Firewall = $true } }

        $state = @(Get-SystemConfigPreviousState -Config $config) -join "`n"

        $state | Should -Match "adapter 'Lab' \(index 12\), automatic \(DHCP\): 192\.0\.2\.1"
        $state | Should -Match 'service MapsBroker: start type Automatic, Running'
        $state | Should -Match 'firewall profile Public: enabled False'
        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-Service -Times 0 -Exactly
    }
}

Describe 'SystemConfig refusals and safety' {
    BeforeAll {
        $script:DenyKey = "HKCU:\Software\WinForge\Tests\Deny-$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $script:DenyKey -Force -ErrorAction Stop | Out-Null
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $script:DenyRule = New-Object System.Security.AccessControl.RegistryAccessRule($user, 'SetValue,CreateSubKey', 'Deny')
        # Set-Acl asks for write access, which the rule denies: change the list only
        function Edit-DenyRule {
            param([switch]$Remove)
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey(($script:DenyKey -replace '^HKCU:\\', ''),
                [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
                [System.Security.AccessControl.RegistryRights]'ChangePermissions,ReadPermissions')
            try {
                $acl = $key.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Access)
                if ($Remove) { $acl.RemoveAccessRuleSpecific($script:DenyRule) } else { $acl.AddAccessRule($script:DenyRule) }
                $key.SetAccessControl($acl)
            } finally {
                $key.Close()
            }
        }
        Edit-DenyRule
    }

    AfterAll {
        Edit-DenyRule -Remove
        Remove-Item -LiteralPath $script:DenyKey -Recurse -Force
        foreach ($parent in 'HKCU:\Software\WinForge\Tests', 'HKCU:\Software\WinForge') {
            $key = Get-Item -LiteralPath $parent -ErrorAction SilentlyContinue
            if ($key -and $key.SubKeyCount -eq 0 -and $key.ValueCount -eq 0) {
                Remove-Item -LiteralPath $parent -ErrorAction SilentlyContinue
            }
        }
    }

    BeforeEach {
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }
    }

    It 'Returns false when Windows refuses the <Name>, whatever the caller preference' -ForEach @(
        @{ Name = 'value'; Child = '' }
        @{ Name = 'key'; Child = '\Sub' }
    ) {
        $ErrorActionPreference = 'Continue'

        Set-RegistryValue -Path "$script:DenyKey$Child" -Name 'Refused' -Value 1 2>$null | Should -BeFalse
    }

    It 'Gives every changing command of <Module> an explicit error action' -ForEach @(
        @{ Module = 'SystemConfig' }, @{ Module = 'StartMenuLayout' }
    ) {
        $path = Join-Path $PSScriptRoot "..\Modules\$Module.psm1"
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $names = 'New-Item', 'New-ItemProperty', 'Set-ItemProperty', 'Remove-Item', 'Copy-Item', 'Move-Item',
            'Out-File', 'Set-Content', 'Set-Service', 'Stop-Service', 'Set-DnsClientServerAddress',
            'Set-NetFirewallProfile', 'Get-NetAdapter', 'Stop-Process', 'Start-Process'
        $missing = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true) |
            Where-Object { $names -contains $_.GetCommandName() -and $_.Extent.Text -notmatch '-ErrorAction' } |
            ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.GetCommandName())" }

        @($missing) | Should -BeNullOrEmpty
    }

    It 'Records the previous value, or its absence, before changing a registry value' {
        $key = "HKCU:\Software\WinForge\Tests\Record-$([guid]::NewGuid().ToString('N'))"
        try {
            Set-RegistryValue -Path $key -Name 'Sample' -Value 1 | Should -BeTrue
            Set-RegistryValue -Path $key -Name 'Sample' -Value 2 | Should -BeTrue

            Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 1 -Exactly -ParameterFilter {
                $Message -like "Before the change, registry $key\Sample : did not exist" }
            Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -Times 1 -Exactly -ParameterFilter {
                $Message -like "Before the change, registry $key\Sample : DWord 1" }
        } finally {
            Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'SystemConfig widgets, DNS, accounts and values' {
    BeforeEach {
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-RegistryValue -MockWith { $true }
        Mock -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Invoke-PowerPlanActivation -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-Service -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-NetFirewallProfile -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Get-NetAdapter -MockWith {
            foreach ($row in @(
                    @{ Name = 'Lan'; Index = 1; Description = 'Intel Ethernet'; Type = 6; Hardware = $true }
                    @{ Name = 'Wifi'; Index = 2; Description = 'Intel Wi-Fi'; Type = 71; Hardware = $true }
                    @{ Name = 'Work'; Index = 3; Description = 'WireGuard Tunnel'; Type = 53; Hardware = $false }
                    @{ Name = 'Isolated'; Index = 4; Description = 'Virtual Switch'; Type = 6; Hardware = $true }
                    @{ Name = 'Link'; Index = 5; Description = 'Miniport'; Type = 131; Hardware = $false })) {
                [pscustomobject]@{ Name = $row.Name; Status = 'Up'; InterfaceType = $row.Type; InterfaceIndex = $row.Index; InterfaceDescription = $row.Description; InterfaceGuid = '{0}'; HardwareInterface = $row.Hardware }
            }
        }
        Mock -ModuleName SystemConfig -CommandName Get-NetRoute -MockWith {
            if ($InterfaceIndex -ne 4) { [pscustomobject]@{ NextHop = '192.0.2.254' } }
        }
        Mock -ModuleName SystemConfig -CommandName Get-DnsClientServerAddress -MockWith { [pscustomobject]@{ ServerAddresses = @('192.0.2.1') } }
        Mock -ModuleName SystemConfig -CommandName Test-DomainJoined -MockWith { $false }
        $script:Dns = @{ Network = @{ DnsServers = @('9.9.9.9') } }
    }

    It 'Hides widgets through the machine policy' {
        Set-TaskbarConfiguration -Config @{ DisableWidgets = $true }

        Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -Times 1 -Exactly -ParameterFilter {
            $Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' -and $Name -eq 'AllowNewsAndInterests' -and $Value -eq 0 -and $Type -eq 'DWord' }
    }

    It 'Changes only adapters that are up, have a gateway and are no tunnel, and lists them' {
        Set-SystemConfiguration -Config $script:Dns

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 2 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly -ParameterFilter { $InterfaceIndex -gt 2 }
        @(Get-SystemChangePlan -Config $script:Dns) -join "`n" | Should -Match 'Lan, Wifi(?!,)'
    }

    It 'Records and changes the other adapters when one cannot be read' {
        Mock -ModuleName SystemConfig -CommandName Get-DnsClientServerAddress -ParameterFilter { $InterfaceIndex -eq 1 } -MockWith { throw 'no IPv4' }

        @(Get-SystemConfigPreviousState -Config $script:Dns) -join "`n" | Should -Match "adapter 'Wifi' \(index 2\)"
        { Set-SystemConfiguration -Config $script:Dns } | Should -Throw -ExpectedMessage '*Lan*'

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 1 -Exactly -ParameterFilter { $InterfaceIndex -eq 2 }
        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly -ParameterFilter { $InterfaceIndex -eq 1 }
    }

    It 'Skips, without failing, the DNS of a domain-joined computer' {
        Mock -ModuleName SystemConfig -CommandName Test-DomainJoined -MockWith { $true }

        { Set-SystemConfiguration -Config $script:Dns } | Should -Not -Throw

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly
        @(Get-SystemConfigSkipped) -join ' ' | Should -Match 'DnsServers.*domain'
        @(Get-SystemChangePlan -Config $script:Dns) -join ' ' | Should -Match 'domain'
    }

    It 'Fails the configuration on a DNS list without a valid IPv4 address' {
        { Set-SystemConfiguration -Config @{ Network = @{ DnsServers = @('999.1.1.1', 'dns.example') } } } |
            Should -Throw -ExpectedMessage '*Network*DnsServers*'

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Write-Status -ParameterFilter { $Level -eq 'Error' }
    }

    It 'Sends small packets without waiting on the eligible adapters only' {
        Mock -ModuleName SystemConfig -CommandName Test-DomainJoined -MockWith { $true }

        Set-SystemConfiguration -Config @{ Network = @{ GamingOptimizations = $true } }

        foreach ($valueName in 'TcpAckFrequency', 'TCPNoDelay') {
            Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -Times 2 -Exactly -ParameterFilter {
                $Path -eq 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\{0}' -and
                $Name -eq $valueName -and $Value -eq 1 -and $Type -eq 'DWord' }
        }
        @(Get-SystemChangePlan -Config @{ Network = @{ GamingOptimizations = $true } }) -join "`n" |
            Should -Match '(?s)(without waiting|sans attendre).*(restart|redémarrage|red\S+marrage).*Lan, Wifi(?!,)'
    }

    It 'Fails when no adapter is eligible' {
        Mock -ModuleName SystemConfig -CommandName Get-NetRoute -MockWith { }

        { Set-NetworkConfiguration -Config @{ DnsServers = @('9.9.9.9') } } | Should -Throw -ExpectedMessage '*DnsServers*'
    }

    It 'Rejects the unknown <Key> by name' -ForEach @(
        @{ Command = 'Set-PerformanceConfiguration'; Key = 'PowerPlan' }
        @{ Command = 'Set-TaskbarConfiguration'; Key = 'SearchMode' }
        @{ Command = 'Set-TaskbarConfiguration'; Key = 'StartAlignment' }
    ) {
        { & $Command -Config @{ $Key = 'bogus' } } | Should -Throw -ExpectedMessage "*$Key*bogus*"

        Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -Times 0 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Invoke-PowerPlanActivation -Times 0 -Exactly
    }

    It 'Accepts the schema value search_box as the search box' {
        Set-TaskbarConfiguration -Config @{ SearchMode = 'search_box' }

        Should -Invoke -ModuleName SystemConfig -CommandName Set-RegistryValue -ParameterFilter { $Name -eq 'SearchboxTaskbarMode' -and $Value -eq 2 }
    }

    It 'Names the account that receives the per-user settings' {
        Mock -ModuleName SystemConfig -CommandName Get-DeploymentAccountName -MockWith { 'LAB\admin' }

        @(Get-SystemChangePlan -Config @{ Explorer = @{ ShowHiddenFiles = $true } }) -join ' ' | Should -Match 'LAB\\admin'
    }

    It 'Warns when the desktop belongs to <Desktop>: <Expected>' -ForEach @(
        @{ Desktop = 'LAB\user'; Expected = $true }
        @{ Desktop = 'LAB\admin'; Expected = $false }
        @{ Desktop = $null; Expected = $false }
    ) {
        Mock -ModuleName SystemConfig -CommandName Get-DeploymentAccountName -MockWith { 'LAB\admin' }
        Mock -ModuleName SystemConfig -CommandName Get-DesktopUserName -MockWith { $Desktop }

        [bool](Get-SystemConfigAccountWarning) | Should -Be $Expected
    }

    It 'Records the delayed start of a service' {
        Mock -ModuleName SystemConfig -CommandName Get-Service -MockWith { [pscustomobject]@{ Name = $Name; StartType = 'Automatic'; Status = 'Running' } }
        Mock -ModuleName SystemConfig -CommandName Test-ServiceDelayedStart -MockWith { $Name -eq 'WSearch' }

        $state = @(Get-SystemConfigPreviousState -Config @{ Performance = @{ OptimizeServices = $true } }) -join "`n"

        $state | Should -Match 'service WSearch: start type Automatic \(delayed start\), Running'
        $state | Should -Match 'service MapsBroker: start type Automatic, Running'
    }

    It 'Has no setting that Windows ignores, and describes telemetry truthfully' {
        $settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Config\SystemSettings.json') -Raw
        $settings | Should -Not -Match 'TcpipParameters|ShowStatusColumn|TaskbarDa'
        $unknown = @(Test-SystemConfigKey -Config @{ Network = @{ DeveloperOptimizations = $true } })
        $unknown.Count | Should -Be 1
        @(Get-SystemChangePlan -Config @{ Privacy = @{ DisableTelemetry = $true } }) -join ' ' |
            Should -Match 'minimum that this Windows edition allows|minimum que cette \S+dition de Windows autorise'
    }
}

Describe 'SystemConfig invalid values and adapter choice' {
    BeforeEach {
        Mock -ModuleName SystemConfig -CommandName Write-Status -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Set-RegistryValue -MockWith { $true }
        Mock -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Invoke-PowerPlanActivation -MockWith { }
        Mock -ModuleName SystemConfig -CommandName Test-DomainJoined -MockWith { $false }
        Mock -ModuleName SystemConfig -CommandName Get-NetRoute -MockWith { [pscustomobject]@{ NextHop = '192.0.2.254' } }
        Mock -ModuleName SystemConfig -CommandName Get-DnsClientServerAddress -MockWith { [pscustomobject]@{ ServerAddresses = @('192.0.2.1') } }
        Mock -ModuleName SystemConfig -CommandName Get-NetAdapter -MockWith {
            foreach ($row in @(
                    @{ Name = 'Ethernet'; Index = 1; Description = 'Intel Ethernet'; Hardware = $true }
                    @{ Name = 'vEthernet (External)'; Index = 2; Description = 'Hyper-V Virtual Ethernet Adapter'; Hardware = $false }
                    @{ Name = 'Ethernet 3'; Index = 3; Description = 'Zscaler Network Adapter'; Hardware = $false })) {
                [pscustomobject]@{ Name = $row.Name; Status = 'Up'; InterfaceType = 6; InterfaceIndex = $row.Index; InterfaceDescription = $row.Description; InterfaceGuid = '{0}'; HardwareInterface = $row.Hardware }
            }
        }
    }

    It 'Changes physical and Hyper-V external adapters, never an unknown virtual one' {
        Set-SystemConfiguration -Config @{ Network = @{ DnsServers = @('9.9.9.9') } }

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 2 -Exactly
        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 0 -Exactly -ParameterFilter { $InterfaceIndex -eq 3 }
    }

    It 'Applies the valid DNS servers and fails on each rejected entry' {
        { Set-SystemConfiguration -Config @{ Network = @{ DnsServers = @('9.9.9.9', 'fe80::1', 'bogus') } } } |
            Should -Throw -ExpectedMessage '*fe80::1*bogus*'

        Should -Invoke -ModuleName SystemConfig -CommandName Set-DnsClientServerAddress -Times 2 -Exactly -ParameterFilter {
            @($ServerAddresses).Count -eq 1 -and $ServerAddresses[0] -eq '9.9.9.9' }
    }

    It 'Names the DNS failure and the other network failure together' {
        Mock -ModuleName SystemConfig -CommandName Set-RegistryValue -MockWith { $false }

        { Set-SystemConfiguration -Config @{ Network = @{ DnsServers = @('bogus'); QoSOptimization = $true } } } |
            Should -Throw -ExpectedMessage '*NonBestEffortLimit*DnsServers*'
    }

    It 'Marks invalid values in the list of changes' {
        $plan = @(Get-SystemChangePlan -Config @{
                Network     = @{ DnsServers = @('9.9.9.9', 'bogus') }
                Performance = @{ PowerPlan = 'Turbo' }
                Taskbar     = @{ SearchMode = 'huge'; StartAlignment = 'left' }
            }) -join "`n"

        $invalid = '(?i)(invalid|invalide)'
        $plan | Should -Match "$invalid[^`n]*: bogus"
        $plan | Should -Match "PowerPlan = Turbo[^`n]*$invalid"
        $plan | Should -Match "SearchMode = huge[^`n]*$invalid"
        $plan | Should -Not -Match "StartAlignment = left[^`n]*$invalid"
    }
}
