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
- Install creates/replaces the two fixed functions under transaction-local SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner, revokes PUBLIC/API/runtime execute, grants schema USAGE and exact function EXECUTE to Executor, and atomically creates the single approved membership: mdgsm_api_runtime → mdgsm_bootstrap_executor with INHERIT FALSE, SET TRUE, ADMIN FALSE.
- The pre-existing API-to-runtime membership is expected to remain INHERIT TRUE, SET FALSE, ADMIN FALSE.
- Executor remains NOLOGIN, non-inheriting, has no table/column/sequence privileges, no ownership and no membership edges. API has no direct schema USAGE or direct function EXECUTE.
- PostgreSQL's SET membership attribute permits SET ROLE as well as SET LOCAL ROLE; PostgreSQL cannot make the grant "SET LOCAL only". The C# adapter uses transaction-local SET LOCAL ROLE and checks identity restoration, but the wider API-process threat model must explicitly accept and independently review this capability on the shared API LOGIN.
- The explicit Owner authorization on 2026-12-04 supersedes only the older no-membership sentence in the implementation authorization record. It does not authorize any third principal, production provisioning, or additional privilege.
- Revoke independently requires one reconciled immutable Owner binding + receipt, no unconsumed Challenge and drained API database sessions. It removes the API-to-Executor SET membership, Executor schema USAGE and EXECUTE on both routines. VerifyRevocation is a separate read-only operation.

### 1.3 C# and test source

- O46PostgresRoutineExecutor derives SHA-256 of the in-memory raw Challenge and sends only the digest as p_challenge_digest; both raw and derived buffers are zeroed after use.
- The executor retains the dedicated one-connection pool, loopback-only target, READ COMMITTED, transaction-local role switch, identity checks and fail-closed pool disposal on unknown/reset failures.
- Disposable PostgreSQL tests now install the actual 0003/0010 schema and actual fixed-function Maintenance SQL source. Test source covers canonical Issue fingerprint rejection, concurrent Issue, concurrent Claim, exact committed replay, altered Challenge proof, server-clock expiry, role reset, API direct-call denial, and post-claim membership/ACL revocation.
- A dedicated PostgreSQL 18.6 CI workflow is configured to run the disposable proof on the exact PR head. Its result is pending until GitHub Actions executes against the committed head.

## 2. Remaining blockers — explicitly not complete

1. CNG key provisioning: current code can open/use approved existing CNG keys; this candidate does not yet provision the machine TPM-backed keys, verify exact key properties and DACLs, or prove key persistence across service restart.
2. TPM NV provisioning: current adapter can read/increment an existing NV counter; this candidate does not define the NV index, prove its attributes/authorization, or test real TPM counter behavior and power-loss boundaries.
3. Encrypted NV authorization file: a complete creation/rotation/atomic-write/ACL/backup-rejection lifecycle is not yet implemented or verified.
4. Restart-safe journal recovery: current journal/coordinator explicitly suspends an operation when its persisted ServiceInstanceId belongs to a previous service process. A process-restart recovery path is not yet implemented. No claim may be made that unknown Commit recovery survives service restart.
5. Full Windows end-to-end proof: SID/LUID/TokenSessionId authentication and Named Pipe components exist, but no exact-head Windows run has yet proven Wizard → Named Pipe → token binding → Coordinator → actual PostgreSQL 18 → immutable Owner binding on the designated Windows host.
6. Unknown Commit transport test: exact committed replay is covered by the database test source; a controlled transport-level lost-commit-ack/restart fault injection has not yet been executed.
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

1. Run the exact-head PostgreSQL 18.6 CI workflow and remediate every failure before treating the SQL candidate as verified.
2. Complete signed Maintenance package construction and independent ACL/function-definition review.
3. Implement and test TPM/CNG/NV provisioning and protected-file lifecycle on the designated Windows/TPM hardware.
4. Close restart-safe journal recovery with exact same-operation recovery and real unknown-commit fault injection.
5. Run exact-head Windows E2E against actual Named Pipe, Windows token identities, CNG/TPM hardware and PostgreSQL; preserve redacted evidence.
6. Obtain independent Security/Architecture review and only then return to the Owner-controlled release gates.

Disposition: the work represented here is a bounded implementation candidate, not a completed or releasable O-46 feature.
