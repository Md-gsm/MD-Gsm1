# O-46 — Exact-Replay Reconciliation and Executor Authorization Successor

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001 |
| Version / date | 0.7 / 2026-12-11 |
| Status | OWNER-APPROVED SOURCE-IMPLEMENTATION BASELINE WITH EXPLICIT LOCAL-OWNER RECOVERY GATE; implementation and independent acceptance OPEN |
| Supersedes | v0.6 only for the narrow recovery authorization in Section 8; all other v0.6 constraints remain unchanged |
| Tracking | Issue #118; implementation PR #125; central provisioning PR #133 |
| Authority | O46-DB-AUTHZ-002 (2026-11-30) and explicit Product Owner confirmation dated 2026-12-11 for Section 8 |
| Immutable predecessor | `MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.5.md` |

## 0. Authority and supersession

This successor records the Product Owner's explicit O46-DB-AUTHZ-002 decision. The v0.5 file remains immutable history. This version supersedes only the v0.5 prohibition on the single API-to-Executor membership and the related assumption that no new schema namespace access is required.

All other v0.5/v0.6 rules remain effective, including exact replay, the two fixed-signature routines, READ COMMITTED semantics, shared transaction advisory lock, no Executor table/sequence/View access, no generic dispatcher, no second Owner, exact Windows-session identity, Journal-loss fail-closed behavior, and no automatic recovery. Section 8 adds only a user-initiated local recovery gate; it does not authorize service-startup, background, silent, or Wizard-open-triggered recovery.

The owner decision authorizes source implementation, design reconciliation, Provisioner/Attestation changes and disposable CI proofs. It does not authorize applying SQL/DDL, creating roles/schema/membership/grants on a production or designated central database, applying Migration 0010/0017, provisioning TPM keys/NV indices, enabling Wizard/Owner Bootstrap, or activating G1/Runtime/Go-Live.

## 1. Exact PostgreSQL identity model

The only O-46 NOLOGIN principals are:

- `mdgsm_identity_bootstrap_fn_owner`: NOLOGIN, NOINHERIT, non-elevated; owns `identity_bootstrap` and the two SECURITY DEFINER routines.
- `mdgsm_bootstrap_executor`: NOLOGIN, NOINHERIT, non-elevated; receives only schema USAGE and EXECUTE on the two exact O-46 routine signatures. It receives no table, column, sequence, View, CREATE, ownership, or administrative privilege.

The existing API LOGIN remains `mdgsm_api_runtime` with `LOGIN` and role-level `INHERIT=true`; it remains non-superuser, non-createdb, non-createrole, non-replication and non-bypass-RLS. The existing direct membership `mdgsm_api_runtime → mdgsm_runtime` remains unchanged:

- `INHERIT=true`, `SET=false`, `ADMIN=false`.

Exactly one additional direct membership is accepted:

- member: `mdgsm_api_runtime`
- granted role: `mdgsm_bootstrap_executor`
- `INHERIT=false`, `SET=true`, `ADMIN=false`.

No other direct or transitive membership is permitted for these roles. The API LOGIN must not be a member of any unexpected role, and no other role may be granted the API LOGIN. The Executor and function-owner must not be nested members of another role. The runtime group remains unchanged and must have no parent memberships and only the API LOGIN as its member.

## 2. Schema and routine ACL contract

The schema `identity_bootstrap` is owned by `mdgsm_identity_bootstrap_fn_owner`.

- Schema `USAGE` is granted only to `mdgsm_bootstrap_executor` (plus the implicit owner rights of the function-owner).
- Executor has no schema `CREATE`.
- No schema USAGE/CREATE is granted to `mdgsm_api_runtime`, `mdgsm_runtime`, `migration_runner`, or `PUBLIC`.
- The API LOGIN does not receive direct EXECUTE on either O-46 routine.
- EXECUTE is granted only to Executor for the two exact signatures.
- PUBLIC EXECUTE is revoked for those exact functions at creation time.
- No default privileges may create an alternate access path.
- Executor receives no direct table, column, sequence, View or relation privilege.
- Function-owner rights are separately constrained to the exact column-level operations required by the final SECURITY DEFINER bodies; they must not be broad table grants.

No silent ACL repair is allowed. The local provisioning command must distinguish a clean uninitialized state, an already-exact state, and any partial/drifted state. Partial or unexpected state is a hard stop, not an invitation to add privileges automatically.

## 3. Runtime invocation boundary

Only the authenticated local Windows Named Pipe bootstrap handler may use the Executor capability.

1. The server captures the client token itself and binds SID, AuthenticationId/LUID, TokenSessionId and ServiceInstanceId. Client-supplied identity fields are ignored.
2. The handler opens a dedicated PostgreSQL connection from a bootstrap-only data source/pool. It does not borrow a general-purpose application transaction or a shared background-worker connection.
3. Before role switching, `session_user=current_user=mdgsm_api_runtime`.
4. The handler begins a short `READ COMMITTED` transaction and uses only `SET LOCAL ROLE mdgsm_bootstrap_executor`.
5. During the switch, `session_user` remains `mdgsm_api_runtime`, `current_user=mdgsm_bootstrap_executor`, `pg_has_role(...,'SET')` is true and `pg_has_role(...,'USAGE')` is false before the switch.
6. Only the two fixed routine calls are allowed. The request cannot select a routine, SQL fragment, schema, role, connection string, transaction isolation, or database object.
7. SECURITY DEFINER execution uses the function-owner identity. The Executor does not read or write bootstrap tables directly.
8. Commit/rollback ends the transaction-local role switch. Before connection reuse, the client verifies `session_user=current_user=mdgsm_api_runtime`. If rollback/reset/verification fails, the connection is destroyed and never returned to a pool.
9. The operation is unavailable from public HTTP routes, ordinary account/session operations, desktop clients, generic background workers, CLI, or support tooling.

The membership remains a database capability held by the API process. PostgreSQL cannot prove that a given `SET LOCAL ROLE` originated from Named Pipe IPC. Process compromise or arbitrary SQL execution inside the API process remains a residual threat and must be explicitly assessed by the independent reviewer. The role edge must not be described as database-enforced IPC authorization.

## 4. Local DBA provisioning boundary

Creating the two approved NOLOGIN roles, the schema, the single membership edge and schema ACL is a separate local, interactive DBA operation on the designated central server. It is not part of ordinary API startup, the public API, Wizard request handling, Named Pipe dispatch, application migrations, or Runtime operation.

The provisioning operation must:

- use the existing protected one-time local provisioning authority, never a credential embedded in source, installer command line, API configuration, Wizard input, logs, or CI artifacts;
- run only under the authorized local administrator/DBA boundary on the intended central host;
- verify the target PostgreSQL system identifier, database, version, `session_user` and `current_user` before mutation;
- accept only a completely absent O-46 state or an already-exact state; reject any partial or unexpected principal, membership, owner or ACL;
- create no LOGIN and no third O-46 principal;
- make no change to `mdgsm_runtime`, its role attributes, grants or existing membership edge;
- not create bootstrap tables or Issue/Claim routines;
- not apply Migration 0010 or 0017;
- produce a redacted, checksum-bound post-operation read-only attestation.

This document authorizes implementation and disposable testing of that one-shot provisioning/attestation code. It does not authorize running the operation against a real or designated central database.

## 5. Migration and schema prerequisites

Migration 0010 remains reserved for its original three bootstrap tables and constrained `display_name` scope and remains SQL NOT AUTHORIZED. Migration 0017 remains reserved only for the two fixed Issue/Claim routine definitions and remains SQL NOT AUTHORIZED.

The schema `identity_bootstrap`, two NOLOGIN principals, single membership and schema USAGE are provisioned by the separate local DBA operation above; they are not silently added to Migration 0017.

The two routines cannot be accepted until their bodies and function-owner column rights are source-verified against the final Migration 0010 schema. No function body, table grant, column grant or migration content may be invented from the design signature alone. If the exact function-owner privilege set cannot be proven from the finalized schema and routine bodies, stop for Product Owner/Security decision.

## 6. Required disposable PostgreSQL 18 proof

The dedicated CI proof must create disposable-only fixture roles/schema/routines and verify:

- exactly the two approved NOLOGIN O-46 roles, with strict attributes;
- exactly the two direct API memberships and their exact ADMIN/INHERIT/SET options;
- no nested/extra membership, no mdgsm_runtime privilege or membership delta;
- Executor schema USAGE=true and CREATE=false; API LOGIN/runtime/migration_runner schema access=false;
- API LOGIN has SET=true but inherited USAGE=false for Executor before switching;
- API direct EXECUTE is denied; Executor's exact routine EXECUTE succeeds;
- PUBLIC EXECUTE and unexpected routines are absent;
- SECURITY DEFINER bodies observe the function-owner identity;
- Executor has no direct table/column/sequence/View access;
- `session_user` is unchanged during role switch; `current_user` is Executor only inside the local transaction and reverts on both commit and rollback;
- pool reset/discard on exception, cancellation, timeout, rollback failure and unknown transaction state;
- wrong role options, extra membership, unexpected schema ACL, PUBLIC ACL, direct API ACL and privilege drift all fail closed.

Fixture roles/routines and test-only grants must be created only in a clearly marked disposable PostgreSQL database. The test is not a production catalog attestation.

## 7. Exact-head and independent acceptance

The source implementation and central Provisioner/Attestation changes must be reviewed on their respective final PR heads. Required CI, Windows installer integration, PostgreSQL 18 Linux/Windows proofs, checksum validation, secret-sentinel checks and threat-model tests must pass on each exact SHA. Previous approvals on earlier SHAs do not transfer.

Independent Security/Architecture review must explicitly assess API-process SET ROLE blast radius, Named Pipe provenance, dedicated connection ownership, connection-pool reset/discard, schema and routine ACLs, function-owner column rights, provisioning authority custody, and denial of every non-IPC path.

## 8. Explicit local Product Owner action for cold recovery

**Owner decision — 2026-12-11:** The Product Owner approves a narrowly scoped recovery path in which a pending `PREPARED_FOR_CLAIM` operation is not reconciled or finalized automatically. The same original Windows logon session must open the installed Desktop Wizard on the same central server and explicitly choose the recovery action.

### 8.1 Trigger and identity
- Service startup, Pipe startup, Wizard startup, and ordinary `issue` requests must not invoke cold Claim reconciliation or finalize a pending `PREPARED_FOR_CLAIM` record.
- The Wizard may display a non-sensitive recovery-required state from authenticated local Journal classification. Displaying it must not mutate Journal, TPM/NV counter, PostgreSQL, or Setup receipt.
- Recovery starts only after an explicit local Wizard action and fresh server-side token capture.
- SID, AuthenticationId/LUID, TerminalServicesSessionId and current ServiceInstanceId must be validated against the original operation. A different Windows logon session is denied even if SID matches.
- The request is bound to the exact InstallationId, SetupOperationId, AccountId, ChallengeId, immutable owner profile/password hash, and claim fingerprint. Client-supplied identity values are never authoritative.

### 8.2 Permitted outcomes
- `COMMITTED_MATCH`: only after the explicit Owner action may the service append the terminal `Claimed` Journal record using the exact existing operation and authorized counter protocol, then write the exact idempotent Central Setup `OwnerBound` receipt. No new Challenge, Account, or Owner is created.
- `NOT_COMMITTED_REVOKED`: the existing approved Claim routine may return this only under its exact contract, atomically revoking the exact unconsumed challenge. The already-approved same-operation challenge replacement may then proceed with fresh ChallengeRequestId/ChallengeId while preserving SetupOperationId, AccountId, owner identity and final password hash.
- `UNKNOWN`, `CONFLICT`, malformed/partial receipt or binding, missing/rolled-back Journal, NV counter mismatch, or identity mismatch: stop fail-closed. Owner confirmation cannot override these states.

### 8.3 Database and privilege boundary
- This approval authorizes no new PostgreSQL principal, LOGIN, membership, role, grant, View, table/column/sequence access, schema, third routine, generic dispatcher, migration, or production DDL.
- The current Claim routine's null-challenge recovery branch is not read-only; `NOT_COMMITTED_REVOKED` mutates state. It may only be invoked through the explicit local Wizard action.
- A separate read-only reconciliation View remains preferred but blocked until exact catalog, login/role and effective ACL evidence proves a permitted reader path. Do not invent a principal or grant or broaden `mdgsm_bootstrap_executor`.

### 8.4 Required implementation and verification
- Add a distinct Pipe operation for explicit recovery; ordinary `issue` and `claim` must not trigger cold recovery.
- Startup classification must not increment the counter, finalize PREPARED, invoke PostgreSQL, or write Setup receipts.
- The Wizard must display recovery-required state and require explicit Owner action before any recovery routine or Journal finalization.
- After `COMMITTED_MATCH`, write the exact terminal Journal record and Setup receipt idempotently; after interruption, return to the same recovery-required state and never create a second Owner.
- Add fault-injection tests for DB commit/response/Journal crash windows, torn Journal write, concurrent reconcilers, Journal deletion/rollback, counter rollback, exact-session denial, `UNKNOWN` and `CONFLICT`.
- Test PostgreSQL 18 on Linux and Windows using the actual approved routines and catalog permissions. Disposable primitive tests do not establish production catalog access.

This approval authorizes source implementation and disposable tests only. It is not implementation acceptance, independent review, production database authorization, or merge approval.
## 9. Non-authorizations and disposition

This successor does not authorize production SQL/DDL, Migration 0010/0017 application, production role/schema/membership/grant changes, credential or TPM/NV provisioning, Owner binding, active Wizard/Named Pipe Bootstrap, API Login/feature activation, G1, Runtime, deployment or Go-Live.

The current implementation remains PARTIAL until the active authenticated pipe/handler, actual Journal/CNG/TPM implementation, exact PostgreSQL routines and caller path, adversarial proof, exact-head CI and independent review are complete. Hardware power-cut and real TPM NV durability cannot be claimed from mocks or disposable fixtures.

**Disposition:** v0.6 remains immutable; this v0.7 successor records the 2026-12-11 local-owner recovery decision. Source implementation/testing may proceed within Section 8; production and runtime activation remain NOT AUTHORIZED.
