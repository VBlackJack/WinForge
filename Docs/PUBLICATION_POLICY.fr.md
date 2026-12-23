# Règles de publication

[English](PUBLICATION_POLICY.md)

## Langues

L'anglais est la langue par défaut des README, de la documentation, des changelogs et des notes de version. Conserver les traductions françaises dans des fichiers séparés, à côté des sources anglaises, avec le suffixe `.fr.md`, par exemple `README.md` et `README.fr.md`.

Ajouter des liens réciproques entre les langues et mettre les deux versions à jour ensemble. Garder les commandes, identifiants, chemins, numéros de version et sommes de contrôle identiques dans les traductions. Signaler les liens vers les pages disponibles uniquement en anglais dans la documentation française.

## Notes de version

Pour chaque prochaine version, préparer `Docs/releases/<tag>.md` et `Docs/releases/<tag>.fr.md`. Utiliser le fichier anglais comme corps de la release GitHub. Joindre le fichier français comme fichier téléchargeable séparé et ajouter un lien vers celui-ci dans le corps anglais. Ne pas regrouper les deux langues dans un même corps de release.

Vérifier les deux fichiers par rapport au même tag, aux changements, aux livrables et aux sommes de contrôle avant publication. Cette convention ne traduit pas rétroactivement les notes de version historiques.

## Procédure de publication

`<version>` est la valeur de `Config/version.json`. Le tag est `v<version>`.

1. Lancer le workflow `Catalog Freshness Check` sur `main` avec `bypass_cache` coché, pour ne réutiliser aucun résultat en cache, et lire son rapport. Il échoue quand une source est cassée.
2. Fixer la version avec `.\Tools\Update-CalendarVersion.ps1`, puis `.\Tools\Update-ManifestVersions.ps1`. Ces scripts ne modifient aucun document.
3. Mettre à jour à la main la version dans les README, les guides utilisateur, l'index de la documentation et le readme des tests, noms des ZIP compris.
4. Mettre à jour `CHANGELOG.md` et rédiger les deux fichiers de notes de version. Dans `Docs/RELEASE_VALIDATION.md` et sa version française, placer la version précédente dans une section historique et noter les résultats déjà obtenus. La recette du paquet du tag n'existe pas encore : à la place de son résultat, écrire qu'il est publié avec la release GitHub.
5. Lancer `.\Tools\Verify-VersionConsistency.ps1`.
6. Fusionner dans `main` et attendre la CI. Le paquet contient `Docs/` : ce qui est écrit après le tag n'y est pas.
7. Pousser le tag `v<version>` sur le commit fusionné et attendre son exécution de CI. La CI vérifie le tag, construit le paquet et ne publie rien.
8. Lancer à la main le workflow `Release acceptance` avec l'identifiant de l'exécution du tag (le nombre à la fin de son adresse) et le nom de l'artefact, `WinForge_v<version>`. L'exécution de `main` construit une autre archive : la recetter ne prouve rien pour le tag.
9. Télécharger l'artefact de l'exécution du tag dans les 30 jours. Le téléchargement est un ZIP du même nom que le ZIP qu'il contient : l'extraire une fois pour obtenir `WinForge_v<version>.zip` et `WinForge_v<version>.zip.sha256`.
10. Créer une release GitHub en brouillon sur le tag, avec les notes anglaises comme corps. Joindre le ZIP, le fichier `.sha256` et les notes françaises.
11. Ajouter le résultat de l'étape 8 aux notes de la release en brouillon. Le noter dans `Docs/RELEASE_VALIDATION.md` et sa version française sur `main` ; cette modification vient après le tag, elle n'est donc pas dans le paquet.
12. Vérifier qu'une mise à niveau conserve les paramètres et les profils. La recette de l'application de l'étape 8 le fait sur la machine jetable, depuis la dernière release publiée : lire le résultat de son test de mise à niveau, et vérifier que `package-identity.json` contient le SHA256 du ZIP joint et `previous-version.json` la release depuis laquelle la mise à niveau est attendue.
13. Publier le brouillon une fois tous les contrôles réussis. Sinon, le laisser en brouillon.

## Règles éditoriales

- Utiliser une ponctuation simple : ni tiret cadratin ni demi-cadratin, ni guillemets ou apostrophes courbes, ni points de suspension en un seul caractère, ni espace insécable, ni ligature oe ou ae.
- Décrire le produit et les comportements vérifiés, sans attribution aux outils, crédits de génération ni transcriptions de travail.
- Rédiger les messages de commit et descriptions de dépôt en anglais.
- Limiter les mots-clés GitHub aux fonctionnalités et technologies implémentées ; les revoir lorsque le périmètre du projet change.

## Relecture

Avant publication, vérifier les liens de langue, chemins relatifs, traductions, références de version, ponctuation et liens vers les fichiers de la release. Une modification documentaire n'autorise pas à elle seule une publication ni une réécriture de l'historique Git.
