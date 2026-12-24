<!--
Copyright 2026 Julien Bombled

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
-->

# WinForge API Documentation

[Français](API_DOCUMENTATION.fr.md)

## Overview
WinForge exposes a local REST API for automation. The desktop application does not use it.

Default URL: `http://localhost:5170/`

Authentication:
- Header: `X-API-Key`
- CSRF header for mutating calls: `X-CSRF-Token`

## Start the server

Nothing starts the server for you.

1. Open PowerShell 7 as administrator in the WinForge folder. A deployment is refused without administrator rights, even in test mode.
2. Run the commands below. The first line allows the scripts of a download for this window only; a group policy can still refuse them.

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

3. Copy the key shown by the `$key` line. `Start-ApiServer` keeps the console busy until it is stopped.

Clients send the key in `X-API-Key`. `/api/deploy` and `/api/rollback` need the `deploy` permission; a key has only `read` unless you ask for more.

## Core Endpoints
- `GET /api/version`: Returns the framework display version (`YYYYMMDDxx`, sourced from `Config/version.json`). No key needed: it is listed in `publicEndpoints`.
- `GET /api/profiles`: Lists available deployment profiles.
- `GET /api/applications`: Lists application catalog entries. Optional filters: `?category=<category>` and `?search=<text in the name or the ID>`.
- `GET /api/status`: Returns the state of the current or last deployment: `status` (`Idle` before the first one), `currentProfile`, `progress`, `startTime` and `errors`.
- `GET /api/cache/stats`: Returns cache statistics.
- `GET /api/csrf-token`: Returns a CSRF token for the current API key.
- `POST /api/deploy`: Starts a deployment.
- `POST /api/rollback`: Returns what can be rolled back, and removes nothing. With the body `{"force":true}`, it uninstalls the listed applications that were installed with WinGet or Chocolatey. The others stay on the PC and are reported as errors. Shared runtimes (Visual C++, .NET Desktop Runtime, Java JRE) are always kept, listed in `appsKept`, and are not errors.

## Security Defaults
- Local binding by default.
- API key auth enabled.
- CSRF protection enabled for state-changing endpoints. Tokens are single-use and bound to the issuing key.
- Rate limiting enabled, applied twice per request:
  - **Per client IP** - `maxRequestsPerMinute` / `maxRequestsPerHour`. On a localhost-only listener every caller is `127.0.0.1`, so this bucket is shared by all local processes.
  - **Per API key** - `maxRequestsPerHour`, evaluated after authentication. This is what separates callers on a local listener.
  Both return `429` with a `Retry-After` header.
- Repeated authentication failures block the client IP for `blockDurationMinutes` (`403`, code `AUTH_BLOCKED`).
- Request bodies are read under a hard cap (`maxRequestBodyBytes`, default 5 MB) regardless of the declared `Content-Length`, so a chunked request cannot stream an unbounded body. Oversize requests fail with `HANDLER_ERROR`.

## Deployment lifecycle

POST a JSON body such as `{"profile":"Base","testMode":true}` with API-key and single-use CSRF headers. Required schemas must be present. A successful response means a background deployment worker was started, not that deployment succeeded.

Poll `GET /api/status` for `Running`, `Completed`, or `Failed`. A second deployment is rejected while one is starting or running. Completion requires an explicit successful result from the deployment script. Progress is currently reported as 0 while running and 100 on completion; per-application progress is not streamed by this worker.

A deployment or rollback that the server declines, for example for an unknown profile, a body that the schema refuses or a second deployment, also answers HTTP `200`: read `success` in the body. When it is `false`, `error` gives the reason and `validationErrors`, when present, lists what the schema refused.

Only `profile` and `testMode` are read by `/api/deploy`, and only `force` by `/api/rollback`. The schemas accept other fields, such as `selectedApps` or `appIds`, but they have no effect: the whole profile is installed, and a rollback is never limited to the applications you name.

The API sees only the profiles of the `Profiles/` folder of WinForge. A profile saved in the application is in `%LOCALAPPDATA%\WinForge\Profiles`: copy it to `Profiles/` first, with the profiles it inherits from. A profile name may contain letters, digits, spaces, `_` and `-`, and a dot between two of these characters.

An API deployment installs applications only: those of the profile and the prerequisites that are missing. It changes no Windows setting, Start menu layout or startup entry. Without `"testMode":true`, the deployment is real.

## Notes
- Configure API behavior in `Config/api-settings.json`.
- Create a key with `New-ApiKey` (`Core/RestApiServer.psm1`), then store it with `Save-SecureApiKey` (`Core/SecureStorage.psm1`). `New-ApiKey` alone keeps the key in memory for the current session. `Get-SecureApiKeys` and `Remove-SecureApiKey` list and remove the stored keys. The store is encrypted with DPAPI for the current Windows user and needs PowerShell 7.
