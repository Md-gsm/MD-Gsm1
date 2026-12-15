# Organization Owner-Managed User Assignment Commands — Work Package D v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**IdentityAccess account/permission commands:** PR #232  
**Scope read/validation:** PR #229  
**Data owner:** Organization  
**Consumers:** Desktop Owner access workspace in PR #230; API Host; IdentityAccess permission composition  
**Status:** PREPARED — assignment write contracts, persistence integration and audit evidence remain outstanding

## Objective

Allow the immutable Product Owner to create, change, limit and revoke Branch/Warehouse assignments for every later non-owner account through Organization-owned, auditable commands. IdentityAccess remains the authority for who is authenticated, who holds immutable Owner authority, which non-owner AccountIds exist, and which exact per-permission grants/scopes are granted. Organization remains the only writer of Branch/Warehouse assignment facts.

This is the write-side companion to the read-only Organization scope validation work in #229. It does not duplicate that reader or let Desktop/IdentityAccess write Organization storage directly.

## Authority and ownership

- The command actor must be a live normal IdentityAccess session whose current AccountId is resolved by the server and whose typed Product Owner result is `BoundOwnerFullAccess` for the exact InstallationId.
- The target AccountId must be resolved/validated through the IdentityAccess public Contracts. It must be an eligible later non-owner account in the same installation. A client-supplied target identity, username, role label or Owner flag is not sufficient.
- Organization owns Branch, Warehouse, membership and assignment records and performs all writes to those records.
- IdentityAccess owns role membership, per-account permission/scope grants and account lifecycle. Its #232 commands remain the authority for those facts.
- API Host composes the command boundaries; it cannot bypass either owner module or write either module's private tables.

The bound Owner is the sole immutable privileged actor for this installation. No later account or delegated employee administrator can be promoted to Product Owner, transfer the binding, replace the AccountId or change the Owner's own assignment evidence or installation-wide authority.

## Supported later-user assignment operations

The Organization command API should support, subject to the actual approved first-run/Organization contract:
1. Read the current Branch and Warehouse assignments for an eligible later user.
2. Assign an existing active Branch to a later user.
3. Revoke/change an eligible later user's Branch assignment.
4. Assign an existing active Warehouse to a later user, validating its exact canonical Branch relationship.
5. Revoke/change an eligible later user's Warehouse assignment.
6. Apply a supported batch of assignment changes only when the owner module's transaction, concurrency and audit contract proves the batch is atomic.

Each command must include a reason, idempotency/correlation ID and expected row version (or equivalent accepted concurrency token). Repeating an exact command is idempotent. A changed payload under the same idempotency identity conflicts. A stale version returns a conflict and never silently overwrites another administrator's change.

## Immutable Owner protection

- Owner's initial Branch and default-Warehouse assignment rows remain mandatory first-run evidence under Section 7 and are immutable to later-user assignment-management commands.
- The bound Owner's full installation-wide application scope derives from the immutable IdentityAccess binding, not from those mutable assignment rows.
- Any command targeting the bound Owner as the assignment subject must be rejected. This includes self-targeting; the Owner's assignments cannot be narrowed, revoked, replaced or moved through this API.
- No second Owner, alternate owner, successor, transfer or binding change is supported.
- Removing or changing another user's assignment never changes the Owner's ability to access any active Organization resource belonging to the installation.
- Logout, session expiry or credential rotation only invalidates the current Owner session; the same AccountId regains the same authority on fresh Login.

## Grant/scope composition

The effective authorization for an ordinary user's request remains the intersection of:
1. a live IdentityAccess permission for that exact operation and an explicit per-permission scope grant; and
2. Organization validation of the exact current Branch/Warehouse assignment or an explicitly granted installation-wide scope.

The Owner may instruct IdentityAccess #232 to grant/revoke any approved grantable permission and its scope for a later user, including explicit `ALL` within this InstallationId where that permission's accepted catalog policy allows it. Organization must never create `ALL` from a role or assignment by inference. When an explicit `ALL` scope is supplied by IdentityAccess, Organization validates the installation boundary and canonical active resource state; it does not interpret it as cross-installation authority.

For `branch:<id>` and `warehouse:<id>`, Organization verifies the exact resource identity, active state, canonical Branch/Organization relationship and the target account's current assignment. Branch assignment alone does not grant every Warehouse. A permission scope for one permission does not authorize another permission.

A per-account permission/scope grant is not the same fact as an Organization assignment. The Owner UI must invoke the correct owner module's command for each dimension and then refresh effective access through #228/#229. It must not simulate an assignment by writing an IdentityAccess role or simulate a permission grant by writing an Organization row.

## Fail-closed rules

- The command actor is not the verified bound Owner: deny.
- Owner binding is missing, corrupt, ambiguous, mismatched or unavailable: unavailable; no fallback to `super_admin`, username, local administrator or Bootstrap receipt.
- Target account is missing, disabled, locked, belongs to another installation, or resolves as the bound Owner: deny/unavailable according to IdentityAccess target semantics.
- Target resource is missing, inactive, archived, belongs to another installation or has an invalid Branch/Warehouse relationship: deny.
- Missing reason, invalid expected version, stale version, duplicate conflicting assignment, concurrent conflict or idempotency mismatch: reject without partial write.
- Organization persistence/transaction/audit dependency unavailable: unavailable; never report success.
- A successful assignment mutation must append the required immutable Organization history and security/audit intent within the owning transaction boundary.
- No failure path may delete/recreate the first-run Owner resources, revoke the Owner's original assignment evidence or demote the bound Owner.

## Required API/Contracts direction

Publish Organization-owned versioned command Contracts. The exact route names and DTOs follow the accepted Organization conventions; this work package does not invent an unreviewed route. The command boundary must accept a typed IdentityAccess Owner capability minted/resolved only by the server for the current authenticated request. A public Boolean, string role key, caller-supplied AccountId or client claim cannot substitute for the capability.

Organization validates the actor capability and target Account/resource references, then performs its own transaction and writes assignment facts, history and audit intent. It does not trust a permission list or target assignment state supplied by Desktop. IdentityAccess #232 remains responsible for creating users and granting their per-permission scopes; Organization is responsible only for canonical assignment facts.

## Dependencies and physical gates

- Parent contract #227 and immutable Owner policy v0.3.
- IdentityAccess principal/full Owner authority and owner-managed account/grant APIs #228/#232.
- Read-only scope validation contract #229.
- Actual Organization Branch/Warehouse/assignment persistence, initial resource/assignment receipts and migration approval through #209–#216.
- WG-0 canonical ownership/contracts review, DBA migration custody/reservation where required, explicit SQL authorization, exact-head PostgreSQL Windows/Linux evidence, independent security/architecture review and Product Owner acceptance.

If the actual Organization assignment records or public Contracts do not yet exist or are not accepted, this package remains design-only. Do not invent table names, migration IDs, assignment states, foreign keys or an alternative scope store.

## Tests

- Only a live session resolving to the exact `BoundOwnerFullAccess` actor can invoke assignment commands.
- A forged Owner flag, username, role label, caller-supplied AccountId or Bootstrap proof is rejected.
- Owner can assign/revoke/change Branch and Warehouse access for any eligible later account within the installation.
- Owner cannot target self or any other request that modifies the immutable Owner's initial assignments/binding.
- A second Owner, owner transfer, successor or cross-installation target is rejected.
- Branch and Warehouse assignments are validated independently; Branch-only assignment does not imply Warehouse access.
- An explicit IdentityAccess `ALL` scope is accepted only within its exact InstallationId after the Organization contract validates resource containment; no implicit `ALL` is generated.
- Resource inactivity, wrong InstallationId, invalid Branch relationship, target user mismatch, duplicate assignment and ambiguous state fail closed.
- Exact replay is idempotent; same idempotency key with changed payload conflicts.
- Stale expected version and concurrent modifications are rejected without lost update or partial writes.
- Reason, actor, target, resource, action, timestamp, correlation and version are auditable without secrets.
- Successful commands atomically persist assignment change, immutable history and required audit intent.
- Rollback, cancellation, DB outage, audit failure and unknown commit outcomes reconcile through the accepted Organization command receipt; they never report false success.
- IdentityAccess role or per-user permission mutations do not alter Organization assignment rows; Organization changes do not mutate IdentityAccess grants.
- Windows/Linux disposable PostgreSQL integration and API contract tests pass on the exact final code head.

## Strict exclusions

No IdentityAccess private table access; no Desktop direct DB access; no permission or role writes; no Branch/Warehouse creation outside the accepted Section 7 first-run set; no Owner assignment mutation; no second Owner; no cross-installation `ALL`; no SQL/DDL/migration or reservation in this preparation PR; no G1, Runtime, LAN, production apply, release or Go-Live.

**Preparation-only:** this document defines the Organization-owned Owner command boundary. It does not implement Contracts, persistence, handlers, migrations or tests.
