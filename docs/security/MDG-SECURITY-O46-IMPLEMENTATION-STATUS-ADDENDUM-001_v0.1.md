# O-46 — Implementation Status and Remaining Verification

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001 |
| Snapshot date | 2026-12-04, approximately 15:07 UTC |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Exact source commit | a34a2b13cbeacd57936a52039d29014d17a5f738 |
| PR state | OPEN / DRAFT / UNMERGED |
| Disposition | SOURCE CANDIDATE — NOT HARDWARE-VERIFIED, NOT PRODUCTION-READY, NOT RELEASE-AUTHORIZED |

## 1. Executive status

The O-46 source candidate now has two fixed PostgreSQL routines, a separately staged Maintenance lifecycle, a dedicated C# routine adapter, and disposable PostgreSQL 18.6 integration evidence. The latest exact-head O-46 PostgreSQL workflow passed, including fail-closed ACL-drift negative tests, dormant Executor proof, explicit SET-only activation, real Issue/Claim transaction rollback, verification, and post-claim revocation.

The O-46 Windows Journal test workflow also passed. It is a Windows file/journal unit test, not a TPM hardware or complete Windows Wizard-to-PostgreSQL end-to-end proof.

The PR remains Draft. At the last exact-head poll, Project Charter Owner Gate, O-46 PostgreSQL, and O-46 Windows Journal had passed. Windows Installer/API integration and CodeQL were still running. In Persons Module Gates, ten of twelve jobs had passed; the Linux and Windows PostgreSQL migration jobs were still running. No PR-wide green status is claimed.

## 2. Implemented source candidate

### 2.1 PostgreSQL routine pair

- Standalone Maintenance SQL resource scripts/maintenance/o46-fixed-routines.sql contains exactly two fixed-signature functions: identity_bootstrap.issue_initial_owner_challenge_v1 and identity_bootstrap.claim_initial_product_owner_v1. It is not a Migration 0017 file. The canonical migration registry keeps the logical slot reserved; ordinary DbMigrator and API startup do not install these routines.
- Both functions are VOLATILE SECURITY DEFINER, owned by mdgsm_identity_bootstrap_fn_owner, use a pinned search_path, fully qualify application relations, and avoid dynamic SQL or caller-selected identifiers.
- Issue recomputes its canonical request fingerprint, serializes by InstallationId, accepts only exact replay for the same request, and persists the Challenge verifier digest rather than raw Challenge bytes.
- Claim recomputes the credential/profile fingerprint, locks and validates the Challenge, checks SID/purpose/digest and database-clock expiry, and atomically creates the Owner Account, consumes the Challenge, inserts the immutable Binding, inserts the durable receipt, and writes a secret-free security audit event.
- Exact Claim retry returns COMMITTED_MATCH. Changed payload, Challenge proof, or binding conflict fails closed.

### 2.2 Principal, membership and ACL lifecycle

The source implements a staged lifecycle:

1. ProvisionPrincipals creates or exact-match verifies only mdgsm_identity_bootstrap_fn_owner and mdgsm_bootstrap_executor. Both start NOLOGIN / NOINHERIT / non-elevated. The function-owner receives the fixed column-level ACL matrix; Executor receives no table, column, sequence, ownership, or membership privilege.
2. InstallRoutinePair installs the exact two fixed routines atomically under transaction-local SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner. It grants Executor schema USAGE and EXECUTE on exactly those two signatures, but leaves Executor with zero memberships and leaves the API membership graph unchanged.
3. ActivateExecutor is a separate local Maintenance operation. It verifies the routine pair and ACL state, absence of an Owner claim, and drained API database sessions, then creates the one Owner-approved direct membership: mdgsm_api_runtime to mdgsm_bootstrap_executor with INHERIT FALSE, SET TRUE, ADMIN FALSE.
   The PowerShell Maintenance dispatcher rejects Provision, Install, Activate and Revoke while the installed `MDGsmApi` Windows Service is running; the activation/revocation SQL independently checks that API database sessions are drained.
4. VerifyDeployment performs catalog/effective-privilege assertions. ReconcileOperation is read-only. RevokeExecutor is a separate post-claim operation that requires exactly one reconciled immutable Binding and receipt, no unconsumed Challenge, and drained API sessions; it removes membership, schema USAGE, and exact routine EXECUTE. VerifyRevocation proves cleanup.

The existing mdgsm_api_runtime to mdgsm_runtime membership remains INHERIT TRUE, SET FALSE, ADMIN FALSE. No third PostgreSQL principal is introduced.

Important PostgreSQL semantic limitation: SET TRUE permits both SET ROLE and SET LOCAL ROLE; PostgreSQL cannot make the grant LOCAL-only. The C# adapter uses only SET LOCAL ROLE and checks identity restoration. An API-process compromise could use the broader SET capability; this residual risk requires independent Security review.

### 2.3 C# execution path and tests

- O46PostgresRoutineExecutor uses a dedicated one-connection pool, loopback-only target, READ COMMITTED transaction, transaction-local Executor role switch, session_user/current_user checks, post-transaction identity-reset proof, and pool discard on uncertain commit/reset failures.
- The adapter derives SHA-256 from the in-memory raw Challenge and sends only the digest to PostgreSQL; temporary buffers are zeroed.
- Named Pipe code captures the Windows client token server-side and binds SID, AuthenticationId/LUID, TokenSessionId, and ServiceInstanceId. Client-supplied identity assertions are not trusted.
- Windows Wizard and Pipe components exist. API registration keeps active Pipe dispatch gated by protected configuration; the default is inactive.

## 3. Exact-head CI evidence — commit 4b70d3344ab080c54dadaefe1a8a882097b50c0a

At this exact PR head, all 34 GitHub check runs completed successfully.

| Workflow | Run / job | Result | Evidence and limits |
|---|---|---|---|
| O-46 PostgreSQL 18.6 Executor integration proof | Run 47362285191 / job 145142748875 | PASS | Real 0003/0010 schema and actual routines. Provision ACL-drift negative tests; dormant Executor after Install; explicit ActivateExecutor; real Issue and full Claim rollback; five C# integration/validation tests; 26 Journal classifier/codec tests; VerifyDeployment, one immutable Owner state, Revoke and VerifyRevocation. |
| O-46 Windows durable PREPARED Journal proof | Run 47362285181 / job 145142748650 | PASS | 14/14 Windows Journal-file tests. Does not provision a real TPM index or CNG keys. PREPARED state belonging to a previous service instance remains suspended by design. |
| Windows Installer + API Service Integration | Run 47362285184 / job 145142748854 | PASS | 527 .NET tests passed; installer initial-install, repair, rollback restoration, uninstall and reinstall checks passed. This is not a TPM provisioning or O-46 full hardware E2E proof. |
| CodeQL | Run 47362285360 | PASS | Static analysis completed. |
| Project Charter Owner Gate | Run 47362285194 | PASS | Owner-gate workflow only. |
| Persons Module Gates | Run 47362285252 / evidence job 145150553152 | PASS | All required jobs passed. Windows application migration runner applied 15 migrations on first run, 0 on second run, and the PostgreSQL 18 migration/restore proofs passed. |

The O-46 PostgreSQL log records the injected ACL-drift cases as expected fail-closed rejections by Provision; the disposable fixture removed only its test-injected grants, restored the exact approved column ACLs, and completed the proof. The invalid-Challenge and expired/consumed-Challenge exceptions were also expected negative cases caught by the assertions.

The client-side lost-ACK test calls the real routine adapter, waits for the database call to return, then deliberately discards the acknowledgement and retries the exact same request. It proves deterministic exact replay after a completed database operation. It is not a network proxy fault, a server-side dropped COMMIT response, a process crash, or a Windows Service restart test.

## 4. Remaining implementation and release blockers

### 4.1 Maintenance package and Preflight

The current scripts/maintenance/o46-maintenance-preflight.sql is only a narrow read-only check of PostgreSQL version, database, cluster-superuser identity, presence of the 0003/0010 tables, partial O-46 role state, membership indicator, and routine count. It does not yet emit or validate the complete role, membership, ownership, schema, routine, PUBLIC/default ACL, object ACL, effective-privilege and RLS inventory required by the approved Maintenance contract.

The PowerShell dispatcher and SQL operations are source scaffolding, not yet the required signed/versioned Maintenance bundle. Detached-signature validation, independently provisioned trust-anchor verification, signer revocation/validity checks, canonical manifest verification, and release provenance verification are not implemented. Do not run these source scripts against a production or designated central database.

### 4.2 CNG, TPM and protected NV authorization

- CNG key provisioning is not implemented. The service opens two pre-existing Microsoft Platform Crypto Provider machine keys: one ECDSA P-256 signing key and one RSA wrapping key. It checks provider, name, algorithm, key size, usage, non-exportability, and a protected two-ACE DACL containing Service SID and SYSTEM. The key DACL check currently confirms non-empty access masks but does not prove a provider-specific minimum set of sign/decrypt rights or deny key-management changes. Do not guess NCrypt access masks from filesystem rights.
- TPM NV provisioning is not implemented. The adapter opens an existing pinned NV index and performs NV_Read/NV_Increment only. It never issues NV_DefineSpace, NV_UndefineSpace, hierarchy-change, reset, or recreate commands. The index, full TPM Name, and attributes are configuration-supplied and still require an approved enrollment record and target-hardware proof.
- TPM Owner-hierarchy authorization custody is unresolved. The current provider deliberately does not supply Owner-hierarchy authorization. No empty-auth assumption, registry-secret lookup, or implicit TPM ownership change is authorized.
- The encrypted tpm-nv-auth.o46 provider reads an existing protected envelope and can create an encrypted envelope in memory. Atomic file creation, DACL provisioning/verification, rotation, power-loss recovery, backup/restore rejection and cleanup are not complete.
- Hardware proof is still required on the designated Windows Server and TPM 2.0 device for non-exportable CNG key creation, actual key operation rights, NV index definition/read-back, authorization custody, service restart, power loss, TPM reset/loss, and protected-file lifecycle.

### 4.3 Journal restart recovery and fingerprint governance

- The durable Journal currently binds a pending operation to ServiceInstanceId. A PREPARED operation from a previous service process is suspended before TPM mutation or file finalization. Cross-process restart recovery remains unimplemented; no claim of restart-safe unknown-commit recovery is allowed.
- The O-46 Claim fingerprint v1 / credential-state contract is still identified in the governing provisioning/restart addendum as proposed or unresolved Product Owner material. Source implementation and disposable tests do not themselves approve that business/security decision. The exact persisted password-hash custody and same-operation restart reconciliation strategy require explicit approval and independent threat review before release.

### 4.4 Full end-to-end proof and independent review

No exact-head Windows hardware run has proven the complete path Wizard → Named Pipe → token SID/LUID/TokenSessionId → Coordinator → CNG/TPM Journal → PostgreSQL 18 → immutable Owner Binding on the designated central server. The hosted Windows Journal and Installer workflows do not establish this.

Independent Security/Architecture review remains required for the SET-capable API membership residual risk, function definitions and ACLs, CNG key rights, TPM authorization lifecycle, signed Maintenance bundle, Journal confidentiality/integrity, and restart semantics.

## 5. Execution boundary

- No live or production database was contacted or changed.
- No production role, membership, ACL, routine, credential, or migration was provisioned or applied.
- No real CNG key or TPM NV index was created, reset, or redefined.
- No production encrypted NV authorization file was provisioned.
- No production service, API listener, Named Pipe or Wizard path was activated.
- No Owner Account or Binding was created outside disposable CI databases.
- PR #92 remains OPEN / DRAFT / UNMERGED. No merge, Go-Live or release authorization is implied.

## 6. Required next evidence and owner-controlled decisions

1. Complete the read-only Maintenance Preflight catalog/ACL inventory and the signed/versioned package with independent trust-anchor verification.
2. Obtain explicit Owner disposition for the Claim fingerprint v1 / durable credential-hash custody and restart-reconciliation contract; preserve the rule that no new SetupOperationId is created to bypass uncertain state.
3. Freeze and approve TPM NV index identity, Name/attributes and Owner-auth custody method; then implement and test the CNG/NV/auth-file provisioning lifecycle on the designated hardware.
4. Resolve cross-service-instance Journal recovery under the governing ServiceInstanceId isolation rule; prove it with actual service termination/restart and network-level ambiguous COMMIT fault injection.
5. Run exact-head full Windows E2E with actual Wizard, Named Pipe token binding, CNG/TPM hardware and PostgreSQL; retain redacted evidence.
6. Obtain independent Security/Architecture review. Keep PR #92 Draft until all required checks are green and the separate release gates are satisfied.

Disposition: the source candidate and disposable PostgreSQL proof have advanced materially, but O-46 is not yet a complete, hardware-verified or releasable feature.