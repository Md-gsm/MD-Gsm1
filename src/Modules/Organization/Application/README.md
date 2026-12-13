# Organization Application contracts

This project defines the application boundary for the Organization module without creating a production consumer before its independent G1 authorization.

- Application depends on Organization Domain only; it does not depend on API, Desktop, PostgreSQL, or IdentityAccess implementations.
- Requests carry a server-derived opaque account actor, correlation ID, UTC request timestamp, and optional expected-version/idempotency metadata.
- `OrganizationPermissionCode` accepts only an already-canonical lowercase ASCII key shape. It does not trim, case-fold, register, grant or infer permissions; IdentityAccess remains the authority for exact-key recognition and authorization.
- Repository ports persist Organization-owned aggregates only. Account and Party references remain opaque; Organization does not own those records.
- Unit-of-work and transaction ports remain contracts. The Platform-wide lock order, lease/revocation linearization, cross-module Unit of Work and production transaction participant remain gated.
- History uses immutable, versioned transition records. The append port requires the same local transaction as the aggregate change and audit intent; the reader has no mutation operations. A durable PostgreSQL adapter is not included because the Organization physical schema and Migration are not yet authorized.
- Legal Hold evaluation remains an owner-controlled Application port. The retention service now loads Organization-owned classification/trigger evidence and Legal Hold state through their respective ports in the same caller transaction before invoking the Domain evaluator. Missing evidence remains Unclassified; resource mismatch returns a typed unavailable result; storage failures propagate and abort the protected operation.
- Retention expiry produces human/legal review eligibility only and never authorizes deletion. The persistence reader and Legal Hold/history PostgreSQL adapters remain unimplemented until the exact schema, authority, permission and Migration gates in the PR #92 SQL boundary are accepted.
- Approval policy remains a separate ordered step. No API route, production DDL, migration, production identity, permission key, role grant or G1 activation is introduced here.


## First-run Organization command and receipt — application contract only

The Organization command accepts only the normalized shop name and trusted server-side InstallationId + SetupOperationId. It does not accept an Owner AccountId, Branch/Warehouse ID, system code, status, assignment, or permission result from Wizard/client input.

The Organization-owned transaction must resolve the Owner AccountId from the read-only IdentityAccess `BootstrapOwnerBindingDecision` on that same transaction and independently apply the dedicated pre-login evaluator contract. The verified Owner AccountId is supplied only to the server-side canonical fingerprint/matching functions; this contract does not itself verify the binding proof or authorize a write.

The canonical fingerprint includes the normalized shop name, InstallationId, SetupOperationId, step/contract version, fixed `SHOP`, `MAIN` and `DEFAULT` codes and labels, the exact `BOOTSTRAP_ONLY` permission key/mode, `PRODUCT_OWNER_DIRECT` assignment attribution mode, and the verified Owner AccountId. The latter must come from IdentityAccess' successful binding decision, never client input.

A successful OrganizationCreated receipt carries the Organization, OrganizationUnit, Branch and Warehouse IDs, verified Owner AccountId, and the distinct `AccountBranchAssignmentId` and `AccountWarehouseAssignmentId`. Both assignments must be created with those masters and receipt in the same Organization-owned transaction; a receipt without either assignment identity is invalid.

`PRODUCT_OWNER_DIRECT` is only Organization assignment approval/audit attribution. It is not an IdentityAccess role or grant. The permission remains `BOOTSTRAP_ONLY`; normal Session/Role/DB permission paths continue to hard-deny it. The positive evaluator, consuming handler, persistence, SQL/DDL, Migration 0029 reservation/application, API/Host wiring and Runtime are not introduced here.

## Installation-wide first-run receipt reconciliation

The authoritative Organization receipt lookup is scoped by `InstallationId` only and returns zero or one committed receipt. It must not be filtered by the current `SetupOperationId`: the receipt is unique to the installation, and a different operation is precisely the evidence that the installation was already initialized. The PostgreSQL-owned receipt is authoritative; a local Journal entry is never a substitute.

The v2 receipt carries the Organization, shop OrganizationUnit, main Branch and default Warehouse IDs, verified `OwnerAccountId`, both distinct initial assignments (`AccountBranchAssignmentId` and `AccountWarehouseAssignmentId`), explicit `StepCode`, positive `ContractVersion`, canonical payload fingerprint and UTC commit timestamp. Historical positive versions and non-empty historical step codes remain readable so reconciliation can classify them rather than treating an old receipt as a new success.

After restart, retry or an unknown commit:

- Exact `InstallationId` + `SetupOperationId` + `StepCode=OrganizationCreated` + current `ContractVersion` + verified Owner + canonical v2 fingerprint is `Replayed`. Only this exact receipt may advance the current Wizard step.
- The same `InstallationId` and `SetupOperationId` with a changed payload, verified Owner, step or contract version is `IdempotencyConflict`. The authoritative prior receipt is exposed only as `ExistingReceipt`; it cannot advance the Wizard.
- The same `InstallationId` with a different `SetupOperationId` is `AlreadyInitialized`. Its receipt is evidence only and cannot complete the new operation.
- A receipt for another `InstallationId` is rejected as a fail-closed lookup inconsistency.
- If no committed receipt is found, the caller may proceed with the exact command and stable operation identity. If commit state is ambiguous or the store is unavailable, return `RecoveryRequired` or `Unavailable` without fabricating a receipt.

`ReconcileCommittedReceipt` is the only path for classifying existing-receipt outcomes. The generic `Failure` factory is reserved for `RecoveryRequired` and `Unavailable`; callers cannot fabricate `AlreadyInitialized` or `IdempotencyConflict` without the authoritative receipt. `CanAdvanceWizard` is true only for `Created` or exact `Replayed` results carrying the current command's matching receipt.

These remain Application contracts and tests only. No handler, repository, SQL, durable receipt table, migration reservation, API route, Host wiring or Wizard integration is introduced here.
