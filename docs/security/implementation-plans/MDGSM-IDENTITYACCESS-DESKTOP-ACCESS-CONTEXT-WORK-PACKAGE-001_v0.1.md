# IdentityAccess Desktop Access Context — Work Package A v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Data owner:** IdentityAccess  
**Host boundary:** API composition / versioned response contract  
**Status:** PREPARED — Owner authority decision accepted; endpoint and runtime implementation remain outstanding

## Objective

Expose a read-only, session-bound projection of the current IdentityAccess principal and exact effective permission decisions for the Desktop application. The response is for the current authenticated session only. It must not become a client-supplied authorization token or replace server-side checks on subsequent API requests.

## Existing contracts to reuse

- `IIdentityAccessAuthorizationContract.ResolveCurrentPrincipalAsync`
- `IIdentityAccessAuthorizationContract.EvaluateCurrentPermissionAsync`
- `IIdentityAccessAuthorizationContract.ResolveCurrentProductOwnerAuthorityAsync`
- Existing session claims/accessor created only after `SessionAuthenticationMiddleware` resolves the opaque token digest against PostgreSQL.
- Existing IdentityAccess `PermissionCatalog` and approved permission matrix.

No new account, session, role, permission or owner-binding persistence is introduced by this work package.

## Verified scope-grant implementation gap

The current physical IdentityAccess baseline does not yet implement the scope contract described by the policy documents: migration `0003_identityaccess_core.sql` defines `identity.role_permissions` as a role/permission pair without `scope_kind` or `scope_id`; the current public `PermissionDecision` reports Allowed/Denied/Unavailable but no effective scope grant. The permission evaluator is therefore evidence of an exact live permission grant only, not proof of per-permission Branch/Warehouse scope.

For ordinary non-owner accounts, scope must not be manufactured from a role label, client selector or fallback `all`; IdentityAccess must expose explicit per-permission grants and Organization must validate each referenced Branch/Warehouse through its authoritative current assignment records. This per-permission physical scope gap remains a blocker for ordinary-user scoped access and requires separate IdentityAccess data design and migration gates. The Product Owner is the explicit exception: a verified immutable `BoundOwnerFullAccess` decision supplies all application permissions and installation-wide application scope without mutable role/scope grants or assignment rows. This is not a caller-supplied `all` grant and cannot be revoked by later users.

## Proposed read-only API shape

Subject to current Host/API route conventions, implement a versioned protected read endpoint such as:

`GET /api/v1/identity/access-context`

The endpoint:
1. Requires an ordinary, live Bearer session; it is not callable with Bootstrap/O-46 challenge material or the Wizard's local proof.
2. Resolves the principal exclusively from the validated server-side request accessor.
3. Evaluates a fixed, versioned allow-list of Desktop-relevant exact permission keys through IdentityAccess's public authorization contract. It must not build permission names from client input.
4. Resolves Product Owner authority separately and returns the typed `BoundOwnerFullAccess`, `NotOwner` or `Unavailable` outcome. It must never derive Owner status from role, username, email, display name or client claim.
5. Returns a small DTO with contract version, non-secret principal identity, the list of explicitly allowed permission keys (and/or typed per-key decisions), and the independent Product Owner decision.
6. Does not return raw bearer token, credential data, role-management internals, private DB entities, or scope values owned by Organization.

A denied permission is an ordinary negative decision, not an outage. A permission evaluator or principal resolution result of `Unavailable` must be preserved as unavailable and must never be serialized as Allow. The endpoint may return a safe service-unavailable result when principal or permission evaluation is unavailable. Product Owner binding unavailability must remain separately visible and blocks Owner access; it must not be converted into Owner authority or `super_admin`. For `BoundOwnerFullAccess`, Dashboard and all application capabilities are allowed without a mutable `dashboard.read` grant. The `dashboard.read` decision remains authoritative for ordinary accounts.

## Authentication and authorization protections

- Add the exact endpoint path to the API's authenticated route family in `SessionAuthenticationMiddleware`, or use an equivalent already-reviewed authenticated endpoint policy. A new endpoint must not remain outside the middleware simply because it is read-only.
- Require the token to be opaque, present and live; the existing middleware's PostgreSQL token-digest, account-enabled, credential-version, revoke and lease checks remain authoritative.
- Do not accept AccountId, SessionId, role, permission, scope, Owner flag or identity fields from query, body or headers.
- Access-context refresh itself counts as user activity according to the current session policy; a background heartbeat must remain distinct and must not extend user activity by itself.
- Do not cache an Allow result across permission revoke, account disablement, credential version change or session revocation. Desktop may cache only a short-lived display projection within the active session; protected APIs re-evaluate on every call.
- Return only generic 401/403/503 outcomes and no account enumeration, grant-source details, secrets or exception text.

## Fixed permission projection

The server should evaluate only a versioned, explicit allow-list needed by the current Desktop shell and implemented feature surfaces. At minimum include:
- `dashboard.read`
- `dashboard.configure.self`
- `dashboard.assign`
- the approved report and module permissions consumed by actually exposed Desktop routes, only where their exact owner-module endpoint exists.

Unknown permission keys remain denied. Do not expose a caller-controlled `permissionKey` parameter as a generic permission oracle. Do not treat a permission in this DTO as permission to read data later; each data route must call the authoritative IdentityAccess authorization contract again.

## Product Owner semantics

The Product Owner decision is a distinct immutable IdentityAccess authority result, not a mutable role or permission grant. The public contract must distinguish:
- `BoundOwnerFullAccess`: current validated session AccountId exactly matches the one immutable Product Owner AccountId bound to the current InstallationId;
- `NotOwner`: a valid current principal does not match the binding;
- `Unavailable`: binding is missing, corrupt, contradictory, unreadable or cannot be securely resolved.

For `BoundOwnerFullAccess`, IdentityAccess resolves every approved active non-bootstrap application permission whose canonical catalog entry has `ownerDefaultGrant=true`, after each permission's required runtime gate passes. This includes application surfaces such as Dashboard and eligible business modules, user/account management, role/permission administration and Organization access-management capabilities only where their catalog entry and runtime gate permit them. Newly approved and activated catalog entries with `ownerDefaultGrant=true` join automatically. Unknown, proposed, inactive, hard-denied and `BOOTSTRAP_ONLY` entries remain excluded. No mutable role, grant list, explicit `dashboard.read` grant or per-permission scope row is required for the bound Owner. The current catalog marks `runtimeAuthorization=false` and definitions are not runtime-eligible, so this is an accepted policy, not evidence that these capabilities are active in the runtime.

The Owner can create and administer all later accounts and may grant, change, limit or revoke their grantable roles, permissions and Organization assignments through supported audited module commands. The management API cannot grant `BOOTSTRAP_ONLY`, hard-denied, unknown, proposed or inactive permission entries, cannot create a second Owner, and cannot edit immutable finalized business documents or append-only audit evidence. Commands must reject attempts to disable/delete/demote/replace the bound Owner, rewrite or transfer the binding, or reduce the Owner's owner-default permission set or installation-wide scope. Ordinary account status and grant management remains fully manageable by the Owner.

The authority automatically covers permission keys and application modules added in the future; it must not depend on enumerating a static grant list or seeding a mutable `super_admin` role. It does not grant Windows administrator, PostgreSQL/DBA, deployment-signing, infrastructure or private-key custody rights.

Logout, lease expiry, credential rotation and security-driven session revocation may terminate the current Owner session. They do not revoke the binding or Owner authority. The same AccountId regains the same full application authority after fresh username/password authentication.

The current adapter returns `Unavailable` because immutable installation binding resolution is still not implemented in the active runtime baseline. Keep the result Unavailable until the authoritative resolver and independent security review are complete; never infer Owner from username, email, display name, role or client claim.



## Required per-permission scope-grant extension

The access-context work is not complete for ordinary accounts when it returns only a Boolean permission list. IdentityAccess owns the grant scope associated with each exact permission. This work package must define and expose a typed, live effective-scope result for each requested, fixed permission key, using the accepted policy vocabulary `self`, `assigned`, `branch:<id>`, `warehouse:<id>` and explicit `all`. Scope is independent per permission; only explicit grants for the same key may be unioned. No inheritance, wildcard, role-name inference or expansion from a different permission is allowed. The bound Owner is not processed through this mutable grant mechanism: `BoundOwnerFullAccess` has installation-wide application scope by immutable authority.

The public source contract for ordinary accounts must distinguish at least: permission denied; permission allowed with its explicit scope grants; and unavailable scope evidence. It must not treat a Boolean `Allowed` from today's `PermissionDecision` as proof that an `all` scope exists. Owner's installation-wide scope comes only from the separate immutable binding resolver, never from a role-permission row. The current schema has only the role/permission pair in `identity.role_permissions`; no scope columns/relations or runtime scope evaluator are present on `main`. Consequently, physical implementation requires a separately reviewed IdentityAccess-owned data design, WG-0/DBA custody and migration-slot authorization, module/security acceptance and exact-head PostgreSQL evidence. This plan reserves no migration and authorizes no SQL. Until those gates pass, scoped authorization must remain unavailable for any route that depends on it.

The Organization package may validate the IDs in these IdentityAccess scope grants against authoritative Branch/Warehouse existence and assignment; it may not create, broaden or reinterpret the grant. The API response can expose opaque scope references only for the current authenticated principal and exact permission. It must not expose another account's grants or arbitrary policy data.

## Tests

- Anonymous request, missing token, malformed token, expired/revoked session and credential-version mismatch return 401.
- Active ordinary session receives a principal context resolved from server claims; altered client AccountId/role/Owner fields have no effect.
- BoundOwnerFullAccess receives all approved active non-bootstrap catalog permissions with `ownerDefaultGrant=true` after their runtime gates pass, without a mutable `dashboard.read` grant; ordinary session with `dashboard.read` receives Allow and absent grant remains Denied.
- Permission revoke and account access changes for ordinary users are observed on the next protected API request; supported administration cannot disable/delete/demote/replace the bound Owner. Session revoke still terminates only the current session.
- Unknown/unapproved permission key cannot be requested dynamically.
- Principal/permission store outage returns Unavailable/503, never Allow.
- Product Owner binding BoundOwnerFullAccess/NotOwner/Unavailable is kept distinct from role grants; BoundOwnerFullAccess grants only approved active non-bootstrap catalog entries with `ownerDefaultGrant=true` after runtime gates pass; Unavailable never falls back to role or username.
- Response serialization contains no access token, password, recovery code, private persistence record or arbitrary role/grant dump.
- The endpoint is proven to be behind session middleware with API + disposable PostgreSQL integration tests.

## Dependencies and limitations

- Parent contract #227.
- Session context and app-wide Login lifecycle from #225, which is currently only a Draft plan.
- Owner binding implementation and independent IdentityAccess/security review. Until then Product Owner authority remains Unavailable.
- This package does not read or resolve Branch/Warehouse assignments; Organization owns that in WP B / PR #229.
- Existing HTTP Login is disabled by default; this package does not change the feature gate.

## Strict exclusions

No new Login route, no second session, no token persistence, no client-side role authority, no Organization private-table query, no Organization scope data copy, no mutable owner-role creation or permission seed to represent Owner authority, no ordinary-user grant bypass, no SQL/DDL/migration, no G1, Runtime, LAN, production activation or Go-Live.

**Preparation-only:** this document is a work-package plan; no API endpoint, DTO source, middleware modification or test execution is claimed complete.
