# Organization Assignment Scope - Physical Design Policy and Authorization Reconciliation

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 |
| Version / Date | 1.8 / 2026-12-20 |
| Supersedes | v1.7 §13.2 only for the bounded 2026-12-20 implementation authorization; §§1–13 remain historical and otherwise unchanged |
| Base physical design | v1.4 |
| Logical design | MDG-ORGANIZATION-ASSIGNMENT-SCOPE-DESIGN-001 v0.7 |
| Data ownership policy | MDG-SECURITY-O20E-DATA-OWNERSHIP-001 v0.7 |
| IdentityAccess contract | MDG-IDENTITYACCESS-ORGANIZATION-PRINCIPAL-PERMISSION-CONTRACT-001 v2.1 |
| Owner binding policy | MDG-IDENTITYACCESS-PRODUCT-OWNER-PRINCIPAL-BINDING-001 v0.2 |
| Governing architecture | MDG-ARCH-MASTER-001 v3.0.3 |
| Status | OWNER AUTHORIZES BOUNDED ORGANIZATION G1 IMPLEMENTATION, RUNTIME HOST COMPOSITION AND 0019/0020 DDL/MIGRATION IMPLEMENTATION; TECHNICAL G1 AND PRODUCTION ACTIVATION OPEN |

## 1. Purpose and limited supersession

This controlled successor resolves one authorization-composition contradiction in v1.4. It supersedes only the v1.4 wording that allows Product Owner authority to substitute for an IdentityAccess permission. All unaffected physical-design content in v1.4 remains unchanged and in force within its proposal status.

This document does not publish a permission key, approve a role mapping, create a module, authorize a production consumer, or grant G1.

## 2. Normative authorization composition

The v1.4 phrase that accepted either an exact Organization assignment-management permission OR Product Owner authority is withdrawn.

Every Branch/Warehouse assignment create, change, or revoke command MUST satisfy all common conditions:

1. The actor is derived only from the current server-validated IdentityAccess principal and live session.
2. The exact command-specific IdentityAccess permission decision is Allowed for that principal. The permission key must be an exact, approved, active key; unknown, absent, stale, denied, or unavailable decisions fail closed.
3. The target AccountId and exact active Branch/Warehouse resource are resolved and validated by their owning modules. Caller-supplied identity, role, permission, owner, or resource claims are not authoritative.
4. Reason, idempotency fingerprint, expected aggregate version, concurrency preconditions, immutable history, and local audit-intent requirements are satisfied.
5. The command participates in one accepted local transaction containing the IdentityAccess transaction guard, the Organization state transition, required history, and local outbox/audit intent.
6. The command follows the Platform-approved global lock order, once that order is formally accepted by Platform and all affected data owners.

The Product Owner binding is an additional, independent condition for selecting the direct-owner path. It is not an alternative to condition 2 and never produces an IdentityAccess permission decision.

### 2.1 Non-owner path

For an actor who is not the bound Product Owner:

- The subject AccountId must not equal the actor AccountId for create or expansion.
- A distinct authenticated second approver is required before the transition takes effect.
- The approver must be neither the initiating actor nor the subject AccountId.
- Approval must bind to the exact immutable command fingerprint and expected aggregate version and must be revalidated in the final command transaction.
- Missing, duplicate, stale, self, subject-equal, or unavailable approval evidence denies.

### 2.2 Bound Product Owner direct path

For the designated Product Owner:

- IdentityAccess must still return Allowed for the exact command permission.
- The protected installation-scoped Product Owner binding must independently resolve as BoundOwner for the same current authenticated AccountId and session.
- The Product Owner may create, change, or revoke Branch/Warehouse assignments for the Product Owner's own AccountId or any other account.
- No second approver is required for this narrow direct-owner assignment path.
- A successful action records approval mode PRODUCT_OWNER_DIRECT, actor, subject, reason, idempotency reference, aggregate version, and audit intent. Actor and subject may be equal.
- The binding removes only the non-owner self-assignment and second-approver restrictions. It does not bypass permission, authentication, resource validity, data ownership, RowScope, transaction, history, audit, idempotency, or concurrency requirements.

If the binding is missing, inconsistent, stale, unavailable, or cannot be proven to belong to the current authenticated principal, the direct-owner path denies. There is no fallback to super_admin, System Manager, username, client claim, email/mobile, GitHub identity, machine administrator, or a caller-selected AccountId.

## 3. Required consistency and transaction boundary

The IdentityAccess permission guard must be evaluated using the caller's already-open PostgreSQL connection and transaction. Its row locks must remain held until the Organization command commits or rolls back.

The future Product Owner binding decision must have an equivalent accepted consistency/linearization rule for the same command transaction. The currently published IdentityAccess method ResolveCurrentProductOwnerAuthorityAsync returns Unavailable and is not transaction-scoped. It is therefore not usable as a production authorization proof.

The future Organization command must not proceed when:
- the permission check is performed outside the protected transaction;
- the binding decision is point-in-time only without an accepted commit-time consistency rule;
- the command cannot join one local transaction for guard, mutation, history, and outbox;
- Platform lock order is not accepted;
- lock timeout, deadlock, cancellation, rollback, crash, unknown-commit, or replay behavior is not defined and tested.

No distributed transaction is implied. AuditSecurity network delivery occurs after the local transaction commits; the worker must not hold domain locks while delivering remotely.

## 4. Permission-key and role-mapping boundary

This design does not choose or publish the Organization permission namespace. No organization.* key is currently present in the IdentityAccess PermissionCatalog and no such key is seeded or granted by this document.

The exact command-to-permission mapping, role eligibility, Product Owner initial permission assignment, and treatment of existing generic reports.read / reports.export / reports.print permissions require formal IdentityAccess owner acceptance and Organization concurrence. The Product Owner binding is not an implicit grant.

The existing PermissionCatalog maps SuperAdmin to all keys in its catalog. Adding a new key to the catalog can therefore expand SuperAdmin's effective permissions. No key may be added to the catalog or broad role matrix until the resulting role mapping is explicitly reviewed and accepted. No wildcard or role-name inference is permitted.

## 5. Acceptance tests required before implementation

The following cases are mandatory:

- A non-owner with the exact permission but no distinct second approver is denied.
- A non-owner cannot assign or expand an assignment to their own AccountId.
- A bound Product Owner without the exact command permission is denied.
- A bound Product Owner with the exact command permission may manage own or other accounts' Branch/Warehouse assignments without a second approver, subject to every other common condition.
- An unbound, mismatched, stale, unavailable, or forged owner identity cannot invoke the direct-owner path.
- A System Manager, SuperAdmin, DBA, service identity, client flag, username, or GitHub identity cannot impersonate the Product Owner.
- An unknown or inactive command permission denies; an IdentityAccess Unavailable result never becomes Allow.
- Session/account/credential/role/grant changes and owner-binding lifecycle changes obey the accepted transaction linearization point.
- Guard, binding, aggregate mutation, immutable history, and local outbox either commit together or roll back together.
- Timeout, deadlock, cancellation, crash-before-commit, unknown-commit, same-key replay, changed-payload replay, and audit-intent failure are covered by independent PostgreSQL tests.
- Product Owner direct actions retain audit actor/subject attribution and approval mode PRODUCT_OWNER_DIRECT.
- RowScope and data-classification checks remain independent for every read, report, print, and export path.

## 6. Non-authorization and disposition

This successor changes design wording only. It does not authorize a new IdentityAccess permission, role grant, Organization schema, DDL, migration, runtime, endpoint, production binding, report consumer, database access, or data change.

The Organization module and production UnitOfWork remain post-G1 implementation work. Before G1, only contract review, owner acceptance, Platform lock-order acceptance, and disposable isolated proof work may proceed. A synthetic PostgreSQL fixture is not a production consumer.

**Disposition:** the v1.4 OR ambiguity is removed; IdentityAccess permission and Product Owner binding are independent conjunctive conditions. IdentityAccess owner acceptance, Organization concurrence, Platform lock order, binding transaction semantics, and independent review remain OPEN. O20-E remains OPEN. Organization G1 is NOT GRANTED.

**END - MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 v1.5**


## 7. Owner-authorized scope for v1.6

On 2026-12-01 the Product Owner authorized finalizing the bounded Organization physical contract and a real PostgreSQL scope Resolver **only for isolated disposable PostgreSQL 18 proof**. The Owner remains the sole final project acceptance authority; the independent reviewer reports findings only.

The single-branch R1 product decision is represented as at most one ACTIVE Branch per installation. Historical INACTIVE/ARCHIVED Branch rows remain preserved. Warehouse is a separate assigned scope; a Branch assignment never implies a Warehouse assignment.

## 8. Bounded core physical contract

Only four Organization-owned tables are in the O20-E core slice: `organization.branches`, `organization.warehouses`, `organization.account_branch_assignments`, and `organization.account_warehouse_assignments`. AccountId and actor IDs are opaque IdentityAccess references; no cross-schema FK or private-table access is permitted.

Branch stores stable UUID, normalized required code unique across all lifecycle states, nonblank name, ACTIVE/INACTIVE/ARCHIVED lifecycle, positive row_version and server UTC/actor attribution. A partial unique index enforces at most one ACTIVE Branch. Code is not reusable after archive; physical DELETE is prohibited.

Warehouse stores stable UUID, restrictive local FK to current Branch, normalized required code unique within Branch, nonblank name, controlled lifecycle, positive row_version and server UTC/actor attribution. An active Warehouse resolves only with an ACTIVE current Branch. Reassignment never implicitly changes AccountWarehouseAssignment. Physical DELETE is prohibited.

Each assignment stores AssignmentId, opaque AccountId, local resource FK, ACTIVE/REVOKED lifecycle, server assigned/revoked UTC and actor attribution, required reason, positive row_version and correlation ID. A partial unique index allows at most one ACTIVE assignment per Account/resource. Revocation is terminal and preserved; regrant uses a new AssignmentId. Physical DELETE is prohibited.

## 9. RecordAccess contract

`EffectiveRecordAccess = CurrentIdentityAccessPermission AND OrganizationScopeResolver AND SourceModuleRecordPredicate AND CurrentResourceState`

IdentityAccess separately evaluates the exact active Permission using its public contract and the same caller transaction. This change adds no `organization.*` key, role mapping, seed or grant. Branch/SITE requires exact active AccountBranchAssignment and ACTIVE Branch. Warehouse requires exact active AccountWarehouseAssignment, ACTIVE Warehouse and ACTIVE current Branch; Branch assignment is neither necessary nor sufficient.

Denied/Unavailable disclose no ResourceId or AssignmentId. Source predicates apply before list, search, detail, count, pagination, aggregate, dashboard, report, print or export materialization. Resolver does not query IdentityAccess private tables and does not authorize business rows independently.

## 10. Resolver and lock boundary

The test-only adapter `MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver` uses `FOR SHARE` on Branch + AccountBranchAssignment, or Warehouse + Branch + AccountWarehouseAssignment. It requires the caller's exact open PostgreSQL transaction and is not registered by any host. These local locks do not define or authorize the Platform-wide lock order.

## 11. Migration split and fixture boundary

Migration 0018 remains reserved for relationship history, Legal Hold and Retention evidence. Migration 0019 is proposed separately in WG-0 PR #140 / Issue #139 for the four core tables and local constraints only; it remains `RESERVED — SQL NOT AUTHORIZED` until the WG-0 PR merges and later explicit Owner authorization permits product SQL.

No `database/migrations/0019_*.sql` is created. The only executable DDL is `tests/MDGsm.Domain.Tests/Fixtures/OrganizationResourceScopeFixture.sql`; tests verify `MDGSM_DISPOSABLE_TEST_DB` on the current database before executing it. This fixture is not a product migration and is never executed against an unmarked database.

## 12. Non-authorization

This v1.6 acceptance applies only to the O20-E core physical contract as a target for disposable proof. It does not approve product Migration 0018/0019 SQL, production schema/apply, grants, credentials, API/worker registration, Organization writes, Legal Hold placement/release, Retention disposal, AuditSecurity Outbox, Runtime, G1, merge or Go-Live.

**END — MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 v1.7**


## 13. Product Owner authorization — Migration 0018, Organization G1 and Runtime progression

On 2026-12-02 the Product Owner explicitly authorized, effective immediately, all of the following bounded work. The decision is recorded in PR #92 comment [7340975857](https://github.com/Md-gsm/MD-Gsm1/pull/92#issuecomment-7340975857).

1. **Migration 0018 SQL authoring:** authorized only for the canonical WG-0 reservation `0018_organization_history_legal_hold_retention.sql`: Organization-owned append-only relationship history; resource-scoped/versioned Legal Hold decisions and immutable decision evidence; approved retention classification, schedule and trusted trigger evidence; and required local constraints/indexes.
2. **Organization G1 implementation:** authorized to progress the real module through Domain, Application, Infrastructure, integration and exact-SHA G1 evidence. This supersedes the earlier prohibition on starting the module's G1 implementation; it does not turn a code-only or synthetic-fixture result into G1 acceptance.
3. **Organization Runtime progression:** authorized to prepare the bounded API/runtime composition and activation path. Runtime must remain fail-closed until the actual persistent adapters, IdentityAccess permission/owner-binding contracts, Platform transaction/lock order, security review and exact-head integration evidence are in place.

### 13.1 Independent gates retained

The Product Owner decision does not waive:
- independent Architecture/Security/Platform/DBA review of the exact 0018 physical schema, append-only enforcement, constraints, indexes, object ownership and effective privileges before product SQL authoring;
- independent review of the final source and migration SHA by the designated reviewer;
- Linux and Windows PostgreSQL 18 disposable verification against the actual 0018 migration, including idempotence, rollback, concurrency, immutability and restore behavior;
- exact-head CI and checksum validation;
- the requirement that the final G1 authorization be bound to the exact SHA that passed those checks and the independent review.

The owner authorization is active now; these independent gates are not represented as already passed. Until the exact-SHA gate is satisfied, record `ownerAuthorizedG1Implementation=true`, `g1Authorized=false`, and `runtimeEnabled=false`.

### 13.2 Explicit exclusions retained

This authorization does not enlarge Migration 0018 and does not authorize:
- Migration 0019 or 0020 SQL, or any other unreserved migration;
- Organization or other source-module Outbox tables, AuditSecurity ledger/ACK duplication, or network delivery inside the Organization transaction;
- production apply, production roles/LOGINs/memberships/GRANTs/credentials, or privilege expansion;
- automatic disposal, deletion, purge, masking, anonymization, cryptographic erasure, or backup pruning;
- activation of unapproved `organization.*` permissions, role grants, seeds, or production endpoints;
- merge of PR #92 or Go-Live.

Legal Hold remains protective and fail-closed. No placement/release decision may be treated as legally authorized unless the authority evidence verifier establishes the competent authority and the independent approval conditions. Retention expiry remains `ReviewRequired`; it never grants disposal.

**Disposition:** Product Owner authorization to author the reserved 0018 migration and progress Organization G1/Runtime implementation is recorded. The module is not yet technically G1-accepted or runtime-enabled; those states remain gated by the exact evidence and independent review above.


## 14. Product Owner authorization — bounded Organization implementation and Runtime progression

On 2026-12-20 the Product Owner explicitly authorized immediate continuation of the real Organization implementation, including Runtime Host composition and bounded DDL/migration work. The controlled decision is recorded in `MDG-SECURITY-O20E-IMPLEMENTATION-AUTHORIZATION-001 v0.1` and machine-enforced by `docs/security/organization-g1-implementation-authorization.json`.

This section supersedes only the Migration 0019/0020 and implementation prohibitions in §13.2 that conflict with this dated successor. It does not broaden the schema ownership, data-access policy or Product Owner exception defined in §§1–13.

### 14.1 Authorized implementation

The Product Owner authorizes:
1. Completing the real Organization Domain/Application/Infrastructure path for Branch, Warehouse, AccountBranchAssignment and AccountWarehouseAssignment.
2. Implementing the assignment command handlers, repositories, exact-resource resolver, transaction-scoped IdentityAccess permission/owner-binding integration, API contracts/endpoints and Host composition.
3. Implementing the migration runner and upgrade path needed to execute the already reserved Organization 0019/0020 migration scope.
4. Executing migration and integration proofs against explicitly marked disposable PostgreSQL 18 databases on Linux and Windows.
5. Running the non-production Organization Host/Runtime in controlled integration environments for the purpose of completing implementation and proving fail-closed behavior.

No new migration slot is created by this decision. Any additive/fix-forward migration requires a separate WG-0 reservation and a new bounded Product Owner authorization. No merged or applied migration may be edited in place.

### 14.2 Authorization remains bounded by accepted policy

The authorization preserves all existing requirements:
- IdentityAccess permission and Organization assignment are independent, conjunctive checks.
- A Branch assignment never implies Warehouse access. Warehouse authorization requires an explicit active assignment to the exact WarehouseId and an active Warehouse with a valid active current Branch.
- Non-owner self-assignment remains prohibited and non-owner assignment commands require a distinct second approver.
- The Product Owner's direct path remains limited to Branch/Warehouse assignment create/change/revoke; it does not bypass the exact command permission, identity binding, resource validity, reason, version, idempotency, history, audit, transaction consistency or RowScope.
- Organization does not write IdentityAccess-owned accounts, credentials, sessions, roles or grants.

### 14.3 Independent gates and production boundary

The following states are deliberately distinct:
- `ownerAuthorizedG1Implementation=true`;
- `runtimeHostCompositionAuthorized=true` and `nonProductionRuntimeExecutionAuthorized=true`;
- `ddlAuthoringWithinReservedScopeAuthorized=true` and `disposableMigrationApplyAuthorized=true`;
- `g1Authorized=false`;
- `runtimeServingEnabled=false`;
- `productionRuntimeActivationAuthorized=false`;
- `productionMigrationApplyAuthorized=false`;
- `productionCredentialsOrPrivilegeExpansionAuthorized=false`;
- `goLiveAuthorized=false`.

Production activation and production database apply remain blocked until the exact final SHA passes required Linux/Windows build, migration, security, RowScope, concurrency, rollback/replay and restore proofs; IdentityAccess, Platform, Organization and AuditSecurity acceptance is complete; independent Architecture/Security/DBA review is recorded; legal/records controls and production target backup/restore preflight are accepted; and a separate exact-SHA technical G1/release decision is issued.

**Disposition:** the Product Owner's implementation authorization is ACTIVE for the bounded scope above. Organization technical G1 remains OPEN / NOT ACCEPTED. Runtime implementation and non-production execution are authorized; production serving is disabled. Migration-runner implementation and marked-disposable PostgreSQL apply are authorized; production migration apply is not authorized.

**END — Physical Design v1.8**
