# MD-Gsm First-Run Durable Lifecycle Store Contract v0.1

**Document ID:** MDGSM-FIRST-RUN-DURABLE-LIFECYCLE-STORE-001  
**Version / Date:** 0.1 / 2026-12-15  
**Status:** IMPLEMENTATION PROPOSAL — exact-head Product Owner acceptance and independent review required  
**Governing product contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.0.md`  
**Lifecycle model:** PR #165, merged to `main`  
**Current checklist:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-COMPLETION-CHECKLIST-001_v0.5.md`  
**Related database control:** PR #209  
**Related current database chain:** PRs #213 → #214 → #215 → #216

## 1. Purpose

Close the missing Platform-owned durable persistence and recovery layer for the First-Run lifecycle. The implementation must preserve the same setup operation across process restarts, service restarts, interruptions and ambiguous module transaction outcomes. It must not recreate resources, invent module receipts, or report setup complete before authoritative module evidence has been verified.

This is a Platform orchestration contract. It does not change the accepted Wizard inputs, module ownership, business schemas, migration sequence, or Login hand-off.

## 2. Verified current baseline and gap

The current `main` baseline already contains:

- `InitialSetupLifecycle` and `IInitialSetupLifecycleStore` from PR #165. The lifecycle is a pure transition model with `NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`, `RecoveryRequired`, ordered module-owned receipts, exact replay checks and immutable completion.
- The installer-provisioned machine state file at `%ProgramData%\MD-Gsm\Provisioning\Setup\setup-state.json`. It is bound to an installer-owned `InstallationId` and stable `SetupOperationId`, and its directory/file ACL is constrained to the exact SYSTEM, API service SID and original Setup SID principals.
- `O46FileOwnerBootstrapSetupReceiptWriter`, which can record/read the `OwnerBound` projection and has a bounded interrupted-write backup path.
- O-46's separate authenticated durable Journal and recovery classifier for the Owner challenge/claim protocol.

The missing pieces are material:

1. There is no production implementation of `IInitialSetupLifecycleStore`.
2. The current Central Setup file writer only writes the `OwnerBound` receipt; it is not a shared lifecycle writer for all stages.
3. The current `SetupStepReceipt` does not carry the opaque resource identifiers returned by Organization and Accounting.
4. There is no persisted write-ahead marker for an in-flight setup step or a uniform way to distinguish a process interruption from a confirmed module rollback.
5. The lifecycle model has no end-to-end coordinator that reconciles an unknown outcome by querying the owning module's authoritative receipt.
6. Existing file status/receipt presence alone must never be treated as proof that the owning module transaction committed.

The current state file is therefore a useful installer-owned persistence foundation, not evidence that the full lifecycle store/recovery path is implemented.

## 3. Ownership and single source of truth

Ownership remains exactly as stated by Wizard contract v1.0:

| Data / decision | Owner | Platform may persist |
|---|---|---|
| Owner Account, credentials, immutable binding, `OwnerBound` receipt | IdentityAccess | Receipt reference and opaque AccountId |
| Organization, OrganizationUnit, Branch, Warehouse, initial assignments, `OrganizationCreated` receipt | Organization | Receipt reference and opaque resource IDs |
| Initial FiscalPeriod and `InitialFiscalPeriodCreated` receipt | Accounting | Receipt reference and opaque FiscalPeriodId |
| InstallationId, SetupOperationId, ordered lifecycle, pending attempt, recovery status, orchestration completion | Platform | Authoritative orchestration state |

The owning module's committed receipt and business records remain authoritative. The Platform file is a durable orchestration ledger/projection only. A copy in the Platform file never substitutes for a module receipt read from the owner.

No distributed transaction is introduced. No module table is written by Platform. No synthetic receipt, compensating delete, reset, or recreation of already-committed business records is permitted.

## 4. Canonical durable store

Use the existing installer-provisioned machine-local file:

`%ProgramData%\MD-Gsm\Provisioning\Setup\setup-state.json`

Do not create a second setup-state file, a separate per-module database, or a new database migration for this lifecycle slice.

The state document must durably retain:

- `InstallationId` and the installer-generated `SetupOperationId`; neither may be regenerated during repair, update, service restart or Wizard restart.
- A monotonic lifecycle `Version` used for optimistic concurrency.
- The last committed `Status` and the immutable receipts already accepted by Platform.
- A `PendingAttempt` write-ahead record when a module operation is about to be invoked, including the process-incarnation UUID that created it.
- A bounded, non-secret recovery classification/reason code.
- `CreatedAtUtc`, `UpdatedAtUtc` and `CompletedAtUtc` timestamps.

The state remains machine-local and protected by the existing exact-principal DACL. The ACL, SYSTEM ownership and original Setup SID binding must be validated before every read/write path that relies on them. Reparse-point paths, duplicate JSON properties, unsupported schema, wrong installation/operation IDs, malformed receipt collections, unexpected files and invalid timestamps fail closed.

### 4.1 Version and repair compatibility

The persistence implementation must use an explicitly versioned state format. Existing schema-version-1 installations must be upgraded in place by a bounded, tested conversion that preserves the exact InstallationId, SetupOperationId, every valid existing receipt, timestamps and file security descriptor. It must never initialize a new operation over an existing state file.

If the old state cannot be converted without guessing, retain it and enter `RecoveryRequired`; do not overwrite or reset it. Installer repair/update must preserve both the lifecycle and any unresolved recovery marker.

### 4.2 Receipt projections and resource references

Each Platform receipt projection must contain the common identity tuple:

- `InstallationId`
- `SetupOperationId`
- owner-defined `ReceiptId`
- stage and receipt owner
- owner-issued non-secret payload fingerprint (where that owner contract exposes one)
- owner commit timestamp in UTC
- the opaque resource identifiers required to resume/reconcile the flow

The current accepted first-run resource set is:

- IdentityAccess: `AccountId`.
- Organization: `OrganizationId`, `OrganizationUnitId`, `BranchId`, `WarehouseId`, `OwnerAccountId`, `AccountBranchAssignmentId` and `AccountWarehouseAssignmentId`.
- Accounting: `FiscalPeriodId`.

Platform stores these only as opaque identifiers and validates cross-references; it does not own their meaning or lifecycle. In particular, the Organization `OwnerAccountId` must match the IdentityAccess `AccountId`.

Do not persist usernames, passwords, password hashes, challenge values, OTPs, access tokens, connection secrets, TPM/CNG material, raw request bodies, or exception messages. O-46's protected Journal remains responsible for credential-sensitive owner recovery. A stored fingerprint must be explicitly classified by its owning module as non-secret and must not be a password-derived hash.

## 5. Pending attempts and interruption semantics

Before calling an owner module write, Platform must durably append a `PendingAttempt` record containing only:

- the expected next stage and owner;
- the stable InstallationId + SetupOperationId;
- a unique attempt identifier and the UUIDv7 `ProcessInstanceId` of the process that began the attempt;
- the owner's approved non-secret request fingerprint;
- `StartedAtUtc` and a bounded state (`InProgress` or `OutcomeUnknown`).

A pending marker is not a committed receipt and must never advance `Status`. `ProcessInstanceId` is non-secret provenance only; it is not an authorization token and cannot authorize a module operation by itself.

On the first load by a different process incarnation, a persisted `InProgress` marker is atomically changed to `OutcomeUnknown`, the lifecycle enters `RecoveryRequired` with the non-secret reason `process-incarnation-changed`, and Version advances once for that durable snapshot. Repeated reads in the same process do not repeatedly advance Version. Platform must reconcile the previous attempt before presenting the next step or allowing an exact retry. A timeout, broken connection, cancellation after dispatch, or lost commit acknowledgement is `OutcomeUnknown`, not proof of rollback.

The pending marker must not contain secret or reconstructable credential material. If exact retry input is required by an owning module and cannot be recovered from that module's own protected state, the Wizard may request the required non-secret input again; it must compare the newly submitted payload fingerprint with the pending fingerprint before retrying.

## 6. Recovery and exact replay rules

Recovery always uses the same InstallationId + SetupOperationId and asks the owning module for its authoritative receipt:

1. **Matching committed receipt exists:** validate owner, stage, IDs, operation identity, payload fingerprint and resource references; then append the exact receipt projection to Platform state. Do not recreate the resource.
2. **No receipt is authoritatively found:** retry is allowed only with the same SetupOperationId and exact same owner-approved payload fingerprint, relying on the owner's idempotent unique receipt/operation constraint. No new operation ID may be minted.
3. **Receipt exists but payload/identity/resources differ:** keep `RecoveryRequired`; do not overwrite either receipt or business records.
4. **Module evidence is unavailable, corrupt, non-authoritative or internally inconsistent:** keep `RecoveryRequired`; fail closed and wait for a verifiable recovery path.
5. **Several or non-contiguous module receipts are returned:** accept only the unique ordered prefix owned by IdentityAccess, Organization and Accounting; otherwise block.

The Platform snapshot is never sufficient to resolve its own `RecoveryRequired` state. Recovery receipts must come from the corresponding module readers. A previously committed module operation is never undone to make Platform state look consistent.

O-46's PREPARED/COMMITTED Journal, TPM anti-rollback and same-Windows-logon continuation rules remain separate IdentityAccess/security responsibilities. The Platform lifecycle store consumes only the verified Owner receipt and does not duplicate or weaken those rules.

## 7. Completion barrier and post-setup routing

Platform may persist `Completed` only when all of the following hold in the same InstallationId + SetupOperationId:

- IdentityAccess has authoritatively returned the committed `OwnerBound` receipt and AccountId.
- Organization has authoritatively returned the committed `OrganizationCreated` receipt and all accepted resource identifiers, with OwnerAccountId equal to the verified IdentityAccess AccountId.
- Accounting has authoritatively returned the committed `InitialFiscalPeriodCreated` receipt and FiscalPeriodId.
- All payload fingerprints, receipt identities and cross-module references match.
- No pending attempt remains and no recovery marker is unresolved.
- The lifecycle version update succeeds and the resulting document passes durable read-back validation.

`Completed` is immutable. It cannot be set by UI state, by the presence of three JSON objects alone, by a successful method return without authoritative read-back, or by network configuration. Dashboard access remains unavailable until the Owner completes the ordinary username/password Login. Completion does not create an authenticated session.

## 8. Durable write and concurrency requirements

The shared store must coordinate all writers, including the O-46 Owner receipt path, so one writer cannot overwrite a newer stage.

- Serialize read/validate/compare/write/read-back under a cross-process exclusive writer lock and a monotonic expected-version check.
- Preserve the existing SYSTEM owner and exact three-principal DACL. Do not use a replace/rename strategy that changes the protected state file's owner or security descriptor.
- Use the established write-through/flush-to-disk discipline and a bounded, validated prior-state recovery snapshot. Read back and validate the exact intended version before reporting success.
- A retained backup, partial state write or mismatched version is an explicit recovery condition; never silently discard the only known-good snapshot.
- Bound file/backup size and JSON depth; reject duplicate properties and unknown critical stage/receipt values.
- Never include receipt IDs, SIDs, credentials or raw state contents in logs. Log only safe failure categories.

The implementation must reconcile the existing Owner writer's `.owner-write-backup` behavior into the shared write/recovery protocol; two independent backup/write protocols for one state file are not acceptable.

## 9. Required PR split and dependency order

### PR A — Platform lifecycle Application model

Extend the existing PR #165 model and tests to represent pending attempts, opaque resource references, monotonic version transitions, interruption/unknown outcome and strict recovery evidence. Keep it independent of database schemas and Host activation.

### PR B — Shared Central Setup durable store

Implement `IInitialSetupLifecycleStore` over the existing installer-provisioned file; define/upgrade the versioned document; enforce cross-process concurrency, exact DACL preservation, durable write/read-back and backup recovery. Refactor the O-46 Owner receipt writer to use the same writer/codec. Add portable file-store tests and Windows ACL/installer tests.

PR B depends on PR A. It must not add a database migration, role, LOGIN, grant, API route, G1, Runtime, LAN activation or production operation.

### PR C — Module receipt reconciliation and first-run coordinator

Integrate authoritative IdentityAccess, Organization and Accounting receipt readers/writers with the Platform lifecycle store. Persist the returned opaque resource IDs, reconcile exact replay/unknown outcomes and permit completion only after all three owner receipts are verified.

This PR depends on PRs A/B, the existing O-46 receipt path, Organization's accepted durable receipt implementation, and the Accounting chain (#213 → #214 → #215 → #216) after its required approvals and merges. Organization's SQL/DDL and Migration 0019/0020/0029 authorization remain separate; this plan grants none.

### PR D — Restart/crash/unknown-commit acceptance proof

Add end-to-end recovery tests for Wizard process death, API service restart, lost acknowledgements, retry/replay, changed payload, corrupt state, conflicting IDs, concurrent writers, and the completion/Login barrier. Prove the same behavior on the supported Windows and Linux test paths where applicable. Use only disposable, explicitly marked CI databases for module persistence proofs.

PR D depends on PR C and the existing five-gate database delivery controls in PR #209.

## 10. Explicit exclusions

This contract authorizes no SQL/DDL, migration slot, schema/table, database principal, role, grant, credential, service identity, API endpoint, WPF UI activation, Runtime, G1, remote/LAN exposure, production apply, release or Go-Live. It does not change the six accepted Wizard inputs, module ownership, normal Login hand-off, or the user's single-branch product scope.

## 11. Acceptance evidence

- Unit tests for every lifecycle transition, pending marker, resource-reference rule, expected-version conflict, exact replay, changed-payload conflict, recovery prefix and immutable completion.
- File-store tests for restart/reload, concurrent process writers, partial write/backup recovery, unknown schema, corrupt/duplicate JSON properties, mismatched installation/operation IDs, stale versions and repair preservation.
- Windows tests proving exact SYSTEM owner/DACL preservation and Installer Repair/Update preservation.
- Module-level PostgreSQL 18 tests proving authoritative receipt read-back and idempotent exact replay in each owning module.
- End-to-end tests proving no duplicate resource creation and no early Completed/network/Login bypass.
- Exact-head full repository CI, independent review and separate Product Owner acceptance for each implementation PR.

**END — MDGSM-FIRST-RUN-DURABLE-LIFECYCLE-STORE-001 v0.1**
