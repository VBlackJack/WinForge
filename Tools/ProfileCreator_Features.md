# Profile Creator

[Français](ProfileCreator_Features.fr.md)

Open `Tools/ProfileCreator.html` in a browser. The wizard runs locally without a web server and reads its standalone application bundle from `applications-data.js`. Its screens are in French only.

## Workflow

1. Enter the profile name and description. The version field has no effect: the exported file always says `2.4.0`. Change `Version` in the JSON when you need another one: text in quotes that starts with a number, for example `"1.0"` or `"1.0.0-beta.1"`.
2. Choose an optional parent profile, such as Base or Office.
3. Select bundled applications by category.
4. Add custom applications with a name, category, at least one installation source, and optional installation arguments.
5. Configure Explorer, taskbar, network, privacy, performance, and security options.
6. Review the generated JSON and download the profile.

Custom sources can use Winget, Chocolatey, Microsoft Store, or a direct URL. Remove unwanted entries before exporting. The preview and application counters reflect the current wizard selection.

## Example

For Postman, enter `Postman.Postman` as the Winget ID, `postman` as the Chocolatey package, and `Development` as the category. Verify identifiers against their sources before deployment.

Profiles contain `Name`, `Description`, `Version`, `Inherits`, `Applications`, and optional `SystemConfig`. The wizard writes a catalog application as its ID, and a custom application as an inline definition. A new profile always contains `SystemConfig`, with the default choices of step 5 when you did not open it, for example the DNS servers `9.9.9.9` and `1.1.1.1`. Review them before you deploy with `-ApplySystemConfig`.

## Validate and deploy

Place the downloaded JSON under `Profiles/` using a distinct filename. Review custom detection and download-verification fields against the shipped schemas. Browser field validation does not prove installer authenticity or successful runtime detection.

Run these commands in PowerShell as administrator:

```powershell
Import-Module .\Modules\JsonSchemaValidation.psm1 -Force
Test-JsonAgainstSchema -JsonPath 'Profiles/MyProfile.json' -SchemaPath 'Schemas/deployment-profile.schema.json'
.\Deploy-Win11Environment.ps1 -ProfileName 'MyProfile' -TestMode
```

The deployment makes the same check as `Test-JsonAgainstSchema` and refuses the profile when it fails.

Inspect the result, then run the command again without `-TestMode`. This installs the applications only. To apply the Windows settings of step 5 as well, add `-ApplySystemConfig`: every change is listed first, and there is no automatic way back. This switch also organizes the Start menu and its pins, for new accounts too. `-TestMode` lists the changes and makes none. Current security controls reject arbitrary command detection and direct downloads without the required trust metadata.

The wizard saves nothing: reloading or closing the page loses your choices. Download the file to keep the profile. To change it later, open it with the button **Charger un profil existant** (load an existing profile). Its application list is generated from the main application database of the same version. See the [catalog reference](../Apps/README.md) and [user guide](../Docs/USER_GUIDE.md).
