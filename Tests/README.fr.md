# Tests WinForge

[English](README.md)

## Périmètre

Ce dossier contient les tests PowerShell/Pester. Les tests unitaires de l'interface sont dans `GUI/WinForge.GUI.Tests`. Les [tests UIA](../GUI/WinForge.GUI.UITests/README.fr.md) sont facultatifs.

La version du framework est `2026122402`, définie dans `Config/version.json`. Les résultats habituels sont écrits dans `Tests/Results/`. Le script de tests affiche les nombres de tests à la fin de chaque exécution. Les résultats mesurés de chaque version sont dans la [validation de release](../Docs/RELEASE_VALIDATION.fr.md).

## Installation

```powershell
.\Tests\Install-Pester.ps1
```

Ou :

```powershell
Install-Module -Name Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser
Import-Module Pester -RequiredVersion 5.7.1
```

Les fichiers sont en UTF-8. Les sources PowerShell contenant des caractères non ASCII utilisent un BOM pour Windows PowerShell 5.1. Si la console affiche mal les accents :

```powershell
chcp 65001
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new()
```

## Commandes

Le script `Tests\Invoke-Tests.ps1` donne aux tests un dossier de données temporaire : vos données dans `%LOCALAPPDATA%\WinForge` ne sont pas touchées.

```powershell
pwsh -NoProfile -File Tests\Invoke-Tests.ps1
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -Coverage
```

La commande avec `-Coverage` échoue quand la couverture est inférieure à 48 %.

Pour lancer un seul fichier, donnez-lui d'abord un dossier de données temporaire : plusieurs tests effacent les données WinForge de l'utilisateur courant.

```powershell
$savedLocalAppData = $env:LOCALAPPDATA
$env:LOCALAPPDATA = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP "WinForgeTests_$([guid]::NewGuid())")).FullName
try { Invoke-Pester -Path Tests\ApplicationDatabase.Tests.ps1 } finally { $env:LOCALAPPDATA = $savedLocalAppData }
```

Validation générale depuis la racine :

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI\WinForge.slnx -c Release
dotnet test GUI\WinForge.GUI.Tests\WinForge.GUI.Tests.csproj -c Release --no-build
pwsh -NoProfile -File Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
pwsh -NoProfile -File Tools\Invoke-PSScriptAnalyzer.ps1
pwsh -NoProfile -File Tools\lint-fr-diacritics.ps1 -Path GUI\WinForge.GUI\Resources\Resources.fr.resx
pwsh -NoProfile -File Tools\Verify-VersionConsistency.ps1
pwsh -NoProfile -File Tools\Validate-Framework.ps1 -Detailed -Offline
pwsh -NoProfile -File Tools\Validate-AppDatabase.ps1
git diff --check
```

Pour une recette du bureau :

```powershell
pwsh -NoProfile -File Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

## Ce que la CI exécute

- **Sécurité** : CodeQL et paquets NuGet vulnérables.
- **Analyse** : syntaxe PowerShell, PSScriptAnalyzer, accents des textes français de l'interface.
- **Pester** : toute la suite sous PowerShell 7, avec au moins 48 % des lignes couvertes, puis une partie des fichiers de tests à nouveau sous Windows PowerShell 5.1.
- **Interface** : compilation Release et tests unitaires, avec au moins 38 % des lignes couvertes.
- **Validation** : versions, framework (`-Detailed -Offline`) et catalogue.
- **Paquet** : construit lors d'un envoi sur `main` ou d'une étiquette de version, une fois les tâches précédentes réussies.

Les mêmes contrôles s'exécutent chaque dimanche, et les sources du catalogue sont contrôlées chaque lundi. Le workflow "Release acceptance" teste le paquet d'une exécution de la CI sur des machines GitHub jetables : il se lance à la main (voir les [outils](../Tools/README.fr.md#recette-du-paquet-de-release)).

## Écrire un test

```powershell
BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\Modules\Module.psm1'
    Import-Module $modulePath -Force
}
Describe 'Module Name' {
    It 'Returns the expected value' {
        Get-Something | Should -Be 'expected'
    }
}
```

Utilisez un dossier temporaire distinct, nettoyez les ressources et évitez un état partagé mutable. Préférez les assertions comportementales. Les appels système modificateurs doivent être remplacés par des doublures.

Les régressions de l'audit couvrent la copie immuable des plugins, le travail asynchrone de l'API, la conservation des propriétés des profils et l'interruption des processus dépassant leur délai.

## Dépannage

Si Pester 3 masque la version attendue, importez explicitement `Pester -RequiredVersion 5.7.1` dans une nouvelle session. Vérifiez les chemins de modules avec `Test-Path`. En cas de problème de couverture, consultez `Get-Module Pester -ListAvailable` et le rapport complet avant de modifier les seuils.
