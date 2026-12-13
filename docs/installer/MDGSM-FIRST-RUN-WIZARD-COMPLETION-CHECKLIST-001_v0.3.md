# MD-Gsm First-Run Wizard Completion Checklist v0.3

**Date:** 2026-12-13  
**Supersedes:** v0.2 for first-run inputs, fiscal-year interpretation and completion hand-off. v0.1/v0.2 remain unchanged for traceability.  
**Governing contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.0.md`  
**Related work:** Issue #164; PRs #165, #166, #167, #170, #176, #179.  
**Status:** Product input contract fixed; implementation and module acceptance remain in progress.

## 0. Stage-0 contract freeze

- [x] Exactly six inputs: Owner username, Owner password, recovery email, display name, shop name, fiscal year.
- [x] Display name defaults to «مدیر», editable.
- [x] Fiscal year defaults to current Jalali year, editable.
- [x] One integrated form; no extra customer inputs.
- [x] Automatically create Organization root, shop OrganizationUnit, one ACTIVE Branch, one logical default Warehouse and one initial FiscalPeriod.
- [x] Derive inclusive FiscalPeriod dates from selected Jalali year; no separate date/Label/Code inputs.
- [x] Separate setup/master records from real financial documents and inventory movements.
- [x] Require matching durable module receipts before Completed.
- [x] Require Login after Completed; Dashboard only after successful Login.
- [ ] Obtain Product Owner acceptance of this versioned contract/checklist pair and record exact accepted SHA.
- [ ] Reconcile all dependent PRs, source contracts and tests before allowing merge.

## 1. Single form

- [ ] Render exactly six inputs: username, password, recovery email, display name, shop name and fiscal year.
- [ ] Username/password are login identifiers; recovery email is not.
- [ ] Display name defaults to «مدیر» and is editable.
- [ ] Current Jalali year is resolved once when form first appears, retained during form completion and editable.
- [ ] No mobile, legal-company details, address, label/code or separate date fields.

## 2. Accounting initial period

- [ ] Replace explicit-start/end/Label/Code input with selected Jalali fiscal year.
- [ ] Derive Jalali 01/01 and final valid 12/29 or 12/30 using PersianCalendar leap-year rules.
- [ ] Convert boundaries to Gregorian DateOnly for StartsOn/EndsOn.
- [ ] Test Jalali year boundaries and leap/non-leap years.
- [ ] Accept overlap/concurrency rules and initial Open/Active semantics before persistence.
- [ ] Keep Migration 0009 SQL-not-authorized until custody, contract acceptance and explicit authorization.
- [ ] Implement Accounting-owned transaction, idempotency, durable receipt and unknown-commit recovery only after gates pass.

## 3. Organization resources

- [x] One technical Organization root and one shop OrganizationUnit.
- [x] Shop name stored in OrganizationUnit, not a legal-company profile or Accounting.
- [x] One system-managed ACTIVE Branch and exactly one logical default Warehouse.
- [x] No extra Branch/Warehouse/Section/Shelf/Bin selection or creation.
- [ ] Accept canonical system codes/labels and Organization/OrganizationUnit status codes.
- [ ] Accept narrow server-only initial Owner Branch/Warehouse assignments, or document safe deferral.
- [ ] Accept singleton enforcement, InstallationId binding, transaction, idempotency and recovery.
- [ ] Obtain WG-0 acceptance/reservation for candidate Organization receipt Migration 0029 (PR #171); keep 0019/0020 scopes unchanged.
- [ ] Obtain explicit SQL authorization before SQL/DDL, mapping or production apply.
- [ ] Implement Organization-owned transaction for root, shop unit, Branch, Warehouse, accepted assignments and OrganizationCreated receipt.
- [ ] Prove replay, conflict, rollback, concurrency, restart and unknown-commit recovery on disposable PostgreSQL 18.

## 4. Financial-document boundary

- [x] Permit required master/setup records and technical receipts only.
- [x] Prohibit invoices, receipts, payments, vouchers, journal postings, opening balances and fabricated history.
- [x] Prohibit stock movements, stock quantities and stock valuation.
- [ ] Add automated tests proving Wizard completion creates no financial documents, balances or inventory movements.

## 5. Lifecycle, recovery and hand-off

- [ ] Keep lifecycle: NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed.
- [ ] Require each durable module receipt to match the same InstallationId + SetupOperationId.
- [ ] Keep Platform limited to orchestration state and receipt verification.
- [ ] Reconcile same-operation retries from authoritative receipts; changed payload conflicts.
- [ ] Ambiguous/corrupt/mismatched state becomes RecoveryRequired; no synthetic receipts or destructive compensation.
- [ ] Completed only after all three required receipts are verified.
- [ ] Show normal Login after Completed; no automatic sign-in.
- [ ] Open Dashboard only after successful Login.
- [ ] Prove completed setup cannot reopen Owner creation or duplicate initial resources.

## 6. PR reconciliation

- [ ] #167: align Organization bootstrap contract/checklist with unified contract; preserve unresolved Organization gates.
- [ ] #170: retain candidate Migration 0029 proposal only; no SQL authorization.
- [ ] #176: preserve checksum correction and carry forward v1.0 contract/v0.3 checklist.
- [ ] #165: align lifecycle/receipts with six inputs and mandatory Login; durable persistence/recovery/API integration remain separate.
- [ ] #179: replace explicit date-range input with selected Jalali fiscal year and derived inclusive boundaries.
- [ ] #166: close as superseded only after #179 successor is corrected, exact-head CI passes and linkage is verified.
- [ ] #164: update acceptance criteria/dependencies; keep open until Organization/Accounting transactions, receipts and full Wizard hand-off are proven.
- [ ] Run exact-head CI for every changed PR; no evidence is inherited across SHAs.
- [ ] Complete independent review and Product Owner acceptance on exact final SHAs.
- [ ] Keep SQL/DDL, Runtime, LAN, G1, production Go-Live and release gates independent.

## 7. Implementation boundary

Stage 0 does not claim the Wizard is complete. Existing work includes the first Owner form, Stage-1 installation protection, a pure Platform lifecycle model and an Accounting Persian-date conversion proposal. The complete six-input form, Jalali-year derivation, Organization/Branch/Warehouse creation, Accounting persistence, durable receipts, recovery, Completed/Login hand-off and Dashboard gating still require implementation and exact evidence.

**END — MDGSM FIRST-RUN WIZARD COMPLETION CHECKLIST v0.3**
