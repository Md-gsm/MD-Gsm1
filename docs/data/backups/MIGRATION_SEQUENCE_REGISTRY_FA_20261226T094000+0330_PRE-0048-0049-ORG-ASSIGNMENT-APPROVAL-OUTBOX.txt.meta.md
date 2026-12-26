# Migration registry backup provenance

- Archive path: `docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261226T094000+0330_PRE-0048-0049-ORG-ASSIGNMENT-APPROVAL-OUTBOX.txt`
- Timestamp: 2026-12-26T09:40:00+03:30
- Source branch: `main`
- Source commit: `78ffba876eec3e5de91aa3f345f93ff4296aea1d`
- Source path: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- Reason: preserve the complete untouched Migration Sequence Registry before registering Organization assignment authorization and approval/Outbox reservations 0048 and 0049.
- Preservation: complete pre-change registry copied byte-for-byte; no intentional edits.
- Scope: WG-0 reservation PR for 0048 (IdentityAccess Organization-assignment permission catalog keys) and 0049 (Organization account-assignment approvals and source-local AuditIntent/Outbox); no SQL/DDL or production database apply.
