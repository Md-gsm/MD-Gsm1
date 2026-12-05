# PR #92 Scope and Acceptance Boundary

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-SCOPE-AND-ACCEPTANCE-BOUNDARY-001 |
| Version / Date | 1.0 / 2026-11-30 |
| Status | **SCOPE BASELINE LOCKED — PR IMPLEMENTATION ACCEPTANCE OPEN — EXTERNAL GATES OPEN** |
| Repository / PR | `Md-gsm/MD-Gsm1` / [PR #92](https://github.com/Md-gsm/MD-Gsm1/pull/92) |
| Branch | `security/o20-o21-final-closure` |
| Baseline PR head | `6bc6ded95afdd882e4ebc81c1da667d2ceb7acaa` |
| Baseline main | `ab61b5dd76d0eb18f081af0e42e10c04f3f40749` |
| Snapshot | `2026-11-30T23:33:45+03:30` |
| Scope predecessor preserved | `docs/security/backups/MDG-SECURITY-PR92-MAIN-RECONCILIATION-001_v0.3_20261130T233345+0330_PRE-SCOPE-BASELINE.md` |
| Governing architecture | `MDG-ARCH-MASTER-001 v3.0.4` |

## 1. Purpose and authority

This document freezes the interpretation of PR #92's own deliverables and separates them from independent acceptance/deployment gates. It is an acceptance map for this PR, not a change to the governing Architecture/Accounting Master, project charter, Owner decisions, module ownership, or any security invariant.

The scope is locked to the baseline below. A later scope change requires an explicit Product Owner instruction and a versioned successor/addendum; it must not be introduced implicitly by PR description edits, CI success, reviewer comments, or implementation convenience.

This document does not approve merging PR #92. It does not declare O20-E, O-20, O-21, Organization G1, IdentityAccess G1, O-46, production deployment, or Go-Live complete.

## 2. Baseline facts at scope freeze

- PR #92 is OPEN / DRAFT / UNMERGED.
- Base is `main` at `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`.
- Head is `6bc6ded95afdd882e4ebc81c1da667d2ceb7acaa`; GitHub compare reports 654 commits ahead / 0 behind and `mergeable=true`.
- GitHub reports 355 changed files, 65,097 additions and 307 deletions.
- The exact baseline head has 19/19 check-runs completed successfully. This is evidence for that SHA only; a later commit invalidates the exact-head CI claim until checks are rerun.
- No independent review submission is recorded for the baseline head. Reviewer request `mrdeljoe4` is not a review result.
- The large file/commit count includes accumulated controlled documents and project history. It is not, by itself, evidence that every external gate is part of this PR's acceptance scope.

## 3. PR #92 deliverables — IN SCOPE

The PR is responsible for delivering a coherent, buildable, tested, reviewable source-and-evidence package for the following bounded technical work:

### 3.1 IdentityAccess authorization integration

- Public module authorization contract and versioned permission catalogue artifacts included by this workstream.
- Infrastructure adapter that maps the public contract to persisted IdentityAccess authorization state.
- Request/session principal integration and sensitive Party-data authorization boundary.
- Fail-closed behavior when the authorization store or trusted principal is unavailable or inconsistent.
- Unit, architecture-boundary, API middleware and marked-disposable PostgreSQL tests for the implemented contracts and transaction/linearization behavior.

**PR acceptance means:** these source contracts and adapters are internally consistent, correctly registered, fail closed, have no unintended dependency leakage, and their tests pass on the final PR SHA. It does not mean IdentityAccess module-owner acceptance, initial Product Owner creation, or IdentityAccess G1.

### 3.2 O20-E / Organization policy and data-integrity technical package

- The source/test artifacts actually included in this PR for policy normalization, Warehouse identity/history, terminal archive, Legal Hold/retention eligibility, assignment approval, cross-aggregate concurrency, idempotency, deterministic lock-order experiments, UUIDv7 persistence and local AuditIntent/Outbox behavior.
- Explicit negative tests for stale approvals, unauthorized self-approval, changed-payload replay, unknown/missing policy state, forbidden history mutation, and concurrency/lock-timeout cases where implemented.
- Clear separation between synthetic fixtures/marked-disposable proof and a production Organization module or live business consumer.

**PR acceptance means:** the included code and bounded PostgreSQL proofs are correct, reproducible and accurately described. It does not close O20-E or grant Organization G1.

### 3.3 O-20 database security and worker-boundary technical package

- The O20 role/object/privilege inventory and test harnesses included in the PR.
- Runtime LOGIN mapping and disposable effective-privilege/worker least-privilege proofs included in the PR.
- Correct treatment of role membership, object ownership, schema/table/column ACLs and worker boundaries in source, tests and evidence.
- Explicitly fail-closed reporting for missing principals, missing target catalog evidence or unproven production identity.

**PR acceptance means:** disposable evidence and source logic are valid and do not overstate target-environment proof. It does not accept or provision a production LOGIN, role, membership, grant, secret, Worker service or real-cluster ACL.

### 3.4 O-21 AuditSecurity technical package

- AuditSecurity Contracts, Domain and Application artifacts included in the PR.
- Canonical event representation, hash-chain verification, checkpoint/outbox contracts, PostgreSQL adapters, dispatcher and ingestion-client boundaries included in the PR.
- Tests for canonicalization, chain integrity, replay/idempotency and marked-disposable persistence behavior.
- Explicit provider/test-fixture boundaries and no claim that ephemeral test keys or local fixture storage are production trust infrastructure.

**PR acceptance means:** the provider-neutral/source and disposable-proof package is internally correct and reviewable. It does not close O-21 or create a production audit service, worker, HSM/KMS key, WORM/Object Lock anchor or external verifier.

### 3.5 Cross-cutting PR deliverables

- Correct project references, dependency boundaries and registration.
- Linux/Windows workflow integration for the tests that are actually in this PR's scope.
- Current, internally consistent technical documentation and exact-head evidence.
- Correct `SHA256SUMS.txt` entries for every controlled file covered by the repository manifest.
- No stale SHA, CI count, status, branch/base, migration disposition or superseded design presented as current.
- Final independent Security/Architecture review against the same final head SHA, with all findings resolved or explicitly dispositioned before merge.

## 4. Explicitly OUTSIDE PR #92 acceptance

The following work is tracked independently. It may be referenced by PR #92 but must not be marked complete by this PR, its CI, its documentation, or its merge.

| Workstream / authority | Tracking reference | Current boundary |
|---|---|---|
| O20-E final blocker acceptance | O20-E Blocker Closure Matrix and G1 Readiness Review | **OPEN.** Owner policy acceptance and disposable PoCs do not substitute for module-owner/Platform acceptance, real consumers, legal classification and the remaining acceptance evidence. |
| O-20 production database security | O20 DB Privilege Audit and Role/Object Matrix; deployment work | **OPEN.** Real designated-cluster identity/catalog/ACL evidence, production identity and grant binding, worker owner ratification/provisioning, recovery controls and independent acceptance remain separate. |
| O-21 production AuditSecurity | O21 Hash Chain Readiness | **OPEN.** Durable live ingestion/ACK, source-module Outbox adoption, authenticated worker identity/grants, HSM/KMS custody, external immutable anchor, independent verifier, restore continuity, alerts/runbook, legal classification and independent review remain separate. |
| Organization G1 / Persons + IdentityAccess activation | [Issue #117](https://github.com/Md-gsm/MD-Gsm1/issues/117) | **OPEN / NOT GRANTED.** Server endpoint/TLS, actual deployment, Owner bootstrap dependency, DPAPI key provisioning, HTTPS/multi-client connectivity, runbook and explicit release authorization remain outside this PR. |
| Initial Product Owner Bootstrap / O-46 implementation | [Issue #118](https://github.com/Md-gsm/MD-Gsm1/issues/118) | **OPEN.** Active Named Pipe handler, exact Issue/Claim routines, durable encrypted Journal, CNG/TPM anti-rollback, restart/replay semantics, adversarial Windows/PostgreSQL tests and independent review are not delivered by PR #92. |
| Central PostgreSQL installation and API identity | [Issue #121](https://github.com/Md-gsm/MD-Gsm1/issues/121) | **OPEN.** Automatic central PostgreSQL provisioning, actual API LOGIN/credential custody, idempotent install/repair and deployment proof are separate. |
| O-46 Migration 0017 target catalog preflight | [Issue #126](https://github.com/Md-gsm/MD-Gsm1/issues/126) | **OPEN.** The real central-target read-only catalog export remains outstanding; disposable catalog evidence is not target proof. |
| G1 governance / human review and branch controls | [Issue #4](https://github.com/Md-gsm/MD-Gsm1/issues/4) and current repository controls | **SEPARATE GATE.** Its historical body must be reconciled with current GitHub controls before it is treated as current configuration evidence. |
| Finance-owned Persons data boundaries | Issues #97 and #98 | **SEPARATE WORKSTREAMS.** Their schema/data ownership and migration decisions are not silently absorbed into PR #92. |

### 4.1 Migration reservation boundary

- Migration 0010: reserved for its original narrow IdentityAccess bootstrap table/column scope; **SQL NOT AUTHORIZED**. Issue #93 is complete for reservation only.
- Migration 0011: reserved for the canonical AuditSecurity ledger scope; **SQL NOT AUTHORIZED**.
- Migration 0017: reserved for the two fixed-signature O-46 Issue/Claim routines only; **SQL NOT AUTHORIZED**. Issue #126 remains open for real-target read-only preflight.
- A reservation is not SQL authoring permission, DDL permission, a production grant, migration execution, runtime activation or G1 approval.
- PR #92 must not add SQL/DDL or widen principals, memberships, grants, Views, table/sequence access or runtime identities to make an external gate appear closed.

## 5. Status vocabulary — mandatory

Use these meanings consistently in PR #92 and its controlled records:

- **SOURCE PRESENT:** source files exist; no claim about correctness or deployment.
- **TESTED — DISPOSABLE:** the named test passed against an explicitly disposable fixture on the cited exact SHA.
- **CI PASS — EXACT SHA:** every stated check completed successfully on the exact cited commit; does not transfer to later commits.
- **OWNER-ACCEPTED POLICY:** a Product Owner decision is recorded; this is not module-owner, Platform, legal or independent review acceptance.
- **RESERVED — SQL NOT AUTHORIZED:** migration number/path reserved only.
- **OPEN:** at least one required acceptance condition remains.
- **NOT VERIFIED:** evidence is absent, stale, not target-specific or insufficient.
- **NOT GRANTED:** no authorization exists; do not infer it from code or CI.
- **CLOSED:** may be used only by the authority that owns that gate, after its own Definition of Done and required evidence are satisfied.

A successful disposable test must never be labelled production-ready, production-verified, G1, Go-Live or gate-closed.

## 6. PR #92 Definition of Done — merge eligibility

PR #92 may be considered for merge only when **all** conditions below are satisfied on one final head SHA:

1. Every in-scope source change in Sections 3.1–3.5 is reviewed for correctness, security, transaction behavior, idempotency, concurrency, error handling, dependency boundaries and failure/rollback paths.
2. All in-scope unit, architecture, integration and marked-disposable PostgreSQL tests pass on the final SHA; Windows/Linux coverage required by the changed code is present and successful.
3. No in-scope test is merely a synthetic placeholder for a claim that the PR description calls real or production evidence.
4. Every controlled document states the correct final SHA, exact check status, evidence class and current gate disposition. Stale historical statements are labelled historical, not current.
5. The migration registry and SQL inventory agree; 0010/0011/0017 remain reservation-only unless a separate explicit authorization changes that state.
6. `SHA256SUMS.txt` validates all applicable controlled files and no checksum entry is stale or missing.
7. PR title/body and linked scope record describe this as an implementation/disposable-proof package, not as closure of external production gates.
8. All GitHub required checks are completed successfully on the final SHA.
9. An independent Security/Architecture reviewer submits a review against that same final SHA; every finding is resolved or has a documented, authorized disposition. A reviewer request or a review on an earlier SHA is insufficient.
10. The PR remains Draft until the Owner's explicit readiness decision after these conditions are evidenced. No merge is performed merely because GitHub reports `mergeable=true`.

External gates in Section 4 are not silently converted into PR #92 merge prerequisites if their authority and work are independently tracked. They must, however, remain visibly OPEN/NOT VERIFIED/NOT GRANTED and must not be represented as completed by this PR. Any in-scope defect discovered while performing the external work must be fixed in the owning PR/workstream or explicitly linked as a blocking dependency; it must not be hidden by this scope boundary.

## 7. Current disposition at freeze

| Item | Disposition |
|---|---|
| Scope interpretation | **LOCKED by this baseline; no implicit expansion** |
| PR #92 source/test package | **IMPLEMENTATION ACCEPTANCE OPEN** |
| Exact-head CI at baseline `6bc6ded...` | **19/19 PASS — baseline SHA only** |
| Independent review at baseline | **NOT SUBMITTED** |
| O20-E | **OPEN** |
| O-20 | **OPEN** |
| O-21 | **OPEN** |
| Organization G1 / IdentityAccess G1 | **NOT READY / NOT GRANTED** |
| O-46 / Issue #118 | **OPEN** |
| Migration 0010 / 0011 / 0017 | **RESERVED — SQL NOT AUTHORIZED** |
| Production activation / Go-Live | **NOT AUTHORIZED** |

## 8. Required use of this record

- PR #92 description must link this record and use its scope vocabulary.
- Later evidence updates must cite their exact SHA and may update status only within the authority that owns the corresponding gate.
- The O20-E, O-20, O-21, G1 and O-46 successor records remain authoritative for their respective gate details; this document only maps ownership and PR boundaries.
- If any source implementation in this PR is later reused by another module, that consumer must satisfy its own data ownership, contract, module-owner and integration acceptance. This PR does not grant blanket consumer approval.

**End of scope baseline v1.0.**
