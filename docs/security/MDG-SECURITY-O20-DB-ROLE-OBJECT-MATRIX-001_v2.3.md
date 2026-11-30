# O-20 Database Role / Object Matrix — Accepted Bootstrap Capability Addendum

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O20-DB-ROLE-OBJECT-MATRIX-001 |
| Version / Date | 2.3 / 2026-12-01 |
| Supersedes | v2.2 |
| Supersedes | v2.1 |
| Status | INPUT HEAD 7a244be6... HAD 18/18 CHECKS PASS; O-20 IMPLEMENTATION ACCEPTANCE OPEN; NO PRODUCTION ROLE / LOGIN / GRANT PROVISIONED |
| Owner decision | MDG-SECURITY-O46-BOOTSTRAP-DATABASE-PRINCIPAL-DECISION-001 v0.1 |
| Related design | MDG-SECURITY-O46-BOOTSTRAP-DATABASE-PRINCIPAL-DESIGN-001 v0.1 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft / open / unmerged |

## 1. Scope and precedence

This successor records the Product Owner's acceptance of two narrowly scoped, pre-activation PostgreSQL principals for the one-time initial Product Owner claim. It reconciles their classification with the O-20 five-identity model.

The original five N.6 operational categories remain unchanged. WG-0 technical selection on 2026-11-24 proposes a sixth logical operational identity, `audit-delivery-worker`, with PostgreSQL LOGIN `audit_delivery_worker` and NOLOGIN ACL role `mdgsm_audit_delivery_worker`. The accepted bootstrap executor remains a temporary technical capability outside the logical operational set; it is still a real PostgreSQL LOGIN and must be visible in the cluster/database role inventory. The function-owner is a NOLOGIN object/function owner, not an application identity.

This document does not replace the O-20 privilege audit, production deployment procedures, technical module-owner approval, independent review, WG-0 migration reservation or release gates. The v1.7 outbox-worker material remains a test-only candidate and is unaffected by this bootstrap decision.

## 2. Canonical N.6 identities — unchanged

| N.6 logical identity | Database role / state | Accepted purpose |
|---|---|---|
| runtime_app | `mdgsm_runtime` — NOLOGIN ACL role | Ordinary application runtime grants only; no Account INSERT, role/permission writes, DDL or ownership |
| migration_runner | `migration_runner` — LOGIN, NOINHERIT | Explicit migration execution; current exact SET-only membership to `mdgsm_schema_owner` remains unchanged |
| backup_operator | `backup_operator` — not provisioned except approved ephemeral O20-D fixture | Isolated backup/restore under its separate approval |
| reporting_ro | `reporting_ro` — not provisioned | Deny until RowScope/view contract and proof |
| emergency_operator | `emergency_operator` — not provisioned | Deny until O20-F lifecycle and exact capabilities are independently proven |
| audit_delivery_worker | `audit_delivery_worker` LOGIN → `mdgsm_audit_delivery_worker` NOLOGIN | Outbound source-Outbox delivery and receipt/quarantine/retry metadata only; WG-0 selection pending owner ratification; not provisioned |

`mdgsm_schema_owner` remains a separate NOLOGIN object-owner role, not a sixth N.6 application identity. Its current purpose and ownership graph are unchanged by this successor.

## 3. Owner-accepted pre-activation bootstrap principal pair

### 3.1 LOGIN capability — `mdgsm_bootstrap_executor`

| Property | Required state / boundary |
|---|---|
| Classification | One-purpose, pre-activation technical database capability; outside the five N.6 operational identities |
| LOGIN | Yes, only while initial claim setup is pending |
| Privilege attributes | NOINHERIT, NOSUPERUSER, NOCREATEDB, NOCREATEROLE, NOREPLICATION, NOBYPASSRLS |
| Connection limit | 1 concurrent connection |
| Database access | CONNECT only to the designated central application database |
| Role membership | Zero membership edges; no SET ROLE path |
| Object ownership | None |
| Schema access | USAGE only on isolated `identity_bootstrap` schema |
| Routine access | EXECUTE only on the exact versioned initial-owner claim routine |
| Direct table/sequence access | None |
| DDL / role administration / grants | None |
| Secret custody | Credential accessible only to the dedicated Windows Setup Service SID through OS-protected storage |
| Post-claim state | Service erases its local credential, terminates connection and disables setup; trusted deployment/database-owner sets LOGIN to NOLOGIN or drops the role |

The role must not be a member of `mdgsm_runtime`, `migration_runner`, `mdgsm_schema_owner`, `mdgsm_identity_bootstrap_fn_owner` or any other role. It cannot alter or disable itself. The database ACL must prevent CONNECT to every database other than the designated central database, including any effective PUBLIC CONNECT path.

A generated strong secret (SCRAM-SHA-256) or separately reviewed client-certificate authentication is required. The challenge's 30-minute lifetime is not a LOGIN credential TTL; credential lifetime, interrupted-setup resume and cleanup-failure handling remain open design/test items.

### 3.2 NOLOGIN function-owner — `mdgsm_identity_bootstrap_fn_owner`

| Property | Required state / boundary |
|---|---|
| Classification | Isolated SECURITY DEFINER function/schema owner; not an application or operational identity |
| LOGIN | NOLOGIN |
| Privilege attributes | NOSUPERUSER, NOCREATEDB, NOCREATEROLE, NOREPLICATION, NOBYPASSRLS |
| Ownership | Only isolated `identity_bootstrap` schema and exact versioned claim routine(s) |
| Identity/business table ownership | None |
| Direct table privileges | Only exact minimum privileges needed by the approved claim routine |
| Role/permission/session/recovery mutation | None |
| Cross-module data access | None |

The final table/column grants must be derived from the reviewed function source and proven through effective-privilege catalog tests. The proposed minimum operation requires the ability to create the initial Account, immutable Product Owner binding and claim receipt, validate/consume the challenge, and write the required IdentityAccess audit intent. No broad grant is pre-approved.

### 3.3 SECURITY DEFINER ACL requirements

- Function owner is exactly `mdgsm_identity_bootstrap_fn_owner`; neither database owner nor `mdgsm_schema_owner` nor any LOGIN may own the routine.
- Safe pinned search_path contains only trusted schemas and places `pg_temp` last; non-catalog objects are fully qualified.
- No dynamic SQL, generic dispatcher, caller-selected object names, arbitrary SQL, or unbounded JSON input.
- Revoke PUBLIC EXECUTE and verify the effective ACL; set controlled default privileges so future setup routines are not accidentally public.
- Bootstrap executor receives only USAGE on the isolated schema and EXECUTE on the single allowed routine.
- Verify RLS policy behavior, function owner effective privileges and object ownership on PostgreSQL 18.
- The routine's function-definition hash, owner, ACL, default ACL and dependent table/column privileges are captured in the O-20 inventory.

## 4. Deployment and migration boundary — deliberately unresolved

This owner acceptance does **not** approve a membership edge from `migration_runner` to `mdgsm_identity_bootstrap_fn_owner`, or any other change to the existing migration-owner membership graph. It also does not approve a new deployer LOGIN, nor does it authorize routine installation by the Setup Wizard.

A separately authenticated trusted deployment/database-owner boundary must install or replace the routine under the declared function owner, with reviewed DDL provenance, exact owner assignment, immutable function hash, controlled upgrade/rollback and no runtime access. The exact principal and operational sequence are a separate design gate. The existing migration_runner → mdgsm_schema_owner SET-only edge remains the only accepted migration membership edge.

Migration reservation is also separate:
- 0009 remains RESERVED for Accounting and must not be used.
- 0010 remains RESERVED for IdentityAccess; 0011 is RESERVED in PR #92 for the AuditSecurity canonical ledger only; 0012+ remains UNALLOCATED.
- Source-local Outbox tables are not part of Migration 0011 and require separate source-module schema ownership/migration gates.
- No SQL, DDL or schema object is authorized by this matrix.

## 5. Required exact-head PostgreSQL proof

All proof rows below are **NOT RUN / NOT VERIFIED** for the accepted bootstrap pair:

| ID | Required proof |
|---|---|
| O46-DBP-01 | Five N.6 identities and their accepted purposes/membership edges unchanged |
| O46-DBP-02 | Executor attributes exact: LOGIN, NOINHERIT, non-elevated, connection limit 1 |
| O46-DBP-03 | Executor has zero membership edges and no SET ROLE path |
| O46-DBP-04 | Executor has no direct table/sequence privileges |
| O46-DBP-05 | Executor has only the designated database CONNECT, schema USAGE and exact routine EXECUTE |
| O46-DBP-06 | Executor DDL, GRANT, role-management and ownership changes denied |
| O46-DBP-07 | Function-owner attributes, exact schema/function ownership and minimal effective privileges |
| O46-DBP-08 | SECURITY DEFINER owner, search_path, fully qualified references, RLS behavior and PUBLIC/default ACL controls |
| O46-DBP-09 | Account, binding, challenge consumption, idempotency result and audit intent atomicity |
| O46-DBP-10 | Concurrent claim serializes to exactly one Account/binding |
| O46-DBP-11 | Challenge purpose, SID, InstallationId, SetupOperationId, expiry and replay protections |
| O46-DBP-12 | Same-operation unknown-commit reconciliation; conflicting operation denied |
| O46-DBP-13 | No second owner, replacement, transfer or re-enrollment |
| O46-DBP-14 | Runtime Account INSERT denial unchanged |
| O46-DBP-15 | Migration runner cannot invoke or alter bootstrap routine through an unapproved membership path |
| O46-DBP-16 | Secret readable only by Setup Service SID; absent from API, client, process arguments/environment and logs |
| O46-DBP-17 | Credential erasure, connection termination and independent post-claim NOLOGIN/drop cleanup |
| O46-DBP-18 | Reinstall, Repair, update, restore and interrupted-setup continuity |
| O46-DBP-19 | Supported PostgreSQL 18 Linux/Windows behavior parity and Windows central-server acceptance |
| O46-DBP-20 | Independent review of exact SHA, SQL, roles, effective privileges, tests and cleanup evidence |

Existing O20-G disposable evidence does not cover either new role and cannot be reused as their acceptance evidence. All positive and negative checks must run against a fresh disposable PostgreSQL 18 catalog fixture and be tied to the exact final commit.

## 6. Current disposition

- Original N.6 five operational identities: unchanged.
- Additive sixth logical identity `audit-delivery-worker` and its proposed LOGIN/ACL names: **WG-0 TECHNICAL SELECTION; OWNER RATIFICATION REQUIRED; NOT PROVISIONED**.
- Bootstrap executor + function-owner classification: **OWNER-ACCEPTED CONSTRAINT**.
- Role creation, secrets, grants, memberships, schema, function and migration: **NOT CREATED / NOT AUTHORIZED**.
- DDL owner/deployment pathway and WG-0 migration reservation: **OPEN**.
- O46-G04: **OPEN**.
- O20: **OPEN**; no previous O20-G evidence is extended by this acceptance.
- IdentityAccess G1 / production activation: **NOT GRANTED**.

**END — MDG-SECURITY-O20-DB-ROLE-OBJECT-MATRIX-001 v1.9**


## 7. Current-main O20-G catalog baseline and scope boundary — 2026-11-30

Current main retained MDG-SECURITY-O20-DB-ROLE-OBJECT-MATRIX-001 v1.5 (2026-11-25) as the current-main O20-G catalog-evidence record. It records the historical PostgreSQL 18.6 catalog counts and the four Persons AC-37 source objects owned by mdgsm_schema_owner, with no runtime grant and no Outbox worker provisioned. The associated v1.7 privilege audit's JSON digest is 278a2fb1e7e5fbd55cd594f1afdd97c37a2f3e00fc71a788e8bc73c28b17b50f.

The inventory predates the full reconciled migration set (including Persons migrations 0012–0016); it is not current-schema O20-G acceptance. A fresh exact-head marked-disposable PostgreSQL 18 inventory must verify every current object owner, ACL, membership and effective privilege. No production catalog change was performed.

## 8. Identity classifications retained

- The original N.6 five operational categories remain unchanged.
- mdgsm_schema_owner remains a separate NOLOGIN object owner.
- The Product Owner-accepted bootstrap executor/function-owner constraints in this matrix remain bounded and separate from ordinary runtime identities.
- The proposed audit-delivery-worker / audit_delivery_worker LOGIN / mdgsm_audit_delivery_worker NOLOGIN pair remains a sixth operational logical identity technically selected by WG-0 but not owner-ratified and not provisioned.
- The disposable runtime LOGIN shim remains only a candidate connection-binding experiment. It does not authorize production LOGIN, membership, credential or connection-pool configuration.

The PR #92 merge commit is 801eb031296907948c487998fede2aa636d24757; its initial exact-head CI snapshot had 16 queued/in-progress checks and no completed conclusion. Fresh CI on the later documentation successor head and independent exact-SHA review are required. No role, LOGIN, password, membership, grant, worker credential or G1 activation is authorized.

Disposition: O20 remains OPEN; catalog acceptance, production physical binding, worker identity owner ratification and independent review remain separate pending gates.


 
 ## 7. Fresh exact-head catalog and privilege evidence — 2026-11-30 (v2.1)
 
 Current corrected source/test head: `f15ab5e66ef4e09070f0610e48270575e7b0ca35`. The Linux PostgreSQL 18.6 marked-disposable job completed the O20-G complete catalog/effective-privilege inventory step and uploaded artifact `o20-g-catalog-inventory` (ID `15388638698`; SHA-256 `c971dfc0e10da8889a8e45ed4f1e12df9d80f08d29ed1299e17d120684e3fb73`; 50,062 bytes). Gate D restore PoC artifact ID `15388194060` has SHA-256 `0dab6f914ad48613767d097523c4c4326839a9c1985d56da1f44160b5a67c4ea`.
 
 The same Linux job completed the disposable runtime LOGIN shim, O20 worker least-privilege and O20-D restore proofs. Windows PostgreSQL 18.6 migration validation also passed: 13 migrations applied on first execution, zero on repeat, effective owner `mdgsm_schema_owner`, login `migration_runner`, and Migration 0016 seeded archive test passed. These tests do not create or approve any production runtime LOGIN, audit-delivery worker, backup/reporting/emergency principal, grant, credential or membership.
 
 All 18 exact-head check runs passed with zero failures and zero pending. The fresh artifacts are CI/disposable evidence only; they are not a live target/production catalog snapshot or independent Security acceptance.
 
 **Disposition:** current-main catalog baseline and a fresh f15ab5e disposable inventory are reconciled; production physical binding, audit-worker owner ratification, grants/credentials and independent review remain OPEN. O-20 remains OPEN; no production role/LOGIN/grant is provisioned.
 
 END — O-20 database role/object matrix v2.1



## 8. Current exact-head catalog and worker-boundary evidence — 2026-11-30 (v2.2)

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

The fresh O20-G artifact covers a marked-disposable schema, not the live designated production cluster. The accepted five-category N.6 logical identity baseline remains unchanged. The proposed `audit-delivery-worker` / `audit_delivery_worker` LOGIN / `mdgsm_audit_delivery_worker` NOLOGIN pair is not owner-ratified or provisioned. The temporary bootstrap principals and function-owner boundaries in this matrix do not constitute operational runtime identities. No production LOGIN, role, membership, grant, credential or worker service is created by the current CI results.

**Disposition:** current-head disposable catalog/worker proof PASS; production identity binding, worker ratification, deployment grants and independent acceptance remain OPEN. O-20 remains OPEN; no G1 or production activation is authorized.

**END — O-20 database role/object matrix v2.2**

## 9. Current PR #92 implementation-scope and SQL authorization baseline — 2026-12-01

- Evidence capture timestamp: 2026-12-01T00:01:31+03:30.
- Input source/test HEAD before this documentation commit: `7a244be6bff301c8fb3374169a93bf8682bcbd0d`.
- Base `main`: `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; compare: 655 commits ahead / 0 behind.
- PR metadata: OPEN / DRAFT / UNMERGED; 358 changed files; GitHub reports mergeable, which is not an acceptance decision.
- Check-run evidence on the input HEAD: 18/18 SUCCESS, 0 failed, 0 pending. This includes all 14 required branch-protection contexts plus additional CodeQL/installer/evidence runs. Valid only for `7a244be6bff301c8fb3374169a93bf8682bcbd0d`; the documentation successor requires fresh exact-head CI.
- Independent review submissions: 0; `mrdeljoe4` is requested, not yet a submitted review.
- Source/test inventory at the input HEAD: 41 changed `src/` paths and 30 changed test paths. No `src/Modules/Organization/` directory is present; Organization's actual module implementation is not yet delivered.
- No product Migration SQL exists for reserved 0010, 0011 or 0017; all remain RESERVED — SQL NOT AUTHORIZED.
- `SHA256SUMS.txt` had 998 entries at the input HEAD; exact-head verifier passed all 998 tracked files.

### 9.1 PR delivery scope

Scope v1.1 makes the complete O-20 implementation package an in-scope PR #92 obligation: canonical role/object/privilege logic, runtime identity binding, worker isolation, effective-privilege tests, error/fail-closed behavior and integration with IdentityAccess/AuditSecurity. A role/object matrix and disposable catalog proof are necessary, but do not alone complete the package.

### 9.2 Current physical authorization boundary

- No production LOGIN, role, membership, grant, credential, service identity or worker has been provisioned by PR #92.
- The reserved slots 0010, 0011 and 0017 remain **RESERVED — SQL NOT AUTHORIZED**. Slot 0009 remains Accounting-owned and unauthorized.
- The audit-delivery-worker remains owner-ratification-required and not provisioned.
- Disposable runtime LOGIN mapping and catalog evidence must remain labelled TESTED — DISPOSABLE; they are not live-target identity proof.
- Production ACL, actual API connection identity, worker identity/credential custody and restore controls remain open under their respective authorities.

The detailed permission matrix is recorded in `MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001 v1.0`. O-20 remains **OPEN**.

**END — O-20 database role/object matrix v2.3**
