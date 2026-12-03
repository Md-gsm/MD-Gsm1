# Organization PostgreSQL Persistence Adapters — Implementation Record

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-POSTGRES-ADAPTERS-IMPLEMENTATION-001 |
| Version / Date | 0.2 / 2026-12-03 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | \`security/o20-o21-final-closure\` |
| Scope | Ordered implementation phases 1–4: shared UoW, History, Legal Hold, Retention |
| Governing physical schema | Migration 0018 — \`database/migrations/0018_organization_history_legal_hold_retention.sql\` |
| Governing SQL boundary | PR #92 SQL Authorization Boundary v1.2 |
| Status | SOURCE IMPLEMENTATION AND LINUX/WINDOWS POSTGRESQL 18 DISPOSABLE INTEGRATION VERIFIED ON CURRENT PR #92 HEAD; HOST RUNTIME AND INDEPENDENT ACCEPTANCE OPEN |

## 1. Scope and implementation result

This record documents four source-level deliverables in the existing Organization module. It does not create another migration, change the physical schema or activate a host.

1. \`PostgresOrganizationUnitOfWork\` owns one open Npgsql connection and one READ COMMITTED transaction. \`IPostgresOrganizationTransaction\` exposes the same connection/transaction pair to infrastructure participants. Nested use is rejected. Commit outcomes are never silently retried; unknown outcomes must be reconciled by idempotency.
2. \`PostgresOrganizationHistoryStore\` implements both history ports. Header and typed before/after rows are appended in the caller's transaction. Resource/version uniqueness and resource/idempotency uniqueness remain enforced by Migration 0018. Exact replay is accepted only when the complete canonical record fingerprint matches. The Reader uses deterministic descending version/event ordering and bounded page sizes.
3. \`PostgresOrganizationLegalHoldStore\` implements case repository, resource query, idempotency, coverage reader and fail-closed evaluation ports. Snapshot updates and immutable decisions are persisted atomically in the supplied transaction. Domain rehydration validates the complete contiguous decision chain, participant separation, initial request evidence and final snapshot state. A per-resource transaction advisory lock serializes Hold transitions and evaluation within this adapter boundary.
4. \`PostgresOrganizationRetentionEvidenceReader\` reads the latest exact-resource classification and trigger evidence in one SQL statement on the supplied transaction. It validates schedule authority status, classification rows, schedule-rule compatibility and exact trigger/classification binding. It does not create classifications or schedules.

## 2. Transaction and failure semantics

All mutating History and Legal Hold methods require a live \`IPostgresOrganizationTransaction\`; they do not open, commit or dispose a second transaction. Failure is propagated to the caller so the owning use case can roll back all writes. History rows and Legal Hold decisions remain append-only. Idempotency payload mismatch is a conflict, not a successful replay.

Legal Hold absence or incomplete coverage cannot become authoritative Clear. The current policy requires the complete seven-surface bitmask and a non-empty policy version. The reader does not claim that external replicas, backups, exports or immutable evidence were actually inspected; that evidence must be supplied by the accepted source/authority.

Retention evidence is evidence-only. Missing classification remains Unclassified; internal baseline schedules cannot set legal classification confirmed; invalid rules or evidence bindings fail closed. No disposal, purge, deletion, masking, anonymization or key-destruction path is introduced. \`CanDispose\` remains false.

## 3. Registration boundary

\`OrganizationPostgresPersistenceRegistration.AddOrganizationPostgresPersistence\` provides composition registration for tests or a future authorized composition root. This PR does not call it from API, Desktop or Worker hosts. No Organization runtime permission, role/grant, production principal, credential or production connection is created or activated.

## 4. Verification

The integration test class \`PostgresOrganizationAdaptersIntegrationTests\` is categorized as Integration and refuses to run unless the current database carries the \`MDGSM_DISPOSABLE_TEST_DB\` marker and Migration 0018 tables exist. It covers:

- History rollback, commit, Reader round-trip, exact replay and changed-payload conflict;
- Legal Hold snapshot/decision round-trip, versioned transition, idempotency and protective evaluation;
- retention classification/trigger round-trip and the rule that an internal baseline cannot confirm legal classification.

The Linux PostgreSQL 18 job runs the class through its existing Integration filter. The Windows PostgreSQL 18 migration script invokes the same tests against its uniquely named disposable database. These results must be inspected on the exact final commit; prior SHA results do not transfer.

## 5. Explicit exclusions and outstanding gates

- No production DDL/migration apply, role, LOGIN, membership, grant, secret, API/Worker host registration, G1, Runtime or Go-Live is authorized by this implementation.
- No source Outbox or AuditSecurity ACK/ledger is created by these adapters.
- Legal authority competence, final record classification, coverage across external evidence surfaces, Platform-wide lock order and production operational acceptance remain independent gates.
- Migration 0018's authorized scope is unchanged. Reserved Migration 0019/0020 and other slots are not reused.
- PR #92 remains Draft until exact-head CI, source checksum validation and required independent review/Owner readiness are complete.

**END — Organization PostgreSQL Adapters Implementation Record v0.1**


---

## Exact-head verification update — 2026-12-03

The prior “CI and review pending” status is superseded by completed exact-head evidence. This is disposable verification only.

- Exact source/test HEAD: `955138787b7acb0c6a9b16c59acb6381ca2c11cd`; Linux PostgreSQL 18 job `143739384439` and Windows job `143739384669`: SUCCESS.
- Windows application-owned migrator applied 14 registered migrations including 0018 on first execution and applied 0 on repeat; backup/restore and restored Migration 0018 schema/evidence-guard checks passed.
- Both platforms passed atomic commit, rollback on participant failure, caller-transaction reuse, History append/read/replay, idempotency conflict, Legal Hold decision-chain/idempotency/concurrency, exact-resource Retention evidence and fail-closed cases.
- Persons Module Gates 13/13, CodeQL, Project Charter Owner Gate and Windows Installer + API Integration all SUCCESS.
- Adapters remain unregistered in API Host. No production migration apply, grants, Runtime, Hold activation/release, disposal or Go-Live is authorized.

**Disposition:** bounded implementation and Linux/Windows PostgreSQL 18 disposable verification are complete on `955138787b7acb0c6a9b16c59acb6381ca2c11cd`; production composition, separate schema/Outbox contracts, legal evidence and independent final-SHA review remain open.

**Version control:** the full predecessor is preserved in the timestamped `backups/` archive. This is a status-report successor only and does not expand any owner decision, migration reservation, SQL authorization, Runtime permission or release gate.
