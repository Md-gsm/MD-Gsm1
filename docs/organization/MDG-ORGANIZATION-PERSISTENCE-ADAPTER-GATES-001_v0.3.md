# Organization Persistent Adapter Implementation — Ownership and Authorization Gates

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-PERSISTENCE-ADAPTER-GATES-001 |
| Version / Date | 0.3 / 2026-12-03 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft |
| Branch | `security/o20-o21-final-closure` |
| Supersedes | v0.1 only for the test-only Branch/Warehouse scope Resolver and physical-contract scope recorded below |\n| Status | BRANCH / WAREHOUSE SCOPE RESOLVER PROVED AGAINST MARKED DISPOSABLE POSTGRESQL; PRODUCT MIGRATIONS / HOST RUNTIME / HISTORY / LEGAL HOLD / RETENTION ADAPTERS REMAIN BLOCKED |
| Governing authority | Architecture Master v3.0.4; O20-E Data Ownership v0.7; O20-E Records Retention v0.7; PR #92 Scope v1.3; PR #92 SQL Authorization Boundary v1.0 |

## 1. Purpose and disposition

This record separates implementation that can be delivered within the current authorization boundary from database adapters that require additional owner and WG-0 authorization. It is not a request for, or grant of, production database access.

The Application layer now has a resource-scoped retention orchestration path. It reads Organization-owned retention evidence and Legal Hold state through separate owner-facing ports using the same caller transaction, then invokes the deterministic Domain evaluator. The service has no mutation or disposal capability.

A real persistent PostgreSQL adapter for Organization history, Legal Hold and retention evidence is **not authorized to be authored against an assumed schema**. The PR #92 SQL boundary explicitly leaves Organization schema and source-module Outbox Migration unreserved and SQL unauthorized. This record therefore does not claim that durable adapters are complete.

## 2. Binding ownership

| Data | Sole owner | Permitted Organization behavior |
|---|---|---|
| Branch/Warehouse masters, assignments and their lifecycle history | Organization | Persist and query only its own domain facts |
| Retention classification and Organization record trigger evidence | Organization, subject to records/legal authority classification | Read owner-controlled approved evidence; missing evidence remains Unclassified |
| Account, credential, session, role and permission | IdentityAccess | Carry opaque AccountId only; no direct read/write of private identity data |
| Canonical shared AuditEvent / SecurityEvent and durable ACK | AuditSecurity | Emit source-owned audit intent; never create a duplicate canonical ledger |
| External media, replicas, exports, backups and immutable anchors | Their respective Platform / provider owners | Treat as required Hold evidence surfaces; do not claim clear without accepted evidence |

## 3. Application path added

- `IOrganizationRetentionEvidenceReader` supplies approved classification and trusted UTC trigger anchors for one exact Organization resource and the caller's existing transaction.
- `IOrganizationLegalHoldPolicy` evaluates that same resource and transaction.
- `OrganizationRetentionPolicyService` passes the exact resource, evidence, Hold result and server-supplied UTC evaluation instant to the Domain evaluator.
- Missing evidence yields Unclassified; resource mismatch returns `RetentionEvidenceUnavailable`; Active, Pending, Unknown, incomplete or Unavailable Hold results remain blocking.
- Evidence-store and Hold-store failures propagate so the protected caller can abort/rollback; they are never converted into Clear, ReviewRequired or a deletion decision.
- Expired retention produces ReviewRequired only. `CanDispose` remains false and no deletion, purge, masking, anonymization or key-destruction path is introduced.

The Application tests prove same-transaction propagation, exact resource binding, unclassified/mismatched evidence, unavailable Hold precedence, storage-failure propagation and UTC validation. They are unit/contract tests, not proof of durable PostgreSQL persistence.

## 4. Why database adapters remain blocked

The currently checked-in authorities establish all of the following:

1. `MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001 v1.0` says Organization has no assigned Migration number/path; WG-0 reservation and explicit SQL authoring authorization are prerequisites.
2. The canonical Migration registry has no Organization history, Legal Hold, retention-evidence or Organization-local Outbox Migration. Reserved slots 0010, 0011 and 0017 cannot be reused for these objects.
3. `MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 v1.5` still reports module / Platform acceptance and implementation as open. Its IdentityAccess permission mapping and trusted owner-binding composition are not permissions for this adapter to invent.
4. Legal Hold placement/release authority, separation of duties, operational coverage across history/outbox/replicas/exports/backups/external immutable evidence, and release evidence are not yet accepted as production operations.
5. The Organization Audit Event / Outbox contract v0.3 remains a proposal awaiting AuditSecurity / Platform acceptance for event taxonomy, canonicalization, durable ACK, worker identity, replay, quarantine and operations.
6. No approved Organization runtime permission key or role mapping is published. This work adds no `organization.*` key, role, grant, database principal or production identity.

Accordingly, this PR must not create product SQL, EF migrations, schema tables, ad-hoc SQL, production roles/grants, or a PostgreSQL adapter whose target contract has not been accepted. Disposable fixture SQL remains test evidence only and cannot be relabelled as the Organization adapter.

## 5. Retention schedule and legal boundary

The owner-accepted internal baseline in Data Ownership v0.7 §6 and decision packet v0.6 §7.3 is 10 years for the listed commercial/financial evidence, 10 years for sensitive permission/role/ownership changes, 2 years for technical/security logs only when not linked to commercial/financial evidence, and judicial/audit/Legal Hold evidence until formal authorized release.

These are internal policy baselines, not a blanket legal interpretation or automatic classification of Organization Branch/Warehouse/assignment records. The Records Retention v0.7 opening text still says the duration is UNSET, while its later owner-decision section records the 10/10/2 baselines. The authority text must be reconciled in a controlled successor; no adapter may infer a record class or assign a period by analogy. Counsel / records authority must classify the actual operator and records, approve triggers and media treatment, and authorize lawful disposal controls. No automatic disposal is in scope.

## 6. Required proof after gates are granted

Once the owners and WG-0 authorize the exact physical contract and SQL scope, this same PR must add and verify:

1. Append-only PostgreSQL history writer and read-only reader, including actor/subject/approver, resource, aggregate version, canonical changed fields, reason, UTC times, idempotency and correlation metadata.
2. Shared connection/transaction proof: aggregate change, history append and local Organization audit-intent/outbox insert commit or roll back atomically.
3. No history UPDATE/DELETE capability, unique/idempotent append, ordered paging, corruption detection and concurrency behavior.
4. Resource-scoped Legal Hold persistence/evaluation using the accepted authority, versioned policy, full required evidence surfaces and typed unavailable state.
5. Hold-placement versus protected-operation linearization and proof that a future disposal-eligibility decision cannot race past an active or pending Hold.
6. Retention-evidence persistence/read for approved record class, schedule version, approver, approval time, legal applicability and trusted trigger anchors.
7. Exact resource and transaction binding across evidence and Hold reads; mismatches, missing evidence, stale policy, unavailable storage, missing surface or active/pending/unknown Hold fail closed.
8. Linux and Windows PostgreSQL 18 disposable tests against the actual authorized schema and least-privilege roles; migration registry and checksum manifest updated with approved SQL.
9. No physical deletion, purge worker, masking, anonymization, cryptographic erasure or backup pruning until a separately accepted lawful disposal procedure exists.

## 7. Unblocking decisions required

1. Organization / Product Owner / Platform acceptance of the bounded physical schema and transaction contract.
2. WG-0 assignment of exact Migration number, path and contents for Organization history, Legal Hold and any Organization-owned local Outbox; no reuse of 0010, 0011 or 0017.
3. DBA / Platform / Security acceptance of object ownership, append-only enforcement, constraints, indexes, RowScope, transaction/lock ordering and runtime/worker privileges.
4. IdentityAccess owner and Organization concurrence on exact command permission keys and Legal Hold placement/release authority with separation of duties.
5. AuditSecurity acceptance of the Organization event envelope, canonical hash/deduplication contract, durable ACK, delivery and retention/Hold hand-off.
6. Accountable Iran legal/records authority classification of actual Organization record classes, trigger dates, Hold/media scope and lawful disposal controls.

Until these decisions are recorded in their authoritative sources, durable History, Legal Hold and Retention PostgreSQL adapters remain OPEN / BLOCKED. This record does not close O20-E, approve G1, or authorize production activation.

**END — Organization Persistent Adapter Gates v0.1**


## 8. Owner-authorized Branch/Warehouse scope Resolver — disposable proof only

The Product Owner authorized the bounded physical contract in `MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 v1.6` for test-only PostgreSQL proof. The source adapter resolves Branch and Warehouse assignment facts using the caller's exact PostgreSQL transaction and `FOR SHARE`.

The Infrastructure project is referenced by the test project only. It is not registered in API, Desktop, Worker, or any production host. It does not create an effective Permission decision. The caller separately obtains the server-validated IdentityAccess principal, evaluates exact Permission, and applies source-module row predicates before materialization.

## 9. Migration and remaining gates

Migration 0018 remains reserved for history, Legal Hold and Retention evidence. Migration 0019 is a separate WG-0 reservation proposal in PR #140 / Issue #139; product SQL remains unauthorized. No `database/migrations/0019_*.sql` is added.

OrganizationUnit, Employee, Employment, StorageLocation, Outbox, AuditSecurity ACK, global lock order, IdentityAccess owner-binding transaction semantics, production persistence/permissions/grants, Host registration, Runtime, G1 and Go-Live remain OPEN/BLOCKED.

**Disposition:** Branch/SITE and direct Warehouse scope resolution are added as a test-only source-backed PostgreSQL adapter. Production use remains NOT_AUTHORIZED.


---

## Current exact-head implementation reconciliation — 2026-12-03

The predecessor's blocked status is historical. Migration 0018 was reserved, explicitly authorized for bounded SQL authoring, implemented and verified on disposable PostgreSQL 18 Linux and Windows. Durable History, Legal Hold and Retention adapters now exist; API Host composition, production activation and external legal/operational gates remain open.

- HEAD: `955138787b7acb0c6a9b16c59acb6381ca2c11cd`; Persons Module Gates run `46958367454` (13/13), CodeQL `46958367470`, Project Charter Gate `46958367351`, Windows Installer + API Integration `46958367400`: SUCCESS.
- Linux PostgreSQL job `143739384439` and Windows job `143739384669`: SUCCESS. Both passed Organization shared-transaction, History, Hold and Retention integration tests: commit/rollback, History append/read/replay, idempotency conflict, Hold decision-chain/concurrency, resource-bound Retention evidence and fail-closed behavior.
- Windows migrator applied 0018 on first run and applied zero on repeat; backup/restore and restored-schema/evidence-guard checks passed.
- PostgreSQL UoW, History Writer/Reader, Legal Hold Store and Retention Evidence Reader exist. `OrganizationAtomicOperationService` uses one caller transaction for its operation, history, Hold/Retention evaluation and idempotency.
- Persistence registration exists but is not called by API Host. No production API/Worker consumer or Runtime is established.
- Branch/Warehouse resolution remains disposable-only; 0019 and 0020 SQL remain unauthorized. Source Outbox adoption is separate from 0018 and incomplete. Legal/Records authority and record-class evidence remain unresolved; Hold activation/release and disposal remain fail-closed.

**Disposition:** Migration 0018 and durable adapters are implemented and disposable-verified; full production Organization composition is not complete. G1, Runtime, production grants/apply, disposal, merge and Go-Live remain NOT AUTHORIZED.

**Version control:** the full predecessor is preserved in the timestamped `backups/` archive. This is a status-report successor only and does not expand any owner decision, migration reservation, SQL authorization, Runtime permission or release gate.
