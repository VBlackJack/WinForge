# Guide utilisateur WinForge

[English](USER_GUIDE.md)

Version actuelle du framework : `2026122502`.

## Démarrage rapide

1. Extraire l'archive de la release (pour le choix du dossier, voir [Limites de sécurité](#limites-de-sécurité)).
2. Lancer `WinForge.cmd` ou `GUI\WinForge.GUI.exe`, puis accepter la demande de droits administrateur de Windows.
3. Choisir un profil ou ajuster manuellement la sélection d'applications.
4. Démarrer le déploiement et suivre sa progression.

## Runtimes et outils

WinForge démarre sur un PC neuf sans qu'aucun runtime soit déjà installé. Sur la page **Prérequis** :

- **Runtimes** : une ligne par runtime, avec son état et, pour .NET, la fin de prise en charge. Les runtimes nécessaires par défaut, encore pris en charge et introuvables sont cochés : .NET Desktop Runtime 10 et les redistribuables Visual C++. Cocher ou décocher, puis **Installer les runtimes cochés**.
- Une ligne **Vérification impossible** signifie que la détection a échoué ou a été refusée, pas que le runtime est absent. **Vérifier l'état** interroge à nouveau le PC : un runtime installé ou retiré hors de WinForge est pris en compte.
- **Outils** : **Installer les outils** installe Chocolatey et PowerShell 7. Le bouton est désactivé quand les deux sont présents. Seul WinGet est requis pour installer des applications. WinGet est fourni avec "App Installer" du Microsoft Store ; WinForge ne l'installe pas.
- WinForge n'utilise PowerShell 7 que depuis `C:\Program Files\PowerShell\7`. Un PowerShell 7 du Microsoft Store, ou installé pour un seul compte, n'est pas lancé. Sans lui, les applications s'installent et une nouvelle planification s'exécute quand même, avec Windows PowerShell. `-Parallel`, les clés enregistrées de l'API locale et les planifications créées avec PowerShell 7 en ont besoin. Pour le retrouver, cliquez sur **Installer les outils**. Si la page le dit toujours absent, installez PowerShell 7 pour tous les utilisateurs avec le paquet MSI de Microsoft.
- Chocolatey marqué **Refusé** a été trouvé mais n'est pas exécuté : un utilisateur standard pourrait le modifier, il n'est pas sur un disque fixe du PC, ou il est atteint par un lien. La page affiche la raison et ce qu'un administrateur doit faire, par exemple retirer des droits sur un dossier ou enlever ce dossier du PATH. WinGet et les autres sources continuent de fonctionner.

Le déploiement en ligne de commande installe sans question Chocolatey, PowerShell 7, les runtimes par défaut et Java. Lancé dans Windows PowerShell, il continue ensuite dans PowerShell 7 quand celui-ci est dans `C:\Program Files\PowerShell\7`. Ajouter `-SkipPrerequisites` pour n'en installer aucun. Il n'installe plus .NET 6, 8 ni 9 : ajouter `DotNetDesktopRuntime8` à un profil pour obtenir .NET 8, dont la prise en charge a pris fin le 2026-11-10.

## Profils

- `Base` : le minimum après une installation de Windows : runtimes Visual C++ et .NET Desktop, 7-Zip, VLC, PdfCraft, Firefox, Brave, Notepad++ et PowerToys. VLC contient ses propres codecs : aucun pack de codecs n'est installé. PdfCraft est une version précoce (alpha) : il lit, annote, remplit et réorganise les PDF, mais ses auteurs indiquent que modifier un texte déjà présent dans un PDF n'est pas encore fiable.
- `Office` : environnement de productivité.
- `Gaming` : jeux et outils de communication.
- `Personnel` : environnement de développement. Il s'appuie sur `Gaming` : il installe donc aussi les plateformes de jeux et Discord.
- `Enterprise` : outils de sécurité et d'administration. Ses réglages de confidentialité et de pare-feu ne s'appliquent qu'avec `-ApplySystemConfig`.
  Il n'applique aucune stratégie de durcissement, de mot de passe, d'audit ni de conformité.
- `Diagnostic` : outils pour le matériel, les disques, le réseau et la récupération de fichiers. Il n'hérite d'aucun autre profil.

Les profils peuvent hériter d'autres profils. Par exemple, `Gaming` s'appuie sur `Office`, et `Office` sur `Base`.

Les réglages système sont fusionnés clé par clé : un profil enfant ne remplace que
les clés qu'il déclare, et les listes comme `DnsServers` sont remplacées en entier.

À son premier démarrage, l'application copie les profils fournis dans `%LOCALAPPDATA%\WinForge\Profiles`, puis utilise ces copies. Une mise à jour de WinForge ne les remplace pas. Pour obtenir les nouvelles versions des profils fournis, fermer WinForge puis déplacer `Base.json`, `Office.json`, `Gaming.json`, `Personnel.json` et `Enterprise.json` hors de ce dossier : les versions fournies sont de nouveau utilisées. Les déplacer ensemble : ils se partagent les applications, et une application sortie de `Base` peut se trouver maintenant dans `Office`. Les modifications faites dans ces profils restent dans les fichiers déplacés. Votre propre profil qui hérite de `Base` installe alors la liste courte : y ajouter les applications qui vous manquent.

### Options en ligne de commande

Un déploiement installe seulement des applications, sauf si vous lui demandez de modifier Windows avec `-ApplySystemConfig` ou `-ApplyStartupBlacklist`. Les prérequis manquants font partie de ces applications.

Ouvrir PowerShell en administrateur dans le dossier de WinForge, puis lancer par
exemple :

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Win11Environment.ps1 -ProfileName Base
```

Les droits administrateur sont nécessaires même avec `-TestMode`. Sans
`-ProfileName`, le script utilise `Base`.

Le script lit les profils de son propre dossier `Profiles`. Les profils
enregistrés ou mis à jour dans l'application sont dans
`%LOCALAPPDATA%\WinForge\Profiles` et ne sont pas trouvés par leur nom. Pour en
utiliser un, donner son chemin complet, par exemple
`-ProfileName "$env:LOCALAPPDATA\WinForge\Profiles\MyProfile.json"` ; ses profils
parents doivent être dans le même dossier.

WinForge refuse un profil qui ne respecte pas son schéma, affiche la raison et
renvoie 1. Ses profils parents sont vérifiés aussi. L'application ne fait pas ce
contrôle : elle peut afficher ou planifier un profil que la ligne de commande
refuse. La planification est alors créée, mais son exécution se termine avec le
code 1 et n'installe aucune application. Pour lister les profils refusés du dossier `Profiles`
et de l'application, lancez ceci depuis le dossier de WinForge. La commande
n'affiche rien quand tous les profils sont valides :

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Import-Module .\Modules\JsonSchemaValidation.psm1
'.\Profiles', "$env:LOCALAPPDATA\WinForge\Profiles" | ForEach-Object { Test-AllProfiles -ProfilesDirectory $_ } | Where-Object { -not $_.IsValid } | ForEach-Object { $_.FilePath; $_.Errors }
```

Un profil que le menu en console d'une version précédente a créé avec une seule
application est refusé tant que vous ne mettez pas l'application entre crochets,
par exemple `"Applications": ["VSCode"]`.

`Deploy-Win11Environment.ps1` accepte notamment :

- `-ApplySystemConfig` : applique les réglages Windows du profil, copie les
  raccourcis du bureau, groupés par catégorie, dans le menu Démarrer de tous les
  utilisateurs, et épingle le menu Démarrer (ce qui réécrit la disposition de
  l'utilisateur par défaut). Les modifications sont listées avant d'être faites. Il n'y a pas de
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

Le journal de déploiement note chaque valeur avant de la modifier. Il s'agit de
`%LOCALAPPDATA%\WinForge\Logs\deployment_<date>_<heure>.log`, dans le compte qui
a lancé le déploiement ; la page **Journaux** l'affiche. Quand une exécution
lancée dans Windows PowerShell continue dans PowerShell 7, elle écrit deux
journaux : les valeurs sont dans le second. Pour un déploiement planifié,
regarder dans `C:\Windows\System32\config\systemprofile\AppData\Local\WinForge\Logs`
en administrateur.

Pour annuler, utiliser le journal de la **première** exécution : une suivante
note les valeurs posées par WinForge. Dans un PowerShell élevé, en gardant les apostrophes (une
clé peut contenir `{...}`) :

- Valeur de registre : `Set-ItemProperty -Path '<clé>' -Name '<nom>' -Value <donnée>` ;
  si le journal dit qu'elle n'existait pas,
  `Remove-ItemProperty -Path '<clé>' -Name '<nom>'`.
  Le journal affiche `<clé>\<nom> : <type> <donnée>`, par exemple `DWord 1` : ne
  donner que la donnée, entre apostrophes si c'est du texte.
- DNS d'une carte en DHCP :
  `Set-DnsClientServerAddress -InterfaceIndex <index> -ResetServerAddresses` ;
  sinon `-ServerAddresses <adresses>` à la place de la dernière option.
- Service : `Set-Service -Name <nom> -StartupType <type>` ; pour un démarrage
  différé, `sc.exe config <nom> start= delayed-auto`.
- Pare-feu : `Set-NetFirewallProfile -Profile <profil> -Enabled False`.
- Mode d'alimentation : `powercfg.exe /setactive <guid>`.
- Dossiers du menu Démarrer du compte : si le journal de la première exécution
  dit que `LayoutModification.json` a été sauvegardé, recopier la sauvegarde
  qu'il nomme de `%LOCALAPPDATA%\WinForge\Backups\StartMenu` vers
  `%LOCALAPPDATA%\Microsoft\Windows\Shell\LayoutModification.json`. S'il n'en dit
  rien, le fichier n'existait pas : le supprimer.
- Menu Démarrer des nouveaux comptes : si le journal de la première exécution dit
  que la disposition du profil par défaut a été sauvegardée, recopier le fichier
  `DefaultProfile_Backup_<date>.bin` qu'il nomme de
  `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts` vers
  `C:\Users\Default\AppData\Local\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState\start2.bin`
  (`start.bin` sous Windows 11 21H2). S'il n'en dit rien, supprimer ce fichier.
- Raccourcis copiés dans le menu Démarrer de tous les utilisateurs : les
  supprimer des dossiers de catégorie, par exemple `Browser`, dans
  `C:\ProgramData\Microsoft\Windows\Start Menu\Programs`. Le journal liste ces
  catégories.

### Modifier un profil existant

1. Ouvrir `Applications`.
2. Choisir le profil dans le sélecteur `Profil`.
3. Cocher ou décocher les applications dans la grille.
4. Cliquer sur `Mettre à jour le profil`.
5. Lire combien d'applications sont ajoutées et retirées, puis confirmer.

Le fichier du profil est mis à jour avec les applications cochées. Si le profil hérite d'un autre profil, les applications héritées restent sélectionnées car elles appartiennent au parent. Modifier le profil parent pour les retirer, ou enregistrer un nouveau profil sans ce parent.

### Créer un profil

1. Sélectionner les applications souhaitées.
2. Cliquer sur `Sauvegarder le profil`.
3. Choisir un nouveau nom et, si nécessaire, un profil parent.
4. Enregistrer.

## Mises à jour, fichiers de sélection et échecs

Sur la page **Applications** :

- **Rechercher les mises à jour** lance la recherche. **Sélectionner les mises à jour** coche ensuite les applications qui en ont une. Si certaines applications n'ont pas pu être vérifiées, la page les nomme et garde les mises à jour déjà connues.
- Pour laisser une mise à jour de côté, faire un clic droit sur l'application, puis cliquer sur **Ignorer cette version** ou **Ignorer toutes les mises à jour**. Avec **Ignorer cette version**, une version plus récente est de nouveau proposée. Une mise à jour ignorée n'est pas comptée, le filtre **Mises à jour** et **Sélectionner les mises à jour** la laissent de côté, et aucune mise à jour groupée ne la prend. La ligne indique **Mise à jour ignorée**, et la page dit combien de mises à jour sont ignorées. **Mettre à jour**, dans le menu de l'application, l'installe quand même.
- Pour qu'elle soit de nouveau proposée, faire un clic droit sur l'application et cliquer sur **Ne plus ignorer les mises à jour**, ou cliquer sur **Ne plus ignorer** dans **Paramètres**, onglet **Données**, qui liste les mises à jour ignorées. Aucune nouvelle recherche n'est nécessaire.
- La ligne de commande et les planifications ne lisent pas ce choix : elles peuvent mettre à jour une application dont la mise à jour est ignorée.
- Pour faire attendre une nouvelle version, régler **Délai pour les nouvelles versions** dans **Paramètres**, onglet **Données**, en jours (90 au plus, désactivé par défaut). Cela retarde aussi les mises à jour de sécurité. L'âge d'une version vient de la date de version donnée par WinGet ou, à défaut, du jour où WinForge l'a vue proposée pour la première fois. Les dates de version sont lues à la prochaine recherche de mises à jour : d'ici là, une version dont WinForge ne sait rien compte comme vue pour la première fois aujourd'hui. Une version en attente se comporte comme une mise à jour ignorée, et la ligne dit à partir de quelle date elle est proposée. **Mettre à jour**, dans le menu de l'application, l'installe quand même.
- Une application qui publie souvent n'est pas retenue sans fin : après avoir été retenue deux fois le délai, la version du moment est proposée. La ligne de commande et les planifications ne lisent pas ce réglage.
- Quand une autre installation est en cours, une mise à jour attend puis réessaie, après 15, 30, puis 60 secondes. La ligne dit quand aura lieu le prochain essai. Tous les essais partagent le délai accordé à l'application. L'arrêt d'un lot prend toujours effet après l'application en cours.
- Quand une mise à jour échoue parce que des fichiers sont utilisés, le message nomme les programmes qui les utilisent, quand WinForge les trouve. Il ne ferme ni n'arrête jamais un programme : le fermer, puis réessayer.
- **Fichier de sélection** exporte la sélection dans un fichier, ou en importe une.
- Après une opération, le résumé nomme ce qui a échoué et pourquoi. **Relancer les échecs** relance ces éléments. **Historique des exécutions** conserve les résultats.
- Une installation reprise ou relancée ne s'exécute que si l'application est toujours la même dans le catalogue. Sinon, le message demande de la sélectionner de nouveau sur la page **Applications**.
- **Installé, WinForge ne peut pas le mettre à jour** signifie qu'aucune source du catalogue ne peut mettre à jour cette copie. Quand la raison est connue, par exemple un paquet épinglé, elle est affichée à la place. Sinon, utiliser l'outil de mise à jour de l'application.
- Une seule opération s'exécute à la fois. Fermer WinForge pendant un travail demande d'abord confirmation. WinForge ne s'ouvre qu'une fois par session.
- **Mettre à jour le profil** demande d'abord confirmation, puis conserve l'ancien fichier du profil en `.bak`. Il n'y en a qu'un : la mise à jour suivante le remplace. Si la liste est déjà la même, rien n'est enregistré.

## Raccourcis clavier et colonnes

Appuyez sur **F1** pour voir la liste des raccourcis clavier. Pour ouvrir une page, maintenez `Ctrl` et appuyez sur un chiffre de la rangée du haut :

| Raccourci | Page |
|---|---|
| `Ctrl+1` | **Tableau de bord** |
| `Ctrl+2` | **Prérequis** |
| `Ctrl+3` | **Applications** |
| `Ctrl+4` | **Suivi** |
| `Ctrl+5` | **Paramètres** |
| `Ctrl+6` | **Catalogue** |
| `Ctrl+7` | **Journaux** |

Pour choisir les colonnes de la page **Applications** :

1. Cliquez sur le bouton **Colonnes** (icône de tableau).
2. Cochez ou décochez **Favoris**, **Version**, **Statut**, **Catégorie**, **Sources** ou **Journaux**.

Toutes ces colonnes sont affichées par défaut, et votre choix est conservé. **Réinitialiser** les affiche de nouveau toutes.

## Parcours habituel

1. Installer les runtimes nécessaires depuis la page Prérequis.
2. Vérifier les applications sélectionnées.
3. Lancer le déploiement.
4. Consulter les journaux si une étape échoue.
5. Pour retirer ce que WinForge a installé, voir [Rollback et reprise](#rollback-et-reprise).

## Déploiements planifiés

Dans **Paramètres**, ouvrir l'onglet **Planifier**. Choisir un profil, un type de planification, une date et une heure, puis cliquer sur **Planifier**. Une planification hebdomadaire s'exécute le jour de la semaine de la date choisie. **Au démarrage** et **À la connexion** ignorent la date et l'heure. Une planification unique dans le passé est refusée.

Sous la liste des profils, une phrase nomme les applications du profil choisi, profils parents compris, qu'une planification ne peut pas installer. Elle n'empêche pas de planifier. Installez-les depuis la page **Applications**. Les exécutions peuvent encore les signaler en échec : en général, une planification ne voit pas ce qui est installé pour un seul compte.

Une planification s'exécute dans le PowerShell 7 de `C:\Program Files\PowerShell\7` quand il est là au moment où vous la créez. Sinon, elle démarre dans Windows PowerShell, fourni avec Windows. Chaque exécution installe alors PowerShell 7 quand il manque et continue dedans ; quand PowerShell 7 ne peut pas être installé, l'exécution continue dans Windows PowerShell. Un installateur de ces prérequis qui ne se termine pas est arrêté après 60 minutes (10 minutes pour le paquet Chocolatey de PowerShell 7), puis la source suivante est essayée, s'il y en a une. Si vous retirez PowerShell 7 ensuite, une planification créée avec lui ne démarre plus : la colonne **Attention** de la liste indique "Le PowerShell de cette planification n'est plus sur le PC : cliquez sur Mettre à jour."

La planification copie le profil utilisateur sélectionné et tous ses profils parents. Les profils utilisateur ont priorité sur les profils fournis. Les modifications ultérieures des profils ou du catalogue ne changent pas une planification existante ; la supprimer et la recréer pour les prendre en compte.

La tâche s'exécute en tant que SYSTEM : elle n'exécute donc pas le dossier d'installation. La planification copie le moteur, le catalogue et les profils dans `%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`, accessible aux seuls administrateurs et à SYSTEM, et compare chaque fichier copié à sa source. Une planification conserve ainsi la version de WinForge avec laquelle elle a été créée, tant qu'elle n'est pas mise à jour. Le dossier d'installation peut ensuite être déplacé ou supprimé. Supprimer une planification supprime son dossier ; la suppression est refusée tant que la tâche est en cours. Une planification unique déjà exécutée reste en place jusqu'à sa suppression. Pendant une exécution planifiée, le dossier temporaire se trouve dans le dossier du déploiement.

Un déploiement planifié installe les applications du profil et, comme la ligne de commande, Chocolatey, les runtimes par défaut et Java. Il n'applique jamais les réglages Windows, le menu Démarrer ni la liste noire du démarrage. Un déploiement lancé depuis l'application ne les applique pas non plus : utiliser la ligne de commande avec `-ApplySystemConfig` ou `-ApplyStartupBlacklist`. Si le PC est éteint à l'heure choisie, Windows lance le déploiement dès que possible ensuite. Une exécution est arrêtée au bout de 4 heures.

Une planification peut installer les applications proposées seulement par WinGet, pour tous les utilisateurs du PC. WinGet est utilisé après Chocolatey et le téléchargement direct. Microsoft ne prend pas en charge la ligne de commande WinGet pour le compte SYSTEM : WinForge l'utilise parce qu'elle a été essayée sur Windows 11 ARM64 et Windows Server 2025, et une application qu'elle ne peut pas installer est signalée en échec. Windows 11 x64 et Windows 10 n'ont pas été mesurés.

Sur les 59 applications qui n'ont que WinGet ou le Microsoft Store, SYSTEM en a installé 15 sur les deux systèmes, Brave, PdfCraft, NAPS2, Joplin, Shotcut, Subtitle Edit, Krita, darktable, Bulk Crap Uninstaller, Cryptomator, Bruno et VSCodium sur Windows Server 2025 (mesuré le 2026-12-24 ; pas essayé sur Windows 11 ARM64), ainsi que Windows Terminal Preview sur Windows 11 ARM64 seulement (mesuré le 2026-12-23). Visual C++ 2015-2022 x86 et Windows Terminal étaient déjà là sur les deux, et SYSTEM les a vus. UniGetUI, ajouté le 2026-12-31, n'a pas été essayé avec une planification. Les 28 autres restent exclues :

- Microsoft Store seulement (4) : Quick Assist, WiFi Analyzer, WhatsApp Desktop, CUE Splitter.
- Proposées pour un seul compte (10) : Proton Drive, Google Antigravity, Google Antigravity IDE, Ollama, Msty, Poe, Flow Launcher, Jan, Vibe, QuickLook.
- Livrées en fichier ZIP, que WinGet ne sait pas extraire pour SYSTEM (12) : 12 outils NirSoft (FullEventLogView, HashMyFiles, LastActivityView, NetworkInterfacesView, SearchMyFiles, ShellExView, TurnedOnTimesView, UninstallView, USBDeview, WhatIsHang, WifiInfoView, Wireless Network Watcher).
- Codex CLI, qui a besoin d'une autre application livrée en fichier ZIP.
- Handy, qui a besoin du runtime Vulkan, que WinGet ne propose pas pour tous les utilisateurs.

Dix autres ont d'autres sources, mais celles-ci les installent pour le compte SYSTEM seulement, où personne ne peut les lancer, ou ne se terminent jamais : Signal Desktop, Discord, Telegram, Playnite, Textify, AB Download Manager, Postman, Insomnia, balenaEtcher et Spotify (mesuré sur Windows Server 2025 le 2026-12-24). Une planification n'utilise plus Chocolatey ni le téléchargement direct pour elles, ni pour Notion, Tabby et Obsidian, que WinGet installe pour tous les utilisateurs. La règle vaut pour l'application : une autre adresse que vous lui donnez dans le catalogue n'est pas utilisée non plus par une planification.

Une planification les signale en échec dans le journal, avec la raison, sauf si Windows les a déjà. L'exécution continue et se termine avec le code 1. Certaines applications se terminent à la prochaine ouverture de session de chaque compte : les paquets Windows, et GitHub Desktop, qui s'installe alors.

Pour cela, le PC doit avoir App Installer (WinGet) 1.26.510 ou plus récent, qui arrive après une première ouverture de session Windows, et Visual C++ x64, que la planification installe avant les applications. En général, SYSTEM ne voit pas une application installée pour un seul compte, application du Store comprise, sauf si Windows la fournit à tous les comptes. La planification essaie alors de l'installer pour tous les utilisateurs. Si elle y arrive, la copie du compte reste en place. Sinon, l'application est signalée en échec, à chaque exécution. La colonne **Sources** du catalogue indique les sources de chaque application.

Une planification installe tout le profil `Base` (mesuré sur Windows Server 2025 le 2026-12-24). Les autres profils fournis ont des applications qu'elle peut ne pas installer :

- WhatsApp Desktop, dans `Office`, donc aussi dans `Gaming` et `Personnel`.
- Signal Desktop, dans `Office`, donc aussi dans `Gaming` et `Personnel`.
- Discord, dans `Gaming`, donc aussi dans `Personnel`.
- Proton Drive, dans `Personnel`, ainsi que Windows Terminal Preview, installé sur Windows 11 ARM64 seulement, pas sur Windows Server 2025.
- Windows Sandbox, dans `Personnel` et `Enterprise` : Windows Famille ne l'a pas.
- WiFi Analyzer, dans `Diagnostic` : elle vient du Store seulement et est signalée en échec sur un PC physique. Dans une machine virtuelle Hyper-V ou VMware, ou dans Windows Sandbox, elle est ignorée.

Installez-les depuis l'application ou la ligne de commande, et planifiez votre propre profil sans elles, pour que l'exécution ne se termine pas avec le code 1.

Après une mise à jour de WinForge, la colonne **Attention** indique "Utilise une ancienne version de WinForge : cliquez sur Mettre à jour." Sélectionnez la planification et cliquez sur **Mettre à jour**. Elle garde son profil, son jour et son heure, et continue avec cette version. Une planification désactivée le reste. Le profil est celui conservé avec la planification : pour utiliser un profil modifié depuis, supprimez la planification et recréez-la. Si une exécution manquée est en attente, elle est abandonnée.

**Mettre à jour** est refusé, et le message dit pourquoi, quand la planification est en cours ou démarre dans moins de 10 minutes, quand sa date unique est passée, quand sa tâche a été modifiée à la main dans le Planificateur de tâches, quand c'est une ancienne planification non protégée, quand cette version refuse son profil, ou quand elle installe une application que cette version n'a pas, par exemple une que vous aviez ajoutée à la version précédente. Les autres changements faits dans le Planificateur de tâches, comme la durée limite ou la description, ne sont pas gardés.

La planification est refusée lorsqu'un dossier sous `%ProgramData%\WinForgeProtected` appartient à un autre compte, ou peut être modifié par un autre que les administrateurs et SYSTEM. Le message nomme le dossier : un administrateur doit le supprimer, puis recréer les planifications. Les planifications d'une version antérieure au 23 décembre 2026 lisent leur profil dans `%ProgramData%\WinForge\ScheduledProfiles`. Les nouvelles planifications n'utilisent pas ce dossier, et WinForge ne le modifie jamais, même à la suppression d'une telle planification. Le conserver, ainsi que l'ancien dossier d'installation, tant que ces planifications ne sont pas recréées ; un administrateur peut ensuite le supprimer.

Une planification créée par une version antérieure au 23 décembre 2026 s'exécute toujours depuis le dossier d'installation, qu'un utilisateur standard peut parfois modifier. Dans la liste, la colonne **Attention** indique "Planification ancienne non protégée : supprimez-la, puis recréez-la." (en PowerShell, la propriété `NeedsRecreation` est vraie). La sélectionner, cliquer sur **Supprimer**, puis la créer à nouveau. Elle n'est jamais modifiée automatiquement. Si WinForge est mis à jour dans le même dossier, une telle planification, qui s'arrêtait aussitôt, peut se mettre à installer des applications : vérifier la liste après une mise à jour.

Les nouvelles sauvegardes de la disposition du menu Démarrer sont écrites dans `%LOCALAPPDATA%\WinForge\Backups\StartMenuLayouts`, ou dans `%ProgramData%\WinForge\Backups\StartMenuLayouts` pour un déploiement exécuté par SYSTEM. Les sauvegardes du dossier `Backups` de l'installation restent listées.

## Rollback et reprise

Les nouvelles installations réussies sont enregistrées dès leur fin, y compris en parallèle. Les applications détectées avant l'installation sont exclues, même en cas de réinstallation forcée. Le journal persiste entre les processus et reste disponible jusqu'au rollback des entrées ou à son effacement explicite.

Le rollback automatique prend en charge Winget et Chocolatey. Il ne désinstalle jamais un runtime partagé (Visual C++, .NET Desktop Runtime, Java JRE) : d'autres programmes peuvent s'en servir entre-temps. Il le garde, le signale, et retire le reste. Les autres méthodes restent listées pour une récupération manuelle. Un échec partiel conserve les entrées en échec pour une tentative ultérieure et indique le nombre réellement désinstallé. Un fichier de reprise illisible ou impossible à écrire provoque une erreur ; conserver le fichier et résoudre le problème de stockage avant de réessayer.

L'application n'a pas de bouton de rollback. Sur la page **Applications**, sélectionner les applications devenues inutiles, puis cliquer sur **Désinstaller la sélection**. WinForge vérifie que chacune a disparu, sauf les runtimes, les paquets Windows et certains outils comme VS Code et Git. Si l'une est encore détectée après 20 secondes, il le dit et la compte comme ignorée : son programme de désinstallation attend peut-être un clic dans une autre fenêtre, l'application est ouverte, ou une autre copie est installée, une pour votre compte et une pour le PC. Un plan appliqué avec l'[atelier PowerShell](DEPLOYMENT_WORKBENCH.fr.md) peut être annulé seul, après confirmation.

Pour retirer en une fois tout ce que le journal liste, ouvrir PowerShell en administrateur dans le dossier de WinForge, avec le compte qui a fait les installations, et regarder d'abord la liste :

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Import-Module .\Modules\StateManager.psm1
(Get-RollbackState).InstalledApps | ForEach-Object { [pscustomobject]$_ } | Format-Table AppName, Method, InstalledAt
```

La liste couvre toutes les installations enregistrées jusqu'ici pour ce compte, pas seulement la dernière. Celles d'un déploiement planifié sont dans le journal de SYSTEM. La commande suivante désinstalle toutes les entrées Winget et Chocolatey sans demander de confirmation, sauf les runtimes partagés, qui restent sur le PC et sortent de la liste ; les autres restent dans la liste et sont signalées en échec :

```powershell
Import-Module .\Modules\InstallationOrchestrator.psm1
Invoke-Rollback
```

## Catalogue d'applications

- Consulter et modifier la base d'applications depuis l'interface.
- Les modifications conservent les métadonnées de vérification lorsque le contenu de l'application ne change pas.
- Les modifications sont enregistrées dans `Apps\Database\applications.json` du dossier de WinForge. Une nouvelle release extraite dans un autre dossier a son propre catalogue. Pour y reporter vos changements, notez que le catalogue sélectionne une seule application à la fois. Dans l'ancienne version, exportez une par une les applications que vous avez ajoutées (**Exporter**, **Exporter la sélection**), chacune dans son propre fichier, puis utilisez **Importer** sur chaque fichier dans la nouvelle version et choisissez **Ignorer les doublons**. Pour une application fournie que vous avez modifiée, refaites la modification dans la nouvelle version : **Remplacer les existantes** ramène toute l'ancienne entrée, avec son téléchargement, son empreinte et sa détection.
- Dans le dépôt source, lancer `Tools/Validate-AppDatabase.ps1` après une modification de la base. Ce script n'est pas dans l'archive de la release.

## Dépannage

- Vérifier les droits administrateur pour les opérations système.
- Vérifier la connexion internet pour les sources de paquets.
- Lire la cause d'un échec dans le résumé affiché après l'opération, puis utiliser **Relancer les échecs**. **Historique des exécutions**, sur la page **Applications**, conserve les résultats.
- Ouvrir la page **Journaux**, ou le dossier `%LOCALAPPDATA%\WinForge\Logs`.

Pour les contributeurs, le dépôt source (pas l'archive de la release) contient aussi `Run-All-Checks.ps1`, `Tools/Validate-AppDatabase.ps1` et `Tools/Invoke-WinsightSmoke.ps1`.

## Limites de sécurité

- Dans une session élevée, les installateurs que WinForge télécharge lui-même (téléchargements directs, paquet Chocolatey, MSI de PowerShell 7) sont préparés dans un nouveau dossier de `%ProgramFiles%\WinForge-staging` que seuls les administrateurs peuvent modifier, puis supprimés. Si WinForge ne peut pas préparer ce dossier, il n'exécute rien. Après chaque installateur EXE ou ZIP que WinForge télécharge lui-même, son dossier temporaire reste, au cas où un programme qu'il a lancé l'utilise encore. Seuls les administrateurs et le compte qui l'a lancé peuvent le lire, et une exécution ultérieure qui télécharge un installateur le supprime quand il a plus d'un jour.
- Pour détecter les applications, WinForge utilise des outils trouvés via PATH (git, python, node, dotnet, java, code, codex, claude et d'autres). Dans une session élevée, il ne lance un tel outil que si c'est un programme que seuls les administrateurs peuvent modifier. Il ne lance ni un programme rangé dans un dossier de votre compte, ni un alias, ni un script (`.cmd`, `.bat`, `.ps1`), même dans un dossier protégé : il lit le nom du produit et la version dans le fichier du programme, quand il y en a un. Le journal nomme les programmes trouvés et non lancés. C'est normal pour un programme installé pour votre compte : il n'y a rien à réparer. Un programme que seuls les administrateurs peuvent modifier peut lui-même en lancer un autre depuis un dossier de votre compte, comme le fait le gestionnaire de versions Volta. WinForge ne contrôle pas ce second programme.
- Une application détectée ainsi peut s'afficher comme installée sans version. Une version absente ne suffit jamais à proposer une mise à jour ni à installer de nouveau l'application. Quand le fichier n'en dit pas assez, WinForge utilise ses autres moyens : les identifiants, la liste de WinGet et le registre. Si aucun ne montre l'application, elle compte comme non installée, et WinForge peut l'installer à côté de la copie présente. Le journal d'un déploiement lancé par le script le dit. Pour une application détectée par la seule présence de sa commande, comme Git ou Node.js, un programme de ce nom suffit à la compter comme installée, même s'il n'est pas lancé. Les prérequis d'un déploiement n'installent pas Java quand un `java` est présent et n'est pas lancé : le résumé affiche `[NOT RUN]` et le journal dit pourquoi.
- En dehors des planifications, WinForge lance encore `winget` par son nom, trouvé via PATH. Les outils qu'il lance lisent aussi les réglages et les variables d'environnement de votre compte. Un programme sans droits administrateur qui peut les modifier, ou modifier le dossier de WinForge, peut donc faire exécuter son code en administrateur. Extraire WinForge dans un dossier que seuls les administrateurs peuvent modifier, par exemple sous `C:\Program Files`, et ne pas l'utiliser sur un compte où vous ne faites pas confiance à tous les programmes.
- Sur un PC sans Chocolatey, un dossier du PATH où les utilisateurs ordinaires peuvent écrire peut faire passer une application pour déjà installée ; elle est alors ignorée.
- Dans une session élevée, l'application, le script de déploiement et l'atelier ne chargent les modules PowerShell que depuis les dossiers du PC. Un module installé pour votre seul compte n'est pas chargé.
- Les liens, les journaux et les dossiers sont ouverts avec les droits du bureau. Quand WinForge ne peut pas savoir à qui est le bureau, il n'ouvre rien et affiche l'adresse ou le chemin, pour que vous l'ouvriez vous-même. Quand WinForge s'exécute avec un autre compte que celui du bureau, il les ouvre lui-même, dans ce compte.

## Autres limites connues

- Le catalogue ne permet pas d'installer une version choisie : WinGet et Chocolatey installent la dernière. Une version saisie dans un WinForge précédent n'a jamais été appliquée.
- Dans l'éditeur d'application, le type d'installeur d'un téléchargement direct et la version minimum de la détection sont enregistrés mais pas utilisés. WinForge déduit le type d'installeur du nom de fichier de l'adresse. Vider les arguments silencieux d'un téléchargement direct garde les précédents.
- Le fil d'Ariane n'est pas visible.
- Le menu de navigation n'expose aucune action utilisable aux technologies d'assistance.
- Les tests visuels de cette version portent sur des captures d'une machine Windows Server uniquement, pas de Windows 11 ni de Windows 10.

## Références complémentaires

- [Documentation API](API_DOCUMENTATION.fr.md)
- [README du projet](../README.fr.md)

## Préparation et reprise des déploiements

Voir [les aperçus, l'historique et l'atelier PowerShell](DEPLOYMENT_WORKBENCH.fr.md).


## Applications de virtualisation et recette en VM

La campagne VMware du 2026-09-08 ne valide pas le fonctionnement d'un hyperviseur ou d'un émulateur nécessitant la virtualisation matérielle à l'intérieur de l'invité. Un paquet installé et détecté ne prouve pas que son moteur peut démarrer. Cette limite d'environnement ne constitue pas à elle seule un défaut WinForge.

Une recette fonctionnelle demande du matériel physique adapté ou une configuration de virtualisation imbriquée explicitement prise en charge par l'éditeur. Aucun changement de virtualisation imbriquée ni nouvel essai de ces applications n'a été réalisé pour la release du 2026-09-08. Voir les [conditions Microsoft pour Hyper-V imbriqué, en anglais](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Les statuts d'installation historiques sont conservés ; aucun succès n'est déduit de cette exclusion.
