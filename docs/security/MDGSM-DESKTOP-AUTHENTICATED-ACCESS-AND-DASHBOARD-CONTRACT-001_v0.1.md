# MD-Gsm Authenticated Access Context and Dashboard Entry Contract v0.1

**Document ID:** MDGSM-DESKTOP-AUTHENTICATED-ACCESS-AND-DASHBOARD-CONTRACT-001  
**Version / Date:** 0.1 / 2026-12-15  
**Status:** OWNER DECISION RECORDED — full, immutable Product Owner authority accepted on 2026-12-15; module-owner implementation acceptance, independent review and exact-head evidence remain required  
**Prerequisites:** Section 7 contracts and implementation work packages #222–#226; IdentityAccess contracts; Organization access-scope ownership  
**Scope:** Section 8 — ordinary Login, effective permissions and owner scope, protected Dashboard entry, logout/expiry and fresh Login

## 1. Purpose and non-duplication

Section 8 starts ordinary application use after the Section 7 completion barrier. It verifies that the person who entered the username and password receives a normal IdentityAccess session, that the server resolves the effective permissions and Organization-owned scope for that exact principal, and that Dashboard access is granted only when the required permission is currently effective.

This contract deliberately does not create a second Login implementation. The existing Section 7 split remains authoritative:
- #225 owns the Desktop-wide Login window, in-memory session context, PasswordChange/re-login, shared Persons API client and basic logout/session disposal.
- #226 owns startup routing, the Completed-to-Login hand-off, the no-Dashboard-before-Login invariant and Wizard no-reentry.
- Section 8 adds the authorization context and Organization scope needed between successful Login and access to Dashboard, plus tests proving permissions and scope survive neither logout nor expiry.

No copy of the Bootstrap/O-46 challenge, proof, journal, bootstrap token, service identity or pre-login authorization is carried into an ordinary session. A successful first-run ceremony is not an authenticated user session.

## 2. Verified baseline and open gaps

The source on `main` at the time of this contract shows:
1. `POST /api/v1/identity/login` and `IdentityAccessApiClient.LoginAsync` already exist. Login is feature-gated and returns an opaque access token, lease expiry and `MustChangePassword`.
2. The public IdentityAccess authorization contract exposes current-principal, exact live-permission and Product Owner authority decisions. The principal and permission evaluators are distinct, and the Product Owner result is a separate typed decision.
3. The current Product Owner authority adapter still returns `Unavailable` because the authoritative immutable installation binding is not implemented in the active runtime baseline.
4. `SessionAuthenticationMiddleware` validates opaque token digests and live account/session/credential-version state for the protected route families currently registered. Any new access-context API must be explicitly placed behind equivalent authentication middleware.
5. The Desktop `MainWindow` currently has a public parameterless constructor and initializes synthetic reception/dashboard preview rows. It is not an authenticated or operational Dashboard.
6. The current Persons workspace owns a private token and Login panel. #225 is already tasked with replacing that duplicate flow with the shared application session.

These are implementation gaps, not accepted behavior. This document does not claim that ordinary Login, owner binding, access-scope resolution or an operational Dashboard is complete.

## 3. Ordinary session boundary

A normal session is established only by IdentityAccess after a valid username/password request using the existing Login API. The Desktop must:
- use the existing Login request contract and one UUIDv7 ClientInstanceId for the process;
- accept only a complete response with a non-empty opaque token and a future lease expiry;
- retain the token only in process memory;
- clear password input on success, failure and cancellation;
- execute the existing mandatory password-change flow where required, discard the invalidated token, and require a fresh successful Login;
- never reuse a Bootstrap challenge, receipt, proof, Windows service identity or bootstrap-only authority as a normal session;
- never persist or log a password, token, recovery code or private authorization material.

The server remains authoritative for session validity. A Desktop session object is a transport capability for API calls, not proof that a permission or scope is allowed.

## 4. Authoritative access context

### 4.1 IdentityAccess facts

For the currently authenticated request, IdentityAccess is the only owner of AccountId, session identity, credential version, role memberships, permission grants and Product Owner binding.

A versioned, read-only Host/API access-context response is needed for Desktop projection. Its implementation may compose:
- the authenticated principal resolved from the server-validated request context;
- exact, current permission decisions for the versioned set of Desktop capabilities;
- the separately resolved Product Owner binding status for the current AccountId/session;
- Organization-supplied effective scope references, once the Organization owner contract is available.

The response must not accept caller-supplied AccountId, role, owner flag, permission list, branch, warehouse, scope or assignment as authority. It must not return password material, bearer tokens, private persistence data or another user's grants. For the verified bound Owner only, IdentityAccess resolves the catalog-defined owner-default permission set and installation-wide scope from the immutable binding; this is not stored as a mutable self-grant. The access-context endpoint itself must require the same live session validation as all protected routes; missing, expired, revoked or version-mismatched sessions return 401, and unavailable authoritative dependencies fail closed.

The exact route and DTO version are to be fixed in the IdentityAccess/Host-owned implementation PR after checking current route composition and contract conventions. Owner-controlled account/role/permission/scope operations are a separate IdentityAccess command boundary in #232, not an interactive client-side permission edit. This document does not pre-authorize an unreviewed route or new database schema.

### 4.2 Permission semantics

Permission keys remain exact and case-sensitive. For ordinary principals, no permission is inferred from username, display name, email, role label alone, hidden menu state or client input. The verified bound Owner is the explicit catalog-defined exception: its owner-default permissions are resolved from the immutable server binding, never from a role label or client input.

At minimum:
- `dashboard.read` is required before the application may show the business Dashboard shell.
- Each Dashboard widget, report, search, print, export or action must separately enforce the permissions of its underlying data and operation at the server endpoint.
- `dashboard.configure.self` applies only to the user's own permitted layout preferences.
- `dashboard.assign` is a distinct grant; it is not implied by being able to open Dashboard.
- A positive UI projection is advisory only. Every protected API request re-evaluates the current live permission and resource scope.

For ordinary principals, an unknown permission, absent grant, stale or incomplete metadata, policy failure, disabled account, revoked session or authorization-store failure never becomes Allow. For the bound Owner, only approved catalog entries with `ownerDefaultGrant=true` are default-allowed after their runtime gates pass; bootstrap-only and hard-denied actions remain denied. Session/account validity and resolver availability remain mandatory for everyone. Unauthenticated/expired state maps to 401; an authenticated principal without the exact grant maps to 403; authoritative dependency outage maps to a safe fail-closed unavailable response.

### 4.3 Immutable Product Owner full application authority

The immutable Product Owner binding is the highest application-level authority for this installation. It is not a removable employee role and is resolved only when the current authenticated AccountId exactly matches the single server-verified InstallationId-to-AccountId binding.

The canonical permission catalog already records `ownerDefaultGrantForDefinedActivePermissions=true`. The bound Owner automatically receives every approved non-bootstrap application permission whose catalog entry has `ownerDefaultGrant=true`. The current catalog contains 62 approved base permission definitions and the approved `audit.read` extension; a separate Bootstrap-only permission is excluded. The catalog currently records `runtimeAuthorization=false` and the permission definitions are not runtime eligible, so this is an accepted policy, not a claim that the grants are already active in production. Newly approved and activated application permissions join the Owner's default set automatically. Unknown, proposed, inactive, hard-denied and `BOOTSTRAP_ONLY` entries are never granted to an ordinary session.

The owner authority key `super_admin` is a policy identifier, not a mutable employee role. Membership in a `super_admin` role, username, email, display name, Wizard receipt or client flag cannot create Owner authority. The Owner receives installation-wide `ALL` resource scope for its application permissions; `ALL` is limited to resources belonging to this InstallationId, not other installations or infrastructure.

The Owner may create and manage every subsequent non-owner application account, role membership, permission grant and permission scope using only approved grantable permission-catalog entries and valid installation-owned resources. The Owner may enable/disable eligible later accounts, reset eligible non-owner credentials and revoke their sessions, under server-side controls and append-only audit. `BOOTSTRAP_ONLY`, hard-denied, unknown, proposed and inactive permissions cannot be granted by this user-management path. No ordinary administrator, account command or other user may disable/delete the bound Owner, remove its owner-default permissions, narrow its installation-wide scope, transfer the binding or replace its AccountId. The Owner cannot create a second Owner or confer the immutable Owner binding on another account.

The Owner may change its own password/profile through approved self-service paths while preserving the same bound AccountId. Logout, credential-version change, session expiry, lockout and revocation may invalidate a session but do not modify permanent Owner authority. A fresh ordinary Login is always required to establish a new session.

Full application permissions do not bypass finalized-document immutability, append-only audit/WORM evidence, hard-deny rules, approved transaction invariants or required controls. They do not grant database ownership/credentials, server or Windows administrator identity, service identity or private cryptographic key custody.
## 5. Organization-owned effective access scope

Organization owns Branch, Warehouse, membership and account-to-Branch/account-to-Warehouse assignment facts. IdentityAccess owns the authenticated AccountId, ordinary permission grants and the Product Owner binding. The effective access decision is composed at the server boundary.

For the immutable bound Owner:
- the application permission scope is `ALL` within the same InstallationId for every approved owner-default permission after its runtime gates pass;
- the Owner can reach all business/resource data that belongs to this one installation; this is not cross-installation or server/infrastructure authority;
- Organization still validates canonical resource existence, active state, owning installation and resource invariants. Owner authority does not create resources or authorize a different installation;
- the initial Owner Branch and default-Warehouse assignments remain part of the accepted first-run receipt and must be created/verified by Section 7; ordinary user/assignment administration cannot revoke, replace or narrow the Owner's bound authority or initial Owner assignments;
- the current topology remains exactly one active Branch and one default logical Warehouse. No additional branch or warehouse is created by this decision.

For ordinary non-owner principals, the effective access decision is the intersection of an exact live IdentityAccess permission and a current Organization-owned scope/assignment. A Branch grant/assignment does not imply access to every Warehouse unless an accepted Organization contract says so. Branch and Warehouse scopes remain independently validated.

Rules:
- only Organization's public versioned Contracts may supply canonical Branch/Warehouse and assignment facts;
- no direct query from IdentityAccess or Desktop into Organization private tables;
- no client-supplied scope ID, cached historical assignment or stale token claim is proof;
- Owner's installation-wide scope is resolved only from the verified immutable binding, not a `super_admin` role, username, email or Wizard receipt;
- for non-owner users, missing/unavailable/ambiguous/inactive/revoked assignment cannot fall back to `ALL`;
- Owner authority does not override resource validity, data ownership, hard-deny controls, finalized-document immutability or append-only audit/WORM evidence;
- unavailable or contradictory binding, Organization authority or installation identity fails closed.

The current scope evidence and first-run physical receipt work are still in Draft dependencies #209–#216. Until the Organization canonical reader and public contract exist and pass their gates, Section 8 cannot claim effective resource scope or Owner installation-wide data access has been implemented.
## 6. Dashboard entry and data integrity

A business Dashboard shell can be constructed only from a valid authenticated session and fresh server-derived authorization: immutable `BoundOwnerFullAccess` for the Product Owner, or an explicit `dashboard.read` grant plus required scope for an ordinary account. A parameterless public MainWindow path is not acceptable.

The menu and visible widget set should be projected from current effective capabilities for usability, but this projection is not a security boundary. Opening a hidden route, calling an API directly, changing a local menu JSON file or replaying an old response must not bypass server authorization.

The current Dashboard contains synthetic preview rows and statistics. These values must not be presented as real operational facts. The Section 8 implementation must either remove them from the operational route or keep them explicitly segregated and visibly identified as preview/demo content. Until a data-owner API exists for a widget, it must show an unavailable/empty state rather than invented business data. Dashboard owns layout preferences only; business facts remain with their source modules.

## 7. Logout, lease expiry and re-entry

On explicit Logout:
1. call the existing IdentityAccess logout operation for the exact current token/session;
2. clear the token, principal projection, permissions and Organization scope from memory regardless of network outcome;
3. close or lock all business views and return to normal Login; do not claim remote revocation unless the API confirms it.

On lease expiry, heartbeat failure, 401, revoked session or credential-version mismatch:
- immediately stop protected operations and hide/lock Dashboard data;
- discard the expired access context;
- require a fresh username/password Login;
- after successful re-login, fetch a new access context and new Organization scope; never reuse old permissions or scope.

A permission revoke or assignment change must affect the next protected API request, even if a stale Desktop menu remains visible. Orderly application close attempts server logout and always discards local secrets. A new process never auto-logs in.

## 8. Required work-package split and dependency order

### PR A — IdentityAccess authenticated access context and Owner default authority
Publish the read-only, session-bound access context. Resolve the bound Owner's full approved non-bootstrap catalog permission set and installation-wide scope from the immutable binding after the respective runtime gates pass; keep ordinary principals on explicit permission/scope grants. Expose a separately typed Owner decision and protect the endpoint with ordinary session middleware. Do not query Organization private data.

### PR B — Organization Owner scope reader
Publish the read-only Branch/Warehouse validation contract and backed reader. For the bound Owner, validate installation containment/resource integrity while preserving full installation-wide Owner access independently of mutable assignment rows; for ordinary accounts, validate exact account assignments and scope grants. This work cannot bypass #209–#216 or use synthetic/test-only scope as production evidence.

### PR C — Owner-controlled user access administration (#232)
Implement IdentityAccess-owned commands/endpoints for the bound Owner to create/manage later users and change their role memberships, per-account permission overrides and scopes. Reject all ordinary attempts to alter, disable, delete or reduce the bound Owner. Audit every non-owner access change. Never allow a second Owner or transfer. New per-account grant/scope persistence requires its own data design, WG-0/DBA registration, migration reservation and explicit SQL authorization; no such physical change is authorized by this Section 8 preparation contract.

### PR D — Organization Owner-managed user assignment commands (#233)
Implement Organization-owned commands for the bound Owner to create, change and revoke Branch/Warehouse assignments for every later non-owner account. Keep these writes within Organization; the Owner's initial assignment evidence remains protected. The read-only scope reader in #229 remains separate, and all assignment commands use the typed IdentityAccess Owner authority, current target AccountId, reason, idempotency, expected version and immutable audit.

### PR E — Desktop Dashboard authorization and Owner access-management UI (#230)
Consume the shared session established by #225, the IdentityAccess access context and Organization scope. For a bound Owner, require a valid session and `BoundOwnerFullAccess` plus installation containment; no mutable `dashboard.read` grant or per-permission scope row is required. For non-owners require explicit `dashboard.read` and scope. Integrate #232 for account/role/per-permission grants and #233 for Branch/Warehouse assignments. Prevent unauthorized MainWindow construction/navigation, project permissions for usability, and remove or segregate synthetic preview values from the operational Dashboard.

### PR F — End-to-end permission/scope/session proof (#231)
Add integration and Windows UI tests for Owner automatic full application access, non-owner permission/scope allow/deny, Owner management of later users, Branch/Warehouse assignment changes, Dashboard entry, Logout, lease expiry and fresh Login. Extend #225/#226 evidence rather than duplicating their basic Login/startup responsibilities.

All packages are preparation proposals until their exact code heads pass tests, independent review and Product Owner acceptance. The Owner policy is recorded in binding successor v0.3 and is not an unresolved role/grant-mapping question. The execution order is #228 → #229 → #232 → #233 → #230 → #231 after the Section 7 #225/#226 prerequisites and required data-owner gates.

## 9. Acceptance matrix

| Scenario | Required result |
|---|---|
| Correct username/password; enabled account; normal session created | IdentityAccess returns valid opaque token/lease; bootstrap state is not reused |
| Invalid credentials, disabled/locked account, capacity rejection, rate limiting or API outage | Safe error; no Dashboard |
| MustChangePassword | Only password change permitted; discard old token; fresh Login required |
| Authenticated non-owner session without `dashboard.read` | 403/blocked business shell; no Dashboard |
| Bound Owner with authoritative binding and active session | Automatically receives all approved non-bootstrap application permissions and installation-wide ALL scope after runtime gates pass, including `dashboard.read` |
| New approved permission added to the catalog | Automatically included in bound Owner default permission set after activation; not granted to other users unless explicitly assigned |
| Ordinary user attempts to change Owner roles, permissions, scope or account state | Rejected; immutable Owner authority and exact AccountId preserved |
| Bound Owner manages a later user | May create/manage the account and change that user's roles, permissions, scopes and eligible session/account state; audit every change |
| Attempt to create a second Owner or transfer the immutable binding | Rejected |
| Bound Owner requests a Bootstrap-only or hard-denied operation | Denied; no ordinary session receives bootstrap authority |
| Current exact `dashboard.read` grant | Dashboard shell may open; widget APIs still enforce their own permission and scope |
| Product Owner binding matches current AccountId/session | Every approved active non-bootstrap catalog permission with `ownerDefaultGrant=true` is effective after its runtime gate passes; installation-wide `ALL` scope applies within the exact InstallationId and cannot be reduced by another user |
| Product Owner binding missing, mismatched or unavailable | Owner authority is unavailable and access is blocked; no role-name fallback |
| Bound Product Owner has valid installation binding | All application resources within the installation are in scope; later-user assignment changes cannot reduce Owner access |
| Ordinary user's assignment missing, inactive, revoked, ambiguous or Organization unavailable | Affected access fails closed; no `all` fallback |
| Permission revoked after Login | Next API request denied even if Desktop menu projection is stale |
| Assignment revoked or resource moved | Next protected request uses current Organization evidence and is denied where no longer assigned |
| Explicit Logout | Server revocation attempted; local token/context cleared; Login shown |
| Lease expiry, heartbeat failure, 401 or credential-version mismatch | Business views locked; Login required |
| Fresh Login after Logout/expiry | New session and new access context/scope fetched; old state never reused |
| Application restart | No auto-login; Completed routes to normal Login through #226 |
| Dashboard widget has no real owner API yet | Empty/unavailable or clearly isolated preview; no synthetic operational facts |

## 10. Explicit exclusions and gates

No additional Wizard inputs/pages; no changes to the accepted first-run resource set; no Bootstrap-to-normal-session conversion; no persistent token/session cache; no inference of Owner from an employee `super_admin` role; no second Owner or binding transfer; no new DB/table/SQL/DDL/migration or production grant changes; no Organization private-table access from IdentityAccess/Desktop; no fabricated Dashboard facts; no feature-gate enablement; no G1, Runtime, LAN, production apply, release or Go-Live authorization.

HTTP Login remains disabled by default until the existing deployment and security gates, configuration/key custody, TLS and owner acceptance are separately satisfied.

**Owner policy:** Product Owner full approved application permission, installation-wide scope and management of all later user access are accepted by the Product Owner decision dated 2026-12-15 and formalized in `MDG-IDENTITYACCESS-PRODUCT-OWNER-PRINCIPAL-BINDING-001 v0.3`.

## 11. Product Owner decision recorded — 2026-12-15

The uniquely bound Owner receives every approved active non-bootstrap application permission whose canonical catalog entry has `ownerDefaultGrant=true`, after its required runtime gates pass, and receives `ALL` resource scope within the exact InstallationId. Newly approved and activated catalog permissions with that flag join the Owner default set automatically; unknown, proposed, inactive, hard-denied and `BOOTSTRAP_ONLY` entries remain excluded. This authority cannot be revoked, reduced, disabled, deleted, replaced or transferred by any later user or ordinary role/permission/assignment change. The Owner can increase, reduce and revoke grantable permissions and Organization assignments of every later user, while preserving hard-deny rules and immutable business/audit invariants. This is a dedicated immutable IdentityAccess authority decision, not a mutable role grant. Session expiry/logout still closes only the current authenticated session. Operating-system, database-administrator, infrastructure, deployment-signing and private-key custody privileges remain outside the application authority boundary.

**END — MDGSM-DESKTOP-AUTHENTICATED-ACCESS-AND-DASHBOARD-CONTRACT-001 v0.1**
