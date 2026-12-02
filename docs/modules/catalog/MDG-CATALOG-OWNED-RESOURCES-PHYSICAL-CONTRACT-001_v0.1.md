# Catalog-Owned Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-CATALOG-OWNED-RESOURCES-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0023 — `database/migrations/0023_catalog_owned_resources.sql` |
| Owner | Catalog |
| Depends on | No product-schema dependency; consumers require the published Catalog contract |
| Status | PROPOSAL — CATALOG / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Catalog is the one canonical owner of item/service identity, sellable/storable variants and unit-of-measure definitions/conversions. Sales, Purchasing, Pricing, Inventory and RepairOperations consume Catalog references through published contracts. They MUST NOT create competing item masters or write Catalog tables.

Migration 0023 is bounded to item/service identity and units of measure. It excludes price lists/rules (0024), stock and stock valuation (0025), sales/purchase documents (0026/0027), Treasury, source Outbox, Accounting and tax/legal-rate policy.

## 2. Proposed schema and tables

Proposed schema: `catalog`, owned by Catalog. Proposed identifiers are server-generated UUIDv7. Names/codes are not natural primary keys.

### 2.1 `catalog.items`

| Column | Proposed type | Contract |
|---|---|---|
| `item_id` | `uuid` | PK, UUIDv7 |
| `item_code` | `text` | Required stable business code, unique under the accepted normalization rule |
| `item_kind_code` | `text` | Required Catalog-owned kind: goods or service; final code set owner-controlled |
| `display_name` | `text` | Required trimmed display label |
| `description` | `text` | Optional descriptive text; not an identity key |
| `lifecycle_status_code` | `text` | Required versioned Catalog lifecycle code |
| `row_version` | `bigint` | Positive optimistic-concurrency version |
| `created_at_utc`, `updated_at_utc` | `timestamptz` | Server-generated UTC |
| `created_by_account_id`, `updated_by_account_id` | `uuid` | Opaque authenticated actor references |

### 2.2 `catalog.variants`

Represents a distinct purchasable/sellable/storable unit under an item. A variant has its own stable `variant_id`, unique `variant_code` within its Item, lifecycle code, base `uom_id`, tracking-policy reference/code, row version and actor/time attribution. A service item may have no stock variant unless its approved business model requires one. A stock-tracked goods item must resolve to an active variant and a valid base UOM.

Variant identity cannot be changed by Pricing, Sales, Purchasing or Inventory. Changes that alter a unit's meaning require a new variant or a versioned owner-approved transition, never an in-place reinterpretation of historic movements/documents.

### 2.3 `catalog.units_of_measure`

Stores stable UOM identity, code, display name, quantity dimension, lifecycle status and row version. The code set, symbol, dimension vocabulary and whether a UOM is global or installation-configured are Catalog owner decisions. A code is unique under the final accepted normalization/collation rule.

### 2.4 `catalog.uom_conversions`

Stores versioned conversion relationships between compatible UOMs using exact rational factors (`factor_numerator` and `factor_denominator`, both positive integers) rather than floating-point arithmetic. Each conversion binds source UOM, target UOM, version, effective range, lifecycle status and actor/time attribution. Reverse conversion behavior, transitive closure, rounding and effective-date overlap policy must be explicit; no implicit lossy conversion is permitted.

The exact numeric bounds for conversion factors and operational quantity precision are OPEN decisions; no arbitrary precision is silently assumed.

## 3. Integrity and lifecycle invariants

- Item code and variant code normalization are deterministic, Unicode-safe and owner-published. No runtime-dependent culture-sensitive comparison.
- A Variant belongs to exactly one Item; the same Item cannot have duplicate active VariantCode.
- Base UOM and conversion endpoints must be active and have compatible quantity dimensions.
- A stock-tracked Variant cannot be activated without a valid base UOM and approved tracking policy.
- Retired or inactive items/variants/UOMs remain addressable for historical documents and ledger replay; they cannot be selected for new operations.
- Physical deletion is RESTRICT for any identity referenced by historical module documents or movements. Retirement is a new lifecycle transition with audit evidence.
- No category, barcode, IMEI, serial, manufacturer or device-type master is added unless the Catalog owner confirms its source and lifecycle in a versioned extension; no such fields are inferred as universally applicable.
- No price, discount, tax rate, quantity-on-hand, cost, warehouse, supplier or customer fact is stored in Catalog.

## 4. Cross-module reference contract

Consumers store opaque `ItemId`, `VariantId` and `UomId` references plus the source version/snapshot required for historical interpretation. No consumer writes Catalog data. Cross-schema FKs/private-table reads are not assumed. Catalog's published resolver/API validates exact identity, active lifecycle, variant-to-item relationship and UOM compatibility before the consumer commits its own document/movement.

A historical finalized document retains its own immutable item code/name/variant/UOM snapshot as required by the document contract; it does not depend on the mutable current display name.

## 5. Resolver and R1 permission boundary

R1 resource key: `catalog.item`; candidate owner Resolver: `ICatalogItemResourceResolver` (proposed, not implemented). Existing permission mapping is limited to `inventory.item.create` and `inventory.item.update`; this document does not add catalog.* Permission keys or grant access. Exact ResourceId, current Catalog lifecycle and Item/Variant relationship must be resolved from Catalog-owned persistence. Unknown or inactive resources fail closed.

## 6. Required disposable PostgreSQL 18 tests

Item and Variant UUIDv7 identity; deterministic code normalization/collation; duplicate code prevention; goods/service and variant rules; inactive/retired historical references; UOM dimension mismatch and conversion direction; exact rational conversion and overflow/rounding; concurrent conversion version changes; stale row_version; idempotency/unknown-commit replay; restricted physical delete; exact Resolver rows and negative/ambiguous/unavailable cases; consumer cannot write/read private Catalog tables; Linux/Windows marker-verified disposable parity.

## 7. Decisions required before acceptance

Catalog must ratify item-kind/status codes, item and variant code normalization/length/case, Variant requirement for service/goods, global vs installation UOM catalog, dimensions and conversion policy, factor numeric limits and rounding, tracking-policy ownership, lifecycle retirement semantics and allowed snapshots. Pricing, Inventory, Sales, Purchasing and RepairOperations must accept the relevant cross-module contracts. Platform/DBA/Security must accept lock order, ownership, permissions and SQL boundaries.

## 8. Non-authorization

No SQL/DDL or Migration 0023 file is authorized. No seed/import, pricing, stock, document, tax, API, runtime, Role/Permission grant, LOGIN, production database apply or G1 is authorized.

**END — MDG-CATALOG-OWNED-RESOURCES-PHYSICAL-CONTRACT-001 v0.1**
