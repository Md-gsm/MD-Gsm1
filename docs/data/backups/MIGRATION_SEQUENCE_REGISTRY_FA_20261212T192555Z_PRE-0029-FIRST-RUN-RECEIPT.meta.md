# Migration Registry Backup Metadata

- Timestamp: 2026-12-12T19:25:55.069Z
- Source: `main` at commit `ecf252efdf86293233a6cc1c45fd2271d44a339d`
- Source path: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Backup path: `docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261212T192555Z_PRE-0029-FIRST-RUN-RECEIPT.txt`
- Reason: preserve the complete, untouched canonical migration registry before proposing a dedicated Organization-owned Migration 0029 for the first-run durable OrganizationCreated receipt. Migration 0019 and 0020 reservation scopes remain unchanged.
- Backup file is a byte-for-byte copy of the source registry content returned from the canonical main tree; no edits were made to the backup.
- This proposal does not authorize SQL authoring, DDL, migration apply, production roles/grants, host registration or Runtime.
