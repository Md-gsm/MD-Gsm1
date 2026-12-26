# Migration registry backup provenance

- Archive path: docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261226T114200Z_PRE-0051-COA-ACTIVATE-ALL-81.txt
- Timestamp: 2026-12-26T11:42:00Z
- Source branch: main
- Source commit: 8f4be943f61f3a8a0941b875dde34df2d8d83992
- Source registry blob: e57436764fc9db159511e057c45a1d72ce3d6cec
- Source path: docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md
- Reason: Preserve the complete mainline migration registry, including the merged Migration 0050 reservation, immediately before adding Migration 0051 for the Product Owner direction to activate lifecycle status on all 81 usable COA accounts.
- Preservation: Complete mainline source file copied byte-for-byte; no intentional edits.
- Scope: Reservation only for Accounting-owned versioned lifecycle-status promotion of all 81 usable account definitions to ACTIVE with immutable prior versions and owner-decision lineage. Prohibited identifier 110809 remains excluded. Canonical attributes, posting eligibility, postable/direct-posting flags, existing usage restrictions, Journal, Opening Balance, runtime grants, production apply and Go-Live are excluded.
- Integrity: The archive is a verbatim copy of the source registry; SHA-256 is recorded in SHA256SUMS.txt.
