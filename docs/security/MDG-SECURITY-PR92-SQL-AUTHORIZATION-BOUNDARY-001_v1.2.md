# PR #92 SQL / DDL Authorization Boundary

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001 |
| Version / Date | 1.2 / 2026-12-02 |
| Status | **CURRENT — MIGRATION 0018 SQL AUTHORING AUTHORIZED — DISPOSABLE VERIFICATION PENDING — NO PRODUCTION DDL AUTHORIZED** |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft |
| Branch | `security/o20-o21-final-closure` |
| Supersedes | v1.0 and v1.1 only for the Migration 0018 authorization/status clarified here; v1.1 §9 test-only fixture authorization remains unchanged |
| Authority | Product Owner authorization in PR #92 comment `7340975857`; superseding Organization Physical Design v1.7 §13; canonical Migration Registry |

## 1. Purpose and precedence

This version records the specific Product Owner authorization for Migration 0018 and the implementation boundary that follows it. It supersedes earlier boundary records only to the extent that they described Organization Migration 0018 as unreserved or unauthorized. All restrictions not expressly changed here remain in force, including the narrow test-only fixture authorization in v1.1 §9.

A migration reservation, SQL-authoring authorization, disposable PostgreSQL verification, production DDL authorization, module G1 acceptance and runtime activation are separate decisions. None implies another.

## 2. Migration 0018 — explicitly authorized, tightly bounded

The Product Owner authorized authoring the already-reserved Migration 0018 SQL and executing real disposable PostgreSQL 18 verification. The exact target is:

`database/migrations/0018_organization_history_legal_hold_retention.sql`

Authorized objects are limited to:

1. Organization-owned append-only relationship history and its typed before/after change rows.
2. Resource-scoped Legal Hold case snapshots, immutable versioned decisions, authority-evidence references/digests, resource-scoped idempotency records, and versioned coverage evidence.
3. Versioned Retention schedule metadata/rules, resource-scoped classification evidence/classes, and trusted trigger/time-anchor evidence.
4. Only the local constraints, indexes, transition guards, immutability guards and deferred consistency checks needed for those objects.

The implementation does not seed a retention schedule or statutory duration. Existing internal evaluation baselines are not presented as legal requirements. An internal baseline cannot set `legal_classification_confirmed`; an authority-approved schedule must carry the authority/evidence fields required by the schema.

The migration deliberately uses opaque Account UUID references and does not create cross-schema foreign keys into IdentityAccess or other module-owned data. It does not create Organization master resources assigned to Migration 0019/0020.

### 2.1 Explicit exclusions

The authorization does not include:

- Organization source Outbox or AuditSecurity ACK/ledger objects;
- Branch, Warehouse, Account-Branch assignment or Account-Warehouse assignment master/current-state tables reserved for 0019;
- Organization, OrganizationUnit, Employee, Employment or StorageLocation master tables reserved for 0020;
- Migration 0017 O-46 routines or any other reserved Migration slot;
- new production roles, LOGINs, memberships, role inheritance, grants, credentials or secrets;
- API/Worker host registration, production connection changes or Runtime enablement;
- data disposal, destructive retention execution, legal hold activation/release without competent authority, or Go-Live.

No production database may be migrated or modified under this authorization.

## 3. Required implementation and disposable verification

The Migration 0018 implementation is considered **IMPLEMENTED — DISPOSABLE VERIFICATION PENDING** until the exact PR head passes all of the following:

- the application-owned migration runner discovers the embedded resource, applies version 0018 in order, and records the exact SHA-256;
- a second runner invocation applies zero additional migrations and validates checksum history;
- PostgreSQL 18 Linux and PostgreSQL 18 Windows each execute the dedicated bounded proof against a database carrying the `MDGSM_DISPOSABLE_TEST_DB` marker;
- the proof verifies object count/scope, append-only UPDATE/DELETE/TRUNCATE protection, Legal Hold state/version/decision consistency, maker-checker participant separation, resource-scoped idempotency, retention schedule/classification/trigger integrity, no cross-schema FKs and no PUBLIC schema/table/function privileges;
- Linux and Windows backup/restore preserve Migration 0018 objects, migration history and enforcement triggers;
- exact-head CI and source checksums pass.

The disposable proof must roll back all test records and must not use a production connection, persistent customer data or reusable production credentials.

## 4. Independent review and exact-head acceptance

The independent reviewer `mrdeljoe4` recorded APPROVED on pre-implementation head `2226a7db22a3a0de24d135aacc7f565d7da87ecd`, review `6149657463`, submitted 2026-12-02T11:13:12Z, with the note that the work was approved to that point. That approval is retained as evidence for the design and work existing at that SHA; it is not represented as a review of the subsequently authored Migration 0018 SQL or the new Linux/Windows proof.

After disposable verification passes, the reviewer must review the exact final Migration 0018/schema/test/workflow/checksum head. The Product Owner's separate final acceptance and any later production authorization remain distinct gates.

## 5. Other reserved migrations and role/privilege boundary

| Scope | Decision |
|---|---|
| 0017 — exactly the two O-46 routines | **RESERVED — SQL NOT AUTHORIZED** |
| 0018 — Organization history / Legal Hold / Retention | **SQL AUTHORING AUTHORIZED; DISPOSABLE VERIFICATION PENDING** |
| 0019 — Branch / Warehouse / account assignments | **RESERVED — SQL NOT AUTHORIZED** |
| 0020 — Organization core resources | **RESERVED — SQL NOT AUTHORIZED** |
| 0021–0028 — Platform / AuditSecurity / source-owned modules | **RESERVED — SQL NOT AUTHORIZED** |
| Production LOGIN / role / membership / grant / credential changes | **NOT AUTHORIZED** |
| Production migration apply / DDL | **NOT AUTHORIZED** |
| G1 / Runtime / Go-Live | **NOT GRANTED BY THIS DOCUMENT** |

The migration revokes default PUBLIC function execution on its trigger functions and creates no new grants. Object ownership remains with the effective schema owner used by the application-owned migration runner in a disposable test database; no ownership reassignment or production provisioning is authorized by this document.

## 6. Fail-closed obligations remain

- Legal Hold is protective from request/pending through activation and release-pending; absence, partial coverage, stale evidence or unavailable resolvers must not become an authoritative Clear.
- Only a competent legal/records authority can support legal classification, Hold activation/release and disposal authority. Issue #136 remains the tracking record for that missing external authority and jurisdiction/record-class evidence.
- `CanDispose` remains false. Migration 0018 has no purge/delete worker, retention disposal path or automatic data destruction.
- Organization persistence adapters and host composition are not considered complete merely because the schema exists. They require separate implementation, integration tests, permission binding and owner/Platform/Security gates.

## 7. Current implementation boundary

The SQL file and dedicated PostgreSQL proof have been authored in PR #92. Their execution is pending exact-head CI. Until the Linux and Windows disposable proofs, restore checks, checksum gate and final independent exact-head review all pass:

- Migration 0018 is not `VERIFIED_DISPOSABLE`;
- Organization G1 is not accepted;
- Organization Runtime remains disabled/fail-closed;
- PR #92 remains Draft and unmerged;
- no production DDL or data operation is authorized.

**END — PR #92 SQL / DDL Authorization Boundary v1.2**
