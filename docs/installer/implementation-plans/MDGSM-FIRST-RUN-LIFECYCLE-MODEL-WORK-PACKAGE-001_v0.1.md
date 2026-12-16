# First-Run Lifecycle Model — Work Package A v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #217 — Durable Platform Lifecycle Store Contract v0.1  
**Baseline:** PR #165, merged pure lifecycle model  
**Status:** IMPLEMENTED IN PR #239 — exact-head CI, independent review and Product Owner acceptance remain pending

## Objective

Evolve the existing `InitialSetupLifecycle` model into the complete in-memory state machine needed by the durable store and coordinator. This work package is intentionally limited to Application/domain-neutral Platform lifecycle semantics.

## Required changes

1. **Pending attempt model**
   - One typed pending attempt at a time.
   - Bind to InstallationId + SetupOperationId and the exact expected next stage/owner.
   - Include stable AttemptId, the UUIDv7 ProcessInstanceId of the originating process, approved non-secret request fingerprint, StartedAtUtc and status InProgress or OutcomeUnknown.
   - A pending attempt is not a module receipt and never advances the committed Stage.

2. **Receipt/resource evidence**
   - Preserve SetupStepReceipt ownership: IdentityAccess → OwnerBound; Organization → OrganizationCreated; Accounting → InitialFiscalPeriodCreated; Platform → Completed only.
   - Add typed opaque references for AccountId; OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId and AccountWarehouseAssignmentId; FiscalPeriodId.
   - Organization OwnerAccountId must equal the verified IdentityAccess AccountId.
   - Keep owner receipt IDs, fingerprints and UTC commit timestamps; do not add business payloads or credentials.

3. **Transitions**
   - Begin only the expected next stage and reject parallel pending steps.
   - Mark an in-flight operation OutcomeUnknown after timeout/cancellation/lost acknowledgement or on first load after a process-incarnation change; keep exact retries bound to the original AttemptId and ProcessInstanceId.
   - Accept a module receipt only when installation, operation, owner, stage, attempt fingerprint and resource references match.
   - Exact receipt replay is idempotent. Changed replay conflicts.
   - Increase Version monotonically on every durable-state candidate transition; stale expected versions are rejected.
   - Recovery is rebuilt only from a contiguous, authoritative owner-receipt prefix.
   - Completed is terminal and requires all three module receipts, no pending attempt and matching cross-module references.

4. **Security semantics**
   - RecoveryRequired cannot be bypassed by applying a later receipt.
   - No secrets, password hashes, challenges, OTPs, tokens, connection strings or raw request payloads appear in the model.
   - Completed continues to mean setup completion only; it creates no login session and grants no Dashboard access.

## Source ownership

Modify only the existing lifecycle model and its focused tests, plus checksum manifest. Do not introduce a competing coordinator or storage implementation in this slice.

## Required test matrix

- Stage order and receipt owner validation.
- Pending attempt creation, single-pending invariant and duplicate attempts.
- InProgress → OutcomeUnknown; process restart converts a prior process's InProgress attempt exactly once; forbidden direct completion from pending state.
- Exact operation/fingerprint retry; changed fingerprint conflict.
- Resource reference requirements by receipt owner.
- AccountId/OwnerAccountId cross-reference.
- Stale version and replay idempotency.
- Recovery prefix, duplicate/mismatched/non-contiguous receipt rejection.
- Completed immutability and mandatory Login hand-off.
- No secret-bearing model fields or serialized values.

## Exit criteria

- Existing tests remain green without weakening assertions.
- New tests cover each transition and negative path.
- Full required repository CI passes on the exact head.
- Independent review and separate Product Owner acceptance are recorded on that exact SHA.

**END — WORK PACKAGE A v0.1**
