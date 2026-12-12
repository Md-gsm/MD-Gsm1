# Organization First-Run Bootstrap Contract — Proposal

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-12 |
| Related work | Issue #164; PR #165; PR #166 |
| Owning module | Organization |
| Status | OWNER BUSINESS DECISIONS RECORDED; APPLICATION / PHYSICAL CONTRACT ACCEPTANCE OPEN |
| Migration order | 0019 → 0020 → proposed 0029 receipt |
| SQL / DDL | NOT AUTHORIZED |
| Production apply / Runtime / G1 | NOT AUTHORIZED BY THIS DOCUMENT |

## 1. Purpose

This proposal translates the Product Owner's 2026-12-12 first-run decisions recorded in Issue #164 comment 7657715762 into one bounded Organization bootstrap command and a recoverable data contract.

It replaces the earlier undecided first-run assumptions. It does not amend the governing architecture reference, authorize SQL/DDL, expand a migration reservation, grant production runtime, or accept a release.

## 2. Accepted first-run business model

The first-run Wizard creates one shop for one installation:

1. One technical singleton Organization root is created. It is not a legal company registration or a multi-company/tenant selector.
2. One OrganizationUnit represents the shop. The shop's entered display/business name is stored in OrganizationUnit.unit_name.
3. The shop name is collected on the same Wizard page/step as the first Persian FiscalPeriod details. The UI page may collect both inputs together, but it must send them to their respective owning modules; Accounting must not persist the shop name.
4. Exactly one system-managed ACTIVE Branch is created as the technical site anchor.
5. Exactly one system-managed logical default Warehouse is created under that Branch. It is an inventory resource; it does not assert a separately operated physical warehouse.
6. No additional Branch, Warehouse, Section, Shelf or Bin is created or requested during first run. StorageLocation creation is not part of this bootstrap.
7. Do not collect legal entity name, national/economic identifiers, registered address, phone, email or other legal-company profile fields in this first-run Organization step.

The Organization root and shop OrganizationUnit belong to Migration 0020. Branch and Warehouse masters belong to Migration 0019. The 0018 History / Legal Hold / Retention scope remains separate.

## 3. Proposed system-managed initial values

The Domain requires non-empty business codes and names. The current Domain does not define canonical OrganizationStatus or OrganizationUnitStatus catalogs. The following values are therefore a concrete implementation proposal, not accepted constants:

| Resource | Proposed stable code | Proposed initial display name | Initial state |
|---|---|---|---|
| Organization root | Not applicable | No legal/business name field | ACTIVE (proposed status code) |
| Shop OrganizationUnit | SHOP | User-entered shop name | ACTIVE (proposed status code) |
| Technical Branch | MAIN | شعبه اصلی | ACTIVE (Branch.Create creates Active) |
| Logical default Warehouse | DEFAULT | انبار پیش‌فرض | ACTIVE (Warehouse.Create creates Active) |

Codes are stable system values, not user-editable Wizard inputs. The Branch and Warehouse names are system-generated labels, not additional data-entry fields. Their exact code/label constants and the Organization / OrganizationUnit status-code values must be accepted by the owning Product Owner and Organization contract before implementation. Do not silently hard-code guesses.

The first-run OrganizationUnit has no parent. No Organization legal-name, national-ID, economic-ID, address or contact columns are to be added to satisfy this workflow.

## 4. Owner Account assignment boundary

The current O20-E RecordAccess contract requires an active AccountBranchAssignment for Branch-scoped access and an independent active AccountWarehouseAssignment for Warehouse-scoped access. A Branch assignment does not imply a Warehouse assignment.

Recommended behavior: bind the single initial Owner Account to both the one Branch and the default Warehouse as part of the same first-run Organization transaction, using only the AccountId read from the verified IdentityAccess OwnerBound receipt. Never accept AccountId from the Wizard/client payload.

This recommendation is not yet an implementation authorization. The current assignment contract requires exact IdentityAccess permission, owner-binding consistency, reason, idempotency, version/concurrency controls and audit intent. Organization and IdentityAccess must accept a narrow, server-only bootstrap path for these two initial assignments; it must not become a general permission bypass or a new client-callable assignment endpoint.

Until this is accepted and implemented, the system must not claim that the initial Owner has effective Branch/Warehouse RecordAccess merely because the Branch and Warehouse exist.

## 5. One Organization-owned command and transaction

The proposed application boundary is one Organization-owned command, conceptually **CreateFirstRunOrganization**, correlated to the existing stable InstallationId and SetupOperationId from the Platform first-run lifecycle.

Its normalized business payload contains:
- the required shop display name;
- the exact verified Owner AccountId only when the initial assignments in §4 are accepted;
- the bootstrap contract/version identifier;
- the fixed, accepted system-managed resource codes and labels.

The client does not supply OrganizationId, OrganizationUnitId, BranchId, WarehouseId, AccountId, status codes, SQL, schema names or receipt data. IDs and UTC timestamps are generated by the server.

After both authorized migrations are present, this command uses one PostgreSQL connection and one transaction to create:
1. the single Organization root;
2. the shop OrganizationUnit referencing that root;
3. the single ACTIVE Branch;
4. the logical default Warehouse referencing the ACTIVE Branch;
5. the two initial Owner assignments only if §4 has been separately accepted;
6. the Organization-owned durable completion receipt.

Branch must exist before its Warehouse because the Warehouse requires an active Branch. All the above Organization-owned writes and the Organization receipt commit or roll back together. No remote call, Platform state update, Accounting write, or distributed transaction occurs inside this Organization transaction.

### 5.1 Singleton enforcement

The current physical proposal leaves canonical-root singleton enforcement open. The accepted implementation must enforce it at the PostgreSQL boundary, not by an application-only pre-check.

The recommended invariant is at most one Organization root in the installation database, enforced by a database unique constraint/index. The command must also bind the root/receipt to the same InstallationId used by Platform. A second request, another SetupOperationId, concurrent requests, or a retry after an acknowledgement loss must never create a second root.

The exact DDL form and InstallationId binding are part of the accepted 0020 physical contract. A unique expression index on a constant is one possible one-root-per-database mechanism; it is not approved SQL and must be reviewed against the final schema and restore model.

### 5.2 Durable receipt and idempotency

The recommended receipt is an Organization-owned immutable record with:
- InstallationId;
- SetupOperationId;
- step/command identity for OrganizationCreated;
- a versioned canonical request fingerprint (SHA-256);
- OrganizationId, OrganizationUnitId, BranchId and WarehouseId;
- the optional initial assignment identifiers if §4 is accepted;
- server UTC completion time and receipt/schema version.

The proposed natural uniqueness key is (InstallationId, SetupOperationId, command/step). Exact replay with the same key and same fingerprint returns the original persisted receipt and original resource identifiers. The same key with a different normalized payload returns an idempotency conflict. A different SetupOperationId after a root already exists must not create another root or a replacement receipt; it returns an explicit already-initialized / RecoveryRequired outcome for reconciliation.

The receipt should be inserted and finalized in the same transaction as the business records. There must be no committed “in progress” receipt that could falsely indicate successful creation while the records are absent.

Migration boundary and selected recommendation: keep the current 0019 and 0020 reservation scopes unchanged and give the receipt its own Organization-owned migration. WG-0 PR #169 proposes candidate Migration 0029 (`database/migrations/0029_organization_first_run_bootstrap_receipt.sql`) for the receipt table only. Its current registry status is PROPOSED — NOT RESERVED; it becomes canonical only after WG-0 review/approval and merge. Candidate 0029 depends on both 0019 and 0020. Do not author SQL, add EF mappings, or register a writer until the reservation is canonical, the physical/application contract is accepted and the separate explicit SQL-authoring authorization is recorded.

### 5.3 Crash, restart and unknown-commit recovery

PostgreSQL is the authority for whether Organization creation committed. The local Journal and Platform lifecycle are evidence/correlation aids, not substitutes for the Organization receipt.

On retry or service restart:
- same InstallationId + SetupOperationId + same fingerprint + receipt present: return the exact original receipt;
- same key + changed fingerprint: conflict; do not mutate;
- root and receipt both absent after an authoritative database read: the same operation may be retried;
- root exists but its matching receipt is absent, mismatched, corrupt or inaccessible: RecoveryRequired;
- database is unavailable or commit outcome cannot be proven: RecoveryRequired and retry only the same operation after availability returns;
- never delete committed resources, synthesize a receipt, generate a second root, or silently change SetupOperationId to escape recovery.

For competing operations, database uniqueness and transaction outcomes are authoritative. A failed/losing transaction must roll back its own receipt and partial resource inserts.

After Organization commits, Platform consumes the exact Organization receipt for the same InstallationId + SetupOperationId and records its own orchestration evidence. If that Platform acknowledgement is lost, the Organization command is replayed with the same key and returns the original receipt.

## 6. Migration dependency and execution order

The schema migration order is:

1. **0019 — Branch / Warehouse / account assignments.** Owns Branch and Warehouse masters, their explicit account assignments and local constraints.
2. **0020 — Organization core resources.** Owns organizations, organization_units, employees, employments and storage_locations; StorageLocation has a Warehouse foreign key supplied by 0019.
3. **Candidate 0029 — Organization first-run receipt only.** Proposed separately in WG-0 PR #169; depends on the resource tables supplied by both 0019 and 0020; currently PROPOSED — NOT RESERVED.

The schema order for this first-run Organization path is **0019 → 0020 → 0029**, provided WG-0 accepts and merges the 0029 reservation. Migration 0029 must not duplicate or expand tables already owned by 0019/0020. Migration 0009 remains the separate Accounting reservation and is earlier in global numeric migration order; this does not change the first-run business-data order OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated.

After both schemas exist, first-run business data is created by the single Organization transaction in §5. The command creates the Branch before its Warehouse. Migration 0009 belongs to Accounting and remains separately reserved / SQL-not-authorized. The Wizard's business-stage order remains OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated; this logical order does not itself settle a physical migration dependency for 0009.

No migration file, SQL, EF mapping, production role/grant, production apply or runtime activation is authorized by this document.

## 7. Contract decisions still required before code/persistence

- Accept or replace the proposed system code/label values in §3.
- Accept canonical Organization and OrganizationUnit status codes.
- Accept the narrow bootstrap method for the two initial Owner assignments, or explicitly defer those assignments with a safe first-use consequence.
- Accept singleton enforcement and InstallationId binding in the 0020 physical/application contract.
- Obtain WG-0 approval and merge of candidate Migration 0029 in PR #169 for the Organization-owned first-run receipt only; keep 0019 and 0020 reservation scopes unchanged.
- Accept the full transaction, idempotency, concurrency and recovery contract.
- Complete DBA / Platform / Organization / Security review of the final physical design and exact database constraints.
- Obtain the separate explicit Product Owner SQL authorization required after WG-0 custody and contract acceptance.

## 8. Required disposable PostgreSQL 18 proof

Before any production use, the exact authorized schema and adapter must prove:
- first successful creation yields exactly one root, one shop OrganizationUnit, one active Branch and one active default Warehouse;
- same-operation exact replay returns identical identifiers and one identical receipt;
- changed-payload replay conflicts;
- concurrent same-key callers do not duplicate records or receipts;
- concurrent different-key callers cannot create a second root;
- rollback leaves no partial root, unit, Branch, Warehouse, assignment or receipt;
- crash before commit permits same-operation retry;
- lost commit acknowledgement is reconciled by reading the authoritative receipt;
- root/receipt mismatch or database unavailability stays RecoveryRequired;
- repair, update, uninstall/reinstall and database restore preserve the correct InstallationId/receipt semantics;
- Linux and Windows PostgreSQL 18 disposable tests pass against the actual authorized migration, not a synthetic substitute.

## 9. Non-authorization

This proposal records accepted Product Owner business requirements and proposes one bounded technical path. It does not accept the remaining Organization contracts, alter WG-0 reservations, authorize SQL/DDL, production apply, new database principals/grants/credentials, API host registration, G1, general Runtime, LAN, Go-Live, merge or release.

**Disposition:** One shop, one technical Organization root, one shop OrganizationUnit, one system Branch and one logical default Warehouse are the accepted product shape. The chosen migration recommendation is 0019 → 0020 → candidate 0029 for the durable Organization receipt. Candidate 0029 is not yet reserved; exact system constants, initial Owner assignments and physical/application acceptance remain open.

**END — MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 v0.1**
