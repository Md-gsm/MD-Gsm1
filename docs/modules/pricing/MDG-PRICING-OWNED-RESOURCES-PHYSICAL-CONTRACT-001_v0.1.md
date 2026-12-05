# Pricing-Owned Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-PRICING-OWNED-RESOURCES-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0024 — `database/migrations/0024_pricing_owned_resources.sql` |
| Owner | Pricing |
| Depends on | Catalog identities/contracts from 0023; no cross-schema FK is assumed |
| Status | PROPOSAL — PRICING / SALES / CATALOG / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Pricing owns price lists, versioned price/discount rules and rule applicability metadata. Catalog owns Item/Variant/UOM identity. Sales/Billing owns finalized commercial document lines and immutable price/discount snapshots. Purchasing owns purchase-side commercial terms if a future contract explicitly delegates purchase pricing to Pricing; this reservation does not silently do so. Tax/legal rates remain with their separately designated policy owner and are not invented here.

Migration 0024 excludes Catalog master data, Sales invoice snapshots/posting, Inventory stock/cost, Treasury receipts/payments, tax-rate tables, source Outbox, Accounting journals and runtime configuration.

## 2. Proposed schema and tables

Proposed schema: `pricing`, owned by Pricing. IDs are UUIDv7, all money is exact integer minor-unit money (IRR for the current Iran-market profile); floating-point values are prohibited. Currency extensibility requires an explicit product decision and must not make an unlabelled amount possible.

### 2.1 `pricing.price_lists`

Fields: `price_list_id` UUID PK; stable unique `price_list_code`; name; lifecycle status; effective-from/to dates; priority/selection rank; positive `row_version`; created/updated UTC; opaque actor attribution. The number and business labels of configurable lists are owner data, not hard-coded schema enums. At most one effective version for the same key/selection context may be active unless an explicit precedence rule resolves overlap.

### 2.2 `pricing.price_rules`

Fields: `price_rule_id` UUID PK; `price_list_id` FK to Pricing-owned list; immutable `rule_version`; `rule_kind_code` (unit price or discount); optional opaque Catalog ItemId/VariantId references; exact amount or percentage/rational discount representation; effective interval; status; priority; row version; created/approved attribution and UTC times. Rule version and effective range are explicit; historic rules are never overwritten to change prior documents.

Discount percentages must use a bounded exact decimal/rational representation with an owner-approved scale, not float. Finalized monetary amounts are stored as integer IRR. Whether discount rules are additive, exclusive, capped or stackable is an OPEN Pricing decision and cannot be inferred by the engine.

### 2.3 `pricing.price_rule_applicability`

Stores normalized applicability predicates owned by Pricing: rule version, applicability dimension/type, opaque reference/value, exact comparator code and optional quantity interval. The set of supported dimensions (for example item, variant, customer segment or quantity band), predicate composition (AND/OR), normalization, uniqueness and evaluation precedence are owner-versioned. No Party name/contact, employment, account role, Warehouse or stock balance is copied into Pricing.

### 2.4 `pricing.price_rule_approvals` (conditional, not mandatory DDL)

An approval-evidence table is included only if Pricing owner policy determines that approval history is not fully represented by immutable AuditSecurity events plus rule version state. Until that decision is made, no approval table is authorized or assumed. The rule lifecycle must nevertheless prevent an unapproved version from becoming effective.

## 3. Resolution and calculation contract

The Pricing application resolves a complete quote for a specified transaction timestamp, Item/Variant, exact quantity/UOM, customer or segment selector where applicable, and selected PriceList. It returns the chosen rule IDs/versions, normalized inputs, calculation trace, currency and rounded integer result. Callers must not implement an alternative pricing algorithm.

Rule selection is deterministic: the same accepted input and rule-set revision yields the same result. Ambiguous overlapping rules, unsupported rule kinds, inactive Catalog references, unknown UOM conversions, missing list, expired rule, non-finite/out-of-range value or Pricing unavailability returns Denied/Unavailable; it must never fall back to a hard-coded price or another list.

Rounding mode, line/document discount allocation, tax ordering, quantity conversion timing, tie-break order and no-match result are explicit owner decisions. Sales stores the resolved commercial snapshot when it finalizes its document and does not recalculate finalized historical lines from current rules.

## 4. Concurrency, idempotency and audit

Rule creation/change/activation is a versioned Pricing command with expected row/rule-set revision, reason, idempotency key and authenticated actor. Concurrent activation that creates an ambiguous effective window is rejected. A same idempotency key and identical fingerprint returns the original durable result; changed payload under the same key is a conflict. The active-rule selection and snapshot generation must observe one consistent Pricing revision.

The local Pricing mutation and its source audit intent are atomic. AuditSecurity owns the canonical audit ledger/receipt; Pricing cannot create a central ledger or place its source Outbox in 0024. Source Outbox adoption requires separate reservation and SQL authorization.

## 5. Resolver and R1 permission boundary

R1 resource key: `pricing.price_rule`; candidate Resolver: `IPricingRuleResourceResolver` (proposed, not implemented). Current R1 key `sales.price.override` is an operation permission; it does not authorize rule mutation. The exact permission for Pricing rule management and its role mapping are not published by this contract and require IdentityAccess owner acceptance. Sales override remains a bounded line-level approval path and cannot mutate Pricing master rules.

## 6. Required disposable PostgreSQL 18 tests

Version immutability; effective-range overlap/priority; deterministic resolution; Catalog inactive/missing and UOM mismatch; exact amount and discount arithmetic/rounding; concurrent rule activation and stale revision; changed-payload idempotency conflict; no hard-coded fallback; final Sales snapshot does not change after Pricing updates; denied cross-owner write; audit-intent rollback; Resolver exact-row and unavailable behavior; Linux/Windows marker-verified disposable parity.

## 7. Decisions required before acceptance

Pricing must ratify list catalog/selection, rule kinds, applicability language and composition, discount stacking/caps, exact numeric representation/scale, rounding/allocation, effective-date conflict behavior, version activation/retirement, customer-segment ownership, override vs master rule permissions, and whether approvals require local persistence. Catalog and Sales must accept the contract; IdentityAccess must accept any new permission mapping; Platform/DBA/Security must accept concurrency and physical enforcement.

## 8. Non-authorization

No SQL/DDL or Migration 0024 file is authorized. No price data seed/import, live Price API, Sales Posting, Tax rule/rate, grant, principal, runtime activation, production apply or G1 is authorized.

**END — MDG-PRICING-OWNED-RESOURCES-PHYSICAL-CONTRACT-001 v0.1**
