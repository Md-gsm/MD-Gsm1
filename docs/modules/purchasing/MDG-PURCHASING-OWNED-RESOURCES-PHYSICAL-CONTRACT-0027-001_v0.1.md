# Purchasing-Owned Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-PURCHASING-OWNED-RESOURCES-PHYSICAL-CONTRACT-0027-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0027 — `database/migrations/0027_purchasing_owned_resources.sql` |
| Owner | Purchasing |
| Depends on | Catalog 0023; Organization Warehouse/Location references; Inventory receipt contract 0025; Treasury settlement contract 0028; Persons Party |
| Status | PROPOSAL — PURCHASING / CATALOG / ORGANIZATION / INVENTORY / TREASURY / ACCOUNTING / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Purchasing exclusively owns purchase documents, purchase lines, supplier-side commercial correction references and procurement approval state. Persons owns supplier Party identity; Catalog owns product/service identity/UOM; Organization owns warehouses/locations; Inventory owns goods receipt, stock movements and inspection; Treasury owns settlement/payment; Accounting owns recognition, supplier payable and GL posting.

Migration 0027 excludes Catalog identity, Inventory movement/stock, Treasury cash facts, Accounting journals, Party master, source Outbox, external bank credentials and production runtime. A purchase document is not a goods receipt and never changes stock by itself.

## 2. Proposed schema and tables

Proposed schema: `purchasing`, owned by Purchasing. IDs are UUIDv7. Monetary fields are integer IRR in the current Iran-market profile; floating point is prohibited. Quantity uses exact numeric with owner-approved precision/scale.

### 2.1 `purchasing.documents`

Fields: `purchase_document_id` UUID PK; stable document number; document kind (for example order or supplier invoice, exact code set owner-controlled); supplier PartyId (opaque Persons reference); lifecycle status; document/business dates; expected WarehouseId as opaque Organization reference; currency; subtotal/discount/tax/total integer amounts; approval state/version; row_version; idempotency key/fingerprint; created/updated and approved actor/UTC metadata; optional source/correction reference.

A Draft may be changed only through version-checked commands. A confirmed/finalized document is immutable. Amendments create a new linked revision/correction record; no silent rewrite of supplier evidence.

### 2.2 `purchasing.document_lines`

Fields: `purchase_line_id` UUID PK; PurchaseDocumentId FK; line number; opaque Catalog ItemId/VariantId/UomId and source version; immutable item/variant/UOM display snapshot; exact ordered quantity; integer unit price and gross/discount/net/tax snapshot amounts; expected delivery date; optional source supplier line reference; row_version while draft. Finalized line snapshot is immutable.

The contract does not assume that Purchasing uses Pricing's customer PriceList engine. Purchase-side supplier terms remain Purchasing-owned unless a separately accepted Pricing contract explicitly extends its scope.

### 2.3 `purchasing.supplier_corrections`

A distinct correction/credit/debit reference linked to the exact source PurchaseDocumentId/version and line(s), with correction kind, supplier reference, reason, amount/quantity adjustment snapshot, actor, approval, UTC and immutable lifecycle. It cannot mutate the original source document.

### 2.4 `purchasing.approval_records` (conditional)

If approval history is not fully represented by immutable AuditSecurity events plus aggregate state, Purchasing must submit a separate bounded owner decision for a local approval evidence table. This contract does not invent an approver matrix or add a shadow identity/permission model. Existing accepted IdentityAccess permission and Separation-of-Duties decisions remain mandatory.

## 3. Goods receipt, returns and settlement boundaries

- Approval of a purchase order does not create stock. Only Inventory can create a committed GoodsReceipt/StockMovement, linked to exact PurchaseDocumentId/version and PurchaseLineId with received quantity.
- Partial deliveries and multiple receipts must be supported. Cumulative accepted quantity cannot exceed the ordered/approved quantity except through a separately approved amendment or over-receipt policy.
- Inventory owns inspection, discrepancy, quarantine and sellable disposition. Purchasing stores opaque receipt references and supplier discrepancy/correction facts.
- Supplier return entitlement/correction is Purchasing-owned; physical shipment/stock issue is Inventory-owned; money refund/credit settlement is Treasury-owned.
- Payment or cheque settlement does not finalize or rewrite the purchase document. Treasury owns allocations to the source obligation; Accounting owns the accounting result.
- All cross-module side effects are linked references, not direct writes or distributed transactions.

## 4. Cross-module Resolver boundary

Proposed Resolver: `IPurchasingDocumentResourceResolver`, not implemented.

R1 resource: `purchasing.document`; permissions `purchasing.read`, `purchasing.create`, `purchasing.approve`; allowed scopes BUSINESS and WAREHOUSE. The resolver returns the exact Purchasing-owned document, lifecycle/version, supplier opaque PartyId and line/source reference set. Warehouse scope is independently confirmed by Organization; GoodsReceipt is independently resolved by Inventory; settlement is independently resolved by Treasury. Approval does not imply Warehouse assignment or stock mutation.

The same source predicate protects list/detail/search/count/pagination/export/report/print. Caller-supplied supplier, warehouse, employee or approver IDs are selectors only, never proof. Unknown, stale, duplicate, unavailable or cross-owner evidence fails closed.

## 5. Required PostgreSQL 18 disposable tests

Draft edit concurrency; finalize immutability; exact totals; supplier Party and Catalog references; partial and repeated GoodsReceipt linkage; over-receipt denial unless separately approved; supplier correction without mutation of original document; purchase approval without Inventory/Treasury side effect; over-allocation/settlement prevention; no role/permission inferred from employment; idempotent retry/unknown commit; transactional audit-intent rollback; Resolver/WAREHOUSE scope negative tests; Linux/Windows marker-verified parity.

## 6. Decisions required before acceptance

Purchasing must ratify document types/statuses, numbering, approval/SoD matrix, supplier invoice/order relationship, line quantity precision, over/under-receipt, partial delivery, supplier correction/return and attachment/evidence references. Persons, Catalog, Organization, Inventory, Treasury and Accounting must accept all reference and handoff contracts. Platform/DBA/Security must accept locks, ownership and permission model.

## 7. Non-authorization

No SQL/DDL or Migration 0027 file is authorized. No supplier seed/import, goods receipt, stock update, payment, posting, role/grant, worker/API, runtime, production apply, G1 or Go-Live is authorized.

**END — MDG-PURCHASING-OWNED-RESOURCES-PHYSICAL-CONTRACT-0027-001 v0.1**
