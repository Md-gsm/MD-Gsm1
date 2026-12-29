# Registry backup metadata

- Captured at: 2026-12-29 15:00:00 UTC
- Source: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Source branch: `accounting/manual-journal-canonical-guard-0059-20261229`
- Purpose: Preserve the exact registry before recording Migration 0059 as `AUTHORIZED_IN_PR`.
- Change boundary: Append only Migration 0059 row and authorization/implementation note. Existing Migration 0057 and 0058 rows and SQL digests remain unchanged.
- Dependent implementation: `database/migrations/0059_accounting_manual_journal_canonical_evidence_guards.sql`
- No production apply, Runtime privilege widening, account ALLOW seeding, Posting Release or Go-Live is authorized by this backup or reservation.
