# O-46 — Exact-Replay Reconciliation and Executor Authorization Successor

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001 |
| Version / date | 0.6 / 2026-12-02 |
| Status | OWNER-APPROVED SOURCE-IMPLEMENTATION BASELINE; independent Security/Architecture and release acceptance OPEN |
| Supersedes | v0.5 only for the precise authorization clauses identified below |
| Tracking | Issue #118; implementation PR #125; central provisioning PR #133 |
| Authority | Product Owner decision O46-DB-AUTHZ-002 dated 2026-11-30 |
| Immutable predecessor | `MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.5.md` |

## 0. Authority and supersession

This successor records the Product Owner's explicit O46-DB-AUTHZ-002 decision. The v0.5 file remains immutable history. This version supersedes only the v0.5 prohibition on the single API-to-Executor membership and the related assumption that no new schema namespace access is required.

All other v0.5 rules remain effective, including exact replay, the two fixed-signature routines, READ COMMITTED semantics, shared transaction advisory lock, no Executor table/sequence/View access, no generic dispatcher, no second Owner, ServiceInstanceId restart isolation, Journal-loss fail-closed behavior, and no automatic recovery.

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

## 8. Non-authorizations and disposition

This successor does not authorize production SQL/DDL, Migration 0010/0017 application, production role/schema/membership/grant changes, credential or TPM/NV provisioning, Owner binding, active Wizard/Named Pipe Bootstrap, API Login/feature activation, G1, Runtime, deployment or Go-Live.

The current implementation remains PARTIAL until the active authenticated pipe/handler, actual Journal/CNG/TPM implementation, exact PostgreSQL routines and caller path, adversarial proof, exact-head CI and independent review are complete. Hardware power-cut and real TPM NV durability cannot be claimed from mocks or disposable fixtures.

**Disposition:** owner-approved implementation target recorded; source implementation/testing may proceed; production and runtime activation remain NOT AUTHORIZED.
