# MDG-ACC-POSTING-MULTILINE-DESIGN-001 — v0.2

## Ownership correction — Migration 0065

This version supersedes the v0.1 line-level tax-mode wording.

- A Posting Rule belongs to one FinancialEvent. Its runtime tax gate is the authoritative `FinancialEvent.TaxMode` value read from the FinancialEvent catalog; the rule must not supply an independent tax-mode override.
- A posting line carries Sequence, AccountCode, Side, ConditionId, AmountBasis, SubledgerUpdates, PartyEffect and InventoryEffect. It does **not** carry TaxMode.
- `TaxMode=0` is an absolute deny for TaxLine and TaxPosting through every channel. It is not a zero rate, exemption or out-of-scope classification.
- `TaxTreatment`, rates, exemptions, calculations and effective-date/legal-source evidence belong only to the versioned Tax Matrix. A header without a verified scope-matching entry is insufficient.
- AccountDefinition retains only `TaxModeConstraint` as an account participation constraint; it cannot select FinancialEvent.TaxMode or TaxTreatment.
- Migration 0065 binds the 81 usable accounts to Canonical v2 (28 account fields), while preserving all 81×30 historical Migration 0060 evidence rows unchanged.

## Posting safety contract

- Preflight reads FinancialEvent.TaxMode and the effective Tax Matrix snapshot.
- The writer re-reads and locks the FinancialEvent row and revalidates its TaxMode inside the posting transaction.
- A Tax Matrix entry must match item/service classification, taxpayer status, jurisdiction and effective date and carry verified legal-source evidence.
- The current R1 database constraint keeps all 39 FinancialEvents at TaxMode=0. The PostgreSQL catalog reports no verified matching Tax Matrix entry. Therefore positive tax execution remains impossible in this stage.
- TaxLine identity and tax-subsystem-owned idempotency remain mandatory before any future tax posting can be authorized.

## Explicit non-authorization

This design does not enable positive TaxMode, TaxLine, TaxPosting, e-invoice, Manual ALLOW, Accepted Posting Rules, production migration application, Posting Release or Go-Live. No legal tax rates or treatments are seeded.
