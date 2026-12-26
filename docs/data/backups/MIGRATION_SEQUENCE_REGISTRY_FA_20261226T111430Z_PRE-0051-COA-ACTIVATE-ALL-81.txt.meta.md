# Migration registry backup provenance

- Archive path: docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261226T111430Z_PRE-0051-COA-ACTIVATE-ALL-81.txt
- Timestamp: 2026-12-26T11:14:30Z
- Source branch: wg0/accounting-opening-balances-0050-reservation-20261226
- Source commit: c036309a5ae7184c82214a526b596c70aae972ac
- Source registry blob: 3808b8bda6ca76a38e0fd1c0e7497083dcdb8b4a
- Source path: docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md
- Reason: Preserve the complete registry, including the stacked Migration 0050 reservation, immediately before reserving Migration 0051 for the new Product Owner directive to activate lifecycle status on all 81 registered COA accounts.
- Preservation: Complete source file copied byte-for-byte; no intentional edits.
- Scope: Reservation only for Accounting-owned versioned lifecycle-status promotion of all 81 usable account definitions to ACTIVE with immutable prior versions and owner-decision lineage. Prohibited identifier 110809 remains excluded. Canonical attributes, posting eligibility, postable/direct-posting flags, existing usage restrictions, Journal, Opening Balance, runtime grants, production apply and Go-Live are excluded.
- Integrity: The archive is a verbatim copy; SHA-256 will be registered after exact repository-byte verification in CI.
