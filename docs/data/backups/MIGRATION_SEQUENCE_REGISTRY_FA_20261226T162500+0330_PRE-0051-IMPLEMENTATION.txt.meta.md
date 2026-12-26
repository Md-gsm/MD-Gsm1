# Migration registry backup provenance

- Archive path: docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261226T162500+0330_PRE-0051-IMPLEMENTATION.txt
- Timestamp: 2026-12-26T16:25:00+03:30
- Source branch: main
- Source commit: 7a90feb71b978fe1e9c07e02dd96f75369cc82ba
- Source registry path: docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md
- Source registry blob: e976f8332efafae982f56cbc25d514de9152f02e
- Reason: Preserve the complete mainline migration registry immediately before the authorized SQL implementation of Migration 0051.
- Preservation: Complete registry copied byte-for-byte before changing the Migration 0051 reservation state.
- Scope: Migration 0051 only; append a new immutable lifecycle definition version for all 81 usable COA accounts, preserve canonical attributes and Posting blocks, exclude prohibited identifier 110809.
- Integrity: Archive SHA-256 is recorded in SHA256SUMS.txt.
