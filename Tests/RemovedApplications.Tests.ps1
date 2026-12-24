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

# Applications removed from the catalogue, those added with them, and name matching

BeforeDiscovery {
    $script:RemovedCases = @(
        @{ Id = 'AzureDataStudio'; Reason = 'discontinued'; Replacement = 'VSCode' }
        @{ Id = 'Hyper'; Reason = 'discontinued'; Replacement = 'WindowsTerminal' }
        @{ Id = 'MicrosoftAIShell'; Reason = 'discontinued'; Replacement = '' }
        @{ Id = 'ProcessHacker'; Reason = 'discontinued'; Replacement = 'SystemInformer' }
        @{ Id = 'YubiKeyManager'; Reason = 'discontinued'; Replacement = 'YubicoAuthenticator' }
        @{ Id = 'ImgBurn'; Reason = 'installer_offers'; Replacement = '' }
        @{ Id = 'FileZilla'; Reason = 'installer_offers'; Replacement = 'WinSCP' }
        @{ Id = 'DotNetFramework48'; Reason = 'not_needed'; Replacement = '' }
        @{ Id = 'MicrosoftPCManager'; Reason = 'not_needed'; Replacement = '' }
    )
    $script:AddedCases = @(
        @{ Id = 'NAPS2'; Winget = 'Cyanfish.NAPS2'; Method = 'File'; Path = '%ProgramFiles%\NAPS2\NAPS2.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Joplin'; Winget = 'Joplin.Joplin'; Method = 'File'; Path = '%ProgramFiles%\Joplin\Joplin.exe'; Alternate = '%LOCALAPPDATA%\Programs\Joplin\Joplin.exe'; VersionKey = '' }
        @{ Id = 'Handy'; Winget = 'cjpais.Handy'; Method = 'File'; Path = '%LOCALAPPDATA%\Handy\handy.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Vibe'; Winget = 'Thewh1teagle.vibe'; Method = 'Registry'; Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\vibe'; Alternate = ''; VersionKey = 'DisplayVersion' }
        @{ Id = 'Shotcut'; Winget = 'Meltytech.Shotcut'; Method = 'File'; Path = '%ProgramFiles%\Shotcut\shotcut.exe'; Alternate = '%LOCALAPPDATA%\Programs\Shotcut\shotcut.exe'; VersionKey = '' }
        @{ Id = 'SubtitleEdit'; Winget = 'Nikse.SubtitleEdit'; Method = 'File'; Path = '%ProgramFiles%\Subtitle Edit\SubtitleEdit.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Krita'; Winget = 'KDE.Krita'; Method = 'File'; Path = '%ProgramFiles%\Krita (x64)\bin\krita.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Darktable'; Winget = 'darktable.darktable'; Method = 'File'; Path = '%ProgramFiles%\darktable\bin\darktable.exe'; Alternate = '%LOCALAPPDATA%\Programs\darktable\bin\darktable.exe'; VersionKey = '' }
        @{ Id = 'BulkCrapUninstaller'; Winget = 'Klocman.BulkCrapUninstaller'; Method = 'File'; Path = '%ProgramFiles%\BCUninstaller\BCUninstaller.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'FlowLauncher'; Winget = 'Flow-Launcher.Flow-Launcher'; Method = 'File'; Path = '%LOCALAPPDATA%\FlowLauncher\Flow.Launcher.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'QuickLook'; Winget = 'QL-Win.QuickLook'; Method = 'File'; Path = '%LOCALAPPDATA%\Programs\QuickLook\QuickLook.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Cryptomator'; Winget = 'Cryptomator.Cryptomator'; Method = 'File'; Path = '%ProgramFiles%\Cryptomator\Cryptomator.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Jan'; Winget = 'Jan.Jan'; Method = 'File'; Path = '%LOCALAPPDATA%\Programs\Jan\Jan-Desktop.exe'; Alternate = ''; VersionKey = '' }
        @{ Id = 'Bruno'; Winget = 'Bruno.Bruno'; Method = 'File'; Path = '%ProgramFiles%\Bruno\Bruno.exe'; Alternate = '%LOCALAPPDATA%\Programs\Bruno\Bruno.exe'; VersionKey = '' }
        @{ Id = 'VSCodium'; Winget = 'VSCodium.VSCodium'; Method = 'File'; Path = '%ProgramFiles%\VSCodium\VSCodium.exe'; Alternate = '%LOCALAPPDATA%\Programs\VSCodium\VSCodium.exe'; VersionKey = '' }
    )
}

BeforeAll {
    $script:RepositoryRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ProfileManager.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ScheduledDeployment.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\StartMenuLayout.psm1') -Force
    Import-Module (Join-Path $script:RepositoryRoot 'Modules\ApplicationDatabase.psm1') -Force

    function script:Read-RepositoryJson([string]$RelativePath) {
        Get-Content -LiteralPath (Join-Path $script:RepositoryRoot $RelativePath) -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    $script:Database = script:Read-RepositoryJson 'Apps\Database\applications.json'
    $script:Removed = (script:Read-RepositoryJson 'Config\removed-applications.json').applications
    $script:English = script:Read-RepositoryJson 'Config\Locales\en.json'
    $script:French = script:Read-RepositoryJson 'Config\Locales\fr.json'
}

Describe 'Removed applications' {
    It 'lists nine of them' {
        @($script:Removed.PSObject.Properties).Count | Should -Be 9
    }

    It '<Id> left the catalogue and is listed with its reason and replacement' -ForEach $script:RemovedCases {
        $script:Database.Applications.PSObject.Properties[$Id] | Should -BeNullOrEmpty
        $entry = $script:Removed.$Id
        $entry.name | Should -Not -BeNullOrEmpty
        $entry.reason | Should -Be $Reason
        if ($Replacement) {
            $entry.replacement | Should -Be $Replacement
            $script:Database.Applications.PSObject.Properties[$Replacement] | Should -Not -BeNullOrEmpty
        } else {
            $entry.PSObject.Properties['replacement'] | Should -BeNullOrEmpty
        }
    }

    It 'translates the reason <_> in both languages' -ForEach @('discontinued', 'installer_offers', 'not_needed') {
        $english = $script:English.removedApplications.reason.$_
        $french = $script:French.removedApplications.reason.$_
        $english | Should -Not -BeNullOrEmpty
        $french | Should -Not -BeNullOrEmpty
        $french | Should -Not -Be $english
    }
}

Describe 'Get-RemovedApplication' {
    It 'gives the name, the reason and the name of the replacement' {
        $entry = Get-RemovedApplication -AppId 'FileZilla'

        $entry.Name | Should -Be 'FileZilla'
        $entry.Reason | Should -Be 'installer_offers'
        $entry.Replacement | Should -Be 'WinSCP'
        $entry.Description | Should -Be 'its installer offers other software; replacement: WinSCP'
    }

    It 'gives nothing for an identifier that is not listed' {
        Get-RemovedApplication -AppId 'NoSuchApplication' | Should -BeNullOrEmpty
    }

    It 'gives nothing when the list is absent' {
        Get-RemovedApplication -AppId 'FileZilla' -Path (Join-Path $TestDrive 'absent.json') | Should -BeNullOrEmpty
    }

    It 'gives nothing when the list holds <Case>' -ForEach @(
        @{ Case = 'no JSON'; Content = 'not json {' }
        @{ Case = 'another shape'; Content = '{"other":1}' }
        @{ Case = 'an entry without a name'; Content = '{"applications":{"FileZilla":{"reason":"not_needed"}}}' }
        @{ Case = 'an unknown reason'; Content = '{"applications":{"FileZilla":{"name":"F","reason":"other"}}}' }
    ) {
        $path = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $path -Value $Content -Encoding UTF8

        Get-RemovedApplication -AppId 'FileZilla' -Path $path | Should -BeNullOrEmpty
    }
}

Describe 'The wizard data and a removed list that cannot be read' {
    It 'keeps the applications and leaves the list out when it holds <Case>' -ForEach @(
        @{ Case = 'a truncated file'; Content = '{"applications":{"FileZilla":{"name":' }
        @{ Case = 'no applications object'; Content = '[]' }
        @{ Case = 'an entry without a reason'; Content = '{"applications":{"FileZilla":{"name":"F"}}}' }
    ) {
        $removedPath = Join-Path $TestDrive 'removed.json'
        $output = Join-Path $TestDrive 'data.js'
        Set-Content -LiteralPath $removedPath -Value $Content -Encoding UTF8

        & (Join-Path $script:RepositoryRoot 'Tools\Update-WizardCatalogue.ps1') -RemovedPath $removedPath -OutputPath $output -WarningVariable warnings -WarningAction SilentlyContinue

        $written = [System.IO.File]::ReadAllText($output)
        $written | Should -BeLike 'const WINFORGE_APPS = *'
        $written | Should -Not -BeLike '*WINFORGE_REMOVED*'
        @($warnings).Count | Should -Be 1
    }

    It 'writes the list again from its data, without markup characters' {
        $removedPath = Join-Path $TestDrive 'removed.json'
        $output = Join-Path $TestDrive 'data.js'
        Set-Content -LiteralPath $removedPath -Value '{ "applications": { "X": { "name": "</a>", "reason": "not_needed" } } }' -Encoding UTF8

        & (Join-Path $script:RepositoryRoot 'Tools\Update-WizardCatalogue.ps1') -RemovedPath $removedPath -OutputPath $output

        [System.IO.File]::ReadAllText($output) | Should -BeLike '*const WINFORGE_REMOVED = {"applications":{"X":{"name":"\u003c/a\u003e","reason":"not_needed"}}};*'
    }
}

Describe 'Profile creator import of applications' {
    BeforeAll {
        $script:Node = Get-Command node -ErrorAction SilentlyContinue
        $harness = @'
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const data = fs.readFileSync(process.argv[3], 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]).join('\n');
const make = () => ({ checked: false, value: '', style: {}, classList: { add() {}, remove() {}, toggle() {} },
    innerHTML: '', textContent: '', appendChild() {}, addEventListener() {} });
const elements = {}, boxes = {};
for (const tag of html.matchAll(/<(?:input|select|textarea|div|span|button)\b[^>]*\bid="([^"$]+)"[^>]*>/g)) elements[tag[1]] = make();
const alerts = [];
const context = {
    console: { log() {}, warn() {}, error() {} }, alert: m => alerts.push(m), setTimeout() {},
    document: {
        getElementById: id => elements[id] || boxes[id] || null,
        querySelectorAll: s => s.includes(':checked') ? Object.values(boxes).filter(b => b.checked) : Object.values(boxes),
        querySelector: () => null, addEventListener() {}, createElement: make, body: { appendChild() {}, removeChild() {} }
    },
    window: { addEventListener() {} },
    FileReader: function () { this.readAsText = f => this.onload({ target: { result: f.text } }); }
};
vm.createContext(context);
vm.runInContext(data, context);
vm.runInContext(scripts, context);
vm.runInContext('appDatabase = WINFORGE_APPS', context);
for (const id of vm.runInContext('Object.keys(WINFORGE_APPS)', context)) boxes['app_' + id] = Object.assign(make(), { value: id });
context.showStep = () => {};
context.input = { target: { files: [{ text: fs.readFileSync(process.argv[4], 'utf8').replace(/^\uFEFF/, '') }] } };
vm.runInContext('loadProfile(input)', context);
process.stdout.write(JSON.stringify({ alert: alerts.join(' '), list: elements.customAppsList.innerHTML,
    applications: vm.runInContext('generateProfile()', context).Applications.filter(a => typeof a === 'string') }));
'@
        if ($script:Node) {
            $harnessPath = Join-Path $TestDrive 'harness.js'
            Set-Content -LiteralPath $harnessPath -Value $harness -Encoding UTF8
            $markup = '<img src=x onerror=alert(1)>'
            $profilePath = Join-Path $TestDrive 'imported.json'
            @{
                Name = 'Imported'
                Applications = @(
                    'vlc', 'filezilla', 'NoSuchApplication', @{ AppId = 'git' },
                    @{ Name = "Name $markup"; Category = "Category $markup"; InstallArguments = "Args $markup"
                        Sources = @{ Winget = "Winget $markup"; Chocolatey = "Choco $markup"; Store = "Store $markup"; DirectUrl = "Url $markup" } }
                )
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $profilePath -Encoding UTF8
            $previous = [Console]::OutputEncoding
            try {
                [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
                $output = & $script:Node.Source $harnessPath (Join-Path $script:RepositoryRoot 'Tools\ProfileCreator.html') (Join-Path $script:RepositoryRoot 'Tools\applications-data.js') $profilePath
            }
            finally { [Console]::OutputEncoding = $previous }
            $script:Import = ($output -join "`n") | ConvertFrom-Json
        }
    }

    It 'matches identifiers without case and keeps the catalogue spelling' {
        if (-not $script:Node) { Set-ItResult -Skipped -Because 'node is not installed' }

        @($script:Import.applications | Sort-Object) -join ',' | Should -BeExactly 'Git,VLC'
    }

    It 'names the applications it ignores, with the reason and the replacement of a removed one' {
        if (-not $script:Node) { Set-ItResult -Skipped -Because 'node is not installed' }

        $script:Import.alert | Should -BeLike "*- FileZilla : son installateur propose d'autres logiciels. Remplacement : WinSCP*"
        $script:Import.alert | Should -BeLike '*- NoSuchApplication*'
        $script:Import.alert | Should -Not -BeLike '*- vlc*'
    }

    It 'shows every value of a custom application as text' {
        if (-not $script:Node) { Set-ItResult -Skipped -Because 'node is not installed' }

        $script:Import.list | Should -Not -BeLike '*<img*'
        foreach ($field in 'Name', 'Category', 'Args', 'Winget', 'Choco', 'Store', 'Url') {
            $script:Import.list | Should -BeLike "*$field &lt;img src=x*"
        }
    }
}

Describe 'A profile that names an application the catalogue does not have' {
    BeforeEach {
        Mock Write-Status {} -ModuleName ProfileManager
    }

    It 'says why WinForge no longer offers it, for a plain identifier' {
        InModuleScope ProfileManager { Resolve-ApplicationReference -AppReference 'FileZilla' } | Should -BeNullOrEmpty

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter {
            $Message -ceq 'FileZilla is no longer offered by WinForge: its installer offers other software; replacement: WinSCP.'
        }
    }

    It 'says why for an identifier with overrides, without a replacement' {
        InModuleScope ProfileManager {
            Resolve-ApplicationReference -AppReference ([PSCustomObject]@{ AppId = 'ImgBurn'; Priority = 1 })
        } | Should -BeNullOrEmpty

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter {
            $Message -ceq 'ImgBurn is no longer offered by WinForge: its installer offers other software.'
        }
    }

    It 'keeps the generic message for another identifier' {
        InModuleScope ProfileManager { Resolve-ApplicationReference -AppReference 'NoSuchApplication' } | Should -BeNullOrEmpty

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter {
            $Message -ceq "Application 'NoSuchApplication' was not found in the database."
        }
    }

    It 'does not say an application was removed when the catalogue cannot be read' {
        InModuleScope ProfileManager {
            $database = (Get-Command -Name Get-RemovedApplication).Module
            $previous = & $database { $script:DatabasePath }
            # The failed load writes a real error, which would end the call in a session that
            # stops on errors (CI). Module functions read the preference from the global scope.
            $preference = $global:ErrorActionPreference
            try {
                $global:ErrorActionPreference = 'Continue'
                & $database { $script:DatabasePath = 'Z:\absent\applications.json'; $script:DatabaseCache = $null }
                Get-RemovedApplication -AppId 'FileZilla' | Should -BeNullOrEmpty
                Resolve-ApplicationReference -AppReference 'FileZilla' 2>$null 3>$null | Should -BeNullOrEmpty
            }
            finally {
                $global:ErrorActionPreference = $preference
                & $database { param($path) $script:DatabasePath = $path; $script:DatabaseCache = $null } $previous
            }
        }

        Should -Invoke Write-Status -ModuleName ProfileManager -Times 0 -Exactly -ParameterFilter { $Message -like '*no longer offered*' }
        Should -Invoke Write-Status -ModuleName ProfileManager -Times 1 -Exactly -ParameterFilter { $Message -like '*was not found in the database.' }
    }

    It 'installs a removed application that a changed catalogue still holds' {
        Mock Get-ApplicationById -ModuleName ProfileManager { [PSCustomObject]@{ AppId = 'FileZilla'; Name = 'FileZilla' } }
        Mock ConvertTo-ProfileApplication -ModuleName ProfileManager { $App }

        $app = InModuleScope ProfileManager { Resolve-ApplicationReference -AppReference 'FileZilla' }

        $app.Name | Should -Be 'FileZilla'
        Should -Invoke Write-Status -ModuleName ProfileManager -Times 0 -Exactly
    }
}

Describe 'The refusal to update a schedule' {
    It 'keeps its text for an application that was not removed' {
        $message = InModuleScope ScheduledDeployment { Get-ScheduledMissingApplicationMessage -Id 'abcd1234' -AppIds 'AppA', 'AppB' }

        $message | Should -BeExactly 'Scheduled deployment abcd1234 installs applications that this version of WinForge does not have: AppA, AppB. Add them to the catalogue first, or remove the schedule and create it again.'
    }

    It 'says that a recreated schedule no longer installs a removed application' {
        $message = InModuleScope ScheduledDeployment { Get-ScheduledMissingApplicationMessage -Id 'abcd1234' -AppIds 'Hyper', 'ImgBurn' }

        $message | Should -BeLike '*no longer offers: Hyper (its publisher no longer maintains it; replacement: *); ImgBurn (its installer offers other software).*'
        $message | Should -BeLike '*they will no longer be installed.'
        $message | Should -Not -BeLike '*Add them to the catalogue*'
    }

    It 'names both kinds apart' {
        $message = InModuleScope ScheduledDeployment { Get-ScheduledMissingApplicationMessage -Id 'abcd1234' -AppIds 'AppA', 'ImgBurn' }

        $message | Should -BeLike '*does not have: AppA. Add them*no longer offers: ImgBurn (*'
    }
}

Describe 'Added applications' {
    It '<Id> comes from WinGet only, is not required and can be detected' -ForEach $script:AddedCases {
        $app = $script:Database.Applications.$Id

        $app.Sources.Winget | Should -BeExactly $Winget
        @($app.Sources.Chocolatey, $app.Sources.Store, $app.Sources.DirectUrl) | Where-Object { $_ } | Should -BeNullOrEmpty
        $app.DefaultRequired | Should -BeFalse
        $app.LastVerified | Should -Not -BeNullOrEmpty
        $app.Homepage | Should -BeLike 'https://*'
        $app.Notes | Should -BeLike 'WinGet is the only source, on purpose.*'
        $app.Detection.Path | Should -Not -BeNullOrEmpty
        $app.Tags | Should -Not -Contain 'prerequisite'
        $app.Tags | Should -Not -Contain 'runtime-base'
    }

    It '<Id> is detected by <Method> at its measured path' -ForEach $script:AddedCases {
        $detection = $script:Database.Applications.$Id.Detection
        $alternates = if ($detection.PSObject.Properties['AlternatePaths']) { @($detection.AlternatePaths) -join '|' } else { '' }
        $key = if ($detection.PSObject.Properties['VersionKey']) { $detection.VersionKey } else { '' }

        $detection.Method | Should -BeExactly $Method
        $detection.Path | Should -BeExactly $Path
        $alternates | Should -BeExactly $Alternate
        $key | Should -BeExactly $VersionKey
    }

    It 'lists the five a schedule cannot install' {
        $listed = @((script:Read-RepositoryJson 'Config\schedule-unsupported-apps.json').applications.ids)

        foreach ($id in 'FlowLauncher', 'Jan', 'Vibe', 'QuickLook', 'Handy') {
            $listed | Should -Contain $id
            $script:Database.Applications.$id.Notes | Should -BeLike '*A scheduled deployment cannot install it*'
        }
        $listed | Should -Not -Contain 'MicrosoftAIShell'
    }
}

Describe 'Start menu category of a shortcut' {
    It 'does not take <Name> for a catalogue name it only holds part of' -ForEach @(
        @{ Name = 'Janitor' }
        @{ Name = 'Vibes' }
    ) {
        Get-ApplicationCategory -ApplicationName $Name | Should -Be 'Other'
    }

    It 'finds a catalogue name among other words, either way round' {
        Get-ApplicationCategory -ApplicationName 'Jan (beta)' | Should -Be 'AI'
        Get-ApplicationCategory -ApplicationName 'Flow' | Should -Be 'Utility'
    }

    It 'gives <Name> the category of <Id>' -ForEach @(
        @{ Name = 'KeePassXC'; Id = 'KeePassXC' }
        @{ Name = 'GitHub Desktop'; Id = 'GitHubDesktop' }
        @{ Name = 'PuTTYgen'; Id = 'PuTTY' }
        @{ Name = 'HWiNFO64'; Id = 'HWiNFO64' }
        @{ Name = 'Audacity3'; Id = 'Audacity' }
    ) {
        Get-ApplicationCategory -ApplicationName $Name | Should -Be $script:Database.Applications.$Id.Category
    }

    It 'ranks <Rank> for <Shortcut> against <Catalogue> as <Expected>' -ForEach @(
        @{ Shortcut = 'keepassxc'; Catalogue = 'KeePassXC'; Rank = 'Exact'; Expected = $true }
        @{ Shortcut = 'KeePassXC'; Catalogue = 'KeePass'; Rank = 'WholeWord'; Expected = $false }
        @{ Shortcut = 'Janitor'; Catalogue = 'Jan'; Rank = 'Partial'; Expected = $false }
        @{ Shortcut = 'Vibes'; Catalogue = 'Vibe'; Rank = 'Partial'; Expected = $false }
        @{ Shortcut = 'PuTTYgen'; Catalogue = 'PuTTY'; Rank = 'Partial'; Expected = $true }
        @{ Shortcut = 'HWiNFO'; Catalogue = 'HWiNFO64'; Rank = 'Partial'; Expected = $true }
    ) {
        InModuleScope StartMenuLayout -Parameters $_ {
            Test-ApplicationNameMatch -ShortcutName $Shortcut -CatalogueName $Catalogue -Rank $Rank
        } | Should -Be $Expected
    }

    It 'gives every catalogue name its own category' {
        $wrong = @($script:Database.Applications.PSObject.Properties | Where-Object {
                (Get-ApplicationCategory -ApplicationName $_.Value.Name) -ne $_.Value.Category
            } | ForEach-Object { $_.Name })

        $wrong -join ', ' | Should -BeNullOrEmpty
    }
}

Describe 'The wizard data written by the console menu' {
    BeforeAll {
        Import-Module (Join-Path $script:RepositoryRoot 'Core\Localization.psm1') -Force
        Initialize-Localization -Locale 'en'
        Import-Module (Join-Path $script:RepositoryRoot 'Modules\WinForgeGUI.psm1') -Force
        $script:MenuRoot = Join-Path $TestDrive 'menu'
        foreach ($folder in 'Apps\Database', 'Config', 'Tools') {
            $null = New-Item -ItemType Directory -Path (Join-Path $script:MenuRoot $folder) -Force
        }
        Copy-Item -LiteralPath (Join-Path $script:RepositoryRoot 'Config\removed-applications.json') -Destination (Join-Path $script:MenuRoot 'Config')
        Set-Content -LiteralPath (Join-Path $script:MenuRoot 'Tools\Search-ApplicationSources.ps1') -Value 'param($AppName)'
        Set-Content -LiteralPath (Join-Path $script:MenuRoot 'Apps\Database\applications.json') -Value '{"TotalApplications":0,"LastUpdated":"","Applications":{}}'
        $script:PreviousMenuState = & (Get-Module WinForgeGUI) { @{ Root = $script:RepositoryRoot; Database = $script:AppDatabase } }
        & (Get-Module WinForgeGUI) { param($root) $script:RepositoryRoot = $root; $script:AppDatabase = @{} } $script:MenuRoot
    }

    AfterAll {
        & (Get-Module WinForgeGUI) { param($state) $script:RepositoryRoot = $state.Root; $script:AppDatabase = $state.Database } $script:PreviousMenuState
    }

    It 'is the file the generator writes, removed list included' {
        $script:Answers = [System.Collections.Generic.Queue[string]]::new()
        foreach ($answer in 'My App', 'Y', '', '', '', '', 'Utility', 'd', '', 'C:\app.exe', 'Y', '') { $script:Answers.Enqueue($answer) }
        Mock Show-Header -ModuleName WinForgeGUI { }
        Mock Write-Host -ModuleName WinForgeGUI { }
        Mock Read-Choice -ModuleName WinForgeGUI { '2' }
        Mock Read-Host -ModuleName WinForgeGUI { $script:Answers.Dequeue() }

        InModuleScope WinForgeGUI { Show-AddApplicationMenu } | Out-Null

        $expectedPath = Join-Path $TestDrive 'expected.js'
        & (Join-Path $script:RepositoryRoot 'Tools\Update-WizardCatalogue.ps1') -DatabasePath (Join-Path $script:MenuRoot 'Apps\Database\applications.json') -OutputPath $expectedPath
        $written = [System.IO.File]::ReadAllText((Join-Path $script:MenuRoot 'Tools\applications-data.js'))
        $written | Should -BeLike 'const WINFORGE_APPS = *"MyApp"*const WINFORGE_REMOVED = *"FileZilla"*'
        $written | Should -BeExactly ([System.IO.File]::ReadAllText($expectedPath))
    }
}
