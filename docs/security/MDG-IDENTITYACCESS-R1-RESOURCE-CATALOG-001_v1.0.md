# IdentityAccess IA-G3 — R1 Resource Inventory and Owner Decision

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-R1-RESOURCE-CATALOG-001 |
| Version / Date | 1.0 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Baseline SHA | `5920970b16d98efdf513870db6e3bc10587fa823` |
| Status | OWNER-DIRECTED INVENTORY BASELINE; TECHNICAL IMPLEMENTATION PENDING |
| Governing authority | IdentityAccess Permission Matrix v2.0; Data Ownership Registry v1.3; GOV-IDENTITYACCESS-OWNER-001 v0.3 |

## 1. Scope

This document establishes the R1 Resource inventory and binds each row to its canonical data owner, access-relationship owner, Permission mapping, allowed Scope, Record Access boundary and current implementation disposition.

The inventory contains **42 resource and relationship families**, covering all **63** owner-approved Permission keys. Dashboard and Reporting permissions are separate cross-cutting operation gates; they do not own source data or grant row visibility.

Inventory/design status does not mean a resolver, schema, persistence adapter, row predicate or test exists. All entries remain `runtimeEligible=false`. The executable `resources[]` array in the machine-readable registry lists only the actually implemented Persons Party Resolver.

## 2. R1 Resource inventory

| Resource | Canonical data owner | Access-relationship owner | R1 disposition | Scope types | Permission keys |
|---|---|---|---|---|---|
| `persons.party` | Persons | Persons | FOUNDATION_IMPLEMENTED | BUSINESS | `persons.read`, `persons.create`, `persons.update`, `persons.archive`, `persons.merge`, `persons.export` |
| `organization.organization` | Organization | Organization | REQUIRED_SCHEMA_GATED | BUSINESS | — |
| `organization.organization_unit` | Organization | Organization | REQUIRED_SCHEMA_GATED | BUSINESS | — |
| `organization.employee` | Organization | Organization; Persons for opaque Party reference | REQUIRED_SCHEMA_GATED | BUSINESS, SELF | — |
| `organization.employment` | Organization | Organization | REQUIRED_SCHEMA_GATED | BUSINESS, SELF | — |
| `organization.branch` | Organization | Organization | REQUIRED_SCHEMA_GATED | BUSINESS, SITE | — |
| `organization.warehouse` | Organization | Organization | REQUIRED_SCHEMA_GATED | WAREHOUSE | — |
| `organization.storage_location` | Organization | Organization | REQUIRED_SCHEMA_GATED | WAREHOUSE | — |
| `organization.account_branch_assignment` | Organization | Organization; IdentityAccess validates opaque subject AccountId | REQUIRED_SCHEMA_GATED | BUSINESS | — |
| `organization.account_warehouse_assignment` | Organization | Organization; IdentityAccess validates opaque subject AccountId | REQUIRED_SCHEMA_GATED | WAREHOUSE | — |
| `repairs.case` | RepairOperations | RepairOperations | DISABLED_BY_R1_POLICY | ASSIGNED, BUSINESS | `repairs.read`, `repairs.create`, `repairs.update`, `repairs.complete`, `repairs.parts.consume`, `repairs.deliver`, `repairs.cancel`, `repairs.export` |
| `repairs.technician_assignment` | RepairOperations | RepairOperations | DISABLED_BY_R1_POLICY | ASSIGNED | `repairs.assign` |
| `repairs.worklog` | RepairOperations | RepairOperations | DISABLED_BY_R1_POLICY | ASSIGNED | `repairs.worklog.write` |
| `catalog.item` | Catalog | Catalog | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `inventory.item.create`, `inventory.item.update` |
| `pricing.price_rule` | Pricing | Pricing; Sales/Billing owns invoice-line snapshot | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `sales.price.override` |
| `inventory.stock_position` | Inventory | Inventory; Organization owns Warehouse scope | REQUIRED_SOURCE_MODULE_MISSING | WAREHOUSE | `inventory.read`, `inventory.export` |
| `inventory.stock_movement` | Inventory | Inventory; origin references remain owned by Sales, Purchasing, RepairOperations or Treasury | REQUIRED_SOURCE_MODULE_MISSING | WAREHOUSE | `inventory.receipt.create`, `inventory.issue.create`, `inventory.transfer.create` |
| `inventory.stock_count` | Inventory | Inventory; Organization owns Warehouse scope | REQUIRED_SOURCE_MODULE_MISSING | WAREHOUSE | `inventory.count.execute` |
| `inventory.stock_adjustment` | Inventory | Inventory; Organization owns Warehouse scope | REQUIRED_SOURCE_MODULE_MISSING | WAREHOUSE | `inventory.adjust.approve` |
| `sales.invoice` | Sales/Billing | Sales/Billing; Persons for Party; Pricing for quote/rule; Organization for Warehouse context | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `sales.read`, `sales.create`, `sales.discount.approve` |
| `sales.return` | Sales/Billing (source operation owner) | Sales/Billing; Treasury for refund; Inventory for returned stock | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `sales.refund.approve` |
| `purchasing.document` | Purchasing | Purchasing; Persons for supplier Party; Inventory for receipt; Treasury for settlement | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS, WAREHOUSE | `purchasing.read`, `purchasing.create`, `purchasing.approve` |
| `treasury.cash_account` | Treasury | Treasury | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `cash.read` |
| `treasury.receipt` | Treasury | Treasury; source Party/document references stay source-owned | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `cash.read`, `cash.receipt.create` |
| `treasury.payment` | Treasury | Treasury; source Party/document references stay source-owned | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `cash.read`, `cash.payment.create` |
| `treasury.reconciliation` | Treasury | Treasury | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `cash.read`, `cash.reconcile` |
| `treasury.cheque` | Treasury | Treasury | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `cash.read` |
| `finance.ledger` | Finance/Accounting | Finance/Accounting | FOUNDATION_PARTIAL | BUSINESS | `finance.read`, `finance.export` |
| `finance.voucher` | Finance/Accounting | Finance/Accounting; source document references stay with origin modules | FOUNDATION_PARTIAL | BUSINESS | `finance.read`, `finance.voucher.create`, `finance.voucher.post`, `finance.voucher.reverse` |
| `finance.fiscal_period` | Finance/Accounting | Finance/Accounting | FOUNDATION_PARTIAL | BUSINESS | `finance.read`, `finance.period.close`, `finance.period.reopen` |
| `finance.party_subaccount` | Finance/Accounting | Finance/Accounting; Persons owns referenced PartyId | FOUNDATION_PARTIAL | BUSINESS | `finance.read` |
| `identity.account` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | BUSINESS, SELF | `identity.accounts.read`, `identity.accounts.create`, `identity.accounts.update` |
| `identity.credential_recovery` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | SELF, BUSINESS | `identity.credentials.reset`, `identity.recovery.execute` |
| `identity.role_assignment` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | BUSINESS | `identity.roles.assign` |
| `identity.permission_policy` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | BUSINESS | `identity.permissions.manage` |
| `identity.session` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | SELF, BUSINESS | `identity.sessions.revoke` |
| `identity.session_policy` | IdentityAccess | IdentityAccess | FOUNDATION_PARTIAL | BUSINESS | `identity.sessions.settings.manage` |
| `platform.settings` | Platform | Platform | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `system.settings.read`, `system.settings.manage` |
| `audit.event` | AuditSecurity | AuditSecurity | HOST_INTEGRATION_PENDING | BUSINESS | `audit.read` |
| `audit.security_event` | AuditSecurity | AuditSecurity | HOST_INTEGRATION_PENDING | BUSINESS | `audit.security.read` |
| `dashboard.preference` | Dashboard | Dashboard; IdentityAccess validates account subject | REQUIRED_SOURCE_MODULE_MISSING | SELF | `dashboard.configure.self` |
| `dashboard.assignment` | Dashboard | Dashboard; IdentityAccess validates target account | REQUIRED_SOURCE_MODULE_MISSING | BUSINESS | `dashboard.assign` |

## 3. Cross-cutting operation permissions

| Permission | Meaning |
|---|---|
| `dashboard.read` | Operation gate for dashboard widgets; every underlying source dataset must be independently authorized by its owner |
| `reports.read`, `reports.export`, `reports.print` | Operation gates only; they never grant row visibility or replace the source owner's Permission, Resolver, Scope and RecordAccess |

Reporting is a consumer, never a business-data owner. Dashboard owns only its own preference/assignment facts, not financial, person, repair, sales, purchasing, inventory or treasury facts displayed by widgets.

## 4. Normative Record Access composition

`EffectiveRecordAccess = CurrentPermission AND SourceOwnerResolver AND AllowedScope AND RecordAccessPolicy AND CurrentResourceState`

1. IdentityAccess derives actor and AccountId from the current validated server session. Client-supplied actor, role, owner, employee, Party, Branch, Warehouse or assignment identifiers are selectors only, never proof.
2. IdentityAccess evaluates the exact active Permission. Unknown, inactive, absent, denied or unavailable keys fail closed.
3. The owning source module resolves the exact resource and authoritative relationships. A generic resolver or consumer-owned copy/cache is not an alternative.
4. Scope and RecordAccess are independent. Employment does not imply permission; permission does not imply assignment; Branch membership does not imply Warehouse membership; a Party reference does not imply repair assignment.
5. The source predicate is applied before materialization in the database query. The same predicate protects list, search, detail, nested detail, count, pagination, dashboard, report, print, PDF, CSV/XLSX, export and bulk paths.
6. Denied/Unavailable results disclose no resource content. Timeout, DB error, missing/inactive/revoked/ambiguous relationship, stale policy, mismatched transaction or integrity failure never falls back to cache or broader scope.
7. For writes, authorization and exact source relationship are revalidated in the commit transaction. Concurrent revocation/deactivation and protected writes obey the accepted serialization/lock-order rule; no write may cross the revocation linearization point.
8. Finalized accounting, inventory and audit facts remain immutable. Corrections use source-owned reversal/correction records; Resource resolution never authorizes direct mutation of a finalized record.

## 5. Source-specific invariants

### Persons
Persons owns Party identity, addresses, contact points and business-role facts. Sensitive fields stay excluded/denied until the exact sensitive-data Permission is accepted and present in the canonical catalog. Candidate `persons.sensitive.read` is not active. Technician access to a Party remains Denied until a real RepairOperations assignment source and Resolver exist.

### Organization
Organization owns Organization/OrganizationUnit, Employee/Employment, Branch/Warehouse, StorageLocation and Account-to-Branch/Warehouse assignments. IdentityAccess supplies only opaque validated AccountId and retains ownership of account, session, role and permission facts. Warehouse access requires exact active AccountWarehouseAssignment and the active Warehouse/current Branch relationship. Branch grant never substitutes for Warehouse assignment.

The current logical/physical designs do not authorize a guessed schema or SQL adapter. Organization rows are inventoried but remain blocked until the exact physical contract, WG-0 Migration reservation and SQL authoring authorization are recorded. Migrations 0010, 0011 and 0017 must not be repurposed.

### RepairOperations
RepairOperations owns repair-case lifecycle, technician assignment, worklogs and technical workflow. Persons owns technician identity/Party; Organization owns Employee/Employment; Inventory owns committed stock movement and valuation; Sales/Billing owns invoices.

R1 repair intake/acceptance remains disabled. No synthetic RepairCase, inferred assignment or client-supplied RepairCaseId may be used. The exact R1 message remains: «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.» RepairOperations source-event proposal is not a published runtime contract.

### Inventory, Sales, Purchasing, Treasury and Finance
Each module owns its own facts. Source references are opaque, and cross-module actions require authorization from both source and destination modules. A Sales invoice does not create a stock movement; a purchase approval does not authorize a Warehouse receipt; repair cannot decrement stock; refund approval does not execute Treasury payment; Finance owns vouchers/periods/Party subaccounts while Persons supplies only PartyId.

### IdentityAccess, Platform and AuditSecurity
IdentityAccess owns accounts, credentials, sessions, role assignments and permission policies. Platform owns installation/system settings and trust boundaries. AuditSecurity owns the canonical shared audit/security ledger. Local source audit evidence is not canonical AuditSecurity delivery/ACK. Audit rows are append-only.

## 6. Current implementation disposition

| Area | Source-backed status |
|---|---|
| Persons Party | Real Resolver; exact active row, same transaction, `FOR SHARE`, Denied/Unavailable. Prior three PostgreSQL scenarios were reported passing on the baseline head; exact-head rerun required |
| Organization | Domain/Application models and contracts exist; no durable PostgreSQL scope adapter or canonical approved Organization schema |
| RepairOperations | Contracts folder has no authoritative runtime assignment source; R1 intake disabled |
| Catalog/Pricing/Inventory/Sales/Purchasing/Treasury | Canonical owners are inventoried; executable source modules/resolvers absent or incomplete |
| Finance | Contracts/Party-account provisioning artifacts exist; no complete ledger/voucher/period/Party-subaccount Resolver |
| IdentityAccess | Account/session/permission source exists; complete per-resource Resolver/RecordAccess map absent |
| AuditSecurity | Contracts/Domain/Application exist; host integration and durable read/ACK evidence incomplete |
| Dashboard/Reporting | Consumers only; source resolvers remain owned by underlying modules |

## 7. Required negative and concurrency evidence

- Forged AccountId, EmployeeId, PartyId, BranchId, WarehouseId, RepairCaseId and nested IDs cannot broaden access.
- Inactive, archived, revoked, missing or ambiguous resources/relationships deny.
- Permission present but assignment absent denies; assignment present but Permission absent denies.
- Branch assignment without exact Warehouse assignment denies Warehouse access.
- Timeout, transaction mismatch, DB outage, stale policy and corrupted relationships return Denied/Unavailable without content or cache fallback.
- Cross-Branch/Cross-Warehouse IDOR and bulk mixed-scope probes fail.
- List/search/detail/count/pagination/aggregate/report/print/export apply the same source predicate before materialization.
- Concurrent assignment revocation, resource deactivation, transfer/reassignment and protected writes obey documented serialization/lock order, rollback and no partial side effects.
- Same idempotency key with a different payload is rejected; retries cannot duplicate assignment, movement, refund or audit event.
- Finalization/reversal and append-only history rules hold under concurrent writes.

Synthetic Organization PostgreSQL proofs remain test fixtures and not evidence of a real Organization adapter. Actual source adapters and exact transaction integration must be tested before a row can become TESTED.

## 8. Non-authorization

- All 63 Permission entries and all 42 inventory entries remain `runtimeEligible=false`.
- No Organization PermissionKey, role grant, seed, database login, SQL/DDL, Migration, production API, worker or credential is created by this inventory.
- No RepairOperations intake or event contract is enabled.
- IA-G1, IA-G3 Runtime, IA-G4, IA-G5, IA-G6, IA-G7, Gate D, PR #92 merge and Go-Live remain separate.

**Disposition:** the R1 Resource inventory is prepared under the Owner-only governance rule. Resolver implementation and proof remain open exactly as identified above.

**END — MDG-IDENTITYACCESS-R1-RESOURCE-CATALOG-001 v1.0**
