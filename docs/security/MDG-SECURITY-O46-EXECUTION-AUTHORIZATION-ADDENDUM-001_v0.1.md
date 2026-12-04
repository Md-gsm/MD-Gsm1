# O-46 — API-to-Executor SET Membership Authorization Addendum

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-EXECUTION-AUTHORIZATION-ADDENDUM-001 |
| Version / date | 0.1 / 2026-12-04 |
| Authority | Explicit Product Owner approval in the current PR #92 implementation session, reconciling O46-DB-AUTHZ-002 |
| Related baseline | `MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.6.md` |
| Supersedes | Only the conflicting sentence in `MDG-SECURITY-O46-IMPLEMENTATION-AUTHORIZATION-001_v0.1.md` that prohibits a membership edge |
| Status | OWNER APPROVED — SOURCE AND DISPOSABLE VERIFICATION ONLY |

## 1. Decision recorded

The Product Owner explicitly approved the one direct PostgreSQL membership required by the already-approved O-46 v0.6 execution contract:

- member: `mdgsm_api_runtime`
- granted role: `mdgsm_bootstrap_executor`
- `INHERIT FALSE`
- `SET TRUE`
- `ADMIN FALSE`

This is the only additional direct membership. The pre-existing `mdgsm_api_runtime → mdgsm_runtime` membership remains exactly `INHERIT TRUE, SET FALSE, ADMIN FALSE`. No other membership, nested role edge, additional principal, LOGIN, or role grant is approved.

This addendum expressly supersedes the older "no membership edge" wording in the 2026-12-04 implementation authorization record **only for this one exact edge**. It does not supersede any other security boundary in that record or in O-46 v0.6.

## 2. Unchanged restrictions

1. Exactly two new O-46 PostgreSQL principals remain permitted: `mdgsm_identity_bootstrap_fn_owner` and `mdgsm_bootstrap_executor`; both are NOLOGIN, NOINHERIT, non-elevated roles.
2. Executor receives schema USAGE on `identity_bootstrap` and EXECUTE on exactly the two fixed-signature O-46 routines. No direct table, column, sequence, view, schema CREATE, ownership, or administrative privilege is granted.
3. `mdgsm_api_runtime` receives no direct EXECUTE on either routine and no schema USAGE on `identity_bootstrap`. The SET-only edge does not confer inherited Executor privileges before the transaction-local role switch.
4. Only the authenticated local Named Pipe handler may invoke the two routines. The API-to-Executor membership is a database capability; it is not itself proof of Named Pipe provenance. API-process compromise and arbitrary SQL execution remain part of the independent threat review.
5. The connection is dedicated to O-46, loopback-only, uses READ COMMITTED, switches only with `SET LOCAL ROLE`, validates `session_user` and `current_user`, and is discarded on any uncertain rollback/reset.
6. The approved membership is provisioned only by the separate, explicitly invoked local Maintenance operation `ActivateExecutor`, after the two fixed routines and their ACLs pass read-only verification, before any Owner binding exists, and only while all API database sessions are drained. It is not created by Provision, Install, DbMigrator, API startup or the Named Pipe handler.
7. After an independently reconciled successful claim, the separate local Maintenance operation must revoke the API-to-Executor membership and verify that `pg_has_role(..., 'SET')` is false. No subsequent bootstrap operation is possible without a new, separately approved lifecycle decision.
8. No production membership, grant, role, DDL, credential or migration apply is authorized. Source implementation and explicitly disposable PostgreSQL 18 proof only.

## 3. PostgreSQL SET semantic limitation

PostgreSQL membership option SET TRUE permits both session-level SET ROLE and transaction-local SET LOCAL ROLE; the database privilege cannot be restricted to the LOCAL form only. The O-46 adapter uses only SET LOCAL ROLE, on a dedicated one-connection pool, and verifies that session_user and current_user return to the API identity after commit/rollback. This is an application-enforced usage pattern, not a PostgreSQL ACL invariant. API-process compromise or arbitrary SQL execution under the API LOGIN can use the same SET capability and remains an explicit residual risk for independent Security review.

## 4. Maintenance and migration boundary

The two Issue/Claim function definitions are maintained as the standalone source resource `scripts/maintenance/o46-fixed-routines.sql`, associated with—but not placed in—the reserved logical slot 0017. This preserves the canonical WG-0 registry state: `database/migrations/0017_...sql` remains absent, and no general-purpose migration is created. The standalone resource is installed only by the separately invoked local Maintenance operation, under the existing cluster-administrator root and an atomic transaction that assumes the NOLOGIN function-owner. The signed Maintenance package—not the Named Pipe, Wizard, Setup Service, API startup or normal migration runner—owns provisioning and ACL installation/verification.

This addendum does not create a third routine or helper, does not alter Migration 0010, and does not authorize applying either migration to a live/production database. WG-0 must reconcile the canonical Migration registry status and final SHA after the source and disposable verification are complete.

## 5. Acceptance evidence

Required disposable PostgreSQL 18 checks include exact membership options; no extra direct/transitive edge; API direct EXECUTE denied; API schema USAGE denied; Executor inherited USAGE denied before switching; SET LOCAL ROLE succeeds only inside the dedicated transaction; session_user remains API; current_user is Executor before the definer call and returns to API after commit/rollback; PUBLIC EXECUTE absent; Executor direct relation/column/sequence access denied; membership revoke removes SET capability; and the pre-existing runtime edge is unchanged.

**Disposition:** owner authorization for this exact source/fixture change is recorded. Production provisioning, runtime activation and Go-Live remain NOT AUTHORIZED.
