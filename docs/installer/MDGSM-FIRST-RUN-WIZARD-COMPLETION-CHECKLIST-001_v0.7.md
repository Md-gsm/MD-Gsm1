# MD-Gsm First-Run Wizard Completion Checklist v0.7

**Date:** 2026-12-22  
**Supersedes:** v0.6 as the active implementation/status checklist. v0.1–v0.6 remain historical evidence only.  
**Governing contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.1.md`  
**Recovery decision:** `docs/security/MDG-SECURITY-IDENTITYACCESS-OFFLINE-OWNER-RECOVERY-DECISION-001_v1.1.md`  
**Baseline:** main at `2b0b8d5551082f7a00626a1f671528036d1f60ea`; candidate implementation stack through PR #261 head `5f15c3d3fc9d04a2a225d0c3e370b089edaf7f1f`. This checklist describes the candidate stack; it does not claim that stack is already merged to main.

## 0. Stage-0 contract freeze

- [x] Exactly six inputs and their order are fixed: Owner username, Owner password, Owner mobile recovery contact, Owner display name, shop name, Jalali fiscal year.
- [x] No email address is an Owner recovery input.
- [x] Owner display name defaults to «مدیر» and is editable.
- [x] Fiscal year defaults to current Jalali year when the form first appears and remains editable.
- [x] One visible WPF form, one normal submission; no second data-entry form.
- [x] Shop name is the OrganizationUnit name, not a legal-company profile.
- [x] Owner mobile is an IdentityAccess contact normalized to Iranian E.164; it does not activate online SMS recovery.
- [x] Online SMS recovery is deferred; no provider is selected/configured/contacted in this stage.
- [x] Opening stage is limited to setup/master records and technical receipts; no financial or inventory opening document.
- [x] Completed requires matching durable receipts from IdentityAccess, Organization and Accounting.
- [x] Completed hands off to normal Login; Dashboard requires successful Login and offline recovery-key enrollment.

## 1. Six-field Wizard implementation

- [x] One WPF panel renders exactly the six accepted controls in order.
- [x] Automation IDs identify Owner username, password, phone, display name, shop name and Jalali fiscal year.
- [x] Owner phone is normalized by the shared Iranian mobile policy before O-46 binding.
- [x] O-46 payload/fingerprint binds the normalized mobile value, not an email address.
- [x] Migration 0035 persists the Owner mobile contact and clears the legacy email contact for the initial Owner.
- [x] Disposable PostgreSQL proof for Migration 0035 is included.
- [ ] Re-run the complete Windows Installer E2E and all exact-head CI after this v1.1 documentation and email-code retirement commit.

## 2. Email recovery retirement and SMS deferral

- [x] Legacy email recovery request/completion HTTP routes are absent; HTTP E2E asserts both return 404.
- [x] No `IdentityAccess:EmailRecoveryEnabled` feature flag remains in active Host code.
- [x] No Gmail OAuth, central email sender, email recovery handler, email destination resolver or email address validation policy remains in active code.
- [x] No email-only challenge issuance/consumption adapter or Runtime registration remains.
- [x] Migration 0036 deletes historical email challenge rows and constrains the dormant challenge table to SMS only.
- [x] Disposable PostgreSQL proof for Migration 0036 is included in Linux/Windows migration gates.
- [x] SMS request/completion routes return HTTP 503 `identity_sms_recovery_deferred`; they do not issue, verify or send a code.
- [x] SMS recovery integration tests are deferred, not represented as an active capability.
- [x] Owner recovery remains limited to the offline Owner key and signed offline Support response.
- [ ] Future Kavenegar/FarazSMS provider selection and extensible provider adapters remain outside this Wizard stage and require separate user-management acceptance.

## 3. Automatic Organization master records

- [x] One technical Organization root and one shop OrganizationUnit.
- [x] One system-managed ACTIVE Branch and exactly one logical default Warehouse.
- [x] No extra Branch/Warehouse/Section/Shelf/Bin selector or resource creation.
- [x] Initial Owner resource assignments are performed only through the accepted narrow bootstrap authorization path.
- [x] Organization-owned transaction and durable OrganizationCreated receipt are wired into the first-run continuation.
- [x] Replay, changed-payload conflict and receipt matching have disposable PostgreSQL coverage.

## 4. Accounting FiscalPeriod

- [x] One Jalali year is accepted; no separate start/end/Label/Code fields.
- [x] PersianCalendar derives Jalali 01/01 and the last valid day of month 12.
- [x] Gregorian DateOnly boundaries are persisted by Accounting.
- [x] Accounting-owned transaction and durable InitialFiscalPeriodCreated receipt are wired into the continuation.
- [x] FiscalPeriod receipt is matched to the same InstallationId + SetupOperationId.
- [ ] Re-run exact-head PostgreSQL 18 Linux and Windows proofs after this commit.

## 5. Opening-document boundary

- [x] First-run creates only Owner, Organization, OrganizationUnit, Branch, default Warehouse, FiscalPeriod and technical receipts.
- [x] The Wizard does not create sales/purchase invoices, receipts, payments, cash/bank transactions, vouchers, journal postings or opening balances.
- [x] The Wizard does not create stock movements, stock quantities, counts or valuation.
- [x] No fabricated customer, supplier or transaction history is part of the bootstrap path.
- [x] Opening inventory is a separate post-Login document: all products/items, categories, quantities, purchase cost and sale price; no seller, purchase invoice, payable or purchase transaction.
- [x] Initial accounting balances are a second separate post-Login document for obligations and debit/credit balances; no purchase/sales invoice is created.
- [x] Neither post-Login opening document is created, prefilled or required before the Wizard's Completed → Login handoff.
- [x] No canonical chart of accounts is seeded by the Wizard without separately approved source evidence.
- [ ] Keep a dedicated negative assertion in the full first-run PostgreSQL E2E that counts relevant Finance/Accounting/Inventory document rows before and after setup; do not treat a documentation statement alone as proof.

## 6. Owner recovery and Login

- [x] Offline Owner recovery key is generated by the product and shown after first successful Owner Login, before Dashboard.
- [x] Only the key digest is stored; the raw key is not logged or persisted.
- [x] Signed offline Support response is installation-, Owner-, request-, nonce-, expiry- and signer-bound.
- [x] Successful recovery changes only the immutable bound Owner password, increments credential version and revokes sessions.
- [x] Login is mandatory after Completed; no direct Dashboard handoff.
- [x] Owner recovery-key enrollment is mandatory before Dashboard access.
- [x] Email recovery is not a fallback or alternate recovery route.
- [x] SMS remains deferred and cannot substitute for either offline proof.

## 7. Durable receipts and completion

- [x] OwnerBound receipt is sourced from IdentityAccess and immutable O-46 binding.
- [x] OrganizationCreated receipt is sourced from Organization.
- [x] InitialFiscalPeriodCreated receipt is sourced from Accounting.
- [x] Platform Completed requires all three matching receipts and exact installation/operation identity.
- [x] Ambiguous/corrupt/mismatched state fails closed as RecoveryRequired; no synthetic receipt or destructive compensation.
- [x] Process restart after Completed returns to Login and does not recreate Wizard resources.

## 8. Current delivery status

- [x] PR #259 contains the offline Owner recovery and mobile bootstrap implementation.
- [x] PR #260 contains Iranian mobile normalization unit coverage.
- [x] PR #261 removes email recovery routes/sender activation, adds Migration 0036 and defers SMS endpoints.
- [ ] The #259–#261 stack is not part of main at the recorded baseline. Integrate it through the current candidate PR and verify the resulting merge commit before declaring the feature shipped.
- [ ] Run exact-head CI on the final v1.1 candidate commit; prior green results on PR #261 head are not transferable after this commit.
- [ ] Obtain supervisor review and Product Owner acceptance on the exact final PR head before merge.

**Current conclusion:** The v1.1 contract and implementation are aligned on the candidate branch, not yet shipped on main. The remaining explicit product-proof gap is a negative PostgreSQL assertion that setup creates no Finance/Accounting/Inventory opening documents.

**END — MDGSM FIRST-RUN WIZARD COMPLETION CHECKLIST v0.7**
