# Validation de release

[English](RELEASE_VALIDATION.md)

## v2026122502 : recette sur une machine jetable

Publiée le 2026-12-25. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51829277984) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51826522173) sur le commit `ad89a8768483bf3fa85edebca9319f75befcd34f`, et c'est ce fichier exact qui a été publié. SHA256 : `55533965209C1317CBB95DE4B5375B5D891A8B40FAA228ADB7993F1945D55A7D`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM, avec PowerShell 7 et Chocolatey | 14 contrôles sur 14 |
| Vrai déploiement planifié sous SYSTEM, sans eux | 22 contrôles sur 22 |
| Mise à jour de planifications créées avec la v2026122501 publiée, puis une exécution sous SYSTEM | 35 contrôles sur 35 |
| Application, dont la mise à jour depuis la v2026122501 publiée | 9 tests sur 9 |

SYSTEM a installé LocalSend, que seul WinGet fournit, pour tous les utilisateurs dans les deux cas. Les captures des pages principales ont été regardées dans les deux langues.

Les planifications de la v2026122401 ont réussi les [essais des planifications](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) sur Windows Server et sur Windows 11 ARM64. Ces essais n'ont pas été refaits pour cette version.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10, Windows 11 x64. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

Le workflow `Release acceptance` teste le paquet construit par une exécution de la CI. Il se lance à la main avec l'identifiant de l'exécution et le nom de l'artefact, et n'est pas un contrôle obligatoire. Il a deux travaux, moteur et application. Le travail du moteur s'exécute deux fois, la seconde sans PowerShell 7. Chaque exécution a sa propre machine GitHub jetable (`windows-latest`, une image Windows Server, pas Windows 11). Chaque travail extrait l'archive et marque chaque fichier comme téléchargé d'Internet.

Chaque travail n'accepte le paquet que si tout ceci est vrai :

- L'exécution de la CI est une exécution réussie de `ci.yml` de ce dépôt, lancée par un push sur `main` ou sur une étiquette de version. Pour publier, prendre l'exécution de l'étiquette, qui construit son propre ZIP.
- La version contenue dans le paquet est celle du nom de l'artefact, et cette version n'est pas encore publiée.
- L'archive correspond à son fichier `.sha256`.

Chaque travail note dans ses résultats l'exécution, le commit, la version et le SHA256 du ZIP.

### Moteur

`Tools/Test-ReleaseAcceptance.ps1` lance le script de déploiement du paquet depuis Windows PowerShell 5.1, avec `-ExecutionPolicy Bypass`. Le Java de la machine est d'abord retiré du PATH : il est dans un dossier que tout utilisateur peut modifier, donc WinForge ne le lance pas. Le premier déploiement doit installer Java :

- Mode test : il liste les trois applications, n'installe rien et ne change aucun réglage.
- Trois installations réelles, une par source : Notepad++ (WinGet), WinMerge (Chocolatey), WinDirStat (téléchargement direct avec son SHA256). Le programme, son entrée de désinstallation et sa source sont contrôlés sans WinForge, puis avec la détection du paquet. Le téléchargement direct doit avoir été préparé dans `%ProgramFiles%\WinForge-staging`. .NET Desktop 10, Visual C++ et Java doivent être présents.
- Seconde exécution : elle ne lance aucune installation, dit que les trois applications et Java sont déjà installés, et ne fait pas revenir un fichier supprimé exprès.
- Réglages : les serveurs DNS, les services listés et l'affichage des extensions de fichiers ne changent pas, alors que le profil de test demande à les modifier sans `-ApplySystemConfig`.
- Sont aussi contrôlés : le code de sortie 1 pour un profil absent, `-ValidateSources` en mode test, où chaque source des trois applications doit être saine ; aucun dossier de téléchargement restant ; `%ProgramFiles%\WinForge-staging` existe et Users ne peut pas le modifier.

Ensuite, `Tools/Test-GuestAcceptance.ps1` exécute quatre scénarios avec les modules du paquet : installation d'un 7-Zip plus ancien, sa mise à jour, un retour arrière partiel (une fonctionnalité Windows reste), et une tâche planifiée exécutée en SYSTEM depuis la copie protégée. Dans ce dernier scénario, un script de substitution remplace le script de déploiement et note le compte et le profil reçus.

- Déploiement planifié : `Tools/Test-ScheduledAcceptance.ps1` planifie 7-Zip, LocalSend (seul WinGet le fournit) et FluentCleaner (téléchargement direct avec son SHA256) avec le paquet, puis exécute la tâche en SYSTEM jusqu'à sa fin, sans rien remplacer. Il note ce que dit le journal, ce que montre la machine, si SYSTEM trouve WinGet et quel WinGet le moteur utilise. Les trois applications doivent être installées pour tous les utilisateurs, LocalSend comprise, sans copie réservée à SYSTEM, le résultat de la tâche doit être 0 et aucun réglage ne doit changer. Il supprime ensuite la planification.
- Mise à jour d'une planification : le travail télécharge la dernière version publiée, avec les mêmes contrôles que la mise à jour ci-dessous, et cette version crée trois planifications : une quotidienne, une hebdomadaire désactivée et une désactivée pour les refus. `Tools/Test-ScheduleUpdateAcceptance.ps1` met ensuite à jour les deux premières avec le paquet, depuis un autre dossier. Chacune doit garder ses jours, son heure et son état, rien ne doit démarrer tout seul pendant 11 minutes, puis la quotidienne est exécutée en SYSTEM jusqu'à sa fin. Les tâches changées ou ajoutées à la main doivent être refusées et laissées telles quelles.

### Moteur sans PowerShell 7

La seconde exécution du travail du moteur retire 7-Zip, PowerShell 7 et Chocolatey de la machine, puis exécute le même déploiement planifié avec `-WindowsPowerShell`. La tâche doit démarrer dans Windows PowerShell, installer Chocolatey et PowerShell 7, puis continuer dans PowerShell 7. La même planification s'exécute ensuite une seconde fois : elle doit continuer dans PowerShell 7 sans l'installer de nouveau.

### Application

`GUI/WinForge.GUI.UITests` pilote `WinForge.GUI.exe` du paquet :

- F1 et Ctrl+1 à Ctrl+7 avant l'ouverture de tout dialogue.
- Mise à niveau, sur des fichiers écrits : le test écrit des réglages et un profil personnel comme la version v2026090801 les écrit, puis démarre le paquet. La langue, le thème, la taille de fenêtre, les installations parallèles, la colonne masquée et le profil sont conservés.
- Mise à niveau depuis la release précédente : le job télécharge la dernière release publiée, contrôle son ZIP avec son fichier `.sha256` et l'empreinte donnée par GitHub, et note le tag et le SHA256 dans `previous-version.json`. Sur des données utilisateur vides, cette version s'exécute réellement : boîte de premier démarrage fermée, thème, langue et installations parallèles modifiés, profil personnel enregistré à partir de trois applications, fenêtre déplacée et redimensionnée. Le paquet démarre ensuite sur les mêmes données : ces choix sont conservés, le profil sélectionne les mêmes applications (celles que le nouveau catalogue contient encore), son fichier est inchangé et aucune boîte de dialogue n'apparaît.
- Captures des sept pages, en anglais et en français, à deux largeurs (par défaut et 900). Le test prouve que chaque page s'ouvre ; les images sont relues par une personne.

## Référence historique : v2026122501

Publiée le 2026-12-25. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51683388820) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51680306279) sur le commit `0e52eda6e582fc9bd554e2119769dba57b1d1804`, et c'est ce fichier exact qui a été publié. SHA256 : `CA95DBCF27888030A142BE82006AC8B7D22F27A519276DA7C0BBB1705F3ED5A6`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM, avec PowerShell 7 et Chocolatey | 14 contrôles sur 14 |
| Vrai déploiement planifié sous SYSTEM, sans eux | 22 contrôles sur 22 |
| Mise à jour de planifications créées avec la v2026122403 publiée, puis une exécution sous SYSTEM | 35 contrôles sur 35 |
| Application, dont la mise à jour depuis la v2026122403 publiée | 9 tests sur 9 |

SYSTEM a installé LocalSend, que seul WinGet fournit, pour tous les utilisateurs dans les deux cas. Les captures des pages principales ont été regardées dans les deux langues.

Les planifications de la v2026122401 ont réussi les [essais des planifications](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) sur Windows Server et sur Windows 11 ARM64. Ces essais n'ont pas été refaits pour cette version.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10, Windows 11 x64. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

## Référence historique : v2026122403

Publiée le 2026-12-24. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51598660559) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51595386042) sur le commit `441251d9d1c961c48e3ea862e35085816bcb2748`, et c'est ce fichier exact qui a été publié. SHA256 : `F0AF123DB0577D3F4B50737D7492D68D4064CAE29EDFAE2DE4BA27BCCAD01293`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM, avec PowerShell 7 et Chocolatey | 14 contrôles sur 14 |
| Vrai déploiement planifié sous SYSTEM, sans eux | 22 contrôles sur 22 |
| Mise à jour de planifications créées avec la v2026122402 publiée, puis une exécution sous SYSTEM | 35 contrôles sur 35 |
| Application, dont la mise à jour depuis la v2026122402 publiée | 9 tests sur 9 |

SYSTEM a installé LocalSend, que seul WinGet fournit, pour tous les utilisateurs dans les deux cas. Les captures des pages principales ont été regardées dans les deux langues.

Les planifications de la v2026122401 ont réussi les [essais des planifications](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) sur Windows Server et sur Windows 11 ARM64. Ces essais n'ont pas été refaits pour cette version.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10, Windows 11 x64. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

## Référence historique : v2026122402

Publiée le 2026-12-24. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51527635258) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51524806693) sur le commit `418eefc3b3bea90e00c989d1501a2f9030586b0e`, et c'est ce fichier exact qui a été publié. SHA256 : `1B904F9D8375E933C0341A5ACD6336A952A1C4AC7361EFD163AA33CEA8ADE422`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM, avec PowerShell 7 et Chocolatey | 14 contrôles sur 14 |
| Vrai déploiement planifié sous SYSTEM, sans eux | 22 contrôles sur 22 |
| Application, dont la mise à jour depuis la v2026122401 publiée | 9 tests sur 9 |

SYSTEM a installé LocalSend, que seul WinGet fournit, pour tous les utilisateurs dans les deux cas. Les captures des pages principales ont été regardées dans les deux langues.

Les planifications de la v2026122401 ont réussi les [essais des planifications](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) sur Windows Server et sur Windows 11 ARM64. Ces essais n'ont pas été refaits pour cette version.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10, Windows 11 x64. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

## Référence historique : v2026122401

Publiée le 2026-12-24. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51505700067) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51503317634) sur le commit `7e043c909d0f1f098c2864f8968f1938716c2e4f`, et c'est ce fichier exact qui a été publié. SHA256 : `B805C513975C43AC2225BDC36EC31D21D073E65D5A7BCE652DDBF6B7088279EE`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM, avec PowerShell 7 et Chocolatey | 14 contrôles sur 14 |
| Vrai déploiement planifié sous SYSTEM, sans eux | 22 contrôles sur 22 |
| Application, dont la mise à jour depuis la v2026122301 publiée | 9 tests sur 9 |

SYSTEM a installé LocalSend, que seul WinGet fournit, pour tous les utilisateurs dans les deux cas. Les captures des pages principales ont été regardées dans les deux langues.

Avant la fabrication de ce ZIP, avec le même code des planifications, les [essais des planifications](https://github.com/VBlackJack/WinForge/actions/runs/51459843685) ont réussi sur Windows Server et sur Windows 11 ARM64, dont un Chocolatey qui ne finit jamais et que WinForge arrête au bout de 10 minutes.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10, Windows 11 x64. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

## Référence historique : v2026122301

Publiée le 2026-12-23. L'[exécution de la recette](https://github.com/VBlackJack/WinForge/actions/runs/51298558760) a testé le ZIP construit par l'[exécution de l'étiquette](https://github.com/VBlackJack/WinForge/actions/runs/51296477789) sur le commit `1aec43917ee8414c732066feea67934f304676cc`, et c'est ce fichier exact qui a été publié. SHA256 : `EF7BA6067F4E877B2EDD0F78A233DF497ECB2F6383D59EE8BF9FDA4E79B39F83`.

| Partie | Résultat |
|---|---|
| Moteur | 41 contrôles sur 41 |
| Installation, mise à jour, retour arrière partiel, tâche SYSTEM | 4 scénarios sur 4 |
| Vrai déploiement planifié sous SYSTEM | 11 contrôles sur 11 |
| Application, dont la mise à jour depuis la v2026090801 publiée | 9 tests sur 9 |

Dans le déploiement planifié, SYSTEM n'a pas trouvé WinGet : LocalSend, que seul WinGet fournit, n'a pas été installé, a été signalé en échec, et la tâche s'est terminée avec 1. C'est la limite documentée, pas une installation acceptée. Les captures des sept pages ont été regardées dans les deux langues.

Non couvert : une installation lancée depuis la fenêtre de l'application, l'installation des runtimes depuis la page Prérequis, Windows 10 et 11. La ligne de commande a été testée avec `-ExecutionPolicy Bypass`.

## Référence historique : v2026090801

Les corrections de lisibilité, DPI, annonces vocales et vérification du retour arrière sont incluses dans v2026090801. La [recette du 2026-09-08](Validation/20260908/README.fr.md) conserve les identités des candidats et les résultats exacts : 40 combinaisons visuelles, 10 contrôles ciblés des thèmes clairs et parcours NVDA enregistrés. La suite locale sur la version finale compte 790 tests .NET réussis ; la campagne PowerShell précédente compte 2 006 réussis et six ignorés. La CI réexécute ses contrôles sur les révisions de livraison.

Le premier lot catalogue est clos avec 21 essais et 20 versions détectées. La détection VLC reste incomplète ; les 195 applications et leurs sources alternatives ne sont pas entièrement certifiées. Le fonctionnement des applications de virtualisation est hors de la recette VM, comme précisé ci-dessous.

Les sections suivantes conservent les preuves de la release précédente et leurs dates. Leurs mentions de main et de candidat non publié décrivent cet état historique.

## Référence historique : v2026090703

La recette VMware Windows 11 Pro a validé l'installation de 7-Zip 24.09, la mise à
jour vers la version observée 26.02.00.0, le retour arrière partiel et une tâche
SYSTEM avec code de sortie 0 et copie protégée du profil. Un processus de
 déploiement réel interrompu pendant winget.exe a repris sans rejouer le premier
élément terminé : une tentative pour celui-ci, deux pour le second.

Le prototype WinGet Configuration Test a vérifié DeveloperMode=false avec la
ressource Microsoft.Windows.Settings et renvoyé 0. Aucun Configure apply exécuté.
L'exemple est dans Config/Examples/developer-mode-disabled.winget.

Contrôles locaux : 2005 tests Pester réussis, 6 ignorés, couverture 53,94 % pour un
seuil de 48 % ; 787 tests .NET ; 5 tests UIA. La CI de publication relance la suite
complète sur la révision commitée.

## Vérification après publication, 2026-09-08

La release [v2026090703](https://github.com/VBlackJack/WinForge/releases/tag/v2026090703)
est publiée. La PR #32 est fusionnée ; main et le tag pointent sur
`84cbc5d1d78698a750132499afd3c1033d49940d`. Les CI main 34156567128 et tag
34156586036 ont réussi. Le résultat CI final est de 2011 tests Pester réussis
et 1 ignoré ; les compteurs locaux ci-dessus décrivent le passage local antérieur.

La recette locale du 2026-09-08 clôt la matrice visuelle de 40 combinaisons,
qualifie les parcours vocaux NVDA enregistrés et clôt un premier lot catalogue
de 21 essais. Les corrections concernent un candidat non publié. La couverture
des 195 applications reste partielle ; les limites ci-dessous ne promettent pas
de nouvelles fonctions.

La [recette du 2026-09-08](Validation/20260908/README.fr.md) conserve les preuves
du lot catalogue réel, de la parole NVDA et des corrections locales. Elle distingue
le paquet publié du candidat non publié.

## Limites

- Les preuves sont propres à chaque paquet. Ni les résultats en VM ci-dessous ni le
  workflow de recette ne certifient les 210 applications du catalogue. LDPlayer, Windsurf
  et Perplexity ont quitté le catalogue.
- Le rollback désinstalle seulement les nouveaux paquets pris en charge. Il ne
  restaure ni anciennes versions ni configuration Windows.
- Les reçus GUI et plans CLI utilisent des formats distincts.
- UIA vérifie navigation, libellés, focus et rapport. La restitution vocale complète
  et toutes les combinaisons physiques de moniteurs/DPI ne sont pas certifiées.
- L'interruption du processus ne rend pas les installateurs tiers transactionnels ;
  leur procédure de réparation peut rester nécessaire.
- Une planification SYSTEM utilise le PowerShell 7 de Program Files, ou Windows PowerShell
  s'il était absent à la création de la planification. Un paquet MSIX d'un utilisateur n'est
  jamais utilisé.


## Applications de virtualisation et recette en VM

La campagne VMware du 2026-09-08 ne valide pas le fonctionnement d'un hyperviseur ou d'un émulateur nécessitant la virtualisation matérielle à l'intérieur de l'invité. Un paquet installé et détecté ne prouve pas que son moteur peut démarrer. Cette limite d'environnement ne constitue pas à elle seule un défaut WinForge.

Une recette fonctionnelle demande du matériel physique adapté ou une configuration de virtualisation imbriquée explicitement prise en charge par l'éditeur. Aucun changement de virtualisation imbriquée ni nouvel essai de ces applications n'a été réalisé pour v2026090801. Voir les [conditions Microsoft pour Hyper-V imbriqué, en anglais](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization). Les statuts d'installation historiques sont conservés ; aucun succès n'est déduit de cette exclusion.
