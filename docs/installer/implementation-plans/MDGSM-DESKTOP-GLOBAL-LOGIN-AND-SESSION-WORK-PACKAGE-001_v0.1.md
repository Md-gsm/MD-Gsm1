# Desktop Global Login and Authenticated Session — Work Package C v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #222  
**Dependency:** Work Package B / PR #224 for the completion hand-off integration  
**Status:** PREPARED — WPF Login/session implementation and tests remain outstanding

## Objective

Make ordinary IdentityAccess username/password Login the single gateway to the business Desktop shell.

## Existing reusable contracts

- `IdentityAccessApiClient.LoginAsync` posts to the existing versioned IdentityAccess Login endpoint.
- The server already enforces credential checks, account enabled/locked policy, rate limiting, session capacity, opaque access-token creation and lease expiry.
- `ChangeOwnPasswordAsync` and `LogoutAsync` already exist.
- The current WPF Persons workspace has a private Login form/token, but that is not an application-wide startup gate and must not remain a second authentication island.

No new Login API, route or database schema is required by this work package.

## Required WPF behavior

### Login window

- Add one dedicated first-class Login window shown after setup Completed and on all later launches.
- Read and validate only the existing API connection settings. Remote API URLs require HTTPS; HTTP is allowed only for explicitly configured loopback development.
- Use one per-process UUIDv7 ClientInstanceId and the existing IdentityAccessApiClient.
- Submit username/password only to the API. Never write credentials to disk/logs/telemetry.
- Clear the PasswordBox after success and every failure/cancellation.
- Map invalid credentials, locked/disabled account, source rate limiting, session-capacity rejection, API unavailable and malformed response to safe user-visible messages; never expose tokens or internal exception data.
- Accept Login only with a valid non-empty access token and future lease expiry.

### Authenticated session context

Create an in-memory object owned by the Desktop App lifecycle. It holds only the minimum session data required by current clients: opaque token, lease expiry, per-process ClientInstanceId and non-secret display identity. It is not serializable and is not stored in files, settings, registry or process arguments.

MainWindow must require this session context. Remove public/no-argument paths that allow the Dashboard shell to appear without authentication. Server authorization remains mandatory for every API request; a desktop session object is not a substitute for server enforcement.

### Password change and re-login

If LoginResponse.MustChangePassword is true:
- show the accepted ordinary password-change UX;
- call the existing IdentityAccess password-change API using the current in-memory token;
- clear all password controls;
- discard the old token because the server revokes active sessions on password change;
- return to Login and require a fresh successful Login before Dashboard.

Do not force a Product Owner password/profile change unless IdentityAccess response/policy requires it; the accepted O-46 owner policy remains authoritative.

### Single session integration

- Move Persons workspace requests to the shared authenticated session/API client.
- Remove its independent Login panel, token fields and duplicate client-instance identity where they represent a second app login.
- Persons must continue to rely on per-request server-side Permission checks.
- No automatic Login or token caching across app processes.

### Logout and shutdown

- Explicit logout revokes the exact server session and returns to Login.
- Orderly app close attempts LogoutAsync; clear local token state regardless of network outcome.
- If lease expires or a request returns authentication failure, hide/disable business views and return to Login; do not continue on a stale token.
- Do not claim server logout succeeded when the API did not confirm it.

## Tests

- Valid Login creates one in-memory session context and opens MainWindow.
- Invalid credentials, locked/disabled owner, rate limit, capacity limit, API outage, invalid token/expiry response never open Dashboard.
- MustChangePassword requires change plus fresh Login.
- Persons uses the global token and no second Login/session.
- Explicit logout and orderly close revoke the server session; API outage still clears local token.
- Expired/revoked session immediately blocks business shell.
- No access token or password appears in persistent storage or logs.

## Strict exclusions

No new API endpoint or DB schema, no auto-login, no persistent token, no direct Wizard routing/no-reentry work (PR D), no Runtime, G1, LAN or production Go-Live.

## Exit criteria

Exact-head IdentityAccess HTTP integration, WPF UI automation, session lifecycle tests and security scans pass; independent review and Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE C v0.1**
