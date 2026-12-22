# Guide utilisateur WinForge

[English](USER_GUIDE.md)

Version actuelle du framework : `2026090801`.

## Démarrage rapide

1. Extraire l'archive de la release.
2. Lancer `WinForge.cmd` ou l'exécutable de l'interface.
3. Choisir un profil ou ajuster manuellement la sélection d'applications.
4. Démarrer le déploiement et suivre sa progression.

## Runtimes et outils

WinForge démarre sur un PC neuf sans qu'aucun runtime soit déjà installé. Sur la page **Prérequis** :

- **Runtimes** : une ligne par runtime, avec son état et, pour .NET, la fin de prise en charge. Les runtimes nécessaires par défaut, encore pris en charge et introuvables sont cochés : .NET Desktop Runtime 10 et les redistribuables Visual C++. Cocher ou décocher, puis **Installer les runtimes cochés**.
- Une ligne **Vérification impossible** signifie que la détection a échoué ou a été refusée, pas que le runtime est absent. **Vérifier l'état** interroge à nouveau le PC : un runtime installé ou retiré hors de WinForge est pris en compte.
- **Outils** : **Installer les outils** installe Chocolatey et PowerShell 7. Seul WinGet est requis. Il est fourni avec "App Installer" du Microsoft Store ; WinForge ne l'installe pas.

Le déploiement en ligne de commande installe sans question les runtimes par défaut et Java. Il n'installe plus .NET 6, 8 ni 9 : ajouter `DotNetDesktopRuntime8` à un profil pour obtenir .NET 8.

## Profils

- `Base` : applications et utilitaires essentiels.
- `Office` : environnement de productivité.
- `Gaming` : jeux et outils de communication.
- `Personnel` : environnement de développement.
- `Enterprise` : outils de sécurité et d'administration. Ses réglages de confidentialité et de pare-feu ne s'appliquent qu'avec `-ApplySystemConfig`.
  Il n'applique aucune stratégie de durcissement, de mot de passe, d'audit ni de conformité.

Les profils peuvent hériter d'autres profils. Par exemple, `Gaming` s'appuie sur `Office`, et `Office` sur `Base`.

Les réglages système sont fusionnés clé par clé : un profil enfant ne remplace que
les clés qu'il déclare, et les listes comme `DnsServers` sont remplacées en entier.

### Options en ligne de commande

Un déploiement installe seulement des applications, sauf demande contraire.

`Deploy-Win11Environment.ps1` accepte notamment :

- `-ApplySystemConfig` : applique les réglages Windows du profil, organise le menu
  Démarrer et l'épingle (ce qui réécrit la disposition de l'utilisateur par
  défaut). Les modifications sont listées avant d'être faites. Il n'y a pas de
  retour arrière : le journal de déploiement note les anciens serveurs DNS de
  chaque carte, le type de démarrage des services et l'état du pare-feu, pour une
  restauration manuelle.
- `-TestMode` : liste les mêmes modifications et n'en fait aucune.
- `-SkipSystemConfig` : n'applique aucun changement système, même avec les autres
  options.
- `-ApplyStartupBlacklist` : désactive les entrées de démarrage listées dans
  `Config/startup-blacklist.json`. Désactivé par défaut. Les entrées Run de `HKLM`
  et le dossier Démarrage commun concernent tous les comptes du PC.

Pour restaurer une entrée de démarrage, ouvrir son enregistrement sous
`%LOCALAPPDATA%\WinForge\Backups\Startup` : recréer la valeur de registre (clé,
nom, type, donnée), remettre le raccourci à son emplacement d'origine, ou lancer
`Enable-ScheduledTask -TaskName <nom> -TaskPath <chemin>`.

Avec `-ApplySystemConfig`, les réglages par utilisateur vont au compte qui lance
le déploiement (nommé dans la liste, avec un avertissement si ce n'est pas
l'utilisateur du bureau). Les serveurs DNS d'un PC membre d'un domaine ne sont
pas modifiés ; ailleurs, seules les cartes physiques et les cartes Hyper-V
externes, actives et avec une passerelle IPv4 par défaut, sont modifiées ; aucune
autre carte virtuelle, comme un VPN, n'est touchée. Les widgets sont masqués pour tous
les comptes.

### Restaurer les réglages Windows

Le journal de déploiement note chaque valeur avant de la modifier. Pour annuler,
utiliser le journal de la **première** exécution : une suivante note les valeurs
posées par WinForge. Dans un PowerShell élevé, en gardant les apostrophes (une
clé peut contenir `{...}`) :

- Valeur de registre : `Set-ItemProperty -Path '<clé>' -Name '<nom>' -Value <donnée>` ;
  si le journal dit qu'elle n'existait pas,
  `Remove-ItemProperty -Path '<clé>' -Name '<nom>'`.
- DNS d'une carte en DHCP :
  `Set-DnsClientServerAddress -InterfaceIndex <index> -ResetServerAddresses` ;
  sinon `-ServerAddresses <adresses>` à la place de la dernière option.
- Service : `Set-Service -Name <nom> -StartupType <type>` ; pour un démarrage
  différé, `sc.exe config <nom> start= delayed-auto`.
- Pare-feu : `Set-NetFirewallProfile -Profile <profil> -Enabled False`.
- Mode d'alimentation : `powercfg.exe /setactive <guid>`.
- Disposition du menu Démarrer : recopier le fichier depuis
  `%LOCALAPPDATA%\WinForge\Backups\StartMenu`.
### Modifier un profil existant

1. Ouvrir `Applications`.
2. Choisir le profil dans le sélecteur `Profil`.
3. Cocher ou décocher les applications dans la grille.
4. Cliquer sur `Mettre à jour le profil`.

Le fichier du profil est mis à jour avec les applications cochées. Si le profil hérite d'un autre profil, les applications héritées restent sélectionnées car elles appartiennent au parent. Modifier le profil parent pour les retirer, ou enregistrer un nouveau profil sans ce parent.

### Créer un profil

1. Sélectionner les applications souhaitées.
2. Cliquer sur `Sauvegarder le profil`.
3. Choisir un nouveau nom et, si nécessaire, un profil parent.
4. Enregistrer.

## Parcours habituel

1. Installer les runtimes nécessaires depuis la page Prérequis.
2. Vérifier les applications sélectionnées.
3. Lancer le déploiement.
4. Consulter les journaux si une étape échoue.
5. Utiliser le rollback si nécessaire.

## Déploiements planifiés

Ouvrir l'onglet des déploiements planifiés dans les paramètres avec les droits administrateur. Choisir un profil, un déclencheur et une date/heure, puis créer le déploiement.

La planification copie le profil utilisateur sélectionné et tous ses profils parents. Les profils utilisateur ont priorité sur les profils fournis. Les modifications ultérieures des profils ne changent pas une planification existante ; la recréer pour les prendre en compte.

La tâche s'exécute en tant que SYSTEM : elle n'exécute donc pas le dossier d'installation. La planification copie le moteur et les profils dans `%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`, accessible aux seuls administrateurs et à SYSTEM, et compare chaque fichier copié à sa source. Une planification conserve ainsi la version de WinForge avec laquelle elle a été créée : la recréer après une mise à jour. Le dossier d'installation peut ensuite être déplacé ou supprimé. Supprimer une planification supprime son dossier ; la suppression est refusée tant que la tâche est en cours. Une planification unique déjà exécutée reste en place jusqu'à sa suppression. Pendant une exécution planifiée, le dossier temporaire se trouve dans le dossier du déploiement.

La planification est refusée lorsqu'un dossier sous `%ProgramData%\WinForgeProtected` appartient à un autre compte, ou peut être modifié par un autre que les administrateurs et SYSTEM. Le message nomme le dossier : un administrateur doit le supprimer, puis recréer les planifications. Les planifications d'une version antérieure utilisaient `%ProgramData%\WinForge\ScheduledProfiles`. Ce dossier n'est plus utilisé et n'est jamais modifié, même à la suppression d'une telle planification : il peut être supprimé à la main.

Une planification créée par une version antérieure s'exécute toujours depuis le dossier d'installation, qu'un utilisateur standard peut parfois modifier. Elle est signalée comme à recréer (`NeedsRecreation`) : la supprimer puis la créer à nouveau. Elle n'est jamais modifiée automatiquement.

Les nouvelles sauvegardes de la disposition du menu Démarrer sont écrites dans `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts`, ou dans `%ProgramData%\WinForge\Backups\StartMenuLayouts` pour un déploiement exécuté par SYSTEM. Les sauvegardes du dossier `Backups` de l'installation restent listées.

## Rollback et reprise

Les nouvelles installations réussies sont enregistrées dès leur fin, y compris en parallèle. Les applications détectées avant l'installation sont exclues, même en cas de réinstallation forcée. Le journal persiste entre les processus et reste disponible jusqu'au rollback des entrées ou à son effacement explicite.

Le rollback automatique prend en charge Winget et Chocolatey. Les autres méthodes restent listées pour une récupération manuelle. Un échec partiel conserve les entrées en échec pour une tentative ultérieure et indique le nombre réellement désinstallé. Un fichier de reprise illisible ou impossible à écrire provoque une erreur ; conserver le fichier et résoudre le problème de stockage avant de réessayer.

## Catalogue d'applications

- Consulter et modifier la base d'applications depuis l'interface.
- Les modifications conservent les métadonnées de vérification lorsque le contenu de l'application ne change pas.
- Utiliser `Tools/Validate-AppDatabase.ps1` après une modification de la base.

## Dépannage

- Vérifier les droits administrateur pour les opérations système.
- Vérifier la connexion internet pour les sources de paquets.
- Relancer les contrôles avec `Run-All-Checks.ps1`.
- Valider la base d'applications avec `Tools/Validate-AppDatabase.ps1`.
- Exécuter le test d'interface facultatif avec `Tools/Invoke-WinsightSmoke.ps1` lors de modifications des parcours de bureau.

## Références complémentaires

- [Documentation API (anglais)](API_DOCUMENTATION.md)
- [README du projet](../README.fr.md)

## Préparation et reprise des déploiements

Voir [les aperçus, l'historique et l'atelier PowerShell](DEPLOYMENT_WORKBENCH.fr.md).


## Applications de virtualisation et recette en VM

La campagne VMware du 2026-09-08 ne valide pas le fonctionnement d'un hyperviseur ou d'un émulateur nécessitant la virtualisation matérielle à l'intérieur de l'invité. Un paquet installé et détecté ne prouve pas que son moteur peut démarrer. Cette limite d'environnement ne constitue pas à elle seule un défaut WinForge.

Une recette fonctionnelle demande du matériel physique adapté ou une configuration de virtualisation imbriquée explicitement prise en charge par l'éditeur. Aucun changement de virtualisation imbriquée ni nouvel essai de ces applications n'a été réalisé pour cette release. Voir les [conditions Microsoft pour Hyper-V imbriqué, en anglais](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Les statuts d'installation historiques sont conservés ; aucun succès n'est déduit de cette exclusion.
