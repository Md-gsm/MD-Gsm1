# O20 Database Privilege Audit — O21 Worker Boundary Proof

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O20-DB-PRIVILEGE-AUDIT-001 |
| Version / Date | 2.2 / 2026-11-30 |
| Supersedes | v2.1 |
| Status | FRESH f15ab5e DISPOSABLE O20-G CATALOG ARTIFACT UPLOADED; AUDIT DELIVERY WORKER OWNER RATIFICATION OPEN; PRODUCTION ROLE / GRANT / SERVICE NOT PROVISIONED; 18/18 EXACT-HEAD CI PASS; O-20 OPEN |
| Related evidence | O20OutboxWorkerLeastPrivilegePostgresProofTests |

## 1. Accepted baseline

The current five logical O20 identity categories and separate NOLOGIN schema owner remain unchanged. The candidate runtime LOGIN shim remains test-only. Neither this audit nor the new test grants production access.

## 2. Dedicated outbox worker PoC

Added `tests/MDGsm.Domain.Tests/Security/O20OutboxWorkerLeastPrivilegePostgresProofTests.cs`. It creates a disposable PostgreSQL schema with separate immutable event and mutable delivery tables and synthetic identities:
- a LOGIN `outbox_worker` principal;
- a NOLOGIN `mdgsm_outbox_worker` ACL role;
- one SET-only membership, with ADMIN and INHERIT disabled;
- separate synthetic runtime, migration, backup, reporting, emergency and schema-owner roles.

The worker ACL is granted only:
- USAGE on the isolated test schema;
- SELECT on the immutable event envelope table;
- SELECT on the delivery state table;
- column-scoped UPDATE on delivery metadata (state, attempts, lease, claim identity, ACK reference, quarantine reason and update timestamp).

The test proves:
- before SET ROLE, the LOGIN has no schema/object rights;
- after SET ROLE, session_user remains the LOGIN and current_user is the worker ACL role;
- the worker can read the immutable event and update delivery metadata;
- it cannot alter event payload/hash, change delivery event_id, delete either outbox table, read Branch/Warehouse or IdentityAccess credential tables, mutate Branch data, perform DDL, create roles, or SET ROLE to owner/runtime/migration/backup/reporting/emergency identities.

This is a test-only candidate matrix and does not use a live AuditSecurity endpoint, actual canonical durable ACK, HSM/KMS/WORM, production service credential or deployed database. The test's LOGIN and membership are created only in a marked disposable PostgreSQL database and dropped in finally.

## 3. Logical identity decision remains open

This worker design adds a separate logical service identity beyond the current N.6 five-category baseline. It is intentionally not treated as accepted. The Product Owner, Platform/DB owner and Security must approve one of:
- a dedicated background/outbox worker identity with the narrow rights proven in this test (recommended); or
- a formally demonstrated alternative in which runtime and worker capabilities remain non-overlapping without an additional logical identity.

Do not broaden `mdgsm_runtime` or silently treat the application's interactive/runtime credential as the outbox worker.

## 4. Deployment prerequisites

Before provisioning:
- approve logical identity count/name and owner;
- choose independent credential source and rotation/revocation process;
- define connection-pool initialization/reset and prove session_user/current_user;
- inventory actual grants/default privileges/ownership on the target database;
- bind worker to an authenticated AuditSecurity API with durable ACK, retry/quarantine/reconciliation;
- prove the worker cannot read credentials, sessions or business aggregates;
- independent exact-SHA security review.

**Disposition:** dedicated worker least-privilege PoC source added; exact-head CI required; production role, credential, grant, provider and worker remain UNPROVISIONED. O20-C/G and O21 production closure remain OPEN.

**END — MDG-SECURITY-O20-DB-PRIVILEGE-AUDIT-001 v2.0**


## 5. WG-0 worker identity selection and adapter implementation update — 2026-11-24

WG-0 records a technical selection for the previously approved conceptual worker identity `audit-delivery-worker`, with proposed PostgreSQL LOGIN `audit_delivery_worker` and NOLOGIN ACL role `mdgsm_audit_delivery_worker`. This is a sixth logical operational identity in addition to the original five N.6 categories; it does not replace or broaden `mdgsm_runtime`. Owner ratification is required before provisioning. The required sole membership edge is SET-only (`ADMIN FALSE`, `INHERIT FALSE`, `SET TRUE`).

### 5.1 Exact capability boundary

The ACL is intended to grant only source-local Outbox access: SELECT on immutable `audit_outbox_events`, SELECT on `audit_outbox_delivery`, and column-scoped UPDATE on delivery metadata (state, attempts, next-attempt time, lease fields, worker claim, acknowledgement reference, failure/quarantine reason and timestamps). No immutable payload/EventId/digest update, INSERT, DELETE, TRUNCATE, DDL, business aggregate access, IdentityAccess credential/session access, canonical AuditSecurity ledger access, backup/reporting/migration access or role escalation is permitted.

The worker posts to the authenticated AuditSecurity API and records the matching durable receipt. It is not a direct canonical-ledger PostgreSQL writer. The API's database identity remains a separate unresolved Platform design item.

### 5.2 Adapter code now present on PR #92 branch

- `PostgresAuditEventStore`: Npgsql append/read adapter. It initializes a missing stream head with the canonical genesis digest, locks the stream-head row FOR UPDATE, obtains PostgreSQL `clock_timestamp()` in the transaction, checks global EventId idempotency, inserts the immutable event record, advances the head with a sequence compare-and-swap and commits both writes atomically. Read snapshots use Repeatable Read.
- `PostgresAuditEventOutboxStore`: source-schema-scoped adapter. Enqueue uses the caller's open Npgsql connection and transaction; it never begins or commits a second transaction. Immutable event envelope and mutable delivery metadata are stored separately. Worker claims use `FOR UPDATE SKIP LOCKED`, short committed leases and lease tokens; network delivery occurs after the claim transaction commits. ACK/retry/quarantine updates are conditional on the active lease.
- `AuditEventSubmissionCanonicalizer`: Contracts-level v1 canonicalization/digest, tested against the existing Persian Unicode golden vector.
- `AuditEventOutboxDispatcher`: at-least-once delivery, digest verification, bounded exponential retry, permanent rejection quarantine and durable-receipt matching.
- `HttpAuditEventIngestionClient`: HTTP transport adapter; host must supply the authenticated handler/credential (for example platform-managed mTLS). No key or credential is embedded.
- PostgreSQL disposable integration test and dispatcher/contract unit tests have been added. Their exact-head status is pending CI until a successful run reports them.

### 5.3 Deployment boundary

The adapters do not create schema, SQL, roles, membership, grants, credential, API route or a Worker host. Migration 0011 is reserved for the central canonical AuditSecurity ledger only; its SQL is not authorized or present. Each source module owns its own local Outbox tables and must reserve/implement its own migration after its module-specific G1 and owner gates. No production credential or PostgreSQL principal is provisioned.

The pre-existing disposable worker ACL proof remains test-only evidence. It does not prove that the real deployed worker's grants, pool identity, certificate, API endpoint or operational lifecycle have passed acceptance.

**Disposition:** WG-0 identity naming selection and adapter source implementation are recorded/added; owner ratification and CI evidence are required before production role/credential/grant, source-module Outbox adoption, authenticated deployed API, AuditSecurity service DB identity, Platform key custody, WORM anchor and independent exact-SHA review remain OPEN. O20/O21 are not closed.


## 7. Current-main O20-G catalog evidence reconciliation — 2026-11-30

Current main retained MDG-SECURITY-O20-DB-PRIVILEGE-AUDIT-001 v1.7 (2026-11-25) as its catalog-evidence successor. That document records a PostgreSQL 18.6 (server_version_num=180006) historical catalog inventory with 20 roles, 4 membership edges, 5 schemas, 522 relations, 35 column ACL entries, 3,414 routines, 665 types, 1 extension, 4 languages, 0 default ACL entries, 2 tablespaces, 24 ownership dependencies and 227 effective-privilege records. Its evidence JSON digest is 278a2fb1e7e5fbd55cd594f1afdd97c37a2f3e00fc71a788e8bc73c28b17b50f.

That catalog snapshot is historical, not a current O20-G acceptance for the reconciled schema. Persons migrations 0012–0016 and subsequent source changes must be included in a fresh marked-disposable PostgreSQL 18 catalog inventory. No O20-G pass is claimed from the old artifact. The current-main v1.7 catalog document remains preserved in the repository as the canonical historical evidence record.

## 8. Runtime LOGIN shim and worker identity — separate test-only boundaries

The earlier PR #92 branch-side runtime LOGIN-shim experiment remains a bounded disposable proposal: synthetic runtime_app_<suffix> LOGIN to mdgsm_runtime_<suffix> NOLOGIN ACL role with a single SET-only membership, no default privileges before SET ROLE, and separate observed session_user / current_user. It does not select or authorize production connection-pool binding, LOGIN, secret rotation, credentials or grants.

The O21 outbound worker is a distinct concern. WG-0 technically selected audit-delivery-worker, proposed LOGIN audit_delivery_worker and NOLOGIN ACL role mdgsm_audit_delivery_worker; owner ratification is still required. This is a proposed sixth operational logical identity, not a renaming or broadening of mdgsm_runtime. It remains unprovisioned. The disposable worker ACL proof does not authorize a production role, credential, grant, service or source-module Outbox activation.

## 9. Reconciled exact-head evidence boundary

The PR #92 main-convergence merge commit is 801eb031296907948c487998fede2aa636d24757; current main at merge time was 70aa2549dacaf7f665aa683646c69ad6c376f080. Sixteen exact-head checks were queued/in progress on the merge commit at capture time. The pre-sync PR head's historical CI does not validate the merge commit or later documentation successor. Fresh exact-head CI and independent Security/Architecture review remain required.

Disposition: O20-C/G and the broader O-20 control set remain OPEN. The five logical identity baseline is unchanged; audit worker owner ratification and physical LOGIN binding decisions remain separate. No production role, LOGIN, password, credential, grant, membership, migration execution, Worker service or G1 authorization is created by this document.


 
 ## 10. Fresh exact-head disposable O20-G and proof evidence — 2026-11-30 (v2.2)
 
 The corrected source/test head is `f15ab5e66ef4e09070f0610e48270575e7b0ca35`, following the normal merge of current `main` into the PR #92 workstream. Its Linux PostgreSQL job `46439996189`, job `141922128081`, completed successfully.
 
 The job executed the O20-G complete catalog/effective-privilege inventory step on a marked-disposable PostgreSQL 18.6 database and uploaded artifact `o20-g-catalog-inventory`, ID `15388638698`, 50,062 bytes, digest `sha256:c971dfc0e10da8889a8e45ed4f1e12df9d80f08d29ed1299e17d120684e3fb73`. Gate D restore PoC artifact ID `15388194060` has digest `sha256:0dab6f914ad48613767d097523c4c4326839a9c1985d56da1f44160b5a67c4ea`.
 
 The same Linux PostgreSQL job completed the O20 runtime LOGIN mapping, O20-D restore, O20-F lifecycle, O20-E policy/history/retention/concurrency/approval/Outbox/idempotency/lock-order/UUIDv7 proofs, O20 worker least-privilege, O21 Hash Chain, IdentityAccess live-session/authorization linearization/transaction guard, and Accounting AP-03/AP-04 proof steps. The dedicated Windows PostgreSQL job `141922128295` also passed on this exact head: first application-owned migration run applied 13 migrations under `migration_runner` / `mdgsm_schema_owner`, repeat run applied zero, and Migration 0016 seeded archive parity/immutability test passed.
 
 All 18 exact-head check runs completed successfully with zero failures and zero pending. This includes CodeQL, Project Charter Owner Gate, Foundation Release tests, Persons gates, PostgreSQL migrations on Linux/Windows, and Windows Installer integration. The installer integration separately passed real service install, repair, uninstall and reinstall while preserving the ProgramData DPAPI key.
 
 **Disposition:** fresh marked-disposable O20-G inventory and Linux/Windows CI proofs are present on f15ab5e. The inventory is not a catalog export from the real designated production cluster. Audit-delivery worker owner ratification, production identity/credential/grant, Platform binding, source Outbox adoption, production recovery and independent exact-SHA Security/Architecture review remain OPEN. O-20 remains OPEN; no production role, LOGIN, password, credential, grant, membership, migration execution, Worker service or G1 authorization is created by this evidence.
 
 END — O-20 database privilege audit v2.2

