# PR #92 Main Convergence and O20/O21 Reconciliation Record

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-MAIN-RECONCILIATION-001 |
| Version / Date | 0.4 / 2026-12-01 |
| Supersedes | v0.3 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Disposition | CURRENT DOCUMENTATION SUCCESSOR FOR PR #92 INPUT HEAD 7a244be6...; INPUT HEAD CI 18/18 PASS; PR OPEN / DRAFT / UNMERGED; INDEPENDENT REVIEW 0 |
| Prior PR #92 head | `4da2b8ababa68be5dfd1b69b551b4cbebae7b4d1` |
| Main SHA incorporated | `70aa2549dacaf7f665aa683646c69ad6c376f080` |
| Merge commit | `801eb031296907948c487998fede2aa636d24757` |
| Branch | `security/o20-o21-final-closure` |
| PR #91 | Closed unmerged on 2026-11-30; rollback branch retained |

## 1. Objective and safety boundaries

PR #91 proposed a full rollback of PR #86, which would have withdrawn 121 files and later project work. The Product Owner chose to cancel that rollback path. PR #91 was closed without merging; its branch was not deleted. PR #92 remained open and Draft.

This record documents the non-destructive convergence of current `main` into the O20/O21 workstream. The prior PR #92 head is the first parent and current `main` is the second parent of the merge commit. The branch was advanced without force-push or history rewrite. `main` was not modified.

No production database, SQL/DDL, migration application, PostgreSQL principal, LOGIN, role membership, grant, credential, key, API listener, worker, WORM/KMS resource, production runtime or G1 authorization was created by this operation.

## 2. Git verification after convergence

| Check | Result at merge commit |
|---|---|
| PR #92 state | OPEN / DRAFT / UNMERGED |
| GitHub mergeability | `mergeable=true` |
| Compare status against current main | `ahead` |
| Commits ahead / behind | 646 / 0 |
| PR changed files reported by GitHub | 319 |
| Additions / deletions reported by GitHub | 59,607 / 212 |
| Branch ref | `801eb031296907948c487998fede2aa636d24757` |
| Main ref | unchanged at `70aa2549dacaf7f665aa683646c69ad6c376f080` |
| Independent reviews submitted | 0 |

The merged tree has 953 blob entries, including `SHA256SUMS.txt`; the manifest records 952 other tracked files. The checksum manifest was rebuilt against the reconciled tree.

## 3. Reconciliation of all 19 overlapping paths

The following paths had changes on both sides of the common base. The disposition preserves both sides where both contain current material and uses the newer mainline record when that path is the canonical current-main evidence/version.

| Path | Resolution |
|---|---|
| `.github/workflows/persons-module-gates.yml` | Union: PR #92 O20/O21/Inventory proofs plus main Gate D restore PoC and current migration assertions |
| `MDGsm.sln` | Union: main Persons Domain/Application/Infrastructure + Host.Client projects and PR #92 AuditSecurity Domain/Application/Contracts projects; all project configurations retained |
| `SHA256SUMS.txt` | Rebuilt across the full reconciled tracked-file set |
| `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` | Current-main registry retained, including reservations/verification records through Migration 0017; PR #92 0010/0011 reservation remains in the official registry |
| `docs/security/MDG-SECURITY-O20-DB-PRIVILEGE-AUDIT-001_v1.7.md` | Current-main O20-G catalog evidence retained as the v1.7 canonical record; PR-branch runtime LOGIN-shim proposal carried into successor v1.8 |
| `docs/security/MDG-SECURITY-O20-DB-ROLE-OBJECT-MATRIX-001_v1.5.md` | Current-main O20-G role/object evidence retained as v1.5; PR-branch runtime LOGIN-shim proposal carried into successor v1.6 |
| `docs/security/persons-sensitive-authorizer-integration.md` | Union: current Persons v2 HTTP/login route state plus IdentityAccess validated-principal contract boundary |
| `scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1` | Union: main Migration 0016 and 13/16 history proof plus PR bounded download/installer timeout and process cleanup |
| `scripts/ci/test_persons_gate_policy.py` | Union: main Persons module relocation/gate behavior plus PR acceptance-map, merge-classification and PII sentinel tests |
| `scripts/ci/validate_persons_gates.py` | Union: main Persons project graph/AC-31..49 gates plus PR AuditSecurity module boundaries and Windows timeout assertions |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/IdentityAccessPartySensitiveDataAuthorizer.cs` | Union: main Persons namespace relocation plus PR public IdentityAccess authorization contract and trusted-principal consistency check |
| `src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj` | Union: Persons.Contracts/Application/Infrastructure, AuditSecurity.Application/Contracts, protected-data/ACL packages and main migration exclusions |
| `src/BuildingBlocks/MDGsm.Infrastructure/Persistence/PersistenceRegistration.cs` | Manual integration: Persons infrastructure and authorizers plus IdentityAccess public contract registration and fail-closed unavailable adapter when DB is absent |
| `src/Host/Api/Program.cs` | Three-way merge: current Persons API v2/service lifecycle routes plus IdentityAccess principal accessor and PasswordPolicy validation |
| `src/Host/Api/README.md` | Union of the current Persons API/service installation boundary and PR #92 IdentityAccess authorization-contract boundary |
| `src/Modules/IdentityAccess/Domain/PermissionCatalog.cs` | PR #92 approved frozen role matrix retained; main `persons.workflow.promote` permission key added to catalog without broadening role assignments beyond matrix semantics |
| `tests/MDGsm.Domain.Tests/ArchitectureBoundaryTests.cs` | Union of main Persons ADR-0016/Host.Client expectations and PR #92 AuditSecurity project/contracts boundaries |
| `tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj` | Union of main Persons/Host.Client projects and PR #92 AuditSecurity/IdentityAccess project references |
| `tests/MDGsm.Domain.Tests/PersistenceRegistrationTests.cs` | Union of main Windows key-provider/Persons registration tests and PR #92 fail-closed IdentityAccess public-contract test |

## 4. Exact-head CI status at the merge commit

The first exact-head workflow set on merge commit `801eb031296907948c487998fede2aa636d24757` was observed on 2026-11-30 at 14:00 UTC:
- 16 check runs were queued or in progress; none had a completed conclusion at the time of capture.
- Persons Module Gates run: [46434180177](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46434180177).
- CodeQL run: [46434180165](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46434180165).
- Project Charter Owner Gate: [46434180189](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46434180189).
- Windows Installer/API integration runs: [46434180178](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46434180178) and [46434166203](https://github.com/Md-gsm/MD-Gsm1/actions/runs/46434166203).

The historical 17/17 success on the prior PR #92 head `4da2b8a...` does not transfer to the merge commit. This document-only successor commit also requires fresh CI on its new exact head. No all-gates PASS is claimed.

## 5. O20/O21 and release disposition

O20-E, O-20 and O-21 remain OPEN. Organization G1 is NOT READY / NOT GRANTED. The O20-G catalog snapshot remains subject to a fresh exact-head PostgreSQL 18 inventory where required. The disposable LOGIN-shim experiment remains a proposal and does not authorize a production LOGIN, membership, credential, grant or connection-pool configuration.

O-21 provider-neutral core and PostgreSQL/Outbox adapters are source artifacts, not a deployed service. Production source-Outbox adoption, durable API ACK, approved worker identity/grants, external Object Lock Compliance anchor, KMS/HSM custody, independent verifier, restore continuity, alerts/runbook, legal classification and independent Security/Architecture review remain OPEN.


 
 ## 6. Corrected exact-head CI and Windows PostgreSQL completion — 2026-11-30
 
 After the main-convergence and controlled documentation commits, the branch reached:
 - `8c0e6ebf735d1ce295fc2337ace309959db84433` — O20/O21 convergence record;
 - `6f5ab4727b02da8fe49f35d18bc673d92826d0bc` — IdentityAccess contract version, Persons UUID namespace and checksum correction;
 - `f15ab5e66ef4e09070f0610e48270575e7b0ca35` — permission-catalog test-oracle correction and refreshed SHA256 manifest.
 
 The `6f5ab472` exact-head run had four failed check runs: Foundation .NET tests, CI evidence aggregation and two Windows Installer workflow checks. Foundation Release tests were 323 passed / 2 failed of 325. The two failures were exact-catalog mismatches: the approved test oracle omitted `persons.workflow.promote`, which was present in the merged current-main IdentityAccess permission catalogue. Windows Installer checks stopped before package creation because the shared .NET suite failed; this did not establish a separate installer defect. The artifact digest itself matched.
 
 Commit `f15ab5e` added `persons.workflow.promote` to `ApprovedPermissionCatalogMatrixTests` and refreshed the corresponding exact checksum. On this corrected head all 18 GitHub check runs passed, with zero failures and zero pending. Successful runs include Persons Module Gates `46439996189`, CodeQL `46439996256`, Project Charter Owner Gate `46439996014`, Windows Installer PR `46439996443`, and Windows Installer push `46439982884`.
 
 The Linux PostgreSQL 18.6 job completed O20-E/O20/O21 and Accounting disposable proof steps, including O20-D backup/restore, O20-G full catalog/effective privilege inventory, Gate D eight restore PoCs, O20 runtime LOGIN mapping, O20-F, O20-E policy/history/retention/concurrency/approval/Outbox/idempotency/lock-order/UUIDv7, O20 worker least-privilege, O21 Hash Chain, IdentityAccess live-session/linearization/transaction guard, and AP-03/AP-04.
 
 Windows PostgreSQL job `141922128295` also passed: first application-owned migration run `newlyApplied=13`, `sessionLogin=migration_runner`, `effectiveOwner=mdgsm_schema_owner`, second run `newlyApplied=0`, and the Migration 0016 seeded archive parity/immutability test passed. Windows Installer job `141922128138` passed build/package and actual service install, LocalService identity, Prepare/Restore state preservation, repair, uninstall, key-directory preservation, reinstall without key re-provisioning, and cleanup.
 
 Current O20-G artifact `o20-g-catalog-inventory` ID `15388638698` has SHA-256 `c971dfc0e10da8889a8e45ed4f1e12df9d80f08d29ed1299e17d120684e3fb73`. Gate D restore artifact ID `15388194060` has SHA-256 `0dab6f914ad48613767d097523c4c4326839a9c1985d56da1f44160b5a67c4ea`.
 
 ## 7. Current PR and release boundaries
 
 - PR #91: CLOSED / UNMERGED; rollback branch retained.
 - PR #92: OPEN / DRAFT / UNMERGED; base `main` at `70aa2549dacaf7f665aa683646c69ad6c376f080`; code/test head at this validation snapshot `f15ab5e66ef4e09070f0610e48270575e7b0ca35`.
 - Git comparison: 649 commits ahead / 0 behind; GitHub reports `mergeable=true`.
 - No independent review submission is recorded. PR #92 remains Draft and must not be merged until independent exact-SHA review and the remaining release gates are satisfied.
 
 The 18/18 success statement applies to the exact code/test head `f15ab5e`. A later documentation-only successor commit must receive its own fresh exact-head CI. CI/disposable evidence does not authorize production roles, LOGIN, grants, credentials, migrations, production AuditSecurity, WORM/KMS, Organization G1 or Go-Live. O20-E, O-20 and O-21 remain OPEN.
 
 **END — PR #92 reconciliation record v0.2**



## 8. Current PR #92 exact-head record — 2026-11-30 (v0.3)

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

The current compare result confirms that current `main` is fully incorporated in the PR #92 ancestry. PR #91 remains closed unmerged with its rollback branch preserved. PR #92 remains a separate review proposal; it is not merged and no direct change has been made to `main` by this update.

**Release boundary:** all 17 current PR checks pass, but there is no independent review submission and the PR remains Draft / blocked. Do not merge until the exact current SHA has an independent Security/Architecture review, findings are dispositioned and the remaining external/production gates are explicitly accepted.

**END — PR #92 reconciliation record v0.3**

## 9. Current PR #92 status and five-package scope alignment — 2026-12-01

- Evidence capture timestamp: 2026-12-01T00:01:31+03:30.
- Input source/test HEAD before this documentation commit: `7a244be6bff301c8fb3374169a93bf8682bcbd0d`.
- Base `main`: `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; compare: 655 commits ahead / 0 behind.
- PR metadata: OPEN / DRAFT / UNMERGED; 358 changed files; GitHub reports mergeable, which is not an acceptance decision.
- Check-run evidence on the input HEAD: 18/18 SUCCESS, 0 failed, 0 pending. This includes all 14 required branch-protection contexts plus additional CodeQL/installer/evidence runs. Valid only for `7a244be6bff301c8fb3374169a93bf8682bcbd0d`; the documentation successor requires fresh exact-head CI.
- Independent review submissions: 0; `mrdeljoe4` is requested, not yet a submitted review.
- Source/test inventory at the input HEAD: 41 changed `src/` paths and 30 changed test paths. No `src/Modules/Organization/` directory is present; Organization's actual module implementation is not yet delivered.
- No product Migration SQL exists for reserved 0010, 0011 or 0017; all remain RESERVED — SQL NOT AUTHORIZED.
- `SHA256SUMS.txt` had 998 entries at the input HEAD; exact-head verifier passed all 998 tracked files.

### 9.1 Current base and branch relation

The current base is `main` at `ab61b5dd76d0eb18f081af0e42e10c04f3f40749`; PR #92 input head `7a244be6bff301c8fb3374169a93bf8682bcbd0d` is 655 commits ahead / 0 behind. The compare result is fully ahead, but GitHub's `mergeable=true` is not acceptance, review or merge authorization.

### 9.2 Five-package implementation status

The Product Owner has explicitly directed that all five packages be fully implemented and integrated inside PR #92. Scope v1.1 supersedes the former source/PoC-only interpretation. At the input HEAD, 41 changed source/project paths and 30 changed test paths are present, but Organization has no module directory under `src/Modules`; its actual implementation remains a known gap. The other packages have source and/or disposable proof artifacts, but their complete implementation acceptance remains open pending detailed code review and integrated verification.

### 9.3 SQL boundary

The current Migration registry was read from the PR branch. Migrations 0010, 0011 and 0017 remain reserved with SQL not authorized; 0009 remains Accounting-owned and SQL unauthorized. Organization schema and source-module Outbox schema needs have no assumed slot and require a separate WG-0 reservation. The full decision is recorded in `MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001 v1.0`.

### 9.4 Review, CI and release

- The input source/test head `7a244be6bff301c8fb3374169a93bf8682bcbd0d` has 18/18 successful check-runs. The documentation successor commit created after this snapshot must have new exact-head checks.
- No independent review submission exists; reviewer `mrdeljoe4` remains requested only.
- PR #92 remains Draft, open and unmerged.
- No production SQL/DDL, role, LOGIN, grant, credential, HSM/KMS key, WORM resource, Organization G1, runtime activation or Go-Live has been authorized.
- PR #91 remains closed unmerged; the cancelled rollback path is not being reactivated.

**Current disposition:** implementation acceptance of all five packages remains OPEN. External O20-E/O-20/O-21, Organization G1, O-46, central PostgreSQL/API identity and Gate D remain under their independent authorities.

**END — PR #92 reconciliation record v0.4**
