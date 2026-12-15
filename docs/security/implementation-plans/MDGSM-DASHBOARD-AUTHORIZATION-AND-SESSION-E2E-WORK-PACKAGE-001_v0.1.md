# Dashboard Authorization and Session E2E Proof — Work Package D v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Implementation dependencies:** #225–#230  
**Status:** PREPARED — no end-to-end implementation tests are claimed as run

## Objective

Prove that a normal IdentityAccess session, exact permission grants, immutable Product Owner identity and Organization-owned resource assignments compose correctly before Dashboard access. Extend the basic Login/startup/logout tests planned in #225 and #226; do not duplicate or replace them.

## Test layers and evidence

Acceptance requires all relevant layers on the exact final code heads:
- IdentityAccess/API + disposable PostgreSQL integration for live session, credential version, role/permission and scope-grant evaluation.
- Organization Contracts + real disposable PostgreSQL integration for Branch/Warehouse and active account assignments.
- API composition tests proving the IdentityAccess permission/scope grant and Organization validation are intersected, not substituted for each other.
- Windows WPF UI automation proving no unauthorized Dashboard window or stale navigation remains visible.
- Security checks proving no credential/token leakage and no client-controlled authority.

Unit tests or mocks alone are insufficient evidence for the database-backed identity, owner binding, scope and revocation behavior.

## Authentication and Bootstrap isolation

1. An ordinary username/password Login creates a normal IdentityAccess session using the existing endpoint and a fresh process ClientInstanceId.
2. A successful O-46/Bootstrap receipt or local Pipe proof cannot be used as an access token, authenticated principal or Dashboard authorization.
3. Invalid credentials, disabled/locked account, rate limiting, session-capacity rejection, API outage and malformed Login response never open Dashboard.
4. `MustChangePassword` permits only the accepted password-change path; the old session is invalidated and a fresh Login is necessary before access-context retrieval.
5. The AccountId resolved from the normal Login session must be the same AccountId used by IdentityAccess authorization, owner-binding resolution and Organization scope validation.

## Product Owner and permission tests

- Exactly one immutable Product Owner binding resolves to the current session AccountId and InstallationId; a different AccountId, missing/duplicate binding, replacement or restore mismatch is denied/unavailable.
- A bound Product Owner is not automatically `super_admin`, and the binding alone grants no permission or `all` scope.
- Explicit `dashboard.read` grant plus all required scope evidence permits the Dashboard shell.
- Missing `dashboard.read` produces 403/blocked state; it must not be bypassed by a menu item, username, role label, Wizard receipt or client flag.
- A grant for `dashboard.configure.self` does not imply `dashboard.assign`, nor any widget/data permission.
- Multiple role grants combine only for the same exact permission. A scope grant for a different permission cannot expand the target permission.
- Unknown permission key, permission metadata gap or evaluation failure cannot produce Allow.
- Permission revocation, role removal, account disablement, credential version change or session revoke affects the next protected API request even when the Desktop projection is stale.

## Scope and Organization tests

- The initial installation Owner resolves to the exact active Branch and the separately assigned default logical Warehouse created by the same first-run operation.
- Active Branch assignment alone does not grant Warehouse access; Warehouse-to-Branch mismatch, inactive Warehouse, inactive Branch, missing Warehouse assignment or wrong AccountId is denied.
- A branch/warehouse scope ID selected by the client has no effect unless the exact IdentityAccess grant and Organization validation both allow it.
- A Product Owner binding cannot manufacture an Organization assignment.
- Revoked, archived, duplicated, ambiguous or stale assignment evidence is denied; Organization DB/schema outage is Unavailable and fails closed.
- The next protected operation after an assignment revoke/deactivation is denied where the old assignment no longer applies.
- No scope is promoted to `all`; no assignment is inferred from username, role, setup-state projection or old receipt after revocation.
- A read-only scope validation never writes assignments, history or a duplicate scope record.

These tests depend on the accepted IdentityAccess per-permission scope-grant implementation and Organization canonical persistence/receipt reader. Until those dependencies exist, the corresponding integration tests are blocked rather than replaced with synthetic fixtures.

## Dashboard and UI tests

- App startup after valid Completed opens Login, not Dashboard; successful Login followed by a fresh allowed access context may open MainWindow.
- The MainWindow cannot be created through a parameterless/unauthenticated path.
- Missing, denied or unavailable access context never creates/shows the business Dashboard.
- An unavailable Owner binding or required Organization scope cannot become a positive owner result.
- Directly navigating to an item, editing menu catalog JSON, forging a local permission projection or reopening a saved window does not grant access.
- Each operational widget/API call still enforces its own exact permission and data scope server-side.
- Menu actions lacking an approved exact permission mapping or a real data-owner endpoint remain unavailable.
- The current seeded Dashboard statistics/reception rows are absent from operational mode or are isolated behind unmistakable Preview labeling; synthetic values never look like live store information.
- When the access-context endpoint or an authoritative scope dependency is unavailable, the UI shows a non-business blocked/retry state and never displays stale sensitive data.

## Logout, expiry and fresh Login tests

The final policy in ADR-0013 is the baseline: heartbeat 30 seconds, lease 180 seconds, lease renewed by a valid heartbeat, no adopted absolute 12-hour TTL, and no approved two-sessions-per-account cap. Tests must use the current policy rather than superseded values.

- Explicit Logout calls the server endpoint for the current token/session, then clears local session, principal, permission and scope state.
- The old token is rejected on the next protected request after confirmed revocation.
- If the Logout API is unavailable, the Desktop still clears local access material and must not claim remote revocation succeeded.
- On orderly application close, Logout is attempted; a new process never auto-logs in.
- Lease expiry, missed/failed heartbeat, 401, revoked session or credential-version mismatch locks/tears down protected views and routes to Login.
- A fresh Login obtains a new server session and freshly evaluated permission/scope context; previous token, owner decision, permissions and scope are not reused.
- Changing the Owner password invalidates the old token and the same bound AccountId must authenticate again; Product Owner binding itself remains unchanged.

## Security and privacy checks

- Passwords, bearer tokens, recovery codes, raw session digests and private authorization state do not appear in logs, telemetry, registry, persistent files or settings.
- API errors do not reveal whether another username or account exists.
- Changing ClientInstanceId, AccountId, SessionId, Owner flags, role names, scope IDs or menu fields on the client does not change server authorization.
- No Dashboard data is returned before the server-side principal, exact permission and relevant scope checks have passed.
- Permission and assignment changes are tested for race/revocation behavior at the owning transaction boundary where mutations exist.

## Required CI matrix

- Linux and Windows .NET build/unit/contract tests for the changed projects.
- PostgreSQL integration tests on the supported PostgreSQL 18 Windows and Linux paths, using disposable marked schemas/databases.
- IdentityAccess live session/permission/scope contract tests.
- Organization current assignment/resource validation tests.
- API integration tests for access-context and exact protected data routes.
- Windows WPF UI automation for Login → access-context → Dashboard, denial, logout, expiry and re-login.
- CodeQL/security scans and the repository's required governance/owner gates on the exact final SHA.

No test is considered passed solely because it is specified here. Attach run IDs, exact SHA, database version, test counts and failure artifacts to the implementation PRs after actual execution.

## Dependencies and blockers

- #225/#226 Section 7 Login/session and startup/no-reentry implementation.
- #228 IdentityAccess access-context and per-permission scope grant contract/runtime; current main does not physically store or evaluate permission scopes, and Product Owner binding resolution is still Unavailable.
- #229 Organization authoritative Branch/Warehouse and active assignment reader; depends on first-run/database/receipt chain #209–#216.
- #230 Desktop Dashboard gate and the approved initial Owner role/grant mapping decision.
- Independent security/architecture review and explicit Product Owner acceptance of the final code SHA.

## Strict exclusions

No new Login system, no Bootstrap-to-session conversion, no auto-login, no token persistence, no implicit Owner role/grant, no fake operational data, no synthetic production assignment, no schema/migration/seed or live configuration change, no G1, Runtime, LAN, production apply, release or Go-Live.

**Preparation-only:** this document defines test evidence and acceptance cases; it does not add or execute tests.
