# MD-Gsm First-Run Wizard Completion Checklist v0.2

**Date:** 2026-12-12  
**Supersedes:** v0.1 for the Product Owner decisions and Organization first-run checklist in this successor; v0.1 is preserved unchanged.  
**Status:** Stage 1 (installation lock and protection) is implemented and previously exact-head verified; the OwnerBound form is implemented; Organization and Accounting business transactions/receipts and the completed Wizard hand-off remain in progress. Organization first-run business decisions were clarified by the Product Owner on 2026-12-12.  
**Scope:** One Central Server Setup and one integrated first-run Wizard. This checklist covers the complete path from machine readiness through Product Owner, protection, Organization, initial Persian FiscalPeriod and final hand-off.

## Governing decisions

- The customer receives one integrated Windows installer and one in-app first-run Wizard. No second installer, standalone utility, manual SQL/PowerShell step, or customer-entered PostgreSQL credential.
- A fresh installation uses the explicitly rollbackable `SOFTWARE_KSP_ROLLBACKABLE` profile. Physical PCP/TPM qualification is not a prerequisite for opening or progressing through the local Wizard.
- An existing immutable provider selection must be preserved. Never silently downgrade Hardware to Software or upgrade Software to Hardware.
- Software KSP does not provide hardware anti-rollback: restoring an old disk image may roll back the local counter. The UI and evidence must state this limitation plainly.
- Hardware PCP/TPM qualification remains a separate optional/advanced proof track. No production TPM NV provisioning is implied by opening the Wizard.
- The lifecycle is `NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`. Ambiguous or mismatched state is `RecoveryRequired` and remains fail-closed.
- Platform owns only the technical SetupOperationId, orchestration state and step receipts. IdentityAccess owns the Owner/Account, Organization owns Organization, and Accounting owns FiscalPeriod.
- The Product Owner's 2026-12-12 Organization decisions are recorded in Issue #164 comment 7657715762: one technical Organization root, one shop OrganizationUnit, one system ACTIVE Branch and one logical default Warehouse; no separate legal-company profile. The shop name is collected on the same Wizard page as the initial FiscalPeriod details and is stored by Organization, not Accounting.
- Migration 0019 owns Branch/Warehouse and account assignments; 0020 owns Organization core resources and depends on the Warehouse table from 0019. Schema order is 0019 before 0020. Migration 0009 remains a separate Accounting reservation.
- No SQL/DDL is authorized by this checklist. Migrations 0019, 0020 and Accounting 0009 remain SQL-not-authorized. Candidate 0029 for the Organization receipt is PROPOSED — NOT RESERVED in WG-0 PR #169. Do not apply development migrations to a live customer database.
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

- [x] Create or verify the installation-scoped Software KSP key material using the intended non-exportable provider semantics.
- [x] Verify key ACLs and use permissions for SYSTEM and the exact MDGsmApi service SID; prove an unrelated SID is denied.
- [x] Create and verify the protected local counter and journal; bind evidence to InstallationId and service identity.
- [x] Verify the immutable profile marker and prevent provider/profile changes on repair or reinstall.
- [x] Verify the UI clearly distinguishes rollbackable Software KSP from hardware anti-rollback.
- [x] Prove fail-closed behavior for missing, corrupt, mismatched or inaccessible key/journal/counter evidence.
- [x] Prove restart, duplicate request, interrupted write and unknown-commit behavior without duplicate Owner or counter advancement.
- [x] Run the real Windows LocalSystem/MDGsmApi service-SID Software KSP proof on the exact current head.
- [x] Keep PCP/CNG/TPM hardware qualification separate; do not block the Wizard on it and do not claim it has passed unless a real supported hardware run exists.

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

**Product decisions accepted on 2026-12-12:** one technical Organization root; one OrganizationUnit for the shop; store name on the same Wizard page as initial FiscalPeriod input but persisted by OrganizationUnit; no separate legal-company profile; one system-managed ACTIVE Branch and one logical default Warehouse. The Warehouse is an inventory resource, not a claim of a separate physical warehouse. No Section/Shelf/Bin is created in first run.

- [x] Decide that the shop name belongs to OrganizationUnit.unit_name, not an Accounting field or a legal Organization profile.
- [x] Decide that one system-managed ACTIVE Branch and one logical default Warehouse are created; no branch/warehouse selection UI is shown.
- [x] Decide schema dependency order: Migration 0019 before 0020 because StorageLocation in 0020 references Warehouse in 0019.
- [ ] Accept the proposed stable codes and Persian labels for the shop unit, technical Branch and default Warehouse; accept canonical Organization/OrganizationUnit status codes.
- [ ] Accept the initial Owner's Branch and Warehouse assignments as a narrowly scoped server-only bootstrap operation using AccountId only from the verified OwnerBound receipt; do not bypass the normal permission contract.
- [ ] Accept singleton root enforcement, InstallationId binding and the Organization transaction/idempotency/recovery contract.
- [ ] Obtain WG-0 approval and merge of candidate Migration 0029 in PR #169 for the Organization-owned durable OrganizationCreated receipt; preserve the existing 0019 and 0020 reservation scopes unchanged.
- [ ] Obtain WG-0 migration custody and explicit Product Owner SQL authorization before authoring/applying any SQL/DDL for Migration 0019/0020/0029.
- [ ] Implement one Organization-owned command that creates the root, shop unit, Branch, Warehouse, accepted initial assignments and Organization receipt in one PostgreSQL transaction.
- [ ] Prove duplicate/replay, changed-payload conflict, rollback, concurrent same/different operations, restart and unknown-commit recovery on disposable PostgreSQL 18.
- [ ] Persist and verify the durable `OrganizationCreated` receipt; Platform must consume the exact receipt for the same InstallationId/SetupOperationId.

Detailed proposal: docs/organization/MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001_v0.1.md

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

## Current evidence snapshot (2026-12-10; exact PR #151 head `bb9dae84e85a45bbfb1920f241f9d9eea56708c8`)

### Stage 1 — installation lock and protection: implemented and verified on Windows

All nine Stage-1 requirements in section 2 are implemented and covered by the exact-head Windows evidence below:

- Fresh installs deterministically select `SOFTWARE_KSP_ROLLBACKABLE`. The selection is InstallationId-bound and immutable; Repair/reinstall validates the existing choice and never silently changes Hardware to Software or Software to Hardware.
- LocalSystem creates installation-scoped Microsoft Software KSP machine keys: ECDSA P-256 Signing-only and RSA-2048+ Decryption-only; `ExportPolicy=None`; owner SYSTEM; protected DACL with exactly SYSTEM and the `NT SERVICE\MDGsmApi` Service SID. The API runs as LocalService and uses the enabled exact Service SID. A different Service SID is denied.
- The profile and counter are bound to InstallationId. The profile and counter are DPAPI LocalMachine-protected. The profile explicitly declares `HardwareBacked=false` and `HardwareAntiRollback=false`. Counter writes use a cross-process lock, a same-volume write-through candidate/replace protocol and exact readback. A full old-disk snapshot can roll back the software counter; this is deliberately not hardware anti-rollback.
- The Journal uses the selected Software KSP signing/wrapping keys, AES-GCM payload protection, authenticated/hash-linked records, and same-volume write-through PREPARED/COMMITTED publication. Missing, mismatched, corrupt or inaccessible key/profile/counter/Journal evidence fails closed. No key rotation, counter reset, profile downgrade or record reconstruction is used as automatic recovery.
- Recovery evidence covers exact unpublished `.next` cleanup, a published counter value whose acknowledgement was lost, concurrent increments, corrupted counter/profile, partial key-pair provisioning, unrelated Service SID denial, exact request replay, PREPARED/COMMITTED recovery, unknown counter acknowledgement and the accepted service-process restart isolation rule. A PREPARED Owner operation tied to an earlier API ServiceInstanceId is suspended fail-closed rather than silently continued by a new service process.
- [Windows Journal / Software KSP proof](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48597297952): **168/168** Journal/counter tests passed; the LocalSystem Software KSP filtered run **5/5** passed; checksum gate **1,202/1,202** passed. The added post-publication/lost-acknowledgement test passed. The LocalService test exercised the real `MDGsmApi` Service SID, Software KSP Journal protect/unprotect and counter advancement `0→1→2`; a second Service SID was denied and corrupted profile evidence failed closed.
- [Windows Central Server Setup integration](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48597297921): SUCCESS. PostgreSQL 18.7 and API/HTTPS readiness, initial installation, exact local Named Pipe response for the Setup operator, Desktop Wizard configuration with the exact InstallationId and Software profile, Repair, Uninstall and post-Uninstall reinstall all passed. The test confirmed the database remained local-only and no application schema migration was applied.
- [Persons Module Gates](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48597297950): SUCCESS, including Linux and Windows PostgreSQL migrations; Foundation **623/623**. [CodeQL](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48597297915) and [O-46 PostgreSQL 18.6 Executor](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48597297996) also SUCCESS.

- Exact-head Windows Installer workflow triggers now include this first-run checklist path, so edits to this checklist require a fresh exact-head Windows installation run.

### PCP/TPM supplemental qualification

- The latest dedicated [GitHub-hosted Windows PCP/CNG attempt on the unchanged O-46 hardware-provisioning code](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48592884204) ran on ancestor SHA `7e7876a7` and completed with status **`NOT_AVAILABLE`**, not PASS: the hosted Windows Server 2025 runner reported `TPM present=false; ready=false`. No PCP key or TPM/NV object was created. This does not block the local Wizard under the 2026-12-10 Product Owner decision. No real PCP/TPM hardware proof is claimed.

### Remaining first-run items outside Stage 1

- The Windows integration is silent. It proves Pipe activation and exact Desktop Wizard configuration, but does **not** show a visible WPF Wizard window in an interactive user session or execute the `ExecAsOriginalUser` branch. An interactive-Windows launch smoke test remains open.
- The WPF Wizard contains the real first Owner form and shows Organization/FiscalPeriod as pending; it does not yet create those business records.
- Organization Migrations 0019/0020 and Accounting Migration 0009 remain RESERVED — SQL NOT AUTHORIZED; candidate Organization receipt Migration 0029 is PROPOSED — NOT RESERVED in WG-0 PR #169. Organization and FiscalPeriod transactions/receipts are incomplete; no business record or completion receipt is fabricated.
- Exact installer artifact: [MD-Gsm-Windows-Installer-v0.3.1](https://api.github.com/repos/Md-gsm/MD-Gsm1/actions/artifacts/16428324944/zip), artifact ID `16428324944`, 513,430,911 bytes; SHA-256 `4719cb7907b600cb311f939cba019881b7ce5fb9f1618a869e672e047256cd91`.
- PR #151 remains Draft/open/unmerged pending independent Security/Architecture review and exact-hash Product Owner acceptance. No LAN/business listener, G1, general Runtime, release or Go-Live is authorized.

## Current progress update — 2026-12-12

- `main` remains at `ecf252efdf86293233a6cc1c45fd2271d44a339d`.
- PR #165 lifecycle model: exact head `8689f49d8df7ec3cd5b114458e9178ce6d504882`; Project Charter, O-46 PostgreSQL Executor, O-46 Windows Journal recovery, Persons and CodeQL passed. Its Windows Installer + API Service Integration job failed because the test API certificate SAN did not match the selected server name; the failure is being re-run. This is an installer/API integration gate, not evidence that the Organization Lifecycle model is complete.
- PR #166 initial FiscalPeriod input contract: exact head `e61411c6d95b08c9743b4aa567a8ac45faa56a07`; all five required gates completed successfully on that SHA. The PR still contains input validation only, not persistence, overlap/uniqueness enforcement, a durable receipt or Wizard UI integration.
- Both PRs remain Draft/open/unmerged and have no independent review recorded. No CI result from another SHA is inherited.
- The Organization bootstrap contract is a proposal in this branch. No Organization persistence adapter or migration SQL has been authorized or implemented by this documentation slice.

## Definition of done

The Wizard is complete only when a fresh designated Windows server can complete the single Central Server Setup and the in-app workflow, create exactly one Product Owner, one Organization root and one initial Persian FiscalPeriod, recover safely from interruptions, preserve state across repair/update/reinstall, and open the normal application only after durable receipt verification. All exact-head CI and independent review/Owner acceptance gates must pass. No broader Runtime, LAN, production or Go-Live authority is implied.
