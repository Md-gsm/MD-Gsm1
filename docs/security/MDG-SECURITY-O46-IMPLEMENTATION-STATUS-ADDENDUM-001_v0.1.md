# O-46 — Implementation Status and Remaining Verification Addendum

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001 |
| Version / date | 0.1 / 2026-12-04 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft |
| Source branch | security/o20-o21-final-closure |
| Governing authority | O-46 implementation authorization dated 2026-12-04, plus the same-day Owner membership authorization addendum |
| Status | SOURCE CANDIDATE — NOT HARDWARE-VERIFIED, NOT PRODUCTION-READY, NOT RELEASE-AUTHORIZED |

## 1. Scope implemented in source candidate

This candidate is bounded to the two owner-approved PostgreSQL principals, the two fixed O-46 routines, their effective ACL boundary, the dedicated C# executor adapter, and disposable PostgreSQL 18 proof.

### 1.1 PostgreSQL

- Standalone Maintenance SQL resource `scripts/maintenance/o46-fixed-routines.sql` (associated with the reserved logical slot 0017, but not a migration file) contains exactly two fixed-signature functions: identity_bootstrap.issue_initial_owner_challenge_v1(...) and identity_bootstrap.claim_initial_product_owner_v1(...).
- Both functions are SECURITY DEFINER, VOLATILE, owned by mdgsm_identity_bootstrap_fn_owner, use fixed search_path = pg_catalog, pg_temp, fully qualify non-catalog relations, and contain no dynamic SQL or caller-selected identifiers.
- Issue recomputes canonical Issue fingerprint v1 inside PostgreSQL, serializes operations by InstallationId, enforces an exact request replay, revokes a prior pending Challenge before replacement, and persists only the 32-byte verifier digest.
- Claim receives only the Challenge digest, recomputes Claim fingerprint v1 in PostgreSQL, serializes by InstallationId, checks exact SID/purpose/Challenge binding and DB-clock expiry, and atomically writes Account, consumed Challenge, immutable Owner binding, append-only receipt and secret-free audit event.
- Exact committed retry returns COMMITTED_MATCH; changed payload or Challenge proof is rejected.
- The canonical Migration 0017 registry row remains `RESERVED — SQL NOT AUTHORIZED`, and no file exists under `database/migrations/0017_...sql`. The standalone routine resource is installed only through the separate Maintenance operation, never from API startup or the normal migration runner.

### 1.2 Role and ACL boundary

- Provision creates or exact-match verifies only the two approved NOLOGIN / NOINHERIT / non-elevated O-46 roles. It gives the Function Owner the fixed column-level ACL delta and leaves Executor dormant.
- Install creates/replaces the two fixed functions under transaction-local SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner, revokes PUBLIC/API/runtime execute, grants schema USAGE and exact function EXECUTE to Executor, and leaves Executor NOLOGIN with zero membership edges.
- `ActivateExecutor` is a separate, explicit local Maintenance operation. It verifies the exact two-routine/ACL boundary, unchanged API-to-runtime membership, no pre-existing Owner state, no live API database sessions, and no direct Executor relation privileges; only then does it create the one approved API-to-Executor edge with INHERIT FALSE, SET TRUE, ADMIN FALSE. Provision and Install do not create this edge. The activation script itself is not a feature endpoint or normal migration.
- The pre-existing API-to-runtime membership is expected to remain INHERIT TRUE, SET FALSE, ADMIN FALSE.
- Executor remains NOLOGIN, non-inheriting, has no table/column/sequence privileges, no ownership and no membership edges. API has no direct schema USAGE or direct function EXECUTE.
- PostgreSQL's SET membership attribute permits SET ROLE as well as SET LOCAL ROLE; PostgreSQL cannot make the grant "SET LOCAL only". The C# adapter uses transaction-local SET LOCAL ROLE and checks identity restoration, but the wider API-process threat model must explicitly accept and independently review this capability on the shared API LOGIN.
- The explicit Owner authorization on 2026-12-04 is implemented as one separately activated SET-only capability. PostgreSQL SET grants are not LOCAL-only; the application uses only `SET LOCAL ROLE`. This does not authorize any third principal, production provisioning, or any other membership/privilege.
- Revoke independently requires one reconciled immutable Owner binding + receipt, no unconsumed Challenge and drained API database sessions. It removes the API-to-Executor SET membership, Executor schema USAGE and EXECUTE on both routines. VerifyRevocation is a separate read-only operation.

### 1.3 C# and test source

- O46PostgresRoutineExecutor derives SHA-256 of the in-memory raw Challenge and sends only the digest as p_challenge_digest; both raw and derived buffers are zeroed after use.
- The executor retains the dedicated one-connection pool, loopback-only target, READ COMMITTED, transaction-local role switch, identity checks and fail-closed pool disposal on unknown/reset failures.
- Disposable PostgreSQL tests install the actual 0003/0010 schema and actual fixed-function Maintenance SQL source. The current candidate adds a negative proof that Provision + Install leave Executor dormant before the separate ActivateExecutor operation, then verifies activation and post-claim revocation. Test source covers canonical Issue fingerprint rejection, concurrent Issue/Claim, exact replay, altered Challenge proof, server-clock expiry, Issue rollback, role reset and ACL boundaries. A client-side lost-ack fault is simulated after a successful database call and reconciled with an exact retry; it is not a transport-level or process-restart fault injection.
- The dedicated PostgreSQL 18.6 CI workflow passed on exact PR source commit `67fc50fcf7c360d787c3ee43e24e1f4882a0a137`. The subsequent changes separating dormant Install from explicit ActivateExecutor, extending the lost-ack test, updating the Windows migration guard, and revising this record are new source changes; their exact-head CI results are pending.

## 2. Remaining blockers — explicitly not complete

1. **CNG key provisioning and DACL proof:** current code opens and validates two existing Microsoft Platform Crypto Provider machine keys; it does not create, rotate or finalize their ACLs. The current DACL validator checks the protected two-ACE Service/SYSTEM SID boundary and key metadata, but it does not prove a provider-specific minimum access mask for signing/decryption. Do not guess an NCrypt access mask or substitute file-object rights. A target Windows Server + TPM PoC must establish supported key-creation properties and operation rights, then pass an independent ACL review before provisioning code can safely claim least privilege.
2. **TPM NV index provisioning:** current adapter only reads/increments a pre-existing, pinned counter. It does not call NV_DefineSpace. The actual NV index number, TPM Name and attributes are configuration-supplied; there is no approved fixed index enrollment record yet. Defining an index requires TPM hierarchy authorization. The current GetOwnerHierarchyAuthorization() deliberately throws NotSupportedException, and no approved custody/interactive-entry mechanism for the TPM Owner authorization is selected. Assuming an empty OwnerAuth or retrieving it from an undocumented/local registry location is not an acceptable workaround.
3. **Encrypted NV authorization file:** the provider only reads tpm-nv-auth.o46 and can create an encrypted envelope in memory. It does not atomically create the file, verify its inherited Service/SYSTEM file DACL, handle power-loss cleanup, or define rotation/backup/restore rejection. This file lifecycle depends on the approved CNG wrapping-key and NV-index provisioning sequence.
4. Restart-safe journal recovery: current journal/coordinator explicitly suspends an operation when its persisted ServiceInstanceId belongs to a previous service process. A process-restart recovery path is not yet implemented. No claim may be made that unknown Commit recovery survives service restart.
5. Full Windows end-to-end proof: SID/LUID/TokenSessionId authentication and Named Pipe components exist, but no exact-head Windows run has yet proven Wizard → Named Pipe → token binding → Coordinator → actual PostgreSQL 18 → immutable Owner binding on the designated Windows host.
6. **Unknown Commit fault injection:** the candidate test source now simulates an acknowledgement drop immediately after a real PostgreSQL routine call completes, races a second exact request, and verifies exact retry. This is a client-side fault injection, not a network proxy fault, process termination, Windows Service restart or proof of recovery after restart. Those remain untested.
7. Signed Maintenance bundle: checked-in PowerShell/SQL operations are source scaffolding. They do not yet constitute the signed/versioned package required by the approved Maintenance contract and do not implement detached-signature trust-anchor/revocation validation or release provenance verification.

## 3. Execution boundary

- No live or production database was contacted or changed.
- No production role, membership, ACL, routine, credential or migration was provisioned.
- No real CNG key or TPM NV index was created.
- No real encrypted NV authorization file was provisioned.
- No service, API listener, Named Pipe or Wizard path was activated for production.
- No Owner Account was created.
- No merge, Go-Live or release authorization is implied.

## 4. Required next evidence

1. Run PostgreSQL 18.6 CI on the current exact source head after the new dormant/activation lifecycle and Claim rollback/lost-ack tests; remediate any failures. The previous Windows Persons migration guard was stale: it expected 14 migrations, but the application runner actually applied 15 (`1,2,3,4,5,6,7,8,10,12,13,14,15,16,18`). The source now expects 15 and history `15|18`; rerun is pending.
2. Complete signed Maintenance package construction and independent ACL/function-definition review.
3. Implement and test TPM/CNG/NV provisioning and protected-file lifecycle on the designated Windows/TPM hardware.
4. Close restart-safe journal recovery with exact same-operation recovery and real unknown-commit fault injection.
5. Run exact-head Windows E2E against actual Named Pipe, Windows token identities, CNG/TPM hardware and PostgreSQL; preserve redacted evidence.
6. Obtain independent Security/Architecture review and only then return to the Owner-controlled release gates.

Disposition: the work represented here is a bounded implementation candidate, not a completed or releasable O-46 feature.

## 5. CI evidence captured on 2026-12-04 (historical exact-head checkpoint)

The following results belong to the exact PR source commit `eb14bcb8001f8fb709d0969d7084541818347d1b`; they are not claims about hardware production readiness.

| Workflow / gate | Run / job | Result | Scope |
|---|---|---|---|
| O-46 PostgreSQL 18.6 Executor integration proof | Run `47345952872`, job `145085577802` | PASS | Real 0003/0010 schema + fixed O-46 Maintenance routines; five C# integration/validation tests; exact and altered replay; concurrent Issue/Claim; DB-clock expiry; Issue rollback; one immutable Account/Binding/Receipt/Audit; ACL/role verification; post-claim Executor revocation and verification |
| O-46 Windows durable PREPARED Journal proof | Run `47345952889`, job `145085579317` | PASS | Fourteen Windows journal-file tests. This is not a TPM hardware test or full Wizard/Named Pipe/PostgreSQL E2E. A PREPARED operation from a previous service instance remains deliberately suspended. |
| Project Charter Owner Gate | Run `47345952882` | PASS | Owner-gate workflow only |
| Persons spec lint, API contract, consumer registry, CI enforcement, foundation build, security tests, retention, architecture boundary, E2E disposable and merge contract | Run `47345952934` | PASS | These jobs completed successfully on the same head |
| Persons PostgreSQL migration/restore PoCs | Run `47345952934`, job `145085819543` | FAIL | DR-04 schema-only restore still asserted 11 `identity` base tables; current schema has 14 following Migration 0010. The restore job had passed DR-01 through DR-03. A narrowly scoped test expectation correction to 14 is included in the following source commit; it must pass in its rerun before the PR is green. |
| Windows Installer/API Service integration and CodeQL | Runs `47345952897` and `47345952949` | IN PROGRESS at last status poll | No final conclusion was available at the time this addendum was written. |

The PostgreSQL run log records five of five `O46PostgresRoutineExecutorTests` passing. The Windows journal log records fourteen of fourteen tests passing. Neither run provisions or validates a real TPM NV index, machine CNG key or encrypted NV authorization file, nor does either prove cross-process restart recovery.

The earlier DR-04 Linux restore guard correction (11 → 14 identity tables) is already present. A separate Windows application-migration guard correction (14 → 15 applied migrations, history 14|18 → 15|18) is included in the current unverified source candidate. These are test-harness corrections, not changes to business/schema semantics.

**CI disposition:** the O-46 PostgreSQL integration proof, Windows Journal unit proof, Windows Installer/API integration and CodeQL passed at the recorded checkpoint. Persons Gate failed only on the stale migration-count assertion; the correction is in the current candidate but not yet rerun. None of those results is evidence of TPM hardware provisioning or full O-46 E2E.
## 6. Exact-head CI checkpoint — 2026-12-04

At source commit `67fc50fcf7c360d787c3ee43e24e1f4882a0a137`, the following PR checks completed:

| Workflow | Result | Scope / remaining limit |
|---|---|---|
| O-46 PostgreSQL 18.6 Executor integration proof | PASS | Real routines; 5/5 executor integration/validation tests; exact and altered replay; concurrent Issue/Claim; expiry; rollback; immutable Account/Binding/Receipt/Audit; ACL/role proof and post-claim revocation |
| O-46 Windows durable PREPARED Journal proof | PASS | 14/14 Windows Journal-file tests; not a TPM hardware or complete Wizard/Named Pipe/PostgreSQL test; previous-service-instance PREPARED operations remain intentionally suspended |
| Windows Installer + API Service Integration | PASS | Build/installer integration on the hosted Windows runner; not a TPM provisioning test |
| CodeQL | PASS | Static analysis only |
| Project Charter Owner Gate | PASS | Owner-gate workflow only |
| Persons Module Gates | FAIL — one sub-job at checkpoint | Windows PostgreSQL migration runner successfully applied 15 migrations (`1,2,3,4,5,6,7,8,10,12,13,14,15,16,18`), but its PowerShell guard still expected 14 and migration history `14|18`. The test guard—not a failed migration—caused the failure. The current source candidate updates the expected count to 15 and history to `15|18`; rerun is pending. All other Persons jobs passed at that checkpoint. |

The Windows migration job's log shows the application-owned migration run completed successfully with `newlyApplied=15`, `previouslyApplied=0`, and the listed versions. Its only failure was the stale expectation in `scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1`.

## 7. Remaining blockers

The latest source does **not** claim complete O-46 technical acceptance. Real Microsoft Platform Crypto Provider key creation and key-DACL ACL proof, real TPM NV index definition/authorization, atomic creation/protection of `tpm-nv-auth.o46`, and hardware power-loss/restart testing have not been implemented or executed. The current service registration deliberately opens only previously provisioned keys/indexes. The exact API-to-Executor membership is now split into its own source-level ActivateExecutor operation, but release signing/trust-anchor verification is not complete.

Cross-process restart recovery also remains open: the current durable journal binds recovery to `ServiceInstanceId` and suspends PREPARED state written by a prior service instance. The newly added lost-ack test models an acknowledgement drop after the routine call has returned successfully; database exact replay is not proof that a lost Commit acknowledgement can be reconciled after process restart. Full Wizard → Named Pipe → token SID/LUID/TokenSessionId → Coordinator → PostgreSQL → immutable Binding E2E and independent security review remain required.

**Current source status at commit `6f3da99e92a023bd19c96498ad951f04d22b916a`:** Provision → Install (dormant) → ActivateExecutor → Claim → Reconcile → Revoke passed the exact-head O-46 PostgreSQL workflow. Claim rollback and deterministic client-side lost-ack/replay tests also passed. The Persons Windows migration runner, CodeQL, Windows Installer/API integration and Windows Journal workflows were separately checked; Windows Installer/API, CodeQL and Windows Journal passed, while Persons Windows migration restore was still in progress when this record was last polled. PR #92 remains Draft, open and unmerged.

## 8. Hardware provisioning decision gates

The remaining hardware work is not blocked by coding effort alone; two security contracts require a target-hardware proof and an explicit, reviewed custody decision:

- **CNG key ACL contract:** Microsoft documents the persistent-key NCRYPT_SECURITY_DESCR_PROPERTY and the security-information flags used to retrieve/set it, but that is not itself a provider-specific mapping from ACE masks to NCryptSignHash / RSA decrypt permissions. The Platform Crypto Provider implementation must be tested on the designated Windows Server/TPM hardware. Do not use FILE_GENERIC_*, FILE_ALL_ACCESS, or GENERIC_ALL as an assumed CNG key-rights mapping. See the [Microsoft Key Storage Property Identifiers](https://learn.microsoft.com/en-us/windows/win32/seccng/key-storage-property-identifiers) and [NCryptSetProperty](https://learn.microsoft.com/en-us/windows/win32/api/ncrypt/nf-ncrypt-ncryptsetproperty) contracts.
- **TPM Owner hierarchy authorization:** defining the NV index needs an authorized TPM hierarchy command. The Microsoft TSS.MSR counter sample explicitly notes that a Windows-provisioned TPM may have a non-default Owner authorization; this project has not approved where that authorization is obtained, how it is entered, how it is held in memory, or how it is cleared. The sample is useful evidence of the prerequisite, not authorization to read registry secrets or change TPM ownership. See the [Microsoft TSS.MSR NV counter sample](https://github.com/microsoft/TSS.MSR/blob/main/TSS.NET/Samples/NV/Program.cs).
- **Provisioning release prerequisites:** before a provisioning implementation can be marked complete, freeze the selected TPM index/Name/attributes, approve the Owner-auth custody method and fallback behavior, prove creation and read-back on target hardware, create the NV authorization envelope without writing plaintext, verify file ACL/atomicity/recovery, and prove that the two CNG keys are non-exportable and restricted to the exact Service/SYSTEM DACL.
- **Negative cases:** a pre-existing different NV Name, wrong attributes, duplicate index, wrong CNG provider, exportable key, unexpected ACE, inherited/broad file ACL, reparse-point file, corrupted envelope, lost TPM, TPM clear/reset, and power interruption must all fail closed. No auto-undefine, auto-recreate, key rotation, credential fallback or silent migration is allowed.

These gates remain within the Product Owner's source-implementation authorization, but no production TPM action, live credential lookup, production key/index creation, or Go-Live is authorized by this record.
## 9. CI result after the lifecycle/rollback changes

On commit `1ace8c75d91c27739295d187bc7a3961fa1c08e6`, the O-46 PostgreSQL workflow failed at `scripts/ci/o46_executor_invoker_test.sql:226`. The server log reports `syntax error at or near "$"` for the post-Rollback role-restoration assertion because the generated block delimiter was truncated to `DO $ ... $;`. The provisioning, dormant-state assertion, separate ActivateExecutor step, real Issue rollback and full Claim-in-transaction rollback statements before that final assertion executed without a reported SQL failure. The failure is isolated to the SQL test harness delimiter, not the fixed routine definitions or the activation membership.

The correction uses a named dollar-quote delimiter (`$claim_rollback# O-46 — Implementation Status and Remaining Verification Addendum

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001 |
| Version / date | 0.1 / 2026-12-04 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft |
| Source branch | security/o20-o21-final-closure |
| Governing authority | O-46 implementation authorization dated 2026-12-04, plus the same-day Owner membership authorization addendum |
| Status | SOURCE CANDIDATE — NOT HARDWARE-VERIFIED, NOT PRODUCTION-READY, NOT RELEASE-AUTHORIZED |

## 1. Scope implemented in source candidate

This candidate is bounded to the two owner-approved PostgreSQL principals, the two fixed O-46 routines, their effective ACL boundary, the dedicated C# executor adapter, and disposable PostgreSQL 18 proof.

### 1.1 PostgreSQL

- Standalone Maintenance SQL resource `scripts/maintenance/o46-fixed-routines.sql` (associated with the reserved logical slot 0017, but not a migration file) contains exactly two fixed-signature functions: identity_bootstrap.issue_initial_owner_challenge_v1(...) and identity_bootstrap.claim_initial_product_owner_v1(...).
- Both functions are SECURITY DEFINER, VOLATILE, owned by mdgsm_identity_bootstrap_fn_owner, use fixed search_path = pg_catalog, pg_temp, fully qualify non-catalog relations, and contain no dynamic SQL or caller-selected identifiers.
- Issue recomputes canonical Issue fingerprint v1 inside PostgreSQL, serializes operations by InstallationId, enforces an exact request replay, revokes a prior pending Challenge before replacement, and persists only the 32-byte verifier digest.
- Claim receives only the Challenge digest, recomputes Claim fingerprint v1 in PostgreSQL, serializes by InstallationId, checks exact SID/purpose/Challenge binding and DB-clock expiry, and atomically writes Account, consumed Challenge, immutable Owner binding, append-only receipt and secret-free audit event.
- Exact committed retry returns COMMITTED_MATCH; changed payload or Challenge proof is rejected.
- The canonical Migration 0017 registry row remains `RESERVED — SQL NOT AUTHORIZED`, and no file exists under `database/migrations/0017_...sql`. The standalone routine resource is installed only through the separate Maintenance operation, never from API startup or the normal migration runner.

### 1.2 Role and ACL boundary

- Provision creates or exact-match verifies only the two approved NOLOGIN / NOINHERIT / non-elevated O-46 roles. It gives the Function Owner the fixed column-level ACL delta and leaves Executor dormant.
- Install creates/replaces the two fixed functions under transaction-local SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner, revokes PUBLIC/API/runtime execute, grants schema USAGE and exact function EXECUTE to Executor, and leaves Executor NOLOGIN with zero membership edges.
- `ActivateExecutor` is a separate, explicit local Maintenance operation. It verifies the exact two-routine/ACL boundary, unchanged API-to-runtime membership, no pre-existing Owner state, no live API database sessions, and no direct Executor relation privileges; only then does it create the one approved API-to-Executor edge with INHERIT FALSE, SET TRUE, ADMIN FALSE. Provision and Install do not create this edge. The activation script itself is not a feature endpoint or normal migration.
- The pre-existing API-to-runtime membership is expected to remain INHERIT TRUE, SET FALSE, ADMIN FALSE.
- Executor remains NOLOGIN, non-inheriting, has no table/column/sequence privileges, no ownership and no membership edges. API has no direct schema USAGE or direct function EXECUTE.
- PostgreSQL's SET membership attribute permits SET ROLE as well as SET LOCAL ROLE; PostgreSQL cannot make the grant "SET LOCAL only". The C# adapter uses transaction-local SET LOCAL ROLE and checks identity restoration, but the wider API-process threat model must explicitly accept and independently review this capability on the shared API LOGIN.
- The explicit Owner authorization on 2026-12-04 is implemented as one separately activated SET-only capability. PostgreSQL SET grants are not LOCAL-only; the application uses only `SET LOCAL ROLE`. This does not authorize any third principal, production provisioning, or any other membership/privilege.
- Revoke independently requires one reconciled immutable Owner binding + receipt, no unconsumed Challenge and drained API database sessions. It removes the API-to-Executor SET membership, Executor schema USAGE and EXECUTE on both routines. VerifyRevocation is a separate read-only operation.

### 1.3 C# and test source

- O46PostgresRoutineExecutor derives SHA-256 of the in-memory raw Challenge and sends only the digest as p_challenge_digest; both raw and derived buffers are zeroed after use.
- The executor retains the dedicated one-connection pool, loopback-only target, READ COMMITTED, transaction-local role switch, identity checks and fail-closed pool disposal on unknown/reset failures.
- Disposable PostgreSQL tests install the actual 0003/0010 schema and actual fixed-function Maintenance SQL source. The current candidate adds a negative proof that Provision + Install leave Executor dormant before the separate ActivateExecutor operation, then verifies activation and post-claim revocation. Test source covers canonical Issue fingerprint rejection, concurrent Issue/Claim, exact replay, altered Challenge proof, server-clock expiry, Issue rollback, role reset and ACL boundaries. A client-side lost-ack fault is simulated after a successful database call and reconciled with an exact retry; it is not a transport-level or process-restart fault injection.
- The dedicated PostgreSQL 18.6 CI workflow passed on exact PR source commit `67fc50fcf7c360d787c3ee43e24e1f4882a0a137`. The subsequent changes separating dormant Install from explicit ActivateExecutor, extending the lost-ack test, updating the Windows migration guard, and revising this record are new source changes; their exact-head CI results are pending.

## 2. Remaining blockers — explicitly not complete

1. **CNG key provisioning and DACL proof:** current code opens and validates two existing Microsoft Platform Crypto Provider machine keys; it does not create, rotate or finalize their ACLs. The current DACL validator checks the protected two-ACE Service/SYSTEM SID boundary and key metadata, but it does not prove a provider-specific minimum access mask for signing/decryption. Do not guess an NCrypt access mask or substitute file-object rights. A target Windows Server + TPM PoC must establish supported key-creation properties and operation rights, then pass an independent ACL review before provisioning code can safely claim least privilege.
2. **TPM NV index provisioning:** current adapter only reads/increments a pre-existing, pinned counter. It does not call NV_DefineSpace. The actual NV index number, TPM Name and attributes are configuration-supplied; there is no approved fixed index enrollment record yet. Defining an index requires TPM hierarchy authorization. The current GetOwnerHierarchyAuthorization() deliberately throws NotSupportedException, and no approved custody/interactive-entry mechanism for the TPM Owner authorization is selected. Assuming an empty OwnerAuth or retrieving it from an undocumented/local registry location is not an acceptable workaround.
3. **Encrypted NV authorization file:** the provider only reads tpm-nv-auth.o46 and can create an encrypted envelope in memory. It does not atomically create the file, verify its inherited Service/SYSTEM file DACL, handle power-loss cleanup, or define rotation/backup/restore rejection. This file lifecycle depends on the approved CNG wrapping-key and NV-index provisioning sequence.
4. Restart-safe journal recovery: current journal/coordinator explicitly suspends an operation when its persisted ServiceInstanceId belongs to a previous service process. A process-restart recovery path is not yet implemented. No claim may be made that unknown Commit recovery survives service restart.
5. Full Windows end-to-end proof: SID/LUID/TokenSessionId authentication and Named Pipe components exist, but no exact-head Windows run has yet proven Wizard → Named Pipe → token binding → Coordinator → actual PostgreSQL 18 → immutable Owner binding on the designated Windows host.
6. **Unknown Commit fault injection:** the candidate test source now simulates an acknowledgement drop immediately after a real PostgreSQL routine call completes, races a second exact request, and verifies exact retry. This is a client-side fault injection, not a network proxy fault, process termination, Windows Service restart or proof of recovery after restart. Those remain untested.
7. Signed Maintenance bundle: checked-in PowerShell/SQL operations are source scaffolding. They do not yet constitute the signed/versioned package required by the approved Maintenance contract and do not implement detached-signature trust-anchor/revocation validation or release provenance verification.

## 3. Execution boundary

- No live or production database was contacted or changed.
- No production role, membership, ACL, routine, credential or migration was provisioned.
- No real CNG key or TPM NV index was created.
- No real encrypted NV authorization file was provisioned.
- No service, API listener, Named Pipe or Wizard path was activated for production.
- No Owner Account was created.
- No merge, Go-Live or release authorization is implied.

## 4. Required next evidence

1. Run PostgreSQL 18.6 CI on the current exact source head after the new dormant/activation lifecycle and Claim rollback/lost-ack tests; remediate any failures. The previous Windows Persons migration guard was stale: it expected 14 migrations, but the application runner actually applied 15 (`1,2,3,4,5,6,7,8,10,12,13,14,15,16,18`). The source now expects 15 and history `15|18`; rerun is pending.
2. Complete signed Maintenance package construction and independent ACL/function-definition review.
3. Implement and test TPM/CNG/NV provisioning and protected-file lifecycle on the designated Windows/TPM hardware.
4. Close restart-safe journal recovery with exact same-operation recovery and real unknown-commit fault injection.
5. Run exact-head Windows E2E against actual Named Pipe, Windows token identities, CNG/TPM hardware and PostgreSQL; preserve redacted evidence.
6. Obtain independent Security/Architecture review and only then return to the Owner-controlled release gates.

Disposition: the work represented here is a bounded implementation candidate, not a completed or releasable O-46 feature.

## 5. CI evidence captured on 2026-12-04 (historical exact-head checkpoint)

The following results belong to the exact PR source commit `eb14bcb8001f8fb709d0969d7084541818347d1b`; they are not claims about hardware production readiness.

| Workflow / gate | Run / job | Result | Scope |
|---|---|---|---|
| O-46 PostgreSQL 18.6 Executor integration proof | Run `47345952872`, job `145085577802` | PASS | Real 0003/0010 schema + fixed O-46 Maintenance routines; five C# integration/validation tests; exact and altered replay; concurrent Issue/Claim; DB-clock expiry; Issue rollback; one immutable Account/Binding/Receipt/Audit; ACL/role verification; post-claim Executor revocation and verification |
| O-46 Windows durable PREPARED Journal proof | Run `47345952889`, job `145085579317` | PASS | Fourteen Windows journal-file tests. This is not a TPM hardware test or full Wizard/Named Pipe/PostgreSQL E2E. A PREPARED operation from a previous service instance remains deliberately suspended. |
| Project Charter Owner Gate | Run `47345952882` | PASS | Owner-gate workflow only |
| Persons spec lint, API contract, consumer registry, CI enforcement, foundation build, security tests, retention, architecture boundary, E2E disposable and merge contract | Run `47345952934` | PASS | These jobs completed successfully on the same head |
| Persons PostgreSQL migration/restore PoCs | Run `47345952934`, job `145085819543` | FAIL | DR-04 schema-only restore still asserted 11 `identity` base tables; current schema has 14 following Migration 0010. The restore job had passed DR-01 through DR-03. A narrowly scoped test expectation correction to 14 is included in the following source commit; it must pass in its rerun before the PR is green. |
| Windows Installer/API Service integration and CodeQL | Runs `47345952897` and `47345952949` | IN PROGRESS at last status poll | No final conclusion was available at the time this addendum was written. |

The PostgreSQL run log records five of five `O46PostgresRoutineExecutorTests` passing. The Windows journal log records fourteen of fourteen tests passing. Neither run provisions or validates a real TPM NV index, machine CNG key or encrypted NV authorization file, nor does either prove cross-process restart recovery.

The earlier DR-04 Linux restore guard correction (11 → 14 identity tables) is already present. A separate Windows application-migration guard correction (14 → 15 applied migrations, history 14|18 → 15|18) is included in the current unverified source candidate. These are test-harness corrections, not changes to business/schema semantics.

**CI disposition:** the O-46 PostgreSQL integration proof, Windows Journal unit proof, Windows Installer/API integration and CodeQL passed at the recorded checkpoint. Persons Gate failed only on the stale migration-count assertion; the correction is in the current candidate but not yet rerun. None of those results is evidence of TPM hardware provisioning or full O-46 E2E.
## 6. Exact-head CI checkpoint — 2026-12-04

At source commit `67fc50fcf7c360d787c3ee43e24e1f4882a0a137`, the following PR checks completed:

| Workflow | Result | Scope / remaining limit |
|---|---|---|
| O-46 PostgreSQL 18.6 Executor integration proof | PASS | Real routines; 5/5 executor integration/validation tests; exact and altered replay; concurrent Issue/Claim; expiry; rollback; immutable Account/Binding/Receipt/Audit; ACL/role proof and post-claim revocation |
| O-46 Windows durable PREPARED Journal proof | PASS | 14/14 Windows Journal-file tests; not a TPM hardware or complete Wizard/Named Pipe/PostgreSQL test; previous-service-instance PREPARED operations remain intentionally suspended |
| Windows Installer + API Service Integration | PASS | Build/installer integration on the hosted Windows runner; not a TPM provisioning test |
| CodeQL | PASS | Static analysis only |
| Project Charter Owner Gate | PASS | Owner-gate workflow only |
| Persons Module Gates | FAIL — one sub-job at checkpoint | Windows PostgreSQL migration runner successfully applied 15 migrations (`1,2,3,4,5,6,7,8,10,12,13,14,15,16,18`), but its PowerShell guard still expected 14 and migration history `14|18`. The test guard—not a failed migration—caused the failure. The current source candidate updates the expected count to 15 and history to `15|18`; rerun is pending. All other Persons jobs passed at that checkpoint. |

The Windows migration job's log shows the application-owned migration run completed successfully with `newlyApplied=15`, `previouslyApplied=0`, and the listed versions. Its only failure was the stale expectation in `scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1`.

## 7. Remaining blockers

The latest source does **not** claim complete O-46 technical acceptance. Real Microsoft Platform Crypto Provider key creation and key-DACL ACL proof, real TPM NV index definition/authorization, atomic creation/protection of `tpm-nv-auth.o46`, and hardware power-loss/restart testing have not been implemented or executed. The current service registration deliberately opens only previously provisioned keys/indexes. The exact API-to-Executor membership is now split into its own source-level ActivateExecutor operation, but release signing/trust-anchor verification is not complete.

Cross-process restart recovery also remains open: the current durable journal binds recovery to `ServiceInstanceId` and suspends PREPARED state written by a prior service instance. The newly added lost-ack test models an acknowledgement drop after the routine call has returned successfully; database exact replay is not proof that a lost Commit acknowledgement can be reconciled after process restart. Full Wizard → Named Pipe → token SID/LUID/TokenSessionId → Coordinator → PostgreSQL → immutable Binding E2E and independent security review remain required.

**Current source status:** the revised Provision → Install (dormant) → ActivateExecutor → Claim → Reconcile → Revoke sequence, explicit Claim rollback test and client-side lost-ack test are implementation-candidate changes. Exact-head GitHub Actions for this revised candidate must pass before these new tests and lifecycle changes can be treated as verified. PR #92 remains Draft, open and unmerged.

## 8. Hardware provisioning decision gates

The remaining hardware work is not blocked by coding effort alone; two security contracts require a target-hardware proof and an explicit, reviewed custody decision:

- **CNG key ACL contract:** Microsoft documents the persistent-key NCRYPT_SECURITY_DESCR_PROPERTY and the security-information flags used to retrieve/set it, but that is not itself a provider-specific mapping from ACE masks to NCryptSignHash / RSA decrypt permissions. The Platform Crypto Provider implementation must be tested on the designated Windows Server/TPM hardware. Do not use FILE_GENERIC_*, FILE_ALL_ACCESS, or GENERIC_ALL as an assumed CNG key-rights mapping. See the [Microsoft Key Storage Property Identifiers](https://learn.microsoft.com/en-us/windows/win32/seccng/key-storage-property-identifiers) and [NCryptSetProperty](https://learn.microsoft.com/en-us/windows/win32/api/ncrypt/nf-ncrypt-ncryptsetproperty) contracts.
- **TPM Owner hierarchy authorization:** defining the NV index needs an authorized TPM hierarchy command. The Microsoft TSS.MSR counter sample explicitly notes that a Windows-provisioned TPM may have a non-default Owner authorization; this project has not approved where that authorization is obtained, how it is entered, how it is held in memory, or how it is cleared. The sample is useful evidence of the prerequisite, not authorization to read registry secrets or change TPM ownership. See the [Microsoft TSS.MSR NV counter sample](https://github.com/microsoft/TSS.MSR/blob/main/TSS.NET/Samples/NV/Program.cs).
- **Provisioning release prerequisites:** before a provisioning implementation can be marked complete, freeze the selected TPM index/Name/attributes, approve the Owner-auth custody method and fallback behavior, prove creation and read-back on target hardware, create the NV authorization envelope without writing plaintext, verify file ACL/atomicity/recovery, and prove that the two CNG keys are non-exportable and restricted to the exact Service/SYSTEM DACL.
- **Negative cases:** a pre-existing different NV Name, wrong attributes, duplicate index, wrong CNG provider, exportable key, unexpected ACE, inherited/broad file ACL, reparse-point file, corrupted envelope, lost TPM, TPM clear/reset, and power interruption must all fail closed. No auto-undefine, auto-recreate, key rotation, credential fallback or silent migration is allowed.

These gates remain within the Product Owner's source-implementation authorization, but no production TPM action, live credential lookup, production key/index creation, or Go-Live is authorized by this record.
## 9. CI result after the lifecycle/rollback changes

On commit `1ace8c75d91c27739295d187bc7a3961fa1c08e6`, the O-46 PostgreSQL workflow failed at `scripts/ci/o46_executor_invoker_test.sql:226`. The server log reports `syntax error at or near "$"` for the post-Rollback role-restoration assertion because the generated block delimiter was truncated to `DO $ ... $;`. The provisioning, dormant-state assertion, separate ActivateExecutor step, real Issue rollback and full Claim-in-transaction rollback statements before that final assertion executed without a reported SQL failure. The failure is isolated to the SQL test harness delimiter, not the fixed routine definitions or the activation membership.

). It passed on exact commit `6f3da99e92a023bd19c96498ad951f04d22b916a` in O-46 PostgreSQL workflow run `47358039939` (job `145127749285`). The SQL log records both the real Issue rollback and the full Claim rollback as PASS, then all five `O46PostgresRoutineExecutorTests` and 26 Journal classifier/codec tests pass. The workflow completed successfully. Expected negative tests also produced the intended `O46_CHALLENGE_BINDING_INVALID` and `O46_CHALLENGE_EXPIRED_OR_CONSUMED` server-side exceptions; they were caught by assertions and the workflow passed.
## 10. ProvisionPrincipals ACL drift hard-stop correction — new candidate

A final Maintenance audit found that the earlier o46-provision.sql issued broad REVOKE ALL statements against the two O-46 roles' table/sequence ACLs and the isolated schema before its catalog postconditions ran. That would have silently repaired unexpected pre-existing ACL drift instead of stopping. It also temporarily allowed the Executor's schema USAGE in the Provision-stage schema ACL check, despite the required Dormant state.

The revised candidate removes those blanket REVOKEs and changes the Provision-stage identity_bootstrap ACL postcondition to owner-only (mdgsm_identity_bootstrap_fn_owner with its inherent USAGE/CREATE). Any unexpected table-level, sequence, column-level, PUBLIC, Executor or schema ACL now remains visible to the postcondition and aborts the transaction. The exact Function Owner column-privilege matrix remains allowed and idempotent.

The disposable CI sequence is split into **Provision → ACL drift negative tests → Install → expired-Challenge seed → Dormant proof → ActivateExecutor → routine tests → Verify → Revoke → VerifyRevocation**. Two negative cases deliberately inject (1) table-level SELECT on identity.accounts for the function-owner and (2) premature schema USAGE for Executor. Each reruns Provision and expects failure; then the test proves the unexpected grant remains unchanged after transaction rollback, removes only the injected test grant, and continues. This is specifically designed to prove that Provision fails closed rather than silently cleaning catalog drift.

**CI result on commit `84cc324d680a12ec1c0cadc808f2f068f43cfb03`:** the two negative ACL-drift assertions passed: Provision rejected the injected table-level SELECT and the premature Executor schema USAGE, and the test observed both injected grants still present after rollback. The subsequent Claim rollback phase failed with `permission denied for table accounts`. Investigation showed the fixture's cleanup `REVOKE SELECT ON identity.accounts` also removed the Function Owner's separately approved column-level SELECT grant; the test then proceeded to Install/Claim without restoring that column ACL. This is a test-fixture cleanup defect, not an ACL drift acceptance or runtime routine failure. The revised shell proof re-runs Provision after each injected grant is revoked, restoring only the exact approved column matrix before Install. That follow-up source change is not yet committed or verified by exact-head CI.