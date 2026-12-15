# Organization First-Run Physical Implementation and PR Plan v0.1

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-PHYSICAL-IMPLEMENTATION-PLAN-001 |
| Version / Date | 0.1 / 2026-12-15 |
| Repository baseline | Md-gsm/MD-Gsm1, main at 1b87727514e2b246bbffc18e6004ab6418fff580 |
| Governing Product contract | MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.0 |
| Organization business contract | MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 v0.3 |
| Related implementation | PR #172, #181, #185, #186, #187, #189, #191, #195, #201, #203, #204 |
| Tracking | Issue #164 |
| Scope | Wizard section 4: actual Organization, shop Unit, initial Branch/Warehouse and initial Owner assignments |
| Status | IMPLEMENTATION PLAN — PHYSICAL ACCEPTANCE AND SQL AUTHORIZATION OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 / Production | NOT AUTHORIZED |

## 1. Purpose and scope boundary

This document defines the implementation sequence for the Organization-owned first-run operation. It is limited to the durable creation of the Organization root, initial shop OrganizationUnit, fixed MAIN Branch, fixed DEFAULT Warehouse, the two independent initial Owner assignments, required Organization relationship history, the required local audit intent/outbox, and the immutable OrganizationCreated receipt.

It does not implement Accounting FiscalPeriod persistence, Platform lifecycle persistence, the Completed transition, Login, Dashboard, Host activation, production deployment or Go-Live. Those are separate first-run stages under Issue #164.

This is a technical implementation plan, not a physical-contract acceptance, migration reservation, SQL authorization, production database authorization or permission grant.

## 2. Source facts verified on current main

The following source-backed facts determine the sequence and must not be reimplemented as new product decisions:

1. Wizard v1.0 defines exactly six inputs. Organization owns only Shop name and persists it as OrganizationUnit.unit_name. Owner username/password/recovery email/display name belong to IdentityAccess; fiscal year belongs to Accounting.
2. Organization Bootstrap Contract v0.3 records the accepted fixed values: Organization ACTIVE; one SHOP OrganizationUnit named from the input and ACTIVE; one MAIN Branch named «شعبه اصلی» and Active; one DEFAULT logical Warehouse named «انبار پیش‌فرض» and Active.
3. The first Owner receives two distinct active assignments: AccountBranchAssignment for MAIN and AccountWarehouseAssignment for DEFAULT. A Branch assignment does not imply Warehouse access.
4. PR #172 and #181 provide the Application input, command, immutable receipt/result and installation-wide reconciliation contracts. They do not provide a production PostgreSQL Writer or durable receipt store.
5. PR #185 provides transaction-scoped Owner binding evidence; PR #186 provides the local Setup continuation proof; PR #187/#189 preserve the BOOTSTRAP_ONLY catalog and ordinary-path hard-deny. PR #201 implements the opaque one-use local proof and transaction-bound IdentityAccess capability.
6. The current source contains BootstrapOnlyTransactionAuthorizationEvaluator, but the current Organization service port has no production implementation. PR #208 is currently OPEN/DRAFT at `567b3d890a4d33776dcc34263544a72ab5385cc1`; it prepares conditional DI registration only, has no submitted review, and does not create an Organization consumer or activate a route.
7. PostgresOrganizationUnitOfWork already creates one READ COMMITTED transaction and deliberately does not retry an uncertain COMMIT. Organization History, Legal Hold and Retention adapters use the caller's existing transaction.
8. The PostgreSQL 18 Linux/Windows engine-mechanics evidence in PR #193/#195 proves advisory-lock and transaction engine behavior only. It is not proof of a first-run Organization Writer, receipt table or integrated FR-01–FR-10.
9. Migration 0018 is installed for append-only relationship history, Legal Hold and Retention evidence. It explicitly excludes Organization source Outbox.
10. Migrations 0019 and 0020 are canonical reservations but remain SQL-not-authorized. Migration 0029 was reserved by PR #203, which received final independent approval and merged to main at `88fde14344f4a1ad6c4ed84b6b49484ba24bb389` on 2026-12-14; its registry row is now canonical but still SQL-not-authorized. No SQL file for 0019/0020/0029 is present on current main. Accounting Migration 0009 is separately reserved as `RESERVED — SQL NOT AUTHORIZED YET`; the First-Run fiscal-period write is not implemented by this Organization plan.
11. The Organization Audit Event/Outbox Contract v0.3 remains a proposal. PR #210 (OPEN/DRAFT, head `03df8e8259e4baf1a68b242da12a8bd9f42fce73`) proposes adoption of AuditSecurity Source Outbox v1.0; PR #212 (OPEN/DRAFT, head `ee2211353e8f2ccaff9afada55c8887369fd292c`) proposes the first-run History/Audit fact mapping. Neither has a submitted review. AuditSecurity/Platform/Organization/Security acceptance and the production Organization Outbox adapter remain open.

## 3. Accepted first-run data shape

The Organization command creates exactly these first-run records:

| Record | Count | Values / ownership |
|---|---:|---|
| Organization root | 1 | Organization-owned technical singleton; ACTIVE |
| OrganizationUnit | 1 | Code SHOP; entered Shop name; ACTIVE; no parent |
| Branch | 1 | Code MAIN; name «شعبه اصلی»; Active |
| Warehouse | 1 | Code DEFAULT; name «انبار پیش‌فرض»; Active; parent BranchId = MAIN |
| AccountBranchAssignment | 1 | Verified initial Owner AccountId → MAIN |
| AccountWarehouseAssignment | 1 | Verified initial Owner AccountId → DEFAULT |

No Employee, Employment, StorageLocation, Section, Shelf, Bin, invoice, financial document, voucher, balance, stock quantity or stock movement is created by this command.

The command and server generate all resource IDs and timestamps. The client does not supply OrganizationId, OrganizationUnitId, BranchId, WarehouseId, AccountId, assignment IDs, statuses, codes, authorization mode or receipt contents.

## 4. Physical migration ownership map

### 4.1 Migration 0019 — Branch, Warehouse and assignments

Sole owner: Organization.

Bounded objects:
- Branch master;
- Warehouse master with restrictive reference to Branch;
- AccountBranchAssignment current-state records;
- AccountWarehouseAssignment current-state records;
- only their local checks, foreign keys, uniqueness/partial indexes and no-physical-delete enforcement.

The AccountId values remain opaque UUID references. No foreign key, query or write into IdentityAccess private tables is permitted. The Branch and Warehouse schema must remain consistent with the accepted Organization Domain model and physical design v1.7.

Migration 0019 must not add OrganizationUnit, Employee, Employment, StorageLocation, relationship history, Outbox, IdentityAccess records, roles, grants, principals or credentials.

### 4.2 Migration 0020 — Organization core resources

Sole owner: Organization.

Bounded objects:
- organizations;
- organization_units;
- employees;
- employments;
- storage_locations, referencing the Warehouse supplied by 0019.

For first run, only organizations and organization_units are populated. Employee, Employment and StorageLocation tables remain empty. No legal-company identity, national/economic identifier, contact, address or phone fields are added for this workflow.

The existing physical proposal v0.1 must be reconciled with the following first-run invariant before SQL:
- at most one Organization root exists in the installation database;
- OrganizationUnit code SHOP is unique within that root;
- the one first-run SHOP unit has no parent and carries the entered shop name;
- the root creator/actor is the Owner AccountId obtained through the trusted IdentityAccess binding result, not a client field.

### 4.3 Migration 0029 — OrganizationCreated receipt only

Sole owner: Organization. WG-0 has reserved the slot as RESERVED — SQL NOT AUTHORIZED.

The receipt is one immutable Organization-owned row and is inserted last in the same Organization transaction as all first-run business records and required evidence.

Required logical fields:
- ReceiptId;
- InstallationId;
- SetupOperationId;
- StepCode = OrganizationCreated;
- ContractVersion;
- canonical SHA-256 payload fingerprint;
- OrganizationId;
- OrganizationUnitId;
- BranchId;
- WarehouseId;
- verified OwnerAccountId;
- AccountBranchAssignmentId;
- AccountWarehouseAssignmentId;
- server UTC commit timestamp.

The database must enforce at most one OrganizationCreated receipt per InstallationId + StepCode. The physical design must also bind one committed receipt to one Organization root; the candidate unique constraint on OrganizationId must be explicitly reviewed and accepted before SQL. A receipt keyed only by InstallationId + SetupOperationId + StepCode is insufficient because it would allow a second SetupOperationId to create a second receipt for the same installation.

The receipt must be immutable at the PostgreSQL boundary. Reuse of Migration 0018's existing append-only trigger functions is the preferred design candidate, subject to WG-0/DBA confirmation that the dependency and trigger scope are included in the reserved receipt-only migration.

Migration 0029 must not create an IdentityAccess consumption row, an Outbox table, a role/grant, a new principal or any Organization business master already owned by 0019/0020.

### 4.4 Migration 0018 — existing relationship history

Migration 0018 already owns the append-only relationship_history and typed relationship_history_changes records. The Writer must use the existing PostgresOrganizationHistoryStore and the same caller-owned transaction; it must not create a second history ledger.

The first-run transaction must append the accepted initial resource and assignment history facts. The assignment events use the accepted PRODUCT_OWNER_DIRECT attribution mode only for the two bounded Owner assignment records. This is not an IdentityAccess permission or Role grant.

## 5. Installation singleton and receipt binding

The Organization Domain root currently has no InstallationId property. Do not silently add an InstallationId domain field or a legal/business identity field to Organization.

Preferred physical model for review:
1. organizations is a technical singleton in the one-installation database. Migration 0020 must enforce at most one row at the database boundary, not by an application pre-check only.
2. Migration 0029 stores the trusted InstallationId and SetupOperationId on the OrganizationCreated receipt and references the one Organization root and all first-run resource/assignment IDs.
3. Migration 0029 enforces one receipt per InstallationId + StepCode and one receipt per Organization root.
4. Platform's OwnerBound and SetupOperation correlation is checked against the exact receipt before the Wizard may advance.
5. If a restored database carries a root/receipt bound to another InstallationId, the current installation must enter RecoveryRequired; it must not create a second root or overwrite the old receipt.

The exact singleton index and receipt uniqueness DDL are proposals only. Organization, Platform, WG-0, DBA and Security must accept the physical form before authoring SQL.

## 6. Required audit-intent/outbox dependency

Issue #164's accepted first-run transaction order includes both immutable Organization history and local audit intent/outbox before the OrganizationCreated receipt.

Migration 0018 does not contain an Outbox. Migrations 0019, 0020 and the reserved 0029 receipt-only scope also exclude Outbox. Organization Audit Event/Outbox Contract v0.3 remains a proposal and does not establish an accepted production table, canonical envelope, retry/quarantine semantics, worker identity or durable AuditSecurity ACK boundary.

Therefore:
- do not claim that relationship_history is a substitute for the local outbox;
- do not add an Outbox table to 0019, 0020 or 0029;
- before Writer implementation, Organization + Platform + AuditSecurity + Security must accept the source-local Outbox contract and WG-0 must reserve a separate Organization-owned migration slot;
- the SQL for that separate slot will require its own explicit Product Owner SQL authorization after physical acceptance and custody review;
- until then, the end-to-end Writer PR remains blocked because the accepted atomic transaction cannot omit this required participant.

No migration number is selected or guessed for the Outbox.

## 7. Security and transaction protocol

The single first-run Organization command follows the Product Owner's accepted bounded order in Issue #164:

1. Before opening PostgreSQL, Infrastructure verifies the authenticated one-use local continuation through #186. Pipe, Windows-token, Journal and filesystem work is completed before DB locks.
2. Begin one Organization-owned PostgreSQL READ COMMITTED transaction.
3. Derive and acquire the accepted transaction-level advisory lock from the trusted server InstallationId. Use the fixed versioned namespace and server-derived signed 64-bit key; never accept a client-selected lock key.
4. Reconcile the authoritative OrganizationCreated receipt and root state. Exact committed replay is read-only. Same-operation changed payload is IdempotencyConflict. Another operation after initialization is AlreadyInitialized/RecoveryRequired. Root/receipt mismatch or inaccessible evidence is RecoveryRequired.
5. Only when no committed root/receipt exists, invoke the dedicated IdentityAccess evaluator. It consumes the local proof and independently resolves #185 through the trusted IdentityAccess contract on the same connection/transaction.
6. Verify exact InstallationId + SetupOperationId + AccountId correlation, current contract versions, exact BOOTSTRAP_ONLY key/mode, fixed MAIN/DEFAULT scope and canonical fingerprint. Consume the returned transaction-bound capability before any Organization insert.
7. Insert Organization root, SHOP Unit, MAIN Branch, DEFAULT Warehouse, then the two independent active Owner assignments.
8. Append all required Organization-owned relationship-history records and the accepted source-local audit intent/outbox records in this same transaction.
9. Insert the immutable OrganizationCreated receipt last.
10. Commit. After commit, Platform may consume the exact receipt; no Platform state write, Accounting write, remote network call or distributed transaction occurs inside the Organization transaction.

The Product Owner accepted READ COMMITTED and the bounded lock order for this one command. This is not acceptance of a global Platform lock order. Numeric lock/statement/transaction deadlines and a commit budget remain subject to measured PostgreSQL 18 evidence; no unmeasured timeout value is invented here.

## 8. Recovery invariants

| Database evidence | Required outcome |
|---|---|
| No root and no receipt; same operation and fresh proofs | The same operation may execute |
| Exact receipt for same installation, operation, Owner and fingerprint | Return original receipt and IDs as Replayed |
| Same operation but changed fingerprint/Owner/version/step | IdempotencyConflict; no mutation |
| Receipt exists for another SetupOperationId | AlreadyInitialized / RecoveryRequired |
| Root exists without matching receipt | RecoveryRequired |
| Receipt exists but referenced resource/assignment is missing or mismatched | RecoveryRequired |
| Database unavailable or COMMIT outcome unknown | Read-only reconciliation after reconnect; never assume rollback |
| Missing/mismatched local or database proof | Deny/RecoveryRequired before any Organization insert |

No destructive compensation, synthesized receipt, replacement SetupOperationId, duplicate root or automatic assignment repair is permitted.

## 9. Ordered PR delivery plan

GitHub PR numbers for future work are assigned only when each change is actually opened. The following labels are execution order, not reserved PR numbers.

| Order | Planned PR | Scope | Hard dependency / merge gate |
|---:|---|---|---|
| 1 | First-run BOOTSTRAP_ONLY composition registration | Conditional scoped registration of the existing evaluator; tests prove no registration without DB and scoped registration with DB | PR #208 is OPEN/DRAFT at `567b3d890a4d33776dcc34263544a72ab5385cc1`; fresh independent review and Product Owner acceptance; still no consumer/route |
| 2 | Organization first-run physical contract acceptance | Reconcile and accept 0019/0020/0029 physical boundaries, root singleton, InstallationId/receipt binding, local constraints and 0018 history integration | PR #211 is OPEN/DRAFT at `91afed757345660ca5088c183891a893d3da2122`; Organization + Platform + DBA + Security review; no SQL |
| 3 | First-run History/Audit fact mapping | Accept exact initial resource/assignment history facts, typed values, operation codes, actor/subject/approver attribution, event taxonomy and idempotency mapping | PR #212 is OPEN/DRAFT at `ee2211353e8f2ccaff9afada55c8887369fd292c`; Organization + AuditSecurity + Platform + Security acceptance; proposal only |
| 4 | Organization local AuditIntent/Outbox contract adoption and WG-0 reservation | Finalize source-local envelope, EventId/hash mapping, transaction interface, ACK/retry/quarantine/worker boundaries and pending-ACK policy; request a separate WG-0 slot | PR #210 is OPEN/DRAFT at `03df8e8259e4baf1a68b242da12a8bd9f42fce73`; depends on accepted #212 mapping and cross-owner acceptance; no slot guessing and no SQL |
| 5 | Migration 0019 — Branch/Warehouse/assignments | Implement only the already-reserved 0019 schema and its constraints/triggers/indexes | Exact accepted physical contract, WG-0 custody and separate explicit SQL authorization |
| 6 | Migration 0020 — Organization core | Implement only organizations/units/employees/employments/storage_locations and accepted singleton constraint | 0019 merged; exact accepted physical contract and separate explicit SQL authorization |
| 7 | Migration 0029 — OrganizationCreated receipt | Implement receipt table, installation-wide and Organization-root uniqueness, local FKs, immutability | 0019 + 0020 merged; 0018 dependency confirmed; separate explicit SQL authorization |
| 8 | Organization source-local Outbox migration | Implement only the separately reserved Organization Outbox schema | PR #210 accepted and merged; new WG-0 slot canonical; separate explicit SQL authorization |
| 9 | PostgresFirstRunOrganizationBootstrapService | Implement real Writer, receipt Reader, command transaction, same-transaction IdentityAccess capability consumption, resource creation, history and outbox writes; register only in an authorized composition root | All required migrations/physical contracts merged; Organization/IdentityAccess/Platform acceptance; no Host endpoint or Runtime activation |
| 10 | First-run integrated PostgreSQL 18 proof | Linux + Windows proof for real migrations and Writer, including FR-01–FR-10; catalog/ACL/commit evidence and source checksum verification | PR 9 source exact SHA; disposable marker-verified DB only; independent review and Product Owner exact-SHA acceptance |

### 9.1 Migration PR acceptance

Each migration PR must independently:
- preserve the canonical Migration Registry and checksum rules;
- prove migration apply-once and no-op-on-repeat;
- prove rollback on invalid preconditions and failed DDL transaction;
- verify exact constraints, foreign keys, indexes, trigger behavior and effective ACL without expanding principals or privileges;
- run on PostgreSQL 18 Linux and Windows disposable databases;
- avoid production apply, API/Host registration, Runtime, G1 and Go-Live.

### 9.2 Writer PR acceptance

The Writer PR must:
- use exactly one PostgreSQL connection and transaction;
- never call a second connection, remote service or another module's private database tables;
- use only server-generated UUIDv7 IDs and UTC timestamps;
- consume the local proof and transaction-bound IdentityAccess capability for the exact command before writes;
- create exactly one root, one SHOP Unit, one MAIN Branch, one DEFAULT Warehouse and the two independent initial assignments;
- append required Migration 0018 history and separately accepted Outbox facts in the same transaction;
- insert the OrganizationCreated receipt last;
- preserve all retry, conflict, RecoveryRequired and unknown-COMMIT rules.

### 9.3 Integrated FR proof matrix

The final integration PR must exercise the real migrations and real Writer, not synthetic substitutes:

- FR-01: same installation + same operation race; one creates, the other returns exact replay.
- FR-02: same installation + different operations race; at most one wins.
- FR-03: READ COMMITTED reconciliation after advisory-lock wait sees the winning commit.
- FR-04: stable lock key, bounded wait, blocking PIDs and lock release on commit/rollback/connection loss.
- FR-05: #185 Owner binding/Account/Claim/Challenge mutation races are serialized through the Organization transaction.
- FR-06: local proof, DB proof, InstallationId, SetupOperationId, AccountId, service instance, versions, key/mode, scope or fingerprint mismatch creates zero rows.
- FR-07: receipt uniqueness/one-shot consumption; rollback leaves no receipt or business facts.
- FR-08: root, Unit, Branch, Warehouse, assignments, history and Outbox intent roll back together.
- FR-09: lost COMMIT acknowledgement reconciles to exact original receipt and IDs.
- FR-10: timeout, deadlock, cancellation, unavailable DB and corrupt evidence remain bounded and fail closed.

All integrated tests run on PostgreSQL 18 Linux and Windows and capture source/migration SHA, DB identity/version, SQLSTATE, blocking PIDs, timing, catalog/ACL and durable before/after rows.

## 10. Explicit non-authorization

This plan:
- does not authorize SQL/DDL or EF mapping for 0019, 0020, 0029 or a future Outbox migration;
- does not change any canonical Migration Registry row or assign a new migration number;
- does not authorize production database apply, role/grant/LOGIN/credential creation or privilege expansion;
- does not create a Host route, WPF endpoint, Runtime activation, G1, LAN, production deployment, release or Go-Live;
- does not claim Section 4 complete.

**Disposition:** #203 has completed only 0029 migration-slot custody. The next safe work is to review/accept #208, #211, #212 and #210 in dependency order; obtain exact Product Owner SQL authorization for each bounded migration; then implement owner-specific migrations and durable writers. This Organization plan does not implement IdentityAccess's four owner fields or Accounting's Persian FiscalPeriod write. Accounting 0009 remains SQL-not-authorized, and the IdentityAccess/Accounting owner contracts and durable results must be completed in their own owner-scoped work. The First-Run coordinator may not report Completed until every required owner write has a durable, reconciled result.

**END — MDG-ORGANIZATION-FIRST-RUN-PHYSICAL-IMPLEMENTATION-PLAN-001 v0.1**
