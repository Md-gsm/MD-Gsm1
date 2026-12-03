# O20 Database Privilege Audit — O21 Worker Boundary Proof

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O20-DB-PRIVILEGE-AUDIT-001 |
| Version / Date | 2.4 / 2026-12-03 |
| Supersedes | v2.2 |
| Status | CURRENT PR #92 HEAD 9551387... CI PASS; O-20 CATALOG / RUNTIME MAPPING / SUPPORT / EMERGENCY / OUTBOX WORKER DISPOSABLE PROOFS PASS; PRODUCTION IDENTITIES / GRANTS / CREDENTIALS NOT PROVISIONED; O-20 OPEN |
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



## 11. Current exact-head O20-G and disposable proof evidence — 2026-11-30 (v2.3)

## Current exact-head snapshot — 2026-11-30

- Capture time: 2026-11-30 15:15:54Z.
- PR #92 state: OPEN / DRAFT / UNMERGED; branch `security/o20-o21-final-closure`; base `main`.
- Exact PR head: `b323b017413c601635c54f5a13c61768a862593b`; parent: `f61531a26326eeb924735eecbb428d40a5926452`.
- Current `main`: `70aa2549dacaf7f665aa683646c9ad6c376f080`.
- Main convergence commit already in PR #92 ancestry: `801eb031296907948c487998fede2aa636d24757` (the non-destructive two-parent convergence recorded in the preceding section).
- Compare against current `main`: 651 commits ahead / 0 behind. GitHub reports `mergeable=true`, `mergeable_state=blocked`.
- Independent review submissions: 0. The PR remains Draft and must not be merged on the basis of CI alone.
- Exact-head PR checks on `b323b017413c601635c54f5a13c61768a862593b`: **17/17 SUCCESS**, zero failed and zero pending. The 17 checks comprise the 13 Persons Module Gates jobs plus CodeQL, Project Charter Owner Gate and Windows Installer + API Service Integration.
- Workflow runs: Persons Module Gates `46443006150`; CodeQL `46443005551`; Project Charter Owner Gate `46443005611`; Windows Installer + API Service Integration `46443005546`.
- The earlier `f15ab5e` source/test head had a separate 18/18 successful check snapshot. That historical 18/18 result is not counted as current-head checks; the current exact-head result is the 17/17 above.
- Commit `b323b017413c601635c54f5a13c61768a862593b` corrects SHA256 entries for the O20/O21/Gate D successor documents. Relative to its parent, that commit changes only `SHA256SUMS.txt`; no production source or test code was changed by that manifest correction.
- PR #91: CLOSED / UNMERGED on 2026-11-30; rollback branch retained; no rollback commit reached `main`.

The exact-head CI result is repository verification only. It does not grant production permissions or replace independent Security/Architecture review.

### Exact-head disposable PostgreSQL evidence

The current Persons Module Gates run `46443006150` completed all 13 jobs successfully. Its Linux PostgreSQL job `141933108817` passed the marked-disposable O20-D backup/restore, O20-G catalog inventory, eight Gate D restore PoCs, O20-F, O20-E policy/history/retention/concurrency/approval/Outbox/idempotency/lock-order/UUIDv7, O20 worker least-privilege, O21 Hash Chain, IdentityAccess live-session/linearization/transaction guard, and Accounting AP-03/AP-04 steps. Its Windows PostgreSQL migration job `141933108899` also passed.

Current artifacts:
- O20-G catalog inventory: ID `15391600208`, SHA-256 `781464916c9943c94d2ee6c425be6b6d60c0c598c7cf595aac7c7a43ff4133b6`.
- Gate D restore PoC evidence: ID `15389479944`, SHA-256 `78024aee7c72226ae1dbdb04d0835f9c4c311787d1b34fafff8fbf527ebf38d8`.
- Inventory PostgreSQL harness evidence: ID `15390627087`, SHA-256 `5869568c18aaf4e5234875ac6a8697dfcc60aa79492e8920d28b17a464f8bd0f`.
- Persons CI evidence: ID `15390179514`, SHA-256 `6b51e27873ba789ef3b315e44768eccc5834d8dfd8384294061ab68d8f253ede`.

These artifacts are generated by marked-disposable CI fixtures. They are not a catalog snapshot of the designated production database and do not authorize a production migration, LOGIN, role, grant, credential, service identity or runtime.

The O20-G artifact is a marked-disposable PostgreSQL 18.6 catalog/effective-privilege inventory. It is not the designated production cluster catalog and does not establish a production LOGIN binding, role membership, effective grants, credential lifecycle or production service identity. The dedicated audit-delivery worker remains a disposable least-privilege proof only; worker identity owner ratification, production credential/grant, API ACK and operational controls are not provisioned.

**Disposition:** current-head O20-G/restore/security proofs PASS in disposable CI; O-20 remains OPEN pending production identity and privilege binding, worker owner ratification, actual production catalog acceptance, recovery controls and independent Security/Architecture review. No production role/LOGIN/grant/migration or G1 is authorized.

**END — O-20 database privilege audit v2.3**


---

## Current exact-head evidence — 2026-12-03

- Current PR #92 HEAD: `955138787b7acb0c6a9b16c59acb6381ca2c11cd`; Persons Module Gates `46958367454` (13/13), CodeQL `46958367470`, Project Charter Gate `46958367351`, Windows Installer + API Integration `46958367400`: SUCCESS.
- Linux and Windows PostgreSQL 18 jobs `143739384439` and `143739384669`: SUCCESS; both passed support identity, Emergency Access, runtime LOGIN mapping and Outbox worker least-privilege proof classes.
- Windows O-20-G disposable catalog inventory reported 20 roles, 4 memberships and 323 effective-privilege facts. This is a marked-disposable inventory, not the designated production cluster.
- Worker proof confirms the test capability to read immutable event envelope and update delivery metadata only; no production worker is provisioned. Migration 0018/Organization adapter tests also pass and do not alter production privilege state.

**Remaining:** production runtime session_user/current_user and pool reset binding; O-46 bootstrap and immutable installation Owner Binding; worker owner ratification and independent credential/service/ACL; central API/durable ACK and source-specific Outbox under separate authorization; actual target-cluster catalog attestation and recovery controls; final independent Security/Architecture review.

**Disposition:** O-20 disposable control proofs pass on current exact head; production implementation remains OPEN. No production LOGIN, role, membership, GRANT, credential, service identity or migration apply is created or authorized.

**Version control:** the full predecessor is preserved in the timestamped `backups/` archive. This is a status-report successor only and does not expand any owner decision, migration reservation, SQL authorization, Runtime permission or release gate.
