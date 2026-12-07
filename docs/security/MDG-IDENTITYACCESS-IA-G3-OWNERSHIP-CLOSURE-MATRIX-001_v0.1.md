# IdentityAccess IA-G3 — Resource Ownership and Closure Matrix

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-IA-G3-OWNERSHIP-CLOSURE-MATRIX-001 |
| Version / Date | 0.1 / 2026-12-07 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #147 |
| Audited head / tree | `00dd10d755f38d348bf28a35763088a1970ae183` / `9f619e4cc5f7bae4eab6c09f24613dca28f7e5ec` |
| Registry baseline | `identityaccess-resource-registry.json` v1.6.0 |
| Stage status | **COMPLETE — GAP-TO-WORKSTREAM CLASSIFICATION ONLY** |
| IA-G3 / Runtime | **PARTIAL / NOT AUTHORIZED** |

## 1. Decision and scope

This record closes Stage 1 of the IdentityAccess follow-up: all 42 R1 resource families are assigned to their authoritative source owner, access-relationship owner, current registry status and next workstream. It separates IdentityAccess-owned work in #147 from consumer obligations and source-owned dependencies. No source-module responsibility is moved into IdentityAccess.

Completing this matrix does not complete IA-G3, approve production authorization, or make any resource runtime-eligible. This is the ownership/dependency baseline for the next implementation stages.

## 2. Exact inventory result

The exact #147 tree contains 42 R1 families and maps 63 approved Permission keys. The `resources[]` collection contains only `persons.party`; its `runtimeEligible` is false. All 42 R1 rows have `runtimeEligible=false`. No Organization candidate key or new role grant is active.

| Current `resolverStatus` | Count |
|---|---:|
| `IMPLEMENTED_TESTED` | 1 |
| `TESTED_DISPOSABLE_ONLY` | 11 |
| `BLOCKED_SCHEMA_AUTHORIZATION` | 5 |
| `DISABLED_R1` | 3 |
| `NOT_IMPLEMENTED` | 17 |
| `SOURCE_PRESENT_NO_RESOLVER` | 3 |
| `HOST_INTEGRATION_PENDING` | 2 |
| **Total** | **42** |

## 3. Complete 42-resource crosswalk

The source and relationship owners and resolver states below are taken from the exact machine-readable registry. Workstream codes are expanded in §4. “IA direct” means IdentityAccess owns both the authoritative source fact and access relationship; it does not mean Runtime is enabled.

| # | Resource family | Source owner | Access-relationship owner | Resolver status | Workstream |
|---:|---|---|---|---|---|
| 1 | `persons.party` | Persons | Persons | `IMPLEMENTED_TESTED` | `C-PERSONS` |
| 2 | `organization.organization` | Organization | Organization | `BLOCKED_SCHEMA_AUTHORIZATION` | `ORG-0020` |
| 3 | `organization.organization_unit` | Organization | Organization | `BLOCKED_SCHEMA_AUTHORIZATION` | `ORG-0020` |
| 4 | `organization.employee` | Organization | Organization; Persons for opaque Party reference | `BLOCKED_SCHEMA_AUTHORIZATION` | `ORG-0020` |
| 5 | `organization.employment` | Organization | Organization | `BLOCKED_SCHEMA_AUTHORIZATION` | `ORG-0020` |
| 6 | `organization.branch` | Organization | Organization | `TESTED_DISPOSABLE_ONLY` | `ORG-0019` |
| 7 | `organization.warehouse` | Organization | Organization | `TESTED_DISPOSABLE_ONLY` | `ORG-0019` |
| 8 | `organization.storage_location` | Organization | Organization | `BLOCKED_SCHEMA_AUTHORIZATION` | `ORG-0020` |
| 9 | `organization.account_branch_assignment` | Organization | Organization; IA validates opaque subject AccountId | `TESTED_DISPOSABLE_ONLY` | `ORG-0019` |
| 10 | `organization.account_warehouse_assignment` | Organization | Organization; IA validates opaque subject AccountId | `TESTED_DISPOSABLE_ONLY` | `ORG-0019` |
| 11 | `repairs.case` | RepairOperations | RepairOperations | `DISABLED_R1` | `R1-DISABLED` |
| 12 | `repairs.technician_assignment` | RepairOperations | RepairOperations | `DISABLED_R1` | `R1-DISABLED` |
| 13 | `repairs.worklog` | RepairOperations | RepairOperations | `DISABLED_R1` | `R1-DISABLED` |
| 14 | `catalog.item` | Catalog | Catalog | `NOT_IMPLEMENTED` | `CAT-0023` |
| 15 | `pricing.price_rule` | Pricing | Pricing; Sales/Billing owns invoice-line snapshot | `NOT_IMPLEMENTED` | `PRC-0024` |
| 16 | `inventory.stock_position` | Inventory | Inventory; Organization owns Warehouse scope | `NOT_IMPLEMENTED` | `INV-0025` |
| 17 | `inventory.stock_movement` | Inventory | Inventory; origin references remain source-owned | `NOT_IMPLEMENTED` | `INV-0025` |
| 18 | `inventory.stock_count` | Inventory | Inventory; Organization owns Warehouse scope | `NOT_IMPLEMENTED` | `INV-0025` |
| 19 | `inventory.stock_adjustment` | Inventory | Inventory; Organization owns Warehouse scope | `NOT_IMPLEMENTED` | `INV-0025` |
| 20 | `sales.invoice` | Sales/Billing | Sales/Billing; Persons for Party; Pricing for quote/rule; Organization for Warehouse context | `NOT_IMPLEMENTED` | `SAL-0026` |
| 21 | `sales.return` | Sales/Billing | Sales/Billing; Treasury for refund; Inventory for returned stock | `NOT_IMPLEMENTED` | `SAL-0026` |
| 22 | `purchasing.document` | Purchasing | Purchasing; Persons supplier Party; Inventory receipt; Treasury settlement | `NOT_IMPLEMENTED` | `PUR-0027` |
| 23 | `treasury.cash_account` | Treasury | Treasury | `NOT_IMPLEMENTED` | `TRY-0028` |
| 24 | `treasury.receipt` | Treasury | Treasury; Party/document references stay source-owned | `NOT_IMPLEMENTED` | `TRY-0028` |
| 25 | `treasury.payment` | Treasury | Treasury; Party/document references stay source-owned | `NOT_IMPLEMENTED` | `TRY-0028` |
| 26 | `treasury.reconciliation` | Treasury | Treasury | `NOT_IMPLEMENTED` | `TRY-0028` |
| 27 | `treasury.cheque` | Treasury | Treasury | `NOT_IMPLEMENTED` | `TRY-0028` |
| 28 | `finance.ledger` | Finance/Accounting | Finance/Accounting | `SOURCE_PRESENT_NO_RESOLVER` | `FINANCE` |
| 29 | `finance.voucher` | Finance/Accounting | Finance/Accounting; origin documents stay source-owned | `SOURCE_PRESENT_NO_RESOLVER` | `FINANCE` |
| 30 | `finance.fiscal_period` | Finance/Accounting | Finance/Accounting | `SOURCE_PRESENT_NO_RESOLVER` | `FINANCE` |
| 31 | `finance.party_subaccount` | Finance/Accounting | Finance/Accounting; Persons owns PartyId | `TESTED_DISPOSABLE_ONLY` | `FINANCE` |
| 32 | `identity.account` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 33 | `identity.credential_recovery` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 34 | `identity.role_assignment` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 35 | `identity.permission_policy` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 36 | `identity.session` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 37 | `identity.session_policy` | IdentityAccess | IdentityAccess | `TESTED_DISPOSABLE_ONLY` | `IA-DIRECT` |
| 38 | `platform.settings` | Platform | Platform | `NOT_IMPLEMENTED` | `PLATFORM-0021` |
| 39 | `audit.event` | AuditSecurity | AuditSecurity | `HOST_INTEGRATION_PENDING` | `AUDIT-0011/0022` |
| 40 | `audit.security_event` | AuditSecurity | AuditSecurity | `HOST_INTEGRATION_PENDING` | `AUDIT-0011/0022` |
| 41 | `dashboard.preference` | Dashboard | Dashboard; IA validates account subject | `NOT_IMPLEMENTED` | `DASHBOARD` |
| 42 | `dashboard.assignment` | Dashboard | Dashboard; IA validates target account | `NOT_IMPLEMENTED` | `DASHBOARD` |

## 4. Workstream routing and exact boundaries

| Code | Source workstream / next step | Reservation, PR or issue | IA boundary |
|---|---|---|---|
| `IA-DIRECT` | Six IdentityAccess-owned source facts and RecordAccess composition | PR #147 | Finish exact Permission + SELF/BUSINESS + same-transaction resolver, negative/concurrency tests and explicit Host/DI boundary. All six remain disposable-only and runtime-ineligible until accepted. |
| `C-PERSONS` | Persons owns Party row and source Resolver | Existing Persons source contract; #147 consumer | Keep exact `persons.read`, same-transaction resolution, BUSINESS-only access; Technician and sensitive fields denied. |
| `ORG-0019` | Branch, Warehouse and two Account assignments | WG-0 PR #140 merged; Issue #139; SQL not authorized | Existing Organization Resolver/fixture is disposable-only and not Host-registered. IA validates authenticated AccountId and accepted Permission; no Branch-to-Warehouse inference. |
| `ORG-0020` | Organization, OrganizationUnit, Employee, Employment, StorageLocation | WG-0 PR #143 merged; SQL not authorized | Organization owns persistence/Resolver. Employment never grants an IA Role. Do not expand 0019. |
| `R1-DISABLED` | Repair case, technician assignment, worklog | R1 policy / RepairOperations source contract proposal | Keep disabled and deny. No synthetic ID, role, Party or Employment fallback. |
| `CAT-0023`, `PRC-0024`, `INV-0025`, `SAL-0026`, `PUR-0027`, `TRY-0028` | Catalog, Pricing, Inventory, Sales/Returns, Purchasing and Treasury source packages | WG-0 PR #143 reservations merged; SQL remains unauthorized; design bundle PR #144 was merged only into closed source PR #92 branch | Source modules own storage, lifecycle, Resolver and source tests. No implementation PR for these modules is in successor chain #145–#151. |
| `FINANCE` | Finance Ledger/Voucher/FiscalPeriod Resolver; PartySubaccount upgrade from disposable-only | Finance source module | Finance owns rows; Persons owns referenced PartyId. IA only composes source-approved facts. |
| `PLATFORM-0021` | Platform-owned versioned settings and Resolver | WG-0 PR #143 reservation merged; SQL not authorized | PR #150 central PostgreSQL/HTTPS installation is not Platform.settings. |
| `AUDIT-0011/0022` | Canonical AuditSecurity ledger, Host/Worker consumer, read Resolver and durable ACK | #145 merged base; WG-0 PR #143 reserved 0022 ACK; SQL/Runtime gated | Local IdentityAccess audit rows are not the central ledger. 0022 ACK must not duplicate 0011. |
| `DASHBOARD` | Dashboard preference/assignment persistence and Resolver | No source package in #145–#151 | IA validates the account subject only; assignment never authorizes the displayed source dataset. |

## 5. Direct IdentityAccess tasks that remain in #147

The six `identity.*` rows above are the only six resource families whose source and access relationship are both IdentityAccess-owned. The current branch contains `PostgresIdentityAccessResourceResolver`, `IdentityAccessRecordAccessResolver`, and disposable PostgreSQL/unit tests. Their status remains `TESTED_DISPOSABLE_ONLY`: tests do not establish production Host registration or Runtime eligibility.

Required closure evidence:
- exact authenticated principal and exact active Permission;
- SELF/BUSINESS validation and exact target selector;
- caller-owned connection and transaction shared by Permission guard and source-row lookup;
- required locks held to commit/rollback for protected mutations;
- Denied/Unavailable on missing, stale, revoked, ambiguous, unknown, mismatched or unavailable state;
- no password hash, bearer token, session digest, OTP, recovery-code digest or other secret in returned source facts;
- positive, negative, wrong-scope, stale-version, concurrent-revocation and replay tests;
- explicit Host/DI consumer boundary; test-only adapters must not become production capabilities by registration accident.

Other direct #147 duties:
1. Complete Resource × Operation × Scope × Resolver × RecordAccess × ApprovalPolicy mapping. Unknown keys fail closed; all 42 rows remain `runtimeEligible=false`.
2. Preserve `persons.party` as a Persons-owned, BUSINESS-only source and test exact Permission-before-materialization. No Technician access until RepairOperations provides authoritative assignment.
3. Complete account/Role/Permission administration route-to-Permission mapping, owner-only versus employee-account behavior, Product Owner protection, membership history/versioning and route-level negative/concurrency tests.
4. Complete recovery Handler + PostgreSQL transaction/race/replay evidence, atomic rate-limit behavior, provider failure/availability and session invalidation. Unit tests or mocked Gmail HTTP are not proof of actual central mailbox configuration/delivery.
5. Complete IdentityAccess Unicode normalization/conformance, collision/fuzz testing, lockout/session/recovery failure tests, exact-head CI and independent Security/Architecture review.

## 6. IdentityAccess dependencies separately delivered in #148–#151

| PR / Issue | Scope | Boundary |
|---|---|---|
| #148 | O-20 DB role/object security, least privilege, backup/restore and catalog proofs | Shared database-security dependency; not a source Resolver package |
| #149 / #126 | O-46 Migration 0010 and the exact two fixed-signature Bootstrap routines / PostgreSQL proofs | No extra principal, role, grant or SQL expansion beyond the accepted contract |
| #150 / #121 | Central PostgreSQL 18, API LOGIN, protected connection, HTTPS and installer | Central provisioning dependency; not Platform.settings |
| #151 / #118 | Windows Wizard, Named Pipe/SID/session identity, durable Journal, TPM/CNG and recovery coordinator | Required Windows Bootstrap/immutable binding implementation |

A read-only owner-binding lookup adapter or disposable fixture in #147 does not mean Bootstrap or Product Owner binding is complete. These PRs must pass their own exact-head tests and review.

## 7. Legal Hold, Audit and migration boundaries

- Issue #136 remains open for record-class/jurisdiction and authority evidence. The Product Owner's protective policy remains fail-closed: Pending/Unknown/Unavailable stays protective; expiry does not release a Hold; no automatic deletion/disposal is authorized. This is not a request to identify another Product Owner.
- Migration 0018 is the Organization History/Legal Hold/Retention scope merged in #146. It does not create source Outbox or production Organization Runtime.
- Migration 0019 is Branch/Warehouse/Account assignment; 0020 Organization core; 0021 Platform settings; 0022 AuditSecurity ACK; 0023–0028 source-owned module resources. WG-0 reservation is not SQL-authoring authorization or production apply.
- #145 supplies the merged AuditSecurity foundation. Local IdentityAccess audit rows are not the canonical AuditSecurity ledger; local tests do not prove durable central ACK.
- #148–#151 are stacked platform/database/bootstrap packages; none substitutes for source Resolver delivery by Catalog/Pricing/Inventory/Sales/Purchasing/Treasury/Finance/Platform/Dashboard.

## 8. Stage 1 exit checklist — satisfied

- [x] All 42 R1 families enumerated individually from the exact registry.
- [x] Every family mapped to source owner and access-relationship owner.
- [x] Registry status, resolver evidence and runtime eligibility preserved; no disposable proof promoted to production.
- [x] Six IdentityAccess-owned families separated as direct #147 work.
- [x] `persons.party` classified as a Persons-owned source with IdentityAccess consumer obligations.
- [x] Organization 0018, 0019 and 0020 scopes distinguished.
- [x] RepairOperations R1 disablement preserved.
- [x] Catalog through Treasury, Finance, Platform, AuditSecurity and Dashboard dependencies routed to source-owned workstreams.
- [x] O-20/O-46/central provisioning dependencies mapped to #148–#151 and Issues #118/#121/#126.
- [x] Legal/Records Issue #136, audit-host and ACK gaps kept visible.
- [x] No new Permission, Role grant, schema, SQL/DDL, production Resolver registration, Runtime flag or G1 status introduced.

**Stage 1 disposition: COMPLETE.** This closes only the gap-to-workstream classification. IA-G3 remains PARTIAL; IdentityAccess is not declared fully implemented or production-ready. No Runtime/G1/Go-Live or merge authorization is created.

## 9. Governing references

- `docs/security/identityaccess-resource-registry.json` v1.6.0 — authoritative 42-row and 63-key inventory.
- `docs/security/MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001_v0.8.md` — IA-G3 evidence/status, explicitly PARTIAL.
- `docs/security/MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001_v1.8.md` — cross-module acceptance and no-runtime constraints.
- `docs/architecture/MDG-IDENTITYACCESS-MODULE-BASELINE-001_v1.2.md` — IdentityAccess policy and open gates.
- `docs/security/MDG-IDENTITYACCESS-IMPLEMENTATION-BASELINE-001_v1.0.md` — IA-G0 through IA-G7 exit criteria.
- `docs/security/MDG-IDENTITYACCESS-RESOURCE-RESOLVER-MATRIX-0020-0028-001_v0.1.md` — source-owner Resolver contract proposal.
- `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` — canonical migration sequence and SQL authorization boundaries.
- PRs #145–#151 and Issues #118, #121, #126, #136 and #139.

**END — MDG-IDENTITYACCESS-IA-G3-OWNERSHIP-CLOSURE-MATRIX-001 v0.1**
