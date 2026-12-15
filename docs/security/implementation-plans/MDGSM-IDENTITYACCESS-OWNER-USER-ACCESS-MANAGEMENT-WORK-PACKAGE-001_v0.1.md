# IdentityAccess Owner-Controlled User Access Management — Work Package C v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Data owner:** IdentityAccess  
**Consumers:** Desktop account/access management surface in PR #230  
**Prerequisites:** IdentityAccess `BoundOwnerFullAccess` contract in PR #228; Organization assignment validation in PR #229  
**Status:** PREPARED — user management endpoints, per-account permission persistence, authorization enforcement and UI integration remain outstanding

## Objective

Allow the immutable Product Owner to create and administer every subsequent non-owner application account and to raise, limit or revoke each user's roles, permissions, scopes, account status and sessions. No later account or delegated administrator can alter, disable, delete, replace or reduce the bound Owner's identity or full application authority.

The Owner is identified only by the server-validated `BoundOwnerFullAccess` result for the current authenticated AccountId and InstallationId. The authority covers every approved active non-bootstrap permission whose canonical catalog entry has `ownerDefaultGrant=true`, only after its runtime gate passes. Newly approved and activated catalog permissions with that flag join the Owner default set automatically. Unknown, proposed, inactive, hard-denied and `BOOTSTRAP_ONLY` entries remain excluded; the current catalog is not runtime-eligible until its required runtime gates pass. The Owner is not a mutable `super_admin` role, and no username, client flag or caller-supplied AccountId creates this authority.

## Verified baseline

The current API already has:
- ordinary username/password Login;
- self-service password change;
- admin password reset and account enabled/disabled commands with checks that protect the immutable Product Owner binding;
- Logout and session lifecycle endpoints;
- IdentityAccess role, permission and account stores.

The current Host does not yet expose the complete Owner-facing account create/read/update, role-assignment and per-account permission/scope management API surface. The current schema includes account-role and role-permission relationships, but a permission grant attached to a role is shared by all members of that role; it must not be modified to simulate a grant for just one user. Current `identity.role_permissions` also has no per-permission scope columns/relations, and the approved machine catalog remains `runtimeAuthorization=false`.

## Owner authentication and authorization

Every management command must:
1. require a live ordinary IdentityAccess session;
2. resolve the current principal and exact Product Owner binding inside the server;
3. require `BoundOwnerFullAccess` for the immutable installation Owner, or a separately approved exact delegated IdentityAccess administration permission for an explicitly delegated non-owner administrator;
4. reject any caller-supplied actor AccountId, Owner flag, role, permission list or target authority claim;
5. revalidate current account/session/credential version, permissions and relevant target state at the command's transaction boundary;
6. append an immutable security/audit event with actor, target, action, reason, timestamp and correlation ID, without password/token/secret material.

The Owner's owner-default permission set and installation-wide `ALL` resource scope are derived from the binding and canonical permission-catalog metadata; no mutable account grant or role membership is the source. For later accounts, the management API may assign only approved grantable permissions and scopes. `BOOTSTRAP_ONLY`, hard-denied, unknown, proposed and inactive entries cannot be granted. User-management operations must not write/update a second Owner record or owner grant, and cannot alter the Owner's immutable default set.

## Supported later-user management capabilities

The management API and Desktop surface must support:
- create a non-owner application account with a unique normalized username and a properly hashed initial credential;
- list/read ordinary accounts without revealing password hashes, bearer/session tokens, recovery digests or private security material;
- enable/disable an ordinary account;
- assign/revoke existing approved employee roles for a particular account;
- grant/revoke explicit grantable permissions for one particular account and exact permission key, excluding `BOOTSTRAP_ONLY`, hard-denied, unknown, proposed and inactive entries;
- narrow/expand that account's per-permission scope using the approved values and exact Organization-owned resource IDs, while preserving the Owner's installation-wide `ALL` scope;
- reset an eligible non-owner's credential through the approved administrative reset flow, including mandatory password change where policy requires it;
- revoke an ordinary user's sessions and make the result effective on the next protected API request;
- inspect the effective access projection for a later user, showing the exact permission keys and scopes after server resolution, without permitting the Desktop to author the result.

No public registration route is created. Login remains username/password only; email and mobile are not login identifiers. The first Product Owner is not created by this ordinary management API and cannot be replaced by it.

**Ownership boundary for Organization assignments:** this IdentityAccess package owns later-user accounts, role memberships and per-account permission/scope grants only. It must not create, change or revoke Branch/Warehouse assignment rows or keep a duplicate Organization assignment. The Owner-facing Desktop invokes Organization's separately owned assignment commands in PR #233 for that dimension; IdentityAccess may validate and pass typed non-owner AccountId references through public Contracts but does not write Organization data. An explicit `ALL` per-permission grant is an IdentityAccess grant limited to this InstallationId and only where the permission/catalog policy allows it; Organization validates canonical resources and installation containment through #233/#229.

## Per-account grant model and physical gate

A user's access must not be changed by editing a shared role's `role_permissions` rows as a shortcut. Role changes apply only to that account's membership. Individual permission changes must be account-specific and have an authoritative IdentityAccess-owned record/contract.

The current baseline does not provide an accepted account-specific permission override/scope persistence model. This work package therefore requires a separately reviewed IdentityAccess-owned design before any DDL:
- define an account-specific permission grant/override for non-owner accounts with exact grantable PermissionKey, explicit Allow or Deny, optional exact ScopeKind/ScopeId, version/lifecycle and audit references. Owner-default permission definitions are not mutable per-account grants for the bound Owner;
- define deterministic precedence between base role grants and account-specific overrides, including how an explicit Deny removes a permission otherwise inherited through another role;
- preserve independent scope for each exact permission; no wildcard or scope inheritance from another permission;
- validate Branch/Warehouse references through Organization public Contracts, not private IdentityAccess queries or client values;
- require concurrency/version checks and immutable audit for every grant/revoke/change;
- register the data ownership and proposed migration with WG-0/DBA, receive a migration reservation and explicit SQL authoring authorization before implementation of SQL/DDL.

No migration number is guessed or reserved by this plan. No table, column, migration, seed or permission grant is authorized here. Until that separate physical gate and evidence pass, unsupported per-account override/scope operations must remain unavailable rather than being simulated by global role mutation.

## Bound Owner protection

All ordinary user-management paths and delegated administrator paths must hard-reject a target that resolves to the immutable installation Owner for operations that would:
- disable or delete the account;
- change its protected identity or AccountId;
- remove/replace the installation binding;
- assign a different Product Owner, transfer ownership or create a second Owner;
- remove owner-default permissions or narrow installation-wide Owner scope;
- reset the Owner through an administrator flow that changes the bound identity or bypasses its approved self-service/recovery controls.

The Owner may change its own username/profile/password only through approved self-service operations that preserve the same AccountId and binding. A password/credential change may revoke active sessions; it never removes Owner default authority. The Owner default set consists only of approved active non-bootstrap catalog entries marked `ownerDefaultGrant=true` whose runtime gates pass; no mutable grant screen can alter that set. The Owner cannot remove its own immutable Owner status or permanently reduce its default application permissions through a mutable grant screen.

Ordinary lockout, session lease expiry, Logout, credential-version invalidation and security revocation remain effective as session controls. They do not change the durable Owner binding or full application authority.

## Audit and separation invariants

- Every account create/update/enable/disable, role change, permission grant/deny/scope update, credential reset and session revoke records actor AccountId, target AccountId, exact operation, reason, timestamp, correlation and outcome.
- Audit is append-only. No password, credential hash, bearer token, private key, recovery code or raw digest is written to audit.
- An ordinary user cannot alter their own access by sending a different actor/target identity or replaying a previous command.
- No delegated administrator may target or alter the bound Owner.
- Finalized business documents, ledger immutability, maker-checker rules where applicable and all hard-deny invariants remain in force even for the Owner.
- User permission administration does not grant database ownership, DBA access, server/Windows administration, service identity or cryptographic key custody.

## Tests

- A valid live Owner session resolves to `BoundOwnerFullAccess` for the canonical approved/active non-bootstrap `ownerDefaultGrant=true` permission set (after runtime gates pass) and may manage every later non-owner account.
- A session for a `super_admin` employee role but not the bound AccountId is not Owner.
- A client-forged AccountId/Owner flag/role/permission/scope cannot pass the Owner gate.
- Owner can create a non-owner account; the account is not silently bound as Owner and cannot receive a second immutable Owner identity.
- Owner can assign/revoke roles for one account without changing grants for another account sharing a role.
- The Owner cannot grant a Bootstrap-only, hard-denied, unknown, proposed or inactive permission, and cannot reduce its own immutable owner-default permission set.
- A newly approved and activated permission joins Owner defaults only when the canonical catalog records `ownerDefaultGrant=true` and its runtime authorization gate passes.
- A per-account permission grant changes only the target account; an explicit Deny removes the exact permission even when another role grants it, subject to the accepted override precedence.
- Scope is independent per permission; an invalid, out-of-installation, inactive or unauthorized Branch/Warehouse scope is denied by the Organization boundary.
- A user cannot self-elevate by changing the target account, actor, role, grant or scope in the request.
- A later user, manager or delegated administrator cannot disable/delete/demote/replace the bound Owner or change Owner-default permissions/scope.
- Owner password rotation/recovery preserves the same AccountId and binding; old sessions are revoked, but fresh Login restores the same full authority.
- Every successful and rejected sensitive management operation generates the required audit outcome, without secrets.
- API/PostgreSQL contract tests use actual IdentityAccess schema and disposable marked databases; Organization scope tests use its actual canonical schema.
- Windows UI automation proves the Owner can operate the user/access screen after Dashboard authorization and ordinary users cannot open or act through it without exact permissions.

## Dependencies and blockers

- PR #228 IdentityAccess `BoundOwnerFullAccess` result and session-bound access-context contract; current runtime resolver is still Unavailable.
- PR #229 Organization `InstallationWideOwnerScope` and ordinary Branch/Warehouse assignment validation.
- PR #230 Desktop Dashboard/access-management UI integration.
- WG-0/DBA data ownership, physical account-grant/scope design, migration reservation and explicit SQL authorization before any new schema.
- Independent Security/Architecture review and exact-head PostgreSQL/API/Windows tests.

## Strict exclusions

No owner role or mutable owner grant; no second Owner or transfer; no modification of the Owner's immutable rights; no global role mutation to imitate per-user grants; no client-supplied authority; no direct access to private Organization tables; no SQL/DDL/migration or reservation in this PR; no production seed/credentials; no G1, Runtime, LAN, production apply, release or Go-Live.

**Preparation-only:** this document is a work-package plan; no account-management endpoint, permission override table, migration, UI or executable test is implemented by this PR.
