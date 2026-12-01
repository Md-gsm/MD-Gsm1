# Gate D Execution Evidence Register — Update 0.5

| Field | Value |
|---|---|
| Record | EVD-GATE-D-EXECUTION-001 |
| Version | 0.5 |
| Updated (UTC) | 2026-11-30T18:11:13.834Z |
| Previous record | EVD v0.4; preserved byte-for-byte in the archive and retained at its original path |
| Repository | `Md-gsm/MD-Gsm1` |
| Pull request | [#80](https://github.com/Md-gsm/MD-Gsm1/pull/80) |
| PR base | `main` |
| Base SHA | `70aa2549dacaf7f665aa683646c69ad6c376f080` |
| Exact tested PR head SHA at Stage 5 capture | `40d0a1129103e1478d7188606e5304f89aa604f7` |
| PR branch comparison at capture | 16 commits ahead / 0 behind |
| PR disposition at capture | Draft / open / unmerged; GitHub mergeable=true |
| Persons workflow merge-ref SHA | `25d5ba5b8e2b9d0327a5de832ead55e6c23cce37` |
| Persons Module Gates | `46479161357` — SUCCESS |
| Windows Installer + API Service Integration | `46479161345` — SUCCESS |
| CodeQL | `46479161383` — SUCCESS |
| Project Charter Owner Gate | `46479161369` and `46479204525` — SUCCESS |
| Linux PostgreSQL | 18.6 (Debian 18.6-1.pgdg12+2) |
| Windows PostgreSQL | Pinned EDB installer `18.6-5`; server reports 18.6 |

> **Evidence binding:** The tested PR source/head SHA is `40d0a1129103e1478d7188606e5304f89aa604f7`. GitHub's `pull_request` event checks out a synthetic merge ref; the Persons restore and F-03 artifacts record `25d5ba5b8e2b9d0327a5de832ead55e6c23cce37`. These values are different and are recorded separately. Each named workflow's run metadata binds to PR #80 head `40d0a1129103e1478d7188606e5304f89aa604f7` and base `70aa2549dacaf7f665aa683646c69ad6c376f080`.

## 1. Stage 5 — terminal exact-head CI results

Stage 5 is **COMPLETE** for PR head `40d0a1129103e1478d7188606e5304f89aa604f7`.

- GitHub commit check-runs: **18/18 SUCCESS**, zero failures and zero pending checks at final capture.
- Persons Module Gates run `46479161357`: all 12 jobs completed SUCCESS.
- Windows Installer + API Service Integration run `46479161345`: SUCCESS.
- CodeQL run `46479161383`: SUCCESS.
- Project Charter Owner Gate runs `46479161369` and `46479204525`: both SUCCESS. The second was a duplicate event for the same PR head; it does not represent an independent review.
- No workflow result from an earlier PR head is substituted for these exact-head results.

### 1.1 Persons Module Gates — run 46479161357

All 12 named jobs reached terminal SUCCESS:

- `foundation-build-test` — job `142061439625`.
- `persons-spec-lint` — job `142061439645`; includes source checksum verification and validation that `SHA256SUMS.txt` matches tracked files.
- `persons-architecture-boundary` — job `142061439668`.
- `persons-api-contract` — job `142061439738`.
- `persons-e2e-disposable` — job `142061439782`.
- `persons-consumer-registry` — job `142061439810`.
- `persons-postgres-migrations` — job `142061439828`.
- `persons-postgres-windows-migrations` — job `142061439128`.
- `persons-merge-contract` — job `142061439563`.
- `persons-ci-enforcement-test` — job `142061439859`.
- `persons-temporary-data-retention` — job `142061439899`.
- `persons-security-tests` — job `142061439907`.

The Persons CI evidence artifact is `persons-ci-evidence-46479161357-1`, artifact ID `15407068489`, digest `sha256:13d39e22cbe02f8937eed92aa2bdb54b71bfe2b023fb48502b5e25dd2f850f3f`. Its JSON reports 12 PASS / 0 FAIL / 0 SKIP / 0 UNKNOWN gate outcomes and **276 passed / 0 failed / 0 skipped** tests. The artifact records workflow merge-ref `25d5ba5b8e2b9d0327a5de832ead55e6c23cce37`, run `46479161357`, and the tested PR head is recorded separately above.

### 1.2 Windows PostgreSQL 18 migration proof

The `persons-postgres-windows-migrations` job (`142061439128`) completed SUCCESS in run `46479161357`.

The inspected job log records:

- Downloaded the pinned EDB PostgreSQL installer `18.6-5`; installer checksum verification completed before installation.
- Installed the Windows PostgreSQL server and command-line tools using a protected option file.
- Server version check: **PostgreSQL 18.6**.
- Test database: `mdgsm_ci_disposable_46479161357_1`, marked as disposable.
- The application-owned migration runner connected as `migration_runner`; effective schema owner was `mdgsm_schema_owner`.
- First migration execution: **13 newly applied**, 0 previously applied; versions `1,2,3,4,5,6,7,8,12,13,14,15,16`.
- Second execution: **0 newly applied**, 13 previously applied. Checksum history/idempotence validation passed.
- The seeded Migration 0016 archive parity/immutability integration proof passed: **1 test passed, 0 failed**.
- Final job output explicitly reports PASS for PostgreSQL 18 on Windows, EDB installer checksum, disposable database marker, application-owned migrations, checksum history and second-run idempotence.

This proves the hosted Windows CI path using the pinned installer and disposable database. It is not a test on the user's physical computers or a production database.

### 1.3 Windows installer and API Service integration — run 46479161345

The `windows-preview-installer` job (`142061439115`) completed SUCCESS on the same PR head:

- Inno Setup 6 install: PASS.
- Self-contained, system-wide installer build/package: PASS.
- Hosted-runner service install, repair and uninstall: PASS.
- Installer artifact upload: PASS.

Artifact: `MD-Gsm-Windows-Installer-v0.3.0`, ID `15406358287`, size 82,268,076 bytes, digest `sha256:338ce1e49aca184bf15f5806d79bbc0613901b524d3b629625bc1357ac861cd7`.

This is a hosted-runner integration result only. It does not certify a signed/trusted production release or deployment acceptance on physical customer systems.

### 1.4 CodeQL — run 46479161383

The `codeql-csharp` job (`142061437867`) completed SUCCESS on PR head `40d0a1129103e1478d7188606e5304f89aa604f7`; both Release build and CodeQL analysis steps completed successfully.

### 1.5 Project Charter Owner Gate

The `project-charter-owner-gate` job completed SUCCESS in run `46479161369` (job `142061438368`) and duplicate run `46479204525` (job `142061597861`). This is repository governance automation only; it is **not** an authenticated independent Security/Architecture review or final owner disposition.

## 2. F-02 — CHECK behavior and logical restore evidence

The Restore PoC step completed SUCCESS in Persons run `46479161357`. The artifact was downloaded and inspected.

| Field | Value |
|---|---|
| Restore artifact | `gate-d-restore-poc-evidence-46479161357-1` |
| Artifact ID | `15407296136` |
| Artifact digest | `sha256:78727b9ecacda9a2a2c5d0324fd5a9aceaf1a04f8cf79fb75e703732f0a3decd` |
| Restore script SHA-256 | `3b3fe0e0b5428cea77b8a4aebcccf0cd2e31030cdda9db8cc2f84cd84321dac3` |
| O-20-G catalog artifact ID | `15406692420` |
| O-20-G catalog artifact digest | `sha256:a5fce68556a960f9eda44c8def101238ac5be6ac5fcc4f433ad7b82b9e54e543` |
| Workflow run | `46479161357`, attempt 1 |
| Artifact workflow merge-ref | `25d5ba5b8e2b9d0327a5de832ead55e6c23cce37` |

- PostgreSQL server: 18.6 (Debian 18.6-1.pgdg12+2).
- Source snapshot: `11|1|0|0|0|13|16` — 11 IdentityAccess tables, one system-settings row, zero accounts, zero sessions, zero security-audit rows, 13 migration-history entries, maximum migration version 16.
- DR-01 through DR-08: **8/8 PASS**.
- CHECK behavior: `CHECKS-source` and `CHECKS-DR01` through `CHECKS-DR07`: **8/8 database targets PASS**.
- Each target passed 15 valid/invalid behavior vectors covering all 14 validated IdentityAccess migration-0003 CHECK constraints. The compound login-attempt digest constraint has negative vectors for both digest columns.
- Fixture/probe writes were transaction-scoped and rolled back.
- Evidence JSON reports `overallStatus=PASS`, exit code 0.

**F-02 disposition:** Behavior-level execution is evidenced for the 14 validated CHECK constraints on the tested source and seven successful restore targets. This does not prove every possible input value, all constraint expression semantics, or full business-database recovery equivalence. The DDL fingerprint's exclusion of CHECK expression text remains a known limitation; see the prior reviewed scope in EVD v0.4.

## 3. F-03 — API HTTP runtime identity evidence

The F-03 artifact and its TRX were downloaded and inspected.

| Field | Value |
|---|---|
| Persons workflow run | `46479161357` |
| Integration job | `142061439828` |
| Runtime identity artifact | `gate-d-runtime-identity-http-evidence-46479161357-1` |
| Artifact ID | `15405808662` |
| Artifact digest | `sha256:458b58fae752900f23e0a93606eb9eb9684117b0c5e8ca5176c902739d37f9b4` |
| Evidence JSON workflow merge-ref | `25d5ba5b8e2b9d0327a5de832ead55e6c23cce37` |
| TRX counters | **83 passed / 0 failed / 0 skipped** |
| HTTP response | `200 OK` |
| Application name | `MDGsm.Api.F03.HttpE2E` |
| PostgreSQL | 18.6 (Debian 18.6-1.pgdg12+2) |

The actual API host was started with `WebApplicationFactory<Program>` / ASP.NET Core TestServer. A real HTTP request was sent to `POST /api/v1/identity/login` using the host's Npgsql/EF connections configured for the disposable `runtime_app` LOGIN.

Three database writes caused by the successful HTTP login were observed on the marked disposable database:

| Operation | Recorded value | session_user | current_user | Result |
|---|---|---|---|---|
| `identity.sessions` | INSERT | `runtime_app` | `runtime_app` | PASS |
| `identity.login_attempts` | success | `runtime_app` | `runtime_app` | PASS |
| `identity.security_audit_events` | `identity.login.succeeded` | `runtime_app` | `runtime_app` | PASS |

All three observations also recorded the expected application name and same marked disposable database. Matching runtime identity writes: **3/3**. Temporary probe objects were confined to the marked disposable integration-test database.

**F-03 disposition:** API-to-PostgreSQL runtime identity is proven for the tested HTTP host and disposable CI environment. This does not prove production credential delivery/provisioning, TLS configuration, central production database connectivity, or the runtime identity of a separately installed Windows service.

## 4. Remaining Gate D scope and limitations

- The eight logical restore PoCs remain scoped to Infrastructure/IdentityAccess disposable schema. They do not prove WAL archiving, PITR, RPO/RTO, off-site encrypted retention, external key/file restore, global role reconstruction on a clean cluster, AuditSecurity Hash Chain/checkpoint/WORM continuity, or accounting/inventory reconciliation.
- Hosted installer lifecycle success is not physical-device acceptance, a trusted signed release, multi-client deployment or production service/API health.
- Account recovery and canonical AuditSecurity Hash Chain runtime remain unimplemented/unproven as described in the prior review.
- No production credential provisioning/delivery, TLS acceptance or separately installed Windows service identity was exercised in this Stage 5 CI run.

## 5. Gate and independent-review disposition

**Gate D remains OPEN / NOT VERIFIED.**

PR #80 remains Draft/open/unmerged. The requested reviewer remains `mrdeljoe4`; no submitted authenticated independent Security/Architecture review was present at the Stage 5 evidence capture. The Project Charter Owner Gate is automation and does not replace that review or final owner acceptance.

No production migration, production backup/restore, production service activation, G1 activation, Posting Release or Go-Live is authorized by this record.

## 6. Archive lineage

- EVD v0.4 source: `docs/operations/evidence/EVD-GATE-D-EXECUTION-001_v0.4.md`.
- Byte-identical archive: `docs/operations/evidence/archive/EVD-GATE-D-EXECUTION-001_v0.4_pre-update_20261130T181113Z.md`.
- Backup metadata: `docs/operations/evidence/archive/EVD-GATE-D-EXECUTION-001_v0.4_pre-update_20261130T181113Z_backup-metadata.md`.
- Source Git blob SHA: `0df147ea9a7b8061abc16590f2a20a23daf6cb90`.
- Source SHA-256: `af4ed93db8660a51f3353ccfc73943d780f67a44251a03934bcdf97facb714ae`.
- `SHA256SUMS.txt` includes the v0.4 original, archived v0.4 copy, backup metadata and this v0.5 record.

This v0.5 document records the completed Stage 5 run on PR head `40d0a1129103e1478d7188606e5304f89aa604f7`. A later documentation-only commit that publishes this record is a separate PR head; its own required CI must be checked before Stage 6 review/merge readiness is decided.

**END — EVD-GATE-D-EXECUTION-001 v0.5**
