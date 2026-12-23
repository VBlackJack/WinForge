# Outils WinForge

[English](README.md)

Exécutez les commandes PowerShell depuis la racine du dépôt. Les paramètres sont documentés par `Get-Help <script> -Full`.

## Profils et démarrage

| Outil | Rôle |
|---|---|
| `ProfileCreator.html` | Assistant local dans le navigateur : informations du profil, héritage, applications intégrées, sources personnalisées, configuration système et export JSON |
| `applications-data.js` | Liste des applications de l'assistant, générée depuis `Apps/Database/applications.json`. Ne la modifiez pas à la main |
| `Update-WizardCatalogue.ps1` | Génère à nouveau `applications-data.js`. Lancez-le après chaque modification du catalogue : un test compare les deux fichiers |
| `Launch-StartupManager.ps1`, `StartupManager.html` | Consultation du démarrage et export d'une liste pour `Config/startup-blacklist.json`. Un déploiement ne l'applique qu'avec `-ApplyStartupBlacklist` |
| `Launch-AsTrustedInstaller.bat`, `Launch-TrustedInstallerGUI.ps1` | Lancement d'outils d'administration avec les privilèges TrustedInstaller après confirmation explicite |

Le lanceur TrustedInstaller nécessite `NtObjectManager`. Vérifiez l'opération demandée avant l'élévation. Consultez le [guide de création de profils](ProfileCreator_Features.fr.md).

## Dépendances de compilation

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI\WinForge.slnx -c Release
```

Le script crée `ThemeForge/` dans ce dépôt, au commit exact enregistré dans `Config/build-dependencies.json`. La CI lit le même fichier. Un dossier existant modifié ou positionné sur une autre révision est refusé sans réinitialisation. Le dépôt voisin reste intact. Pour utiliser volontairement une autre source de développement, passez `-p:ThemeForgeRoot=<path>` à MSBuild ; cette compilation sort du périmètre de dépendance fixé.

## Validation

```powershell
.\Tools\Validate-Framework.ps1 -Detailed -Offline
.\Tools\Invoke-PSScriptAnalyzer.ps1
.\Tools\Verify-VersionConsistency.ps1
.\Tools\Validate-AppDatabase.ps1
.\Tests\Invoke-Tests.ps1 -OutputFormat NUnitXml
```

Le mode hors ligne vérifie la structure du dépôt, les modules, les profils, les schémas et les prérequis détectables localement. Il omet les contrôles réseau et les essais d'écriture sur l'hôte. Retirez `-Offline` pour contrôler une machine de déploiement. La CI ne dépend pas de la disponibilité d'ICMP.

Pour contrôler les sources de paquets distantes :

```powershell
.\Tools\Validate-AppDatabase.ps1 -ValidateWinget -ValidateChocolatey -GenerateReport
```

`Search-ApplicationSources.ps1` aide à rechercher les identifiants des paquets. Son aide décrit les filtres de sources.

## Maintenance

| Script | Rôle |
|---|---|
| `Test-CatalogFreshness.ps1` | Signale les sources cassées ou suspectes du catalogue. Lancé chaque lundi en CI |
| `lint-fr-diacritics.ps1` | Contrôle les accents des textes français de l'interface. Lancé en CI |
| `Test-PackagesLockRidNeutrality.ps1` | Vérifie que les fichiers de verrouillage NuGet ne nomment aucun identifiant d'exécution. Lancé en CI |
| `Generate-ModuleManifests.ps1` | Crée les manifestes de modules PowerShell manquants |
| `Get-DirectDownloadPublishers.ps1` | Indique l'éditeur qui signe chaque téléchargement direct |
| `Set-DirectDownloadExpectedPublishers.ps1` | Écrit dans le catalogue les éditeurs vérifiés, listés dans le script. Il ne change rien sans `-Apply` |
| `Get-WinForgeVersion.ps1` | Lit la version dans `Config/version.json` |
| `Update-CalendarVersion.ps1`, `Update-ManifestVersions.ps1` | Mettent à jour les métadonnées de version pour une release |
| `Open-TelemetryDashboard.ps1` | Exporte les données de télémétrie et ouvre le tableau de bord |
| `Deployment-Workbench.ps1`, `Test-WinGetConfiguration.ps1` | Voir l'[atelier de déploiement](../Docs/DEPLOYMENT_WORKBENCH.fr.md) |

## Vérification du paquet

```powershell
.\Tools\Test-ReleasePackage.ps1 -ArchivePath '<release.zip>'
```

Ce contrôle compare les schémas, documents d'entrée, scripts et la base d'applications requis avec ce dépôt, et exige un exécutable de l'interface non vide. Il n'exécute pas l'archive. `Build-Release.ps1` inclut `Schemas/`, les README et journaux de modifications anglais et français, puis applique ce contrôle avant de produire la somme de contrôle. La création du paquet modifie les métadonnées de version ; utilisez volontairement le processus de publication.

## Recette du paquet de release

Le workflow "Release acceptance" teste le paquet construit par une exécution de la CI, sur des machines GitHub jetables.

1. Notez l'identifiant de l'exécution de la CI qui a construit le paquet (le nombre à la fin de son adresse, pas le numéro `#` affiché dans la liste), et le nom de son artefact (`WinForge_v<version>`).
2. Dans GitHub Actions, lancez "Release acceptance" à la main avec ces deux valeurs.

Il refuse une exécution qui n'est pas une exécution réussie de la CI lancée par un push sur `main` ou sur une étiquette de version, ainsi qu'une version déjà publiée.

Il est défini dans `.github/workflows/release-acceptance.yml` et exécute `Test-ReleaseAcceptance.ps1`. `Test-GuestAcceptance.ps1` installe et retire des logiciels : il n'accepte qu'une VM VMware ou une machine hébergée par GitHub.

## Contrôles de l'interface

```powershell
.\Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot '<path-to-winsight>'
```

Ce contrôle facultatif compile et lance l'application réelle, pilote la navigation et enregistre les captures dans `TestResults/winsight`. Il nécessite un bureau Windows interactif et un dépôt WinSight. Consultez la [recette visuelle](../Docs/GUI_VM_VISUAL_CHECKLIST.fr.md) et les [tests UIA](../GUI/WinForge.GUI.UITests/README.fr.md).

## Surveillance du système

`Launch-SystemAudit.bat` démarre l'outil de façon interactive. L'interface PowerShell permet l'observation par processus, journal ou durée :

```powershell
.\Tools\System-Audit.ps1 -MonitorProcessName 'msiexec' -GenerateReport -AuditName 'ManualInstall'
.\Tools\System-Audit.ps1 -MonitorLogPath "$env:LOCALAPPDATA\WinForge\Logs" -LogCompletionMarkers 'Deployment completed' -GenerateReport
.\Tools\System-Audit.ps1 -Duration 30 -SampleInterval 5 -GenerateReport
```

La [référence de l'audit système](System-Audit-README.fr.md) décrit les conditions d'arrêt, les rapports, les options et leurs limites. Les opérations d'installation sont distinctes de ces commandes de surveillance.
