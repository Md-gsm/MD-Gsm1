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

## First-run Organization contracts — proposal only

The first-run Organization slice has a data-only FirstRunOrganizationInput for the shop display name and a CreateFirstRunOrganizationCommand / FirstRunOrganizationReceipt contract. The command carries the trusted InstallationId + SetupOperationId, derives one stable idempotency key from those identifiers, and computes a deterministic versioned SHA-256 payload fingerprint. The receipt contract explicitly stores the step code (OrganizationCreated) and contract version alongside the Organization root, shop OrganizationUnit, Branch and default Warehouse returned after a committed transaction. Receipt matching requires the same InstallationId, SetupOperationId, step code, contract version and canonical payload fingerprint.

These records define the future module boundary only. They do not create a repository, handler, PostgreSQL table, receipt writer, API route or host registration. The current 0020 reservation does not list the durable first-run receipt; WG-0 must formally decide the receipt's migration custody before persistence or SQL work. The initial Owner's Branch/Warehouse assignments are also excluded until the cross-module bootstrap authorization path is accepted. A successful result must carry the exact module-owned receipt; failure, ambiguity, conflict or unavailable state must never fabricate one.

## Installation-wide first-run receipt reconciliation

The authoritative Organization receipt lookup is scoped by `InstallationId`, not by the incoming `SetupOperationId`, because the first-run OrganizationCreated receipt is unique per installation. The durable receipt carries explicit `StepCode=OrganizationCreated` and `ContractVersion`; these are not inferred only from the fingerprint. After restart or an unknown commit:

- If the receipt has the same `InstallationId`, `SetupOperationId` and payload fingerprint, the result is `Replayed`; only this exact receipt may satisfy the current Wizard step.
- If the installation and operation IDs match but the payload fingerprint differs, the result is `IdempotencyConflict` and the existing receipt is exposed only as `ExistingReceipt`.
- If the installation matches but the receipt belongs to a different setup operation, the result is `AlreadyInitialized`; the old receipt remains visible only as `ExistingReceipt`. `CanAdvanceWizard` is false, so it cannot complete the caller's new operation.
- If no committed receipt is found, the caller may proceed with the exact command and stable operation identity. If the commit state cannot be determined or the store is unavailable, return `RecoveryRequired` or `Unavailable` without a fabricated receipt.

`ReadCommittedReceiptAsync` therefore reads by `InstallationId` and returns zero or one authoritative committed receipt. It is not a local Journal read. The local Journal may support diagnostics/recovery coordination but cannot substitute for the PostgreSQL module-owned receipt.

These are Application contracts only. No repository, SQL, durable receipt table, host wiring, or Wizard integration is implied.