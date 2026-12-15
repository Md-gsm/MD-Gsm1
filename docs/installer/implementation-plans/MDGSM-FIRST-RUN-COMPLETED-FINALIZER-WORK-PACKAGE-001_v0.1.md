# Platform Completed Finalizer — Work Package B v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #222  
**Dependency:** Work Package A / PR #223 and Section 6 durable lifecycle implementation  
**Status:** PREPARED — finalizer implementation and tests remain outstanding

## Objective

Add exactly one Platform-owned use case that commits the immutable terminal Completed transition after authoritative readiness evidence has passed.

## Required behavior

1. Load the latest durable Section 6 lifecycle state.
2. Require the exact InstallationId + SetupOperationId, a supported schema, the expected current Version, no PendingStep, no OutcomeUnknown and no unresolved RecoveryRequired.
3. Obtain a fresh PR A readiness result and validate it against the current lifecycle Version and exact operation identity. A prior/cached readiness result cannot authorize a later write.
4. Verify the three owner receipts remain in order and each cross-module identifier/fingerprint/contract version still matches.
5. Produce the Platform-owned terminal Completed receipt using server UTC time. It must reference the exact operation and immutable verified owner evidence without copying secret material.
6. Commit with one expected-Version compare-and-swap through the shared durable store.
7. Read the resulting state and terminal receipt back from the durable store; revalidate final Version, CompletedAtUtc, all owner receipts and absence of pending/recovery markers.
8. Return completion success only after read-back succeeds.

## Idempotency and concurrency

- A repeated finalization request after valid Completed returns the exact existing terminal receipt/result.
- Competing writers cannot create two Completed receipts or overwrite a later Version.
- A stale state or changed evidence blocks. A lost acknowledgement is reconciled by reading the same SetupOperationId and exact terminal receipt.
- A conflicting terminal receipt is an integrity failure; never overwrite it.
- Completed cannot be demoted, cleared, recreated or reset by normal application/installer repair.

## Separation from authentication

Completed only means setup is durably complete. It does not create an IdentityAccess session, access token, login state or Dashboard authorization. PR C/D handle the post-completion user route independently.

## Tests

- All three valid owner receipts and matching resource IDs with no pending marker can finalize.
- Missing/invalid/stale owner, Organization assignment or FiscalPeriod evidence blocks.
- Pending/OutcomeUnknown/RecoveryRequired blocks.
- Stale expected Version and concurrent finalizers cannot double-commit.
- Exact finalization replay returns the same terminal result.
- Unknown commit acknowledgement recovers by authoritative same-operation terminal read.
- Corrupt or mismatched terminal read-back fails closed.
- Completed survives process/service restart and installer repair/update.
- Finalizer creates no module resource, business record or authenticated session.

## Dependencies and exclusions

Depends on PR #223 plus the Section 6 durable lifecycle store and coordinator. No second persistence store, owner-module write, SQL/DDL, migration, role/grant, Login UI, auto-login, Dashboard route, Runtime, G1, LAN or production Go-Live.

## Exit criteria

Exact-head unit, file-store concurrency/recovery and end-to-end integration proofs pass; independent security/architecture review and separate Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE B v0.1**
