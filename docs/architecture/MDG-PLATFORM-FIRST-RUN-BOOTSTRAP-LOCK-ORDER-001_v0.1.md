# Platform First-Run BOOTSTRAP_ONLY Transaction and Lock-Order Proposal

| Field | Value |
|---|---|
| Document ID | MDG-PLATFORM-FIRST-RUN-BOOTSTRAP-LOCK-ORDER-001 |
| Version / Date | 0.1 / 2026-12-14 |
| Baseline | `main` at `308ddfd87d821ef99d67fcd19177edded0413c17` |
| Status | **PRE-G1 TECHNICAL PROPOSAL — NON-NORMATIVE — PLATFORM / IDENTITYACCESS / ORGANIZATION ACCEPTANCE REQUIRED** |
| Tracking | Issue #164; PRs #165, #172, #181, #183, #185, #186, #187, #189; Organization Bootstrap Contract v0.3 |
| Runtime / SQL | **NOT AUTHORIZED** |

## 1. Purpose and authority

This proposal defines the missing transaction boundary for the first-run Organization operation that assigns the initial Product Owner to the one accepted MAIN Branch and DEFAULT Warehouse. It reconciles the already merged proof and command contracts into a candidate lock/acquisition sequence so that the dedicated `BOOTSTRAP_ONLY` evaluator can be implemented without inventing a cross-module order.

This is a proposal only. It does not accept a Platform global lock order, create an evaluator or Organization write consumer, reserve or authorize a migration, add a permission grant, activate a Host endpoint, or grant G1, Runtime, LAN, production or Go-Live authority. The Product Owner's accepted business values and BOOTSTRAP_ONLY policy remain unchanged.

## 2. Source facts on the current main baseline

The following facts are source-backed at the baseline SHA:

- **IdentityAccess / #185:** `IIdentityAccessBootstrapOwnerBindingContract.ResolveInitialOwnerBindingInTransactionAsync` accepts the already-open caller connection and transaction. The Infrastructure implementation checks the installation-scoped immutable Product Owner binding, enabled Account, matching append-only O-46 Claim operation and consumed/unrevoked challenge. It acquires `FOR SHARE` locks and retains them to the caller's transaction end. The decision is evidence of binding only; it is not Organization permission.
- **Local continuation / #186:** `InitialSetupLocalContinuationVerifier` consumes a server-created, one-use local Pipe handshake context, validates the current ServiceInstanceId and same Windows SID + AuthenticationId/LUID + Terminal Services SessionId, inspects the committed O-46 Journal read-only, and checks the exact Platform OwnerBound receipt. Its proof is not a DB Owner-binding decision, Permission decision or authority to write Organization.
- **Permission boundary / #187 + #189:** `organization.bootstrap.assign_initial_owner_resources` is known as `BOOTSTRAP_ONLY`, is never role-grantable, has no Owner default grant or User Grant/Deny path, and is hard-denied by ordinary IdentityAccess Session/DB permission evaluation. A separate server-side pre-login evaluator is required.
- **Organization command/receipt / #172 + #181:** the command accepts server-trusted InstallationId + SetupOperationId and normalized shop name, not Owner AccountId or client resource IDs. The server-side verified Owner AccountId participates in the canonical fingerprint. The receipt carries Organization, Unit, Branch, Warehouse, Owner and both assignment IDs. Installation-wide receipt reconciliation distinguishes exact replay, changed-payload conflict and a different operation after initialization.
- **Platform lifecycle / #165:** Platform completion remains distinct from authentication. Completed requires the three module-owned receipts; after completion the client must hand off to normal Login, and Dashboard access still requires successful Login.
- **Business constants / #183:** the accepted initial values remain `SHOP`, `MAIN`, `DEFAULT`, «شعبه اصلی» and «انبار پیش‌فرض», ACTIVE statuses, and the two independent initial Owner assignments.

The IdentityAccess Platform participant contract v0.1 explicitly states **GLOBAL PLATFORM ORDER NOT ACCEPTED**. The broader Platform–Inventory–IdentityAccess reconciliation v0.1 also remains non-normative. Neither document establishes a production lock order for this first-run command.

## 3. Candidate request and proof protocol

### 3.1 Before opening the database transaction

1. The Desktop first-run flow obtains a fresh handshake from the dedicated local continuation Pipe. The O-46 Owner-creation Pipe is not reopened or extended.
2. The server verifies the one-use handshake using the #186 verifier. Journal/file I/O, Pipe waits and local Windows token inspection finish **before** any database transaction or row lock begins.
3. Any local proof result other than `AuthenticatedLocalOperator` is Deny / RecoveryRequired / Unavailable. No database write is attempted.
4. The resulting opaque local proof remains in-process only. Wizard fields cannot construct or replace its InstallationId, SetupOperationId, AccountId, OwnerBound receipt identity or Windows-session binding.

### 3.2 Inside the one Organization-owned transaction

The proposed transaction uses one open PostgreSQL connection, one caller-owned transaction and candidate `READ COMMITTED` isolation. The final isolation level, transaction deadline, lease margin, timeout and retry budget require Platform and affected-owner acceptance plus PostgreSQL 18 evidence; no numeric values are inferred here.

The proposed sequence is:

| Candidate rank | Participant / operation | Required behavior |
|---:|---|---|
| 00 | Organization first-run idempotency / installation singleton gate | Serialize all first-run attempts for one InstallationId using a server-derived database key or the finally accepted equivalent. Never accept a key from the client. The exact primitive, namespace, expression, uniqueness rules and permissions remain subject to DBA/Platform review. |
| 10 | Organization receipt reconciliation | Read the installation-wide committed receipt under the serialization gate. Exact current-contract replay returns the authoritative receipt without recreating resources. Same operation with another fingerprint returns IdempotencyConflict. A different SetupOperationId after initialization returns AlreadyInitialized / RecoveryRequired. Corrupt, inaccessible or inconsistent root/receipt state fails closed. |
| 20 | IdentityAccess Owner Binding + O-46 Claim participant | Only when no committed Organization receipt exists, invoke #185 through its public contract on the same connection/transaction. The method must verify and lock the canonical installation binding, enabled Account, matching Claim operation and consumed/unrevoked challenge. Do not query IdentityAccess private tables from Organization. |
| 30 | Proof correlation and BOOTSTRAP_ONLY policy check | Compare the local #186 proof and #185 decision for the exact same non-empty InstallationId + SetupOperationId + AccountId. Require current supported contract versions; exact permission key and `BOOTSTRAP_ONLY` mode; fixed MAIN/DEFAULT scope; exact normalized command payload and canonical fingerprint. OwnerBound alone never authorizes. Ordinary Session/Role/DB permission paths are not called to obtain an Allow. |
| 40 | Organization root and shop Unit | Create exactly one installation-level Organization root and one `SHOP` OrganizationUnit with accepted status. Enforce installation singleton and deterministic resource ownership. |
| 50 | Branch then Warehouse | Create one active `MAIN` / «شعبه اصلی» Branch before one active `DEFAULT` / «انبار پیش‌فرض» logical Warehouse. No extra branch, warehouse, section, shelf or bin is created. |
| 60 | The two independent assignments | Create exactly one AccountBranchAssignment for MAIN and one AccountWarehouseAssignment for DEFAULT, both for the verified Owner AccountId. Branch assignment does not imply Warehouse access. Use server-generated IDs. |
| 70 | Immutable relationship history | Append all required Organization-owned history in the same transaction. No update/delete or history bypass is introduced. |
| 80 | Local audit intent / outbox | Append the required source-local audit intent atomically. No remote AuditSecurity network call or durable ACK wait occurs under domain locks. |
| 90 | OrganizationCreated receipt / one-shot commit witness | Insert and finalize the exact Organization receipt in this same transaction. Candidate interpretation: this unique, fingerprint-bound receipt is the durable consumed marker for the one-shot Organization bootstrap decision; it must not be committed separately or as “in progress”. This interpretation needs Organization, IdentityAccess and Platform acceptance. If they require a separate durable consumption fact, that is a physical-contract change and must return to WG-0/Owner review before implementation. |

The rows above are a **candidate total order for this one first-run command**, not a declaration that all ranks are already part of an accepted Platform registry. The exact database serialization gate and the physical implementation of rank 00 are unresolved. Migration 0029 is not reserved, and the receipt store does not exist; therefore ranks 00 and 10 are design-only and cannot be implemented against a fabricated table, a client-supplied key or an unauthorized advisory-lock routine. If the serialization gate cannot be proven without acquiring a lower-ranked resource after a higher-ranked one, stop and revise the proposal rather than silently changing the order. The `PRODUCT_OWNER_DIRECT` policy means this narrow bootstrap path does not introduce a maker-checker approval participant; it does not waive the proof, resource-state, concurrency, history or audit-intent requirements. If an approval participant is later required, its placement must be reconciled before implementation.

### 3.3 Commit and Platform hand-off

- Organization commits the root, shop Unit, Branch, Warehouse, both assignments, immutable history, local audit intent and OrganizationCreated receipt together.
- The receipt's `InstallationId`, `SetupOperationId`, `OwnerAccountId`, step/version, payload fingerprint and generated resource/assignment IDs are returned as authoritative Organization evidence.
- Only after that commit may Platform append its `OrganizationCreated` lifecycle receipt. No Platform lifecycle state mutation, Accounting write or network call is performed inside the Organization transaction.
- Accounting remains a separate subsequent module-owned transaction using the selected Jalali fiscal year and its own receipt. This proposal does not create a FiscalPeriod.

## 4. One-shot semantics and replay/recovery

The one-time authorization is consumed only by the successful commit of the Organization-owned transaction. The candidate durable consumption witness is the exact OrganizationCreated receipt described in §3.2 rank 90; it binds the accepted BOOTSTRAP_ONLY key/mode through the v2 canonical fingerprint and records both assignment IDs and the verified Owner AccountId.

- **Pre-commit rollback:** all staged Organization facts, audit intent and receipt roll back together. The local handshake/proof is not reusable; a retry requires a fresh local continuation handshake for the same operation and a fresh verification of the committed OwnerBound evidence.
- **Exact committed replay:** after re-entering through an authenticated local continuation, the same InstallationId + SetupOperationId + normalized payload returns the exact durable receipt and existing identifiers. It does not execute a second assignment or resource write.
- **Changed fingerprint:** return IdempotencyConflict; do not reinterpret or partially repair the payload.
- **Different operation after an installation root exists:** AlreadyInitialized / RecoveryRequired; never start a second Owner/bootstrap operation.
- **Unknown commit acknowledgement:** use a new read-only reconciliation transaction and the authoritative Organization receipt. Exact matching receipt means committed/replayed. Root-without-receipt, mismatched receipt, corrupt evidence or unavailable database means RecoveryRequired. Do not synthesize a receipt or delete committed business facts.
- **Missing/mismatched proof:** Deny / RecoveryRequired before any Organization insert. No `PRODUCT_OWNER_DIRECT` attribution mode or OwnerBound receipt can bypass this condition.

## 5. Concurrency and failure evidence required before acceptance

The following PostgreSQL 18 disposable tests are required before the order can be made normative:

| ID | Scenario | Required observable result |
|---|---|---|
| FR-BOOT-01 | Two concurrent first-run attempts, same installation and same operation | The second waits at the accepted serialization gate; one Organization fact set and one exact receipt exist; second returns exact replay. |
| FR-BOOT-02 | Two concurrent first-run attempts, same installation and different operations | At most one wins; loser observes AlreadyInitialized / RecoveryRequired; no second root or Owner assignment. |
| FR-BOOT-03 | IdentityAccess Owner binding/account/Claim/challenge mutation races | Mutations that would invalidate the binding wait behind #185 row locks through Organization commit; if the mutation wins first, the bootstrap proof is not Allow. Capture `pg_blocking_pids()` and SQLSTATE. |
| FR-BOOT-04 | Local proof / DB Owner proof mismatch | Different InstallationId, SetupOperationId, AccountId, OwnerBound receipt, contract version or current local-session binding produces no Organization writes. |
| FR-BOOT-05 | Scope/fingerprint tampering | Any changed shop name, permission key/mode, MAIN/DEFAULT code/name/status or Owner binding is a conflict/deny. No client-supplied ID or scope is accepted. |
| FR-BOOT-06 | Rollback before commit | Zero root, Unit, Branch, Warehouse, assignments, history, outbox intent and receipt remain. Same operation may retry with a fresh local handshake. |
| FR-BOOT-07 | Commit succeeds but acknowledgement is lost | Read-only receipt reconciliation returns the exact original identifiers; no duplicate resources or assignments. |
| FR-BOOT-08 | Root exists without matching receipt / receipt corrupt or inaccessible | RecoveryRequired; no guessed repair, synthesized receipt, new operation or destructive compensation. |
| FR-BOOT-09 | Ordinary IdentityAccess permission route or malicious stale Role grant | Both normal paths continue hard-denying the BOOTSTRAP_ONLY key. The only possible positive result is the dedicated pre-login evaluator after both proofs and exact scope. |
| FR-BOOT-10 | Timeout, cancellation, deadlock, lease boundary and service interruption | Bounded, classified outcomes; rollback/replay preserves exactly-once business effect; no unbounded wait or network/Windows call under DB locks. |

All experiments must use independent sessions and deterministic barriers, capture PostgreSQL 18 identity/configuration, SQLSTATE, blocking PIDs and final durable rows, and run on both supported Linux and Windows disposable targets. Sleeps or synthetic in-memory locks alone are insufficient.

## 6. Required technical acceptance

| Accountable boundary | Required acceptance |
|---|---|
| Platform | Accept rank 00/idempotency and singleton serialization, total order, transaction deadline/lease reserve, retry/deadlock/cancel behavior, unknown-commit reconciliation and lifecycle hand-off. |
| IdentityAccess | Accept the exact #185 participant footprint, its position in the proposed order, mutation-race coverage and the exact boundary between binding evidence and positive BOOTSTRAP_ONLY evaluation. |
| Organization | Accept receipt-as-consumption semantics, resource acquisition order, one-transaction writes, assignments, history/audit intent and recovery outcomes. |
| Security / Architecture | Independently review the threat model, capability lifetime, no-session/no-role bypass, replay semantics and exact-SHA PostgreSQL evidence. |
| WG-0 / DBA | Only after logical/physical acceptance, determine the receipt schema and migration custody. Candidate 0029 remains PROPOSED — NOT RESERVED. |
| Product Owner | Any change to accepted business values, permission key/mode, input shape or project authority remains an explicit Product Owner decision. No new business decision is requested by this proposal. |

## 7. Unresolved contract items that block a positive evaluator

The following items are intentionally not resolved by this proposal and must be closed before implementation:

1. **Normative lock order:** Platform must reconcile this candidate against the global registry and the existing IdentityAccess participant lock footprint. The IdentityAccess participant v0.1 says its global rank is not accepted. The broader Platform–Inventory–IdentityAccess reconciliation v0.1 is also non-normative. The exact order must account for every resource acquired in this transaction and all mutation paths that can race it.
2. **Rank 00 primitive and receipt custody:** determine the supported installation-scoped serialization primitive, namespace, lock expression/uniqueness and effective permissions. Do not infer a third PostgreSQL principal, new grant or routine. If the chosen primitive requires schema changes, routine creation or ACL expansion, it is blocked pending its own explicit owner/WG-0 authorization.
3. **Receipt-as-consumption semantics:** Organization, IdentityAccess and Platform must explicitly accept whether the exact OrganizationCreated receipt is sufficient to prove one-shot consumption. The candidate must be enforced by uniqueness and same-transaction write semantics, not by a process-local Boolean. Any additional durable consume record changes the physical contract and migration scope.
4. **Local proof scope and lifetime:** the #186 proof remains in-process and server-created. A future handler must keep it request-scoped, correlate it to the single command and reject reuse across a different InstallationId, SetupOperationId, AccountId, ServiceInstanceId or Windows logon session. No proof serialization or client replay is allowed.
5. **DB proof scope:** #185 must be called through its public contract on the same connection/transaction that owns the Organization writes. Its decision is only binding evidence; it does not mean that the exact BOOTSTRAP_ONLY action is authorized.
6. **Command fingerprint:** the handler must pass only the AccountId from the successful #185 decision to `ComputePayloadFingerprint`. The fingerprint must be recomputed from the normalized shop name and fixed accepted Organization values; caller-provided Owner/resource IDs are never accepted.
7. **Isolation/deadline/retry:** Platform and IdentityAccess must accept isolation, transaction deadline, lock timeout, lease reserve, cancellation, retry and deadlock policy with measured PostgreSQL 18 evidence. No values are selected here.
8. **Physical and WG-0 custody:** Organization 0019/0020 and candidate 0029 plus Accounting 0009 retain their existing non-authorized status. This proposal cannot be used to author DDL, EF mapping or a writer.

Until these gates close, the only permitted behavior is to display Organization/Accounting as pending or RecoveryRequired as appropriate. Do not return an Allow from a stub evaluator, set OrganizationCreated, append a synthetic lifecycle receipt or mark setup Completed.

## 8. Explicit non-authorization

This proposal does not authorize or implement:

- Positive evaluator code, a consuming handler, API route, Desktop registration or Host activation;
- SQL/DDL, schema, EF mapping, Migration 0019, 0020, 0009 or 0029 authoring/apply/reservation;
- permission seed, role grant, Owner default grant, User Grant/Deny, new identity, PostgreSQL principal, membership or privilege expansion;
- Organization or Accounting persistence/runtime, G1, Runtime, LAN, production, Go-Live or release.

**Candidate disposition:** the two required proof sources and the BOOTSTRAP_ONLY policy boundary are on `main`; their combination is not yet a safe positive authorization because the total lock order, receipt-as-consumption semantics, physical receipt custody and actual Organization transaction consumer remain unaccepted/unimplemented. Keep the system fail-closed until the acceptance and evidence gates in this proposal are closed.

**END — MDG-PLATFORM-FIRST-RUN-BOOTSTRAP-LOCK-ORDER-001 v0.1**
