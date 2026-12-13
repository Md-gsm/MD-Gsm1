# Archive Metadata — IdentityAccess Pre-Login Owner-Bound Authorization Proposal v0.1

| Field | Value |
|---|---|
| Archived file | `docs/identityaccess/MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001_v0.1_ARCHIVE_20261213.md` |
| Original file | `docs/identityaccess/MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001_v0.1.md` |
| Document ID | MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 |
| Archived version | 0.1 |
| Archive date | 2026-12-13 |
| Reason | A source-level review found that the local OwnerBound file is a Platform lifecycle receipt, while IdentityAccess has a database-authoritative Product Owner binding and an append-only bootstrap claim receipt. The existing transaction-scoped permission guard requires a normal validated session, but the initial Owner claim does not create one. The existing binding lookup opens its own connection and is not transaction-scoped. Version 0.2 records a narrower database-authoritative recommendation, a separate local setup-continuation boundary, and explicit permission, transaction and replay decisions. |
| Original SHA-256 | `74b9ac97b8891e10ef2a4e1363b3e0eaccc9b6032ff2a6bcf482d88bc1b9b285` |
| Archive rule | The archived v0.1 body is copied byte-for-byte from the branch before replacement. The successor is a new v0.2 file; the archive is not edited. |

No source implementation, SQL/DDL, migration, permission key/catalog/grant/seed, runtime activation or merge authorization is created by this archive or its successor.
