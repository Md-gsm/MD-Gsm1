# IdentityAccess Resource Resolver Matrix — Reserved Migrations 0020–0028

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-RESOLVER-MATRIX-0020-0028-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Coverage | All 22 R1 resource families introduced or affected by reserved migrations 0020–0028 |
| Owner | IdentityAccess (authorization composition); each Resolver/data source remains owned by its source module |
| Governing inventory | MDG-IDENTITYACCESS-R1-RESOURCE-CATALOG-001 v1.0; `docs/security/identityaccess-resource-registry.json` v1.6 |
| Status | OWNER-DIRECTED RESOLVER CONTRACT PROPOSAL — SOURCE OWNER / IDENTITYACCESS ACCEPTANCE OPEN |
| Runtime | NOT AUTHORIZED; every listed row remains `runtimeEligible=false` |

## 1. Contract purpose

IdentityAccess owns current-session validation and Permission evaluation. It does not own business rows or their relationships. Every Resolver in this matrix is implemented and operated by the named source module; IdentityAccess composes the returned source fact with exact Permission, Scope, RecordAccess and resource lifecycle.

This is a contract/inventory document only. A candidate method name does not assert that a C# class, schema, API endpoint or database adapter exists. Do not insert these proposals into the machine registry's executable `resources[]` array until real source implementation, exact-transaction tests and owner acceptance exist.

## 2. Normative Resolver protocol

Every source Resolver must obey the following rules:

1. The caller derives ActorId and AccountId from the current validated server session. Client actor/role/permission/employee/Party/Branch/Warehouse/document identifiers are selectors, never proof.
2. IdentityAccess evaluates the exact active Permission before returning source content. Unknown, absent, disabled, stale or unavailable Permission denies.
3. The source owner resolves the exact resource and its authoritative relationships from its own source. No consumer-owned copy/cache, guessed scope or cross-module private-table query can replace that result.
4. Where the operation must be linearized with a write, the source Resolver receives the exact open caller connection and transaction. It validates expected version, live lifecycle and relationship within that transaction and retains required row locks through commit/rollback.
5. Scope and RecordAccess are independent. BUSINESS, SELF, SITE, WAREHOUSE and ASSIGNED are not interchangeable. Permission never creates an assignment; employment never creates a permission.
6. The same row predicate is applied before materialization for list, search, detail, nested detail, count, pagination, aggregate, dashboard, report, print, PDF, CSV/XLSX, export and bulk operations.
7. Missing, inactive, expired, revoked, stale, ambiguous, mismatched, uncommitted, timeout, database error or unavailable source returns Denied/Unavailable and reveals no resource content. There is no fail-open or broad fallback.
8. A 2xx response, local audit row or client-provided source ID alone is not proof of authorization. Sensitive fields are excluded/redacted by the source contract.
9. Resolvers return facts only; they do not grant Permission, Role, Product Owner status, G1, or production database authority.

## 3. Proposed source Resolver matrix

Candidate Resolver names below are proposed contract names, not implementation claims.

| Migration | Resource key | Data owner / candidate Resolver | Current Permission keys | Allowed scope | Exact source fact and mandatory checks |
|---:|---|---|---|---|---|
| 0020 | `organization.organization` | Organization / `IOrganizationResourceResolver.ResolveRootAsync` | None published for this resource | BUSINESS | Only the canonical installation Organization root; no caller-selected tenant or organization boundary |
| 0020 | `organization.organization_unit` | Organization / `ResolveOrganizationUnitAsync` | None published | BUSINESS | Exact unit within canonical root; parent chain same-root, active ancestry and no cycle |
| 0020 | `organization.employee` | Organization / `ResolveEmployeeAsync` | None published | BUSINESS, SELF | Exact Employee and current lifecycle; PartyId is opaque Persons identity; Employee status never grants software access |
| 0020 | `organization.employment` | Organization / `ResolveEmploymentAsync` | None published | BUSINESS, SELF | Exact Employment-to-Employee relation, dates/status/unit; employment is not a Role/Permission or a substitute for Account assignment |
| 0020 | `organization.storage_location` | Organization / `ResolveStorageLocationAsync` | None published | WAREHOUSE | Exact parent hierarchy and active Organization Warehouse; caller's Warehouse assignment is independently validated |
| 0021 | `platform.settings` | Platform / `IPlatformSettingsResourceResolver.ResolveSettingAsync` | `system.settings.read`, `system.settings.manage` | BUSINESS | Exact allow-listed key and current schema/revision; secret, credential and infrastructure material is never returned; manage path requires Owner policy and audit evidence |
| 0022 | `audit.event` | AuditSecurity / `IAuditEventResourceResolver.ResolveEventAsync` | `audit.read` | BUSINESS | Exact immutable canonical event and event-class visibility; receipt does not expand payload visibility; no UPDATE/DELETE |
| 0022 | `audit.security_event` | AuditSecurity / `ResolveSecurityEventAsync` | `audit.security.read` | BUSINESS | Security classification, least-privilege field projection and mandatory secret redaction; unknown class denies |
| 0023 | `catalog.item` | Catalog / `ICatalogItemResourceResolver.ResolveItemAsync` | `inventory.item.create`, `inventory.item.update` | BUSINESS | Exact Item/Variant identity, active lifecycle and UOM/tracking relationship; no competing consumer master |
| 0024 | `pricing.price_rule` | Pricing / `IPricingRuleResourceResolver.ResolveRuleAsync` | `sales.price.override` | BUSINESS | Exact list/rule version and applicable context; this existing override operation does not authorize Pricing rule administration |
| 0025 | `inventory.stock_position` | Inventory / `IInventoryResourceResolver.ResolvePositionAsync` | `inventory.read`, `inventory.export` | WAREHOUSE | Exact Warehouse × Variant balance from a verified projection generation and applied Warehouse sequence; Organization independently confirms assignment |
| 0025 | `inventory.stock_movement` | Inventory / `ResolveMovementAsync` | `inventory.receipt.create`, `inventory.issue.create`, `inventory.transfer.create` | WAREHOUSE | Exact committed immutable movement/lines; transfer requires authorization for both source and destination Warehouses; source reference is opaque |
| 0025 | `inventory.stock_count` | Inventory / `ResolveStockCountAsync` | `inventory.count.execute` | WAREHOUSE | Exact count session, Warehouse, owner, version and watermark; count permission does not approve an adjustment |
| 0025 | `inventory.stock_adjustment` | Inventory / `ResolveStockAdjustmentAsync` | `inventory.adjust.approve` | WAREHOUSE | Exact adjustment, count/reason evidence, independent SoD approval and commit-time Warehouse assignment |
| 0026 | `sales.invoice` | Sales/Billing / `ISalesResourceResolver.ResolveInvoiceAsync` | `sales.read`, `sales.create`, `sales.discount.approve` | BUSINESS | Exact Sales document/version/lifecycle and immutable line snapshots; Party/Catalog/Pricing refs independently checked; final record immutable |
| 0026 | `sales.return` | Sales/Billing / `ResolveReturnAsync` | `sales.refund.approve` | BUSINESS | Exact return linked to source invoice/version/line; commercial approval cannot create Inventory receipt or Treasury refund |
| 0027 | `purchasing.document` | Purchasing / `IPurchasingDocumentResourceResolver.ResolveDocumentAsync` | `purchasing.read`, `purchasing.create`, `purchasing.approve` | BUSINESS, WAREHOUSE | Exact purchase document/version, supplier Party and line set; Warehouse assignment from Organization; goods receipt from Inventory; settlement from Treasury |
| 0028 | `treasury.cash_account` | Treasury / `ITreasuryResourceResolver.ResolveCashAccountAsync` | `cash.read` | BUSINESS | Exact active cash/bank account; protected identifiers redacted and no credentials |
| 0028 | `treasury.receipt` | Treasury / `ResolveReceiptAsync` | `cash.read`, `cash.receipt.create` | BUSINESS | Exact immutable receipt and allocation set; duplicate replay idempotent; source obligation verified by its owner |
| 0028 | `treasury.payment` | Treasury / `ResolvePaymentAsync` | `cash.read`, `cash.payment.create` | BUSINESS | Exact immutable payment, beneficiary and source obligation; commit-time authorization and no over-allocation |
| 0028 | `treasury.reconciliation` | Treasury / `ResolveReconciliationAsync` | `cash.read`, `cash.reconcile` | BUSINESS | Exact statement period/account, source artifact digest and match evidence; conflicts remain visible |
| 0028 | `treasury.cheque` | Treasury / `ResolveChequeAsync` | `cash.read` | BUSINESS | Exact cheque and lifecycle record; sensitive bank metadata redacted; status changes are Treasury-owned |

## 4. Permission and R1 catalogue alignment

- Existing keys in the table are copied from the current R1 Resource inventory; this matrix creates no new key.
- Organization 0020 resources have no accepted permission keys in the current inventory. They remain non-authorized until Organization and IdentityAccess publish the exact key/role/Scope decision. Do not add a generic `organization.*` key or assume a manager/super-admin mapping.
- `sales.price.override` is a Sales operation permission. It does not grant create/update/approve permissions for Pricing's master rules.
- Read/export/count/approve/create keys remain distinct. A read or count key does not approve a stock adjustment; Sales return approval does not execute refund; Purchasing approval does not authorize Warehouse access or receipt.
- Dashboard and report/export/print permissions are operation gates only. They never substitute for the underlying source resource Permission and Resolver.
- All entries in this matrix remain design-only and `runtimeEligible=false`. The current executable Resource Registry must continue to contain only genuinely implemented source Resolver registrations.

## 5. Required source Resolver acceptance tests

For every row: exact active resource; wrong resource ID; wrong owner/tenant/root; stale row version; inactive/retired resource; revoked assignment; missing source reference; duplicate/ambiguous relationship; permission absent/unknown/disabled; wrong Scope; denied SELF selector; timeout/database failure; connection/transaction mismatch; concurrent revocation/update; audit-source unavailability; sensitive field projection; list/count/export/report predicate parity.

Cross-module adversarial scenarios:
- Employee/Employment without IdentityAccess assignment or Permission is denied.
- Branch membership without exact Warehouse assignment is denied.
- Catalog Item retired after a finalized invoice remains historically readable only through the Sales snapshot; no new Pricing/Inventory use.
- Pricing rule changes never recalculate finalized Sales lines.
- Sales finalization does not create stock or cash transactions.
- Purchasing approval does not create a stock movement.
- Treasury receipt/payment/refund does not mutate Sales/Purchasing documents.
- Audit receipt mismatch or event-class mismatch is unavailable/denied; no local Outbox record becomes a canonical event.
- A report/export cannot broaden or aggregate rows outside the source Resolver's permitted scope.

Run against marker-verified PostgreSQL 18 disposable fixtures on Linux and Windows at the exact reviewed source SHA. A fixture is not a production source module or production authorization evidence.

## 6. Promotion into the machine-readable Resource Registry

This matrix is not sufficient to make a Resolver executable. For each resource, promotion requires all of:
1. The source module's accepted Contracts/Domain/Application/Infrastructure Resolver implementation.
2. A concrete owner persistence contract and, where needed, separately authorized schema/migration.
3. Exact current Permission and role impact accepted by IdentityAccess and the source owner.
4. Source-side exact-row and concurrency tests, plus authorization composition and output-path tests.
5. Source/API host registration and dependency-direction/architecture proof where required.
6. Independent review of the exact code/document SHA and checksum manifest.

Only then may the applicable R1 inventory row move from NOT_IMPLEMENTED/BLOCKED to the verified status supported by evidence and a matching registration be added to executable `resources[]`. No row is promoted by this document or by PR creation.

## 7. Non-authorization

No Permission key, Role grant, database role, LOGIN, GRANT, source Resolver class, API endpoint, runtime registration, migration, SQL/DDL, production data access or G1 is authorized by this matrix.

**END — MDG-IDENTITYACCESS-RESOURCE-RESOLVER-MATRIX-0020-0028-001 v0.1**
