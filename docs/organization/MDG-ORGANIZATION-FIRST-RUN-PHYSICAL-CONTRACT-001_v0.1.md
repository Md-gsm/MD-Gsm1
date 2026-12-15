# Organization First-Run Physical Contract — Proposal v0.1

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-15 |
| Baseline | Md-gsm/MD-Gsm1 main at `1b87727514e2b246bbffc18e6004ab6418fff580` |
| Product contract | MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.0 |
| Organization contract | MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 v0.3 |
| Related plan | MDG-ORGANIZATION-FIRST-RUN-PHYSICAL-IMPLEMENTATION-PLAN-001 v0.1 (PR #209) |
| Outbox proposal | MDG-ORGANIZATION-AUDIT-EVENT-OUTBOX-CONTRACT-001 v0.4 (PR #210) |
| Existing physical baseline | O20-E Assignment Scope Physical Design v1.7; Organization Core Resources Physical Contract v0.1 |
| Migration custody | 0019, 0020, 0029 — RESERVED — SQL NOT AUTHORIZED |
| Status | PHYSICAL CONTRACT PROPOSAL — ACCEPTANCE OPEN |
| SQL / DDL / EF mapping | NOT AUTHORIZED |
| Runtime / G1 / Production | NOT AUTHORIZED |

## 1. Purpose and precedence

This proposal reconciles the physical contracts for the Organization-owned first-run operation across reserved migrations 0019, 0020 and 0029. It binds the existing Domain model and accepted First-Run business values to database-level invariants, references, history and receipt recovery.

It is not a migration reservation, SQL authorization, physical-schema acceptance, production database authorization or runtime activation. Unaccepted physical details in this proposal remain decisions, not implementation instructions.

The Architecture Master v3.0.4 remains governing. This proposal does not revise it.

## 2. Source-backed business shape

The integrated Wizard has exactly six inputs. Organization receives only Shop name. The other five fields belong to IdentityAccess or Accounting and must not be copied into Organization tables.

The Organization command creates exactly:

| Record | Count | Initial value |
|---|---:|---|
| Organization root | 1 | Technical installation-level singleton; status ACTIVE |
| OrganizationUnit | 1 | Code SHOP; entered Shop name; ACTIVE; no parent |
| Branch | 1 | Code MAIN; «شعبه اصلی»; native OrganizationResourceStatus.Active |
| Warehouse | 1 | Code DEFAULT; «انبار پیش‌فرض»; native OrganizationResourceStatus.Active; under MAIN |
| AccountBranchAssignment | 1 | Verified initial Owner AccountId → MAIN |
| AccountWarehouseAssignment | 1 | Verified initial Owner AccountId → DEFAULT |

No Employee, Employment, StorageLocation, Section, Shelf, Bin, invoice, voucher, financial balance, stock quantity or stock movement is created by this command.

The two Owner assignments are independent. A Branch assignment never implies a Warehouse assignment. Owner AccountId comes only from the accepted IdentityAccess proof chain and never from the Wizard payload.

## 3. Physical ownership and migration boundaries

### 3.1 Migration 0019 — Branch / Warehouse / assignments

Sole owner: Organization.

Bounded tables:
- `organization.branches`;
- `organization.warehouses`;
- `organization.account_branch_assignments`;
- `organization.account_warehouse_assignments`.

Only local FKs, checks, unique/partial indexes and no-physical-delete enforcement for these four tables are in scope. No Organization/OrganizationUnit, Employee, Employment, StorageLocation, History, Legal Hold, Retention, Outbox, IdentityAccess records, grants or principals are added.

### 3.2 Migration 0020 — Organization core

Sole owner: Organization.

Bounded tables:
- `organization.organizations`;
- `organization.organization_units`;
- `organization.employees`;
- `organization.employments`;
- `organization.storage_locations`.

The StorageLocation Warehouse FK depends on the Warehouse supplied by 0019. First Run inserts only the Organization root and SHOP OrganizationUnit into 0020-owned tables. Employee, Employment and StorageLocation remain empty.

No legal-company profile, national/economic identifier, registered address, phone, email or contact fields are added for this workflow.

### 3.3 Migration 0029 — OrganizationCreated receipt

Sole owner: Organization. WG-0 reserved this receipt-only slot in PR #203; the PR merged to `main` on 2026-12-14 at commit `88fde14344f4a1ad6c4ed84b6b49484ba24bb389`. The reservation is canonical on `main` and its status remains `RESERVED — SQL NOT AUTHORIZED`; the merge grants no SQL-authoring or schema-application authority.

The reserved object is one immutable Organization-owned receipt table, its installation-wide uniqueness witness, and local integrity/index objects needed to reference the Organization root, Unit, Branch, Warehouse, verified Owner AccountId and both assignment identities.

It does not create business masters owned by 0019/0020, an IdentityAccess consumption row, source Outbox, canonical AuditSecurity ledger, role/grant, LOGIN or credential.

### 3.4 Migration 0018 — existing Organization history

Migration 0018 already owns Organization relationship history, Legal Hold and Retention evidence. It is not expanded by this proposal.

The eventual Writer must use the existing `IOrganizationHistoryWriter` / `PostgresOrganizationHistoryStore` through the same caller-owned transaction. No second History ledger or direct SQL bypass is permitted.

## 4. Root singleton and InstallationId binding

The current Organization Domain `Organization` exposes OrganizationId and OrganizationStatus; it has no InstallationId, TenantId, legal name or contact profile. The current Branch Domain has BranchId, BusinessCode, name and lifecycle status; it has no OrganizationId or OrganizationUnitId. Warehouse has WarehouseId, code, name, BranchId and lifecycle status.

Do not silently add an InstallationId field to Organization or an OrganizationUnitId FK to Branch. The current accepted product shape does not establish a Branch → OrganizationUnit relationship, and the Domain has no such relationship.

The intended installation binding is carried by trusted Platform setup context and the immutable OrganizationCreated receipt. The database is the installation's central application database; only one Organization root is allowed in that database.

**Required invariant:** at most one Organization root must be insertable at the PostgreSQL boundary, including under concurrent requests. An application pre-check alone is insufficient. The exact physical mechanism—singleton marker, unique constant-expression index or another equivalent database constraint—requires Organization / Platform / DBA acceptance before SQL.

The receipt stores trusted InstallationId + SetupOperationId. The physical contract must enforce:
1. at most one OrganizationCreated receipt per InstallationId + StepCode;
2. at most one OrganizationCreated receipt per OrganizationId;
3. the receipt references the singleton root and its one first-run SHOP Unit;
4. a different SetupOperationId cannot create a second receipt or root for the same installation;
5. a restore whose stored receipt belongs to a different InstallationId enters RecoveryRequired; it must not rebind the root.

The exact uniqueness objects and whether a further root marker is needed must be reconciled between 0020 and 0029 before SQL authoring.

## 5. Migration 0019 resource constraints

This section reconciles the existing O20-E physical policy with the approved first-run constants; it does not expand 0019's reserved table list.

### 5.1 Branch

Preserve the current Domain contract:
- server-generated UUIDv7 BranchId;
- normalized BusinessCode;
- nonblank name;
- native OrganizationResourceStatus lifecycle representation;
- positive row_version and server UTC/actor attribution required by the accepted physical design;
- Branch code unique across all lifecycle states;
- at most one ACTIVE Branch in this single-installation database;
- no physical DELETE; ARCHIVED remains terminal.

First Run creates exactly MAIN / «شعبه اصلی» / Active. Code and label are server constants, never client-selected.

### 5.2 Warehouse

Preserve the current Domain contract:
- server-generated UUIDv7 WarehouseId;
- normalized BusinessCode and nonblank name;
- restrictive local FK to the current Branch;
- native OrganizationResourceStatus lifecycle representation;
- positive row_version and server UTC/actor attribution;
- code uniqueness within its Branch across the accepted lifecycle boundary;
- no physical DELETE.

First Run creates exactly DEFAULT / «انبار پیش‌فرض» / Active, with BranchId equal to the new MAIN BranchId. Warehouse creation requires an active Branch. An active Warehouse requires an active current Branch. Branch reassignment must never silently copy, broaden or change Warehouse assignments.

### 5.3 AccountBranchAssignment

AccountId remains an opaque UUID reference. No cross-schema FK, query or write into IdentityAccess private tables is permitted.

Persist the exact AccountId + BranchId relationship, active/revoked lifecycle, server-created identity/time/actor evidence and required local constraints. At most one active assignment per AccountId + BranchId is permitted. Revocation is terminal; regrant requires a new assignment ID. Physical deletion is prohibited.

For First Run, the subject is the AccountId resolved through trusted IdentityAccess binding, never a client field.

### 5.4 AccountWarehouseAssignment

This is a distinct grant. Persist the exact AccountId + WarehouseId relationship and required lifecycle/actor/time/concurrency evidence.

At most one active assignment per AccountId + WarehouseId is permitted. It is bound to Warehouse identity; Branch access does not imply it. Warehouse and current Branch must be active and consistent at creation. Revocation is terminal; regrant requires a new ID. Physical deletion is prohibited.

For First Run, create exactly one active assignment for the verified Owner and the new DEFAULT Warehouse.

### 5.5 Assignment-to-receipt consistency

The receipt's assignment references must prove more than the mere existence of two assignment IDs.

Before SQL, Organization and DBA must accept a local physical integrity strategy that binds:
- AccountBranchAssignmentId to the exact OwnerAccountId and MAIN BranchId;
- AccountWarehouseAssignmentId to the same OwnerAccountId and exact DEFAULT WarehouseId.

A candidate is a set of local composite unique keys on assignment identity + AccountId + resource ID and matching composite foreign keys from the receipt. An equivalent accepted transactional/constraint mechanism may be proposed. An FK on AssignmentId alone is not sufficient proof of the subject/resource tuple.

The verified AccountId remains opaque; there is no FK into IdentityAccess.

## 6. Migration 0020 resource constraints

### 6.1 Organization root

Follow the existing Domain/physical proposal: OrganizationId UUIDv7 primary key, status code, positive row_version and server UTC/actor attribution. Initial status is ACTIVE. No legal entity or contact attributes are added.

The database-level singleton invariant from §4 must be part of the accepted 0020 physical contract.

### 6.2 OrganizationUnit

Follow the existing Domain contract:
- OrganizationUnitId UUIDv7 primary key;
- OrganizationId FK to the root;
- optional ParentOrganizationUnitId constrained to the same Organization;
- normalized BusinessCode UnitCode;
- required trimmed UnitName;
- status code and positive row_version;
- server UTC/actor attribution;
- unique OrganizationId + UnitCode;
- restrictive parent/root integrity and no physical DELETE.

First Run creates exactly one row: SHOP, entered Shop name, ACTIVE status, no parent. This unit is not an Organization legal-company profile.

### 6.3 Employee / Employment / StorageLocation

These tables remain in 0020 because they are part of the reserved core-resource scope. They are not populated by this command. StorageLocation references Warehouse from 0019 and preserves its existing same-Warehouse hierarchy and Section/Shelf/Bin rules. No physical location row is created during First Run.

## 7. Migration 0029 receipt contract

The receipt is immutable evidence that the Organization-owned first-run transaction committed. It is not a permission grant and does not replace IdentityAccess Owner binding or BOOTSTRAP_ONLY authorization.

### 7.1 Required logical fields

ReceiptId (UUIDv7), InstallationId, SetupOperationId, StepCode=OrganizationCreated, ContractVersion, canonical SHA-256 PayloadFingerprint, OrganizationId, OrganizationUnitId, BranchId, WarehouseId, verified OwnerAccountId, AccountBranchAssignmentId, AccountWarehouseAssignmentId and server CommittedAtUtc.

It does not store passwords, usernames, recovery email, display name, fiscal year, client-supplied actor or permission claims, or duplicated Organization business profiles.

### 7.2 Local integrity

Before SQL, WG-0 / DBA / Organization must accept local references that prove:
- OrganizationUnitId belongs to the receipt's OrganizationId;
- WarehouseId belongs to the receipt's BranchId;
- both assignment IDs identify the receipt's OwnerAccountId and exact Branch/Warehouse resources;
- the receipt is unique by InstallationId + StepCode and by OrganizationId;
- every referenced resource belongs to the same single-installation database.

Where a composite FK is not practical, the substitute must be an explicitly accepted same-transaction trigger or equivalent database-enforced mechanism. An application-only pre-check cannot replace required database integrity.

### 7.3 Immutability

The receipt must reject UPDATE, DELETE and TRUNCATE for ordinary application and worker identities. Its identity, correlation, fingerprint, resource/assignment references and commit time cannot be rewritten.

Migration 0018 has Organization-owned append-only guard functions. Reusing `organization.reject_immutable_row_mutation()` and `organization.reject_immutable_truncate()` for 0029 is only a candidate: WG-0/DBA must confirm that the function dependency, effective privileges and trigger scope are included in 0029's reserved boundary. If not, the 0029 reservation must be amended to include receipt-specific guard functions before SQL authoring. Do not silently expand the current reservation.

## 8. First-Run History through Migration 0018

The accepted first-run transaction order includes immutable Organization relationship history. The existing `OrganizationHistoryRecord` contract requires a server EventId, actor, optional subject/approver, approval mode, resource, lowercase dot-separated operation code, reason, UTC times, positive aggregate version, idempotency key, correlation ID and at least one typed OrganizationHistoryChange.

The detailed six-fact candidate mapping is maintained in companion PR #212 (`MDG-ORGANIZATION-FIRST-RUN-HISTORY-EVENT-CONTRACT-001 v0.1`). The mapping below summarizes the exact currently proposed resource kinds, code grammar and field serialization; it is not an Organization acceptance or permission to implement the Writer.

| Resource | ResourceKind value | Candidate operation code | Typed after-values | Approval mode |
|---|---:|---|---|---|
| Organization root | 1 | `organization.first.run.root.created` | `StatusCode=ACTIVE` | NotRequired |
| SHOP OrganizationUnit | 2 | `organization.first.run.shop.unit.created` | `BusinessCode=SHOP`; `Name=normalized ShopDisplayName`; `StatusCode=ACTIVE` | NotRequired |
| MAIN Branch | 5 | `organization.first.run.main.branch.created` | `BusinessCode=MAIN`; `Name=شعبه اصلی`; `StatusCode=1` | NotRequired |
| DEFAULT Warehouse | 6 | `organization.first.run.default.warehouse.created` | `BusinessCode=DEFAULT`; `Name=انبار پیش‌فرض`; `BranchId=actual MAIN BranchId in lowercase D format`; `StatusCode=1` | NotRequired |
| AccountBranchAssignment | 8 | `organization.first.run.owner.branch.assignment.created` | `AccountReference=verified OwnerAccountId in lowercase D format`; `BranchId=actual MAIN BranchId in lowercase D format`; `AssignmentStatus=1` | ProductOwnerDirect |
| AccountWarehouseAssignment | 9 | `organization.first.run.owner.warehouse.assignment.created` | `AccountReference=verified OwnerAccountId in lowercase D format`; `WarehouseId=actual DEFAULT WarehouseId in lowercase D format`; `AssignmentStatus=1` | ProductOwnerDirect |

### 8.1 Exact 0018 compatibility requirements

- The six operation codes must pass both the current .NET `OrganizationHistoryRecord` validator and Migration 0018's PostgreSQL CHECK: lowercase dot-separated ASCII segments, each beginning with `a-z` and continuing only with `a-z` or `0-9`. Underscores, hyphens, uppercase characters and empty segments are invalid.
- The allowed field codes are existing enum values only: `StatusCode=1`, `BusinessCode=2`, `Name=3`, `BranchId=12`, `WarehouseId=13`, `AccountReference=15`, `AssignmentStatus=16`. No new History field code or untyped JSON before/after blob is proposed.
- Organization and OrganizationUnit status strings are exactly `ACTIVE`. Branch/Warehouse use `OrganizationResourceStatus.Active=1`; assignments use `AssignmentStatus.Active=1`; serialize those numeric enum values as invariant-culture decimal text `1`, not localized text or enum member names.
- UUID typed scalar values use the server-generated canonical lowercase `Guid.ToString("D")` representation. The IDs are generated by the owning command; the values are never supplied by the Wizard.
- Each of the six records has its own server-generated UUIDv7 EventId and resource identity. The EventId is not the ResourceId.
- The actor of all six records is the verified Owner AccountId. Root/Unit/Branch/Warehouse use `NotRequired` with null Subject and Approver. The two assignments use `ProductOwnerDirect`, Subject = the same verified Owner AccountId and null Approver; actor may equal subject only for these two resource kinds.
- Candidate reasons are fixed, non-PII source constants: `Initial Organization resources created by the attended first-run setup operation.` for the first four facts and `Initial Owner resource assignment approved by the Product Owner first-run policy.` for the assignments. They are proposals pending Organization acceptance.
- Candidate one-operation correlation uses the trusted SetupOperationId as CorrelationId and one server UTC operation timestamp for OccurredAtUtc/EffectiveAtUtc across all six records. Each new aggregate starts at version 1 only after Organization confirms that its physical row_version also starts at 1.
- The command idempotency key remains the existing v2 Application key: `setup.organization.created.v2:{InstallationId:D}:{SetupOperationId:D}`. A candidate resource History key appends `:history:{ResourceKind-invariant-decimal}:{ResourceId:D}`, matching 0018's uniqueness on resource kind + resource ID + idempotency key. Exact derivation and initial aggregate version remain subject to Organization acceptance.

The two assignment history records preserve actor and subject (they may be the same verified Owner), mode `PRODUCT_OWNER_DIRECT`, reason, correlation and idempotency. No second approver is used for this bounded policy. This is Organization history attribution, not an IdentityAccess Role or Permission grant.

No History table, direct SQL bypass, duplicate ledger or migration 0018 change is included. The existing History writer must append all six records through the caller-owned transaction.

## 9. Cross-migration dependencies and order

The first-run physical dependency sequence is:
1. 0018 already supplies immutable relationship history / Legal Hold / Retention.
2. 0019 supplies Branch / Warehouse / both assignments.
3. 0020 supplies Organization / OrganizationUnit and remaining Organization core tables; StorageLocation depends on Warehouse from 0019.
4. 0029 supplies OrganizationCreated receipt and depends on all referenced 0019/0020 resources. Any 0018 immutable-trigger-function reuse adds an explicit 0018 dependency that must be recorded and accepted.

No migration may absorb another migration's reserved business objects. No file may be added under `database/migrations/` until physical-contract acceptance, WG-0 custody and separate explicit SQL authorization are satisfied.

## 10. PostgreSQL 18 proof required before physical acceptance

Disposable PostgreSQL 18 Linux and Windows proof against the eventual actual schema/Writer must demonstrate:

- database-level rejection of a second Organization root, including two independent concurrent sessions;
- exactly one SHOP Unit, no parent, unique code and accepted name;
- one active MAIN Branch and one DEFAULT Warehouse attached to that Branch;
- Branch assignment alone never yields Warehouse assignment;
- assignment uniqueness, terminal revocation, no physical DELETE and receipt tuple integrity;
- exact same InstallationId + SetupOperationId + fingerprint replay returns original IDs/receipt;
- same operation with changed payload/Owner/version conflicts;
- another SetupOperationId after initialization returns AlreadyInitialized / RecoveryRequired;
- at most one receipt per InstallationId + OrganizationCreated step and per Organization root;
- root without receipt, receipt without a referenced row, wrong Unit/root, wrong Warehouse/Branch or wrong assignment subject/resource fails closed;
- receipt UPDATE/DELETE/TRUNCATE is rejected;
- lost COMMIT acknowledgement reconciles from authoritative receipt without duplicate rows;
- failures at each participant roll back root, Unit, Branch, Warehouse, both assignments, all 0018 History rows and 0029 receipt;
- same-key races produce one resource set and one receipt; different-key races cannot create a second root/receipt.

Evidence records exact source and migration SQL SHA, PostgreSQL version, database identity/effective privileges, independent backend PIDs, SQLSTATE, blocking PIDs, constraint outcomes and before/after durable rows. All targets must be disposable and marker-verified.

## 11. Acceptance gates before SQL

| Boundary | Required decision |
|---|---|
| Product Owner | Confirm the complete first-run physical mapping without new Wizard inputs or changes to accepted constants |
| Organization | Accept 0019/0020/0029 row shapes, initial history facts/operation codes/version rules and singleton/receipt invariants |
| Platform | Accept installation database singleton semantics, InstallationId/restore binding and coordination with durable setup lifecycle |
| IdentityAccess | Confirm AccountId stays opaque; no Role/Permission grant or private-table access is added |
| DBA / WG-0 | Accept dependency order, constraints, composite tuple integrity, immutability functions/triggers, object ownership and effective ACL |
| Security / Architecture | Independently review proof composition, append-only receipt, concurrency, migration boundaries and restore/recovery behavior |

The Product Owner is the sole final project acceptance authority. Independent review reports technical findings and exact-SHA status; it does not itself authorize SQL.

## 12. Ordered downstream PRs

This is a proposed execution order, not a reservation of future PR numbers:
1. This physical-contract proposal (documentation only).
2. A controlled successor after recorded Organization, Platform, DBA, Security and WG-0 decisions; v0.1 must be preserved unchanged before any successor edit.
3. Migration 0019 SQL PR only after physical acceptance and separate explicit SQL authorization.
4. Migration 0020 SQL PR only after 0019 is canonical/merged and 0020 acceptance plus separate SQL authorization.
5. Migration 0029 SQL PR only after 0019/0020 are canonical/merged and receipt-reference/uniqueness/immutability shape plus separate SQL authorization.
6. Separate Outbox slot reservation/SQL PRs following Outbox adoption v0.4; do not extend 0019/0020/0029.
7. Organization Writer PR only when all required physical objects and the accepted Outbox boundary are real.
8. Integrated PostgreSQL 18 proof PR with actual migrations and Writer on Linux/Windows.

## 13. Explicit non-authorization

This proposal does not authorize SQL/DDL or EF mappings for 0019/0020/0029 or a future Outbox migration; assign/reserve a new migration number; add InstallationId, OrganizationUnitId-to-Branch or other new Domain properties; add cross-schema FK/private IdentityAccess access; create/broaden permissions, roles, grants, principals, LOGINs or credentials; register a Writer, Host route, API/Desktop endpoint, worker or Runtime; or authorize G1, production apply, LAN, release or Go-Live.

**Disposition:** the accepted first-run values and Application receipt contract are ready to be reconciled into a physical design, but 0019/0020/0029 require this physical contract and explicit acceptance before SQL. Keep every migration and runtime path fail-closed.

**END — MDG-ORGANIZATION-FIRST-RUN-PHYSICAL-CONTRACT-001 v0.1**
