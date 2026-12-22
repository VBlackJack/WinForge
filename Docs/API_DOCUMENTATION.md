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
WinForge exposes a local REST API for GUI integration and automation.

Default URL: `http://localhost:5170/`

Authentication:
- Header: `X-API-Key`
- CSRF header for mutating calls: `X-CSRF-Token`

## Core Endpoints
- `GET /api/version`: Returns the framework display version (`YYYYMMDDxx`, sourced from `Config/version.json`).
- `GET /api/profiles`: Lists available deployment profiles.
- `GET /api/applications`: Lists application catalog entries.
- `GET /api/status`: Returns API/server status.
- `GET /api/cache/stats`: Returns cache statistics.
- `GET /api/csrf-token`: Returns a CSRF token for the current API key.
- `POST /api/deploy`: Starts a deployment.
- `POST /api/rollback`: Starts a rollback.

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

An API deployment installs applications only: it changes no Windows setting, Start menu layout or startup entry.

## Notes
- Configure API behavior in `Config/api-settings.json`.
- Manage secure API keys through `Core/RestApiServer.psm1` cmdlets (DPAPI-backed storage).
