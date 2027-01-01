# Accounting Tax Field Ownership — Decision Evidence Archive

- Issue: #331
- Owner decision comment: https://github.com/Md-gsm/MD-Gsm1/issues/331#issuecomment-8290885916
- Independent Architecture review: https://github.com/Md-gsm/MD-Gsm1/issues/331#issuecomment-8290937134
- Archive purpose: preserve the exact decision text used by Migration 0065 contract bindings.

## Owner decision — exact comment body

## Superseding Owner decision — approved in ChatGPT conversation on 2027-01-02

The repository owner explicitly approves the following tax-field ownership contract as the superseding decision for the mismatch tracked by this issue. This decision narrows/reassigns field ownership; it does not authorize tax execution or Posting Release.

### Authoritative ownership

1. **FinancialEvent.TaxMode** is the sole runtime switch for tax behavior of a financial event. It is evaluated with the effective tax policy. `TaxMode=0` is a strict software deny: no TaxLine creation and no TaxPosting through UI, API, Manual, Import, Integration, Retry, or any alternate writer. It is not a zero rate, exemption, or legal classification.
2. **TaxTreatment** belongs to the versioned, effective-dated **Tax Matrix**, not to each AccountDefinition and not as an independently invented event/account override. The matrix resolves treatment from the governed inputs (at minimum item/service classification, taxpayer status, jurisdiction and effective date) and the approved legal source. No hard-coded rates, thresholds, exemptions, or treatments.
3. **AccountDefinition.TaxModeConstraint** remains the account-scoped participation constraint. It may restrict whether/how an account can participate in tax postings, but it cannot select the event's TaxMode or determine legal TaxTreatment. Its vocabulary and consumers must be consistent across Domain, contracts, persistence, preflight and writer.
4. **TaxLine identity** is a tax-subsystem-owned, immutable unique identity. A TaxLine may affect the GL balance only once; source-document links, tax subledger, GL and declarations must not double-count it.
5. **Tax Matrix** is the only source of tax rates, exemptions, calculation treatment and effective-date/legal-source evidence. Stale, missing, unverified or out-of-scope matrix rows fail closed.

### Account-role decisions retained

- 1109: input-tax control/aggregation account and initial TaxLine GL trace.
- 110701: recoverable purchase-tax asset only after legal recoverability is proven; transfer from 1109 is versioned, atomic, reversible and idempotent.
- 2109: output-tax control/payable account.
- One TaxLine must never be counted in both 1109 and 110701 balances. 1109/2109 remain reserved/restricted for R1 execution until the required legal matrix and technical proofs are approved.
- Existing Owner decisions remain unchanged for 2114 (design-only until counterpart and recognition point are proven), 2115 (must not be created), 2107 (unallocated incoming receipts only), 3199 (temporary opening control), 2102/2106 (no-posting restrictions), and 4201–4203 (draft/blocked until reason codes, event mapping and tests).

### Required contract correction

- Remove account-level `TaxMode` and `TaxTreatment` from the authoritative AccountDefinition/81-account Canonical required-field contract; do not silently relabel the existing 81 rows as NOT_APPLICABLE and do not rewrite historical evidence.
- Retain and formally define account-level `TaxModeConstraint` only.
- Bind event-level `TaxMode` to FinancialEvent and the applicable effective Tax Matrix.
- Bind `TaxTreatment` and calculation/legal evidence to the versioned Tax Matrix.
- Update 81×30 audit, Domain contracts, 7B event model, 7D evidence and all consumers from the same authoritative definitions.

### Explicit non-authorization / prerequisites

This Owner decision does **not** authorize positive TaxMode, TaxLine, TaxPosting, e-invoice, Manual ALLOW, Accepted Posting Rules, account creation, 1109/2109 posting, historic evidence backfill, production migration, Posting Release or Go-Live.

Before implementation DDL: obtain an explicit Architecture disposition on this exact ownership contract and reserve any required migration through WG-0. Until both are recorded, preserve all fail-closed controls.

Acceptance requires positive and negative PostgreSQL 18 tests for event/account/matrix scope mismatch, stale effective dates, missing legal evidence, TaxMode=0 bypass attempts through every channel, reserved-account posting, duplicate/replay/changed-payload, atomic 1109→110701 reclassification and reversal, rollback, concurrency and UnknownCommit recovery.

## Independent Architecture disposition — exact comment body

تایید میشه کامل
