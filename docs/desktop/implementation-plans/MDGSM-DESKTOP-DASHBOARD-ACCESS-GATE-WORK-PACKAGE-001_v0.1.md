# Desktop Dashboard Authorization Gate — Work Package E v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Consumers:** Section 7 global session (#225) and startup router (#226), IdentityAccess access context (#228), Organization scope reader (#229), IdentityAccess user access APIs (#232), Organization assignment commands (#233)  
**Data owner:** Desktop owns only presentation/navigation; IdentityAccess and Organization remain security/data authorities  
**Status:** PREPARED — WPF runtime integration and UI tests remain outstanding

## Objective

Make the existing Desktop Dashboard shell reachable only through one ordinary IdentityAccess session and a current server-derived authorization context. The first-run Product Owner must be identified by the immutable server-side binding and receives full present/future application permissions and installation-wide application scope through `BoundOwnerFullAccess`; no mutable `dashboard.read` grant, role seed or assignment row is required. Ordinary users still require explicit permission and Organization scope. No local role, permission or owner flag may open the Dashboard. This package also integrates the Owner-facing user/access management UI with the IdentityAccess management APIs defined in #232; Desktop never authors or enforces permissions locally.

## Required startup hand-off

The implementation must compose the existing Section 7 lifecycle rather than add another Login:
1. #226 classifies setup state and routes a completed installation to the global Login window.
2. #225 authenticates with the existing IdentityAccess API and creates one in-memory session context; PasswordChange requires a new Login.
3. After Login, the Desktop requests the current session's access context from #228.
4. For a `BoundOwnerFullAccess` principal, it passes the typed IdentityAccess Owner capability and exact InstallationId to the Organization validation boundary from #229; for an ordinary principal it passes only exact IdentityAccess per-permission scope grants.
5. The Desktop opens `MainWindow` for the bound Owner only when the live normal session and `BoundOwnerFullAccess` result are verified and the installation resources are valid. For ordinary users, it requires explicit `dashboard.read` and current Organization scope.
6. If authentication is valid but Dashboard permission is Denied, show a non-business access-denied state with an available Logout action. If an authoritative dependency is Unavailable, remain in a blocked/retry state. Neither case may instantiate or reveal the business Dashboard.

The same current AccountId must be used end-to-end: the Login session, the IdentityAccess principal decision, Product Owner binding (where the principal is the installation Owner), and Organization assignment validation. No client-supplied identity can replace it.

## Dashboard entry conditions

For the initial installation-created Product Owner, the gate requires:
- a live normal IdentityAccess session with current account/credential/lease state;
- an authoritative `BoundOwnerFullAccess` decision matching the exact current AccountId and InstallationId;
- Organization confirmation that required resource identities are valid and belong to that InstallationId; Owner access is installation-wide and does not depend on mutable assignment rows or per-permission scope grants;
- no unresolved Owner-binding or required resource-integrity result.

The Owner receives every approved active non-bootstrap application permission whose canonical catalog entry has `ownerDefaultGrant=true`, after its runtime gate passes, and installation-wide `ALL` resource scope within the exact InstallationId. Newly approved and activated catalog permissions with that flag join automatically; proposed, inactive, hard-denied, unknown and `BOOTSTRAP_ONLY` entries remain excluded. Later users cannot remove/reduce Owner authority. The Owner can manage only grantable permissions and Organization assignments for later users under audit. `super_admin` is not used as a mutable substitute. The Owner does not receive Windows administrator, DBA, infrastructure or deployment-signing rights.

For later non-owner accounts, the same general rule applies: their own session, exact `dashboard.read` grant and relevant Organization assignment scope must be validated. Their access must never inherit the Owner's binding or scope.

## MainWindow and navigation constraints

- Remove all public/parameterless construction paths that can show the Dashboard without a valid application-owned session and launch authorization context. The MainWindow must require the validated in-memory context from the App/session coordinator.
- The context is a presentation gate, not a server-side security boundary. Do not copy permissions into trusted API claims or rely on local flags for API authorization.
- Use the single shared API client/session/token established by #225. Do not initialize a second IdentityAccess client, ClientInstanceId, Login panel or token store inside Persons or Dashboard.
- Clear authorization and scope projections when the session is logged out, revoked, expired, disabled or replaced. A fresh Login must fetch a fresh access context and fresh scope decision.
- The current menu catalog has no exact `RequiredPermissionKey` field. Do not infer a permission from display text, `OwnerDomain`, menu ID or source screenshot. Each action can be projected as available only after an explicit reviewed mapping to a known permission key and a real owner-module endpoint. Unmapped or not-yet-implemented actions remain unavailable.
- Hiding a menu item is only usability. Every protected route and data endpoint must independently re-evaluate IdentityAccess permission and Organization scope on the server.

## Owner user and access management UI

After the Owner Dashboard is authorized, the Desktop must expose an Owner-only account/access management workspace backed by PR #232 for accounts/roles/per-permission grants and PR #233 for Branch/Warehouse assignments. The UI is a consumer of server-authoritative APIs; it is not itself an authority source.

The bound Owner can create and view later user accounts, enable/disable eligible accounts, assign/revoke approved employee roles, grant/revoke account-specific permissions and per-permission scopes through #232 when its physical/API gates are available, change Branch/Warehouse assignments through #233, reset eligible non-owner credentials and revoke their sessions. The UI should display each user's effective server-resolved access so the Owner can see the result of changes.

The UI must visually and functionally separate the immutable Product Owner account from ordinary accounts. It must not expose any operation that disables/deletes the bound Owner, changes the bound AccountId, modifies the installation binding, transfers ownership, creates a second Owner or reduces Owner default permissions/scope.

Account, role and permission/scope commands are sent to IdentityAccess #232; Branch/Warehouse assignment commands are sent to Organization #233. Each uses the authenticated current session, reason and expected version where required. The server rechecks the exact bound Owner principal and performs audit. The Desktop never writes role/permission tables or Organization persistence. The UI must not simulate per-user grants by editing a shared role's permissions. If #232's account-specific grant/scope contract is not physically available yet, the corresponding UI action remains visibly unavailable, not approximated by a global role change.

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
- The Owner-only user/access management workspace is visible only after a live `BoundOwnerFullAccess` result; ordinary users cannot invoke its APIs or reach it through direct navigation.
- Successful Login alone is not enough: without `dashboard.read`, no Dashboard shell appears.
- A bound Owner with a live normal session and `BoundOwnerFullAccess` opens the shell without a mutable `dashboard.read` grant or per-permission scope row.
- An ordinary session with a live explicit `dashboard.read` grant may open the shell only after relevant Organization scope is resolved.
- Owner binding `Unavailable`, mismatch, missing or duplicate binding never falls back to `super_admin`, username or Wizard receipt; the Owner's full authority cannot be changed through later-user management.
- The Owner may create/manage later accounts and increase, reduce or revoke their roles and per-permission grants through #232, and change their Branch/Warehouse assignments through #233; none of these operations can change the Owner principal.
- Owner account/access UI calls use only authenticated IdentityAccess/Organization APIs; no direct persistence access or local permission editing is permitted.
- Changing a shared role must not be used to simulate changing one user's specific permission; per-account override/scope features remain unavailable until #232's separate IdentityAccess physical gate passes.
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
- PR #232 Owner-controlled account/role/permission/scope management API; it requires separate per-account grant/scope data design, WG-0/DBA migration reservation and explicit SQL authorization before physical implementation.
- PR #233 Organization Owner-managed Branch/Warehouse assignment commands; canonical assignment storage and #209–#216 physical/receipt gates must pass before implementation.
- The Owner policy is decided in #227: the approved active non-bootstrap `ownerDefaultGrant=true` catalog set after runtime gates pass, derived from the immutable binding, not a mutable role/permission seed. No Owner `super_admin` or `dashboard.read` grant is needed or created.
- Real data-owner API endpoints for most Dashboard widgets are not yet available; this package only authorizes the shell and demonstrably implemented surfaces.

## Strict exclusions

No Login duplication, no authentication shortcut, no auto-login, no token persistence, no client-side authorization authority, no private module database access, no implicit ordinary-user permission or scope mapping, no mutable Owner role/grant or Owner revocation path, no fake operational data, no new DB/schema/migration/seed/grant, no feature-gate enablement, no G1, Runtime, LAN, production apply, release or Go-Live.

## Product Owner authority decision — 2026-12-15

The bound Owner has every approved active non-bootstrap permission with `ownerDefaultGrant=true` after runtime gates pass, and full installation-wide application scope. Newly approved and activated entries with that flag join automatically. Later users cannot take that authority away; the Owner can administer the permissions and Organization assignments of later users. A session ending does not revoke Owner identity or authority. This is separate from Windows, database and infrastructure control.

**Preparation-only:** this document does not modify WPF source, API clients, menu catalogs or tests.
