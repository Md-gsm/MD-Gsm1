# Resource-Owner Physical Contract Bundle — Migrations 0020–0028

| Field | Value |
|---|---|
| Document ID | MDG-RESOURCE-OWNER-PHYSICAL-CONTRACT-BUNDLE-0020-0028-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Repository / Review vehicle | Md-gsm/MD-Gsm1 / PR #144, targeting PR #92 integration branch |
| Coverage | All nine canonical reservation slots 0020–0028 |
| Governing reservation registry | `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` |
| Governing Master | MDG-ARCH-MASTER-001 v3.0.4 — sole current Architecture/Accounting Master |
| Status | INTEGRATED PHYSICAL DESIGN PROPOSALS — DOMAIN OWNER / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED FOR ALL NINE SLOTS |
| Runtime / G1 / Production | NOT AUTHORIZED |

## 1. Binding purpose and interpretation

This bundle provides one coordinated physical-contract package for every reserved Migration from 0020 through 0028. It fixes the bounded data ownership, proposed schema/table shapes, cross-module reference rules, transaction semantics, Resolver obligations, dependencies and disposable acceptance evidence as one integrated design. It does not merge the nine owners into one schema or transfer data ownership to WG-0, Platform or IdentityAccess.

The bundle is the common review index for the nine slots. The detailed 0020 Organization and 0021 Platform proposals remain their own controlled documents and are linked below. Detailed owner proposals for 0022–0028 are included in this same review package. A proposal is not an owner acceptance, SQL authorization, implementation or release.

## 2. Canonical migration-to-owner map

| Migration | Canonical owner | Bounded physical resources | Detailed contract |
|---:|---|---|---|
| 0020 | Organization | Organization, OrganizationUnit, Employee, Employment, StorageLocation | [Organization physical contract](../organization/MDG-ORGANIZATION-CORE-RESOURCES-PHYSICAL-CONTRACT-001_v0.1.md) |
| 0021 | Platform | Versioned authoritative `platform.settings` | [Platform settings contract](../platform/MDG-PLATFORM-SETTINGS-PHYSICAL-CONTRACT-001_v0.1.md) |
| 0022 | AuditSecurity | Durable, idempotent ACK/receipt for events already accepted in 0011 | [AuditSecurity receipt contract](../security/MDG-AUDITSECURITY-DURABLE-ACK-PHYSICAL-CONTRACT-001_v0.1.md) |
| 0023 | Catalog | Item/service identity, variants and UOM/conversion resources | [Catalog physical contract](../modules/catalog/MDG-CATALOG-OWNED-RESOURCES-PHYSICAL-CONTRACT-001_v0.1.md) |
| 0024 | Pricing | Price lists, versioned price/discount rules and applicability | [Pricing physical contract](../modules/pricing/MDG-PRICING-OWNED-RESOURCES-PHYSICAL-CONTRACT-001_v0.1.md) |
| 0025 | Inventory | Immutable stock movement ledger, Warehouse sequence, count/adjustment controls and rebuildable balances | [Inventory physical contract](../modules/inventory/MDG-INVENTORY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0025-001_v0.1.md) |
| 0026 | Sales/Billing | Sales documents/lines, immutable snapshots, returns and linked corrections | [Sales/Returns physical contract](../modules/sales/MDG-SALES-RETURNS-PHYSICAL-CONTRACT-0026-001_v0.1.md) |
| 0027 | Purchasing | Purchase documents/lines and supplier-side correction references | [Purchasing physical contract](../modules/purchasing/MDG-PURCHASING-OWNED-RESOURCES-PHYSICAL-CONTRACT-0027-001_v0.1.md) |
| 0028 | Treasury | Cash/bank accounts, instruments, receipts/payments, allocations/refunds, cheques and reconciliations | [Treasury physical contract](../modules/treasury/MDG-TREASURY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0028-001_v0.1.md) |

All exact migration paths and scope exclusions remain governed by the canonical migration registry; this bundle does not renumber, rename, release or supersede any reservation.

## 3. Shared physical and application rules

### 3.1 Ownership and reference rules

1. Each business fact has one canonical writer/owner. A consumer may store an opaque source identifier and version, but cannot create or mutate the source owner's aggregate.
2. Cross-module identifiers such as PartyId, AccountId, WarehouseId, ItemId, VariantId, UomId, SalesDocumentId, PurchaseDocumentId, MovementId and AuditEventId are opaque contract references.
3. No cross-schema foreign key, direct private-table read or consumer-owned shadow master is assumed. A cross-owner existence/lifecycle check uses a published owner contract and an explicitly accepted transaction/consistency boundary.
4. A name/value snapshot stored by a finalized document is an immutable historical explanation; it is not a second canonical master.
5. AuditSecurity is the sole owner of the central event ledger, stream order, chain hash and durable ACK. No migration in 0020–0028 may create a duplicate central ledger or a source Outbox. Source-owned Outbox adoption requires a separate source-owner contract, reservation and SQL authorization.
6. IdentityAccess evaluates the current exact Permission from the validated session. Employment, a Party role, a Branch/Warehouse assignment, dashboard/report access or a client-supplied identifier never creates a Permission or substitutes for source ownership.

### 3.2 Persistence primitives

- New aggregate identifiers are server-generated UUIDv7 unless a pre-existing, explicitly accepted identifier contract controls the resource.
- Instants are server-generated `TIMESTAMPTZ` UTC. Business dates are stored as `DATE` and interpreted under the separately approved business-calendar policy.
- Mutable aggregates use positive row/version tokens and compare-and-swap. Version increments occur only for accepted state changes.
- Finalized financial/commercial documents, committed ledger facts, audit receipts and accepted history/evidence are immutable. Corrections are new linked records.
- Money is exact integer IRR for the current Iran-market profile; float/double is prohibited. Any currency extension requires an explicit currency and FX decision.
- Quantities use exact arithmetic. Their precision/scale, conversion/rounding and overflow behavior must be ratified by the owning module before physical DDL is frozen; no arbitrary scale is assumed here.
- Every mutation has server-derived actor, UTC time, reason where required, idempotency identity and canonical request fingerprint. Same key/same fingerprint replays the original result; same key/different fingerprint is a conflict.
- Unknown-commit recovery uses the same immutable identity and payload fingerprint. No caller-generated timestamp, actor, permission, scope or source status is treated as authoritative.

### 3.3 Transaction and failure rules

- Every local business mutation, its source-local immutable audit intent and its initial local delivery state commit in the source owner's single PostgreSQL transaction only after a separate accepted Outbox schema contract/reservation exists.
- No network call is made while business, stream-head, Warehouse sequence or allocation locks are held. Cross-module delivery is at-least-once, not exactly-once.
- A write revalidates the live Permission and source-owned state in its commit transaction under the approved Platform lock order. Stale revision, revoked assignment, unavailable owner source, mismatched transaction, timeout or integrity conflict fails closed.
- The system never treats a timeout as success. Unknown-commit recovery queries the original idempotency/EventId under the same owner contract.
- No compensating action silently edits a finalized source record. Corrections/refunds/reversals are new, linked owner facts.

## 4. Dependency and integration map

The following separates physical migration prerequisites from runtime contract dependencies. A runtime contract dependency does not imply a cross-schema FK or change the numeric sequence.

| Slot | Physical prerequisite | Cross-module contract dependencies / ordering notes |
|---:|---|---|
| 0020 | Existing Organization baseline; StorageLocation's Warehouse reference relies on the Organization Warehouse contract reserved in 0019 | 0019's schema acceptance and dependency order must be reconciled before 0020 can be authored; 0018 history/Hold/Retention remains separate |
| 0021 | Platform/Infrastructure baseline 0001 | Independent of business-domain records; must not absorb IdentityAccess session settings or secrets |
| 0022 | Canonical event and stream-head structures from 0011 | Event insert, stream-head advance and receipt insert share one AuditSecurity transaction; source Outbox remains independently owned |
| 0023 | No product-schema prerequisite | Publishes Item/Variant/UOM identities for Pricing, Inventory, Sales, Purchasing and RepairOperations |
| 0024 | 0023 contract available | Pricing validates Catalog references; Sales stores a fixed quote/rule version snapshot |
| 0025 | Organization Warehouse/Location contracts (0019/0020) and Catalog Variant/UOM contract (0023) | Inventory alone commits movement facts; Sales/Purchasing/RepairOperations provide opaque origins; Accounting/FE-08 cost reconciliation remains a separate blocker |
| 0026 | 0023 and 0024 contracts; applicable Organization scope | Inventory 0025 owns fulfillment/return stock movement; Treasury 0028 owns payment/refund; Accounting separately owns RecognitionTime and posting |
| 0027 | Catalog 0023 and Organization Warehouse references | Inventory 0025 owns goods receipt; Treasury 0028 owns supplier settlement; Purchasing does not create either |
| 0028 | Treasury's own core contract | Sales 0026 and Purchasing 0027 publish source obligations/return references; Treasury owns money receipts/payments/refunds and cannot rewrite the source documents |

The dependency from 0020 to 0019 and from 0022 to 0011 must be explicitly checked against their final accepted physical keys and constraints before SQL authorization. The current reservations do not by themselves establish that prerequisite DDL is authorized.

## 5. Module interaction invariants

### Catalog → Pricing / Inventory / Sales / Purchasing / RepairOperations
Catalog alone publishes stable Item, Variant and UOM identity. Pricing references eligible Item/Variant; Inventory uses Variant and base UOM; Sales/Purchasing snapshot current Item/Variant/UOM identity. Historic documents and ledger replay remain stable after a Catalog rename or retirement.

### Pricing → Sales
Pricing calculates and explains a quote using an immutable rule/list version, exact quantity/UOM, time and applicability context. Sales owns the finalized line snapshot. Sales price override is not permission to change Pricing rules. An unavailable or ambiguous price result never falls back to a hard-coded price.

### Organization → Inventory / Purchasing / Sales / access control
Organization owns Business/Branch/Warehouse/StorageLocation and Account assignments under its own migration contracts. Inventory, Sales and Purchasing only reference the approved resource IDs. Warehouse access requires the exact active Warehouse assignment; Branch membership does not imply Warehouse access. Employment does not imply software permission.

### Inventory ↔ Sales / Purchasing / RepairOperations
Inventory alone commits stock movement/fulfillment. Sales/Purchasing/RepairOperations provide immutable source document/line references. Reservations, pick requests and source document finalization are not committed stock facts. Return entitlement, physical stock receipt/disposition and cash refund remain separate owner facts.

### Sales / Purchasing ↔ Treasury
Sales and Purchasing own the obligations and correction documents. Treasury owns actual receipts, payments, cheque status, allocation and refund facts. Treasury validates source obligation state through owner contracts; it never mutates the source document.

### Accounting boundary
Accounting owns COA, journal, fiscal periods, posting identity and recognition decisions under its own 0009/Accounting contract. Source module facts are evidence, not a direct Journal write. No migration in 0020–0028 grants posting capability, chooses an account, adds a tax rate or closes FE/Posting gates.

### AuditSecurity boundary
Sources persist their own immutable event intents only after a source-owned Outbox reservation exists. AuditSecurity owns the canonical event and receipt. 0022 extends receipt evidence only; it does not duplicate 0011 or source Outbox storage. A receipt proves durable ingestion of the exact intent, not legal approval, source authorization or production audit readiness.

## 6. IdentityAccess Resolver and permission contract

The exact R1 mapping is published separately in [the Resolver matrix](../security/MDG-IDENTITYACCESS-RESOURCE-RESOLVER-MATRIX-0020-0028-001_v0.1.md). Every source Resolver:
- belongs to the source data owner, not IdentityAccess;
- receives the exact caller-owned open connection/transaction when transaction-scoped authorization is required;
- returns facts for one exact resource and authoritative relationships only;
- evaluates the current source lifecycle and all source-specific relationships before materialization;
- is composed with exact active IdentityAccess Permission, allowed Scope, RecordAccess and current resource state;
- returns Denied/Unavailable on missing, stale, ambiguous, inactive, revoked, timeout, DB error or contract mismatch;
- never trusts client-supplied actor, role, owner, employee, Party, Branch, Warehouse, document or assignment identifiers as proof;
- applies the same row predicate before list/detail/search/count/pagination/export/print/report/dashboard/aggregate materialization.

This package does not add Permission keys or role grants. Existing R1 keys are mapped only as presently published; every blank/absent permission mapping remains blocked until IdentityAccess and the resource owner accept it. The Resolver matrix is a design contract, not executable registration. Unimplemented resolvers must not be added to the executable `resources[]` array or marked runtime-eligible.

## 7. Required integrated PostgreSQL 18 acceptance

Each slot must pass owner-specific tests in its detailed contract. The integrated acceptance also requires:

1. All nine exact owner tables have no cross-owner write path and no duplicate canonical master.
2. A consumer cannot read a source owner's private tables or create/update that owner's records.
3. Cross-owner IDs and versions are validated through the named source contract; stale/inactive/missing references fail closed.
4. The owner transaction, row-version, idempotency, unknown-commit and correction/reversal behavior is proven under concurrency and forced failure.
5. Audit intent commits/rolls back atomically with the source fact after a separately authorized Outbox schema becomes available; 0022 receipt only acknowledges the exact committed canonical event.
6. All finalized documents and committed ledgers are immutable; every correction is linked and independently inspectable.
7. Reports, exports, counts and pagination cannot bypass the owner Resolver or expose denied rows/totals.
8. Test databases are explicitly marker-verified disposable PostgreSQL 18 instances. Linux and Windows results must refer to the same exact source SHA. No production database credentials or production objects are used.
9. Migration-resource uniqueness and dependency checks, architecture/ownership tests and the SHA256 manifest pass at the exact reviewed head.

A passing fixture/test is not source implementation, owner acceptance, migration authorization, production deployment evidence or G1.

## 8. Required decisions and owner acceptance

| Owner / authority | Required acceptance before the affected design can be frozen |
|---|---|
| Organization | Confirm 0020 field/codelist details, canonical root/singleton recovery, Employee/Employment semantics, StorageLocation parent constraints and 0019 dependency |
| Platform | Confirm 0021 key/value/version/cache/critical-setting semantics, lock order and transaction envelope; accept cross-module platform controls |
| AuditSecurity | Confirm 0011 event keys and 0022 receipt FK/uniqueness/repair semantics, plus event read classifications |
| Catalog | Confirm item/service/variant/UOM code catalogs, conversions, tracking policy, retirement and historical identity behavior |
| Pricing | Confirm configurable list selection, rule kinds, applicability language, discount stacking/rounding, version activation and override semantics |
| Inventory | Confirm quantity precision, movement kind catalog, Warehouse sequencing, count/adjustment policy, projection generation/cutover budgets and valuation reconciliation |
| Sales/Billing | Confirm document lifecycle/numbering, immutable commercial/tax snapshots, discount allocation, handover/return/correction and revenue evidence |
| Purchasing | Confirm document kinds/approvals, supplier corrections, quantities, partial/over receipt and source obligation semantics |
| Treasury | Confirm cash/instrument catalog, classification, allocation/overpayment/refund policy, cheque lifecycle, statement import and reconciliation |
| Persons / source owners | Confirm Party references and lifecycle contract where used |
| Accounting | Accept valuation/RecognitionTime/posting evidence interfaces; resolve FE-08 conflict before a cost/Posting release |
| IdentityAccess | Accept exact permission keys, role impact, source Resolver contracts, RecordAccess and Scope composition |
| WG-0 / DBA / Security | Confirm exact migration order/path/object list, schema owner, integrity constraints, ACL evidence and explicit SQL authoring/apply authorization |

Open decisions are deliberately named rather than replaced by assumed enums, amounts, rates, permissions, lock ranks or legal policies.

## 9. Explicit authorization boundary

All nine migrations remain exactly as registered: **RESERVED — SQL NOT AUTHORIZED**. Reservation is only custody of a unique number/path and bounded scope.

This bundle does not authorize:
- creation of any `database/migrations/0020_*.sql` through `0028_*.sql`;
- SQL/DDL authoring, disposable product-migration replay or any database apply;
- production schema/object/role/LOGIN/credential/grant creation or privilege changes;
- source Outbox tables, extra ledger/ACK/checkpoint/anchor structures outside each approved scope;
- source module activation, production Resolver registration, API/worker provisioning or runtime/G1;
- Catalog/Pricing/Inventory/Sales/Purchasing/Treasury seeds/imports;
- Accounting posting, tax/legal-rate activation, production restore or Go-Live.

Before a product Migration is authored, the exact owner-accepted physical contract, any prerequisite schema contract, WG-0 registry custody, DBA/Platform/Security review and explicit Product Owner SQL authorization must all be visible. Production apply is a separate later authorization.

**END — MDG-RESOURCE-OWNER-PHYSICAL-CONTRACT-BUNDLE-0020-0028-001 v0.1**
