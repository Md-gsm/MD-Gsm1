# IdentityAccess Pre-Login Owner-Bound Authorization — Design Proposal

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 |
| Version / Date | 0.1 / 2026-12-13 |
| Status | DESIGN PROPOSAL ONLY — IDENTITYACCESS / PLATFORM / SECURITY OWNER DECISIONS REQUIRED |
| Related contracts | IdentityAccess Authorization API 1.2; Product Owner Principal Binding v0.2; Organization Assignment Scope v0.7; Organization Assignment Physical Design v1.7 |
| Related work | Issue #164; PR #172; PR #181; PR #183 |

## 1. Purpose

The first-run Wizard must create the initial Organization resources and the initial Owner's Branch and Warehouse assignments in one Organization-owned transaction. The Organization assignment policy requires two independent authorization facts: an exact, active, command-specific IdentityAccess permission decision, and a protected Product Owner binding decision for the same actor.

The current IdentityAccess contract cannot provide both facts during pre-login bootstrap:
- `OwnerBound` is durable evidence of the owner AccountId for one InstallationId + SetupOperationId. It is not proof of an authenticated request session and is not a permission grant.
- `EvaluateCurrentPermissionInTransactionAsync` obtains the principal from the validated live request session. It cannot authorize the pre-login Wizard operation.
- `ResolveCurrentProductOwnerAuthorityAsync` currently returns `Unavailable` and is not transaction-scoped.

This proposal asks the accountable owners to decide whether IdentityAccess may expose a narrowly scoped, transaction-bound bootstrap authorization proof. It does not silently change the current contract.

## 2. Non-negotiable invariants

Any accepted design MUST preserve all of the following:

1. No AccountId, owner flag, role, permission result, installation identifier, setup operation identifier, or authority claim supplied by the Wizard/client is trusted as authorization input.
2. IdentityAccess obtains the target AccountId only from its own verified durable OwnerBound receipt for the exact InstallationId + SetupOperationId.
3. OwnerBound evidence alone never means authenticated, Owner, or Allowed.
4. The exact Organization command permission is evaluated independently and must return Allowed. Unknown, inactive, absent, denied, stale, inconsistent, or unavailable permission decisions fail closed.
5. The Product Owner binding is independently verified as the immutable binding for that installation and the same AccountId.
6. Both decisions must have an accepted consistency/linearization rule that remains valid through the Organization transaction's commit or rollback. A point-in-time read without transaction protection is insufficient.
7. The bootstrap authority is one-time, operation-scoped, purpose-scoped, short-lived, non-transferable, non-replayable except for exact idempotent recovery, and unavailable to ordinary API/client routes.
8. No general SuperAdmin, System Manager, DBA, Windows administrator, service identity, role-name, username, email, GitHub identity, or client-claim fallback exists.
9. No owner assignment is written unless IdentityAccess and Organization can participate in the same accepted local PostgreSQL transaction, with the approved lock order, immutable history, idempotency, concurrency and local audit-intent requirements.
10. The normal Login flow remains after Wizard completion. This proposal does not sign the user in automatically or create a normal interactive session as a side effect.

## 3. Candidate design for owner review — one-shot bootstrap proof

The candidate to evaluate is an IdentityAccess-owned, server-only bootstrap authorization context. It is not a session and must never be represented as one.

A future contract could accept only an opaque, non-client-constructible context produced by a trusted server-side bootstrap coordinator after IdentityAccess has verified:
- the installation scope and active setup ceremony;
- the exact durable OwnerBound receipt;
- the exact InstallationId + SetupOperationId + receipt identity;
- the expected first-run Organization assignment purpose;
- the current bootstrap lifecycle state and replay/consumption state.

The context would be bound to the exact owner AccountId resolved by IdentityAccess, the exact installation and setup operation, the exact command purpose, an expiry/nonce, and the caller's already-open PostgreSQL connection/transaction. The Organization consumer would not supply or override the AccountId.

Inside that same transaction, IdentityAccess would independently:
- verify the bootstrap context and its one-time lifecycle;
- verify the immutable installation-to-AccountId Product Owner binding;
- evaluate the exact approved command permission using a separately approved bootstrap permission rule;
- lock every row/evidence item needed to keep both decisions valid through transaction end;
- return a typed result that distinguishes Allowed, Denied and Unavailable and records the exact principal, operation, permission key, binding version and contract version without exposing secrets.

The bootstrap context must be consumed atomically with the Organization transaction. A rollback must not leave a partially consumed proof that makes a legitimate exact retry impossible; a committed operation must not permit reuse for a different payload, account, installation, setup operation, or command. Unknown-commit recovery must use the exact durable operation receipt, not re-execute a new authorization ceremony.

This is a candidate for owner review, not an accepted API shape. The exact trust source, context custody, transaction participation, expiry, replay semantics, restart recovery and failure states remain to be designed and tested by IdentityAccess/Platform/Security.

## 4. The local OwnerBound receipt is not a PostgreSQL transaction participant

The current OwnerBound receipt is persisted in the installer-owned Central Setup state file. That file is durable setup evidence, but it is outside PostgreSQL. Reading it before opening a database transaction, holding an in-process mutex, or re-reading it later does not make the file part of the PostgreSQL transaction. PostgreSQL cannot lock the file, roll back a file read, or guarantee that the file's contents remain unchanged through the database commit.

Therefore, no implementation may claim that the local receipt itself is transactionally locked or atomically committed with Organization resources and assignments. A transaction-scoped authorization proof must not inherit that false assumption.

IdentityAccess / Platform / Security must decide how to establish a stable, server-verifiable representation for the exact OwnerBound fact and its installation/setup-operation scope. Candidate classes for review—not a selected schema or implementation—include:
- a database-verifiable binding/evidence representation that can be checked and protected under the same PostgreSQL transaction and accepted lock order; or
- a trusted, immutable, cryptographically verifiable proof snapshot issued from the protected setup evidence, combined with a database-enforced operation claim/consumption and exact-replay protocol that defines the linearization point.

For either class, owners must explicitly decide the trusted issuer and key custody, evidence authenticity and freshness, binding to InstallationId + SetupOperationId + ReceiptId + AccountId, behavior if the local state file is later altered or unavailable, transaction/lock semantics, replay and unknown-commit recovery, and how the design prevents a stale or substituted proof from authorizing a different operation. A local file lock or process-local cache alone is not sufficient.

This section deliberately does not define a table, column, SQL function, migration, key format, or DDL. It records a blocking design question for owner decision; it does not authorize implementation.

## 5. Permission semantics remain an independent decision

The proposal does not invent or publish an `organization.*` permission key, catalog entry, role mapping, grant, seed, or default privilege.

Before implementation, IdentityAccess and Organization owners must explicitly accept:
- the exact permission key for each first-run assignment command or the narrowly defined first-run command;
- whether and how the initial Owner account is eligible for that exact permission during bootstrap;
- the bootstrap permission evaluation semantics and evidence source;
- the role/grant lifecycle and the consequences of any catalog change, including the effective SuperAdmin role matrix.

A bootstrap proof cannot turn an unknown key into Allow. A Product Owner binding cannot substitute for the exact permission decision. If the required permission is not present and valid under an accepted rule, first-run assignment must fail closed.

## 6. Alternatives and incompatibilities

### A. Reuse the normal live-session guard without modification

Not viable for the current pre-login Wizard. It requires a validated current session, while the agreed user experience does not sign the Owner in automatically and Login occurs after Wizard completion.

### B. Treat OwnerBound receipt as the authenticated principal or permission

Rejected. The receipt proves a durable setup fact and AccountId association; it does not prove a live session, user presence at the assignment command, or an exact permission grant.

### C. Skip the exact permission check for the first-run operation

Rejected by the current Organization physical design v1.7. It would be a permission bypass, even if narrowly described. Any change to that invariant requires an explicit owner decision and a controlled successor to the governing design; it cannot be smuggled into implementation.

### D. Defer assignments until after normal Login

Incompatible with the currently accepted first-run requirement that the initial Owner Branch and Warehouse assignments be created in the same Organization-owned transaction as the Organization root, OrganizationUnit, Branch, Warehouse, and OrganizationCreated receipt. Reconsideration would require an explicit Product Owner change to the Wizard completion contract.

## 7. Required owner decisions

IdentityAccess, Platform and Security must decide and record:

1. Whether a one-shot, server-only, transaction-bound bootstrap authorization context is an acceptable form of pre-login authority without creating a normal session.
2. Which trusted component issues/validates it and which owner controls its lifecycle and protected evidence.
3. How exact command-specific permission is evaluated during bootstrap, including the accepted permission key and initial Owner grant/eligibility.
4. How Product Owner binding and permission rows/evidence are locked or otherwise linearized through the Organization transaction.
5. How the context behaves on rollback, process restart, expired ceremony, duplicate request, changed payload, unknown commit and exact replay.
6. Whether the existing transaction/lock design can satisfy Platform's approved global lock order and all data-owner boundaries.

Until these decisions are accepted, the existing fail-closed behavior remains correct and must not be weakened.

## 8. Required proof before production use

At minimum, independent tests against disposable PostgreSQL must demonstrate:
- forged or client-supplied AccountId/owner/context is rejected;
- OwnerBound receipt for another installation or setup operation is rejected;
- missing, duplicate, corrupt, stale or unavailable binding fails closed;
- exact permission missing, unknown, inactive or denied fails closed even when OwnerBound is valid;
- session/credential/grant/binding lifecycle changes cannot invalidate an Allow before transaction end;
- concurrent attempts to consume the same bootstrap context serialize safely;
- exact idempotent replay returns the original durable outcome; changed-payload replay is rejected;
- rollback, process restart and unknown commit preserve safe recovery without authorizing a second operation;
- organization resources, both initial assignments, immutable history, idempotency receipt and local audit intent commit or roll back atomically;
- normal Login remains unavailable until Wizard completion and is not implicitly established by bootstrap;
- no general API route, System Manager, SuperAdmin, DBA, service identity or client can invoke the bootstrap path.

## 9. Scope and non-authorization

This proposal changes no existing contract or behavior. It does not authorize source implementation, a public endpoint, a permission key/catalog change, role grant, seed, SQL/DDL, migration, table, database write, G1, Runtime, LAN, production Go-Live or release.

Candidate Migration 0029 remains PROPOSED — NOT RESERVED pending WG-0. Existing IdentityAccess APIs continue to fail closed. Organization first-run assignment Handler remains blocked until the required owners accept the design and the exact implementation/test gates pass.

**Disposition:** proposal ready for IdentityAccess / Platform / Security review; no technical or implementation approval implied.

**END — MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 v0.1**
