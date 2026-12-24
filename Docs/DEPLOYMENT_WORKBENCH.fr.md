# Préparation et reprise des déploiements

[English](DEPLOYMENT_WORKBENCH.md)

La page Applications propose **Aperçu du plan** et **Historique des exécutions**.
L'aperçu détecte les installations et conserve les définitions sélectionnées sans
installer de logiciel. Il présente l'action, la version détectée, l'ordre des
sources, les preuves disponibles, les besoins possibles d'élévation ou de
redémarrage et les limites du retour arrière. La détection des fonctionnalités
Windows peut nécessiter une élévation. Une erreur de détection interrompt l'aperçu
au lieu d'être interprétée comme une absence.
L'aperçu est enregistré comme plan dans `%LocalAppData%\WinForge\plans`, et son
chemin est affiché dans le compte rendu. L'atelier PowerShell peut lire ce fichier.

L'historique ouvre un reçu GUI dans `%LocalAppData%\WinForge\state`, affiche les
résultats et versions observées, puis propose de relancer uniquement les éléments
échoués, ignorés ou non tentés. Une relance n'installe une application que si son
entrée du catalogue est égale à celle qui a été enregistrée. Sinon, le message demande
de la sélectionner de nouveau. Une application sortie du catalogue n'est pas installée.
Les anciens reçus sans
définition exigent que l'application existe encore dans le catalogue. Les reçus
interrompus ou illisibles sont conservés ; la rétention existante s'applique aux
reçus terminés.

Juste après un lot, le résumé liste aussi les échecs et leur raison, et
**Relancer les échecs** relance la même opération sur ces seules applications.

## Atelier PowerShell

1. Ouvrir PowerShell en administrateur.
2. Aller à la racine du dépôt, ou dans le dossier extrait de la release qui contient `WinForge.cmd`.
3. Si Windows refuse les scripts issus d'un téléchargement, les autoriser pour cette fenêtre seulement.
   Une stratégie de groupe peut encore les refuser :

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
```

`Plan` trouve les profils fournis par leur nom. Pour un profil enregistré dans
l'application, donner son nom et son dossier, par exemple
`-ProfileName MonProfil -ProfilesDirectory "$env:LOCALAPPDATA\WinForge\Profiles"`.
Ses profils parents sont aussi lus dans ce dossier. Un chemin complet seul ne suffit
pas : les parents seraient lus dans le dossier `Profiles` fourni.
Choisir un nouveau chemin pour chaque plan :

```powershell
.\Tools\Deployment-Workbench.ps1 -Action Plan -ProfileName Base -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Plan -ProfileName Office -Path .\new-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Compare -ReferencePath .\base-plan.json -Path .\new-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Apply -Path .\base-plan.json -WhatIf
.\Tools\Deployment-Workbench.ps1 -Action Apply -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action History -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Retry -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Rollback -Path .\base-plan.json
.\Tools\Deployment-Workbench.ps1 -Action Compliance -Path .\base-plan.json
```

Par défaut, un plan ignore les applications déjà installées. Ajouter `-ForceUpdate`
à l'action `Plan` pour les mettre à jour.

L'application et le retour arrière modifient les logiciels et demandent confirmation.
Le plan doit être exécuté sur sa machine et son compte d'origine. Un verrou exclusif
empêche deux processus d'utiliser simultanément le même reçu. Chaque tentative est
enregistrée atomiquement avant et après l'installation. Une interruption conserve
une entrée incertaine ; la reprise réévalue l'installation avant de poursuivre.
Un logiciel découvert après interruption n'est pas attribué au journal pour un
retour arrière automatique.

Le retour arrière désinstalle uniquement les nouveaux paquets Winget ou Chocolatey
identifiés par les succès de ce plan. Les logiciels préexistants sont préservés, ainsi que les runtimes partagés (Visual C++,
.NET Desktop Runtime, Java JRE), dont d'autres programmes peuvent se servir entre-temps.
Les autres méthodes nécessitent une reprise manuelle. Une désinstallation échouée
conserve son reçu pour une nouvelle tentative. Les anciennes versions et paramètres
Windows ne sont pas restaurés. Les reçus GUI et les plans PowerShell ont des schémas
distincts : utiliser leur interface respective.

Dans une session administrateur, WinForge n'exécute pas un Chocolatey auquel il ne peut
pas se fier, par exemple s'il est modifiable par un utilisateur standard : le retour
arrière de ses paquets échoue alors avec cette raison et peut être retenté. Dans un plan
créé avec `-ForceUpdate`, le statut `UpdateUnavailable` signifie qu'aucun gestionnaire
de paquets n'a pu proposer de mise à jour pour une application installée : ce n'est pas
un échec, et Retry ne relance pas cette application.

## Reproductibilité et preuves

Les plans conservent l'origine héritée des applications, les définitions résolues,
la version du profil et la configuration système. La comparaison signale les
changements de définition, de version observée et de configuration. L'atelier
applique uniquement les logiciels ; la configuration système sert à la comparaison.
Le contrôle de conformité compare la détection actuelle à la référence observée
et signale explicitement les versions inconnues.

Les versions distantes restent variables, sauf si la définition contient :

```json
"SourceLock": {
  "Method": "Winget",
  "Identifier": "7zip.7zip",
  "Version": "24.09"
}
```

Le verrouillage Winget ou Chocolatey exige l'identifiant exact et interdit le repli
vers une autre source. Il est incompatible avec une méthode personnalisée. Une
version déjà installée différente ou inconnue nécessite une réconciliation, sans
mise à niveau ou rétrogradation silencieuse. Le verrouillage ne garantit ni la
disponibilité future du paquet chez l'éditeur, ni l'identité des octets téléchargés.

`SourceEvidence` concerne un identifiant de source précis. Découverte du paquet,
vérification du téléchargement et essai d'installation sont des observations datées
distinctes. Les observations absentes restent **Non mesuré**. L'ancien indicateur
`Verified` ne constitue pas une preuve d'installation. Un changement d'identifiant
invalide les anciennes preuves. Une source explicitement indisponible se distingue
d'une source non testée.

## Recette dans une VM jetable

`Tools/Test-GuestAcceptance.ps1` fonctionne uniquement avec élévation, dans une VM
VMware ou une machine hébergée par GitHub dont le nom correspond exactement à
`ExpectedComputerName`. Partir d'un état propre avec WinGet et le MSI PowerShell 7
installé pour toute la machine, sans 7-Zip et avec Telnet Client désactivé. Le script
installe une ancienne version donnée de 7-Zip, vérifie la mise à jour, le retour arrière
partiel et une tâche planifiée réellement exécutée sous SYSTEM depuis la copie protégée
du moteur, avec sa copie du profil. Telnet reste activé pour représenter le cas non pris
en charge par le retour arrière. La recette est réussie quand `Passed` vaut true dans le
rapport, avec quatre scénarios.

```powershell
.\Tools\Test-GuestAcceptance.ps1 -ExpectedComputerName WINFORGE-LAB `
    -ReportPath C:\WinForgeReports\run-01\acceptance.json
```

`-RootPath` désigne le dossier du WinForge à tester ; sans lui, le script teste le
dossier situé au-dessus du sien. Une valeur vide est refusée. Le workflow "Release
acceptance" lance le script sur une machine hébergée par GitHub, avec `-RootPath`
désignant le paquet de version extrait.

Exécuter exclusivement sur une machine jetable. Le script ne crée ni ne restaure
l'instantané. Le média Windows fourni détermine la référence : un média modifié
ne valide pas le comportement sur un média Microsoft propre.
`Tests/DeploymentExecution.Tests.ps1` tue et relance séparément un vrai processus
avec des installateurs inertes, sans modifier les logiciels de l'hôte.

Pour tester un paquet de release sur une machine GitHub jetable, lancer à la main le
workflow `Release acceptance` avec l'identifiant de l'exécution de la CI et le nom de son artefact.

## Prototype limité de configuration WinGet

`Tools/Test-WinGetConfiguration.ps1` lance `winget configure test` sur une
configuration examinée et conserve son empreinte, le code de sortie natif et la
sortie. Il n'applique aucune configuration. WinGet peut télécharger des modules
de ressources et exécuter leurs méthodes Test : examiner leurs éditeurs au préalable.
Ce prototype facultatif ne remplace pas le moteur de déploiement.

```powershell
.\Tools\Test-WinGetConfiguration.ps1 -ConfigurationPath .\Config\Examples\developer-mode-disabled.winget -ReportPath .\winget-test.json
```

## Prérequis d'exécution

Un déploiement planifié sous SYSTEM utilise le PowerShell 7 de Program Files s'il est là à
la création de la planification, sinon le Windows PowerShell du dossier système. Une
installation MSIX de PowerShell 7 pour un utilisateur n'est jamais utilisée. La tâche
contient le chemin complet de l'exécutable.
Les commandes natives avec délai maximal prennent également en charge Windows
PowerShell 5.1, y compris les arguments contenant des guillemets.

Utiliser `Get-ApplicationsInstallationStatus -Refresh` pour comparer les versions
immédiatement après une modification. Une version en cache ne prouve pas une mise
à jour. Le prototype `Tools/Test-WinGetConfiguration.ps1` nécessite l'activation
explicite des fonctions de configuration par `winget configure --enable` et exécute
uniquement les tests des ressources.

Les historiques GUI et plans CLI restent distincts. La restauration des anciennes
versions, celle de la configuration système et une recette exhaustive lecteur
d'écran/DPI dépassent le contrat de rollback validé. L'interruption et la reprise
sont testées avec des installateurs de recette isolés ; un installateur tiers peut
laisser des modifications partielles nécessitant sa propre procédure de réparation.

## Validation historique : v2026090703

Ces résultats ont été mesurés sur v2026090703. Les versions suivantes sont couvertes par
la [validation de release](RELEASE_VALIDATION.fr.md).

La recette Windows 11 Pro du 7 septembre 2026 a validé l'installation de 7-Zip 24.09,
la mise à jour vers la version observée 26.02.00.0, le retour arrière partiel et
l'exécution sous SYSTEM avec une copie protégée du profil. La tâche a renvoyé le
code 0. Le retour arrière retire 7-Zip et conserve volontairement Telnet, méthode
non prise en charge ; le nettoyage du laboratoire peut ensuite désactiver Telnet.
Ces résultats ne constituent pas une certification de tout le catalogue.

Le processus de déploiement a été interrompu pendant
l'exécution de son enfant winget.exe. La reprise a terminé le deuxième élément en
deux tentatives, sans rejouer la fonctionnalité Windows déjà réussie (une tentative).
Cela ne garantit pas l'annulation transactionnelle des modifications internes d'un
installateur tiers quelconque.
