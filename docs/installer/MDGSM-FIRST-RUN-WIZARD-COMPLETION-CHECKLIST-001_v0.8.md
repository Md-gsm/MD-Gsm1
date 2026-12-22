# MD-Gsm First-Run Wizard Completion Checklist v0.8

**Date:** 2026-12-22  
**Status:** Current main-branch reconciliation  
**Supersedes:** v0.7 as the active implementation/status checklist. v0.1–v0.7 remain historical evidence only.  
**Governing contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.1.md`  
**Recovery decision:** `docs/security/MDG-SECURITY-IDENTITYACCESS-OFFLINE-OWNER-RECOVERY-DECISION-001_v1.1.md`  
**Reconciled main HEAD:** `eccf7f79e56c52b8ecb5e82fa3698aa47de249df` (PR #263 merge commit).

> This version corrects the stale delivery statements in v0.7. It records the state verified on GitHub `main` after PR #263. It does not claim that every remaining first-run proof gap is closed.

## 1. Authoritative Git delivery history

| PR | Scope | Merge destination and disposition |
|---|---|---|
| #257 | Organization account, Branch and Warehouse assignments | Merged into `main` on 2026-12-20; merge commit `3b588c0dfc05cacf4745f5e0715a3bfaa0a1a77a`. |
| #258 | Six-field Owner Wizard baseline and crash-safe Login handoff | Merged into `main` on 2026-12-21; merge commit `2b0b8d5551082f7a00626a1f671528036d1f60ea`. This baseline still used the old email recovery input. |
| #259 | Offline Owner recovery and mobile bootstrap contact | Merged into feature branch `feat/wizard-four-inputs-owner-profile-defaults-and-completion-crash-proof-20261220`, not directly into `main`; implementation subsequently carried into main-bound PR #262. |
| #260 | Iranian mobile-number normalization tests | Merged into the same feature branch, not directly into `main`; subsequently carried into #262. |
| #261 | Retire online email recovery and defer online SMS recovery | Merged into the same feature branch, not directly into `main`; subsequently carried into #262. |
| #262 | Final six-field mobile Wizard contract and email-recovery retirement | Merged into `main` on 2026-12-22 at 13:05:22 UTC; merge commit `18b6047f08bf6f26996f8a4ca68c718ac6e38771`. This is the main-bound integration that made the mobile Wizard and recovery retirement present on `main`. |
| #263 | Revoke Runtime access to deferred SMS recovery challenges | Merged into `main` on 2026-12-22 at 14:09:21 UTC; merge commit/current main HEAD `eccf7f79e56c52b8ecb5e82fa3698aa47de249df`. |

**Important:** PRs #259–#261 were merged into a feature branch; those merge events did not themselves update `main`. PR #262 then integrated the resulting implementation into `main`. The current main branch is not still at the pre-mobile #258 commit.

### Exact-head review and CI evidence

- PR #262 head: `1235c4ec32c4261096149b4d5e8520c4d3b674a4`. Reviewer `mrdeljoe4` recorded APPROVED at 2026-12-22 13:02:21 UTC. All 9 associated workflows completed successfully, including Persons Module Gates, Windows Installer + API Service Integration, CodeQL, O-20 Database Security, and both O-46 PostgreSQL 18 proofs.
- PR #263 head: `994fab217190f5764f67286529686ae0f4126a7d`. Reviewer `mrdeljoe4` recorded APPROVED at 2026-12-22 14:07:33 UTC. All 8 associated workflows completed successfully, including Persons Module Gates, Windows Installer + API Service Integration, CodeQL, O-20 Database Security, and both O-46 proofs.
- Current `main` points to the PR #263 merge commit above.

## 2. Current six-field Wizard on main

The current WPF source is `src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs`. One form renders exactly these six controls in this order:

| # | Current input | Current behavior |
|---|---|---|
| 1 | Owner username | Required; login identifier. |
| 2 | Owner password | Required; final Owner password; not copied into Platform setup state. |
| 3 | Owner mobile number | Required; normalized to Iranian E.164 and stored as Owner contact. It is not a login identifier. |
| 4 | Owner display name | Default «مدیر»; editable. |
| 5 | Shop name | Required; persisted for the OrganizationUnit. |
| 6 | Jalali fiscal year | Defaults to the current Solar Hijri year on first display; editable. |

The WPF code uses automation ID `O46.Phone` and the label «شماره همراه مالک». It no longer displays or requests a recovery email. The Windows Owner Wizard E2E drives all six controls and verifies the new Owner's normalized `phone_e164` value and `email IS NULL` in disposable PostgreSQL.

## 3. Email recovery retirement — precise current boundary

| Surface | Verified current behavior |
|---|---|
| Legacy email recovery request route | Removed; old `/api/v1/identity/recovery/request` path is asserted HTTP 404 by API E2E. |
| Legacy email recovery completion route | Removed; old `/api/v1/identity/recovery/complete` path is asserted HTTP 404 by API E2E. |
| Gmail OAuth / email sender / SMTP recovery delivery | No active Host registration or email recovery sender remains. |
| Email recovery handlers and saved-email destination resolution | Removed from the active Host/Application/Infrastructure recovery path. |
| `IdentityAccess:EmailRecoveryEnabled` | No active Host feature flag remains. |
| Historical email challenge rows | Migration 0036 removes email-channel challenge rows and constrains the reserved challenge table to `channel = 'sms'`. |
| Online SMS request and completion | Both remain fail-closed with HTTP 503 `identity_sms_recovery_deferred`; no OTP is generated, verified or sent. |
| SMS provider configuration | No provider is selected, configured or contacted by First-Run. Kavenegar/FarazSMS adapters and extensible provider selection remain a later user-management scope. |
| Runtime access to reserved recovery challenges | PR #263 revokes table- and column-level privileges from PUBLIC and `mdgsm_runtime`; the effective ACL matrix and direct PostgreSQL denial probes verify the restrictions. |
| Active Owner recovery proofs | Owner-held offline recovery key and signed offline Support response only. |

### Compatibility/data that must not be misreported as active email recovery

1. `LegacyO46EmailJournalCompatibilityPolicy` remains as a narrowly scoped, read-only validator for an already-protected O-46 v1 setup Journal during upgrade. It cannot issue, send, consume or complete email recovery. The v1.1 Wizard contract explicitly documents this compatibility exception; new v2 claims use the mobile value.
2. The database `email` column remains to preserve compatibility with existing legacy accounts. Migration 0035 permits legacy email-only bootstrap accounts to remain valid during upgrades. New Wizard-created Owner evidence is checked for canonical `phone_e164` and `email IS NULL`.
3. Mentions of retired symbols inside negative CI assertions, versioned historical documents, or archived checksum snapshots are not live recovery functionality.

**Current product interpretation:** Email-based Owner recovery is retired; mobile is the current Owner contact for the future SMS channel; online SMS recovery is not active yet.

## 4. Setup records and opening-document boundary

The Wizard setup chain remains limited to:
- one immutable Owner and Owner binding;
- one Organization root and one shop OrganizationUnit;
- one system-managed main Branch and one logical default Warehouse;
- one FiscalPeriod derived from the selected Jalali year;
- matching durable IdentityAccess, Organization, Accounting and Platform setup receipts.

The Wizard must not create sales/purchase invoices, receipts, supplier/customer payments, cash/bank transactions, vouchers, journal postings, opening account balances, stock movements, stock quantities, counts or inventory valuation. The opening inventory document and initial accounting balances are separate post-Login workflows using real business data.

## 5. Evidence status and remaining proof gap

### Verified on the merged main history

- [x] Exactly six controls exist in one WPF form, with mobile rather than recovery email as field 3.
- [x] Phone normalization and O-46 mobile binding are implemented.
- [x] The new Owner E2E verifies canonical Iranian E.164 mobile persistence and NULL email for the newly created Owner.
- [x] Migration 0035 includes the Owner mobile-contact schema constraint and PostgreSQL proof.
- [x] Migration 0036 removes historical email challenges and constrains the reserved recovery channel to SMS; PostgreSQL proof is included in migration gates.
- [x] Old email recovery request/completion routes return 404 in API E2E.
- [x] SMS request/completion return 503 with the stable deferred error and do not activate delivery.
- [x] Offline Owner key enrollment and signed offline Support recovery remain the active recovery mechanisms.
- [x] Organization setup uses source-owned PostgreSQL transactions, receipt matching, replay/conflict checks and idempotency tests.
- [x] Accounting FiscalPeriod creation and its durable receipt are checked by the setup completion E2E.
- [x] Completed-to-Login and restart behavior are exercised by the Windows setup completion E2E.
- [x] PR #262 exact-head CI: 9/9 workflows successful, followed by supervisor APPROVED and merge to main.
- [x] PR #263 exact-head CI: 8/8 workflows successful, followed by supervisor APPROVED and merge to main.

### Explicitly still open

- [ ] Add a dedicated real-PostgreSQL negative assertion to the complete first-run setup E2E proving that no Finance journal/voucher/transaction, opening balance, or Inventory movement/balance/valuation rows are created by setup. The current Organization first-run PostgreSQL integration test does not query Finance or Inventory tables, and the setup completion E2E proves the allowed setup records but does not provide this full cross-module negative assertion. Do not mark the no-opening-document rule as database-proven until this evidence exists.
- [ ] Re-run and inspect the complete exact-head CI after the next source change that adds the missing negative assertion.

PRs #262–#263 document disposable CI PostgreSQL migration proofs and do not authorize a production database migration or production SMS/email recovery activation.

## 6. Current disposition

**The six-field mobile Wizard and email-recovery retirement are already merged into `main` through PR #262. PR #263 is also merged into `main` and hardens the deferred SMS challenge-table ACL. No PR #264 is required to repeat the email-to-mobile change.**

The next implementation gap is the real PostgreSQL negative proof for the absence of Finance and Inventory opening documents. This checklist does not mark that proof complete.

**END — MDGSM FIRST-RUN WIZARD COMPLETION CHECKLIST v0.8**
