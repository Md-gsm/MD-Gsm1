# MD-Gsm Authenticated Access Context and Dashboard Entry Contract v0.1

**Document ID:** MDGSM-DESKTOP-AUTHENTICATED-ACCESS-AND-DASHBOARD-CONTRACT-001  
**Version / Date:** 0.1 / 2026-12-15  
**Status:** IMPLEMENTATION PROPOSAL — Product Owner decision, module-owner acceptance, independent review and exact-head evidence remain required  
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

The response must not accept caller-supplied AccountId, role, owner flag, permission list, branch, warehouse, scope or assignment as authority. It must not return password material, bearer tokens, private persistence data or another user's grants. The access-context endpoint itself must require the same live session validation as all protected routes; missing, expired, revoked or version-mismatched sessions return 401, and unavailable authoritative dependencies fail closed.

The exact route and DTO version are to be fixed in the IdentityAccess/Host-owned implementation PR after checking current route composition and contract conventions. This document does not pre-authorize an unreviewed route or new database schema.

### 4.2 Permission semantics

Permission keys remain exact and case-sensitive. No permission is inferred from username, display name, email, Product Owner status, Windows administrator status, role label alone, hidden menu state or client input.

At minimum:
- `dashboard.read` is required before the application may show the business Dashboard shell.
- Each Dashboard widget, report, search, print, export or action must separately enforce the permissions of its underlying data and operation at the server endpoint.
- `dashboard.configure.self` applies only to the user's own permitted layout preferences.
- `dashboard.assign` is a distinct grant; it is not implied by being able to open Dashboard.
- A positive UI projection is advisory only. Every protected API request re-evaluates the current live permission and resource scope.

Unknown permission, absent grant, stale or incomplete metadata, policy failure, disabled account, revoked session or authorization-store failure never becomes Allow. Unauthenticated/expired state maps to 401; an authenticated principal without the exact grant maps to 403; authoritative dependency outage maps to a safe fail-closed unavailable response.

### 4.3 Product Owner is not a role or blanket permission

The immutable Product Owner installation binding is a distinct identity fact, not a role and not a universal grant. It must resolve to the AccountId and session authenticated by the current request.

The application must not:
- equate Product Owner with `super_admin`;
- add or infer all permissions, `all` scope, System Manager, database, ledger or audit-administration privileges;
- use username, email, display name, bootstrap receipt or client claim as a replacement for the protected server-side binding;
- treat an unavailable binding as a positive Owner result.

The initial Product Owner must receive only the explicit role/permission grants and Organization assignments that have been accepted and established by the respective owners. The current permission matrix does not define an `owner` role, and the current binding contract expressly separates owner identity from role grants. The default role/grant mapping for the installation-created Owner therefore remains an explicit Product Owner decision; no code or seed may invent it. Until that mapping is approved and effective, the Owner receives no assumed Dashboard grant.

## 5. Organization-owned effective access scope

Organization owns Branch, Warehouse, membership and account-to-Branch/account-to-Warehouse assignment facts. IdentityAccess owns permission grants. The effective access decision is the intersection of:
1. a live IdentityAccess principal and exact permission grant; and
2. a current, authoritative Organization context proving the relevant resource and active assignment.

For the initial single-branch installation, the Organization-owned scope is expected to identify the one active initial Branch and the single default logical Warehouse assigned to the exact Owner AccountId. This is a reference to the existing first-run resources, not authority to create duplicates or a second scope model.

Rules:
- only Organization's public versioned Contracts may supply Branch/Warehouse and assignment facts;
- no direct query from IdentityAccess or Desktop into Organization private tables;
- no client-supplied scope ID, cached historical assignment or stale token claim is proof;
- Branch access does not imply Warehouse access unless Organization's accepted contract says so;
- a Product Owner binding does not bypass permission checks or manufacture Organization assignments;
- no missing/unavailable/ambiguous/inactive/revoked assignment may fall back to `all`;
- unknown or unavailable Organization scope blocks the affected Dashboard data and privileged action.

The current scope evidence and first-run physical receipt work are still in Draft dependencies #209–#216. Until the Organization canonical reader and public contract exist and pass their gates, Section 8 cannot claim effective Branch/Warehouse scope has been implemented.

## 6. Dashboard entry and data integrity

A business Dashboard shell can be constructed only from a valid authenticated session and a fresh authorization result allowing `dashboard.read`. A parameterless public MainWindow path is not acceptable.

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

### PR A — IdentityAccess authenticated access context
Publish the read-only, session-bound access-context response using existing IdentityAccess principal and live-permission contracts; expose only the accepted application permission decisions and separately typed Product Owner status. Protect the endpoint with ordinary session middleware. Do not query Organization private data or invent an Owner grant.

### PR B — Organization Owner scope reader
Publish the read-only effective Branch/Warehouse scope contract and backed reader for the exact current AccountId, backed by authoritative initial resource and assignment records. This work cannot bypass #209–#216 or use synthetic/test-only scope as production evidence.

### PR C — Desktop Dashboard authorization gate
Consume the shared session established by #225 and the access context from PR A plus Organization scope from PR B. Require `dashboard.read`, prevent unauthorized MainWindow construction/navigation, apply permission projection to menu/widget affordances, and remove or segregate synthetic preview values from the operational Dashboard.

### PR D — End-to-end permission/scope/session proof
Add integration and Windows UI tests for permission allow/deny, Owner binding separation, Branch/Warehouse mismatch and revocation, Dashboard entry, Logout, lease expiry and fresh Login/access-context retrieval. Extend #225/#226 evidence rather than duplicating their basic Login/startup responsibilities.

All packages are preparation proposals until their exact code heads pass tests, independent review and Product Owner acceptance.

## 9. Acceptance matrix

| Scenario | Required result |
|---|---|
| Correct username/password; enabled account; normal session created | IdentityAccess returns valid opaque token/lease; bootstrap state is not reused |
| Invalid credentials, disabled/locked account, capacity rejection, rate limiting or API outage | Safe error; no Dashboard |
| MustChangePassword | Only password change permitted; discard old token; fresh Login required |
| Authenticated session without `dashboard.read` | 403/blocked business shell; no Dashboard |
| Current exact `dashboard.read` grant | Dashboard shell may open; widget APIs still enforce their own permission and scope |
| Product Owner binding matches current AccountId/session | Owner identity is recognized separately; no extra role or blanket scope is inferred |
| Product Owner binding missing, mismatched or unavailable | Owner-specific access denied/unavailable; no role-name fallback |
| Branch/Warehouse assignment active and matches owner-owned resources | Only that Organization scope may be used |
| Assignment missing, inactive, revoked, ambiguous or Organization unavailable | Affected access fails closed; no `all` fallback |
| Permission revoked after Login | Next API request denied even if Desktop menu projection is stale |
| Assignment revoked or resource moved | Next protected request uses current Organization evidence and is denied where no longer assigned |
| Explicit Logout | Server revocation attempted; local token/context cleared; Login shown |
| Lease expiry, heartbeat failure, 401 or credential-version mismatch | Business views locked; Login required |
| Fresh Login after Logout/expiry | New session and new access context/scope fetched; old state never reused |
| Application restart | No auto-login; Completed routes to normal Login through #226 |
| Dashboard widget has no real owner API yet | Empty/unavailable or clearly isolated preview; no synthetic operational facts |

## 10. Explicit exclusions and gates

No additional Wizard inputs/pages; no changes to the accepted first-run resource set; no Bootstrap-to-normal-session conversion; no persistent token/session cache; no new DB/table/SQL/DDL/migration or grants/seed; no Organization private-table access from IdentityAccess/Desktop; no automatic `super_admin` or `all` assignment; no fabricated Dashboard facts; no feature-gate enablement; no G1, Runtime, LAN, production apply, release or Go-Live authorization.

HTTP Login remains disabled by default until the existing deployment and security gates, configuration/key custody, TLS and owner acceptance are separately satisfied.

**END — MDGSM-DESKTOP-AUTHENTICATED-ACCESS-AND-DASHBOARD-CONTRACT-001 v0.1**
