# First-Run Module Receipt Reconciliation and Coordinator — Work Package C v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #217  
**Durable dependency:** PR #239 — typed lifecycle model and installer-owned Central Setup file store  
**Status:** PREPARED — owner adapters and coordinator implementation remain outstanding

## Objective

Connect Platform's durable first-run lifecycle to the authoritative module-owned receipts in the accepted order. Platform owns only the operation identity, pending-attempt orchestration, state version and receipt projections. It does not own, create or mutate IdentityAccess, Organization or Accounting business records.

## Ownership and evidence boundaries

- **IdentityAccess** is the sole authority for the first Owner and Account. Its receipt must be verified from IdentityAccess-owned evidence for the exact InstallationId and SetupOperationId.
- **Organization** is the sole authority for the Organization root, its SHOP unit, system branch, one default warehouse and the two initial Owner assignments.
- **Accounting** is the sole authority for the initial Persian FiscalPeriod.
- **Platform** coordinates these commands and persists only opaque IDs and the verified receipt projections through `IInitialSetupLifecycleStore`.

The central `setup-state.json` receipt is a Platform projection, not independent proof that an owner module committed. In particular, `O46FileOwnerBootstrapSetupReceiptWriter.IsOwnerBoundReceiptCommittedAsync` validates the Central Setup projection; it is not an authoritative read from PostgreSQL or the O-46 Journal. The Coordinator must not use that projection alone as its Owner read-back.

### IdentityAccess / O-46 proof requirement

The IdentityAccess adapter must obtain the committed Owner/Account result from IdentityAccess-owned evidence: the exact O-46 durable Journal and the authoritative claim/receipt result for the same InstallationId + SetupOperationId. It must return at least AccountId, the stable module ReceiptId, the exact request fingerprint and committed status.

The Platform `PendingAttempt.PayloadFingerprint` must match the fingerprint independently confirmed by the owning module. O-46 already has a versioned Claim request fingerprint in its durable Journal. The adapter must expose and compare that exact value; it must not copy the Platform value into a projection and treat the copy as module proof. If the two fingerprint contracts do not match, define and test an explicit canonical mapping before integration. No synthetic projection fingerprint is acceptable as proof for the coordinator.

### Organization and Accounting proof requirement

Organization must return its immutable committed receipt for the exact operation, including OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId and AccountWarehouseAssignmentId.

Accounting must return its immutable committed receipt for the exact operation, including FiscalPeriodId and the OrganizationId to which it is bound.

No Platform read of business tables, direct cross-module write, cache snapshot or UI state may substitute for these owner-side receipts.

## Required interfaces

Define narrow owner-facing command and read-back contracts at the correct module boundary:

- **IdentityAccess:** execute or resume the first-owner command and read the authoritative committed Owner receipt, including AccountId, ReceiptId and its exact module request fingerprint.
- **Organization:** execute the one-time Organization setup command and read the authoritative OrganizationCreated receipt.
- **Accounting:** execute the initial FiscalPeriod command and read the authoritative InitialFiscalPeriodCreated receipt.
- **Platform:** coordinate through `IInitialSetupLifecycleStore`; it must not have direct write access to module-owned tables.

A command acknowledgement is provisional. The coordinator must query the owning module's authoritative receipt before projecting the step into Platform state.

## Required orchestration sequence

1. Load and validate the existing lifecycle and the immutable installer SetupOperationId. Never create a new SetupOperationId on restart.
2. Select only the exact next missing stage: OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed.
3. Before dispatching a module command, durably write `PendingAttempt` with AttemptId, ExpectedStage, ExpectedOwner, the approved non-secret payload fingerprint, StartedAtUtc and InProgress status. `PendingStep` is not the persisted contract name.
4. Invoke only the owning module's command with the same InstallationId, SetupOperationId and exact payload fingerprint.
5. After acknowledgement — or after timeout, cancellation, disconnect, process/service restart or unknown outcome — read the owner's authoritative receipt.
6. Verify owner, stage, installation/operation identity, exact fingerprint, stable receipt identity and every resource reference.
7. Append the matching Platform projection with expected-version concurrency. Clear PendingAttempt only after the authoritative receipt matches and the durable Platform read-back succeeds.
8. Continue to the next owner module only after the previous receipt is committed and reconciled.
9. Persist Completed only after all three owner receipts and all cross-module invariants are verified, PendingAttempt is null, and exact durable read-back passes.

The normal O-46 Pipe path must respect the same Central Setup gate: ordinary Issue/Claim is blocked while RecoveryRequired and after an Owner receipt is bound. API startup permission to read SetupOperationId for recovery is not permission to create or claim another Owner. Explicit recovery remains separate from ordinary Issue/Claim.

## Exact resource mapping

- **IdentityAccess:** AccountId.
- **Organization:** OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId, AccountWarehouseAssignmentId.
- **Accounting:** FiscalPeriodId and its bound OrganizationId.

Organization OwnerAccountId must equal the verified IdentityAccess AccountId. The FiscalPeriod receipt must reference the exact committed OrganizationId. Platform stores these values as opaque identifiers and does not infer or mutate their business meaning.

## Retry and recovery

- Exact operation + exact payload fingerprint: request the owner to reconcile/replay idempotently and return the original committed receipt if one exists.
- A lost acknowledgement or ambiguous commit is OutcomeUnknown. Keep the same AttemptId, SetupOperationId and payload fingerprint; do not generate a new request or resource identity.
- No authoritative receipt: retry only under the exact same operation and fingerprint, relying on the owner's unique/idempotent operation constraint.
- Changed fingerprint, identity mismatch, conflicting receipt, missing evidence or unavailable authority: retain RecoveryRequired and fail closed.
- Recovery evidence must include every previously accepted committed receipt unchanged. It may add only a contiguous next receipt; it may not drop or replace an earlier Owner or Organization receipt because a later read is missing or inconsistent.
- Never delete a committed module record, synthesize a receipt, generate a new operation ID, or compensate one module because another module failed.
- Never treat Platform's JSON receipt projection as proof of the owner-side commit.

## Dependency and authorization gates

This work package is stacked on PR #239, which provides the typed lifecycle model, PendingAttempt contract and durable single-file Central Setup store. The #239 exact-head CI/review/acceptance gates remain separate; this plan does not imply they have passed.

The following module-owner and database gates remain independent prerequisites for the corresponding real adapters:

- Organization's approved physical persistence/receipt contract and its owner-authorized durable implementation.
- Accounting Migration 0009, Organization.Contracts receipt, Accounting Application contract and PostgreSQL Infrastructure chain (#213 → #216), each after its own SQL/contract/adapter/CI/review/acceptance gates.
- The five-gate database delivery control in #209.
- Independent security and module-owner review before any Host activation.

No SQL authorization is granted by this plan. No reserved migration number, SQL/DDL, role, grant or credential is created or changed.

## Required tests

- Each adapter returns only an exact owner-verified receipt for the requested InstallationId + SetupOperationId.
- Write-acknowledgement loss followed by authoritative read finds the original receipt.
- Exact replay returns original identifiers; changed request fingerprint conflicts.
- O-46 Claim fingerprint, the Platform PendingAttempt fingerprint and the module receipt agree exactly.
- Organization OwnerAccountId matches the exact IdentityAccess AccountId.
- FiscalPeriod receipt matches the Organization and SetupOperationId context.
- A module outage, corrupt receipt or unavailable authoritative reader leaves PendingAttempt/RecoveryRequired and prevents all later-stage commands.
- Coordinator restart resumes from authoritative receipts without duplicate Account, Organization, Branch, Warehouse or FiscalPeriod creation.
- Recovery cannot drop or replace previously committed Owner/Organization receipts.
- Completion cannot be driven from Platform JSON receipt projections alone.

## Strict exclusions

No distributed transaction or cross-module write. No deletion/rollback of owner-committed records. No extra Wizard fields. No credentials/secrets in Platform state. No migration reservation/SQL/DDL, API route, WPF activation, Runtime, G1, LAN, production apply or Go-Live.

## Exit criteria

Exact-head module integration tests and repository CI pass; authoritative receipt read-back and unknown-outcome recovery are demonstrated; independent module/security review and separate Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE C v0.1**
