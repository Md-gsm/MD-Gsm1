# IdentityAccess Bootstrap-Only Permission for Initial Organization Owner Assignments

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-BOOTSTRAP-ONLY-ORGANIZATION-PERMISSION-PROPOSAL-001 |
| Version / Date | 0.1 / 2026-12-13 |
| Status | PRODUCT OWNER DECISION PROPOSAL — NOT APPROVED / NOT PUBLISHED |
| Related design | Pre-Login Owner-Bound Authorization Proposal v0.2 (merged by PR #184) |
| Related implementation slices | PR #185 (transaction-scoped owner binding proof); PR #186 (local setup continuation proof) |
| Related contracts | IdentityAccess Permission Matrix v2.0; Organization Assignment Logical v0.7; Physical v1.7 |

## 1. Decision required

The Product Owner has accepted the policy direction that a first-run Owner assignment uses a one-time, server-only, purpose-bound bootstrap authorization decision and still requires an exact active command-specific permission. The Product Owner has **not** yet selected the exact permission key or approved a change to the IdentityAccess permission matrix.

This proposal asks the Product Owner to accept or reject the exact key and its isolated evaluation semantics below. Until then, the current permission catalogue remains unchanged, the candidate key remains unknown/denied, and no Organization first-run assignment write may use it.

## 2. Recommended exact command permission

Candidate key:

`organization.bootstrap.assign_initial_owner_resources`

The key represents one command only: create the two initial active assignments for the verified first Owner—one `AccountBranchAssignment` to the one newly-created initial active Branch, and one `AccountWarehouseAssignment` to the one newly-created active default Warehouse—inside the same Organization-owned first-run transaction as the Organization root, shop OrganizationUnit, Branch, Warehouse, and `OrganizationCreated` receipt.

It does **not** authorize:
- ordinary Branch/Warehouse assignment create, change, revoke, read or approval;
- assignment to any account other than the AccountId resolved by IdentityAccess from the exact installation Owner binding;
- any existing or future installation, Branch, Warehouse or setup operation;
- later administration after first-run completion;
- any accounting, invoice, payment, stock, inventory movement, journal or business-document action.

## 3. Why this must not be a normal role permission

The current PermissionCatalog maps `super_admin` to `Set(AllPermissions)`. Adding an ordinary active permission key to its current catalogue therefore gives it to the SuperAdmin role by default. The existing permission matrix also has an Owner default-grant rule for defined active permissions.

Silently inserting the new key into the current ordinary permission set would widen the existing SuperAdmin/Owner authority matrix and would allow a normal session-based grant path to see a permission that is intended only for the one-time pre-login operation.

The recommended policy is therefore a distinct `BOOTSTRAP_ONLY` authorization mode within the versioned IdentityAccess permission catalogue:

- The key is present in the complete known-key catalogue, with exact spelling and active definition once approved.
- It is present in a separate `BootstrapOnlyPermissions` set and carries `authorizationMode = BOOTSTRAP_ONLY`.
- It is excluded from the ordinary role-grant set used by every role, including `super_admin`.
- `baseRoleGrants = []` and `ownerDefaultGrant = false` for this key.
- The normal session-based permission evaluator explicitly denies any `BOOTSTRAP_ONLY` key, even if a stale, forged or manually inserted role grant row exists.
- It cannot be granted by role assignment, the current Owner default-grant rule, an employee role, SuperAdmin, a System Manager, a database identity, a service identity or a client claim.
- The dedicated bootstrap evaluator is the only path capable of producing an Allow for this key.

The ordinary role-matrix contract must distinguish the complete set of known keys from the subset assignable through roles. The current `SuperAdmin = Set(AllPermissions)` implementation must be revised only through an explicitly approved successor matrix and corresponding validator/tests; it must not be patched silently.

## 4. Required inputs to the dedicated evaluator

The evaluator belongs to IdentityAccess and is server-only. It must receive only non-forgeable server-side proofs/contracts—not caller-supplied identity assertions.

A positive decision requires all of the following:

1. The dedicated local Setup continuation proof succeeds for the current trusted `InstallationId` + `SetupOperationId`, current `ServiceInstanceId`, and the same original Windows SID + AuthenticationId/LUID + Terminal Services SessionId. It is not a normal Login session.
2. The transaction-scoped IdentityAccess owner-binding proof succeeds on the same caller-owned `DbConnection` + `DbTransaction`, and resolves the sole target AccountId from the canonical immutable Product Owner binding plus matching O-46 bootstrap claim receipt. The client/Wizard never supplies AccountId as authority.
3. The command purpose and exact key equal `organization.bootstrap.assign_initial_owner_resources`; no wildcard or permission-family matching is allowed.
4. The installation and setup operation are in the active, incomplete first-run state. The same setup operation has not been consumed by a different payload or completed outcome.
5. The Organization transaction has resolved exactly one newly-created active MAIN Branch and one newly-created active DEFAULT Warehouse for the same initial shop unit. The operation contains exactly the two initial assignments for the IdentityAccess-resolved Owner AccountId.
6. All other Organization invariants pass: reason/evidence, canonical fingerprint, server-derived idempotency, expected aggregate version, active resource validation, uniqueness, concurrency, immutable assignment history, local audit intent and the accepted transaction lock/timeout policy.

The evaluator returns a typed result that distinguishes `Allowed`, `Denied` and `Unavailable`, and binds it to the exact permission key, installation, setup operation, AccountId, command fingerprint, policy version and binding-contract version. Any absent, unknown, stale, inconsistent or unavailable fact fails closed.

## 5. One-time consumption and exact replay

A successful bootstrap decision is not a reusable grant. The permission is consumed by one exact first-run Organization command.

The logical contract must ensure:
- decision and consumption are bound to exact InstallationId + SetupOperationId + AccountId + permission key + canonical command fingerprint;
- a successful Organization commit persists both initial assignment events and the matching durable Organization completion receipt atomically with the one-time consumption record;
- rollback leaves no partial assignment, history, outbox, receipt or consumed state;
- exact replay with the same operation and fingerprint returns the original durable outcome without creating a second assignment or new permission use;
- changed-payload replay, another AccountId, another SetupOperationId, another Branch/Warehouse or second use conflicts;
- unknown commit is reconciled read-only from durable IdentityAccess and Organization evidence; no new ceremony or new operation is invented;
- a mismatch or unavailable receipt produces `RecoveryRequired`/Unavailable, never a new Allow.

The ownership and physical storage of the one-time consumption evidence, its append-only rules, transaction participation and lock position require explicit IdentityAccess, Organization and Platform acceptance. This proposal selects no table, schema, column, function, SQL or DDL.

## 6. Required policy-matrix successor if accepted

If the Product Owner accepts the candidate, IdentityAccess must prepare a controlled successor to Permission Matrix v2.0, archiving v2.0 byte-for-byte before changing the current reference. The successor must:

- add the exact key and `BOOTSTRAP_ONLY` mode to the complete permission catalog;
- keep it out of all ordinary role grants, including `super_admin`;
- set `ownerDefaultGrant = false`;
- make the normal live-session evaluator return Denied for this key;
- add a dedicated bootstrap decision API/evaluator with the exact input invariants in §4;
- define the exact `resource`, command and operation classification without broad wildcard semantics;
- update the JSON catalog, C# projection, catalog validator, owner source hash, golden matrix test and tests proving all roles—including SuperAdmin—cannot obtain the key through a normal grant;
- test positive/negative bootstrap paths, changed replay, rollback, concurrent duplicate use and unknown commit against disposable PostgreSQL;
- keep `runtimeEligible = false` and `runtimeAuthorization = false` until a separate, explicit G1/Runtime decision.

No permission publication, Catalog code, role mapping, grant, seed or schema change occurs merely because this proposal exists.

## 7. Required proof and owners

| Owner | Required acceptance / proof |
|---|---|
| Product Owner | Exact permission key, one-command purpose, bootstrap-only role exclusion and consumption policy |
| IdentityAccess | Catalogue representation, normal-evaluator hard deny, bootstrap evaluator contract, binding/claim locks, exact typed permission decision |
| Organization | Exactly two initial assignments, newly-created active resources, same-transaction Organization receipt/history/audit intent |
| Platform | Local continuation context, server-side setup scope, global lock order, deadline/timeout/cancellation/retry/recovery |
| Security / independent reviewer | Spoofing, privilege escalation, replay, stale receipt, concurrent consumption and fail-closed review |

## 8. Explicit non-authorization

This document is a decision proposal only. It adds no PermissionCatalog key, code, role matrix change, grant, seed, public endpoint, database object, SQL/DDL, migration reservation/application, Organization Handler, G1, Runtime, LAN, Go-Live or release.

Candidate Migration 0029 remains PROPOSED — NOT RESERVED. PR #185 and PR #186 remain separate code/test proposals and do not by themselves authorize a production Owner assignment consumer.

**Disposition:** awaiting the Product Owner's exact-key and bootstrap-only matrix decision; all current unknown-key fail-closed behavior remains unchanged.

**END — MDG-IDENTITYACCESS-BOOTSTRAP-ONLY-ORGANIZATION-PERMISSION-PROPOSAL-001 v0.1**
