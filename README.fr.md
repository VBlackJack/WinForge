# WinForge

[English](README.md) · [Télécharger](https://github.com/VBlackJack/WinForge/releases/latest) · [Guide utilisateur](Docs/USER_GUIDE.fr.md) · [Mettre à jour](#mettre-winforge-à-jour)

**Choisissez vos applications, prévisualisez les changements et préparez votre PC Windows.**

WinForge réunit l'installation, les mises à jour et les profils réutilisables dans une interface de bureau. Partez d'un profil prêt à l'emploi ou sélectionnez uniquement les applications utiles, puis suivez les opérations et leurs journaux.

Version **2026122403** · Windows 10/11 · Français et anglais · Apache 2.0

## Télécharger et démarrer

Il faut Windows 10 21H2 ou ultérieur en 64 bits, ou Windows 11, un compte administrateur et une connexion Internet.

1. Ouvrez la [dernière release](https://github.com/VBlackJack/WinForge/releases/latest).
2. Dans **Assets**, téléchargez `WinForge_v2026122403.zip` et son fichier `.zip.sha256`. Si la dernière release porte un autre numéro, prenez le ZIP et le `.zip.sha256` de cette release. Ne prenez pas les archives **Source code** de GitHub.
3. [Vérifiez le téléchargement](#vérifier-le-téléchargement).
4. Extrayez tout le ZIP dans un nouveau dossier que seuls les administrateurs peuvent modifier, par exemple `C:\Program Files\WinForge` ([pourquoi](Docs/USER_GUIDE.fr.md#limites-de-sécurité)).
5. Ouvrez ce dossier et double-cliquez sur **WinForge.cmd**. Conservez les fichiers fournis ensemble.
6. Sur un PC neuf, ouvrez d'abord **Prérequis** : la page indique si WinGet est présent et installe les runtimes dont vos applications ont besoin (**Installer les runtimes cochés**).
7. Ouvrez **Applications** pour choisir votre première installation.

- WinForge demande les droits administrateur à chaque démarrage.
- Le paquet n'est pas signé : Windows affiche un éditeur inconnu. Vérifiez d'abord le téléchargement.
- WinGet est requis. Il est fourni avec "App Installer" du Microsoft Store ; WinForge ne l'installe pas.
- L'environnement .NET de l'interface est inclus : le SDK .NET n'est pas nécessaire.

## Votre première installation

1. Choisissez un **profil**, ou cochez individuellement les applications de la liste.
2. Cliquez sur **Scanner les installations** pour actualiser l'état de votre PC.
3. Vérifiez les applications cochées. Utilisez la recherche et les filtres pour affiner la sélection.
4. Ouvrez **Aperçu du plan** pour examiner les opérations proposées et leurs limites. Rien n'est installé à cette étape.
5. Cliquez sur **Installer la sélection** et suivez la progression.
6. Ouvrez **Historique des exécutions** et choisissez le fichier `batch-...json` le plus récent pour examiner le résultat. En cas d'échec, lisez le message et les journaux avant de réessayer les applications concernées.

Pour découvrir WinForge, commencez par quelques applications avant d'appliquer un profil complet.

## Choisir un profil de départ

| Profil | Usage conseillé |
| --- | --- |
| **Base** | Le minimum après une installation de Windows : runtimes, navigateurs, vidéo, PDF, archives, éditeur de texte et PowerToys |
| **Office** | Bureautique, documents, PDF et collaboration |
| **Gaming** | Plateformes de jeux et communication |
| **Personnel** | Développement et poste personnel avancé |
| **Enterprise** | Collaboration, administration à distance, réseau et documents pour poste professionnel (sans stratégies de durcissement) |
| **Diagnostic** | Outils pour le matériel, les disques, le réseau et la récupération de fichiers, seuls, sans Base |

Les profils s'appuient les uns sur les autres et installent aussi les applications de leur parent : Office inclut Base, Gaming inclut Office, Personnel inclut Gaming, et Enterprise inclut Base. Diagnostic n'inclut aucun autre profil. Vérifiez la sélection complète avant l'installation : le profil est un point de départ, pas une obligation.

Pour réutiliser votre sélection, cliquez sur **Sauvegarder le profil**. Pour modifier le profil sélectionné, ajustez les cases puis cliquez sur **Mettre à jour le profil**. Les applications héritées doivent être retirées du profil parent. [Comprendre les profils](Docs/USER_GUIDE.fr.md#profils).

Par leur nom, les scripts PowerShell ne trouvent que les profils du dossier `Profiles` de WinForge. Les profils enregistrés dans l'application sont dans `%LOCALAPPDATA%\WinForge\Profiles`, et leurs parents doivent être dans le même dossier. Pour en utiliser un, donnez à `Deploy-Win11Environment.ps1` le [chemin complet de son fichier JSON](Docs/USER_GUIDE.fr.md#options-en-ligne-de-commande), et à l'[atelier de déploiement](Docs/DEPLOYMENT_WORKBENCH.fr.md#atelier-powershell) son nom avec `-ProfilesDirectory`.

## Les usages courants

| Je veux... | Où commencer |
| --- | --- |
| Installer les runtimes d'un PC neuf (.NET, Visual C++, Java) | **Prérequis** |
| Rechercher les mises à jour | **Applications**, puis **Rechercher les mises à jour** |
| Retrouver le résultat d'une installation | **Applications**, puis **Historique des exécutions** ; **Journaux** pour le détail |
| Changer le thème, la langue ou les options d'accessibilité | **Paramètres** |
| Ajouter ou corriger une définition d'application | **Catalogue** |
| Automatiser des déploiements avec PowerShell | [Atelier de déploiement](Docs/DEPLOYMENT_WORKBENCH.fr.md) |

## Ce qu'il faut savoir

- Le catalogue contient **204 applications**. Les sources et la prise en charge varient selon l'application ; le catalogue n'est pas entièrement certifié.
- Installation et validation du fonctionnement sont distinctes. Le fonctionnement des applications de virtualisation est hors du périmètre des essais dans notre VM jetable. Il doit être vérifié sur du matériel physique adapté ou une configuration de virtualisation imbriquée prise en charge.
- L'application de bureau installe ce que vous sélectionnez et ne modifie pas les réglages Windows.
- `Deploy-Win11Environment.ps1`, utilisé en ligne de commande et par les déploiements planifiés, installe d'abord les outils et les runtimes par défaut qui manquent (Chocolatey, PowerShell 7, .NET Desktop Runtime 10, Visual C++, Java 21), puis les applications du profil. En ligne de commande, `-SkipPrerequisites` saute cette première étape. Une planification installe aussi les applications proposées seulement par WinGet, avec quelques limites ([détails](Docs/USER_GUIDE.fr.md#déploiements-planifiés)). Les réglages Windows et le menu Démarrer ne changent qu'avec `-ApplySystemConfig` ; `-TestMode` liste les modifications et n'en fait aucune. Voir les [options en ligne de commande](Docs/USER_GUIDE.fr.md#options-en-ligne-de-commande).
- Par défaut, Windows refuse les scripts PowerShell issus d'un ZIP téléchargé. Ouvrez PowerShell en tant qu'administrateur dans le dossier de WinForge et lancez le script ainsi : `powershell -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Win11Environment.ps1 -ProfileName Base`. La même forme convient pour `.\Tools\Deployment-Workbench.ps1`.
- Le retour arrière se fait depuis PowerShell, pas depuis l'application de bureau : l'[atelier de déploiement](Docs/DEPLOYMENT_WORKBENCH.fr.md) peut supprimer les nouveaux paquets WinGet ou Chocolatey d'un plan qu'il a appliqué. Il ne restaure ni une ancienne version d'application ni la configuration Windows. Dans l'application de bureau, utilisez **Désinstaller la sélection** sur la page **Applications**.
- Les reçus de l'interface et les plans de déploiement PowerShell utilisent des formats distincts.
- Le [rapport de validation du 2026-09-08](Docs/Validation/20260908/README.fr.md) porte sur une version antérieure, dont le catalogue comptait 195 applications ; 21 ont été installées pendant les essais. Il décrit les affichages, les parcours vocaux et les installations testés, ainsi que les écarts connus à cette date.

## Mettre WinForge à jour

1. Fermez WinForge.
2. [Vérifiez](#vérifier-le-téléchargement) le nouveau ZIP et extrayez-le dans un autre dossier.
3. Conservez l'ancien dossier jusqu'à la vérification de la nouvelle version.

Les paramètres et les profils sont dans `%LOCALAPPDATA%\WinForge` : la nouvelle version les retrouve. Vérifiez ensuite trois points :

- **Catalogue** : les applications ajoutées ou modifiées restent dans l'ancien dossier. Le catalogue sélectionne une seule application à la fois : dans l'ancienne version, exportez une par une les applications que vous avez ajoutées (**Exporter**, **Exporter la sélection**), chacune dans son propre fichier, puis utilisez **Importer** sur chaque fichier dans la nouvelle version et choisissez **Ignorer les doublons**. Pour une application fournie que vous avez modifiée, refaites la modification dans la nouvelle version : **Remplacer les existantes** ramène toute l'ancienne entrée, avec son téléchargement, son empreinte et sa détection.
- **Profils** : WinForge continue d'utiliser les copies des profils fournis faites à son premier démarrage. Pour obtenir les nouveaux, fermez WinForge et déplacez `Base.json`, `Office.json`, `Gaming.json`, `Personnel.json` et `Enterprise.json`, les cinq ensemble, hors de `%LOCALAPPDATA%\WinForge\Profiles`. Refaites ensuite vos modifications avec **Mettre à jour le profil**. Copiez les profils que vous avez placés vous-même dans le dossier `Profiles` de l'ancienne version vers le même dossier de la nouvelle. Un profil donné par son chemin complet en ligne de commande a besoin de ses parents à côté de lui : copiez dans son dossier les nouveaux profils fournis dont il hérite.
- **Déploiements planifiés** : une fois vos propres applications importées, dans la nouvelle version, **Paramètres**, onglet **Planifier**, sélectionnez chaque planification qui utilise une ancienne version et cliquez sur **Mettre à jour**. Si la colonne **Attention** indique "Planification ancienne non protégée", supprimez-la et recréez-la.

Consultez le [journal des changements](CHANGELOG.fr.md) pour les changements qui touchent votre usage.

## Vérifier le téléchargement

Ouvrez PowerShell dans le dossier contenant les deux fichiers téléchargés, puis exécutez :

```powershell
$expected = ((Get-Content .\WinForge_v2026122403.zip.sha256 -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash .\WinForge_v2026122403.zip -Algorithm SHA256).Hash
if ($actual -and $expected -eq $actual) { 'OK' } else { 'CHECKSUM MISMATCH' }
```

Extrayez et lancez WinForge uniquement si le résultat est **OK**. Sinon, téléchargez à nouveau les deux fichiers depuis la même release.

## Aide et documentation

- [Guide utilisateur](Docs/USER_GUIDE.fr.md) : profils, déploiement et dépannage.
- [Index de la documentation](Docs/README.fr.md) : administration, PowerShell et développement.
- [Signaler un problème](https://github.com/VBlackJack/WinForge/issues) : indiquez les versions de WinForge et Windows, l'application et le message d'erreur. Retirez les secrets des journaux partagés.
- [Contribuer](https://github.com/VBlackJack/WinForge/blob/main/CONTRIBUTING.fr.md) · [Licence](LICENSE)
