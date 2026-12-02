# Inventory-Owned Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-INVENTORY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0025 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0025 — `database/migrations/0025_inventory_owned_resources.sql` |
| Owner | Inventory |
| Contract inputs | Inventory Logical ERD v0.4; PostgreSQL Physical Design v0.5; Stage 05 v0.1; Cross-Module Technical Contract v1.2 |
| Depends on | Organization Warehouse/Location references (0019/0020); Catalog Item/Variant/UOM identities (0023) |
| Status | PROPOSAL — INVENTORY / ORGANIZATION / CATALOG / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / Posting / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Inventory exclusively owns committed stock movements, movement lines, the quantity ledger, stock-count observations, approved stock adjustments and any rebuildable stock-balance projection. Organization owns Warehouse and StorageLocation masters; Catalog owns Item, Variant and UOM; Sales, Purchasing and RepairOperations own their source documents; Treasury owns money; Accounting owns GL and posting decisions.

A cross-module identifier is an opaque reference. Inventory does not create Warehouse, Location, Item, Variant, Party, Sales/Purchase/Repair document or Treasury records. No consumer may create a second stock ledger. No cross-schema FK/private-table read is assumed.

## 2. Proposed schema and authoritative tables

Proposed schema: `inventory`, owned by Inventory. Aggregate and row identifiers are UUIDv7. Quantity and valuation use exact numeric/integer arithmetic; floating point is prohibited. Exact quantity precision/scale must be accepted before SQL design is frozen.

### 2.1 `inventory.stock_movements` — immutable movement header

Proposed fields: `movement_id` UUID PK; `movement_type_code`; lifecycle/commit state; business date; server `occurred_at_utc`; `source_module_code`; opaque `source_document_id`, optional source version and source line reference; correlation/causation references; reason code/reference; actor AccountId; idempotency key and request fingerprint; immutable commit metadata. A movement becomes a stock fact only after its complete transaction commits. Draft/reservation/pick intent is not stock.

### 2.2 `inventory.stock_movement_lines` — immutable quantity facts

Each line has its own UUID, MovementId FK, positive exact base-UOM quantity plus explicit direction/effect, opaque Catalog VariantId and UomId references, Organization WarehouseId and optional LocationId references, optional lot/serial reference only when a separately accepted tracking policy requires it, and source-line lineage. A transfer has balanced source and destination effects; a correction is a new linked movement. Quantities must not be stored as float/double. The precise quantity representation and allowed scale are OPEN owner decisions.

### 2.3 `inventory.warehouse_commit_sequences`

One authoritative counter row per WarehouseId with the last committed contiguous Warehouse sequence and row version. The Warehouse is Organization-owned and identified only by opaque WarehouseId. Every committed movement receives exactly one movement-level sequence entry for each affected Warehouse. No per-Variant counter, timestamp watermark, UUID sort or non-transactional sequence may substitute for this committed cursor.

### 2.4 `inventory.warehouse_movement_sequences`

Stores the immutable mapping of WarehouseId, positive WarehouseCommitSequence and MovementId. Unique(WarehouseId, WarehouseCommitSequence) and unique(WarehouseId, MovementId). A multi-Warehouse movement creates one entry per affected Warehouse in the same commit.

### 2.5 `inventory.stock_counts`, `stock_count_lines` and `stock_count_observations`

A count aggregate identifies Warehouse, scope, status, expected revision, business date, actor and count policy. Lines identify Variant/UOM and expected scope. Observations are append-only, actor/time-attributed facts; repeated observations are not overwritten. Count completion records the exact source watermark/vector used. Count Permission does not itself approve a stock adjustment.

### 2.6 `inventory.stock_adjustments`

An adjustment binds an immutable count observation or separately approved reason, exact Warehouse/Variant/quantity, expected revision and required approval evidence. Approval and execution are distinct. A committed adjustment produces a normal immutable StockMovement; it never edits prior ledger rows or a projection directly. Separation of Duties and exact approval policy are owner-approved prerequisites.

### 2.7 Rebuildable balance projection

The proposed projection family contains a generation header, per-Warehouse applied-sequence cursor and a Warehouse/Variant balance view/table. It is not authoritative. Every generation records ProjectionName, ScopeKey, GenerationId, source-contract version, start watermark/vector, applied-through watermark, state and reconciliation digest. Only an atomically switched, fully reconciled generation is visible to ordinary readers.

The exact projection table names, whether the balance is materialized or computed, and its partitioning are implementation choices after EXPLAIN/load proof. No projection may receive a direct write that bypasses the ledger.

## 3. Commit, sequence and concurrency protocol

- One local PostgreSQL transaction contains domain mutation, all movement lines, sequence allocation for every affected Warehouse and immutable source audit intent.
- Acquire Warehouse counter locks in ascending WarehouseId order. Multi-Warehouse operations lock all relevant counters in that order.
- Allocate the next sequence while holding its counter lock; movement facts and sequence mapping commit atomically. Rollback must not leave a committed gap.
- Idempotency key + same canonical request fingerprint returns the original movement; same key + changed fingerprint conflicts.
- Authorization, active Warehouse assignment, Catalog identity/UOM validity, source reference and expected aggregate version are revalidated in the commit transaction.
- Cross-module delivery is post-commit and at-least-once; no network call occurs while a domain/counter lock is held.
- Corrections and reversals are new linked movements. Committed movement headers/lines are immutable.
- Negative stock stays OFF unless its independent owner-approved policy and release gate explicitly permit it. This contract does not enable negative stock.

## 4. Cross-module event and valuation boundary

Inventory movement source references are typed opaque references to Sales, Purchasing, RepairOperations or Treasury workflows. The source module cannot claim Inventory fulfillment before Inventory commits the relevant movement. Sales revenue recognition requires separate delivery/control-transfer evidence and Accounting's RecognitionTime decision; a reservation, pick request, invoice, payment or uncommitted decrement is insufficient.

Inventory owns operational valuation facts and rebuildable valuation projections under its approved Stage 05 equations. The current cross-module decision states one Moving Weighted Average pool per BusinessEntityId × VariantId, while an Accounting FE-08 design still has a Warehouse-based inconsistency; FE-08 reconciliation is a blocker for any Accounting posting/cost release. No Journal, GL, Posting Rule or tax decision is created by 0025.

## 5. Resolver and R1 boundary

Proposed owner Resolver: `IInventoryResourceResolver`, not implemented by this contract.

| R1 resource | Required owner lookup | Permission / Scope |
|---|---|---|
| `inventory.stock_position` | Exact active Warehouse × Variant balance from a verified projection generation plus authoritative cursor; confirm Organization Warehouse assignment separately | `inventory.read`, `inventory.export` / WAREHOUSE |
| `inventory.stock_movement` | Exact immutable movement and all lines; validate source references and both Warehouses for transfer | `inventory.receipt.create`, `inventory.issue.create`, `inventory.transfer.create` / WAREHOUSE |
| `inventory.stock_count` | Exact count session, Warehouse, owner, expected version and watermark | `inventory.count.execute` / WAREHOUSE |
| `inventory.stock_adjustment` | Exact adjustment, count/reason evidence, independent approval and commit-time Warehouse assignment | `inventory.adjust.approve` / WAREHOUSE |

The resolver returns Inventory-owned facts only. Organization independently resolves Warehouse/Location lifecycle and actor assignment. Unknown, stale, cross-Warehouse, uncommitted, ambiguous, revoked or unavailable evidence fails closed. Counts, aggregates, exports and dashboard/report queries use the same source predicate before materialization.

## 6. Required PostgreSQL 18 disposable tests

Movement/line atomic commit and rollback; exact UOM quantity arithmetic; source-reference validation; per-Warehouse contiguous sequencing; multi-Warehouse sorted lock order/deadlock tests; concurrent writers; idempotent and changed-payload replay; no committed sequence gap; transfer balance; immutable movement and adjustment facts; count watermark correctness; adjustment SoD; negative-stock OFF; projection shadow rebuild/catch-up/gap quarantine/cutover/zero-difference reconciliation; crash/unknown-commit; restore/rebuild parity; exact Resolver and cross-owner denial. Linux and Windows marker-verified disposable databases only.

## 7. Decisions required before acceptance

Inventory must freeze quantity precision/scale, movement type/effect catalog, source-line reference shape, adjustment approval/SoD, count closure/recount and stale-observation rules, tracking/serial/lot linkage to Catalog, projection grain/generation/cutover policy, load-derived cutover budgets and valuation scope. Organization and Catalog must accept their references. Accounting must resolve FE-08 valuation scope before Posting/cost release. Platform/DBA/Security must accept lock order, ownership, permissions and SQL boundaries.

## 8. Non-authorization

No SQL/DDL or Migration 0025 file is authorized. No production movement, stock seed/import, projection cutover, negative stock, Accounting Posting, role/grant, API/worker/runtime, live apply, G1 or Go-Live is authorized.

**END — MDG-INVENTORY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0025 v0.1**
