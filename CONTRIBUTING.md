# Contributing to WinForge

[Français](CONTRIBUTING.fr.md)

Thank you for your interest in contributing to WinForge! This document provides guidelines and instructions for contributing.

## Table of Contents

- [Code of Conduct](#code-of-conduct)
- [Development Setup](#development-setup)
- [Code Style Guidelines](#code-style-guidelines)
- [Commit Message Format](#commit-message-format)
- [Pull Request Process](#pull-request-process)
- [Testing Requirements](#testing-requirements)
- [Documentation](#documentation)

## Code of Conduct

- Be respectful and inclusive
- Focus on constructive feedback
- Help others learn and grow

## Development Setup

### Prerequisites

- **PowerShell 5.1+** (Windows built-in) or **PowerShell 7+** (recommended for parallel features)
- **.NET 10 SDK** (for GUI development)
- **Git** for version control
- **VS Code** with PowerShell extension (recommended IDE)

### Quick Start

```powershell
# Clone the repository
git clone https://github.com/VBlackJack/WinForge.git
cd WinForge

# Install test dependencies
Install-Module -Name Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser
$analyzerVersion = (Get-Content Config/build-dependencies.json -Raw | ConvertFrom-Json).Tools.PSScriptAnalyzer
Install-Module -Name PSScriptAnalyzer -RequiredVersion $analyzerVersion -Force -Scope CurrentUser

# Run tests to verify setup (they use a temporary data folder)
pwsh -NoProfile -File Tests/Invoke-Tests.ps1

# Resolve the exact CI dependency, then build the GUI
.\Tools\Resolve-ThemeForge.ps1
dotnet build ./GUI/WinForge.slnx
```

### Project Structure

```
WinForge/
├── Apps/                    # Application catalog
├── Core/                    # Core infrastructure modules
│   ├── Core.psm1           # Logging, utilities
│   ├── Localization.psm1   # i18n support
│   ├── PluginManager.psm1  # Plugin system
│   ├── DirectoryTrust.psm1 # Who can change a folder, protected folders
│   ├── ProcessTree.ps1     # Stops a program and what it started
│   ├── ChocolateyTrust.psm1 # The only way to run Chocolatey
│   ├── PackagedProgramTrust.psm1 # Which WinGet may be run, and how
│   └── RestApiServer.psm1  # REST API
├── Modules/                 # Feature modules
│   ├── InstallationOrchestrator.psm1
│   ├── ApplicationDetection.psm1
│   └── ...
├── Config/                  # JSON configuration files
├── Tests/                   # Pester test files
├── GUI/                     # WPF GUI application
├── Profiles/                # Deployment profiles
├── Schemas/                 # JSON schemas
└── Tools/                   # Validation and maintenance scripts
```

## Code Style Guidelines

### PowerShell Standards

1. **Use Strict Mode**
   ```powershell
   Set-StrictMode -Version Latest
   ```

2. **Function Naming** - Use approved PowerShell verbs with PascalCase
   ```powershell
   # Good
   function Get-ApplicationStatus { }
   function Test-ApplicationInstalled { }
   function Install-Application { }

   # Bad
   function getAppStatus { }
   function CheckIfInstalled { }
   ```

3. **Parameter Validation**
   ```powershell
   function Get-Application {
       [CmdletBinding()]
       [OutputType([PSCustomObject])]
       param(
           [Parameter(Mandatory)]
           [ValidateNotNullOrEmpty()]
           [string]$AppId
       )
   }
   ```

4. **Comment-Based Help** - Required for all public functions
   ```powershell
   function Get-Example {
       <#
       .SYNOPSIS
           Brief description.
       .DESCRIPTION
           Detailed description.
       .PARAMETER Name
           Parameter description.
       .OUTPUTS
           Output type description.
       .EXAMPLE
           Get-Example -Name 'Test'
       #>
   }
   ```

5. **Error Handling**
   ```powershell
   try {
       # Code that may fail
   } catch {
       Write-Status -Message "Error: $($_.Exception.Message)" -Level 'Error'
       throw  # Re-throw if caller should handle
   }
   ```

### Naming Conventions

| Type | Convention | Example |
|------|------------|---------|
| Functions | Verb-Noun (PascalCase) | `Get-ApplicationStatus` |
| Parameters | PascalCase | `$AppName` |
| Variables | camelCase | `$appCount` |
| Script Variables | $script:camelCase | `$script:cacheData` |
| Constants | UPPER_SNAKE_CASE | `$MAX_RETRIES` |

New source files start with the Apache 2.0 header used in the other files.

### Zero Hardcoding Mandate

**Never hardcode:**
- User-facing strings (use i18n)
- URLs or endpoints (use Config/)
- Magic numbers (use constants or Config/)
- File paths (use environment variables)

```powershell
# Bad
Write-Host "Installation complete"
$url = "https://example.com/download"
$timeout = 30000

# Good
Write-Status -Message (Get-LogString -Key 'install.completed' -Parameters @{ AppName = $appName }) -Level 'Success'
$url = $config.DownloadUrl
$timeout = Get-DownloadTimeout
```

### Chocolatey, catalog and new modules

Tests check the first three rules.

- Never start `choco` by its name. Call `Get-RunnableChocolatey` from `Core/ChocolateyTrust.psm1`, run the `Program` it returns, and report its `Refusal`.
- Never start `winget` by its name. Call `Get-RunnableWinGet` from `Core/PackagedProgramTrust.psm1`, run its `Program`, add its `ScopeArguments` and report its `Refusal`. The lines that still use the name are listed in `Tests/WinGetAsSystem.Tests.ps1`.
- After a change of `Apps/Database/applications.json`, run `.\Tools\Update-WizardCatalogue.ps1`.
- Declare a new module in `Tools/Generate-ModuleManifests.ps1`, then run the script to create its manifest.

## Commit Message Format

Use conventional commits format:

```
<type>(<scope>): <description>

[optional body]

[optional footer]
```

### Types

- `feat`: New feature
- `fix`: Bug fix
- `perf`: Performance improvement
- `refactor`: Code refactoring
- `test`: Adding tests
- `docs`: Documentation
- `style`: Code style (formatting, etc.)
- `chore`: Maintenance tasks

### Examples

```
feat(detection): add parallel registry scanning for PS7+

- Implement ForEach-Object -Parallel for registry paths
- Add graceful fallback for PS5.1
- ~30% performance improvement on multi-core systems

Closes #123
```

```
fix(security): sanitize API error messages

Prevent information disclosure by sanitizing exception
messages before sending to API clients.

BREAKING CHANGE: Error responses now use generic messages
```

## Pull Request Process

### Before Submitting

1. **Run Tests**
   ```powershell
   pwsh -NoProfile -File Tests/Invoke-Tests.ps1
   ```

   Do not run `Invoke-Pester` on the whole folder: several tests clear the WinForge data of the
   current user (`%LOCALAPPDATA%\WinForge`). The script gives them a temporary folder.

2. **Run Linter**
   ```powershell
   $analyzerVersion = (Get-Content Config/build-dependencies.json -Raw | ConvertFrom-Json).Tools.PSScriptAnalyzer
   .\Tools\Invoke-PSScriptAnalyzer.ps1 -RequiredVersion $analyzerVersion
   ```

   Always run the wrapper rather than `Invoke-ScriptAnalyzer` directly: it applies
   `PSScriptAnalyzerSettings.psd1`, which is what CI uses. The settings file deliberately
   declares no `IncludeRules` - the full default rule set runs, and each exclusion carries
   its justification inline. Errors fail the build. A change must add no new warning. If you
   add a suppression, state why in the same place.

3. **Run the other checks of CI**
   ```powershell
   .\Tools\Resolve-ThemeForge.ps1
   dotnet build GUI/WinForge.slnx -c Release
   dotnet test GUI/WinForge.GUI.Tests/WinForge.GUI.Tests.csproj -c Release
   .\Tools\Validate-Framework.ps1 -Detailed -Offline
   .\Tools\Validate-AppDatabase.ps1
   ```

4. **Update Documentation** if adding new features

5. **Add Tests** for new functionality

### PR Requirements

- [ ] All tests pass
- [ ] `.\Tools\Invoke-PSScriptAnalyzer.ps1` reports 0 errors and no new warnings
- [ ] Code follows style guidelines
- [ ] Commit messages follow convention
- [ ] Documentation updated (if applicable)
- [ ] i18n keys added for new user-facing strings

### PR Template

```markdown
## Summary
Brief description of changes.

## Changes
- Change 1
- Change 2

## Test Plan
- [ ] Tested locally
- [ ] New tests added
- [ ] Existing tests pass

## Related Issues
Closes #XX
```

## Testing Requirements

### Test File Structure

```
Tests/
├── ModuleName.Tests.ps1    # Unit tests for ModuleName.psm1
├── Fixtures/               # Test fixtures
└── README.md               # Testing documentation
```

### Writing Tests

```powershell
Describe 'ModuleName' {
    Context 'Function-Name' {
        It 'Should do expected behavior' {
            $result = Get-Something -Input 'test'
            $result | Should -Be 'expected'
        }

        It 'Should handle errors gracefully' {
            { Get-Something -Input $null } | Should -Not -Throw
        }
    }
}
```

### Test Categories

1. **Unit Tests** - Test individual functions in isolation
2. **Integration Tests** - Test module interactions
3. **Performance Tests** - Validate performance requirements

### Coverage Goals

- All exported functions must have tests
- Edge cases (null, empty, invalid input)
- Error conditions
- Security validations (path traversal, injection)
- Use temporary files, and mocks for the calls that change the system

## Documentation

### Publication Conventions

- Write README files, documentation, changelogs, and release notes in English by default.
- Keep French translations in separate `.fr.md` files, with reciprocal language links.
- Update both language versions together when changing translated content.
- Use plain punctuation: no em dash or en dash, no curly quotes or apostrophes, no single-character ellipsis, no non-breaking space, and no oe or ae ligature.
- Keep repository content focused on the product, without tool attribution or generation credits.
- Write the GitHub repository description in English and review topics for relevance when the project scope changes.
- Follow the [publication policy](Docs/PUBLICATION_POLICY.md) for release note filenames and checks.

### Adding i18n Keys

These steps are for PowerShell. Texts of the WPF application go into `GUI/WinForge.GUI/Resources/Resources.resx` and `Resources.fr.resx`.

1. Add key to `Config/Locales/en.json`:
   ```json
   {
     "module": {
       "feature": {
         "message": "English message"
       }
     }
   }
   ```

2. Add translation to `Config/Locales/fr.json`:
   ```json
   {
     "module": {
       "feature": {
         "message": "Message en français"
       }
     }
   }
   ```

3. Use in code:
   ```powershell
   Write-Status -Message (Get-LogString -Key 'module.feature.message')
   ```

Use `Get-LogString` for logs and results, which stay in English, and `Get-LocalizedString` for a text shown to the user. A test fails when a key has no text in `en.json` or `fr.json`.

### Key Naming Convention

```
<module>.<feature>.<element>.<action>
```

Examples:
- `install.starting`
- `install.download.starting`
- `install.timeout.warning`

## Questions?

- Open an issue for questions
- Check existing issues and documentation
- Review Docs/ARCHITECTURE.md for technical details

---

Thank you for contributing to WinForge!
