# Architecture WinForge

[English](ARCHITECTURE.md)

WinForge associe un framework PowerShell et une interface WPF .NET 10. Le moteur, les profils, le catalogue, l'interface et les outils de validation sont regroupés dans le dépôt.

## Organisation

| Dossier | Contenu |
|---|---|
| `Core/` | Infrastructure PowerShell, journaux, stockage sécurisé, API et chargement des modules |
| `Modules/` | Installation, mise à jour, restauration, profils, prérequis, planification et configuration système |
| `Apps/Database/applications.json` | Catalogue partagé par PowerShell et l'interface |
| `Profiles/` | Profils intégrés |
| `Config/` | Version, fonctionnalités, API, délais, traductions et sources |
| `Schemas/` | Schémas de validation JSON |
| `GUI/WinForge.GUI/` | Application WPF |
| `GUI/WinForge.GUI.Tests/` | Tests unitaires et contrôles statiques |
| `GUI/WinForge.GUI.UITests/` | Tests de bureau facultatifs |
| `Tools/` | Validation et maintenance |
| `Plugins/` | Plugins découverts à l'exécution. Le dépôt ne contient qu'un modèle, et le paquet publié ne contient pas ce dossier |

## Interface

L'interface suit MVVM. Les ViewModels exposent les commandes et l'état observable ; les services gèrent les fichiers, PowerShell, les dialogues, les paramètres, les profils et les déploiements. Des coordinateurs prennent en charge les opérations applicatives par lots. `OperationGate` autorise une seule opération à la fois sur le PC, toutes pages confondues : prenez-le avant d'en lancer une, puis libérez-le. WinForge s'ouvre une seule fois par session Windows : un second lancement affiche la première fenêtre. Les applications lancées depuis WinForge passent par le bureau et ne s'exécutent pas en administrateur.

Les textes affichés proviennent de `Resources.resx` et `Resources.fr.resx`. Les ressources de `App.xaml` et du pont de thème centralisent les jetons visuels.

## Profils

Un profil contient `Name`, `Description`, `Inherits`, `Applications` et éventuellement `Version` et `SystemConfig`. Le chargeur vérifie le niveau racine de chaque profil avec `Schemas/deployment-profile.schema.json`. Un profil qui échoue est refusé, de même qu'un profil qui en hérite. Un parent absent, ou un schéma illisible, donne un avertissement. Le refus est une `InvalidDataException` : aucun code ne doit décider d'après le texte d'un message. Un déploiement installe seulement les applications. `SystemConfig` n'est appliqué qu'avec `-ApplySystemConfig` de `Deploy-Win11Environment.ps1`, qui organise aussi le menu Démarrer. Un réglage hérité est fusionné clé par clé. Au premier lancement, les profils intégrés sont migrés vers le dossier utilisateur.

La page Applications permet d'appliquer un profil, d'enregistrer une sélection et de mettre à jour le profil sélectionné. Les applications héritées restent définies dans le parent. La mise à jour d'un enfant écrit sa sélection directe, préserve les autres propriétés, dont `SystemConfig`, et remplace atomiquement le fichier complet.

## Thèmes

`Resources/FluentThemeBridge.xaml` fournit les pinceaux de secours pour le concepteur. À l'exécution, `ThemeService` applique la palette ThemeForge et actualise les pinceaux sémantiques : états, fonds, textes, bordures, icônes et sélection.

## API

L'API locale est configurée dans `Config/api-settings.json` et implémentée dans `Core/RestApiServer.psm1`. Elle utilise les clés d'API, la protection CSRF et la limitation de débit. Elle expose la version, les profils, les applications, le déploiement, la restauration et l'état des caches. Consultez la [référence API](API_DOCUMENTATION.fr.md) pour le cycle asynchrone du déploiement.

## Isolation des plugins

Les plugins sont découverts dans `Plugins/`. Quand l'isolation est activée, deux contrôles s'appliquent :

- L'analyse AST autorise une liste explicite de commandes et de types .NET. Les références à d'autres types et leurs accès statiques sont refusés.
- Le chargement et les hooks s'exécutent dans un processus de travail avec un runspace déclaré `ConstrainedLanguage` avant compilation du code.

`Import-Plugin` conserve le texte validé et les noms des fonctions exportées comme données. Il ne charge pas ce texte dans la session principale quand l'isolation est activée. Chaque hook importe la même copie dans le processus contraint, en conservant les variables de module et les fonctions auxiliaires. Une modification ultérieure du fichier source ne modifie pas le handler enregistré.

Lorsque `trustedPublishers` est renseigné, le point d'entrée doit aussi posséder une signature Authenticode valide provenant d'un éditeur autorisé.

## Détection par commande

`Detection.Command` est encadré par deux listes dans `Config/detection-allowlist.json` : `allowedExecutables` et `allowedArguments`. Elles sont appliquées à la détection graphique, à la vérification après mise à jour et aux modules PowerShell. Une configuration absente, illisible ou invalide refuse cette détection et produit un diagnostic. Le moteur PowerShell indique alors ces applications comme non installées, sauf si winget les liste. L'interface les distingue : une règle refusée, en erreur ou trop longue laisse un état indéterminé.

L'autorisation d'un interpréteur ne suffit pas : ses arguments pourraient contenir du code. Les arguments autorisés sont donc limités aux requêtes de détection prévues.

Les règles de registre suivent de la même façon `Config/detection-registry-policy.json` : une clé n'est lue que si elle correspond à `allowedPatterns` et à aucune entrée de `blockedPatterns`. Ces deux fichiers de détection n'ont pas de schéma et ne sont pas couverts par le contrôle décrit plus bas.

## Confiance dans les dossiers et dans Chocolatey

WinForge s'exécute en administrateur, et un déploiement planifié s'exécute en tant que SYSTEM. Ce qu'ils lancent ne doit pas venir d'un endroit qu'un utilisateur standard peut modifier.

- `Core/DirectoryTrust.psm1` indique qui peut modifier un dossier. `Get-DirectoryTrustViolation` retourne les comptes, autres que ceux de confiance, qui le possèdent ou peuvent le modifier. `Find-ReparsePointInPath` retourne la première jonction ou le premier lien symbolique d'un chemin.
- `New-ProtectedStagingDirectory`, dans le même module, crée le dossier où un installeur téléchargé est préparé : téléchargements directs, paquet Chocolatey et MSI de PowerShell 7. Dans une session élevée, c'est un nouveau dossier `<Program Files>\WinForge-staging\WinForge-staging-<guid>` que seuls Administrateurs et SYSTEM peuvent modifier, et rien n'est lancé s'il ne peut pas être créé. Il n'est pas sous ProgramData, où tout utilisateur peut créer des dossiers. Pour un téléchargement direct, l'installeur y reçoit aussi son dossier `TEMP`. `Remove-ProtectedStagingDirectory` supprime le dossier ensuite. Dans une session élevée, le dossier `TEMP` d'un installeur EXE ou ZIP est un second dossier de préparation, qui n'est pas supprimé : un programme resté ouvert peut encore l'utiliser. Seuls les administrateurs, SYSTEM et le compte qui a lancé l'installeur peuvent le lire. Une exécution ultérieure qui prépare un téléchargement retire les dossiers de plus d'un jour, y compris ceux qu'une exécution interrompue a laissés. Une racine `WinForge-staging` existante est acceptée quand seuls les comptes de confiance sur Program Files peuvent la modifier. Dans une session non élevée, le dossier est dans le dossier temporaire de l'utilisateur.
- `Core/ChocolateyTrust.psm1` est le seul moyen, pour le moteur et les outils, de lancer Chocolatey. `Get-RunnableChocolatey` cherche `choco.exe` dans PATH. Dans une session élevée, il contrôle avant chaque exécution le programme, son dossier, les parents de ce dossier et le `choco.exe` principal lancé par `bin\choco.exe`. Il retourne `Program`, le chemin à lancer, ou `Refusal`, la raison pour laquelle un programme présent n'est pas lancé. Les deux sont vides quand Chocolatey est absent.
- `Resolve-DetectionProgram` applique la même règle à une commande de détection qui nomme `choco`. Un Chocolatey refusé compte comme installé, avec une version inconnue.
- `Resolve-ElevatedCommand`, dans le même module, applique ce contrôle aux autres commandes des règles de détection, ainsi qu'à `dotnet` et `java` dans les prérequis. Dans une session élevée, elle lit elle-même PATH, sans PATHEXT, et cherche `.exe`, `.cmd`, `.bat` et `.ps1`. Seul un `.exe` de confiance est lancé, par son chemin complet. Contrairement à Chocolatey, un compte administrateur propriétaire du programme, de son dossier ou d'un dossier parent ne suffit pas : un programme de ce compte pourrait le modifier sans élévation. Un programme dont le chemin contient un crochet ou un accent grave n'est pas lancé non plus : PowerShell peut lire ce chemin comme un autre. Un script n'est pas lancé, même dans un dossier de confiance : il lance des programmes que personne n'a contrôlés. Un programme de confiance peut faire de même, comme le gestionnaire de versions Volta : ce second programme n'est pas contrôlé.
- Un programme qui n'est pas lancé est décrit d'après son fichier ; un script, d'après le programme du même nom un dossier au-dessus, quand il existe.
- Quand cette description ne prouve pas l'application, ou quand un programme de confiance répond non alors qu'un autre a été écarté avant lui, la règle est indécise, et les identifiants, la liste de WinGet et le registre sont consultés. S'ils ne montrent rien, l'application compte comme non installée, et le moteur écrit un avertissement dans le journal. Une règle sans texte attendu demande seulement si la commande est là : un programme qui n'est pas lancé prouve alors l'application.
- `winget` ne passe pas par cette fonction. `Modules/ParallelDetection.psm1`, que rien n'appelle, ne l'utilise pas non plus.
- `Core/PackagedProgramTrust.psm1` juge un programme d'un paquet Microsoft avant qu'un compte sans profil ne l'exécute. `Get-RunnableWinGet` est le moyen par lequel le moteur trouve WinGet. Une session qui n'est pas SYSTEM lance `winget` par son nom. Une planification n'utilise jamais ce nom : ses prérequis passent par Chocolatey, ou par un téléchargement direct pour PowerShell 7, et le moteur prend `winget.exe` dans le dossier du paquet App Installer sous `Program Files\WindowsApps`, et ne l'exécute qu'après un contrôle de la version, du propriétaire et des droits du dossier et de ses parents, de la signature Microsoft, du runtime Visual C++ et du dossier temporaire. Le chemin contient la version et change à chaque mise à jour du paquet : il est demandé à chaque fois et jamais enregistré.
- Pour SYSTEM, les sources d'une application sont essayées dans cet ordre : Chocolatey, téléchargement direct, WinGet, Store. Ce qu'une planification installait avant que WinGet soit accessible reste installé de la même façon, et Microsoft ne prend pas en charge la ligne de commande WinGet pour SYSTEM.
- `GUI/WinForge.GUI/Services/DirectoryTrustRules.cs`, `ChocolateyProgramService.cs` et `ElevatedCommandResolver.cs` appliquent les mêmes règles dans l'interface. Modifiez les deux côtés ensemble : `Tests/ElevatedCommands.Tests.ps1` et `ElevatedCommandTests.cs` portent les mêmes cas principaux.
- `GUI/WinForge.GUI/Services/PowerShell/PowerShellHost.cs` porte la seule règle qui choisit le PowerShell que l'application lance : le `pwsh.exe` de `%ProgramFiles%\PowerShell\7`, sinon le Windows PowerShell du dossier Windows. L'application s'exécute avec élévation : PATH, l'alias du Store et les dossiers du compte ne sont donc pas utilisés. La relance d'un déploiement en ligne de commande dans PowerShell 7 utilise le même fichier de Program Files.
- L'instruction sur le chemin des modules garde, dans une session élevée, les dossiers de modules du PC. Elle est écrite à trois endroits qui doivent rester identiques : `PowerShellHost.cs`, qui la place avant chaque script de l'application, `Deploy-Win11Environment.ps1` et `Tools/Deployment-Workbench.ps1`. `Tests/ElevatedModulePath.Tests.ps1` les compare. Elle n'emploie que le langage et des appels .NET, car une cmdlet chercherait déjà un module. L'ouverture d'un runspace parallèle réécrit le chemin des modules du processus : l'installation parallèle le rétablit, et la lecture du registre pour la détection n'ouvre aucun runspace.
- `GUI/WinForge.GUI/Services/DesktopOpener.cs` ouvre les liens, les journaux et les dossiers. Il accepte une adresse http ou https, ou un chemin complet existant. Le shell de l'utilisateur du bureau l'ouvre sans droits administrateur. Quand le shell appartient à un autre compte, l'application l'ouvre elle-même. Quand le compte ne peut pas être établi, l'ouverture est refusée plutôt que faite avec élévation.
- Une installation reprise ou relancée n'utilise sa définition enregistrée que tant qu'elle est égale à l'entrée du catalogue (`AppInstallationCoordinator`). Pour une telle installation, le catalogue décide ; l'enregistrement ne fait que le confirmer.

`Modules/ScheduledDeployment.psm1` copie le moteur, le catalogue et les profils dans `%ProgramData%\WinForgeProtected\ScheduledProfiles\<id>`. Seuls Administrateurs et SYSTEM peuvent posséder ou modifier ce dossier. Un dossier qui ne respecte pas cette règle est refusé, jamais réparé. Le PowerShell de la tâche est choisi à la création de la planification : le PowerShell 7 de Program Files, sinon le Windows PowerShell du dossier système. PATH n'est pas utilisé. Une exécution démarrée dans Windows PowerShell continue dans PowerShell 7 de la même façon qu'un déploiement en ligne de commande.

Un profil est lu par `Read-ProfileText` (`Core/Core.psm1`) partout dans le moteur : UTF-8 d'abord, puis la page de code ANSI de Windows quand les octets ne sont pas de l'UTF-8 valide. Les deux versions de PowerShell ne lisent pas de la même façon un fichier sans marque d'ordre des octets : aucun autre lecteur ne doit être ajouté. L'application suit la même règle avec `ProfileTextReader` (`GUI/WinForge.GUI/Helpers`).

## Validation et dépendance

Ces commandes demandent le dépôt source : le paquet publié ne contient ni les sources de `GUI/`, ni `Tests/`, ni la plupart des `Tools/`.

`Test-AllConfigurationFiles` associe les fichiers de configuration à leurs schémas. Un schéma requis manquant provoque un échec. Un fichier de configuration pour lequel aucun schéma n'est requis est ignoré quand il n'en a pas. Ces contrôles sont intégrés à `Invoke-JsonSchemaValidation` et à `Tools/Validate-Framework.ps1`.

`Config/build-dependencies.json` fixe le commit ThemeForge utilisé en CI et par `Tools/Resolve-ThemeForge.ps1`. Une surcharge explicite de source MSBuild sert au développement et change ce périmètre.

```powershell
.\Tools\Resolve-ThemeForge.ps1
dotnet build GUI/WinForge.slnx -c Release
dotnet test GUI/WinForge.GUI.Tests/WinForge.GUI.Tests.csproj -c Release --no-build
dotnet test GUI/WinForge.GUI.UITests/WinForge.GUI.UITests.csproj -c Release --no-build
```

Les tests UIA nécessitent une activation explicite. Consultez les [outils](https://github.com/VBlackJack/WinForge/blob/main/Tools/README.fr.md) et les [tests](https://github.com/VBlackJack/WinForge/blob/main/Tests/README.fr.md).
