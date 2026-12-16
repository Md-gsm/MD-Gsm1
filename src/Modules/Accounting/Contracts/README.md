# Accounting Contracts

This is the versioned public contract boundary for the Accounting module.
Consumers must use published contracts only; they must not reference Accounting
Domain, Application, or Infrastructure internals.

Current contract version: 1.0.

The first-run contract is `IInitialFiscalPeriodBootstrapService`, which accepts only the immutable Organization-owned `OrganizationCreated` receipt from `MDGsm.Organization.Contracts` plus the selected Jalali year. It publishes the immutable `InitialFiscalPeriodCreated` receipt and distinguishes Created, Replayed, AlreadyInitialized, IdempotencyConflict, RecoveryRequired, Unavailable and InvalidInput outcomes.

The Accounting command consumes Organization data only through the public Organization.Contracts receipt. Accounting persists an opaque OrganizationId reference; it does not write Organization data, reference Organization tables or create a cross-module foreign key. The command's stable identity is the same InstallationId + SetupOperationId, and its v1 fingerprint includes OrganizationId, Jalali year and inclusive Gregorian boundaries.

No Posting command, COA/Journal persistence or public posting endpoint is introduced by this first-run contract slice.
