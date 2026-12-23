# Tests UIA de WinForge

[English](README.md)

Ces tests lancent l’application WPF réelle, la pilotent avec UI Automation et produisent des captures PNG. Ils sont ignorés par défaut, car ils exigent un bureau Windows interactif.

Le banc de test démarre `WinForge.GUI.dll` via `dotnet` pour éviter l’élévation UAC imposée par le manifeste `requireAdministrator` de l’exécutable produit.

Depuis la racine du dépôt :

```powershell
$env:WINFORGE_RUN_UIA = '1'
$env:WINFORGE_UIA_ARTIFACTS = '<repo-root>\TestResults\ui-screenshots'
dotnet test GUI\WinForge.GUI.UITests\WinForge.GUI.UITests.csproj --configuration Release
```

Les captures sont enregistrées dans `WINFORGE_UIA_ARTIFACTS`, ou à défaut dans un dossier horodaté sous `%TEMP%\WinForge\UIA`.

## Mode paquet

Placez dans `WINFORGE_UIA_PACKAGE_EXE` le chemin du fichier `GUI\WinForge.GUI.exe` d'un paquet de version extrait : les tests démarrent cet exécutable au lieu de la sortie de compilation. Il exige les droits d'administrateur, les tests se lancent donc depuis une console élevée.

Le mode paquet **écrase les paramètres et les profils de l'utilisateur courant**. Il n'écrit que sur un agent hébergé par GitHub, ou quand `WINFORGE_UIA_DISPOSABLE_COMPUTER` contient le nom de la machine. Utilisez une machine jetable.

Il ajoute les captures de chaque page en anglais et en français à deux largeurs, et deux tests de mise à niveau. Le premier écrit les données de la version 2026090801 comme cette version les écrit, puis démarre le paquet dessus. Le second exécute la release précédente elle-même : placez dans `WINFORGE_UIA_PREVIOUS_EXE` le `GUI\WinForge.GUI.exe` de son paquet extrait. Il met de côté les données utilisateur existantes, dossier de l'ancien nom `Win11Forge` compris, laisse la release précédente écrire des réglages et un profil personnel par ses propres écrans, démarre le paquet dessus, puis remet les données en place. Sans cette variable il est ignoré, sauf sur un agent hébergé par GitHub, où il échoue. Le test des raccourcis clavier s'exécute dans les deux modes ; hors mode paquet, il exige que la boîte de bienvenue ait été fermée une fois.

Le workflow `release-acceptance.yml` exécute ce mode sur le paquet d'une exécution de CI choisie.

## Contrôle WinSight

WinSight fournit un parcours exploratoire facultatif. Son dépôt est distinct et n’est pas requis par la CI habituelle.

```powershell
.\Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

Le script compile le serveur MCP WinSight et l’interface WinForge, lance `WinForge.GUI.dll` via `dotnet`, utilise `list_windows`, `inspect_ui_tree`, `click_element` et `capture_screenshot`, puis écrit les captures dans `TestResults\winsight`.

Vous pouvez remplacer le paramètre par une variable :

```powershell
$env:WINSIGHT_ROOT = '<path-to-winsight>'
.\Tools\Invoke-WinsightSmoke.ps1
```

Ce parcours complète les tests xUnit UIA lorsqu’une modification nécessite une inspection plus détaillée du bureau.
