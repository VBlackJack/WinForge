# Recette visuelle de l'interface en machine virtuelle

[English](GUI_VM_VISUAL_CHECKLIST.md)

## Périmètre et matrice

Refaire cette recette pour chaque version qui modifie une page, et noter le résultat dans la
[validation de release](RELEASE_VALIDATION.fr.md).

Dernier passage complet : la [recette du 2026-09-08](Validation/20260908/README.fr.md) a validé les
40 combinaisons ci-dessous sur les candidats de v2026090801. Elle ne couvre pas les pages modifiées
depuis : Prérequis, Tableau de bord, Applications, Suivi, Paramètres et Journaux. Les parcours vocaux
NVDA enregistrés sont qualifiés séparément, sans certification globale de chaque contrôle ou aide technique.

Contrôler la persistance des thèmes, la lisibilité, le contraste élevé, la réduction des animations, le redimensionnement et les états des actions.

Tester `1366x768` à `100%`, `125%` et `150%`, puis `1920x1080` à `100%` et `125%`. Pour chaque combinaison, vérifier Folio (clair) et Drakul (sombre), le contraste élevé activé et désactivé, ainsi que la réduction des animations activée et désactivée.

## Démarrage et disposition

1. Lancer l'application et vérifier le thème enregistré.
2. Ouvrir les paramètres et vérifier l'absence de changement spontané.
3. Redémarrer et vérifier la persistance du thème, du contraste et des animations.
4. Parcourir Tableau de bord, Prérequis, Applications, Suivi, Paramètres, Journaux et Catalogue.
5. Réduire puis rétablir la largeur de chaque page.

Résultat attendu : aucune action importante coupée ou inaccessible, aucun chevauchement et aucun défilement horizontal hors des zones prévues.

## Contrôles par page

| Page | Vérifications |
|---|---|
| Fenêtre | Relancer WinForge réduit : la première fenêtre revient, aucune seconde ne s'ouvre ; fermer pendant une installation : une question est posée ; `%LocalAppData%\WinForge\settings.json` abîmé pendant que WinForge est fermé : l'avis nomme le fichier conservé |
| Tableau de bord | Vérification des outils en échec : la page le dit et propose de vérifier à nouveau |
| Prérequis | État et fin de prise en charge de chaque runtime, couleur d'erreur si elle est terminée ; seuls les runtimes absents nécessaires par défaut sont cochés ; un échec est nommé et renvoie au journal |
| Prérequis | `Installer les outils` désactivé quand Chocolatey et PowerShell 7 sont présents ; raison lisible quand WinForge refuse le Chocolatey installé |
| Applications | Filtres et actions renvoyés à la ligne à faible largeur, défilement vertical utilisable, analyse et mise à jour accessibles, boutons de progression alignés |
| Applications | Pause/reprise uniquement pour les lots compatibles ; masquées pendant `Mettre à jour la sélection` |
| Applications | Application en échec : raison sur la ligne (complète dans l'infobulle), filtre `En échec`, nom et raison dans le résumé, `Relancer les échecs` ne relance qu'elle ; l'avis de redémarrage reste jusqu'à la fermeture du résumé ; sans réseau, l'échec de la recherche de mises à jour est lisible |
| Applications | Export et import avec le menu `Fichier de sélection` ; `Aperçu du plan` affiche sa progression ; `Historique des exécutions` dit quand il n'y en a aucune |
| Applications | Le menu des colonnes les masque et les affiche, toutes visibles par défaut, choix conservé après redémarrage |
| Applications | `Mettre à jour le profil` visible après modification de la sélection, distinct de l'enregistrement, y compris à la largeur minimale |
| Catalogue | À la largeur minimale, filtres et actions de la ligne sélectionnée visibles, renvoyés à la ligne ; la liste ne bouge pas à la sélection |
| Journaux | Filtres, effacement et suppression visibles sans barre de défilement horizontale à la largeur minimale, à `1366x768` et `150%` ; dates au format régional |
| Paramètres | Thème, animations et contraste appliqués immédiatement et conservés après redémarrage |
| Paramètres | Heure invalide ou date passée d'une planification expliquée ; une ancienne planification non protégée demande à être supprimée puis recréée |
| Paramètres | À la taille minimale, planification unique dans le passé : raison en bas de page avec une icône rouge, lue par NVDA, et lue de nouveau au second clic ; elle disparaît au changement d'onglet. Changement de thème : message avec une icône verte, présent jusqu'au changement d'onglet ou de page. À refaire en contraste élevé |
| Suivi | Visionneuse de journaux et boutons entièrement accessibles à la taille minimale |

## Accessibilité

Parcourir les actions avec Tab, Maj+Tab, Entrée et Espace. Vérifier le focus visible et les noms accessibles des éditeurs de détection, de téléchargement direct et de source Store. Contrôler la lisibilité des badges et des états en thème clair. Dès le démarrage, avant tout clic, vérifier `F1` et `Ctrl+1` à `Ctrl+7`.

## Régressions

1. Rouvrir la dernière page visitée.
2. Modifier une entrée du catalogue, puis tester Annuler et Rétablir sur la page Catalogue. L'en-tête n'affiche ses deux boutons que s'il reste une action à annuler.
3. Vérifier les filtres dans Journaux et Applications.
4. Appliquer un profil, modifier la sélection et changer de profil : vérifier Remplacer/Fusionner/Annuler.
5. Mettre à jour un profil : annuler une fois et vérifier que rien ne change, puis confirmer, le sélectionner à nouveau et vérifier la sélection enregistrée.
6. Enregistrer une entrée inchangée du catalogue et vérifier la conservation des métadonnées.

## Captures WinSight

```powershell
pwsh -NoProfile -File Tools\Invoke-WinsightSmoke.ps1 -WinsightRoot <path-to-winsight>
```

Captures attendues :

- `TestResults\winsight\01-dashboard.png`
- `TestResults\winsight\02-settings.png`
- `TestResults\winsight\03-app-catalog.png`

## Fiche d'anomalie et sortie

Pour chaque anomalie, indiquer un identifiant `GUI-VM-###`, l'environnement, la page, les étapes, le résultat obtenu, le résultat attendu, la gravité et la capture.

La recette est terminée lorsqu'aucune anomalie critique ne subsiste, que les paramètres visuels persistent et que les actions importantes, les noms accessibles et le focus sont utilisables dans toute la matrice.
