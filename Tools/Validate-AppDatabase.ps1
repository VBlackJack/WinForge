<#
.SYNOPSIS
    Validates the application database

.DESCRIPTION
    Tests all application IDs in the centralized database and generates a validation report

.PARAMETER ValidateWinget
    Validate Winget IDs (requires winget installed)

.PARAMETER ValidateChocolatey
    Validate Chocolatey packages (requires choco installed)

.PARAMETER GenerateReport
    Generate HTML report of validation results

.PARAMETER ReportPath
    Path for the HTML report (default: Tools\ValidationReport.html)

.EXAMPLE
    .\Tools\Validate-AppDatabase.ps1 -ValidateWinget -ValidateChocolatey

.EXAMPLE
    .\Tools\Validate-AppDatabase.ps1 -GenerateReport

.NOTES
    Author: Julien Bombled
    Version: 1.0.0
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

param(
    [switch]$ValidateWinget,
    [switch]$ValidateChocolatey,
    [switch]$GenerateReport,
    [string]$ReportPath = ".\Tools\ValidationReport.html"
)

# Import required modules
$ModulePath = Join-Path $PSScriptRoot "..\Modules\ApplicationDatabase.psm1"
if (-not (Test-Path $ModulePath)) {
    Write-Error "ApplicationDatabase module not found at: $ModulePath"
    exit 1
}

Import-Module $ModulePath -Force
# Only a judged choco is run
Import-Module (Join-Path $PSScriptRoot '..\Core\ChocolateyTrust.psm1') -ErrorAction Stop

function Get-OptionalTextValue {
    param(
        [Parameter(Mandatory)]
        [object]$Object,

        [Parameter(Mandatory)]
        [string]$PropertyName
    )

    if ($null -eq $Object) {
        return $null
    }

    $property = $Object.PSObject.Properties[$PropertyName]
    if ($property) {
        return [string]$property.Value
    }

    return $null
}

function Test-DirectDownloadSecurityMetadata {
    param(
        [Parameter(Mandatory)]
        [array]$Applications
    )

    $errors = @()

    foreach ($app in $Applications) {
        $sources = $app.Sources
        $directUrl = Get-OptionalTextValue -Object $sources -PropertyName 'DirectUrl'
        if ([string]::IsNullOrWhiteSpace($directUrl)) {
            continue
        }

        $expectedPublisher = Get-OptionalTextValue -Object $sources -PropertyName 'ExpectedPublisher'
        $expectedSha256 = Get-OptionalTextValue -Object $sources -PropertyName 'ExpectedSHA256'
        $notes = Get-OptionalTextValue -Object $app -PropertyName 'Notes'
        $knownIssues = Get-OptionalTextValue -Object $app -PropertyName 'KnownIssues'

        $hasPublisher = -not [string]::IsNullOrWhiteSpace($expectedPublisher)
        $hasChecksum = -not [string]::IsNullOrWhiteSpace($expectedSha256) -and $expectedSha256 -ne 'SKIP_VALIDATION'
        $hasSkipValidation = $expectedSha256 -eq 'SKIP_VALIDATION'
        $hasDocumentation = -not [string]::IsNullOrWhiteSpace($notes) -or -not [string]::IsNullOrWhiteSpace($knownIssues)

        if (-not ($hasPublisher -or $hasChecksum -or ($hasSkipValidation -and $hasDocumentation))) {
            $errors += [PSCustomObject]@{
                AppId = $app.AppId
                Name = $app.Name
                Issue = 'DirectUrl requires ExpectedPublisher, ExpectedSHA256, or documented SKIP_VALIDATION'
            }
        }

        if ($hasSkipValidation -and -not $hasDocumentation) {
            $errors += [PSCustomObject]@{
                AppId = $app.AppId
                Name = $app.Name
                Issue = 'SKIP_VALIDATION requires Notes or KnownIssues explaining the exemption'
            }
        }

        if ($directUrl -match '(?i)(^|[/_.?&=-])latest([/_.?&=-]|$)' -and -not $hasDocumentation) {
            $errors += [PSCustomObject]@{
                AppId = $app.AppId
                Name = $app.Name
                Issue = 'DirectUrl uses a latest endpoint and must document why it is not version pinned'
            }
        }
    }

    return $errors
}

# Display banner
Write-Host "`n=======================================" -ForegroundColor Cyan
Write-Host "  Application Database Validator v1.0" -ForegroundColor Cyan
Write-Host "=======================================" -ForegroundColor Cyan

# Get database statistics
Write-Host "`nLoading database..." -ForegroundColor Yellow
$stats = Get-DatabaseStatistics

if ($null -eq $stats) {
    Write-Host "❌ Failed to load database" -ForegroundColor Red
    exit 1
}

Write-Host "✅ Database loaded successfully" -ForegroundColor Green
Write-Host "`nDatabase Statistics:" -ForegroundColor Cyan
Write-Host "  Version          : $($stats.DatabaseVersion)" -ForegroundColor White
Write-Host "  Last Updated     : $($stats.LastUpdated)" -ForegroundColor White
Write-Host "  Total Apps       : $($stats.TotalApplications)" -ForegroundColor White
Write-Host "  Categories       : $($stats.TotalCategories)" -ForegroundColor White
Write-Host "  Tags             : $($stats.TotalTags)" -ForegroundColor White
Write-Host "  Verified Apps    : $($stats.VerifiedApps)" -ForegroundColor Green
Write-Host "  Apps with Winget : $($stats.AppsWithWinget)" -ForegroundColor White
Write-Host "  Apps with Choco  : $($stats.AppsWithChocolatey)" -ForegroundColor White
Write-Host "  Apps with Store  : $($stats.AppsWithStore)" -ForegroundColor White
Write-Host "  Apps with DirUrl : $($stats.AppsWithDirectUrl)" -ForegroundColor White

$allApplications = @(Get-AllApplications)

Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
Write-Host "  Direct Download Security" -ForegroundColor Cyan
Write-Host ("=" * 60) -ForegroundColor Cyan

$directDownloadSecurityErrors = @(Test-DirectDownloadSecurityMetadata -Applications $allApplications)
if ($directDownloadSecurityErrors.Count -gt 0) {
    Write-Host "❌ Direct download security metadata issues found:" -ForegroundColor Red
    foreach ($securityError in $directDownloadSecurityErrors) {
        Write-Host "  - $($securityError.Name) ($($securityError.AppId)): $($securityError.Issue)" -ForegroundColor Red
    }
    exit 1
}

Write-Host "✅ Direct download security metadata complete" -ForegroundColor Green

# Validate source availability
if ($ValidateWinget -or $ValidateChocolatey) {
    Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
    Write-Host "  Source Validation" -ForegroundColor Cyan
    Write-Host ("=" * 60) -ForegroundColor Cyan

    # Check prerequisites
    $canValidateWinget = $ValidateWinget -and (Get-Command winget -ErrorAction SilentlyContinue)
    $choco = if ($ValidateChocolatey) { Get-RunnableChocolatey }
    $canValidateChoco = $choco -and $choco.Program

    if ($ValidateWinget -and -not $canValidateWinget) {
        Write-Host "⚠️  Winget not found - skipping Winget validation" -ForegroundColor Yellow
    }

    if ($ValidateChocolatey -and -not $canValidateChoco) {
        $reason = if ($choco.Refusal) { $choco.Refusal } else { 'Chocolatey not found' }
        Write-Host "⚠️  $reason - skipping Chocolatey validation" -ForegroundColor Yellow
    }

    if ($canValidateWinget -or $canValidateChoco) {
        Write-Host "`nValidating application sources (this may take a while)...`n" -ForegroundColor Yellow

        $allApps = $allApplications
        $totalApps = ($allApps | Measure-Object).Count
        $validApps = 0
        $invalidApps = 0
        $errors = @()

        foreach ($app in $allApps) {
            $hasValidSource = $false
            $appErrors = @()

            # Added and imported entries omit the sources they do not use
            $winget = Get-OptionalTextValue -Object $app.Sources -PropertyName 'Winget'
            $chocoId = Get-OptionalTextValue -Object $app.Sources -PropertyName 'Chocolatey'
            $directUrl = Get-OptionalTextValue -Object $app.Sources -PropertyName 'DirectUrl'

            # Test Winget
            if ($canValidateWinget -and $winget) {
                Write-Host "  Testing $($app.Name) [Winget: $winget]..." -NoNewline
                try {
                    $result = winget search --id $winget --exact 2>&1 | Out-String
                    if ($LASTEXITCODE -eq 0 -and $result -like "*$winget*") {
                        Write-Host " ✅" -ForegroundColor Green
                        $hasValidSource = $true
                    }
                    else {
                        Write-Host " ❌" -ForegroundColor Red
                        $appErrors += "Winget ID not found: $winget"
                    }
                }
                catch {
                    Write-Host " ❌" -ForegroundColor Red
                    $appErrors += "Winget validation error: $_"
                }
            }

            # Test Chocolatey
            if ($canValidateChoco -and $chocoId) {
                Write-Host "  Testing $($app.Name) [Choco: $chocoId]..." -NoNewline
                try {
                    $result = & $choco.Program search $chocoId --exact --limit-output 2>&1
                    if ($LASTEXITCODE -eq 0 -and $result) {
                        Write-Host " ✅" -ForegroundColor Green
                        $hasValidSource = $true
                    }
                    else {
                        Write-Host " ❌" -ForegroundColor Red
                        $appErrors += "Chocolatey package not found: $chocoId"
                    }
                }
                catch {
                    Write-Host " ❌" -ForegroundColor Red
                    $appErrors += "Chocolatey validation error: $_"
                }
            }

            # Check DirectUrl
            if ($directUrl) {
                $hasValidSource = $true
            }

            if ($hasValidSource) {
                $validApps++
            }
            else {
                $invalidApps++
                if ($appErrors.Count -gt 0) {
                    $errors += [PSCustomObject]@{
                        App    = $app.Name
                        AppId  = $app.AppId
                        Errors = $appErrors -join "; "
                    }
                }
            }
        }

        Write-Host ("`n" + ("-" * 60)) -ForegroundColor Cyan
        Write-Host "Validation Summary:" -ForegroundColor Cyan
        Write-Host "  Total Apps  : $totalApps" -ForegroundColor White
        Write-Host "  Valid       : $validApps " -NoNewline
        Write-Host "✅" -ForegroundColor Green
        Write-Host "  Invalid     : $invalidApps " -NoNewline
        if ($invalidApps -gt 0) {
            Write-Host "❌" -ForegroundColor Red
        }
        else {
            Write-Host "✅" -ForegroundColor Green
        }

        $successRate = [math]::Round(($validApps / $totalApps) * 100, 2)
        Write-Host "  Success Rate: $successRate%" -ForegroundColor $(if ($successRate -ge 95) { "Green" } elseif ($successRate -ge 80) { "Yellow" } else { "Red" })

        if ($errors.Count -gt 0) {
            Write-Host "`n❌ Errors found:" -ForegroundColor Red
            foreach ($errorItem in $errors) {
                Write-Host "  - $($errorItem.App) ($($errorItem.AppId)): $($errorItem.Errors)" -ForegroundColor Red
            }
        }
    }
}

# Category breakdown
Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
Write-Host "  Category Breakdown" -ForegroundColor Cyan
Write-Host ("=" * 60) -ForegroundColor Cyan

$categories = Get-ApplicationCategories | Sort-Object -Property Count -Descending

foreach ($cat in $categories) {
    $apps = Get-AllApplications -Category $cat.CategoryId
    $verified = ($apps | Where-Object { $_.Verified } | Measure-Object).Count
    Write-Host ("  {0,-20} : {1,2} apps " -f $cat.DisplayName, $cat.Count) -NoNewline
    Write-Host "($verified verified)" -ForegroundColor $(if ($verified -eq $cat.Count) { "Green" } else { "Yellow" })
}

# Tag breakdown
Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
Write-Host "  Popular Tags" -ForegroundColor Cyan
Write-Host ("=" * 60) -ForegroundColor Cyan

$popularTags = @("essential", "popular", "open-source", "microsoft", "privacy")
foreach ($tag in $popularTags) {
    $count = (Get-AllApplications -Tag $tag | Measure-Object).Count
    if ($count -gt 0) {
        Write-Host ("  {0,-15} : {1,2} apps" -f $tag, $count) -ForegroundColor White
    }
}

# Generate HTML report
if ($GenerateReport) {
    Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
    Write-Host "  Generating HTML Report" -ForegroundColor Cyan
    Write-Host ("=" * 60) -ForegroundColor Cyan

    $allApps = Get-AllApplications | Sort-Object -Property Category, Name

    $htmlContent = @"
<!DOCTYPE html>
<html>
<head>
    <title>WinForge - Application Database Report</title>
    <style>
        body { font-family: 'Segoe UI', Arial, sans-serif; margin: 20px; background: #f5f5f5; }
        h1 { color: #667eea; border-bottom: 3px solid #667eea; padding-bottom: 10px; }
        h2 { color: #764ba2; margin-top: 30px; }
        .stats { background: white; padding: 20px; border-radius: 8px; margin-bottom: 20px; box-shadow: 0 2px 4px rgba(0,0,0,0.1); }
        .stat-item { display: inline-block; margin: 10px 20px 10px 0; }
        .stat-value { font-size: 2em; font-weight: bold; color: #667eea; }
        .stat-label { color: #666; font-size: 0.9em; }
        table { width: 100%; border-collapse: collapse; background: white; box-shadow: 0 2px 4px rgba(0,0,0,0.1); }
        th { background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); color: white; padding: 12px; text-align: left; }
        td { padding: 10px; border-bottom: 1px solid #eee; }
        tr:hover { background: #f9f9f9; }
        .verified { color: #28a745; font-weight: bold; }
        .not-verified { color: #dc3545; }
        .source { display: inline-block; background: #e9ecef; padding: 3px 8px; border-radius: 4px; margin: 2px; font-size: 0.85em; }
        .tag { display: inline-block; background: #667eea; color: white; padding: 3px 8px; border-radius: 12px; margin: 2px; font-size: 0.75em; }
    </style>
</head>
<body>
    <h1>🛠️ WinForge - Application Database Report</h1>
    <p>Generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")</p>

    <div class="stats">
        <div class="stat-item">
            <div class="stat-value">$($stats.TotalApplications)</div>
            <div class="stat-label">Total Applications</div>
        </div>
        <div class="stat-item">
            <div class="stat-value">$($stats.TotalCategories)</div>
            <div class="stat-label">Categories</div>
        </div>
        <div class="stat-item">
            <div class="stat-value">$($stats.VerifiedApps)</div>
            <div class="stat-label">Verified</div>
        </div>
        <div class="stat-item">
            <div class="stat-value">$($stats.AppsWithWinget)</div>
            <div class="stat-label">With Winget</div>
        </div>
        <div class="stat-item">
            <div class="stat-value">$($stats.AppsWithChocolatey)</div>
            <div class="stat-label">With Chocolatey</div>
        </div>
    </div>

    <h2>📦 All Applications</h2>
    <table>
        <tr>
            <th>Name</th>
            <th>Category</th>
            <th>Sources</th>
            <th>Tags</th>
            <th>Verified</th>
        </tr>
"@

    foreach ($app in $allApps) {
        $winget = Get-OptionalTextValue -Object $app.Sources -PropertyName 'Winget'
        $chocoId = Get-OptionalTextValue -Object $app.Sources -PropertyName 'Chocolatey'
        $store = Get-OptionalTextValue -Object $app.Sources -PropertyName 'Store'
        $directUrl = Get-OptionalTextValue -Object $app.Sources -PropertyName 'DirectUrl'
        $sources = @()
        if ($winget) { $sources += "<span class='source'>Winget</span>" }
        if ($chocoId) { $sources += "<span class='source'>Choco</span>" }
        if ($store) { $sources += "<span class='source'>Store</span>" }
        if ($directUrl) { $sources += "<span class='source'>DirectUrl</span>" }

        $tags = ($app.Tags | ForEach-Object { "<span class='tag'>$_</span>" }) -join " "

        $verifiedStatus = if ($app.Verified) { "<span class='verified'>✅ Yes</span>" } else { "<span class='not-verified'>❌ No</span>" }

        $htmlContent += @"
        <tr>
            <td><strong>$($app.Name)</strong><br><small>$($app.AppId)</small></td>
            <td>$($app.Category)</td>
            <td>$($sources -join " ")</td>
            <td>$tags</td>
            <td>$verifiedStatus</td>
        </tr>
"@
    }

    $htmlContent += @"
    </table>
</body>
</html>
"@

    $htmlContent | Out-File -FilePath $ReportPath -Encoding UTF8
    Write-Host "✅ Report generated: $ReportPath" -ForegroundColor Green
}

Write-Host ("`n" + ("=" * 60)) -ForegroundColor Cyan
Write-Host "✅ Validation Complete!" -ForegroundColor Green
Write-Host (("=" * 60) + "`n") -ForegroundColor Cyan

# Explicit success exit
exit 0
