# Créateur de profils

[English](ProfileCreator_Features.md)

Ouvrez `Tools/ProfileCreator.html` dans un navigateur. L'assistant fonctionne localement sans serveur web et lit son catalogue autonome dans `applications-data.js`.

## Parcours

1. Renseigner le nom et la description du profil. Le champ version est sans effet : le fichier exporté indique toujours `2.4.0`. Modifiez `Version` dans le JSON si vous en voulez une autre : un texte entre guillemets qui commence par un nombre, par exemple `"1.0"` ou `"1.0.0-beta.1"`.
2. Choisir éventuellement un parent, comme Base ou Office.
3. Sélectionner les applications intégrées par catégorie.
4. Ajouter les applications personnalisées avec un nom, une catégorie, au moins une source et, si nécessaire, des arguments d'installation.
5. Configurer l'explorateur, la barre des tâches, le réseau, la confidentialité, les performances et la sécurité.
6. Relire le JSON généré et télécharger le profil.

Les sources personnalisées peuvent utiliser Winget, Chocolatey, Microsoft Store ou une URL directe. Supprimez les entrées inutiles avant l'export. L'aperçu et les compteurs reflètent la sélection actuelle.

## Exemple

Pour Postman, indiquez `Postman.Postman` comme identifiant Winget, `postman` comme paquet Chocolatey et `Development` comme catégorie. Vérifiez ces identifiants auprès des sources avant le déploiement.

Les profils contiennent `Name`, `Description`, `Version`, `Inherits`, `Applications` et éventuellement `SystemConfig`. L'assistant écrit une application du catalogue sous forme d'identifiant, et une application personnalisée sous forme de définition complète. Un nouveau profil contient toujours `SystemConfig`, avec les choix par défaut de l'étape 5 si vous ne l'avez pas ouverte, par exemple les serveurs DNS `9.9.9.9` et `1.1.1.1`. Vérifiez-les avant de déployer avec `-ApplySystemConfig`.

## Valider et déployer

Placez le JSON téléchargé dans `Profiles/` sous un nom distinct. Contrôlez les champs de détection et de vérification des téléchargements avec les schémas livrés. La validation des champs dans le navigateur ne prouve ni l'authenticité de l'installeur ni le fonctionnement de la détection.

Exécutez ces commandes dans PowerShell en administrateur :

```powershell
Import-Module .\Modules\JsonSchemaValidation.psm1 -Force
Test-JsonAgainstSchema -JsonPath 'Profiles/MyProfile.json' -SchemaPath 'Schemas/deployment-profile.schema.json'
.\Deploy-Win11Environment.ps1 -ProfileName 'MyProfile' -TestMode
```

Le déploiement fait le même contrôle que `Test-JsonAgainstSchema` et refuse le profil en cas d'échec.

Examinez le résultat, puis relancez la commande sans `-TestMode`. Elle installe seulement les applications. Pour appliquer aussi les réglages Windows de l'étape 5, ajoutez `-ApplySystemConfig` : chaque changement est d'abord listé, et il n'y a pas de retour arrière automatique. Cette option organise aussi le menu Démarrer et ses épingles, y compris pour les nouveaux comptes. `-TestMode` liste les changements et n'en fait aucun. Les contrôles actuels refusent les commandes de détection arbitraires et les téléchargements directs dépourvus des métadonnées de confiance requises.

L'assistant n'enregistre rien : recharger ou fermer la page efface vos choix. Téléchargez le fichier pour conserver le profil. Pour le modifier plus tard, ouvrez-le avec le bouton **Charger un profil existant**. Sa liste d'applications est générée depuis la base principale de la même version. Consultez la [référence du catalogue](../Apps/README.fr.md) et le [guide utilisateur](../Docs/USER_GUIDE.fr.md).
