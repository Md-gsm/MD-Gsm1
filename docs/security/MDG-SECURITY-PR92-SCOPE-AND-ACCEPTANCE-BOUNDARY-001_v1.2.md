# PR #92 Scope and Implementation Acceptance Boundary

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-SCOPE-AND-ACCEPTANCE-BOUNDARY-001 |
| Version / Date | 1.3 / 2026-12-01 |
| Supersedes / supplements | v1.2 — preserved unchanged in timestamped backup; v1.1 and v1.0 remain historical |
| Status | **OWNER-DIRECTED FIVE-PACKAGE IMPLEMENTATION SCOPE LOCKED — IMPLEMENTATION ACCEPTANCE OPEN — EXTERNAL GATES OPEN** |
| Repository / PR | `Md-gsm/MD-Gsm1` / [PR #92](https://github.com/Md-gsm/MD-Gsm1/pull/92) |
| Branch | `security/o20-o21-final-closure` |
| Input source/test HEAD | `7a244be6bff301c8fb3374169a93bf8682bcbd0d` |
| Base `main` | `ab61b5dd76d0eb18f081af0e42e10c04f3f40749` |
| Official governing architecture | `MDG-ARCH-MASTER-001 v3.0.4` — Owner-accepted 2026-11-24; registered in `main` via merged PR #94 |

## 1. Purpose, instruction and authority

This version records the Product Owner's explicit instruction that **all five packages are to be implemented, integrated, tested, documented and delivered inside PR #92**. PR #92 is not a source-only, documentation-only or disposable-PoC-only preparation PR. In-scope implementation must not be deferred to future PRs merely because a package has its own module or gate name.

This v1.3 supersedes v1.2 for PR #92's acceptance record. Version v1.2, v1.1 and v1.0 remain preserved historical snapshots; v1.3 carries forward the same five-package delivery obligations and corrects only the predecessor/version metadata. This scope update does not amend the project charter, official Architecture Master, data ownership, security invariants, module-owner authority, WG-0 migration custody, legal decisions or external release gates.

The sole current, accepted, official and governing Architecture/Accounting Master is **MDG-ARCH-MASTER-001 v3.0.4**. The Product Owner directive dated 2026-11-24 designated v3.0.4 as governing; v3.0.3 is a historical snapshot only. PR #94 merged v3.0.4 into `main` on 2026-11-24T08:57:40Z at merge commit `0b28d427e6f3a682224e33eab087127cc303f4b2`. The main commit at the input baseline of this Scope correction is `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; its tree contains the v3.0.4 path with pre-correction blob `b8d1f4beda966b00c2fdab1cd3781ee3e0eed3ea`. The v1.1 statement that v3.0.3 was the official Master and that v3.0.4 was merely historical is superseded by this v1.2 correction and preserved in the backup below.

## 2. Binding interpretation

1. All five packages in §3 are PR #92 deliverables, including real module/source implementation where the module is absent or only represented by fixtures.
2. Tests and disposable PostgreSQL proofs are mandatory verification; they are not substitutes for production-quality domain/application/adapters and real integration code.
3. No in-scope implementation may be moved to a new PR or deferred solely because the corresponding operational Gate remains open.
4. Production activation, live credentials, real-host provisioning, legal approval, HSM/KMS custody, WORM/Object Lock, production roles/grants, or G1/Go-Live remain controlled by their respective independent authorities. PR #92 cannot self-grant those permissions.
5. Where a required implementation depends on SQL/DDL not authorized under the current Migration registry, the dependency must be explicitly recorded and escalated to WG-0/its owner. It must not be bypassed with an unregistered migration, ad-hoc SQL, direct production mutation or a synthetic test represented as the real implementation.
6. Runtime activation may remain feature-gated/disabled until its separately required deployment/G1 approvals exist. That restriction does not excuse omission of the in-scope implementation and its tests.

## 3. Five binding implementation packages

### 3.1 IdentityAccess — implementation deliverable

PR #92 must deliver the complete in-scope IdentityAccess authorization implementation, including:

- versioned public Contracts and permission catalogue;
- Domain and Application behavior for current principal, permissions and typed unavailable/deny outcomes;
- Infrastructure persistence adapters and registration;
- request/session principal resolution and API middleware integration;
- authorization at sensitive application/use-case boundaries, including Party sensitive-data access;
- transaction-scoped authorization guard and consistent lock/read semantics within the accepted IdentityAccess boundary;
- fail-closed behavior for missing, stale, revoked, inconsistent or unavailable identity/authorization state;
- password/session/credential-version/revocation behaviors that are part of the accepted implementation scope;
- unit, architecture, API, PostgreSQL disposable integration and failure-path tests.

The O-46 initial Product Owner bootstrap has its own issue and authorization prerequisites. Its code-level work within PR #92's agreed five-package scope must be integrated here; real target provisioning, protected credentials, TPM/CNG material and activation remain separately gated.

### 3.2 O20-E / Organization — real module implementation deliverable

PR #92 must deliver an actual Organization module, not only synthetic Organization-shaped PostgreSQL test rows. The current baseline has no `src/Modules/Organization/` directory; creating and integrating that module is an explicit in-scope gap.

The deliverable includes, as applicable to accepted domain ownership and policy:

- Organization Contracts, Domain and Application projects with clear public/private boundaries;
- Organization command/use-case handlers and real consumers for policy, relationship and assignment behavior;
- canonical Warehouse/Branch identity and append-only relationship history;
- policy normalization and deterministic policy evaluation;
- Legal Hold and retention-eligibility enforcement, with fail-closed behavior while legal classification is unresolved and no invented numeric retention period;
- maker-checker approval and rejection of self-approval except an explicitly accepted bounded exception;
- cross-aggregate concurrency, stale-version checks, idempotency receipts and unknown-outcome recovery;
- deterministic lock-order behavior only within the currently accepted owner boundary; no claim that an experimental local order is a Platform-wide standard;
- UUIDv7 persistence and validation;
- actual persistence adapters, service registration, API/application integration where authorized, and tests that call the real module implementation;
- PostgreSQL disposable integration, concurrency, rollback, replay, history immutability and negative authorization tests.

The module's production route/runtime and G1 remain disabled until their separate authorization. A synthetic fixture alone does not satisfy this package.

### 3.3 O-20 — implementation deliverable

PR #92 must implement and verify the database-security controls needed by the five-package solution, including:

- canonical role/object/privilege model and explicit mapping of connection identity to effective runtime capability;
- least-privilege enforcement for runtime, migrator, backup/restore, reporting and worker boundaries;
- positive and negative authorization checks at schema, table, column, view, sequence and function/object boundaries where applicable;
- worker capability isolation, including immutable-payload versus mutable-delivery separation;
- fail-closed behavior when the expected principal, role binding, object ownership or ACL cannot be proven;
- repeatable PostgreSQL 18 catalog/effective-privilege harness and disposable tests;
- synchronized role/object matrix and evidence.

Production LOGINs, memberships, grants, credentials, worker services and live cluster changes are not granted by this PR. They require the appropriate Owner, WG-0, DBA/Platform and Security decisions.

### 3.4 O-21 / AuditSecurity — implementation deliverable

PR #92 must deliver the actual provider-neutral AuditSecurity module implementation and its in-repository integration, not merely a hash-chain PoC. The deliverable includes:

- Contracts, Domain and Application modules and versioned canonical event contracts;
- canonical serialization, hash-chain append/verification and checkpoint model;
- persistent PostgreSQL ledger/store adapter for the authorized schema contract;
- transactional source-module Outbox writer/adapters at each adopting source boundary, with immutable event intent separated from mutable delivery state;
- dispatcher/worker protocol, lease and stale-worker protection, bounded retry, quarantine and reconciliation behavior;
- authenticated ingestion client contract, durable receipt/ACK validation and idempotent replay semantics;
- checkpoint publication/verification interfaces and provider abstractions;
- source-module adoption and cross-module integration tests;
- disposable PostgreSQL tests for atomicity, sequence/chain integrity, concurrent writers, replay, crash/rollback boundaries, lease/ACK integrity and least privilege.

Actual production HSM/KMS keys, external immutable WORM/Object Lock anchor, production worker credentials, live service deployment, operational custodians and independent verification infrastructure remain under separate authority. Disposable keys/fixtures must not be described as those resources.

### 3.5 Cross-cutting integration — implementation and delivery

PR #92 must also deliver:

- complete project references, dependency direction, composition and service registration;
- integration of IdentityAccess, Organization, O-20 and AuditSecurity through their public contracts;
- end-to-end failure, rollback, concurrency, replay and authorization tests across package boundaries;
- Linux and Windows CI for the affected implementation, including PostgreSQL 18 disposable proof where required;
- controlled documentation and exact-head evidence;
- complete and independently verified `SHA256SUMS.txt`;
- exact-SHA independent Security/Architecture review with finding disposition.

## 4. Explicitly independent operational and release gates

| Gate | Authority / tracker | Required separate evidence |
|---|---|---|
| O20-E final acceptance / Organization G1 | O20-E blocker/readiness records; Issue #117 | Owner/module-owner/Platform acceptance, real module integration, legal records classification and deployment/release evidence |
| O-20 production database security | O-20 matrix and privilege audit; Issue #121 as applicable | actual target catalog/identity, credential custody, effective ACL and worker provisioning/recovery evidence |
| O-21 production trust and operations | O-21 readiness; AuditSecurity/Platform | live durable ACK, source adoption on deployed modules, authenticated worker, HSM/KMS custody, external immutable anchor, verifier, restore, alerts/runbook and legal classification |
| Initial Product Owner Bootstrap / O-46 | Issue #118; Issue #126 | approved exact routines/ACL, target catalog preflight, Windows Named Pipe/SID, CNG/TPM, encrypted restart-safe Journal, adversarial PostgreSQL/Windows evidence and independent review |
| Central PostgreSQL and API identity | Issue #121 | approved server provisioning, actual API connection identity, protected secret custody and real host verification |
| G1 governance | Issue #4 and current repository controls | current branch controls and human review/authority evidence |
| Gate D | EVD-GATE-D-EXECUTION register | real operational identity/TLS, backup/restore, offsite/WAL/PITR, external trust and recovery evidence |

All such gates remain OPEN / NOT VERIFIED / NOT GRANTED until their own authority accepts the required evidence.

## 5. Migration and SQL authorization dependency

The binding current SQL authorization decision is recorded separately in `docs/security/MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001_v1.0.md`.

Migrations 0010, 0011 and 0017 are reserved but SQL is not authorized. The Organization schema and source-module Outbox migration needs are not assigned an assumed sequence number. No new SQL file, DDL, role, LOGIN, membership, grant, credential or production mutation may be created to work around that boundary.

A package that requires an unapproved schema change remains blocked at that dependency until the proper owner/WG-0 authorization is recorded. Source, domain, application, contract, adapter design, test harness and other work that can be completed without that unauthorized SQL must proceed in this PR.

## 6. PR #92 Definition of Done

PR #92 is eligible for Owner readiness consideration only after all of the following hold on one final head SHA:

1. All five packages in §3 have real implementation, not just documentation, test fixtures or source stubs.
2. The Organization module exists and its real application/persistence path is exercised by integration tests within authorized schema boundaries.
3. All in-scope unit, architecture, API, PostgreSQL and cross-package tests pass on the final SHA; Linux/Windows coverage is present where required.
4. All migration requirements are authorized, registered and reconciled; unauthorized reserved SQL remains absent.
5. Every implementation and evidence claim is tied to the exact SHA and correct evidence class.
6. All controlled status documents and PR metadata agree with current code, main base, checks and gate status.
7. `SHA256SUMS.txt` verifies every applicable tracked file with no missing, stale or extra entry.
8. All required GitHub checks pass on the final SHA.
9. Independent Security/Architecture review is submitted on that same final SHA; findings are resolved or have an authorized written disposition.
10. The PR remains Draft until the Product Owner explicitly records readiness. GitHub `mergeable=true` is not approval.

## 7. Baseline status at this scope update

- Evidence capture timestamp: 2026-12-01T00:01:31+03:30.
- Input source/test HEAD before this documentation commit: `7a244be6bff301c8fb3374169a93bf8682bcbd0d`.
- Base `main`: `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; compare: 655 commits ahead / 0 behind.
- PR metadata: OPEN / DRAFT / UNMERGED; 358 changed files; GitHub reports mergeable, which is not an acceptance decision.
- Check-run evidence on the input HEAD: 18/18 SUCCESS, 0 failed, 0 pending. This includes all 14 required branch-protection contexts plus additional CodeQL/installer/evidence runs. Valid only for `7a244be6bff301c8fb3374169a93bf8682bcbd0d`; the documentation successor requires fresh exact-head CI.
- Independent review submissions: 0; `mrdeljoe4` is requested, not yet a submitted review.
- Source/test inventory at the input HEAD: 41 changed `src/` paths and 30 changed test paths. No `src/Modules/Organization/` directory is present; Organization's actual module implementation is not yet delivered.
- No product Migration SQL exists for reserved 0010, 0011 or 0017; all remain RESERVED — SQL NOT AUTHORIZED.
- `SHA256SUMS.txt` had 998 entries at the input HEAD; exact-head verifier passed all 998 tracked files.

The observed current baseline is not yet the completed five-package implementation. Most notably, the Organization module is absent from the source module tree. This record expands and clarifies the work required; it does not claim the expanded work has already been completed by this documentation change.

## 8. Change control

This is an explicit Owner-directed scope successor to v1.0. Any further change to the five package boundaries requires another explicit Product Owner instruction and a versioned successor. No workstream may silently narrow this scope by describing implementation as a future PR or by relabelling disposable tests as implementation.

**END — PR #92 Scope and Implementation Acceptance Boundary v1.1**

## 9. Master authority and repository-registration verification — 2026-12-01

- Current Master: `docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt`; the same file is the only governing Architecture/Accounting Master.
- Owner directive: 2026-11-24; sole current Master designation: v3.0.4.
- Registration: PR #94 merged to `main` at 2026-11-24T08:57:40Z; merge commit `0b28d427e6f3a682224e33eab087127cc303f4b2`.
- Main verification at this record's baseline: `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; master file pre-correction Git blob SHA `b8d1f4beda966b00c2fdab1cd3781ee3e0eed3ea`.
- v3.0.3 and earlier Architecture Master files are historical snapshots. Their old acceptance statements are historical only.
- Any future edit to the Master must follow its §1.7 rule: first archive a complete byte-identical v3.0.4 copy with exact timestamp/timezone, reason, path, SHA-256 and metadata, then edit this same v3.0.4 file directly. Do not create a competing Master or change the Master version without explicit Product Owner instruction.
- This v1.2 scope record remains subordinate to the Master; it clarifies PR #92 acceptance and must not create parallel architecture/accounting policy.

**END — PR #92 Scope and Implementation Acceptance Boundary v1.3**
