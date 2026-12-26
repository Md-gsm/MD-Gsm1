# Migration registry backup provenance

- Archive path: docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261226T143642+0330_PRE-0050-ACCOUNTING-OPENING-BALANCES.txt
- Timestamp: 2026-12-26T14:36:42+03:30
- Source branch: main
- Source commit: 594ba2bdbd76082289579cc261a0e245af7cc937
- Source path: docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md
- Reason: preserve the complete registry immediately before the WG-0 reservation of Accounting Migration 0050 for opening-balance journal persistence.
- Preservation: complete pre-change registry copied byte-for-byte; no intentional edits.
- Scope: reservation only for Accounting-owned opening-balance account eligibility, balanced journal/document persistence, independent immutable receipt, correction/reversal linkage, History and source-local Outbox. No SQL/DDL or production database apply is authorized by this reservation.
