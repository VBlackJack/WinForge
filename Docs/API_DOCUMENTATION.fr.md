# Documentation de l'API WinForge

[English](API_DOCUMENTATION.md)

## Présentation

WinForge expose une API REST locale pour l'automatisation. L'application de bureau ne l'utilise pas. Adresse par défaut : `http://localhost:5170/`.

L'authentification utilise l'en-tête `X-API-Key`. Les opérations modificatrices exigent aussi `X-CSRF-Token`.

## Démarrer le serveur

Rien ne démarre le serveur à votre place.

1. Ouvrez PowerShell 7 en administrateur dans le dossier de WinForge. Un déploiement est refusé sans droits d'administrateur, même en mode test.
2. Exécutez les commandes ci-dessous. La première ligne autorise les scripts issus d'un téléchargement pour cette fenêtre seulement ; une stratégie de groupe peut encore les refuser.

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
Import-Module .\Core\RestApiServer.psm1
Import-Module .\Core\ApiEndpoints.psm1
Import-Module .\Core\SecureStorage.psm1
$key = New-ApiKey -Id 'automation' -Permissions @('read', 'deploy')
$null = Save-SecureApiKey -KeyId 'automation' -ApiKey $key -Permissions @('read', 'deploy')
$key
Register-DefaultEndpoints
Start-ApiServer
```

3. Copiez la clé affichée par la ligne `$key`. `Start-ApiServer` occupe la console jusqu'à son arrêt.

Les clients envoient la clé dans `X-API-Key`. `/api/deploy` et `/api/rollback` demandent la permission `deploy` ; une clé n'a que `read` si vous ne demandez rien d'autre.

## Points d'accès

| Méthode et chemin | Résultat |
|---|---|
| `GET /api/version` | Version `YYYYMMDDxx` provenant de `Config/version.json`. Sans clé : ce chemin figure dans `publicEndpoints` |
| `GET /api/profiles` | Profils disponibles |
| `GET /api/applications` | Catalogue applicatif. Filtres facultatifs : `?category=<catégorie>` et `?search=<texte du nom ou de l'identifiant>` |
| `GET /api/status` | État du déploiement en cours ou du dernier : `status` (`Idle` avant le premier), `currentProfile`, `progress`, `startTime` et `errors` |
| `GET /api/cache/stats` | Statistiques du cache |
| `GET /api/csrf-token` | Jeton CSRF pour la clé courante |
| `POST /api/deploy` | Démarrage d'un déploiement |
| `POST /api/rollback` | Liste de ce qui peut être restauré, sans rien retirer. Avec le corps `{"force":true}`, désinstalle les applications listées qui ont été installées avec WinGet ou Chocolatey. Les autres restent sur le PC et sont signalées en erreur. Les runtimes partagés (Visual C++, .NET Desktop Runtime, Java JRE) sont toujours gardés, listés dans `appsKept`, et ne sont pas des erreurs |

## Sécurité par défaut

L'écoute est locale et l'authentification par clé est activée. Les jetons CSRF sont liés à la clé qui les a obtenus et utilisables une seule fois.

La limitation de débit s'applique par adresse IP, puis par clé authentifiée. Le quota IP est partagé par les processus locaux sur un serveur écoutant uniquement localhost. Un dépassement retourne `429` avec `Retry-After`. Des échecs répétés d'authentification bloquent l'IP pendant `blockDurationMinutes` avec `403` et `AUTH_BLOCKED`.

La taille des corps est bornée par `maxRequestBodyBytes`, soit 5 MB par défaut, indépendamment de `Content-Length`. Les requêtes trop grandes échouent avec `HANDLER_ERROR`.

## Cycle de déploiement

Envoyez un corps JSON tel que `{"profile":"Base","testMode":true}`, avec la clé et un jeton CSRF à usage unique. Les schémas requis doivent être présents. Une réponse positive signifie qu'un processus de travail a démarré, pas que le déploiement a réussi.

Interrogez `GET /api/status` pour suivre `Running`, `Completed` ou `Failed`. Un second déploiement est refusé pendant le démarrage ou l'exécution. La réussite exige un résultat explicite du script. La progression vaut actuellement 0 pendant l'exécution et 100 à la réussite ; ce processus ne diffuse pas la progression par application.

Un déploiement ou une restauration que le serveur décline, par exemple pour un profil inconnu, un corps refusé par le schéma ou un second déploiement, répond aussi HTTP `200` : lisez `success` dans le corps. Quand il vaut `false`, `error` donne la raison et `validationErrors`, s'il est présent, liste ce que le schéma a refusé.

`/api/deploy` lit seulement `profile` et `testMode`, et `/api/rollback` seulement `force`. Les schémas acceptent d'autres champs, comme `selectedApps` ou `appIds`, mais ils n'ont aucun effet : tout le profil est installé, et une restauration n'est jamais limitée aux applications que vous nommez.

L'API voit seulement les profils du dossier `Profiles/` de WinForge. Un profil enregistré dans l'application se trouve dans `%LOCALAPPDATA%\WinForge\Profiles` : copiez-le d'abord dans `Profiles/`, avec les profils dont il hérite. Un nom de profil peut contenir des lettres, des chiffres, des espaces, `_` et `-`, et un point entre deux de ces caractères.

Un déploiement lancé par l'API installe seulement des applications : celles du profil et les prérequis manquants. Il ne modifie aucun réglage Windows, ni le menu Démarrer, ni les programmes de démarrage. Sans `"testMode":true`, le déploiement est réel.

## Configuration

Les paramètres se trouvent dans `Config/api-settings.json`. Créez une clé avec `New-ApiKey` (`Core/RestApiServer.psm1`), puis enregistrez-la avec `Save-SecureApiKey` (`Core/SecureStorage.psm1`). `New-ApiKey` seul garde la clé en mémoire pour la session en cours. `Get-SecureApiKeys` et `Remove-SecureApiKey` listent et retirent les clés enregistrées. Le stockage est chiffré avec DPAPI pour l'utilisateur Windows courant et nécessite PowerShell 7.
