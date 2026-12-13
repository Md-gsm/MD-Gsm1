# MD-Gsm First-Run Wizard Completion Checklist v0.4

**Date:** 2026-12-13  
**Supersedes:** v0.3 for Organization input ownership and bootstrap contract linkage. v0.1–v0.3 remain unchanged for traceability.  
**Governing Product contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.0.md`  
**Organization proposal:** `docs/organization/MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001_v0.2.md`  
**Related work:** Issue #164; PRs #165, #166, #167, #170, #176, #179, #171 and #182.  
**Status:** Six-input Product contract recorded; Organization product shape recorded; implementation, module acceptance and exact-head review remain open.

## 0. Stage-0 contract freeze

- [x] Exactly six inputs: Owner username, Owner password, recovery email, display name, shop name and fiscal year.
- [x] Display name defaults to «مدیر», editable.
- [x] Fiscal year defaults to current Jalali year, editable.
- [x] One logical form; no second setup utility or extra Organization page/fields.
- [x] Organization owns only the Shop name input; it stores that value as OrganizationUnit.unit_name.
- [x] IdentityAccess owns username, password, recovery email and display name; Accounting owns fiscal year.
- [x] Automatically create one Organization root, one shop OrganizationUnit, one ACTIVE system Branch, one logical default Warehouse and one initial FiscalPeriod.
- [x] Derive inclusive FiscalPeriod dates from selected Jalali year; no separate date/Label/Code inputs.
- [x] Separate setup/master records from real financial documents and inventory movements.
- [x] Require matching durable module receipts before Completed.
- [x] Require normal Login after Completed; Dashboard only after successful Login.
- [ ] Obtain Product Owner acceptance of the versioned contract and this successor checklist; record exact accepted SHA.
- [ ] Reconcile dependent PRs and implementation tests before any merge based on these contracts.

## 1. Single form and module ownership

- [ ] Render exactly six inputs: Owner username, Owner password, recovery email, display name, shop name, fiscal year.
- [ ] Username/password are login identifiers; recovery email is not.
- [ ] Display name defaults to «مدیر» and is editable.
- [ ] Resolve current Jalali year once when form first appears, keep it stable while form is open, and allow editing.
- [ ] Send each input only to its owning module; never copy Owner credentials/recovery email/display name into Organization or Platform setup state.
- [ ] Organization receives and persists only the Shop name from the customer form; no additional company/legal/contact input is allowed.

## 2. Organization bootstrap

- [x] One technical Organization root and one shop OrganizationUnit.
- [x] Shop name stored in OrganizationUnit, not a legal-company profile or Accounting.
- [x] One system-managed ACTIVE Branch and exactly one logical default Warehouse.
- [x] No extra Branch/Warehouse/Section/Shelf/Bin selection or creation.
- [ ] Accept canonical system codes/labels and Organization/OrganizationUnit status codes.
- [ ] Accept narrow server-only initial Owner Branch/Warehouse assignments, or document safe deferral and its first-use access consequence.
- [ ] Accept singleton enforcement, InstallationId binding, Organization transaction, idempotency and recovery.
- [ ] Obtain WG-0 acceptance/reservation for candidate Organization receipt Migration 0029 (PR #171); keep 0019/0020 scopes unchanged.
- [ ] Obtain explicit SQL authorization before any SQL/DDL, mapping, role/grant or production apply.
- [ ] Implement one Organization-owned transaction for root, shop unit, Branch, Warehouse, accepted assignments and OrganizationCreated receipt.
- [ ] Prove replay, changed-payload conflict, rollback, concurrency, restart and unknown-commit recovery on disposable PostgreSQL 18.
- [ ] Ensure Platform consumes only the exact durable Organization receipt for the same InstallationId + SetupOperationId.

## 3. Accounting initial period

- [x] Use one selected Jalali fiscal year; no separate start/end, Label or Code inputs.
- [x] Derive Jalali 01/01 and final valid 12/29 or 12/30 with PersianCalendar.
- [x] Convert boundaries to Gregorian DateOnly for StartsOn/EndsOn.
- [ ] Test Jalali year boundaries and leap/non-leap years on exact PR head.
- [ ] Accept Accounting overlap/concurrency rules and initial Open/Active semantics before persistence.
- [ ] Keep Migration 0009 SQL-not-authorized until custody, contract acceptance and explicit authorization.
- [ ] Implement Accounting-owned transaction, idempotency, durable receipt and unknown-commit recovery only after its gates are satisfied.

## 4. Financial-document and inventory boundary

- [x] Permit required master/setup records and technical receipts only.
- [x] Prohibit invoices, receipts, payments, vouchers, journal postings, opening balances and fabricated history.
- [x] Prohibit stock movements, stock quantities and stock valuation.
- [ ] Add automated tests proving Wizard completion creates no financial documents, balances or inventory movements.

## 5. Platform lifecycle, recovery and hand-off

- [x] Lifecycle order: NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed.
- [x] Completed means setup is complete, not that a user is authenticated.
- [x] Require hand-off to normal Login after Completed.
- [ ] Require each durable module receipt to match the same InstallationId + SetupOperationId.
- [ ] Reconcile same-operation retries from authoritative receipts; changed payload conflicts.
- [ ] Ambiguous/corrupt/mismatched state becomes RecoveryRequired; no synthetic receipts or destructive compensation.
- [ ] Persist Completed only after all three module receipts are verified.
- [ ] Open Dashboard only after successful Login.
- [ ] Prove completed setup cannot reopen Owner creation or duplicate initial resources.

## 6. PR reconciliation

- [ ] #167/#170/#176: preserve the historical proposal/0029/checksum correction chain; this v0.2 Organization proposal and v0.4 checklist are the successor contract records.
- [ ] #182: carry these Organization successor documents and exact checksums in the unified contract package.
- [ ] #179: keep the Jalali-year input and derived inclusive boundaries; exact-head CI and independent review remain required.
- [ ] #165: keep setup completion separate from Login/session and Dashboard authorization; durable store and actual UI hand-off remain outstanding.
- [ ] #166: close as superseded only after the #179 replacement passes every exact-head gate and independent review.
- [ ] #164: keep open until Organization/Accounting persistence, module receipts, recovery and real Wizard hand-off are implemented and proven.
- [ ] Run exact-head CI for every changed PR; evidence from another SHA is not transferable.
- [ ] Complete independent review and Product Owner acceptance on exact final SHAs.
- [ ] Keep SQL/DDL, Runtime, LAN, G1, production Go-Live and release gates independent.

## 7. Current implementation boundary

The Wizard is not yet complete. Existing code includes a first Owner form, Stage-1 installation protection, a pure Platform lifecycle model with explicit post-Completed Login hand-off signal, and Accounting's Jalali-year-to-DateOnly input model. Organization business persistence/receipt, Accounting persistence/receipt, durable Platform store/recovery, actual unified six-field UI, interactive Login hand-off and Dashboard gate still require implementation and exact evidence.

**END — MDGSM FIRST-RUN WIZARD COMPLETION CHECKLIST v0.4**
