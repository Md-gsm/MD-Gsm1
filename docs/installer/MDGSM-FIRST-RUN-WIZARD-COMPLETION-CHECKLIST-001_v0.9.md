# MD-Gsm First-Run Wizard Completion Checklist v0.9

**Date:** 2026-12-22  
**Status:** Stage Zero closure candidate — implementation and exact-head verification  
**Supersedes:** v0.8 as the active implementation/status checklist. v0.1–v0.8 remain historical evidence only.  
**Governing contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.2.md`  
**Recovery decision:** `docs/security/MDG-SECURITY-IDENTITYACCESS-OFFLINE-OWNER-RECOVERY-DECISION-001_v1.2.md`  
**Main base for this candidate:** `d2e053acd4a836d76b1c813a7f1ec476af60e507` (PR #264 merge commit).

> This version records the actual `main` base after PR #264 and the Stage Zero source corrections proposed in PR #265. It does not claim merge or exact-head CI success before those gates complete.

## 1. Authoritative Git delivery history

| PR | Scope | Merge destination and disposition |
|---|---|---|
| #257 | Organization account, Branch and Warehouse assignments | Merged into `main` on 2026-12-20; merge commit `3b588c0dfc05cacf4745f5e0715a3bfaa0a1a77a`. |
| #258 | Six-field Owner Wizard baseline and crash-safe Login handoff | Merged into `main` on 2026-12-21; merge commit `2b0b8d5551082f7a00626a1f671528036d1f60ea`. This baseline still used the old email recovery input. |
| #259 | Offline Owner recovery and mobile bootstrap contact | Merged into feature branch `feat/wizard-four-inputs-owner-profile-defaults-and-completion-crash-proof-20261220`, not directly into `main`; implementation subsequently carried into main-bound PR #262. |
| #260 | Iranian mobile-number normalization tests | Merged into the same feature branch, not directly into `main`; subsequently carried into #262. |
| #261 | Retire online email recovery and defer online SMS recovery | Merged into the same feature branch, not directly into `main`; subsequently carried into #262. |
| #262 | Final six-field mobile Wizard contract and email-recovery retirement | Merged into `main` on 2026-12-22 at 13:05:22 UTC; merge commit `18b6047f08bf6f26996f8a4ca68c718ac6e38771`. This is the main-bound integration that made the mobile Wizard and recovery retirement present on `main`. |
| #263 | Revoke Runtime access to deferred SMS recovery challenges | Merged into `main` on 2026-12-22 at 14:09:21 UTC; merge commit `eccf7f79e56c52b8ecb5e82fa3698aa47de249df`. |
| #264 | Reconcile the First-Run Wizard checklist with actual merged main implementation | Merged into `main` on 2026-12-22 at 14:55:32 UTC; merge commit `d2e053acd4a836d76b1c813a7f1ec476af60e507`. Docs-only: it did not alter product/runtime source. |

**Important:** PRs #259–#261 were merged into a feature branch; those merge events did not themselves update `main`. PR #262 then integrated the resulting implementation into `main`. The current main branch is not still at the pre-mobile #258 commit.

### Exact-head review and CI evidence

- PR #262 head: `1235c4ec32c4261096149b4d5e8520c4d3b674a4`. Reviewer `mrdeljoe4` recorded APPROVED at 2026-12-22 13:02:21 UTC. All 9 associated workflows completed successfully, including Persons Module Gates, Windows Installer + API Service Integration, CodeQL, O-20 Database Security, and both O-46 PostgreSQL 18 proofs.
- PR #263 head: `994fab217190f5764f67286529686ae0f4126a7d`. Reviewer `mrdeljoe4` recorded APPROVED at 2026-12-22 14:07:33 UTC. All 8 associated workflows completed successfully, including Persons Module Gates, Windows Installer + API Service Integration, CodeQL, O-20 Database Security, and both O-46 proofs.
- PR #264 head: `35d7e2ecd7680b3f0c91b61c326da609bb9d4a92`. Reviewer `mrdeljoe4` recorded APPROVED at 2026-12-22 14:55:23 UTC. All 8 associated workflows completed successfully; PR #264 changed only the checklist and checksum manifest.
- The `main` base for this candidate is PR #264 merge commit `d2e053acd4a836d76b1c813a7f1ec476af60e507`.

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

## 5. Stage Zero source corrections proposed in PR #265

### Implemented in the candidate branch

- [x] Recovery-key generation, first display, suffix confirmation and digest enrollment have moved into the First-Run Wizard after OwnerBound and before setup continuation.
- [x] The Wizard verifies an already-enrolled key on a resumed OwnerBound setup rather than issuing a duplicate.
- [x] The temporary enrollment session is closed by the Wizard; the raw key is never written to the setup Journal or persisted.
- [x] Normal `LoginWindow` no longer queries key-registration status, displays the recovery-key window, enrolls a key or blocks Dashboard on key state.
- [x] The complete Windows Login E2E is changed to revoke the disposable Wizard-created verifier before ordinary Login, then prove Dashboard opens while no active Owner recovery key exists.
- [x] The completed setup E2E now scans real PostgreSQL catalog relations and checks the actual row count of Finance journal/voucher/transaction/ledger/opening-balance candidates and Inventory movement/position/balance/count/valuation candidates. Any forbidden row fails the test.
- [x] The new contract and recovery decision v1.2 state the Wizard-only key handoff and ordinary username/password-only Login.

### Exact-head gates still required

- [ ] Run and inspect the complete PR #265 exact-head CI, including Windows Installer + API Service Integration, Windows PostgreSQL 18 proof, Linux PostgreSQL 18 proof, IdentityAccess/O-46 gates, CodeQL, and the First-Run contract tests.
- [ ] Resolve every source, runtime, E2E or CI failure found at the exact PR head; do not infer success from static checks alone.
- [ ] Obtain supervisor approval on the final PR #265 head before merge.

## 6. Current disposition

The PR #264 documentation-baseline drift is resolved in this v0.9 checklist. The two remaining Stage Zero implementation gaps have source/test changes in PR #265: Wizard-only recovery-key enrollment with no normal-Login dependency, and the real PostgreSQL negative proof for forbidden Finance/Inventory opening documents.

**Stage Zero remains VERIFYING, not CLOSED, until PR #265 exact-head CI and supervisor approval pass and the implementation is merged.** No production database was modified. PostgreSQL evidence is expected to run only against marked disposable CI databases.

**END — MDGSM FIRST-RUN WIZARD COMPLETION CHECKLIST v0.9**
