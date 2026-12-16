# IdentityAccess Contracts

This assembly is the public, versioned cross-module boundary. It contains request/response DTOs and typed authorization decisions only. It does not expose IdentityAccess persistence entities, private Application ports, credential hashes, session bearer tokens or recovery secrets.

## Published authorization boundary — v1.2

`IIdentityAccessAuthorizationContract` is the module-facing authorization boundary:

- `ResolveCurrentPrincipalAsync` resolves the current principal only from the validated server-side request context. It accepts no AccountId or actor claim from the caller.
- The principal snapshot contains opaque AccountId and SessionId, the credential/principal version, account/session state and the server authentication timestamp.
- `EvaluateCurrentPermissionAsync` evaluates one exact permission key for the current principal. The IdentityAccess-owned persistence query checks the exact active permission grant together with the same session's non-revoked state, lease, enabled account and current credential version in one PostgreSQL statement.
- `EvaluateCurrentPermissionInTransactionAsync` accepts the caller's already-open `DbConnection` and the `DbTransaction` belonging to that connection. It obtains the principal from the validated server request context, rechecks the exact current account/session/credential/permission facts and obtains PostgreSQL `FOR SHARE` locks on every IdentityAccess row contributing to an Allow decision: account, session, account-role membership, role, role-permission grant and permission. Those locks remain until the supplied transaction commits or rolls back. No caller-supplied AccountId, session, role, owner flag or token is accepted.
- Permission results distinguish Allowed, Denied and Unavailable. Unknown keys, stale or absent sessions, transaction/connection mismatch and dependency failures never produce Allow.
- `ResolveCurrentProductOwnerAuthorityAsync` resolves the current validated AccountId/SessionId against the O-46 immutable `identity.product_owner_bindings` row. It returns BoundOwner, NotOwner or Unavailable; a missing/denied binding store is never interpreted as NotOwner.
- An authenticated bound Product Owner receives every known ordinary IdentityAccess permission without requiring employee role/grant rows. The single approved `BOOTSTRAP_ONLY` permission remains denied by normal session authorization. Product Owner is not represented by a synthetic `SuperAdmin` role, and no caller-supplied owner flag is accepted.
- The current binding contract version is 1.0. O-46 remains the only initial enrollment path; binding transfer, deletion, recovery and emergency-disable workflows are not introduced by the normal permission evaluator and remain separately controlled.

Decision values are immutable and include the contract version. They contain no access token, credential, secret or internal IdentityAccess persistence type.

## Consistency and transaction boundary

The request-time API is a point-in-time decision. The transaction-scoped API can retain the IdentityAccess authorization rows stable through a caller-owned local PostgreSQL transaction, provided the caller uses the same open connection and transaction for both the guard and protected write.

This is a reusable IdentityAccess mechanism, **not** approval of a Platform-wide lock order and **not** proof of Organization integration. A mutating cross-module consumer must not call this API until Platform publishes and affected module owners accept the complete lock order across IdentityAccess, the consumer's domain aggregates, idempotency receipts, approvals, history and outbox. The consumer must use the same local transaction for its protected mutation, required domain history and local outbox. It must also pass concurrency, timeout, deadlock, rollback, crash and unknown-commit/replay tests.

The current Host session middleware applies to the existing protected Persons/password/heartbeat and `/api/v1/identity/access-context` routes. No Organization route or runtime module exists yet. Any future protected endpoint must be explicitly included in the authenticated route policy before consuming this contract.

## Product Owner authority

Product Owner authority is a distinct protected server-side binding, not a role, permission, username, caller-selected AccountId or client boolean. Normal session-based authority is resolved from the validated AccountId/SessionId and immutable O-46 binding; missing or inconsistent binding evidence yields Unavailable. Binding transfer, recovery, emergency disable and restoration are not introduced by the ordinary permission evaluator and remain separately controlled. The narrow Organization assignment exception does not authorize credential/session access, IdentityAccess role/permission mutation, impersonation or source RowScope bypass.

## Acceptance boundary

The public source contract and transaction-scoped IdentityAccess adapter are implemented on the closure branch. The IdentityAccess owner has accepted the IdentityAccess-owned API 1.2 semantics and local transaction-guard boundary in `MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.0`. The marked-disposable PostgreSQL proof invokes the actual adapter against the real `identity.*` schema and confirms competing session/account/membership/role/grant/permission mutations are blocked by `pg_blocking_pids()` until the protected transaction ends. Latest exact-head CI, Platform lock-order and lease-expiry acceptance, Organization-specific permission mapping/concurrence, a real Organization UnitOfWork consumer, and independent exact-SHA review remain separate gates.

Organization must consume only this Contracts assembly; it must not reference IdentityAccess Domain/Application/Infrastructure or query IdentityAccess private tables.

**Module contract version:** 1.2.


## Separate pre-login owner-binding evidence contract — v1.0

`IIdentityAccessBootstrapOwnerBindingContract` is a distinct, read-only contract for the attended first-run setup path. It accepts only the server-side InstallationId and SetupOperationId plus the caller's already-open PostgreSQL connection and transaction. The method locks the canonical `identity.product_owner_bindings` row, the bound `identity.accounts` row, and the matching `identity.bootstrap_operations` claim receipt and consumed `identity.bootstrap_challenges` row with `FOR SHARE` on that same transaction.

The result DTO carries the verified InstallationId, SetupOperationId and AccountId plus binding-contract version 1.0. It deliberately contains no SessionId, numeric BindingVersion, role, PermissionKey or Allowed result. It proves only the immutable owner binding and matching claim receipt; it does not authenticate the local setup operator and is not an authorization decision. Normal session-based owner authority is resolved separately from the validated session plus installation-scoped binding; no transfer or mutable owner-assignment API is added here.

The identifiers must come from trusted server-side Platform setup context. They must never be accepted from Wizard input, HTTP route/body/query values or client claims. This contract does not publish an endpoint, grant a permission, consume a bootstrap authorization, or approve any production cross-module write. A consumer remains blocked until the separate local-continuation proof, exact active command-permission decision, Platform lock order and recovery contract are implemented and accepted.

