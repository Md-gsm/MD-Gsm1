# First-Run Module Receipt Reconciliation and Coordinator — Work Package C v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #217  
**Dependencies:** PR A (#218) → PR B (#219); Organization durable receipt implementation; Accounting PR chain #213 → #216  
**Status:** PREPARED — owner adapters and coordinator implementation remain outstanding

## Objective

Connect Platform's durable lifecycle to the authoritative module-owned first-run receipts, in the accepted order. Platform coordinates; it does not own or create the business records.

## Required interfaces

Define narrow contracts at the correct module boundary:

- **IdentityAccess:** read the immutable committed OwnerBound receipt for the exact InstallationId + SetupOperationId; return AccountId and the owner receipt identity. Reuse O-46 proof and receipt handling; do not duplicate the security Journal.
- **Organization:** read the immutable OrganizationCreated receipt for the exact operation; return OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId and AccountWarehouseAssignmentId.
- **Accounting:** read the immutable InitialFiscalPeriodCreated receipt for the exact operation; return FiscalPeriodId and its receipt identity.
- **Platform:** coordinate pending attempts and receipt projections through `IInitialSetupLifecycleStore`; it must not have direct write access to module-owned tables.

The concrete adapter may expose write and read-back operations, but the coordinator must treat a write acknowledgement as provisional until the authoritative reader confirms the committed receipt.

## Required orchestration sequence

1. Load and validate the existing lifecycle; never create a new SetupOperationId on restart.
2. For the next missing module stage, durably record PendingStep with the approved request fingerprint.
3. Invoke only the owning module's command using the same stable operation identity.
4. Read the authoritative owner receipt after acknowledgement, or after any ambiguous outcome/restart.
5. Verify receipt owner, stage, installation/operation identity, payload fingerprint and all resource references.
6. Append the matching Platform projection with expected-version concurrency; clear PendingStep only after the durable read-back succeeds.
7. Continue to the next module only after the previous owner receipt is committed and reconciled.
8. Persist Completed only after all three owner receipts and all cross-module invariants are verified.

## Exact resource mapping

- IdentityAccess: AccountId.
- Organization: OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId, AccountWarehouseAssignmentId.
- Accounting: FiscalPeriodId.

Organization OwnerAccountId must equal IdentityAccess AccountId. Platform stores these values as opaque identifiers; it must not resolve or mutate their business meaning.

## Retry and recovery

- Exact operation + exact owner payload fingerprint: ask the owner to reconcile/replay idempotently; return the original committed receipt if it exists.
- No authoritative receipt: retry only under the exact same SetupOperationId and fingerprint, relying on the owner's unique/idempotent operation constraint.
- Changed fingerprint, identity mismatch, conflicting receipt, missing evidence or unavailable authority: persist/retain RecoveryRequired and fail closed.
- Never delete a committed module record, synthesize a receipt, generate a new operation ID, or compensate one module because another module failed.
- Never treat Platform's receipt projection as proof of the owner-side commit.

## Dependency and authorization gates

This work package is dependent on PR A and PR B. It also requires:
- Organization's actual immutable receipt writer/reader and its approved physical persistence path.
- Accounting Migration 0009, Organization.Contracts receipt, Accounting Application contract and PostgreSQL Infrastructure chain (#213 → #216) to pass their established exact-head checks/reviews/acceptance.
- The five-gate database delivery control in #209.
- Independent security/module-owner review before any Host activation.

No SQL authorization is granted by this plan. No reserved migration scope is changed.

## Required tests

- Each adapter returns only an exact owner-verified receipt for the requested InstallationId + SetupOperationId.
- Write-acknowledgement loss followed by authoritative read finds the original receipt.
- Same request replay returns original identifiers; changed request conflicts.
- Organization account assignment references match the exact IdentityAccess AccountId.
- The FiscalPeriod receipt matches the Organization and Owner setup operation context.
- A module outage/corrupt receipt leaves PendingStep/RecoveryRequired and prevents later-stage writes.
- Coordinator restart resumes from authoritative receipts without duplicate resource creation.
- Completion cannot be driven from Platform JSON receipt projections alone.

## Strict exclusions

No distributed transaction or cross-module write. No deletion/rollback of owner-committed records. No extra Wizard fields. No credentials/secrets in Platform state. No migration reservation/SQL/DDL, API route, WPF activation, Runtime, G1, LAN, production apply or Go-Live.

## Exit criteria

Exact-head module integration tests and repository CI pass; authoritative receipt read-back is demonstrated; independent module/security review and separate Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE C v0.1**
