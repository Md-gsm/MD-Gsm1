# Migration registry backup provenance

- Archive path: `docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261218T015100+0330_PRE-0031-IDENTITY-OWNER-READER.txt`
- Timestamp: 2026-12-18T01:51:00+03:30
- Source branch: `feat/first-run-module-adapters-and-continuation-20261217`
- Source commit: `799a7e060d333bf91067a66da36ad40133cb17d8`
- Source path: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Reason: preserve the complete untouched Migration Sequence Registry before registering IdentityAccess Migration 0031, the scoped Owner Binding evidence reader required by PR #247.
- Preservation: complete pre-change registry copied without intentional content edits.
- Scope: Migration 0031 reservation/implementation in PR #247; no production database apply or runtime privilege expansion to the underlying O-46 tables.
