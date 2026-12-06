# O-46 Cross-PR Content and Behaviour Reconciliation

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-CROSS-PR-RECONCILIATION-001 |
| Version / date | 0.1 / 2026-12-06 |
| Repository | Md-gsm/MD-Gsm1 |
| Scope | PR #124, #125, #149, #150 and #151 |
| Reconciled integration head | `slice/i-o46-windows-bootstrap-20261205` — `a34e7110d9a3ac88d8d77e41e44196cb9266e890` |
| Disposition | SOURCE AND BEHAVIOUR RECONCILED; DOCUMENT/POLICY AND HARDWARE/INDEPENDENT ACCEPTANCE GATES REMAIN OPEN |
| Authority | Technical reconciliation only; not merge, release, production or feature-activation approval |

## 1. Executive disposition

The four named O-46 PRs are not four independent implementations. PR #124 is the accepted design predecessor; #125 is the earlier Windows implementation predecessor; #149 supplies the PostgreSQL 18 schema, fixed routines and executor proof; and #151 supplies the later Windows Wizard, Named Pipe, Journal, CNG/TPM integration and restart-recovery implementation. PR #150 is the intervening central-PostgreSQL/installer slice on which #151 is based.

The executable integration chain is:

`#149` → `#150` → `#151`

The live refs confirm that #149's head is exactly #150's base, and #150's head is exactly #151's base. The #151 tree therefore contains the #149 database implementation through its ancestry. The five material database files checked below have identical Git blob SHAs at #149 and #151; there is no parallel copy of the Routine implementation to merge.

PR #124 and #125 remain historical design/source references for this chain. They must not be merged beside #149/#151 as if they were independent packages. Their earlier source is superseded where the later chain deliberately changed the contracts below. All PRs remain open/unmerged; #151 remains Draft. This record does not approve any merge.

## 2. Ref and dependency inventory

| PR | Live head / base | Role in the integrated result |
|---|---|---|
| #124 | `design/o46-no-third-reader-replay-reconciliation-20261128` / `main`; head `21cc633f6556db07e1c8051e3bd05d68c317f4c6` | Owner-accepted v0.5 exact-replay design baseline; no executable implementation acceptance |
| #125 | `implementation/o46-exact-replay-bootstrap-20261128` / `main`; head `246da95e14a31afe74515ae37271ceb2ec07834e` | Earlier Windows token/session and dormant Pipe implementation; source predecessor |
| #149 | `slice/g-o46-database-20261205` / `slice/e-o20-database-security-20261205`; head `b29c71dfa8a741311703991a653d1a0d4752f094` | IdentityAccess Migration 0010, two fixed-signature O-46 Routines, Executor provisioning/attestation and PostgreSQL disposable proofs |
| #150 | `slice/a-central-postgres-install-20261205` / #149 head; head `e72eb349bcfd50bcd49a1afab447843951ce6218` | Central PostgreSQL and API/HTTPS installer integration slice |
| #151 | `slice/i-o46-windows-bootstrap-20261205` / #150 head; reconciled head `a34e7110d9a3ac88d8d77e41e44196cb9266e890` | Windows Wizard/Named Pipe/Journal/CNG/TPM and service integration |

The branch ancestry is a true stack, not a set of peer PRs. Any integrated test or source acceptance must be attached to the exact #151 SHA that contains the #149 and #150 bases. A previous approval on #124, #125, or an earlier #151 SHA does not transfer to the current head.

## 3. Content reconciliation and shared-file findings

The following source blobs are identical between #149 and the integrated #151 tree:

| Database source | #149 and #151 blob SHA | Result |
|---|---|---|
| `database/migrations/0010_identityaccess_owner_bootstrap.sql` | `b820d11d066bf9574e563bb77f29835f448e3487` | Exact match |
| `scripts/maintenance/o46-fixed-routines.sql` | `b103a0aa5475adff784f69b461c4787efb0b52aa` | Exact match |
| `O46RequestFingerprint.cs` | `1f2069cfbadb3f825a832e3853ab46195af137d3` | Exact match |
| `O46PostgresRoutineExecutor.cs` | `3a6877569ad76dae720b280d8e37ea477fd132dd` | Exact match |
| `O46PostgresRoutineExecutorTests.cs` | `a0d2682865c5a61f50862a827fd1f133aa049baa` | Exact match |

The core Journal codec, recovery classifier and database executor were changed after the #125 baseline and are identical between #149 and #151:

| File | #125 blob SHA | #149/#151 blob SHA |
|---|---|---|
| `O46JournalRecordCodec.cs` | `1d65120d1226ffae03029613fb5340074ee22e98` | `9ff9e55dfa80e2a61dd263746f60ed9fd0c126ea` |
| `O46JournalRecoveryClassifier.cs` | `28a4dda08670694a74eead20ebd8968a96c51e78` | `13732be67034572d001ed859780e7f51c4b7f732` |
| `O46PostgresRoutineExecutor.cs` | `dfa568971be97983122c50ffbb2fa31252ff2f95` | `3a6877569ad76dae720b280d8e37ea477fd132dd` |

The Windows layer is not simply copied unchanged from #125. The Pipe server, CNG protector, token capture and API Program were advanced in #151. The API Pipe lifecycle service and service-process identity retain their stable shared implementation where their blob hashes match. The #151 implementation is therefore the source of truth for the combined Windows path; #125 is its predecessor, not a second candidate implementation.

## 4. Routine, schema and database-executor reconciliation

### 4.1 Schema boundary

Migration 0010 adds the constrained Owner profile field and the three bootstrap persistence structures: immutable Product Owner binding, one-time bootstrap challenges, and append-only bootstrap operation receipts. The migration itself does not create PostgreSQL roles or function grants. Those belong to the separate, fixed local maintenance/provisioning path.

The accepted boundary remains exactly two new PostgreSQL principals:

- `mdgsm_identity_bootstrap_fn_owner`: NOLOGIN function owner, with narrowly scoped column-level privileges needed by the fixed Routine bodies.
- `mdgsm_bootstrap_executor`: NOLOGIN, non-inheriting executor, with only schema USAGE and EXECUTE on the two exact O-46 function signatures when its separately gated capability is activated.

The API LOGIN has no direct table/column access and no direct EXECUTE on the O-46 functions. The API-to-Executor edge is SET-only, non-inheriting and transaction-local. The Executor does not receive table, sequence or View access. No third Reader role, third function, generic dispatcher, or broadened Executor grant is introduced.

### 4.2 Exactly two fixed routines

The current integrated source contains exactly these two fixed-signature functions:

1. `identity_bootstrap.issue_initial_owner_challenge_v1`
2. `identity_bootstrap.claim_initial_product_owner_v1`

Both are VOLATILE SECURITY DEFINER functions with a fixed `search_path = pg_catalog, pg_temp`. They use schema-qualified table references and no dynamic SQL. The function bodies, owner rights and ACLs are now source-verified in the #149/#151 tree and are exercised by disposable PostgreSQL 18.6 integration tests.

Both routines independently recompute their 32-byte request fingerprint. Issue binds the installation, setup operation, request/challenge identifiers, local SID, purpose, contract version and verifier. Claim binds the installation, setup operation, AccountId, normalized username, display name, email, exact final password-hash string and its version. The C# and PostgreSQL implementations are tested against the same canonical vectors.

Both routines serialize on the same InstallationId-derived transaction advisory lock. Issue persists only the verifier digest and immutable Issue fingerprint; it does not persist the raw Challenge. Repeated Issue requests are accepted only as exact immutable replay. Replacement is bounded to the same setup operation and cannot alter the AccountId or owner credential/profile.

Claim with a valid non-null digest verifies the exact Challenge, installation, setup operation, SID, purpose, expiry, fingerprint and unconsumed state. Account insertion, Challenge consumption, Product Owner binding, append-only receipt and audit event are one PostgreSQL transaction. A successful response is not inferred from a function return before the enclosing transaction commits. Exact receipt/fingerprint replay returns `COMMITTED_MATCH`; conflicts and partial/inconsistent state fail closed.

### 4.3 Recovery-only NULL-digest path

The later #149 Routine contains a deliberate recovery-only branch when the Claim challenge digest is NULL. This branch is not a third Routine and is not an alternate Owner-creation path:

- Under the same InstallationId transaction lock, an exact existing receipt + binding + fingerprint returns `COMMITTED_MATCH`.
- If there is no receipt/binding/committed Owner state, the exact old Challenge is revoked and the Routine returns `NOT_COMMITTED_REVOKED`.
- Inconsistent or partial evidence raises an error and fails closed.
- The NULL-digest branch never inserts an Account, creates a binding, creates a receipt, or creates a second Owner.

The Coordinator uses this result to decide whether to mark the original operation committed or to issue a replacement Challenge for the same immutable AccountId, SetupOperationId, owner hash and profile. It does not generate a new Owner or re-hash a changed password during this recovery path.

**Policy/document mismatch remains open:** the #124 v0.5 / #149 v0.6 narrative retains earlier wording that there is no automatic cold recovery and/or requires the earlier reconciliation design boundary; the #151 restart record v0.1 also describes PREPARED-for-Claim cold-start recovery as unresolved. The source now implements and tests the NULL-digest receipt-or-revoke behaviour. The 2026-12-04 implementation authorization permits PREPARED recovery and exact retry work, but the reviewed policy set should be brought forward in a new owner/security-reviewed successor record that explicitly accepts (or rejects) this precise NULL-digest recovery protocol. This reconciliation record does not itself make that security-policy decision.

## 5. Journal and PREPARED recovery reconciliation

The current Journal codec is the later versioned format, not the earlier #125 representation. It authenticates a canonical, versioned record; binds InstallationId and SetupOperationId; maintains a monotonically sequenced committed hash chain; and keeps separate Issue and Claim request fingerprints. The encoded password hash is preserved exactly for idempotent retry. Raw Challenge bytes and Challenge verifier digest are excluded from the durable Journal payload.

The durable store uses a separate PREPARED file and COMMITTED sequence files. A PREPARED record must be authenticated and read back before the TPM monotonic counter transition. The classifier permits only the exact pending record when the counter is unchanged, or finalization of that exact record when the counter has advanced by exactly one. Missing/corrupt/multiple pending records, broken hash chain, wrong installation/operation, counter rollback/ahead, or unknown TPM state remain blocked. No older record is silently reconstructed, no counter is reset, and no new payload is substituted to bypass an unknown transition.

The Windows CNG protector opens already-provisioned Microsoft Platform Crypto Provider machine keys. It uses AES-256-GCM for Journal payload confidentiality, a distinct TPM-backed RSA key for OAEP-SHA256 DEK wrapping, and a distinct ECDSA P-256 key for SHA-256 signatures. It deliberately does not create, repair, export, rotate or fall back to software/DPAPI for the Journal root of trust. DPAPI remains limited to separately protected ancillary TPM authorization/provisioning metadata.

### 5.1 Service restart versus Wizard/process loss

These are distinct scenarios and must not be described as one generic “cold recovery” feature:

| Scenario | Current implemented behaviour | Limitation |
|---|---|---|
| API service restarts while the attended Wizard remains alive and the original Windows logon session remains active | The Wizard can retry the same ChallengeId and exact raw Challenge from volatile memory. The new service captures a new ServiceInstanceId; the protected Journal's original ServiceInstanceId remains immutable provenance. After the same SID + AuthenticationId/LUID + Terminal Services SessionId is recaptured, the exact pending Journal transition can be finalized and the exact Claim can be retried. | A different Windows logon or Terminal Services session is denied. |
| Wizard process is lost after PREPARED-for-Claim, but the same Windows logon session and valid Journal remain available | The new Wizard can resume the same immutable operation. Coordinator verifies the original SID/LUID/Terminal Services SessionId and the supplied unchanged owner credential/profile, then asks Claim's NULL-digest recovery branch to prove exact commit or revoke the unused Challenge. If proven uncommitted, only a replacement Challenge is issued under the same SetupOperationId, AccountId and password hash. | This is bounded same-session process-loss recovery, not recovery across a new OS logon. No raw Challenge is persisted or recovered. |
| Full machine reboot, new/different logon LUID or Terminal Services SessionId | Fail closed; the old operation cannot continue because the original session tuple cannot be established. | No automatic rebind, second Owner or cross-logon recovery is authorized. |
| Journal/key/TPM loss, corruption, counter mismatch/reset, missing PREPARED bytes or unknown result | Fail closed; retain evidence and require separately authorized recovery design. | No software-key fallback, counter reset, direct SQL repair, or Owner re-enrollment. |

### 5.2 Session-gated Journal mutation hardening in this reconciliation

A cross-layer ordering issue was found and corrected on the current #151 branch. Previously, a service-start or unauthenticated Journal read could cause a pending PREPARED record to be finalized before a fresh client token had been compared to the original logon-session binding.

The current implementation separates non-mutating inspection from authenticated recovery:

1. At service startup, Journal inspection may classify a valid pending record and return the last committed anchor, but it does not increment the TPM counter or finalize/delete the pending file.
2. On the first application request, the server captures the Pipe client's token. The Coordinator supplies that server-derived binding to the Journal adapter.
3. Before any TPM increment or PREPARED finalization, the adapter requires the current ServiceInstanceId and the exact original SID + AuthenticationId/LUID + Terminal Services SessionId.
4. A wrong/incomplete session is rejected before the TPM counter, Journal files or database Routine are changed.
5. Only the exact authenticated session can resume the exact pending record; the original ServiceInstanceId stored in the Journal is not rewritten.

The implementation and negative tests were added in commits `007d497c89cc00cecdd714d1254610ef21a1b58c`, `1b141711d3e3bcbed737405401580658e7c0f195`, and `641b00eb87e6bd7de8452def3a27d733d12b26ab`. The API startup comment was updated in `d1b5e0f1845cf64ffd5d88bd29ebe8f629e95ac4`. `SHA256SUMS.txt` was refreshed in `a34e7110d9a3ac88d8d77e41e44196cb9266e890`.

## 6. Named Pipe and token-capture reconciliation

The integrated #151 Pipe is a Windows-only, first-instance, local endpoint. It rejects remote clients, accepts one bounded length-prefixed request per connection, limits payload size to 64 KiB, and uses strict read/write framing. Its lifecycle reservation uses an empty protected DACL and denies every client while the active one-time bootstrap listener is not authorized/enabled. The active Pipe ACL is restricted to the exact approved local operator boundary; the service identity is not inferred from client-supplied request fields.

After a complete bounded request frame has been read, the server impersonates the Pipe client and captures the actual token's User SID, AuthenticationId/LUID and TokenSessionId. It checks the token type/impersonation level and required local-operator conditions. The service process adds its own ServiceInstanceId. All impersonation is reverted in a finally path. If RevertToSelf fails, the worker is quarantined and cannot process another privileged request; there is no fallback to the service identity.

The strict dispatcher accepts only the versioned `issue` and `claim` operations with unique, expected fields. It does not accept a client-selected SQL routine, database object, role, connection string, SID, LUID, SessionId or ServiceInstanceId. Request/challenge buffers are cleared; secret-bearing request values are not echoed or logged. The one-time endpoint closes only after a complete successful Owner claim response is delivered, not on Issue, malformed input, unavailable or unknown outcomes.

The Desktop Wizard and API listener remain controlled by separate flags. The default posture is dormant/disabled; this source reconciliation does not authorize turning the feature on in a deployed system.

## 7. Exact-head test evidence

At the reconciled source head `a34e7110d9a3ac88d8d77e41e44196cb9266e890`:

| Workflow | Run | Result |
|---|---:|---|
| O-46 Windows durable PREPARED Journal recovery proof | `47666621718` | PASS — 148/148 selected Windows O-46 tests |
| O-46 PostgreSQL 18.6 Executor integration proof | `47666621858` | PASS — 5/5 selected adapter tests; disposable PostgreSQL 18.6 SQL/provision/install/activate/revoke assertions also passed |
| CodeQL | `47666621752` | PASS |
| Project Charter Owner Gate | `47666621727` | PASS |

The Windows suite includes Journal recovery, session-binding denials, Named Pipe framing/ACL/worker behaviour, dispatcher strictness, Coordinator exact retry, provisioning-intent state transitions and negative cases. The new test `Startup_inspection_and_wrong_logon_do_not_advance_a_pending_claim` proves that startup inspection and a mismatched LUID do not advance the TPM counter or remove the PREPARED file; only the exact original session can finalize it. The new Coordinator test proves that a different logon is rejected before any database Routine call.

The PostgreSQL run used a disposable PostgreSQL 18.6 environment and verified the two NOLOGIN principals, exact function-owner column grants, exactly two SECURITY DEFINER routines, no PUBLIC/API direct EXECUTE, no Executor table access, transaction rollback/reset, exact SET-only membership, exact Owner receipt/binding and revocation. The run log shows the database container on Linux; a separate native Windows-host PostgreSQL 18 O-46 proof was not present in this workflow run.

At the time this reconciliation was authored, the broader Windows installer integration and one Persons Windows-migration job were still running; they are not represented as a PASS here. The exact current #151 head must be checked again after all triggered workflows complete.

## 8. Outstanding gates — do not infer acceptance

The following are not established by source hashes or disposable CI:

1. **Formal policy successor:** resolve the mismatch between #124 v0.5 / #149 v0.6 restart isolation wording, the 2026-12-04 implementation authorization and the later #151 same-session restart/NULL-digest cold Wizard-process recovery. A new owner/security-reviewed successor record must explicitly define the allowed boundary.
2. **Independent Security/Architecture review:** review the exact final #151 SHA, including API-process SET ROLE blast radius, how Pipe provenance is carried to the database executor, connection-pool reset/discard, the two function bodies and column grants, NULL-digest recovery, and failure/unknown-commit transitions.
3. **Real TPM/CNG hardware:** provisioned target Windows TPM 2.0 NV index and key hierarchy, exact Name/attributes/authorization custody, actual Microsoft Platform Crypto Provider key creation/use and service-SID ACL proof, restart/update/repair, power-loss, reset/loss and replacement tests. Current CI uses test fixtures and does not prove these physical gates.
4. **Power-loss durability:** prove PREPARED file and directory durability on each supported Windows filesystem at every flush/replace boundary. A test-only counter, software protector or ordinary read-back is not physical power-cut evidence.
5. **Cross-platform PostgreSQL proof:** the current O-46 Executor job is PostgreSQL 18.6 on Linux. Complete the authorized PostgreSQL 18 proof on Windows as well, or explicitly record and accept a supported limitation.
6. **Integrated exact-head CI:** wait for the full installer, Persons Windows-migration and all other required gates on the final post-documentation SHA. Previous successes on another SHA do not transfer.
7. **Production/release separation:** do not apply production SQL/DDL, provision live roles/keys/TPM indexes, create the initial Owner, enable Wizard/Pipe, activate G1/Runtime/Recovery, or claim release/Go-Live from this reconciliation.

## 9. Final disposition

- **Source ancestry:** reconciled; #149 → #150 → #151 is the integrated dependency chain.
- **Routine and PostgreSQL behaviour:** reconciled across #149/#151; the two fixed routines, exact fingerprints, lock, grants and atomic Owner receipt flow match.
- **Journal and Named Pipe:** reconciled to the later #151 source; session-gated PREPARED mutation ordering was hardened and negative tests added.
- **Recovery:** source behaviour is mapped precisely, including the NULL-digest exact-commit-or-revoke path. Formal owner/security policy reconciliation remains open.
- **Release/security acceptance:** NOT GRANTED. Independent review, real TPM/CNG hardware proof, Windows PostgreSQL proof and exact final-head integrated gates remain required.
- **PR status:** no PR was merged or closed. #124/#125 remain historical references; #149/#150/#151 remain separate open stack PRs. This document does not approve merge.

**END — O-46 Cross-PR Content and Behaviour Reconciliation v0.1**
