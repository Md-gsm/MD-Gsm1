# Sales and Returns — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-SALES-RETURNS-PHYSICAL-CONTRACT-0026-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0026 — `database/migrations/0026_sales_returns_owned_resources.sql` |
| Owner | Sales/Billing |
| Depends on | Catalog 0023; Pricing 0024; Persons Party references; Organization scope; Inventory fulfillment contract 0025 |
| Status | PROPOSAL — SALES / CATALOG / PRICING / PERSONS / INVENTORY / TREASURY / ACCOUNTING / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / Posting / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Sales/Billing owns commercial sales documents, invoice lines, final commercial snapshots, customer-facing commercial acknowledgements, return entitlement and linked commercial correction/credit documents. Persons owns Party identity/contact data; Catalog owns item/variant/UOM; Pricing owns price rules; Inventory owns stock movement/fulfillment; Treasury owns receipts/payments/refunds; Accounting owns tax/accounting recognition and journals where separately accepted.

Migration 0026 excludes Catalog/Pricing master records, Inventory quantity or fulfillment facts, Treasury transactions, Accounting posting/GL, legal rate tables and source Outbox. No direct cross-owner write is permitted.

## 2. Proposed schema and tables

Proposed schema: `sales`, owned by Sales/Billing. Document/line IDs are UUIDv7. Monetary values are exact integer IRR in the current Iran-market profile; float/double is prohibited. Quantity precision/scale and any supported currency extension remain owner decisions.

### 2.1 `sales.documents`

Fields: `sales_document_id` UUID PK; stable unique document number; document kind; PartyId (opaque Persons reference); lifecycle status; issue/business dates; currency code; subtotal, discount, tax and total integer amounts; row_version; idempotency key/fingerprint; created/updated actor and UTC timestamps; finalization time/actor; optional original/correction relationship. A finalized document is immutable. No physical delete or in-place rewrite of a finalized header is allowed.

### 2.2 `sales.document_lines`

Fields: `sales_line_id` UUID PK; SalesDocumentId FK; stable line number; opaque Catalog ItemId/VariantId/UomId and source version; immutable item/variant code and display snapshot; exact quantity; PriceListId/PriceRuleId/rule version as opaque Pricing references; unit price, gross, discount allocation, net and tax snapshot amounts; optional approved serial/IMEI/lot identity snapshot; row version while draft. A finalized line and all commercial/tax snapshots are immutable.

Every line preserves the inputs and calculation outputs necessary to explain the final amount. A later Catalog name, UOM conversion or Pricing rule change cannot rewrite a historic invoice. Tax result/rate fields may be populated only from the separately accepted legal/tax authority contract; absence or unresolved applicability is explicit, never replaced with an invented rate.

### 2.3 `sales.returns` and `sales.return_lines`

A Return is a distinct aggregate linked to the exact original SalesDocumentId/version and original SalesLineId. It has its own UUIDv7, document number, return reason, request/approval/finalization state, actor/time evidence and row version. Return lines record requested/accepted commercial quantity, original line reference, amount/tax correction snapshot and status. One original line may have multiple partial returns; total accepted quantity cannot exceed the remaining returnable amount under the owner-approved rule.

A return entitlement/credit document is not a physical Inventory receipt and is not a Treasury refund. Inventory owns inspection, quarantine, disposition/restock and movement. Treasury owns cash refund execution and allocation. Sales stores opaque immutable references to those source outcomes.

### 2.4 `sales.correction_links` (or equivalent linked correction relation)

Records the immutable relation between a finalized source document and a new corrective/reversal/credit document: source document/version, new document/version, correction kind, reason, actor and UTC timestamp. Exact physical representation may be a self-reference plus typed link table; it must support multiple corrections without mutating the original document.

## 3. Finalization, immutability and commercial rules

- Draft commands use expected row_version, idempotency key and commit-time permission/Party/Catalog/Pricing validation.
- Finalization freezes document and line snapshots, totals, tax determination state and actor/time provenance in one transaction.
- Finalized documents/lines are immutable; correction is a new linked document and immutable source event.
- Line/document discount allocation is deterministic and sums exactly to the saved total; tie-break and rounding policy must be accepted by Pricing and Sales before implementation.
- No current Pricing rule is recalculated when reading a finalized invoice.
- Sales may record a commercial handover acknowledgement, but cannot authoritatively assert Inventory movement or stock fulfillment.
- SalesDocumentFinalized, invoice issue, payment receipt, settlement, reservation, pick-list or uncommitted decrement alone is not delivery/control-transfer evidence.
- Revenue recognition remains an Accounting decision based on immutable Sales snapshots plus committed Inventory fulfillment/delivery evidence and approved RecognitionTime. Sales does not create a Journal or choose GL accounts.

## 4. Cross-module reference contract

- PartyId is opaque; Persons validates exact Party existence/lifecycle. Sales does not copy Party master data.
- ItemId/VariantId/UomId and version are obtained from Catalog; Sales retains immutable display/unit snapshot.
- PriceListId/PriceRuleId/version and calculation trace are obtained from Pricing; Sales line is the final commercial snapshot owner.
- Inventory returns committed fulfillment/movement reference(s) tied to exact Sales document version and line; partial/multiple fulfillment is supported.
- Treasury Receipt/Refund references are opaque; Sales does not mutate payment state.
- Accounting receives immutable source references through its approved contracts; no direct Sales-to-GL write.

No cross-schema FK/private-table access is assumed. The source owner validates its own reference and returns a versioned result.

## 5. Resolver and R1 permission boundary

Proposed Resolver: `ISalesResourceResolver`, not implemented by this contract.

| R1 resource | Lookup | Permission / Scope |
|---|---|---|
| `sales.invoice` | Exact Sales-owned document, lifecycle and immutable version; validate Party/Catalog/Pricing references through their owners | `sales.read`, `sales.create`, `sales.discount.approve` / BUSINESS |
| `sales.return` | Exact return linked to source invoice/version/line; validate approval state and source entitlement | `sales.refund.approve` / BUSINESS |

A Sales Permission does not confer Inventory or Treasury access. Return approval is not payment execution. The same row predicate protects list/detail/count/search/export/report/print paths. Unknown, inactive, stale, ambiguous, revoked or unavailable source evidence denies.

## 6. Required PostgreSQL 18 disposable tests

Draft concurrency/idempotency; exact amount and discount allocation; immutable finalization; catalog/price version snapshot stability; missing/expired Pricing and Party validation; tax unresolved/invalid fail-closed; partial fulfillment and multi-line mapping; sale finalization without stock mutation; partial/multiple returns with remaining quantity cap; finalized document correction by linked new document; return approval without Inventory/Treasury side effects; duplicate replay/unknown commit; permission/Resolver exact-row filters for every output path; rollback atomicity and AuditSecurity outage; Linux/Windows marker-verified parity.

## 7. Decisions required before acceptance

Sales must ratify document numbering, types/statuses, line snapshots, discount allocation, tax snapshot authority, commercial handover evidence, return limits/reasons and correction semantics. Pricing must ratify calculation/rounding; Persons/Catalog/Inventory/Treasury must accept the relevant contracts; Accounting must accept RecognitionTime and revenue evidence separately. Legal/tax authority must approve any tax payload. DBA/Platform/Security must accept concurrency, locks, permissions and ownership.

## 8. Non-authorization

No SQL/DDL or Migration 0026 file is authorized. No invoice issuance, revenue posting, stock mutation, cash/refund mutation, tax-rate seed, live API, role/grant, runtime activation, production apply or G1 is authorized.

**END — MDG-SALES-RETURNS-PHYSICAL-CONTRACT-0026-001 v0.1**
