# Gate D Execution Evidence Register — Update 0.4

| Field | Value |
|---|---|
| Record | EVD-GATE-D-EXECUTION-001 |
| Version | 0.4 |
| Updated (UTC) | 2026-11-30T17:58:04.974Z |
| Previous record | EVD v0.3; preserved intact in the archive and retained at its original path |
| Repository | `Md-gsm/MD-Gsm1` |
| Pull request | [#80](https://github.com/Md-gsm/MD-Gsm1/pull/80) |
| PR base | `main` |
| Base SHA | `70aa2549dacaf7f665aa683646c69ad6c376f080` |
| Exact tested PR head SHA | `740a418407c681cdb5e0ca68a5a4f41ed7e76068` |
| PR branch comparison | 15 commits ahead / 0 behind |
| PR disposition at evidence capture | Draft / open / unmerged; GitHub mergeable=true |
| Workflow merge-ref SHA | `251bb2571a1f1d71d3dfb33e49e558ece821b47f` |
| Primary Persons workflow | `46476062483` — SUCCESS |
| Windows Installer + API workflow | `46476062605` — SUCCESS |
| CodeQL workflow | `46476062539` — SUCCESS |
| Project Charter Owner Gate | `46476523549` — SUCCESS |
| PostgreSQL | 18.6 (Debian 18.6-1.pgdg12+2) |

> **Evidence binding:** The tested PR source/head SHA is `740a418407c681cdb5e0ca68a5a4f41ed7e76068`. GitHub's `pull_request` event uses a synthetic merge-ref SHA in `GITHUB_SHA`; the two values are recorded separately and must not be conflated. The four named workflows above all report the same PR head SHA. This record supersedes v0.3 for the F-02/F-03 evidence captured on 2026-11-30; v0.3 remains historical and unmodified.

## 1. Terminal exact-head CI results

All required workflows listed above reached terminal `completed/success` on PR head `740a418407c681cdb5e0ca68a5a4f41ed7e76068`.

### 1.1 Persons Module Gates — run 46476062483

All 13 jobs completed successfully, including:
- Foundation build and test.
- Persons merge contract, consumer registry, API contract and architecture boundary.
- Temporary-data retention and security tests.
- Specification lint and SHA256 source checksum verification.
- Disposable E2E and CI enforcement.
- Linux PostgreSQL migrations, IdentityAccess/database integration, restore PoCs and F-03 HTTP runtime identity proof.
- Windows PostgreSQL 18.6 migration test.
- Final Persons CI evidence generation/enforcement.

Relevant job IDs:
- Linux PostgreSQL + Restore + F-03: `142050781136`.
- Windows PostgreSQL migrations: `142050781480`.
- Persons CI evidence: `142057680018`.

### 1.2 Windows Installer + API Service Integration — run 46476062605

The `windows-preview-installer` job (`142050424333`) completed SUCCESS:
- Inno Setup 6 installation: PASS.
- Self-contained system-wide installer build/package: PASS.
- Hosted-runner service install, repair and uninstall exercise: PASS.
- Installer artifact upload: PASS.

This is hosted CI evidence only. It is not proof of installation on the user's physical computers, a production service identity, signed/trusted release, production TLS or multi-client production operation.

### 1.3 CodeQL — run 46476062539

The `codeql-csharp` job (`142050423568`) completed SUCCESS on the same PR head.

### 1.4 Project Charter Owner Gate — run 46476523549

The `project-charter-owner-gate` job (`142052059047`) completed SUCCESS. This is a repository governance/automation gate; it is **not** an authenticated independent Security/Architecture review or a substitute for the designated human reviewer's approval and the owner's formal disposition.

## 2. F-02 — CHECK behavior and logical restore evidence

The Restore PoC step completed SUCCESS in Persons run `46476062483` on the exact PR head above.

| Field | Value |
|---|---|
| Restore artifact | `gate-d-restore-poc-evidence-46476062483-1` |
| Artifact ID | `15404648513` |
| Artifact digest | `sha256:ac6908ce9fa7237c67d31eeccee9961ccca1451fc495d2be1d5dc04ea3858087` |
| Restore script SHA-256 | `3b3fe0e0b5428cea77b8a4aebcccf0cd2e31030cdda9db8cc2f84cd84321dac3` |
| O-20-G catalog artifact ID | `15406250424` |
| O-20-G catalog artifact digest | `sha256:bb5665ce2899f1c9225a8211dd767864c98aae744bf79b795d262e1ce6eb0135` |

- PostgreSQL server: 18.6 (Debian 18.6-1.pgdg12+2).
- Source snapshot: `11|1|0|0|0|13|16` — 11 IdentityAccess tables, one system-settings row, zero accounts, zero sessions, zero security-audit rows, 13 migration-history entries, maximum migration version 16.
- DR-01 through DR-08: **8/8 PASS**.
- CHECK behavior: `CHECKS-source` and `CHECKS-DR01` through `CHECKS-DR07`: **8/8 database targets PASS**.
- Each target passed 15 valid/invalid behavior vectors covering all 14 validated IdentityAccess migration-0003 CHECK constraints. The compound login-attempt digest constraint has negative vectors for both digest columns.
- The probe fixtures ran inside transactions and were rolled back.
- The run-bound evidence records `overallStatus=PASS`, exit code 0 and the exact restore-script SHA-256 above.

**F-02 disposition:** The missing behavior-probe execution is closed for the 14 validated CHECK constraints on the tested source and seven successful restore targets. Scope remains limited to these vectors and the current Infrastructure/IdentityAccess schema. This does not constitute a formal proof for every possible input, every constraint expression over all values, or full business-database restore equivalence. The DDL fingerprint's handling of PostgreSQL CHECK-expression pretty-print differences remains as described in v0.3.

## 3. F-03 — API HTTP runtime identity evidence

The actual API host was started using `WebApplicationFactory<Program>` / ASP.NET Core TestServer. A real HTTP request was sent to `POST /api/v1/identity/login` using the host's Npgsql/EF connections configured for the disposable `runtime_app` LOGIN.

| Field | Value |
|---|---|
| Persons workflow run | `46476062483` |
| Integration job | `142050781136` |
| HTTP integration step | SUCCESS |
| TRX counters | 83 passed / 0 failed / 0 skipped |
| Runtime identity artifact | `gate-d-runtime-identity-http-evidence-46476062483-1` |
| Artifact ID | `15405741144` |
| Artifact digest | `sha256:a5ce20387ef83d70c5365034737e4a59c58248c9480601590189814a94948889` |
| Evidence JSON workflow merge-ref | `251bb2571a1f1d71d3dfb33e49e558ece821b47f` |
| HTTP response | `200 OK` |
| Application name | `MDGsm.Api.F03.HttpE2E` |
| PostgreSQL | 18.6 (Debian 18.6-1.pgdg12+2) |

The JSON and TRX inside the uploaded artifact were downloaded and inspected. Three database writes caused by the successful HTTP login were captured by temporary trigger probes on the marked disposable database:

| Operation | Recorded value | session_user | current_user | Result |
|---|---|---|---|---|
| `identity.sessions` | INSERT | `runtime_app` | `runtime_app` | PASS |
| `identity.login_attempts` | success | `runtime_app` | `runtime_app` | PASS |
| `identity.security_audit_events` | `identity.login.succeeded` | `runtime_app` | `runtime_app` | PASS |

All three observations also recorded the exact expected application name and the same marked disposable database. Matching runtime identity writes: **3/3**. The temporary probe objects were confined to the marked disposable integration-test database.

**F-03 disposition:** The application/API-to-PostgreSQL identity proof is closed for this tested HTTP host and disposable CI environment. It does not prove production credential delivery/provisioning, TLS configuration, connection to the central production database, or runtime identity on a separately installed physical Windows service. Those remain deployment evidence requirements.

## 4. F-02/F-03 conclusions and remaining limits

- The 14 Migration 0003 CHECK constraints now have behavior-level negative/positive vectors on the source and seven restore targets.
- The running API's HTTP login request is demonstrated to use `runtime_app` for the session, login-attempt and security-audit writes.
- The eight logical restore PoCs remain scoped to Infrastructure/IdentityAccess disposable schema. They do not prove WAL archiving, PITR, RPO/RTO, off-site encrypted retention, external key/file restore, global role reconstruction on a clean cluster, AuditSecurity Hash Chain/checkpoint/WORM continuity, or accounting/inventory reconciliation.
- Hosted installer lifecycle success is not physical-device acceptance, a trusted signed release, multi-client deployment or production service/API health.
- Account recovery and canonical AuditSecurity Hash Chain runtime remain unimplemented/unproven as described in the prior review.

## 5. Gate and governance disposition

**Gate D remains OPEN / NOT VERIFIED.**

The current-head Linux and Windows PostgreSQL jobs, Persons gates, Windows preview-installer workflow, CodeQL and Project Charter Owner Gate are all green on PR head `740a418407c681cdb5e0ca68a5a4f41ed7e76068`. This is evidence for the tested code paths and hosted-runner conditions only.

PR #80 remains Draft/open/unmerged. The requested reviewer remains outstanding; no authenticated independent review or final owner acceptance is inferred from CI success or the Project Charter Owner Gate.

No production migration, production backup/restore, production service activation, G1 activation, Posting Release or Go-Live is authorized by this record.

**END — EVD-GATE-D-EXECUTION-001 v0.4**
