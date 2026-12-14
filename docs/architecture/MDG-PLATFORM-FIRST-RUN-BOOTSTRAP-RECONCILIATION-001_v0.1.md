# Platform First-Run BOOTSTRAP_ONLY — Four-Gate Technical Reconciliation

| Field | Value |
|---|---|
| Document ID | MDG-PLATFORM-FIRST-RUN-BOOTSTRAP-RECONCILIATION-001 |
| Version / Date | 0.1 / 2026-12-14 |
| Baseline | `main` at `ac3470e44e03d2c1558f6a819034f3058accc124` |
| Related | PR #190; Issue #164; #185; #186; #187; #189; Organization Bootstrap Contract v0.3 |
| Status | **PRE-G1 TECHNICAL RECONCILIATION — NON-NORMATIVE — ACCEPTANCE AND EXECUTION EVIDENCE OPEN** |
| SQL / DDL / Runtime | **NOT AUTHORIZED** |

## 1. Purpose and conclusion

This document resolves the four open questions from merged PR #190 into one bounded technical recommendation, identifies what existing source/tests actually prove, and records the exact evidence and acceptance still required.

It does not make the recommendation normative, claim module-owner acceptance, authorize a positive evaluator, or authorize SQL/DDL, migrations, production persistence, Host activation, G1, Runtime, LAN, Go-Live or release.

**Conclusion:** the first-run command can have a deterministic bounded lock order without pretending that current `main` has an accepted Platform-wide registry. A transaction-scoped PostgreSQL advisory lock is the preferred rank-00 candidate. The OrganizationCreated receipt is the preferred durable one-shot consumption witness. READ COMMITTED is the preferred isolation level for the gate/reconciliation sequence. These are recommendations, not accepted runtime contracts. Exact PostgreSQL 18 proof and independent acceptance remain mandatory.

## 2. Source facts verified on the baseline

1. **#186 local continuation:** the server consumes the authenticated one-use Pipe context, checks current ServiceInstanceId and exact original Windows SID + AuthenticationId/LUID + Terminal Services SessionId, inspects the committed O-46 Journal read-only, and verifies the exact Platform OwnerBound receipt. The Pipe context has a one-minute monotonic lifetime and is consumed before DB work. The returned proof is an in-process object containing InstallationId, SetupOperationId, AccountId, Owner receipt ID and current ServiceInstanceId. It is not a permission decision or DB binding proof.
2. **#185 IdentityAccess binding participant:** on the caller's already-open connection/transaction, the actual adapter locks and verifies in this order: immutable `identity.product_owner_bindings`; bound `identity.accounts`; matching `identity.bootstrap_operations` claim and `identity.bootstrap_challenges`. It proves binding only. It creates no Session, role, grant or BOOTSTRAP_ONLY Allow.
3. **#187/#189 permission boundary:** `organization.bootstrap.assign_initial_owner_resources` is BOOTSTRAP_ONLY, non-role-grantable, has no Owner default grant, and is hard-denied by ordinary session/role evaluators. A distinct dedicated pre-login evaluator is still required.
4. **Organization command contract:** `CreateFirstRunOrganizationCommand` owns the normalized shop name and trusted InstallationId + SetupOperationId. Owner AccountId is not a client input. Its canonical fingerprint includes the verified Owner AccountId and fixed SHOP/MAIN/DEFAULT values. The receipt contract contains Organization, Unit, Branch, Warehouse, Owner and both assignment IDs.
5. **Current PostgreSQL evidence is bounded:** the IdentityAccess proof invokes the real IdentityAccess adapter and proves its own row locks. Organization deterministic-order/idempotency proofs use disposable synthetic tables/functions; they do not execute a real first-run Organization writer. The current source tree has no first-run Organization persistence handler/receipt store, and the 0019/0020/0029 physical path is not authorized.
6. **Global registry source gap:** the Platform–Inventory–IdentityAccess reconciliation refers to Platform Lock-Order Registry v0.7, but that registry file is absent from current `main`. The current main tree contains only non-normative reconciliation and the IdentityAccess local participant contract; neither accepts a global order. The Inventory production module is also absent.

## 3. Gate 1 — bounded first-run acquisition order

### 3.1 Recommended order for this one command

This order is intentionally scoped to the first-run Organization command. It is not a global Platform registry and does not assign ranks to Inventory, Finance, Approval or unrelated commands.

| Rank | Resource / operation | Required rule |
|---:|---|---|
| Before DB | #186 local continuation | Complete Pipe, Windows-token and read-only Journal/Platform receipt verification before opening the DB transaction. No file, Pipe, Windows-token or network I/O under DB locks. |
| 00 | Installation-scoped serialization gate | Acquire one transaction-level advisory lock derived only from trusted server InstallationId. |
| 10 | Organization root/receipt reconciliation | Read immutable OrganizationCreated receipt and root state after the gate. Exact replay returns the original receipt; inconsistent state fails closed. |
| 20 | #185 IdentityAccess binding participant | Only when no committed receipt/root exists, invoke the public contract on the same connection/transaction. Preserve its internal order: binding → Account → Claim/Challenge. |
| 30 | Proof correlation and dedicated BOOTSTRAP_ONLY decision | Require #186 and #185 to agree on InstallationId + SetupOperationId + AccountId; exact contract versions; exact permission key/mode; fixed MAIN/DEFAULT scope; normalized fingerprint. No ordinary session/role evaluator is used. |
| 40 | Organization root and SHOP Unit | Create exactly one root and one SHOP Unit. Database uniqueness remains authoritative. |
| 50 | MAIN Branch, then DEFAULT Warehouse | Create Branch before Warehouse; both use accepted fixed values and Active status. |
| 60 | Initial assignments | Create independent AccountBranchAssignment and AccountWarehouseAssignment for the verified Owner. |
| 70 | Immutable history | Append required Organization-owned relationship history in the same transaction. |
| 80 | Local audit intent/outbox | Append local audit intent atomically. No remote AuditSecurity call or ACK wait under locks. |
| 90 | OrganizationCreated receipt | Insert immutable receipt last, in the same transaction as all Organization facts. It is the candidate durable one-shot consumption witness. |

The #185 adapter's internal lock order is source-backed and must not be changed casually. Its lock footprint is one participant in this bounded order; it is not equivalent to the normal Session/Role permission participant, which locks a different set of rows.

### 3.2 Why receipt reconciliation precedes #185

The #186 proof is already bound to exact InstallationId, SetupOperationId, AccountId and OwnerBound receipt. It is verified before DB work and is request-scoped. Under rank-00 serialization, a read-only lookup can distinguish:

- exact committed replay: same InstallationId, SetupOperationId, OrganizationCreated step, Owner AccountId and canonical fingerprint;
- same operation with changed fingerprint: IdempotencyConflict;
- a different operation for an initialized installation: AlreadyInitialized / RecoveryRequired;
- root without receipt, receipt without root, corrupt or inaccessible evidence: RecoveryRequired.

An exact replay is read-only and does not re-run the one-shot evaluator or recreate assignments. If no receipt/root exists, the transaction proceeds to #185 and the dedicated evaluator before any Organization insert. The local proof's AccountId is used only after #186 verification; #185 remains authoritative DB binding evidence for a new write.

### 3.3 Global-order boundary

This closes only the acquisition order for the first-run command. It does not close the missing Platform-wide registry. Current evidence does not establish a total order for IdentityAccess versus Inventory Reservation/StockPosition/ValuationPool, Organization Warehouse versus Inventory WarehouseCommitSequence, Finance/Accounting, Approval or AuditSecurity participants. None of those participants is enlisted in this first-run transaction today.

Before calling the order global/normative, Platform must restore or identify the canonical registry on main and reconcile all actually co-enlisted writers. Do not infer the missing v0.7 file or copy it from an unverified branch.

## 4. Gate 2 — rank-00 serialization primitive

### 4.1 Recommendation

Use PostgreSQL's built-in **transaction-level advisory lock** as the rank-00 candidate. Derive a signed 64-bit key in server code as the first eight bytes (big-endian two's-complement) of SHA-256 over:

`mdgsm:organization:first-run:v1:<canonical-lowercase-InstallationId>`

Then invoke the built-in `pg_advisory_xact_lock(bigint)` with that parameter.

This is design notation, not approved SQL or a migration. The key is server-derived; its fixed versioned namespace prevents accidental reuse; a hash collision can only cause unnecessary serialization, never replace the database uniqueness invariant. The transaction lock releases automatically on commit, rollback or connection termination. No table, schema, function, migration, PostgreSQL principal, membership or grant is created.

The advisory lock is a concurrency gate, not the durable invariant. Physical design must still enforce one Organization root per installation and one OrganizationCreated receipt per installation.

### 4.2 Conditions before acceptance

Platform/DBA must verify on supported PostgreSQL 18 that the configured application database identity can execute the built-in function under the actual effective ACL. If it cannot, stop; do not add a grant, role or routine as an implicit workaround.

Every first-run attempt must acquire the same key before receipt/root reconciliation. No path may acquire the advisory gate after taking an IdentityAccess or Organization aggregate lock. Hold it until the Organization transaction commits or rolls back. The lock wait must be bounded by an accepted finite `lock_timeout`.

## 5. Gate 3 — OrganizationCreated receipt as one-shot consumption witness

### 5.1 Recommended semantic decision

The successful commit of the one Organization-owned transaction is the one-time consumption point. The exact immutable OrganizationCreated receipt is the durable witness because it commits atomically with:

- the singleton Organization root and SHOP Unit;
- MAIN Branch and DEFAULT Warehouse;
- both independent initial Owner assignments;
- immutable relationship history and local audit intent/outbox;
- InstallationId, SetupOperationId, Owner AccountId, contract/step version and canonical payload fingerprint.

No separate IdentityAccess consumption table is recommended. IdentityAccess owns binding/claim facts and exposes a read-only transaction participant; Organization owns its command outcome and receipt. This avoids cross-module writes into IdentityAccess storage and avoids another principal or consumption writer.

### 5.2 Required uniqueness and recovery semantics

The physical contract must enforce at least:

1. one Organization root for each InstallationId;
2. at most one OrganizationCreated receipt for each InstallationId + step;
3. immutable receipt identity/fingerprint, with original SetupOperationId and verified Owner AccountId stored in the receipt.

The candidate key `(InstallationId, SetupOperationId, StepCode)` alone does not enforce one receipt per installation across two different SetupOperationIds. The stronger installation+step uniqueness is therefore a required physical-design amendment before 0029 is reserved or authored.

Outcomes:

- same installation + same operation + same fingerprint: exact replay of original receipt and IDs;
- same installation + same operation + changed fingerprint: IdempotencyConflict;
- same installation + different operation after receipt/root exists: AlreadyInitialized / RecoveryRequired;
- receipt/root mismatch or corrupt/inaccessible evidence: RecoveryRequired;
- rollback before commit: no durable consumption and no partial Organization facts;
- lost commit acknowledgement: reconnect and perform read-only receipt/root reconciliation; never blindly repeat writes.

The receipt is not a permission grant. It records that the exact authorized command committed. The dedicated evaluator must return Allow only after both proofs and exact scope are checked; its positive decision and receipt insertion must be in the same Organization-owned transaction. If that cannot be guaranteed, the receipt cannot be claimed as the consumption witness.

### 5.3 Required acceptance

Organization and Platform must accept the receipt semantics and stronger uniqueness rule. IdentityAccess must confirm it remains read-only for this command and does not require a separate consumption record in its schema. WG-0/DBA must review physical custody. Candidate Migration 0029 remains PROPOSED — NOT RESERVED; no SQL/DDL or reservation is authorized here.

## 6. Gate 4 — isolation, deadline, timeout and retry

### 6.1 Isolation recommendation: READ COMMITTED

Use one Organization-owned connection and one transaction at READ COMMITTED for the bounded sequence, subject to PostgreSQL 18 proof and acceptance.

The rank-00 advisory-lock acquisition is a statement that may wait for a competing transaction. Under READ COMMITTED, the subsequent receipt/root reconciliation statement gets a fresh snapshot after the wait and sees the winner's committed receipt. Under REPEATABLE READ, a snapshot established before the wait can remain stale for later statements in the same transaction. Never use a pre-gate receipt snapshot to decide that a second bootstrap may proceed.

The IdentityAccess #185 participant then takes its exact row locks in that same transaction. No separate connection or nested transaction is permitted.

### 6.2 Deadline model

The one-minute lifetime belongs to the authenticated Pipe handshake context consumed by #186 **before** the database transaction. The returned #186 proof is a server-created in-process object and is not a normal IdentityAccess Session. The #185 pre-login binding participant does not acquire or depend on `identity.sessions` lease rows. A normal session-lease margin must therefore not be invented for this pre-login command.

The command still requires a finite server-enforced transaction deadline, with:

`lock_timeout < statement_timeout <= transaction_deadline`

The application must reserve a measured commit/finalization budget inside that deadline. Numeric values are not selected here: derive them from Linux and Windows PostgreSQL 18 measurements under cold start, normal contention and induced blocking, then accept them. Pass the in-process proof only to one request-scoped command; do not cache or reuse it.

### 6.3 Failure classification

- lock timeout: bounded Unavailable/Retryable result; release transaction and locks;
- deadlock: SQLSTATE `40P01`; roll back the whole transaction; no retry inside it;
- statement timeout/cancellation: SQLSTATE `57014`; roll back; cancellation is never Allow;
- serialization failure if emitted: SQLSTATE `40001`; roll back and reconcile before retry;
- connection loss during COMMIT / unknown outcome: do not infer rollback; use a new read-only reconciliation transaction;
- exact committed receipt: Replayed; no second write;
- no root and no receipt after authoritative read: retry only the same SetupOperationId with a fresh #186 handshake/proof;
- unavailable or inconsistent DB evidence: RecoveryRequired.

Any retry is bounded and starts a new transaction with a fresh local continuation handshake. No retry loop may retain stale locks, reuse a consumed Pipe context, change SetupOperationId or run indefinitely.

## 7. Required PostgreSQL 18 proof to close the four gates

Existing proofs are not enough to claim first-run integration. The following must run against the actual authorized schema and adapter on both Linux and Windows PostgreSQL 18, using independent sessions and deterministic barriers:

| ID | Proof | Minimum evidence |
|---|---|---|
| FR-01 | Same installation + same operation race | Both callers take rank 00; one creates; the other observes exact replay; one root, one receipt and exactly two assignments. |
| FR-02 | Same installation + different operations race | Exactly one operation wins; loser observes AlreadyInitialized/RecoveryRequired; no second root or receipt. |
| FR-03 | READ COMMITTED after advisory-lock wait | Second statement sees the first transaction's committed receipt after the gate is released. |
| FR-04 | Rank-00 lock behavior | `pg_blocking_pids()`, stable key derivation, bounded wait and automatic release on commit/rollback/connection loss. |
| FR-05 | #185 mutation races | Binding, Account, Claim and Challenge mutations block until Organization transaction ends; capture blocking PIDs and final rows. |
| FR-06 | Proof mismatch | Different InstallationId, SetupOperationId, AccountId, Owner receipt, ServiceInstanceId, Windows logon binding, contract version, permission key/mode or MAIN/DEFAULT scope causes zero writes. |
| FR-07 | Receipt uniqueness/consumption | Competing different operations cannot commit two OrganizationCreated receipts for one installation; rollback leaves no consumed receipt. |
| FR-08 | Atomic rollback | Root, Unit, Branch, Warehouse, both assignments, history, audit intent and receipt all roll back together. |
| FR-09 | Unknown commit | Lost acknowledgement is resolved by read-only reconciliation to exact original receipt and IDs. |
| FR-10 | Timeout/deadlock/cancel | Measured finite budgets, SQLSTATE capture, full rollback, fresh-handshake retry and no duplicate effect. |

Capture repository/build/schema SHA, PostgreSQL version/configuration, database identity and effective role/ACL, independent connection IDs, barrier points, SQLSTATE, `pg_blocking_pids()`, elapsed times and before/after durable rows. Sleep-only assertions and synthetic in-memory locks are insufficient.

No integrated first-run Organization writer or authorized receipt schema exists on this baseline. These are required tests, not claimed PASS results.

## 8. Gate disposition

| Gate | Reconciliation result | Still required before closure |
|---|---|---|
| 1 — lock order | Bounded first-run order is specified; IdentityAccess internal order is source-backed. | Identify canonical Platform registry; Platform/affected data-owner acceptance; no claim of global order yet. |
| 2 — rank 00 | Transaction-level advisory lock is the preferred schema-free candidate. | DBA effective-ACL confirmation and PostgreSQL 18 blocking/timeout proof. |
| 3 — receipt consumption | OrganizationCreated is the preferred one-shot witness; separate IdentityAccess consume row is not recommended. | Organization/Platform acceptance; IdentityAccess confirmation; amend physical uniqueness to installation+step; WG-0/DBA custody. |
| 4 — transaction policy | READ COMMITTED and failure classifications are recommended. | Measure/accept numeric budgets; run FR-01–FR-10 on Linux and Windows PostgreSQL 18 against the actual authorized adapter/schema. |

## 9. Explicit non-authorization

This reconciliation does not authorize or implement:

- positive BOOTSTRAP_ONLY evaluator or Organization consuming handler;
- SQL/DDL, EF mapping, schema, Migration 0019/0020/0009 authoring/apply, or Migration 0029 reservation/apply;
- PostgreSQL principal, role, membership, privilege, grant, permission seed or Owner default grant;
- Host/API/Desktop registration or activation;
- G1, Runtime, LAN, production, Go-Live or release.

**Disposition:** the four questions now have explicit technical recommendations and testable acceptance criteria. None is represented as fully closed until acceptance and exact PostgreSQL 18 evidence are recorded. Keep the system fail-closed.

**END — MDG-PLATFORM-FIRST-RUN-BOOTSTRAP-RECONCILIATION-001 v0.1**
