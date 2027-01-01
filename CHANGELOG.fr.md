# Journal des modifications WinForge

[English](CHANGELOG.md)

La version de référence est définie dans `Config/version.json`. Ce document présente les changements en français. Les anciennes versions sont résumées ; leurs détails et mesures d'origine restent consultables dans l'historique Git.

## [Non publié]

### Ajouté

- Le catalogue contient UniGetUI, une interface open source pour WinGet, Scoop, Chocolatey et d'autres gestionnaires de paquets, par WinGet. Il n'a pas été essayé avec une planification.
- Une mise à jour peut être ignorée. Sur la page **Applications**, le menu du clic droit propose **Ignorer cette version**, **Ignorer toutes les mises à jour** et **Ne plus ignorer les mises à jour**. Une mise à jour ignorée n'est pas comptée et aucune mise à jour groupée ne la prend. La page dit combien sont ignorées, et **Paramètres**, onglet **Données**, les liste. La ligne de commande et les planifications ne lisent pas ce choix.
- Quand une mise à jour échoue parce que des fichiers sont utilisés, le message nomme les programmes qui les utilisent, quand ils sont trouvés. WinForge ne ferme ni n'arrête jamais un programme.
- Une mise à jour lancée dans l'application attend quand une autre installation est en cours, et réessaie après 15, 30 puis 60 secondes, comme la ligne de commande. La ligne dit quand aura lieu le prochain essai.
- Une nouvelle version peut attendre avant d'être proposée : **Paramètres**, onglet **Données**, **Délai pour les nouvelles versions**. Il est désactivé par défaut. Il retarde aussi les mises à jour de sécurité. La ligne dit à partir de quelle date la version est proposée, et **Mettre à jour**, dans le menu de l'application, l'installe quand même. La ligne de commande et les planifications ne lisent pas ce réglage.
- Le paquet contient `THIRD-PARTY-NOTICES.txt` : la recherche des programmes qui utilisent des fichiers est adaptée d'UniGetUI (MIT).

### Modifié

- Le délai d'une mise à jour couvre maintenant l'ensemble de ses commandes et de ses attentes, au lieu de chaque commande.
- **Rechercher les mises à jour** interroge WinGet une seule fois pour toutes les applications, au lieu de deux fois pour chacune. Une application n'est demandée seule que si cette réponse ne suffit pas.
- Quand WinGet échoue et qu'il reste moins d'une minute du délai, Chocolatey n'est pas lancé, comme en ligne de commande.

### Corrigé

- Une installation que WinGet refuse parce que l'application est ouverte n'est plus annoncée comme réussie quand une ancienne copie est présente.
- **Rechercher les mises à jour** n'annonce plus un échec général quand seules quelques applications n'ont pas pu être vérifiées : elles sont nommées, et le journal donne la raison. Internet Download Manager faisait échouer chaque recherche, parce que WinGet ne l'a plus.
- Une application n'est plus affichée à jour quand WinGet s'est arrêté avant de donner sa version installée.

### Supprimé

- La source WinGet d'Internet Download Manager, qui n'existe plus. L'application s'installe par Chocolatey, et **Rechercher les mises à jour** ne la vérifie pas.

## [2026122502] - 2026-12-25

### Modifié

- **Mettre à jour le profil** demande confirmation avant d'enregistrer, et dit combien d'applications sont ajoutées et retirées. Si la liste est déjà la même, rien n'est enregistré et l'ancien fichier `.bak` est gardé. Si le fichier du profil a changé pendant la question, l'enregistrement s'arrête et le dit.

### Corrigé

- Les courts messages en bas de la fenêtre sont lisibles dans tous les thèmes. Les messages de réussite, d'avertissement et d'erreur avaient un texte pâle sur une couleur claire.

### Supprimé

- Deux modules PowerShell que ni l'application ni la ligne de commande n'utilisaient : `UserProfileManager` et `ParallelDetection`. Un de vos scripts qui importe l'un d'eux ne le trouve plus.

## [2026122501] - 2026-12-25

### Ajouté

- Nouveau profil fourni **Diagnostic** : HWiNFO, CrystalDiskInfo, System Informer, BlueScreenView, Advanced IP Scanner, WiFi Analyzer, Windows Firewall Control et Recuva. Il n'hérite d'aucun autre profil.
- Le catalogue contient PdfCraft, un lecteur et éditeur de PDF open source. C'est une version précoce (alpha).
- 15 autres applications open source au catalogue, par WinGet : NAPS2, Joplin, Handy, Vibe, Shotcut, Subtitle Edit, Krita, darktable, Bulk Crap Uninstaller, Flow Launcher, QuickLook, Cryptomator, Jan, Bruno et VSCodium. Une planification ne peut pas installer Handy, Vibe, Flow Launcher, QuickLook et Jan, et le signale.

### Modifié

- Le profil **Base** est maintenant le minimum après une installation de Windows, 10 applications au lieu de 30 : Visual C++ (x64 et x86), .NET Desktop Runtime 10, 7-Zip, VLC, PdfCraft, Firefox, Brave, Notepad++ et PowerToys. Chrome, Paint.NET et ShareX passent dans **Office**, Chrome et Windows Sandbox dans **Enterprise**, et MPC-HC, FastStone Image Viewer, Everything, KeePassXC, WinAero Tweaker, Windows Terminal Preview, WizTree, LockHunter et Windows Sandbox dans **Personnel**. Assistance rapide, Windows Terminal, Malwarebytes et Autoruns ne sont plus dans aucun profil fourni, et restent au catalogue.
- L'application garde les copies des profils fournis faites à son premier démarrage : une mise à jour ne les change donc pas. Pour obtenir les nouveaux, fermez WinForge et déplacez les cinq anciens fichiers ensemble hors de `%LOCALAPPDATA%\WinForge\Profiles`. La ligne de commande utilise les nouveaux tout de suite. Un profil à vous qui hérite de **Base** installe alors la liste courte.
- Une annulation ne désinstalle jamais un runtime partagé (Visual C++, .NET Desktop Runtime, Java JRE) : d'autres programmes peuvent s'en servir entre-temps. Elle le garde, le signale, et retire le reste.
- Neuf applications quittent le catalogue. Azure Data Studio, Hyper, AI Shell, Process Hacker et YubiKey Manager ne sont plus développés, ImgBurn et FileZilla ajoutent des offres à leur installateur, .NET Framework 4.8 est déjà dans Windows 11, et Microsoft PC Manager répète des réglages de Windows. Une application déjà installée reste sur le PC, mais WinForge ne l'affiche plus, ne la met plus à jour et ne la désinstalle plus : passez par les paramètres de Windows.
- Un profil à vous, une sélection ou une planification qui cite l'une des neuf le signale, avec la raison et l'application à utiliser à la place, s'il y en a une. WinForge ne remplace rien de lui-même, et installe le reste. Une planification déjà créée continue avec sa propre liste, jusqu'à ce que vous la recréiez. Si elle cite l'une des neuf, **Mettre à jour** la refuse : supprimez-la et recréez-la.

### Corrigé

- Un nom de profil avec un point, comme "Dev 1.2", fonctionne partout : en ligne de commande, dans le menu console, dans les planifications et dans l'API. Avant, l'application enregistrait un tel profil et le reste le refusait. L'API accepte aussi les espaces et les lettres accentuées.
- La fenêtre d'enregistrement refuse un nouveau nom de profil qui commence ou finit par un point, ou qui se termine par `.json`, et dit pourquoi. Les profils déjà enregistrés sous un tel nom restent disponibles.
- Un profil nommé "x.json" n'est plus confondu avec le profil "x".
- Une planification installe Brave pour tous les utilisateurs. Avant, Chocolatey l'installait pour le compte SYSTEM seulement : la planification annonçait une réussite, et personne ne pouvait le lancer.
- De même pour Notion, Tabby et Obsidian, que WinGet installe maintenant pour tous les utilisateurs. Signal Desktop, Discord, Telegram, Playnite, Textify, AB Download Manager, Postman, Insomnia, balenaEtcher et Spotify ne peuvent pas être installées pour tous : une planification les signale en échec avec la raison, au lieu d'une fausse réussite ou d'une installation sans fin, et WinForge les nomme avant que vous créiez la planification. Une planification créée avec une version antérieure doit être mise à jour avec **Mettre à jour**. Une copie que seul SYSTEM possède ne compte plus comme installée ; WinForge ne la retire pas.
- WinForge n'annonce plus qu'une application est désinstallée alors qu'elle est toujours là. Certains programmes de désinstallation, comme ceux de Handy, Vibe et Jan, attendent un clic dans une autre fenêtre : WinForge vérifie maintenant pendant 20 secondes au plus, dit que l'application est encore détectée, et la compte comme ignorée. Les runtimes, les paquets Windows et certains outils comme VS Code et Git ne sont pas vérifiés.
- L'application détecte Slack et Teams, installées comme paquets Windows, sans l'aide de WinGet.
- Appliquer un profil nomme ses applications absentes du catalogue. Avant, l'application les ignorait sans rien dire.
- Une mise à jour ou une désinstallation interrompue peut reprendre quand une de ses applications a quitté le catalogue : WinForge la passe, la nomme, et fait les autres.
- La disposition du menu Démarrer ne prend plus une application pour une autre parce que son nom contient l'autre, comme KeePass et KeePassXC.
- La page hors ligne `Tools/ProfileCreator.html` n'exécute plus le code caché dans un profil importé, nomme les applications qu'elle ignore, et accepte leurs identifiants en majuscules ou en minuscules.

## [2026122403] - 2026-12-24

### Ajouté

- Une planification créée avec une version antérieure peut être mise à jour : dans **Paramètres**, **Planifier**, la colonne **Attention** la signale, et **Mettre à jour** la fait continuer avec la version actuelle, avec le même profil, les mêmes jours et la même heure. Avant, il fallait la supprimer et la recréer après chaque mise à jour. Depuis PowerShell : `Update-ScheduledDeployment -Id <id>`. Une planification créée avec une version antérieure à v2026122301 n'est pas protégée : il faut toujours la recréer ([détails](Docs/USER_GUIDE.fr.md#déploiements-planifiés)).
- Quand vous choisissez le profil d'une nouvelle planification, WinForge nomme ses applications qu'une planification ne peut pas installer. Avant, on ne le découvrait qu'après l'exécution.

### Corrigé

- Dans **Paramètres**, **Planifier**, le profil que vous avez choisi reste choisi après la création, le lancement ou la suppression d'une planification, ou l'actualisation de la liste. Avant, le choix revenait au premier profil, et le clic suivant sur **Planifier** pouvait planifier le mauvais.
- Dans une fenêtre large de 900 pixels, la liste des planifications coupait ses textes. Ils s'affichent maintenant en entier, sur plusieurs lignes.
- Le dernier résultat d'une planification s'affiche dans la langue de l'application, et une planification qui n'a pas encore tourné indique **Jamais exécuté** au lieu de **Queued**.
- La liste des planifications se trie par date et heure, et son texte **Attention** se lit mieux sur la ligne sélectionnée.
- Le texte des boutons rouges, comme **Supprimer**, se lit mieux dans les thèmes clairs.
- Quand le contraste élevé est désactivé, les boutons principaux retrouvent la couleur de leur texte sans redémarrage.
- Après une mise à jour de WinForge dans un nouveau dossier, la liste des planifications montrait celles de la version précédente comme uniques, sans leurs jours.
- Quand WinForge télécharge lui-même Chocolatey ou PowerShell 7, il abandonne aussi après deux minutes sans données. Quand un téléchargement s'arrête en route, Windows PowerShell met encore cinq minutes, et PowerShell 7.0 à 7.3 peuvent encore attendre.

## [2026122402] - 2026-12-24

### Corrigé

- Avec l'atelier de déploiement ou vos propres scripts, dans Windows PowerShell sans droits administrateur, une application installée par téléchargement direct n'est plus signalée en échec quand son installateur a réussi. Un installateur sans arguments propres était aussi relancé, jusqu'à quatre fois de plus, avec d'autres options silencieuses.
- Quand un installateur atteint la limite de temps, WinForge arrête aussi les programmes qu'il a lancés, à chaque niveau qu'il peut suivre, pas seulement au premier. Un programme sans rapport ne risque plus d'être arrêté : Windows redonne le numéro d'un programme terminé à un nouveau, et WinForge ne comparait que ce numéro. Le journal contient un avertissement quand on sait que l'arrêt est incomplet.
- Un téléchargement direct qui ne reçoit rien pendant deux minutes est abandonné, et WinForge essaie la façon suivante de télécharger. Avant, un serveur qui ne répondait pas était attendu jusqu'à la limite de temps de l'installation, et dans PowerShell 7 un téléchargement arrêté en route pouvait attendre sans limite. Un téléchargement lent qui reçoit encore des données n'est pas coupé pour cela. Quand un téléchargement s'arrête en route, le premier essai de Windows PowerShell met encore cinq minutes à abandonner, et PowerShell 7.0 à 7.3 peuvent encore attendre.
- Avec `-Parallel`, le journal du déploiement nomme chaque application avec son résultat, et donne la raison d'un échec. Avant, il ne faisait que les compter.
- Dans le menu console, choisir les applications d'un nouveau profil dans la base fonctionne : **Terminé** ne finissait jamais la sélection, ou fermait le menu avec une erreur.
- Le menu console ne se ferme plus avec une erreur sur un profil sans `Version`, `Inherits` ou `Description`, sur un fichier qui n'est pas du JSON valide, ou sur une liste ou une recherche qui donne un seul résultat ou aucun. Pour un nouveau profil, il redemande un nom que WinForge ne pourrait pas charger, et `0` pour le profil parent veut dire aucun parent ; il prenait le dernier.
- Les lignes du README qui vérifient le téléchargement répondaient `OK` quand les fichiers n'étaient pas dans le dossier.

## [2026122401] - 2026-12-24

### Avant de mettre à jour

- **Vos propres profils** : la ligne de commande et les planifications refusent un profil qui ne respecte pas son schéma. Depuis la version 3.6.8, elles le chargeaient avec un simple avertissement. Le [guide utilisateur](Docs/USER_GUIDE.fr.md) donne une commande qui liste les profils refusés : lancez-la depuis la nouvelle version, après y avoir copié vos profils. Dans un profil que le menu en console a créé avec une seule application, mettez l'application entre crochets : `"Applications": ["VSCode"]`. Une planification créée avant garde l'ancien comportement tant que vous ne la recréez pas.

### Ajouté

- Une planification installe les applications proposées seulement par WinGet ; les applications du Store seulement, proposées pour un seul compte ou livrées en fichier ZIP restent signalées en échec ([détails](Docs/USER_GUIDE.fr.md#déploiements-planifiés)).
- Une planification n'a plus besoin de PowerShell 7 : sans lui, elle démarre dans Windows PowerShell, installe PowerShell 7 et continue dedans.

### Modifié

- L'application ne lance PowerShell 7 que depuis `C:\Program Files\PowerShell\7`, sinon elle utilise Windows PowerShell. Un déploiement en ligne de commande ne continue lui aussi que dans ce PowerShell 7. Un PowerShell 7 installé depuis le Microsoft Store, ou par WinGet pour un seul compte, n'est plus lancé. Pour retrouver PowerShell 7, cliquez sur **Installer les outils** sur la page **Prérequis**. La page et le journal de l'application disent quand il manque.
- Dans un profil, `Version` est facultatif et peut être `1.0`, `2026122301` ou `1.0.0-beta.1`, et `Name` accepte les caractères qu'un nom de fichier accepte.

### Supprimé

- L'ancien code qui mettait à jour WinForge depuis son propre menu console. Aucun menu n'y menait, donc rien de visible ne change.

### Sécurité

- Dans une session élevée, les outils qui détectent les applications (git, python, node, dotnet, java et d'autres) ne sont lancés que si ce sont des programmes que seuls les administrateurs peuvent modifier. Les autres, et tous les scripts, ne sont pas lancés : WinForge lit le fichier du programme quand il y en a un, donc une application peut s'afficher comme installée sans version, ou compter comme non installée quand rien d'autre ne la montre ([détails](Docs/USER_GUIDE.fr.md#limites-de-sécurité)). Quand un `java` est présent et n'est pas lancé, les prérequis d'un déploiement n'installent pas Java, et le résumé affiche `[NOT RUN]`.
- Une planification n'exécute WinGet que depuis le dossier de son paquet, après un contrôle de son propriétaire et de ses droits, de sa signature, de sa version, du runtime Visual C++ et du dossier temporaire.
- Une exécution élevée lance les outils Windows dont elle a besoin par leur chemin complet. Elle ne charge les modules PowerShell que depuis les dossiers du PC, pas depuis ceux du compte.
- Dans l'application, une installation interrompue que vous reprenez, ou que vous relancez depuis l'historique, ne s'exécute que si l'application est toujours la même dans le catalogue. Sinon, un message demande de la sélectionner de nouveau.
- Les liens, les journaux et les dossiers sont ouverts avec les droits du bureau. Quand WinForge ne peut pas savoir à qui est le bureau, il n'ouvre rien et affiche l'adresse ou le chemin, pour que vous l'ouvriez vous-même. Quand WinForge s'exécute avec un autre compte que celui du bureau, il les ouvre toujours lui-même, dans ce compte.

### Corrigé

- Un déploiement en ligne de commande et **Installer les outils** installent de nouveau PowerShell 7 pour tous les utilisateurs : WinGet installait un paquet pour un seul compte, que les planifications ne peuvent pas utiliser. Le téléchargement direct passe à 7.6.11. L'entrée PowerShell 7 du catalogue installe encore ce que WinGet choisit : utilisez plutôt **Installer les outils**.
- La liste des planifications indique quand le PowerShell d'une planification n'est plus sur le PC. Une telle planification ne démarrait jamais, sans rien dire.
- Dans une console ou une planification, un déploiement qui continue dans PowerShell 7 se termine avec lui. Il attendait aussi chaque programme laissé ouvert par un installateur. Quand PowerShell 7 est présent mais ne démarre pas, le journal donne la raison et le déploiement continue dans Windows PowerShell.
- Un installateur de prérequis qui ne finit jamais ne bloque plus un déploiement pendant des heures : WinForge l'arrête après 60 minutes, ou 10 minutes pour le paquet Chocolatey de PowerShell 7, puis essaie la source suivante, s'il y en a une. Sur certains PC, ce paquet tournait en boucle jusqu'au redémarrage de Windows.
- Les accents d'un profil sont bien lus par l'application, Windows PowerShell et PowerShell 7, que le fichier soit en UTF-8 ou dans l'ancien encodage de Windows. Un profil parent avec un accent dans son nom était ignoré, ou refusé dans une planification. Enregistrer depuis l'application un profil dans l'ancien encodage abîmait ses accents.
- Le message d'une installation réussie donne la version de l'application, souvent absente avant.
- Une application du Microsoft Store dans une planification échoue aussitôt avec la raison, au lieu d'ouvrir une page du Store que personne ne voit.
- Un Chocolatey dont le dossier est écrit dans PATH avec une espace devant n'est plus réinstallé à chaque exécution.
- L'installation de Chocolatey garde les entrées `%VARIABLE%` du PATH du PC telles qu'elles sont écrites.
- Une application dont la version est inconnue ne reçoit plus une proposition de mise à jour pour cette seule raison.
- Les accents des messages que les scripts d'installation renvoient à l'application ne sont plus perdus.
- Un profil qui ne respecte pas son schéma est refusé avec la raison, et la commande n'installe aucune de ses applications et renvoie 1 : une propriété inconnue à la racine, `Applications` absent ou qui n'est pas une liste, `Inherits` qui n'est pas une liste, ou une `Version` qui ne commence pas par un nombre. Un profil qui hérite d'un profil refusé est refusé aussi. Un parent absent donne toujours un simple avertissement. Les prérequis sont installés avant la lecture du profil : ils peuvent donc déjà être là.
- Quand un profil ne peut pas être chargé, la ligne de commande donne la raison au lieu de toujours dire qu'il est introuvable.
- Le menu en console écrit un profil valide quand vous choisissez une seule application ou aucune.
- Les messages affichent le nombre 0, et une valeur qui contient `$` n'est plus modifiée.
- Les nombres d'applications et de profils du tableau de bord suivent une modification du catalogue et un profil enregistré, sans redémarrage.
- Dans une fenêtre étroite, les filtres du Catalogue et des Journaux, les boutons **Modifier**, **Dupliquer** et **Supprimer** du Catalogue et les boutons de profil d'Applications restent visibles, le badge de prérequis et les valeurs du tableau de bord sont entiers, les descriptions des pages ne sont plus coupées, et le message d'un Catalogue vide passe à la ligne au lieu d'être coupé des deux côtés.
- Dans la plus petite fenêtre, la page Applications défile jusqu'à sa liste quand un profil est appliqué, au lieu de ne plus lui laisser de place.
- La page Paramètres affiche le résultat de chaque action en bas de page, dans tous les onglets, et un lecteur d'écran le lit. La raison d'une planification refusée n'était souvent que dans l'onglet **À propos**, sur une seule ligne qui pouvait être coupée et avec une icône verte. Une erreur a maintenant une icône rouge et un long message est entier. Le message disparaît quand vous changez d'onglet ou de page. Quand les planifications ne peuvent pas être listées, la raison est au-dessus de la liste.
- L'en-tête "Journaux" de la liste des applications est entier, et une date choisie dans les Journaux ou pour une planification s'affiche en format court.

## [2026122301] - 2026-12-23

### Avant de mettre à jour

Fermez WinForge et extrayez la nouvelle version dans un autre dossier. Ensuite :

- **Vos fichiers** : copiez les profils que vous aviez placés vous-même dans le dossier `Profiles` de la version précédente vers le dossier `Profiles` de la nouvelle, et reportez vos modifications du catalogue. Le catalogue sélectionne une seule application à la fois : dans l'ancienne version, exportez une par une les applications que vous avez ajoutées (**Exporter**, **Exporter la sélection**), chacune dans son propre fichier, puis utilisez **Importer** sur chaque fichier dans la nouvelle version et choisissez **Ignorer les doublons**. Pour une application fournie que vous avez modifiée, refaites la modification dans la nouvelle version : **Remplacer les existantes** ramène toute l'ancienne entrée, avec son téléchargement, son empreinte et sa détection.
- **Profils fournis** : l'application utilise encore les copies de la version précédente, faites à son premier démarrage dans `%LOCALAPPDATA%\WinForge\Profiles`. Pour avoir les nouveaux, fermez WinForge et déplacez `Base.json`, `Office.json`, `Gaming.json`, `Enterprise.json` et `Personnel.json` hors de ce dossier. Vos modifications restent dans les fichiers déplacés : refaites-les avec **Mettre à jour le profil**. Un profil donné par son chemin complet en ligne de commande a besoin de ses parents à côté de lui : copiez dans son dossier les nouveaux profils fournis dont il hérite.

Puis vos planifications, qui gardent les profils et le catalogue du moment de leur création :

1. Planifications faites avec une version précédente : notez le profil, le type et l'heure de chacune (et la date d'une planification unique) dans la version précédente. Une planification hebdomadaire faite dans cette version s'exécute le lundi. Depuis un autre dossier, la nouvelle version affiche chacune comme une planification unique.
2. Supprimez-les.
3. Recréez-les. Une planification garde la version de WinForge avec laquelle elle a été créée : refaites les étapes 1 à 3 après chaque mise à jour suivante. Les planifications ont besoin de PowerShell 7.
4. Seulement quand toutes les anciennes planifications sont supprimées et recréées, un administrateur peut supprimer l'ancien dossier `%ProgramData%\WinForge\ScheduledProfiles`.

- **Vos scripts** : ajoutez `-ApplySystemConfig` (réglages Windows et menu Démarrer) ou `-ApplyStartupBlacklist` (entrées de démarrage) s'ils doivent modifier Windows. Sans eux, un déploiement installe seulement des applications.
- **Codes de sortie en ligne de commande** : le déploiement renvoie 1 quand une application ou un changement Windows demandé a échoué, quand le profil ne peut pas être chargé, ou sans droits administrateur. Un redémarrage nécessaire ne donne pas de code d'erreur.

### Ajouté

- Sélectionner les applications à mettre à jour, réessayer les échecs, exporter ou importer une sélection.
- La page Prérequis liste les runtimes qu'un PC neuf peut demander (.NET Desktop 8, 9, 10 et 11, Visual C++ x64 et x86, Java 21), avec la fin de prise en charge de chaque version de .NET, et installe ceux qui sont cochés en un clic.

### Sécurité

- Les déploiements planifiés s'exécutent en SYSTEM depuis une copie protégée du moteur et des profils, qu'un utilisateur standard ne peut pas modifier. **Recréez les planifications faites avec une version précédente** : elles s'exécutent encore depuis le dossier d'installation (voir "Avant de mettre à jour"). SYSTEM ne trouve pas WinGet : les applications proposées seulement par WinGet ou le Microsoft Store sont signalées en échec dans une planification, et l'exécution se termine avec le code 1.
- La suppression d'une planification n'efface des fichiers que dans un dossier que les utilisateurs standard ne peuvent pas modifier.
- Chocolatey n'est plus installé dans un dossier qu'un utilisateur standard a préparé ou peut modifier, et un réglage utilisateur ne peut plus choisir ce dossier.
- Les fichiers d'un déploiement planifié appartiennent aux administrateurs, et la planification est refusée sinon.
- Une exécution élevée contrôle aussi un Chocolatey déjà installé trouvé par PATH, et l'application de bureau ne garde plus une valeur utilisateur de son dossier d'installation.
- Un Chocolatey dont les fichiers appartiennent à un compte administrateur est accepté, et un Chocolatey refusé est signalé comme tel et n'est pas exécuté pendant l'installation des prérequis.
- Les exécutions élevées de l'application, du moteur et des outils contrôlent Chocolatey à chaque fois avant de l'exécuter. Elles refusent un programme qu'un utilisateur standard pourrait modifier ou remplacer, qui n'est pas sur un disque fixe du PC, ou auquel on accède par un lien. Le programme que lance son raccourci est contrôlé aussi, et une valeur utilisateur de son dossier de réglages est ignorée.
- Un Chocolatey refusé est signalé avec la raison, jamais comme non installé. Les installations continuent avec les autres sources, une mise à jour ou une désinstallation d'un paquet qu'il détient dit pourquoi elle n'a pas été lancée, et WinGet fonctionne comme avant. Quand WinGet a tenté une désinstallation et échoué, c'est cet échec qui est signalé, sauf si Chocolatey détient le paquet. Une vérification de sources qui n'a pas pu interroger Chocolatey ou WinGet, ou n'en a pas eu de réponse, affiche "non vérifié" avec la raison. Une entrée sans source valide garde alors son état au lieu d'être marquée invalide. Un Chocolatey non installé ne compte pas quand une autre source a été vérifiée.
- Dans une session élevée, les installateurs que WinForge télécharge lui-même (téléchargements directs, paquet Chocolatey, MSI de PowerShell 7) sont préparés dans un nouveau dossier de `%ProgramFiles%\WinForge-staging` que seuls les administrateurs peuvent modifier, puis supprimés. Après chaque installateur EXE ou ZIP que WinForge télécharge lui-même, son dossier temporaire reste, au cas où un programme qu'il a lancé l'utilise encore. Seuls les administrateurs et le compte qui l'a lancé peuvent le lire, et une exécution ultérieure qui télécharge un installateur le supprime quand il a plus d'un jour.
- Les téléchargements directs de Git, Epic Games Launcher, balenaEtcher et Tabby sont contrôlés avec une empreinte SHA256 enregistrée.

### Corrigé

- L'import d'applications dans le catalogue, depuis l'application ou en ligne de commande, fonctionne de nouveau : il échouait sur tout fichier contenant une application valide. Une entrée refusée est ignorée avec son motif et les autres sont importées, et rien n'est écrit quand le catalogue actuel ne peut pas être lu. Des étiquettes ou des restrictions qui ne sont pas du texte, et une priorité qui n'est pas un nombre entier, sont refusées. Une entrée qui n'a que l'ancien champ `SHA256` garde son contrôle d'empreinte, et une entrée illisible du catalogue ne masque plus les autres sur la page **Applications**.
- Dans le catalogue, l'ajout ou la duplication d'une application n'annonce plus un échec après l'avoir enregistrée, et l'ajout peut être annulé.
- Annuler une suppression dans le catalogue ramène l'entrée complète, et non une entrée réduite.
- Changer l'adresse de téléchargement d'une application dans le catalogue ne remet plus l'ancienne empreinte.
- Une application à source unique, enregistrée dans le catalogue, peut maintenant être installée et mise à jour.
- Le téléchargement direct d'une application détectée par une commande ou par un paquet du Store est maintenant lancé quand WinGet et Chocolatey échouent.
- Dans le catalogue, une application qui active une fonctionnalité Windows sans nommer cette fonctionnalité échoue maintenant avec cette raison.
- Une modification faite dans le catalogue atteint la page **Applications**, la détection et la recherche de mises à jour sans redémarrage, ou dès la fin de l'opération en cours. Une application retirée du catalogue entre-temps échoue seule, et le reste du lot est installé. Une planification existante garde le catalogue avec lequel elle a été créée : recréez-la.
- "Toutes les sources vérifiées" ne s'affiche que si chaque source contrôlée est valide.
- Un export en échec donne maintenant sa raison, et les raisons d'erreur renvoyées par Windows gardent leurs accents.
- Les identifiants Microsoft Store qui commencent par XP, comme ceux de PowerToys et d'OBS Studio, sont acceptés par la vérification et peuvent être saisis ou collés en entier dans l'éditeur d'application.
- Dans l'application, une version téléchargée avec un navigateur installe les applications sans avoir à débloquer le ZIP, et un message clair s'affiche quand une stratégie de groupe Windows refuse encore les scripts. En ligne de commande, la stratégie d'exécution de PowerShell s'applique toujours au script.
- Les déploiements en ligne de commande et planifiés fonctionnent de nouveau : le script de déploiement s'arrêtait à son premier message. Si les nouveaux fichiers remplacent les anciens dans le même dossier, une planification créée avec une ancienne version peut donc commencer à installer des applications.
- Les paquets WinGet dont l'identifiant contient un `+`, comme Notepad++ et les redistribuables Visual C++ 2015+, peuvent être vérifiés, et leurs mises à jour recherchées.
- La première vérification de la présence de WinGet ne fige plus la fenêtre, et s'arrête à la même limite de temps qu'une recherche. Après un tel dépassement, la recherche de paquets interroge de nouveau WinGet au lieu de le dire indisponible jusqu'au redémarrage.
- Une page du Microsoft Store ou une adresse de téléchargement trop lente, ou qui ne répond pas, est signalée "non vérifiée" : elle n'annule plus toute la vérification et ne compte plus comme une source invalide.
- La mention des modifications non enregistrées de l'éditeur d'application passe à la ligne au lieu d'être coupée.
- La réparation des sources ne désactive plus la vérification des empreintes des installateurs.
- Les résultats d'installation disent la vérité : un installateur arrêté à sa limite de temps est signalé comme tel et aucun second installateur ne démarre par-dessus, une réinstallation forcée réinstalle vraiment, et une mise à jour qu'aucune source ne propose n'est plus comptée comme un échec.
- Quand Windows Installer est occupé, WinForge attend puis le signale, pour les mises à jour comme pour les installations.
- L'avis de redémarrage reste dans le résumé jusqu'à sa fermeture, et un lot annulé garde son résumé.
- Un prérequis en échec n'arrête plus les suivants, et ceux qui ont échoué sont nommés.
- Sous Windows PowerShell 5.1 aussi, le résumé des prérequis trouve PowerShell 7 au lieu de le dire absent.
- L'installation des prérequis ou des outils est plus rapide : WinForge ne marque plus de pause de plus d'une minute après chaque installation.
- Une application déjà présente n'est plus supprimée lors du retour arrière d'un déploiement.
- Un réglage Windows qui n'a pas pu être appliqué est signalé et le déploiement se termine en erreur, au lieu d'un succès.
- Un réglage hérité est fusionné clé par clé : un profil enfant ne fait plus disparaître les autres réglages de son parent.
- Une planification garde son heure locale au changement d'heure.
- Une tâche planifiée illisible ne masque plus les autres. Une tâche qui a perdu son déclencheur reste dans la liste avec un état inconnu et peut être supprimée, et un échec de lecture des tâches planifiées est signalé au lieu d'afficher une liste vide.
- Une application est affichée comme installée seulement si elle est vraiment là : un nom simplement ressemblant ne compte plus. L'application et le moteur donnent maintenant la même réponse.
- Dans l'application, une détection en échec, trop longue ou refusée n'est plus prise pour une application absente.
- Un runtime Java ne fait plus passer le kit de développement Temurin pour installé.
- Une mise à jour n'est proposée que pour l'édition que le catalogue met à jour. Python 3.13 ne se voit plus proposer une mise à jour qui modifiait Python 3.12.
- L'éditeur d'application conserve tous les champs qu'il n'affiche pas, et écrit l'empreinte du téléchargement là où le moteur la vérifie.
- Enregistrer un profil conserve les applications que le catalogue ne connaît pas. Quand un profil existant est remplacé, sa version précédente est gardée dans un fichier `.json.bak`. La ligne de commande accepte les accents et les espaces dans un nom de profil.
- mpv.net n'installe plus un autre lecteur, mpv, quand WinForge passe par Chocolatey.
- Une seule opération à la fois, et fermer WinForge pendant un travail demande confirmation.
- Le nom d'un profil, d'une application ou d'un dossier ne peut plus faire exécuter une commande.
- Une sélection n'est jamais élargie : "Mettre à jour la sélection" du menu contextuel ne touche que les applications choisies.
- Après un lot, le résumé nomme les échecs et leur cause, propose de réessayer, et l'historique dit le vrai résultat.
- Les réglages et les favoris ne se perdent plus ; un fichier de réglages illisible est mis de côté et signalé.
- WinForge ne s'ouvre qu'une fois par session, et les applications lancées depuis lui ne sont pas en administrateur.
- Une désinstallation qui laisse une entrée dans Chocolatey le dit et donne la commande à lancer.
- Les anciennes planifications sont signalées comme à recréer dans la liste et les refus affichent leur cause. Une planification unique dans le passé est rejetée, et une planification quotidienne ou hebdomadaire commence à sa prochaine occurrence.
- Dans l'application, l'heure saisie pour une planification est prise en compte, et une planification hebdomadaire s'exécute le jour de la date choisie au lieu de toujours le lundi.
- Une détection qui n'a pas abouti est journalisée, et une vérification des mises à jour en échec garde les mises à jour connues.
- F1 et Ctrl+1 à Ctrl+7 fonctionnent dès le démarrage.
- Le menu des colonnes masque et affiche vraiment les colonnes ; elles sont toutes visibles par défaut.
- La dernière page est mémorisée après un clic aussi.
- Windows 11 est nommé correctement, et les dates de "Journaux" suivent le format régional.
- L'aperçu du plan montre sa progression, et "Historique des exécutions" le dit quand il n'y en a aucune. En français, son bouton s'appelle maintenant "Aperçu du plan".
- "Installer les outils" est désactivé quand Chocolatey et PowerShell 7 sont présents.
- La page de création de profil (`Tools/ProfileCreator.html`, seulement dans le dépôt des sources) ouvre un profil qui contient des réglages Windows au lieu de s'arrêter sur une erreur, et conserve les valeurs qu'elle n'affiche pas. Sa commande contient `-ApplySystemConfig` seulement quand ces réglages sont remplis.

### Modifié

- L'éditeur d'application n'affiche plus les interrupteurs "Activer/Désactiver cette source d'installation", la version de WinGet et de Chocolatey, ni le dépôt WinGet : ils n'avaient aucun effet sur les installations. Pour ne plus utiliser une source, videz son identifiant ou son adresse. Une version enregistrée avec un WinForge précédent reste dans l'entrée et est affichée comme non appliquée.
- Les exécutions sans assistance installent .NET Desktop 10 à la place de .NET 6, 8 et 9. La prise en charge de .NET 8 et de .NET 9 s'est terminée le 2026-11-10 ; si une application a encore besoin de .NET 8, ajoutez `DotNetDesktopRuntime8` à un profil. Le pack de développement .NET Framework n'est plus installé.
- Le SDK .NET du catalogue est la version 10 au lieu de la 9. Un PC qui n'a qu'un SDK .NET plus ancien est maintenant affiché sans lui, et le profil Personnel installe la version 10.
- À son premier démarrage sur un Windows affiché en français, WinForge utilise le français au lieu de l'anglais. Une mise à jour garde la langue enregistrée : changez-la dans "Paramètres" si besoin.
- Le bouton des outils installe seulement Chocolatey et PowerShell 7. PowerShell 7 et Chocolatey ne sont plus dits requis, et seul un WinGet absent bloque le tableau de bord. Un déploiement planifié a toujours besoin de PowerShell 7, et sans lui `-Parallel` installe les applications une par une.
- Un déploiement en ligne de commande, planifié ou par l'API installe seulement des applications. Les réglages Windows et le menu Démarrer ne sont modifiés qu'avec `-ApplySystemConfig`, qui liste d'abord chaque changement ; `-TestMode` les liste sans rien modifier. Les déploiements planifiés ou par l'API n'ont pas cette option.
- Les profils ne contiennent plus que des réglages appliqués par WinForge, sauf `WindowsDefender`, qui ne change rien. Le profil Enterprise n'annonce plus de durcissement, de politique de mots de passe, d'audit ou de conformité, qui n'étaient jamais appliqués.
- Dans vos propres profils, un réglage que WinForge ne connaît pas n'est pas appliqué, et `-ApplySystemConfig` le signale. `DeveloperOptimizations` a été retiré : utilisez `GamingOptimizations`, qui faisait la même chose. `DisableWidgets` masque maintenant les widgets pour tous les comptes du PC.
- Les serveurs DNS ne sont modifiés que sur les cartes réseau utilisées, jamais sur un VPN ni sur un PC joint à un domaine. Les valeurs précédentes sont écrites dans le journal du déploiement.
- La liste noire du démarrage n'est appliquée qu'avec `-ApplyStartupBlacklist`. Les entrées retirées sont enregistrées dans `%LOCALAPPDATA%\WinForge\Backups\Startup` et peuvent être restaurées à la main.
- Le catalogue passe de 195 à 203 applications. Ajouts : System Informer, Yubico Authenticator, .NET Desktop Runtime 10 et 11, Eclipse Temurin JRE 21, Visual C++ x86, GitHub Desktop, Ubisoft Connect, LocalSend, ONLYOFFICE et ChatGPT. Retraits, faute de source valide : LDPlayer, Windsurf et Perplexity ; vos propres profils les ignorent avec un avertissement.
- System Informer remplace Process Hacker, et Yubico Authenticator remplace YubiKey Manager, dans les profils fournis. Le profil Enterprise n'installe plus Azure Data Studio, qui reste dans le catalogue, et le profil Personnel n'installe plus LDPlayer.
- Les contrôles hebdomadaires ont leur propre workflow : une période calme ne coupe plus les contrôles obligatoires des pull requests.
- Une couverture absente ou insuffisante et les fichiers non analysés font maintenant échouer la construction.
- Le rapport de fraîcheur du catalogue ignore les sources déjà déclarées indisponibles et signale les identifiants du Store déclarés comme paquets winget.
- Un test du paquet de version s'exécute sur une machine GitHub jetable : le workflow "Release acceptance", lancé à la main avec le numéro d'une exécution de la CI. Il n'accepte qu'une exécution réussie de la CI pour une version non encore publiée, et exige des sources saines et des dossiers de téléchargement protégés. `Tools/Test-GuestAcceptance.ps1` accepte une VM VMware ou une machine hébergée par GitHub.

## [2026090801] - 2026-09-08

### Corrigé

- Améliorer la lisibilité des badges Folio/Parchment et restaurer les couleurs après un changement de thème ou de contraste élevé.
- Garder les actions critiques accessibles à 150 % et placer l'éditeur et les boutons de récupération dans la zone de travail.
- Donner des noms compréhensibles aux éléments prononcés par NVDA et annoncer la progression et les erreurs.
- Vérifier l'absence réelle d'une application avant de déclarer son retour arrière réussi.

### Modifié

- Réorganiser les README autour du téléchargement, de la première installation, des profils et des usages courants.
- Documenter les 40 combinaisons visuelles, les 10 contrôles de thèmes clairs et les parcours NVDA qualifiés.
- Publier les preuves du premier lot catalogue : 21 essais, 20 versions détectées, détection VLC incomplète ; pas de certification des 195 applications.
- Distinguer l'installation d'une application de virtualisation de son fonctionnement, hors du périmètre de la VM de recette.

## [2026090703] - 2026-09-07

### Ajouts

- Aperçu des déploiements avec preuves par source et limites des droits, redémarrages et retours arrière.
- Définitions conservées, versions observées et reprise ciblée dans l'historique GUI.
- Atelier PowerShell avec verrouillage des versions, comparaison, reçus atomiques, reprise et retour arrière par plan.
- Harnais de recette en VM VMware jetable et prototype facultatif de test de configuration WinGet.
- Test de régression avec interruption réelle et rapport de déploiement accessible et sélectionnable.


### Corrections
- Compatibilité des arguments natifs et délais sous PowerShell 5.1 ; séparation entre version verrouillée et version observée.
- Actualisation des versions après installation et chemin PowerShell 7 explicite pour les tâches SYSTEM.
- Inclusion de l'atelier dans le ZIP et séparation de ses reçus de rollback du journal historique.
- Arguments PowerShell natifs valides pour les déploiements planifiés et copie des profils utilisateur avec leur héritage dans un stockage partagé protégé.
- Enregistrement des nouvelles installations dans un journal partagé entre les parcours séquentiel et parallèle ; exclusion des applications préexistantes, y compris lors d'une réinstallation forcée.
- Conservation des entrées dont le rollback échoue, utilisation des identifiants canoniques et restitution des résultats réels.
- Écriture atomique de l'état de reprise PowerShell et propagation des erreurs de stockage.
- Alignement des ressources XAML sur la langue sélectionnée pendant l'initialisation asynchrone.
- Exclusion des identifiants Microsoft Store des contrôles de fraîcheur du dépôt communautaire Winget et correction de cinq identifiants du catalogue. Retrait de trois sources Winget indisponibles lorsqu'un autre canal est déjà déclaré ; LDPlayer reste indisponible dans les sources interrogées.

## [2026090702] - 2026-09-07

### Corrections
- Raccordement du dialogue de sauvegarde des profils, validation des destinations, protection contre le remplacement accidentel et conservation des métadonnées existantes.
- Conservation des historiques corrompus, écriture atomique et signalement des erreurs de stockage.
- Propagation des erreurs de points de reprise et conservation du point original jusqu'au succès de la reprise.
- Annulation rapide des lectures PowerShell et nettoyage des lancements de tests graphiques échoués.

### Changements
- Confinement des fabriques de chemins à leurs racines et cache de découverte PowerShell propre à chaque instance.
- Tests de régression pour l'annulation, le stockage corrompu, les destinations verrouillées et les noms de profils.

## [2026090601] - 2026-09-06

### Corrections

- Chargement et hooks des plugins isolés de la session principale, à partir d’une copie immuable du module validé ; désinscription des hooks sans modifier une collection en cours d’énumération.
- Conservation de SystemConfig et des propriétés JSON personnalisées lors de la sauvegarde et de la mise à jour des profils, avec remplacement atomique du fichier.
- Respect des délais des processus pendant la lecture simultanée des sorties standard et d’erreur.
- Validation des corps JSON de l’API en mémoire, refus si un schéma requis manque, exécution du déploiement dans un processus de travail, refus des chevauchements et suivi de réussite ou d’échec.
- Inclusion des schémas et des documents dans les deux langues dans les paquets ; contrôle des entrées avant création des sommes de contrôle.

### Compilation et documentation

- Pester fixé à 5.7.1 et assertions de doublures compatibles.
- Validation CI indépendante d’ICMP et des essais d’écriture sur l’hôte.
- Commit ThemeForge fixé dans une configuration commune à la CI et au script local.
- Documentation anglaise par défaut, versions françaises séparées et liens réciproques.

## [2026081201] - 2026-08-12

Renforcement des listes d’exécutables et d’arguments pour la détection, des types autorisés dans les plugins, du mode ConstrainedLanguage, de la vérification d’éditeur et du contrôle d’empreinte avant import. L’API ajoute la limitation des corps, le contrôle par clé et la validation des handlers.

La version réactive les règles d’analyse, valide les paramètres et les configurations, dérive les délais de la configuration et retire un ancien wrapper de processus. Elle corrige les valeurs JSON nulles, la restauration des langues dans les tests, les courses de chargement des paramètres, l’encodage PowerShell 5.1 et plusieurs noms accessibles.

Les seuils de couverture sont fixés à 38 % pour .NET et 48 % pour Pester. Ces changements décrivent cette version historique ; les corrections complémentaires de l’audit figurent dans Unreleased. Les [notes françaises de cette version](Docs/releases/v2026081201.fr.md) détaillent les changements.

## [2026062701] - 2026-06-27

Listes de contrôle partagées pour la détection et les plugins, métadonnées de confiance des téléchargements directs, mises à jour de la CI, ressources localisées, découpage des services et découplage des ViewModels. Correction des diagnostics de requêtes de version, des rechargements du catalogue et de l’exposition des traces d’exception. Les tests de configuration système remplacent les opérations Explorer et DNS par des doublures.

## [2026062301] - 2026-06-23

Renommage public de Win11Forge en WinForge avec migration des données locales et compatibilité des tâches planifiées. Clarification des analyses de mises à jour et des prérequis, journaux en anglais et UTF-8. Correction des analyses du tableau de bord, de la mise à jour Chocolatey, des choix installer/mettre à jour, de l’invalidation des caches et des versions à zéros finaux.

## [2026062201] - 2026-06-22

Consolidation de l’interface WPF, des thèmes et des états désactivés. Amélioration du contraste, de l’alignement des contrôles, de la navigation, des sélections et de la gestion des profils. Renforcement des contrôles des téléchargements directs, de la validation et de la documentation. Les détails des différents lots restent dans le journal anglais et les révisions associées.

## [3.7.2] - 2026-02-12

Mode asynchrone de l’API, éditeur d’applications avec recherche de sources, validation des paquets, visionneuse de journaux, import/export des paramètres, interface de planification, plugins isolés et journaux structurés.

## [3.6.7] - 2026-02-05

Correction de l’attente Office : le service permanent OfficeClickToRun ne doit pas être considéré comme une installation en cours. Ajustement du délai de l’interface, extraction des noms de téléchargement depuis les paramètres d’URL et filtrage des journaux binaires.

## [3.5.2] - 2026-01-28

Correction du nom Clear-LogBuffer dans les tests de journaux structurés et actualisation de la documentation du profil Enterprise, de l’API et des déploiements planifiés. La version enregistrait 1047 tests réussis.

## [3.5.1] - 2026-01-24

Mise à jour du catalogue, correction du compteur à 175 applications, amélioration de la détection des environnements d’exécution et des règles de validation JSON.

## [3.5.0] - 2026-01-21

Service de détection fondé sur le JSON pour Command, Registry, File et WindowsFeature, résolution des exécutables et correspondance des identifiants WinGet. Correction de la détection des environnements .NET, VC++ et Java, et séparation des interfaces.

## [3.2.3] - 2026-01-19

Détection prioritaire dans le registre avec cache de cinq minutes, invalidation manuelle et cache des mises à jour par lots de dix minutes. Les gains chiffrés du journal anglais sont des mesures historiques.

## [3.2.2] - 2026-01-19

Tableau de bord organisé autour des états Checking, Ready et Update ; activation des commandes selon l’état et version lue depuis la configuration. Refactorisation du moteur d’installation.

## [3.2.0] - 2026-01-17

Simplification de la navigation, retrait de l’éditeur de profils redondant et nettoyage du catalogue applicatif.

## [3.1.4] - 2026-01-16

Protection contre les injections dans la restauration, passage sûr des arguments de désinstallation et validation des fichiers d’état, identifiants de session, noms de profils et d’applications.

## [3.1.3] - 2026-01-16

Contrôle des traversées de chemins avant et après expansion des variables d’environnement. Refus par défaut des domaines de téléchargement non autorisés, avec surcharge explicite disponible.

## [3.1.2] - 2026-01-16

Affichage continu des journaux d’installation, téléchargement de secours par curl et correction de la source Battle.net et de plusieurs détections.

## [3.0.0] - 2026-01-05

Introduction de l’interface WPF moderne. Amélioration de la fiabilité du moteur : accès SHA256 en mode strict, reconnaissance des paquets déjà installés, traitement des mises à jour absentes et correction du téléchargement WebClient. Renforcement de la localisation.

## [2.4.0] - 2025-10-06

Amélioration de la compatibilité PowerShell 5.1, de la stabilité séquentielle et des performances de System-Audit. Intervalle par défaut porté à cinq secondes, fréquences de collecte ajustées et option SkipApplicationMonitoring.

Ajout du lanceur TrustedInstaller, correction des chemins avec espaces, des propriétés sous StrictMode, du redémarrage PowerShell 7, des statistiques parallèles, des priorités et booléens, des téléchargements directs et des archives ZIP. Uniformisation de l’encodage et des versions documentées. Les mesures d’origine restent dans le journal anglais.

## [2.3.0] - 2025-10-04

Ajout de StartMenuPinning, StartMenuLayout, StartupManager et des journaux individuels parallèles. Détection StoreApp via winget pour éviter les conflits Appx de PowerShell 7. Corrections de WhatsApp, Quick Assist, Epic Games, Proton et CUE Splitter, ainsi que de l’accès à InstallArguments en mode strict.

La validation historique utilisait quatre profils, 66 applications et cinq workers parallèles. Aucun changement de format ni migration n’était requis depuis 2.2.0.

## [2.2.0] - 2025-10-03

Refonte autour d’une base de 66 applications et de profils compacts par AppId. Ajout du module ApplicationDatabase, de l’interface PowerShell, de ProfileCreator, de la recherche de sources et des lanceurs avec élévation.

Migration des profils 2.0/2.1 avec sauvegardes, amélioration de l’héritage et des choix de navigation, ajout de Creality Slicer, regroupement des outils et archivage des fichiers obsolètes. Correction des propriétés, du comptage, des sources et du retour à l’interface après déploiement. Les anciens scripts de migration doivent être consultés dans leur révision historique.

## [2.1.3] - 2025-10-03

Correction des arguments silencieux Battle.net et des identifiants WhatsApp et Proton. Vérification des sources Google Drive et PDF-XChange Editor, avec améliorations de détection et d’installation.

## [2.1.2] - 2025-10-02

Correction des appels Write-Log vides, du compteur d’héritage, de PowerToys et de Quick Assist. Ajout des installations parallèles et de la détection de PowerShell 7.

## [2.1.1] - 2025-10-01

Correction des tableaux DNS et de la gestion des erreurs de la barre des tâches.

## [2.1.0] - 2025-10-01

Ajout du mode Parallel et de MaxParallelJobs, de la journalisation du mode et du suivi de progression parallèle.

## [2.0.2] - 2025-09-30

Correction des priorités du profil Base et de plusieurs méthodes de détection.

## [2.0.0] - 2025-09-30

Architecture modulaire, héritage Base/Office/Gaming/Personnel, installation multisource, détection d’environnement et journaux avec rapports.
