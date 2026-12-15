# Desktop Dashboard Authorization Gate — Work Package C v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Consumers:** Section 7 global session (#225) and startup router (#226), IdentityAccess access context (#228), Organization scope reader (#229)  
**Data owner:** Desktop owns only presentation/navigation; IdentityAccess and Organization remain security/data authorities  
**Status:** PREPARED — WPF runtime integration and UI tests remain outstanding

## Objective

Make the existing Desktop Dashboard shell reachable only through one ordinary IdentityAccess session and a current server-derived authorization context. The first-run Product Owner must be identified by the immutable server-side binding and receives full present/future application permissions and installation-wide application scope through `BoundOwnerFullAccess`; no mutable `dashboard.read` grant, role seed or assignment row is required. Ordinary users still require explicit permission and Organization scope. No local role, permission or owner flag may open the Dashboard.

## Required startup hand-off

The implementation must compose the existing Section 7 lifecycle rather than add another Login:
1. #226 classifies setup state and routes a completed installation to the global Login window.
2. #225 authenticates with the existing IdentityAccess API and creates one in-memory session context; PasswordChange requires a new Login.
3. After Login, the Desktop requests the current session's access context from #228.
4. It obtains IdentityAccess's explicit per-permission scope grants and passes only those exact references through the API Host's Organization validation boundary from #229.
5. The Desktop opens `MainWindow` for the bound Owner only when the live normal session and `BoundOwnerFullAccess` result are verified and the installation resources are valid. For ordinary users, it requires explicit `dashboard.read` and current Organization scope.
6. If authentication is valid but Dashboard permission is Denied, show a non-business access-denied state with an available Logout action. If an authoritative dependency is Unavailable, remain in a blocked/retry state. Neither case may instantiate or reveal the business Dashboard.

The same current AccountId must be used end-to-end: the Login session, the IdentityAccess principal decision, Product Owner binding (where the principal is the installation Owner), and Organization assignment validation. No client-supplied identity can replace it.

## Dashboard entry conditions

For the initial installation-created Product Owner, the gate requires:
- a live normal IdentityAccess session with current account/credential/lease state;
- an authoritative `BoundOwnerFullAccess` decision matching the exact current AccountId and InstallationId;
- Organization confirmation that required resource identities are valid and belong to that InstallationId; Owner access is installation-wide and does not depend on mutable assignment rows or per-permission scope grants;
- no unresolved Owner-binding or required resource-integrity result.

The Owner receives every present/future application permission and all resources within the installation. Later users cannot remove or reduce that authority. The Owner can manage permissions and Organization assignments for all later users. `super_admin` is not used as a mutable substitute for the immutable Owner authority. The Owner does not receive Windows administrator, DBA, infrastructure or deployment-signing rights.

For later non-owner accounts, the same general rule applies: their own session, exact `dashboard.read` grant and relevant Organization assignment scope must be validated. Their access must never inherit the Owner's binding or scope.

## MainWindow and navigation constraints

- Remove all public/parameterless construction paths that can show the Dashboard without a valid application-owned session and launch authorization context. The MainWindow must require the validated in-memory context from the App/session coordinator.
- The context is a presentation gate, not a server-side security boundary. Do not copy permissions into trusted API claims or rely on local flags for API authorization.
- Use the single shared API client/session/token established by #225. Do not initialize a second IdentityAccess client, ClientInstanceId, Login panel or token store inside Persons or Dashboard.
- Clear authorization and scope projections when the session is logged out, revoked, expired, disabled or replaced. A fresh Login must fetch a fresh access context and fresh scope decision.
- The current menu catalog has no exact `RequiredPermissionKey` field. Do not infer a permission from display text, `OwnerDomain`, menu ID or source screenshot. Each action can be projected as available only after an explicit reviewed mapping to a known permission key and a real owner-module endpoint. Unmapped or not-yet-implemented actions remain unavailable.
- Hiding a menu item is only usability. Every protected route and data endpoint must independently re-evaluate IdentityAccess permission and Organization scope on the server.

## Synthetic Dashboard preview boundary

The current `MainWindow` seeds reception rows and dashboard statistics in memory. Those values are not real business records and must not be presented as live store data after authentication.

The implementation must remove synthetic data from the operational route or isolate it behind an unmistakable preview/demo mode that cannot be mistaken for an authenticated live Dashboard. Since data-owner APIs for many menu/widget areas do not yet exist, those areas must show a clear empty/not-yet-available state rather than invented counts, balances, repairs or invoices. Dashboard owns personal layout preferences only; it does not own sales, repairs, inventory or financial facts.

## Logout and stale authorization response

#225 owns the core session/token lifecycle and #226 owns startup routing. This package integrates their outcomes with Dashboard visibility:
- explicit Logout immediately closes/locks all business views and clears the session, permissions and scope projection;
- 401, expired lease, revoked session or credential-version mismatch locks/tears down the Dashboard and returns to Login;
- a permission revoke may leave a stale menu projection momentarily visible, but the next protected API request must be denied server-side; stale UI must not display cached sensitive data or permit writes;
- Organization assignment revoke/deactivation must affect the next scope-protected API request;
- access-context refresh failure never preserves a prior Allow as current authority.

## Tests

- A parameterless or unauthenticated MainWindow cannot be constructed/shown.
- Successful Login alone is not enough: without `dashboard.read`, no Dashboard shell appears.
- A bound Owner with a live normal session and `BoundOwnerFullAccess` opens the shell without a mutable `dashboard.read` grant or per-permission scope row.
- An ordinary session with a live explicit `dashboard.read` grant may open the shell only after relevant Organization scope is resolved.
- Owner binding `Unavailable`, mismatch, missing or duplicate binding never falls back to `super_admin`, username or Wizard receipt; the Owner's full authority cannot be changed through later-user management.
- The Owner may create/manage later accounts and increase, reduce or revoke their roles, permissions and Organization assignments; such operations cannot change the Owner principal.
- Missing/revoked/ambiguous Branch or Warehouse assignment blocks ordinary-user access; a bound Owner retains installation-wide scope if the resource itself remains valid and belongs to the installation. Warehouse access for ordinary users is never inferred from Branch assignment alone.
- Client-edited menu JSON, local permission flags, guessed permission keys or forged scope IDs cannot open a protected screen or return protected data.
- Menu actions without a reviewed permission mapping and a real endpoint remain unavailable.
- Synthetic seeded rows/statistics are absent from operational mode or are isolated and visibly labelled Preview; they are never presented as live business facts.
- Logout clears all application access projections, closes protected views and routes to Login.
- Session expiry, API 401, account disablement, credential version change or revoke cannot leave a usable Dashboard.
- Permission/scope changes are reflected on subsequent server requests; stale UI or response caches do not authorize a call.
- Fresh Login retrieves new permission and scope decisions; no previous session projection survives.
- WPF UI automation runs on Windows; API/contract/security integration tests use actual IdentityAccess and Organization authorities, not mocks as sole acceptance evidence.

## Dependencies and blockers

- PR #225 and #226 (Section 7 global Login/session and startup/no-reentry); both are currently Draft plans only.
- PR #228 (IdentityAccess principal, immutable `BoundOwnerFullAccess` and ordinary permission/scope context). The current Product Owner binding resolver remains Unavailable; ordinary per-permission scope storage/evaluation is also incomplete.
- PR #229 and Organization first-run/database/receipt chain #209–#216. Canonical Branch/Warehouse records and assignments are not yet accepted as production runtime evidence.
- The Owner policy is decided in #227: full present/future application authority from the immutable binding, not a mutable role/permission seed. No Owner `super_admin` or `dashboard.read` grant is needed or created.
- Real data-owner API endpoints for most Dashboard widgets are not yet available; this package only authorizes the shell and demonstrably implemented surfaces.

## Strict exclusions

No Login duplication, no authentication shortcut, no auto-login, no token persistence, no client-side authorization authority, no private module database access, no implicit ordinary-user permission or scope mapping, no mutable Owner role/grant or Owner revocation path, no fake operational data, no new DB/schema/migration/seed/grant, no feature-gate enablement, no G1, Runtime, LAN, production apply, release or Go-Live.

## Product Owner authority decision — 2026-12-15

The bound Owner has every present and future MD-Gsm application permission and full installation-wide application scope. Later users cannot take that authority away; the Owner can administer the permissions and Organization assignments of later users. A session ending does not revoke Owner identity or authority. This is separate from Windows, database and infrastructure control.

**Preparation-only:** this document does not modify WPF source, API clients, menu catalogs or tests.
