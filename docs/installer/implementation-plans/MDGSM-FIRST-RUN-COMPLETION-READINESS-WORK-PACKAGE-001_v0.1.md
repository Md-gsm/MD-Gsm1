# First-Run Completion Readiness Verifier — Work Package A v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #222  
**Dependencies:** Section 6 PRs #217–#221; Organization and Accounting authoritative receipt implementations  
**Status:** PREPARED — verifier implementation and proof remain outstanding

## Objective

Provide one read-only Platform use case that proves the initial Owner, Organization resources/assignments and FiscalPeriod are durably correct before a Completed transition is even offered.

## Required owner evidence

### IdentityAccess

- Read the immutable Product Owner installation binding for the exact InstallationId.
- Read its authoritative AccountId and OwnerBound receipt for the exact SetupOperationId.
- Verify the account exists and is enabled/eligible under IdentityAccess lifecycle rules; disabled, locked or unavailable evidence is not ready.
- Verify no conflicting second binding or re-enrollment exists.
- Do not infer Owner authority from username, email, role name or a Platform projection.

### Organization

Read the Organization-owned OrganizationCreated receipt and authoritative resources:

- One Organization root and one shop OrganizationUnit.
- Exactly one accepted ACTIVE system Branch for the first-run operation.
- Exactly one accepted logical default Warehouse under that Branch.
- The accepted initial Owner Branch and Warehouse assignments exist and are active.
- Receipt OrganizationId, OrganizationUnitId, BranchId, WarehouseId, OwnerAccountId, AccountBranchAssignmentId and AccountWarehouseAssignmentId all match the owner reads.
- OwnerAccountId and each assignment subject equal the IdentityAccess AccountId.
- No duplicate/conflicting initial resources or assignments exist for the installation/operation.

Use Organization-owned typed contracts for state semantics. Do not invent status strings or issue any Organization write from Platform. If the owner-side contract cannot expose one of these facts authoritatively, the result must be blocked and the Organization contract resolved first.

### Accounting

Read the Accounting-owned InitialFiscalPeriodCreated receipt and persisted FiscalPeriod:

- Exact FiscalPeriodId and matching InstallationId + SetupOperationId.
- Persisted StartsOn/EndsOn match the inclusive Gregorian boundaries derived from the exact selected Jalali year.
- Initial state/version match the Accounting-owned contract (currently initial Open/version 1 in the Accounting chain).
- No conflicting or duplicate initial period/receipt exists.
- The persisted period has not been mutated between receipt creation and verification.

Accounting owns period state and date interpretation. Platform reads only; it must not write Accounting tables or repair a missing period.

## Cross-module evidence

- Exact order: OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated.
- Exactly one authoritative owner receipt per stage, all sharing InstallationId + SetupOperationId.
- Receipt owner, step/contract version, ID, fingerprint and UTC commit timestamp match the Section 6 projection.
- Organization OwnerAccountId and assignment subject match the IdentityAccess AccountId.
- Accounting FiscalPeriodId matches the Platform projection and receipt.
- No PendingStep, OutcomeUnknown or unresolved RecoveryRequired state.

## Verifier contract

Expose a typed read-only readiness result with:
- Ready / NotReady classification;
- bounded, non-secret reason codes;
- exact InstallationId + SetupOperationId + observed lifecycle Version;
- opaque owner receipt/resource references needed by the finalizer.

The result is evidence, not an authorization token that can outlive its Version. The finalizer must re-check the Version and evidence before committing Completed.

No UI, file writes, module writes, synthetic receipts or terminal state transition belong in this PR.

## Test matrix

- Exact valid owner/resource/period evidence yields Ready.
- Owner binding absent, disabled, locked, conflicting or unavailable blocks.
- Organization root/unit/Branch/Warehouse absent/duplicate/inactive blocks.
- Branch/Warehouse assignment absent, inactive, wrong subject or wrong resource blocks.
- Organization OwnerAccountId mismatch against AccountId blocks.
- FiscalPeriod missing, changed ID, changed dates, wrong initial state/version or duplicate receipt blocks.
- Shared InstallationId/SetupOperationId, receipt owner/stage/fingerprint/contract-version mismatch blocks.
- Stale projection, pending marker, unknown outcome, corrupt/unavailable module reader blocks.
- Read-only verifier leaves all module and Platform state unchanged.

## Dependencies and exclusions

Depends on the accepted Section 6 lifecycle and owner receipt readers. The Accounting chain #213–#216 and Organization physical receipt delivery remain independent module gates; this package grants no SQL authorization.

No Completed write, Wizard close, Login UI, Dashboard route, SQL/DDL, migration, cross-module write, new business record, extra Wizard input, Runtime, G1, LAN or production Go-Live.

## Exit criteria

Exact-head unit/integration and PostgreSQL 18 disposable evidence pass; independent Organization/Accounting/IdentityAccess/security review and separate Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE A v0.1**
