# Migration registry pre-change snapshot metadata

- Snapshot: `docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261215T055926Z_PRE-0009-FISCAL-PERIOD-IMPLEMENTATION.txt`
- Captured: 2026-12-15T05:59:26.952Z
- Source: `main` at the pre-change registry content used by this implementation branch.
- Source Git blob: `fab3c73b141d6cd90dd83c664eb88e30bb1d81c9`
- Snapshot SHA-256: `45f1730c737056531b5faa6e97897d2e7054f232cb428a436ba70d2c33bbb414`
- Purpose: preserve the complete untouched WG-0 migration registry before updating Migration 0009 from a reserved slot to an owner-authorized implementation-in-PR.
- Reason: Product Owner explicitly authorized SQL/DDL on 2026-12-15, restricted to the initial Accounting FiscalPeriod and its immutable `InitialFiscalPeriodCreated` receipt. The previous Migration 0009 reservation text described a broader Accounting core; the implementation is deliberately narrowed to only two tables.
- Preserved content: the entire registry file, byte-for-byte, before this change. Do not edit this snapshot.
- Follow-up implementation: branch `accounting/0009-initial-fiscal-period-sql-20261215`; Migration path `database/migrations/0009_accounting_core.sql`.
- Exclusions: no COA, Journal, Posting, Tax, Outbox, external-module FK, role, grant, credential, Runtime, G1, release, production apply or Go-Live.
