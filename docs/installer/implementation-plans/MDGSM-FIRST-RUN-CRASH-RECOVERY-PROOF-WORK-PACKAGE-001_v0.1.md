# First-Run Crash, Restart and Unknown-Commit Proof — Work Package D v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #217  
**Dependencies:** PR A (#218) → PR B (#219) → PR C; Organization and Accounting durable receipt implementations  
**Status:** PREPARED — automated acceptance proof remains to be implemented

## Objective

Prove that the complete First-Run lifecycle survives process/service/machine interruptions and ambiguous module transaction outcomes without duplicating resources or reporting completion early.

## Crash-point matrix

For each module stage (OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated), exercise interruption at these boundaries:

1. Before PendingStep is durably written.
2. After PendingStep write/read-back, before dispatch.
3. During request dispatch, before module transaction begins.
4. During the owner transaction before commit.
5. Immediately after owner commit but before the acknowledgement reaches Platform.
6. After acknowledgement but before the authoritative receipt read.
7. After authoritative read but before Platform projection write.
8. During the Platform state write/backup publication.
9. After Platform write but before read-back is observed by the caller.
10. After a successful projection and before the next stage begins.

For every restart, the test must prove whether the authoritative receipt exists and that retry/reconciliation uses the original InstallationId + SetupOperationId and the exact payload fingerprint.

## Test families

### A. Lifecycle and store recovery
- Process restart reloads the same operation identity, stage, Version, receipts, pending attempt and recovery marker.
- Concurrent service/Wizard writers serialize and reject stale expected versions.
- Interrupted writes retain/restore only a verified backup; corrupt or ambiguous snapshots block.
- Schema migration and installer repair/update preserve all valid state and exact file security descriptor.
- Wrong installation/operation identity, duplicate JSON properties, unknown schema, invalid timestamps, invalid receipt owner/stage and unexpected/reparse paths fail closed.

### B. Owner module idempotency
- Owner commit followed by a lost acknowledgement is recovered by the IdentityAccess receipt reader without a second Account.
- Organization commit followed by a lost acknowledgement is recovered without a second root, shop unit, Branch, default Warehouse or duplicate initial assignments.
- Accounting commit followed by a lost acknowledgement is recovered without a second FiscalPeriod.
- Same SetupOperationId + exact payload returns the original receipt/resource IDs.
- Same SetupOperationId + changed payload conflicts.
- A reused operation identity across installations conflicts without partial resource creation.

### C. Cross-module invariants
- All receipts share the exact InstallationId and SetupOperationId.
- Organization OwnerAccountId matches the IdentityAccess AccountId.
- FiscalPeriod receipt is linked only through the accepted setup operation/context; no invented cross-module FK is added.
- Receipt owner/stage/fingerprint/commit timestamp and opaque IDs survive restart unchanged.

### D. Completion and user hand-off
- Three valid owner receipts plus no PendingStep are required for Completed.
- A Platform projection alone cannot unlock completion.
- Network remains loopback-only before the verified completion barrier.
- After Completed, the Wizard routes to ordinary Login; no automatic sign-in or direct Dashboard transition occurs.
- Later app launches cannot recreate the first Owner or initial resources.

## Evidence and environment

- Use real PostgreSQL 18 databases marked disposable and scoped to the CI run for module persistence integration.
- Use isolated temporary filesystem fixtures for portable store tests.
- Run Windows-specific DACL, service restart, installer repair/update and Named Pipe continuation proofs on Windows CI.
- Run portable model/store/module tests on Linux CI where supported.
- Synthetic receipt fixtures are allowed only for narrow unit/negative-path tests. Successful end-to-end acceptance must consume receipts created and read back by the real owning modules.
- Record exact workflow/run/commit evidence; never transfer green status from a different SHA.

## Strict safety boundary

No test may connect to a customer/persistent database, perform production migration/apply, open LAN access, enable Runtime/G1, or bypass the independent Organization/Accounting SQL and authorization gates.

## Exit criteria

- Every listed interruption boundary has a deterministic pass/fail test and expected recovery disposition.
- No crash/retry case creates duplicate owner, Organization resources or FiscalPeriod.
- Any missing/corrupt/conflicting/unavailable authoritative evidence remains fail-closed and not Completed.
- Installer repair/update and service restart preserve identity and recovery state.
- All required workflows pass on the exact final head; independent review and separate Product Owner acceptance are recorded.

**END — WORK PACKAGE D v0.1**
