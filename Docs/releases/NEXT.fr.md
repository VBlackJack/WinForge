# WinForge vYYYYMMDDNN

[English](https://github.com/VBlackJack/WinForge/releases/tag/vYYYYMMDDNN)

WinForge indique maintenant ce qu'une installation a réellement fait, ne modifie Windows que sur demande et protège ce qui s'exécute avec les droits administrateur ou SYSTEM. Les déploiements en ligne de commande et planifiés, qui s'arrêtaient au démarrage dans v2026090801, fonctionnent de nouveau.

## Ce qui change pour vous

- Dans l'application, une version téléchargée avec un navigateur installe les applications sans avoir à débloquer le ZIP.
- Les dépassements de délai, les redémarrages, un Windows Installer occupé et les échecs sont nommés dans le résumé, et les éléments en échec peuvent être relancés.
- La page Prérequis liste les runtimes .NET, Visual C++ et Java et installe ceux que vous cochez. Seul WinGet est requis.
- Un déploiement en ligne de commande, planifié ou par l'API installe seulement des applications. Les réglages Windows et le menu Démarrer ne changent qu'avec `-ApplySystemConfig`, les entrées de démarrage qu'avec `-ApplyStartupBlacklist`.
- Les déploiements planifiés s'exécutent depuis une copie protégée. Les exécutions élevées refusent un Chocolatey qu'un utilisateur standard pourrait modifier, et préparent les installateurs qu'elles téléchargent dans un dossier de Program Files que seuls les administrateurs peuvent modifier.
- Dans l'application, une modification faite dans le catalogue est prise en compte sans fermer WinForge ; pendant une opération, dès qu'elle se termine. Une planification existante garde le catalogue avec lequel elle a été créée : recréez-la.
- F1 et Ctrl+1 à Ctrl+7 fonctionnent dès le démarrage, le menu des colonnes masque et affiche les colonnes, et la dernière page est mémorisée.
- Le catalogue contient 203 applications.

## Avant de mettre à jour

Fermez WinForge, vérifiez le SHA256 et extrayez le nouveau ZIP dans un autre dossier. Gardez l'ancien dossier jusqu'à la fin de cette liste : vos planifications, vos profils et vos modifications du catalogue y sont lus. Ensuite :

1. Notez le profil, le type et l'heure de chaque planification (et la date d'une planification unique) dans la version précédente. Une planification hebdomadaire faite dans cette version s'exécute le lundi. Depuis un autre dossier, la nouvelle version affiche chacune comme une planification unique.
2. Supprimez ces planifications.
3. Recréez-les. Faites de même après chaque mise à jour suivante. Les planifications ont besoin de PowerShell 7.
4. Seulement quand toutes les anciennes planifications sont supprimées et recréées, un administrateur peut supprimer `%ProgramData%\WinForge\ScheduledProfiles`.

- L'application utilise encore les profils fournis avec la version précédente. Pour avoir les nouveaux, fermez WinForge et déplacez `Base.json`, `Office.json`, `Gaming.json`, `Enterprise.json` et `Personnel.json` hors de `%LOCALAPPDATA%\WinForge\Profiles`. Vos modifications restent dans les fichiers déplacés.
- Copiez les profils que vous aviez placés vous-même dans le dossier `Profiles` de l'ancienne version vers le dossier `Profiles` de la nouvelle, et reportez vos modifications du catalogue. Le catalogue sélectionne une seule application à la fois : dans l'ancienne version, exportez une par une les applications que vous avez ajoutées (**Exporter**, **Exporter la sélection**), chacune dans son propre fichier, puis utilisez **Importer** sur chaque fichier dans la nouvelle version et choisissez **Ignorer les doublons**. Pour une application fournie que vous avez modifiée, refaites la modification dans la nouvelle version : **Remplacer les existantes** ramène toute l'ancienne entrée, avec son téléchargement, son empreinte et sa détection.
- Ajoutez `-ApplySystemConfig` ou `-ApplyStartupBlacklist` à vos propres scripts s'ils doivent modifier Windows. Lancez-les d'abord avec `-TestMode` pour lister les réglages Windows.
- La ligne de commande renvoie 1 quand une application ou un changement Windows demandé a échoué, quand le profil ne peut pas être chargé, ou sans droits administrateur. Un redémarrage nécessaire ne donne pas de code d'erreur.
- Les exécutions sans assistance installent .NET Desktop 10 à la place de .NET 6, 8 et 9. La prise en charge de .NET 8 et de .NET 9 s'est terminée le 2026-11-10 ; ajoutez `DotNetDesktopRuntime8` à un profil si une application a encore besoin de .NET 8.
- LDPlayer, Windsurf et Perplexity ont quitté le catalogue. Retirez-les de vos propres profils.

## Limites connues

- WinForge s'exécute en administrateur et, pour détecter les applications, lance des outils trouvés par PATH, dont certains dans des dossiers de votre propre compte. Un programme sans droits administrateur qui peut modifier l'un de ces dossiers, ou le dossier de WinForge, peut faire exécuter son code en administrateur. Extrayez WinForge dans un dossier que seuls les administrateurs peuvent modifier, par exemple sous `C:\Program Files`, et ne l'utilisez pas sur un compte où vous ne faites pas confiance à tous les programmes.
- Sur un PC sans Chocolatey, un dossier du PATH où les utilisateurs ordinaires peuvent écrire peut faire passer une application pour déjà installée ; elle est alors ignorée.
- Quand WinForge télécharge lui-même un installateur EXE ou ZIP, sans passer par WinGet ni Chocolatey, le dossier temporaire de cet installateur reste dans `%ProgramFiles%\WinForge-staging`. Un téléchargement ultérieur par WinForge supprime les dossiers de plus d'un jour.
- Le catalogue ne permet pas d'installer une version choisie : WinGet et Chocolatey installent la dernière. Une version saisie dans un WinForge précédent n'a jamais été appliquée : vérifiez la version installée sur vos PC.
- Le fil d'Ariane n'est pas visible, et le menu de navigation n'expose aucune action utilisable aux technologies d'assistance.
- Les tests visuels de cette version portent sur des captures d'une machine Windows Server uniquement, pas de Windows 11 ni de Windows 10.
- Les 203 applications ne sont pas toutes certifiées, et notre campagne en VM ne certifie pas le fonctionnement des logiciels de virtualisation.
- Les réglages Windows n'ont pas de retour arrière automatique. Le journal du déploiement note les anciens serveurs DNS, le type de démarrage des services et l'état du pare-feu. Le retour arrière ne restaure pas les anciennes versions des applications.

## Vérifier le téléchargement

Dans le dossier qui contient les deux fichiers téléchargés :

```powershell
$expected = ((Get-Content .\WinForge_vYYYYMMDDNN.zip.sha256 -Raw).Trim() -split '\s+')[0]
$actual  = (Get-FileHash .\WinForge_vYYYYMMDDNN.zip -Algorithm SHA256).Hash
if ($expected -eq $actual) { 'OK' } else { 'ARCHIVE MISMATCH' }
```

Ne lancez WinForge que si la réponse est `OK`.

