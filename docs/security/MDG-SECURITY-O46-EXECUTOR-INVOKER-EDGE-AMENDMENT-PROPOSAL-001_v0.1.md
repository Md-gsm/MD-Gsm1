# O-46 — Proposed Single SET-Only Executor Invoker Edge

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O46-EXECUTOR-INVOKER-EDGE-AMENDMENT-PROPOSAL-001 |
| Version / date | 0.1 / 2026-11-28 |
| Status | **OWNER-AUTHORIZED FOR INDEPENDENT SECURITY/ARCHITECTURE REVIEW ONLY — NOT APPROVED FOR IMPLEMENTATION** |
| Change type | Narrow proposed amendment to the v0.5 no-membership rule |
| Tracking | Issue #118; related Issues #117 and #121; design context PR #124 |
| Baseline reference | PR #124 branch `design/o46-no-third-reader-replay-reconciliation-20261128`; v0.5 file blob `bf2c73a7ba7e5ff58be90a61bf1312f86d05c231` |

## 0. Authorization boundary

On 2026-11-28 the Product Owner authorized this single, tightly bounded candidate to be submitted for independent review:

> One direct PostgreSQL role-membership edge from the already-required API runtime LOGIN (created by the central installer under Issue #121) to the existing O-46 `NOLOGIN` role `mdgsm_bootstrap_executor`, with `ADMIN=false`, `INHERIT=false`, and `SET=true`, solely to permit the fixed O-46 Issue/Claim routines to be invoked from the authenticated local Windows Named Pipe bootstrap handler.

This is permission to **propose and review** the exception. It is not acceptance of the amendment, implementation authorization, a database change, or permission to write or apply SQL/DDL.

The current v0.5 document remains unchanged and continues to prohibit every new membership. This proposal has no effect unless it receives independent Security/Architecture approval and a subsequent explicit Product Owner acceptance. Even after that, implementation would require the other O-46, migration, provisioning, target-catalog, and exact-SHA gates to pass.

## 1. Proposed exact exception

The only role edge under consideration is:

| Attribute | Required value |
|---|---|
| Granted role | `mdgsm_bootstrap_executor` |
| Member role | The exact, already-provisioned API runtime LOGIN from Issue #121, identified from the real target catalog before any implementation |
| `ADMIN` | `false` |
| `INHERIT` | `false` |
| `SET` | `true` |
| Direction | API runtime LOGIN is the member; Executor is the granted role |
| Count | Exactly one direct membership edge |
| Lifetime | Persistent only for the lifetime of this approved product role model; no session/user-specific or temporary role is added |

Conceptual PostgreSQL membership statement (not executable; the LOGIN identifier is deliberately unresolved):

```sql
GRANT mdgsm_bootstrap_executor
TO <exact_api_runtime_login_verified_from_issue_121>
WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;
```

The statement above is illustrative only. It must not be copied into a migration or run against any database. The actual LOGIN name, owner/authority able to create the membership, and exact target database must first be established from the approved installation/provisioning design and a read-only target-catalog export.

No additional LOGIN, `NOLOGIN` role, membership, database, schema, routine, View, table, sequence, grant, default privilege, owner transfer, or privilege expansion is included in this proposal.

## 2. Intended runtime boundary

The only intended call path is:

1. The central Windows API service is running under its already-defined service identity. Its local Named Pipe endpoint is not exposed to remote clients.
2. The service authenticates each Named Pipe client from the server-side pipe token, capturing the approved SID + AuthenticationId/LUID + TokenSessionId + ServiceInstanceId tuple. Caller-supplied identity fields are never trusted.
3. Only after the local bootstrap handler has accepted the authenticated request and validated its operation state may it obtain a dedicated, short-lived database connection for the bootstrap operation.
4. Inside one explicit short `READ COMMITTED` transaction on that connection, the handler changes to `mdgsm_bootstrap_executor` using a transaction-local role switch (`SET LOCAL ROLE`). It then invokes only the two exact, fixed-signature O-46 routines.
5. The transaction is committed or rolled back. The role switch must be reset by transaction end. Before a connection can return to a pool, the service must verify `session_user` is still the expected API LOGIN and `current_user` has returned to that LOGIN. If that cannot be proven, the connection is discarded, not pooled.
6. No ordinary HTTP/API request, background worker, migration runner, installer process, desktop client, CLI, or arbitrary local process may use this call path.

The handler must never issue an unqualified/generic routine dispatch. It may call only:

- `identity_bootstrap.issue_initial_owner_challenge_v1(...)`
- `identity_bootstrap.claim_initial_product_owner_v1(...)`

The two routines remain `VOLATILE SECURITY DEFINER`, owned by the separately approved `mdgsm_identity_bootstrap_fn_owner`. Their exact signatures, safe `search_path`/`proconfig`, owner, source/package fingerprints, ACLs and required column privileges remain subject to the existing O-46 gates.

## 3. What the role edge does — and does not do

With `INHERIT=false`, the API LOGIN does not automatically inherit Executor privileges on connection. With `SET=true`, the API LOGIN can explicitly switch to Executor for a session/transaction. With `ADMIN=false`, it cannot delegate or revoke this membership for other roles.

The exception does **not** make Executor a LOGIN and does not authorize the API LOGIN to receive direct `EXECUTE` on the two functions. The intended function ACL remains Executor-only for the exact two signatures. Executor receives no SELECT/INSERT/UPDATE/DELETE/TRUNCATE/REFERENCES rights on bootstrap tables, no sequence access, and no broad schema/table rights. `mdgsm_runtime` attributes, grants and membership graph remain unchanged. `migration_runner` is not used at runtime.

The membership edge is a database role capability, not a database-verifiable assertion that the current request originated from a Named Pipe. PostgreSQL sees the authenticated API `session_user` and the selected `current_user`; it does not see or independently attest the Windows IPC path. Therefore the restriction to the local handler is enforced by the service's code and connection lifecycle, not by the membership edge itself. An arbitrary SQL execution path or compromise inside the API service process could also attempt `SET ROLE`. The independent reviewer must assess whether process-level isolation, dedicated connection ownership, code integrity, pool hygiene and hostile tests are strong enough. Do not describe the membership as cryptographically or database-enforced IPC authorization.

## 4. Explicit unresolved feasibility blocker: schema USAGE

This proposal does **not** establish that the single membership edge is sufficient to invoke the routines.

PostgreSQL requires both the applicable routine `EXECUTE` privilege and `USAGE` on the containing schema to access an object in that schema. The PostgreSQL 18 documentation says schema `USAGE` allows access/lookup of contained objects and that users normally need the schema owner to grant `USAGE` before they can use objects in another schema:

- https://www.postgresql.org/docs/18/ddl-priv.html
- https://www.postgresql.org/docs/18/ddl-schemas.html

The current O-46 catalog evidence reports that `identity_bootstrap` does not exist in the disposable PostgreSQL 18.6 database. The v0.5 rule permits only the Executor's exact routine `EXECUTE` rights and prohibits any new grant; the current reservation for Migration 0017 does not authorize creating the schema. Consequently, this one-membership proposal does not yet prove a complete callable path.

**No schema `USAGE` grant is requested or authorized here.** The independent reviewer must determine whether an already-approved, exact schema-access path can exist within the current policy. If routine invocation necessarily requires a new `USAGE` grant to Executor, that is a second ACL exception and must be returned to the Product Owner as a separate explicit decision. Do not add it silently or bundle it into this membership proposal. If the single membership edge cannot work without an unauthorized additional grant, the result must be `BLOCKED` and O-46 database invocation must remain disabled.

## 5. Existing API LOGIN and service-boundary conditions

Issue #121 requires the central installer to provision one dedicated PostgreSQL LOGIN for the API runtime and protect its credential for the exact API service identity. Issue #117 identifies the Windows service as `MDGsmApi` running under `LocalService`, but neither issue currently proves an actual central target endpoint, actual `session_user`, or already-provisioned API LOGIN.

Before this candidate can be considered implementable, evidence must establish:

- the exact API LOGIN name and OID from the target catalog;
- that it is the existing API runtime LOGIN created by the approved Issue #121 provisioning path, not a newly invented O-46 LOGIN;
- that no client, desktop app, generic background worker, migration process or end user can obtain its credential;
- that the service stores and uses the credential only under the exact protected Windows service identity;
- that the bootstrap connection pool is isolated from ordinary API requests and cannot return a role-switched connection to a general pool;
- that no actual or transitive membership other than the one approved edge gives the API LOGIN additional role capabilities;
- that the real `session_user` on each bootstrap transaction equals the expected API LOGIN.

If Issue #121's final implementation shares the same LOGIN/connection capability across ordinary HTTP routes and the local bootstrap handler, the reviewer must explicitly assess the resulting blast radius. Do not assume that a named handler alone creates a separate security principal.

## 6. Required PostgreSQL semantics and negative proof

The proposed target catalog must prove all of the following on PostgreSQL 18.6:

- `mdgsm_bootstrap_executor` is `NOLOGIN`, `NOINHERIT`, non-elevated and has no unexpected role attributes.
- The API LOGIN has exactly one direct edge to Executor with `ADMIN=false`, `INHERIT=false`, `SET=true`; no indirect route or other role edge grants an equivalent or broader role capability.
- `pg_has_role(<api_login>, 'mdgsm_bootstrap_executor', 'SET')` is true, while `pg_has_role(..., 'USAGE')` is false before the transaction-local switch.
- After `SET LOCAL ROLE`, `session_user` remains the API LOGIN and `current_user` is exactly `mdgsm_bootstrap_executor`.
- Transaction commit, rollback, exception, cancellation, timeout, broken connection and pool checkout/check-in all return the connection to the API LOGIN context; uncertain state destroys the connection.
- Executor's effective privileges are limited to the exact two fixed routine signatures (plus any separately approved schema-access prerequisite, if one is ever explicitly accepted). It has no table, view, sequence, column, CREATE, ownership or administrative capability.
- `PUBLIC` has no unintended EXECUTE path to either O-46 routine; there is no generic function or dynamic-dispatch route.
- The function-owner's required column-level rights are evaluated separately and do not flow to the API LOGIN except while the reviewed SECURITY DEFINER routine executes.
- `mdgsm_runtime` role attributes, grants and membership graph are byte-for-byte/effectively unchanged; `migration_runner` remains unused by runtime.
- No third persistent O-46 principal, additional role, membership, View, table, sequence, routine, default privilege or grant appears.

The evidence must include both positive tests and negative tests from the actual API runtime LOGIN, including attempts to set unrelated roles, call functions outside the approved signatures, access bootstrap relations directly, exploit pool reuse after errors, and invoke the bootstrap route from non-Pipe/API request paths.

## 7. Required Windows/service and application proof

The independent review must examine the following service-side controls:

- The API LOGIN credential remains unavailable to desktop clients, end users, ordinary installers after provisioning, and unrelated Windows processes.
- The only code path that obtains a bootstrap connection is the local Named Pipe handler after successful server-side token authentication and session-binding validation.
- A remote Named Pipe client is rejected; an ordinary HTTP request cannot request a role switch or cause the bootstrap routine to run.
- Request payload fields cannot select a routine name, SQL fragment, role name, schema, connection string, or transaction mode.
- The role switch and both fixed-routine calls occur in a short explicit `READ COMMITTED` transaction; no TPM, filesystem, UI, network, or long-running work occurs while the transaction is open.
- No connection can be shared concurrently between the bootstrap handler and regular API traffic.
- Exception paths always rollback; connection state is inspected before reuse; state uncertainty permanently discards the connection.
- Process compromise remains a documented residual risk because the API service owns the credential and is a member of Executor. The review must decide whether this risk is acceptable for the local bootstrap threat model.

## 8. Required independent review questions

The Security/Architecture reviewer is asked to return a recorded finding for each question:

1. Is exactly one `SET=true / INHERIT=false / ADMIN=false` membership edge a sound least-privilege exception to v0.5, given that the API LOGIN can explicitly assume Executor?
2. Does the API service architecture provide enough isolation to prevent ordinary HTTP/background code from using the role capability? What is the effect if the service process or API LOGIN is compromised?
3. Is the dedicated API LOGIN from Issue #121 actually suitable for this use, or would its intended runtime use make the `SET ROLE` capability too broad?
4. Is the membership edge alone insufficient because the `identity_bootstrap` schema also requires `USAGE`? Can the complete call path be proven without another grant? If not, explicitly return this to the Product Owner; do not broaden the proposal.
5. Are `SET LOCAL ROLE`, transaction completion and connection-pool reset/discard requirements correct and sufficient under PostgreSQL 18.6?
6. Can the exact two-routine EXECUTE ACL, schema ownership, function-owner column rights and migration/provisioning boundary be preserved without repurposing `mdgsm_schema_owner` or using `migration_runner` at runtime?
7. Does the amendment need to supersede only the “no membership” sentence in v0.5, or do any other v0.5 constraints conflict and require a separately reviewed successor document?
8. What exact catalog queries, integration tests, CI gates and negative evidence are required before any implementation can be authorized?

A review that finds a missing caller, missing schema `USAGE`, broad API process exposure, unclear service LOGIN, or unproven pool reset must not be marked approved merely because the role edge syntax is valid.

## 9. Decision and change-control sequence

1. Keep v0.5 immutable and effective while this proposal is under review.
2. Run independent Security/Architecture review on the exact proposal SHA and record approval, request-changes, or rejection.
3. If the reviewer identifies any additional grant, principal, role, membership, schema object or privilege requirement, stop. Record the exact delta and obtain a separate Product Owner decision; do not extend the present authorization.
4. If the reviewer approves the exact single-edge exception with no unapproved expansion, prepare a clearly versioned successor/amendment to v0.5 that changes only the authorized membership rule and preserves all other restrictions. Create a full, timestamped backup of the current reference document before changing that reference.
5. Obtain explicit Product Owner acceptance of that successor document.
6. Only then may a separate implementation proposal be prepared. Actual target identities, one-time provisioning authority, schema/ACL prerequisites, migration ordering, CI evidence and production deployment gates remain independent.
7. No database or production change is permitted until all applicable gates pass and the exact implementation is separately authorized.

## 10. Present disposition

- This proposal is **review-only**.
- v0.5 remains the current effective policy; no membership is yet authorized.
- The proposed single membership is not proven sufficient because schema `USAGE` is an additional PostgreSQL object privilege and is currently unresolved.
- The actual API LOGIN and central target `session_user` have not yet been established by Issue #117/#121.
- The API service's process-level ability to use `SET ROLE` is a residual capability that requires explicit hostile security review.
- Migration 0017 remains `RESERVED — SQL NOT AUTHORIZED`.
- Migration 0010 remains `RESERVED — SQL NOT AUTHORIZED`.
- No role, membership, grant, schema, table, routine, secret, credential, TPM key/NV index, Wizard, Owner binding, runtime, listener, feature flag, G1 or Go-Live state has been created or activated by this proposal.

**Required outcome:** independent reviewer disposition on the exact proposal SHA. Until then, the O-46 PostgreSQL invocation path stays blocked.
