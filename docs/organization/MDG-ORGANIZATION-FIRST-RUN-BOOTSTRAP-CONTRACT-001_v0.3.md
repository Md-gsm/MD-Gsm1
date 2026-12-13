# Organization First-Run Bootstrap Contract

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 |
| Version / Date | 0.3 / 2026-12-13 |
| Supersedes | v0.2 for accepted initial system constants and first-Owner assignment policy; v0.2 remains archived unchanged for traceability |
| Governing Product contract | MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.0 |
| Related work | Issue #164; PRs #167, #170, #176, #171, #172, #181, #182 |
| Owning module | Organization |
| Status | Product Owner accepted initial constants and first-Owner assignment policy on 2026-12-13; IdentityAccess/Organization technical acceptance, physical contract, WG-0 and implementation gates remain open |
| Schema proposal | 0019 → 0020 → candidate 0029 receipt |
| SQL / DDL | NOT AUTHORIZED |

## 1. Purpose and precedence

This proposal defines Organization's part of the one integrated first-run Wizard. The six-input form, ownership, fiscal-year handling, financial-data boundary and post-Completed Login hand-off are governed by the unified Product contract v1.0. This document does not add fields to that form or create a separate Organization page/wizard.

This proposal records accepted business shape and a bounded technical recommendation. It does not amend the governing architecture reference, authorize SQL/DDL, reserve a migration, authorize production apply, grant Runtime/LAN access, or accept release/Go-Live.

## 2. Organization's single input and module boundary

The unified form contains exactly six inputs. Organization owns exactly one of them: **Shop name**.

- The required Shop name is persisted as `OrganizationUnit.unit_name`.
- The other five fields (Owner username, Owner password, recovery email, display name, fiscal year) are not Organization inputs and must not be copied into Organization tables.
- The recovery email remains owned by IdentityAccess. It is not a legal-company contact profile and is not stored by Organization.
- Organization does not collect legal entity/company name, national/economic identifiers, registered address, phone, company email/contact details, Branch/Warehouse choices, fiscal-period dates, fiscal-period Label or Code.
- The shop name and fiscal-year selection appear in the same one logical form. Organization and Accounting receive their respective values through separate module-owned commands; neither module receives or persists the other module's business input.

The Organization root and shop OrganizationUnit belong to Migration 0020. Branch and Warehouse masters belong to Migration 0019. The 0018 History / Legal Hold / Retention scope remains separate.

## 3. Accepted first-run business shape

The first-run Wizard creates one shop for one installation:

1. One technical singleton Organization root. It is not a legal company registration, a tenant selector or a multi-company profile.
2. Exactly one OrganizationUnit represents the shop. Its `unit_name` is the user-entered Shop name.
3. Exactly one system-managed ACTIVE Branch is created as the technical site anchor.
4. Exactly one system-managed logical default Warehouse is created under that Branch. It is an inventory resource; it does not assert a separately operated physical warehouse.
5. No additional Branch, Warehouse, Section, Shelf or Bin is created or requested during first run. StorageLocation creation is not part of this bootstrap.
6. No Organization legal-name, national-ID, economic-ID, address or contact columns are to be added for this workflow.

This contract does not create invoices, vouchers, balances, stock movements, stock quantities or other economic activity. See Product contract v1.0 §6.

## 4. Accepted system-managed initial values — Product Owner decision 2026-12-13

The Product Owner accepted the following exact initial values for the single-installation first-run workflow. These are server-managed constants, not customer inputs. No separate Branch/Warehouse choice or extra Wizard field is introduced.

| Resource | Accepted stable code | Accepted initial display name | Initial state / representation |
|---|---|---|---|
| Organization root | Not applicable; the Domain has no root code/name field | No legal/business name field | `OrganizationStatus.Create("ACTIVE")` |
| Shop OrganizationUnit | `SHOP` | User-entered shop name, stored in `unit_name` | `OrganizationUnitStatus.Create("ACTIVE")` |
| Technical Branch | `MAIN` | `شعبه اصلی` | `OrganizationResourceStatus.Active` |
| Logical default Warehouse | `DEFAULT` | `انبار پیش‌فرض` | `OrganizationResourceStatus.Active` |

The accepted `ACTIVE` text values apply only to the Organization and OrganizationUnit code value objects. Branch and Warehouse use the existing native `OrganizationResourceStatus.Active` enum; no parallel free-form status catalog is introduced for them. The Domain constructors for Branch and Warehouse already initialize them as Active.

The accepted BusinessCode values are `SHOP`, `MAIN` and `DEFAULT`. System-managed names/codes are not editable by the customer during setup. The Shop name remains the sole Organization-owned customer input. The first-run OrganizationUnit has no parent.

This decision accepts Product values only. It does not authorize implementation against an unaccepted schema, permission catalog, role mapping, production database or runtime.

## 5. Initial Owner assignment boundary — Product Owner policy accepted; technical gates open

The Product Owner accepted the first-run behavior: the initial Owner receives **two distinct active assignments**—one `AccountBranchAssignment` for the one Branch and one `AccountWarehouseAssignment` for the default Warehouse. The two assignments are independent; Branch assignment never implies Warehouse access.

Both assignments are part of the same Organization-owned first-run transaction as the Organization root, shop OrganizationUnit, Branch, Warehouse and OrganizationCreated receipt. They are not separate client-callable assignment requests and are not created by IdentityAccess or Platform.

The subject AccountId must come only from the authoritative IdentityAccess `OwnerBound` receipt for the same InstallationId + SetupOperationId. The client/Wizard payload must never supply AccountId, actor, role, permission, approval mode or assignment IDs. The server generates assignment IDs and records the assignment reason, correlation, expected version, immutable history and local audit intent required by the accepted Organization assignment contract. The exact permission key for this operation is `organization.bootstrap.assign_initial_owner_resources`, accepted as `BOOTSTRAP_ONLY` by PR #187 and isolated in the known-but-not-role-grantable catalog by PR #189. It is not a Role grant, Owner default-grant or User Grant/Deny. The two normal IdentityAccess contract evaluators and both PostgreSQL-backed normal permission lookups hard-deny this key. `PRODUCT_OWNER_DIRECT` remains only the Organization assignment approval/audit-attribution mode; it is not an IdentityAccess role or permission grant.

The narrow direct-owner policy is `PRODUCT_OWNER_DIRECT`, aligned with Organization assignment logical design v0.7 and physical design v1.7:
- It applies only to the exact installation-scoped immutable Product Owner binding and the same AccountId; the authenticated/server-validated principal and Owner binding must agree.
- It removes only the second-approver requirement and the self-assignment restriction for this bounded Branch/Warehouse assignment operation.
- It does **not** bypass the dedicated `BOOTSTRAP_ONLY` evaluator decision bound to both trusted proofs, active Branch/Warehouse validation, idempotency, expected aggregate version, concurrency control, transaction consistency, immutable history, local audit intent, or RowScope. This evaluator remains a pre-login one-shot path; normal Session/Role/DB permission paths continue to deny the key.
- The audit attribution must preserve actor and subject (they may be the same AccountId), reason, idempotency/correlation and approval mode `PRODUCT_OWNER_DIRECT`.
- It is a one-time first-run server-side path, not a general permission bypass, broad bootstrap dispatcher, SuperAdmin/System Manager exception or new public/client-callable endpoint.

The Product Owner's business-policy decision is accepted. This pre-login first-run operation is not authorized through an ordinary authenticated Session or Role-grant path. The exact command key is the already owner-approved `organization.bootstrap.assign_initial_owner_resources` in `BOOTSTRAP_ONLY` mode. PR #189 implements only catalog isolation and hard-deny on the ordinary IdentityAccess and PostgreSQL permission paths; it does not implement a positive authorization route. A future positive decision may come only from a dedicated server-side one-shot evaluator, separately accepted and implemented after all of the following are checked together: (a) the local Setup continuation proof from PR #186 for the exact InstallationId + SetupOperationId and current authenticated Windows logon session; (b) the transaction-scoped IdentityAccess Owner Binding decision and matching O-46 Claim from PR #185 for the same InstallationId + SetupOperationId + AccountId; (c) the exact `BOOTSTRAP_ONLY` command, fixed MAIN Branch + DEFAULT Warehouse resource scope, and normalized payload fingerprint; and (d) atomic one-time consumption in the same Organization-owned transaction as the root, shop unit, Branch, Warehouse, both Owner assignments and `OrganizationCreated` receipt. The evaluator and consuming Organization handler are not implemented or activated by this document or PR #189. The `OwnerBound` receipt identifies the subject AccountId but does not itself grant Organization permission or prove an authenticated live session. If any proof, scope or correlation is missing or inconsistent, the result must be Deny/RecoveryRequired; assignments must not be fabricated or bypassed and setup must not be declared complete.

## 6. One Organization-owned command and transaction

The proposed application boundary is one Organization-owned command, conceptually **CreateFirstRunOrganization**, correlated to the stable InstallationId and SetupOperationId from the Platform lifecycle.

Its normalized business payload contains:
- the required Shop name only;
- the bootstrap contract/version identifier;
- the fixed system-managed codes and labels accepted in §4;
- the exact Owner subject AccountId read only from the authoritative OwnerBound receipt, used solely for the two §5 assignments and only when the transaction-scoped IdentityAccess authorization gate is satisfied.

The client does not supply OrganizationId, OrganizationUnitId, BranchId, WarehouseId, AccountId, status codes, SQL, schema names or receipt data. IDs and UTC timestamps are generated by the server. No Owner password, username, recovery email, display name or FiscalPeriod data is written by Organization.

After the authorized migrations and physical/application contract are in place, this command uses one PostgreSQL connection and one transaction to create:
1. the single Organization root;
2. the single shop OrganizationUnit referencing that root;
3. the single ACTIVE Branch;
4. the logical default Warehouse referencing the ACTIVE Branch;
5. the two initial Owner assignments under the accepted §5 policy, only when all IdentityAccess transaction-scoped authorization/binding checks pass;
6. the Organization-owned durable completion receipt.

Branch must exist before its Warehouse because the Warehouse requires an active Branch. All Organization-owned writes and the Organization receipt commit or roll back together. No remote call, Platform state update, Accounting write, or distributed transaction occurs inside this Organization transaction.

### 6.1 Singleton enforcement

The accepted implementation must enforce at most one Organization root at the PostgreSQL boundary, not by an application-only pre-check. It must bind the root/receipt to the same InstallationId used by Platform. A second request, another SetupOperationId, concurrent request or retry after acknowledgement loss must never create a second root.

The exact DDL form and InstallationId binding are part of the accepted 0020 physical contract. A unique expression index on a constant is one possible mechanism; it is not approved SQL and must be reviewed against the final schema and restore model.

### 6.2 Durable receipt and idempotency

The recommended Organization-owned immutable receipt contains:
- InstallationId;
- SetupOperationId;
- step/command identity for OrganizationCreated;
- a versioned canonical request fingerprint (SHA-256);
- OrganizationId, OrganizationUnitId, BranchId and WarehouseId;
- optional initial assignment identifiers only if §5 is accepted;
- server UTC completion time and receipt/schema version.

The proposed natural uniqueness key is (InstallationId, SetupOperationId, command/step). Exact replay with the same key and fingerprint returns the original receipt and resource identifiers. Same key with changed normalized payload returns an idempotency conflict. A different SetupOperationId after a root already exists must not create another root or replacement receipt; return an explicit already-initialized / RecoveryRequired outcome for reconciliation.

Insert and finalize the receipt in the same transaction as the business records. Do not commit an “in progress” receipt that could falsely indicate successful creation.

Migration boundary: keep 0019 and 0020 reservation scopes unchanged and give the receipt its own Organization-owned migration. WG-0 PR #171 proposes candidate Migration 0029 (`database/migrations/0029_organization_first_run_bootstrap_receipt.sql`) for the receipt table only. Its registry status remains **PROPOSED — NOT RESERVED** until WG-0 accepts and merges it. Candidate 0029 depends on 0019 and 0020. Do not author SQL, add EF mappings, or register a writer until the reservation is canonical, the physical/application contract is accepted and separate explicit SQL-authoring authorization is recorded.

### 6.3 Crash, restart and unknown-commit recovery

PostgreSQL is authoritative for whether Organization creation committed. The local Journal and Platform lifecycle are correlation/evidence aids, not substitutes for the Organization receipt.

- Same InstallationId + SetupOperationId + same fingerprint + receipt present: return the exact original receipt.
- Same key + changed fingerprint: conflict; do not mutate.
- Root and receipt both absent after an authoritative database read: the same operation may be retried.
- Root exists but its matching receipt is absent, mismatched, corrupt or inaccessible: RecoveryRequired.
- Database unavailable or commit outcome unprovable: RecoveryRequired; retry only the same operation after availability returns.
- Never delete committed resources, synthesize a receipt, generate a second root or silently change SetupOperationId to escape recovery.

For competing operations, database uniqueness and transaction outcomes are authoritative. A failed/losing transaction must roll back its own receipt and partial resource inserts.

After Organization commits, Platform consumes the exact Organization receipt for the same InstallationId + SetupOperationId. If Platform acknowledgement is lost, the Organization command is replayed with the same key and returns the original receipt.

## 7. Migration dependency and execution order

The first-run Organization schema proposal is:

1. **0019 — Branch / Warehouse / account assignments.** Owns Branch and Warehouse masters, their explicit account assignments and local constraints.
2. **0020 — Organization core resources.** Owns organizations, organization_units, employees, employments and storage_locations; StorageLocation has a Warehouse foreign key supplied by 0019.
3. **Candidate 0029 — Organization first-run receipt only.** Proposed separately in WG-0 PR #171; depends on the resource tables supplied by both 0019 and 0020; currently PROPOSED — NOT RESERVED.

Schema order is **0019 → 0020 → candidate 0029**, provided WG-0 accepts and merges the 0029 reservation. Migration 0029 must not duplicate or expand tables already owned by 0019/0020. Migration 0009 remains the separate Accounting reservation; its global numeric order does not change the business order OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated.

No migration file, SQL, EF mapping, production role/grant, production apply or Runtime activation is authorized by this document.

## 8. Decisions still required before code/persistence

- Product Owner acceptance of §4 system codes, labels and initial statuses is recorded in this v0.3; no further product decision is pending for these values.
- Product Owner acceptance of the two first-Owner assignments and the narrow `PRODUCT_OWNER_DIRECT` policy is recorded in §5; Organization/IdentityAccess technical acceptance and transaction-scoped pre-login proof remain open.
- The exact command key and `BOOTSTRAP_ONLY` classification are already recorded by PR #187 and isolated from ordinary grants by PR #189. Remaining: formally accept and implement the dedicated pre-login evaluator contract; bind PR #185 and #186 proofs to the same InstallationId + SetupOperationId + AccountId and exact Branch/Warehouse scope/fingerprint; atomically consume the one-shot decision in the Organization transaction. Ordinary Session/Role/DB permission paths must continue to hard-deny; no Role grant, Owner default-grant, User Grant/Deny or seed is permitted.
- Accept singleton enforcement and InstallationId binding in the 0020 physical/application contract.
- Obtain WG-0 approval and merge of candidate Migration 0029 in PR #171 for the Organization-owned first-run receipt only; keep 0019 and 0020 scopes unchanged.
- Accept the full transaction, idempotency, concurrency and recovery contract.
- Complete DBA / Platform / Organization / Security review of final physical design and exact database constraints.
- Obtain separate explicit Product Owner SQL authorization after WG-0 custody and contract acceptance.

## 9. Required disposable PostgreSQL 18 proof

The exact authorized schema and adapter must prove:
- first successful creation yields exactly one root, one shop OrganizationUnit, one active Branch and one active default Warehouse;
- same-operation exact replay returns identical identifiers and one identical receipt;
- changed-payload replay conflicts;
- concurrent same-key callers do not duplicate records or receipts;
- concurrent different-key callers cannot create a second root;
- rollback leaves no partial root, unit, Branch, Warehouse, assignment or receipt;
- crash before commit permits same-operation retry;
- lost commit acknowledgement is reconciled by reading the authoritative receipt;
- root/receipt mismatch or database unavailability stays RecoveryRequired;
- repair, update, uninstall/reinstall and database restore preserve correct InstallationId/receipt semantics;
- Linux and Windows PostgreSQL 18 disposable tests pass against the actual authorized migration, not a synthetic substitute.

## 10. Non-authorization and disposition

This document records accepted Product Owner business shape and proposes one bounded technical path. It does not accept remaining Organization contracts, alter WG-0 reservations, authorize SQL/DDL, production apply, new database principals/grants/credentials, API host registration, G1, general Runtime, LAN, Go-Live, merge or release.

**Disposition:** One shop, one technical Organization root, one shop OrganizationUnit, one Branch (`MAIN` / «شعبه اصلی»), one logical default Warehouse (`DEFAULT` / «انبار پیش‌فرض») and one Shop code (`SHOP`) are the accepted first-run values. Organization and OrganizationUnit initial status values are `ACTIVE`; Branch/Warehouse use the existing `OrganizationResourceStatus.Active`. The two independent first-Owner assignments are Product Owner-accepted under the narrow `PRODUCT_OWNER_DIRECT` policy and must be created with the Organization first-run transaction only after the dedicated `BOOTSTRAP_ONLY` evaluator verifies both trusted proofs and consumes its one-shot decision atomically in that same transaction. Candidate 0029 remains PROPOSED — NOT RESERVED. No permission catalog seed/grant, SQL/DDL, production apply, Runtime, G1 or Go-Live is authorized.

**END — MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 v0.3**
