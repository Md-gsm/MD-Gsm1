# MD-Gsm First-Run Wizard Completion Checklist v0.1

**Date:** 2026-12-10  
**Status:** Execution baseline — work not yet complete  
**Scope:** One Central Server Setup and one integrated first-run Wizard. This checklist covers the complete path from machine readiness through Product Owner, protection, Organization, initial Persian FiscalPeriod and final hand-off.

## Governing decisions

- The customer receives one integrated Windows installer and one in-app first-run Wizard. No second installer, standalone utility, manual SQL/PowerShell step, or customer-entered PostgreSQL credential.
- A fresh installation uses the explicitly rollbackable `SOFTWARE_KSP_ROLLBACKABLE` profile. Physical PCP/TPM qualification is not a prerequisite for opening or progressing through the local Wizard.
- An existing immutable provider selection must be preserved. Never silently downgrade Hardware to Software or upgrade Software to Hardware.
- Software KSP does not provide hardware anti-rollback: restoring an old disk image may roll back the local counter. The UI and evidence must state this limitation plainly.
- Hardware PCP/TPM qualification remains a separate optional/advanced proof track. No production TPM NV provisioning is implied by opening the Wizard.
- The lifecycle is `NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`. Ambiguous or mismatched state is `RecoveryRequired` and remains fail-closed.
- Platform owns only the technical SetupOperationId, orchestration state and step receipts. IdentityAccess owns the Owner/Account, Organization owns Organization, and Accounting owns FiscalPeriod.
- No SQL/DDL is authorized by this checklist. Migration 0020 (Organization) and Migration 0009 (Accounting) remain reserved until their contracts and migration custody are accepted. Do not apply development migrations to a live customer database.
- No G1, general Runtime, LAN/remote-client enablement, production Go-Live or business-ready claim is authorized merely by completing local first-run setup.

## Ordered execution checklist

### 0. Baseline and governance

- [ ] Reconcile this checklist against the current exact PR heads and the single Central Server Setup path (#156).
- [ ] Correct stale documentation in #164 that still describes physical PCP/TPM as a Wizard prerequisite; the 2026-12-10 Product Owner decision supersedes it.
- [ ] Keep #151 Draft until implementation, exact-head CI and independent review are complete.
- [ ] Keep all SQL/DDL and production activation gates explicit; do not infer authorization from a passing CI run.

### 1. Central installer and machine readiness

- [ ] Fix the exact-head Windows install failure in `Invoke-MDGsmO46SecurityProfile.ps1`: `File.Replace(..., $null, ...)` throws because the null backup path is not a valid path. Use a valid same-volume backup path or another verified atomic replacement strategy, with cleanup and exact readback.
- [ ] Add regression tests for first creation, replacement of an existing JSON file, interrupted replacement, cleanup and invalid/missing paths.
- [ ] Re-run the complete Windows service install / repair / uninstall integration on the new exact commit.
- [ ] Verify PostgreSQL 18.7 package integrity/signatures, service startup, generated API identity/secret, local-only database exposure and readiness attestation.
- [ ] Verify API HTTPS and client bundle behavior matches the approved network policy; PostgreSQL remains local and is never opened to LAN.
- [ ] Verify repair, update and reinstall preserve database, API identity, InstallationId, Owner binding, keys and business records.
- [ ] Confirm the installer automatically starts the Desktop Wizard under the original interactive Setup user's token after a successful interactive install.
- [ ] Verify silent/CI installation does not pretend an interactive Wizard was shown.

### 2. Installation lock and protection profile

- [ ] Create or verify the installation-scoped Software KSP key material using the intended non-exportable provider semantics.
- [ ] Verify key ACLs and use permissions for SYSTEM and the exact MDGsmApi service SID; prove an unrelated SID is denied.
- [ ] Create and verify the protected local counter and journal; bind evidence to InstallationId and service identity.
- [ ] Verify the immutable profile marker and prevent provider/profile changes on repair or reinstall.
- [ ] Verify the UI clearly distinguishes rollbackable Software KSP from hardware anti-rollback.
- [ ] Prove fail-closed behavior for missing, corrupt, mismatched or inaccessible key/journal/counter evidence.
- [ ] Prove restart, duplicate request, interrupted write and unknown-commit behavior without duplicate Owner or counter advancement.
- [ ] Run the real Windows LocalSystem/MDGsmApi service-SID Software KSP proof on the exact current head.
- [ ] Keep PCP/CNG/TPM hardware qualification separate; do not block the Wizard on it and do not claim it has passed unless a real supported hardware run exists.

### 3. First Product Owner (IdentityAccess)

- [ ] Verify Wizard activation is restricted to the original Setup operator SID through the local Named Pipe and server-captured Windows token identity.
- [ ] Collect only the approved Owner fields: username, final password, display name and recovery email.
- [ ] Validate username/password rules and protect credentials in transit, memory, storage, logs and diagnostics.
- [ ] Ensure first Owner can be created only once for the exact InstallationId/SetupOperationId.
- [ ] Ensure IdentityAccess creates only its owned Account/credential/Owner binding, challenge consumption, audit intent and durable receipt; no Organization, FiscalPeriod, permissions, sessions or opening balances.
- [ ] Verify exact replay is idempotent and changed-payload replay conflicts.
- [ ] Verify crash/restart/unknown-commit reconciliation and that a second Owner cannot be created.
- [ ] Persist and verify the durable `OwnerBound` receipt.

### 4. Organization setup

- [ ] Freeze and accept the Organization application and physical contracts, including singleton root creation and recovery.
- [ ] Decide the canonical initial Organization fields: legal identity, national/economic identifiers, registered/business name, contact/address and initial status.
- [ ] Decide whether the store/business name belongs to Organization root or OrganizationUnit; do not invent or silently substitute.
- [ ] Decide the initial single-branch model and whether Branch/Warehouse/StorageLocation records are required during first-run setup. Do not fabricate default branch/warehouse records.
- [ ] Resolve dependency ordering between Migration 0019 (Branch/Warehouse) and Migration 0020 (Organization core).
- [ ] Obtain WG-0 migration custody and explicit authorization before authoring/applying any SQL/DDL for Migration 0019/0020.
- [ ] Implement an Organization-owned idempotent create command and transaction, correlated to the same InstallationId/SetupOperationId.
- [ ] Prove duplicate/replay, changed-payload conflict, rollback, concurrency, restart and unknown-commit recovery on disposable PostgreSQL 18.
- [ ] Persist and verify the durable `OrganizationCreated` receipt.

### 5. Initial Persian FiscalPeriod setup (Accounting)

- [ ] Freeze and accept the first-period Wizard input contract: title/label, code, exact start date, exact end date and Persian calendar mode.
- [ ] Accept date validity and inclusive/exclusive boundary semantics.
- [ ] Accept overlap rules, adjacent-period behavior and uniqueness rules for code/label.
- [ ] Accept what initial status means (Open/Active) and whether activation is separate from creation.
- [ ] Never derive start/end dates from the machine clock or invent defaults.
- [ ] Obtain WG-0 migration custody and explicit SQL/DDL authorization before authoring/applying Accounting Migration 0009.
- [ ] Implement Accounting-owned durable persistence, transaction, overlap validation, idempotency and receipt.
- [ ] Prove duplicate/replay, changed-payload conflict, rollback, concurrency, restart and unknown-commit recovery on disposable PostgreSQL 18.
- [ ] Do not create opening balances, vouchers, chart-of-account postings or sales data as a side effect.
- [ ] Persist and verify the durable `InitialFiscalPeriodCreated` receipt.

### 6. Setup coordinator and recovery

- [ ] Implement one coordinator for the accepted lifecycle states and one stable SetupOperationId.
- [ ] Persist append-only, verifiable receipts for each completed module stage.
- [ ] Require every receipt to match the same InstallationId and SetupOperationId.
- [ ] Reconcile committed module work after process/service restart and lost acknowledgements.
- [ ] Treat mismatched, corrupt or ambiguous state as `RecoveryRequired`; never skip a stage or synthesize a receipt.
- [ ] Never delete a committed Owner/Organization/FiscalPeriod to simulate distributed rollback.
- [ ] Keep business records in their owning modules; Platform stores only orchestration metadata and receipts.
- [ ] Prove crash/restart after every stage, including the boundary between module commit and receipt acknowledgement.

### 7. Complete Wizard experience

- [ ] Implement actual Wizard stages for protection, Owner, Organization and FiscalPeriod; do not stop at a progress-text placeholder.
- [ ] Show the true protection profile and its limitations before Owner entry.
- [ ] Show only fields accepted by the owning module contract.
- [ ] Provide clear validation and actionable errors without leaking secrets.
- [ ] Show completed, pending and recovery-required stages from durable receipts, not UI memory.
- [ ] Allow safe resume after application close, service restart or Windows restart.
- [ ] Prevent navigating around required stages or reporting a false success.
- [ ] Ensure the Wizard cannot invoke arbitrary SQL or bypass module authorization boundaries.
- [ ] After all required receipts are verified, show a final installation summary and a deliberate hand-off to the normal application.

### 8. Completion and release gates

- [ ] Mark `Completed` only after OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated receipts are durably verified for the same InstallationId/SetupOperationId.
- [ ] Keep LAN/business features and general Runtime activation behind their own independent gates.
- [ ] Verify normal Dashboard opens after Completed; the first-run Wizard does not reopen on every launch.
- [ ] Verify completed setup cannot create another first Owner or duplicate Organization/FiscalPeriod.
- [ ] Run exact-head CI for Windows installer/service, O-46 Journal/Software KSP, PostgreSQL executor, Foundation/Persons, Organization and Accounting.
- [ ] Complete independent Security/Architecture review on the exact final SHA.
- [ ] Obtain Product Owner acceptance on the exact final SHA; reviewer approval and Owner acceptance remain distinct.
- [ ] Produce the install artifact only from the exact fully passing reviewed commit and link the GitHub Actions artifact.

## Current evidence snapshot (2026-12-10)

- PR #151 head under review: `41e1da01ddc258e832c48ae981a56495fd37d88e`.
- Passed on that exact head: O-46 PostgreSQL Executor, O-46 Windows durable PREPARED Journal recovery (162 tests plus the 4/4 Software KSP LocalSystem proof), Foundation (617 tests), Persons Module Gates including Windows PostgreSQL migrations, and CodeQL.
- Failed on that exact head: Windows Installer + API Service Integration, during actual service installation. The installer package build and script parsing passed; service setup failed in `Set-DesktopWizardConfiguration` because `[System.IO.File]::Replace($temporarySettingsPath, $desktopSettingsPath, $null, $true)` passed a null backup path. The installer rolled back; artifact upload was skipped. No install artifact from this run is valid.
- No exact-head end-to-end interactive Wizard completion has been proven.
- Organization Migration 0020 and Accounting Migration 0009 remain SQL NOT AUTHORIZED. Organization and FiscalPeriod persistence/receipts are not complete.
- The current Wizard keeps running after OwnerBound but only displays pending Organization/FiscalPeriod progress; those stages are not yet implemented as actual business operations.
- Physical PCP/TPM proof has not been run and is not required for local Wizard activation under the 2026-12-10 Owner decision.

## Definition of done

The Wizard is complete only when a fresh designated Windows server can complete the single Central Server Setup and the in-app workflow, create exactly one Product Owner, one Organization root and one initial Persian FiscalPeriod, recover safely from interruptions, preserve state across repair/update/reinstall, and open the normal application only after durable receipt verification. All exact-head CI and independent review/Owner acceptance gates must pass. No broader Runtime, LAN, production or Go-Live authority is implied.
