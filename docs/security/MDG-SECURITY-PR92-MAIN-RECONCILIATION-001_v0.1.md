# PR #92 Main Convergence and O20/O21 Reconciliation Record

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-MAIN-RECONCILIATION-001 |
| Version / Date | 0.1 / 2026-11-30 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Disposition | MAIN CONVERGED INTO PR #92; PR REMAINS DRAFT / OPEN / UNMERGED |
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

**END — PR #92 reconciliation record v0.1**
