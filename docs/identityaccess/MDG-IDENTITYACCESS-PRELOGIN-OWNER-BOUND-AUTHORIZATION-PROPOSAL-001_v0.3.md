# IdentityAccess Pre-Login Owner-Bound Authorization — Design Reconciliation

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 |
| Version / Date | 0.3 / 2026-12-14 |
| Supersedes | v0.2; exact copy archived as `MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001_v0.2_ARCHIVE_20261214.md` |
| Baseline | `main` at `45ca21a2353bfd67f05b6691be5ee7960b82bdcc` |
| Related | Issue #164; #185; #186; #187; #189; #172; #181; #191; PR #193; PR #195; PR #196 |
| Status | **DECISION-ALIGNED DESIGN RECONCILIATION — IMPLEMENTATION AND OWNER-BOUNDARY GATES REMAIN OPEN** |
| SQL / DDL / Runtime | **NOT AUTHORIZED** |

## 1. Purpose and disposition

The first-run Wizard must create the initial Organization root, shop OrganizationUnit, Branch `MAIN`, Warehouse `DEFAULT`, both initial Owner assignments and the durable `OrganizationCreated` receipt before ordinary Login. The first-run Owner has no ordinary Login session, role membership or permission grant at this stage.

Version 0.2 is retained unchanged in the archive because parts of its recommended design are no longer aligned with the Product Owner decisions now recorded in Issue #164. This version is a bounded design reconciliation; it is not an executable contract and does not change source behavior.

**Current disposition:** keep the path fail-closed. A future dedicated pre-login evaluator may authorize only the exact accepted `BOOTSTRAP_ONLY` operation after independently validating the local continuation proof and the transaction-scoped IdentityAccess Owner Binding proof. The one-shot durable witness is the exact OrganizationCreated receipt committed atomically by the Organization-owned transaction. No separate IdentityAccess consumption row is part of the accepted bounded design.

## 2. Decisions and exact boundaries carried forward

### 2.1 Exact permission and assignment attribution

- The only accepted permission key for this bounded first-run assignment operation is `organization.bootstrap.assign_initial_owner_resources`.
- Its authorization mode is `BOOTSTRAP_ONLY`. It is catalog-known for policy traceability but is not Role-grantable.
- No `super_admin`/Owner default grant, AccountRole membership, User Grant/Deny, PermissionGrant, permission seed or database-role shortcut may authorize the key.
- Both ordinary IdentityAccess permission evaluation paths and the normal PostgreSQL-backed permission lookups continue to hard-deny this key, including when a stale or manually inserted ordinary Role grant exists.
- `PRODUCT_OWNER_DIRECT` is only Organization assignment approval/audit attribution. It is not an IdentityAccess role or permission.
- The accepted fixed resource scope is exactly one Branch `MAIN` / «شعبه اصلی» and one Warehouse `DEFAULT` / «انبار پیش‌فرض», plus the two independent initial Owner assignments. No extra branch, warehouse, section, shelf or bin is selected by the Wizard.

The former `organization.assignments.create` candidate in v0.2 is superseded and must not be used for this operation. No new PermissionCatalog key is proposed by this document.

### 2.2 One-shot consumption witness

Issue #164 accepts the exact immutable `OrganizationCreated` receipt as the durable one-shot witness for the bounded first-run operation. The receipt is inserted last in the same Organization-owned transaction as the root, shop Unit, Branch, Warehouse, both assignments, required immutable history and local audit intent.

- The receipt is installation-wide and is reconciled by `InstallationId`, not filtered to the caller's `SetupOperationId`.
- Its physical uniqueness boundary must enforce at most one `OrganizationCreated` receipt per `InstallationId + StepCode`; an application-only pre-check is insufficient.
- The v2 receipt contract includes `OrganizationId`, `OrganizationUnitId`, `BranchId`, `WarehouseId`, verified `OwnerAccountId`, distinct `AccountBranchAssignmentId` and `AccountWarehouseAssignmentId`, `StepCode`, `ContractVersion`, canonical payload fingerprint and server UTC commit timestamp.
- There is no `InProgress` receipt. The receipt is written only as part of the successful atomic transaction.
- No separate `IdentityAccess.BootstrapAuthorizationConsumption` table/row or second durable consumption record is proposed. The v0.2 consumption-record concept is superseded.

The receipt and exact canonical fingerprint bind the accepted key/mode through the Organization command contract. A local `OwnerBound` file receipt alone is not the consumption witness and is never authorization.

## 3. Three independent facts — none substitutes for another

### 3.1 Local attended-operator proof — #186

`InitialSetupLocalContinuationVerifier` consumes a server-created, one-use authenticated local Pipe context, validates the current ServiceInstanceId and same Windows SID + AuthenticationId/LUID + Terminal Services SessionId as the original Owner claim, reads the committed O-46 Journal with read-only inspection, and verifies the exact Platform `OwnerBound` receipt.

Its successful in-process `InitialSetupLocalContinuationProof` carries the trusted `InstallationId`, `SetupOperationId`, `AccountId`, Owner receipt ID, current ServiceInstanceId and proof-contract version. It proves local operator continuity only. It is not an IdentityAccess session, a database binding proof, an Organization permission decision or an authorization to write.

All Pipe, Windows-token, local Journal and filesystem work must finish before the PostgreSQL transaction begins. The proof is one-use and request-scoped; retry after rollback requires a fresh local handshake for the same operation. It must not be serialized into Wizard/client input or replayed across another installation, operation, Owner, service instance or Windows logon session.

### 3.2 Database Owner Binding proof — #185

`IIdentityAccessBootstrapOwnerBindingContract.ResolveInitialOwnerBindingInTransactionAsync` accepts the trusted `InstallationId` and `SetupOperationId` and the caller's already-open connection and transaction. Its actual adapter locks and verifies the immutable `identity.product_owner_bindings` row, the bound enabled `identity.accounts` row, and the matching append-only `identity.bootstrap_operations` claim and consumed/unrevoked `identity.bootstrap_challenges` rows using `FOR SHARE` on that same transaction.

The typed `BootstrapOwnerBindingDecision` proves only the server-resolved Owner binding and matching claim receipt. It creates no session, role, grant, PermissionKey or `Allowed` result. Organization must not query IdentityAccess private tables or open a second connection. The `AccountId` used in the Organization fingerprint and receipt comes only from this successful same-transaction IdentityAccess decision, never from Wizard/HTTP/client input or the local file.

### 3.3 Dedicated exact BOOTSTRAP_ONLY decision — not yet implemented

A separate server-side IdentityAccess decision path is still required. It must be purpose-specific and recognize only `organization.bootstrap.assign_initial_owner_resources` in `BOOTSTRAP_ONLY` mode for the single first-run Organization command. It is not the ordinary session/role evaluator and must not create a Login session, AccountRole membership, Role grant or general PermissionGrant.

A successful result may be scoped only to the same live caller transaction and exact `InstallationId + SetupOperationId + AccountId + OrganizationCreated step + ContractVersion + canonical fingerprint` after the trusted local #186 proof and the #185 database Owner Binding proof have been independently verified and correlated. The exact cross-assembly public contract and non-forgeable representation of the local proof must be jointly accepted by Platform, IdentityAccess, Organization and Security before implementation. A raw Boolean, client claim, public caller-constructed DTO or `OwnerBound` receipt is not sufficient proof.

The evaluator's positive result is ephemeral and cannot authorize a different command, transaction, resource scope, Owner, fingerprint, installation or operation. Its one-shot business effect becomes durable only if the matching OrganizationCreated receipt commits in the same Organization transaction. If that transaction rolls back, no authorization consumption or Organization fact is durable; the next attempt must repeat the local and database proof checks.

Until the dedicated evaluator and its trusted call boundary are implemented and independently verified, current hard-deny behavior remains mandatory.

## 4. Bounded first-run transaction order

Issue #164 accepts the following bounded order for this one Organization first-run command. This is **not** a Platform-wide global lock order. The IdentityAccess Platform participant contract v0.1 still states `GLOBAL PLATFORM ORDER NOT ACCEPTED`; its local row-lock footprint does not establish ranks for Inventory, Finance, Approval, AuditSecurity or unrelated commands.

| Rank | Operation | Contract boundary |
|---:|---|---|
| Before DB | Verify #186 local continuation | Complete Pipe, Windows token, Journal and OwnerBound receipt checks before opening the DB transaction. |
| 00 | Installation-scoped serialization gate | Acquire the accepted built-in transaction-level PostgreSQL advisory lock using a server-derived key; never accept a client key. |
| 10 | Organization receipt/root reconciliation | Read the installation-wide committed receipt/root state under the gate. Exact replay returns the authoritative receipt read-only; mismatches fail closed. |
| 20 | #185 IdentityAccess Owner Binding participant | Only when no committed first-run receipt/root exists, resolve and lock binding → Account → Claim/Challenge on the same connection/transaction. |
| 30 | Proof correlation and dedicated BOOTSTRAP_ONLY decision | Require #186 and #185 to match the same InstallationId + SetupOperationId + AccountId, contract versions, exact permission key/mode, fixed resource scope and canonical fingerprint. |
| 40 | Organization root and SHOP Unit | Create exactly one Organization root and shop Unit. |
| 50 | MAIN Branch, then DEFAULT Warehouse | Create only the accepted fixed Branch and Warehouse, in that order. |
| 60 | Initial Owner assignments | Create the independent AccountBranchAssignment and AccountWarehouseAssignment for the verified Owner. |
| 70 | Immutable history | Append required Organization-owned history in the same transaction. |
| 80 | Local audit intent | Append source-local audit intent atomically; no remote AuditSecurity call or ACK wait under locks. |
| 90 | OrganizationCreated receipt | Insert the immutable receipt last, in the same transaction as all Organization facts. |

Rank 00 uses the candidate key derivation accepted for this bounded flow: SHA-256 over `mdgsm:organization:first-run:v1:` plus the canonical lowercase InstallationId, taking the first eight digest bytes as a signed big-endian 64-bit key for `pg_advisory_xact_lock(bigint)`. This built-in engine primitive requires no application table, routine, role or grant. Its effective EXECUTE permission was tested on the disposable non-superuser `migration_runner`; the effective ACL for the eventual real API database identity is not yet proven. If that identity cannot execute the built-in function, stop; do not add a grant, role, principal or routine as a workaround.

`READ COMMITTED` is the accepted isolation choice for this bounded receipt-gate sequence. The numeric `lock_timeout`, `statement_timeout`, total transaction deadline, lease reserve and retry budget are still unselected and require Platform/affected-owner acceptance plus measurements on the actual authorized adapter. The required relation remains `lock_timeout < statement_timeout <= transaction_deadline` with reserved commit/finalization budget.

## 5. Replay, rollback and unknown-commit semantics

- **Exact committed replay:** after a fresh #186 local continuation, read the authoritative receipt by InstallationId. If SetupOperationId, `OrganizationCreated` StepCode, ContractVersion, verified Owner and canonical fingerprint match exactly, return the original receipt as Replayed. Do not call the positive evaluator again and do not recreate resources or assignments.
- **Same operation, changed payload / Owner / contract / step:** return `IdempotencyConflict`; never use the prior receipt to advance the new payload.
- **Different SetupOperationId after initialization:** return `AlreadyInitialized` / `RecoveryRequired`; the existing receipt is evidence only and cannot complete the new operation.
- **Root without receipt, receipt without the expected resources, duplicate receipt, corrupt receipt or unavailable store:** fail closed as RecoveryRequired/Unavailable. Do not synthesize a receipt, delete committed business facts or create a new SetupOperationId.
- **Rollback before commit:** every Organization write and the receipt roll back together. No durable one-shot consumption exists. A legitimate retry uses the same SetupOperationId and a fresh #186 handshake plus a fresh #185 transaction proof.
- **Unknown commit acknowledgement:** open a new read-only reconciliation transaction and look up the authoritative Organization receipt by InstallationId. Exact matching receipt means Replayed; no committed root/receipt means only the same operation may be retried after fresh proofs; mismatched or partial evidence means RecoveryRequired. No second IdentityAccess consumption lookup is required by the accepted design.

## 6. Failure behavior and existing PostgreSQL engine evidence

PostgreSQL engine behavior is now tested on disposable PostgreSQL 18.6 in Linux and Windows CI. PR #193 and PR #195 are merged. On the exact PR #195 head `18d29f697d73c8df8d5ead23d79f1dba64d552fd`, `PostgresFirstRunEngineMechanicsTests` passed 12/12 on each OS, with fresh independent review and Product Owner acceptance; merge commit is `45ca21a2353bfd67f05b6691be5ee7960b82bdcc`.

That engine-only suite proves distinct-key non-blocking, same-key wait/blocker observation, advisory lock release on COMMIT/ROLLBACK/owner connection termination, `55P03` lock timeout, `57014` statement timeout/cancellation, `40P01` deadlock with victim `25P02` and zero remaining victim advisory locks, connection reuse only after rollback, READ COMMITTED visibility after commit, REPEATABLE READ stale-snapshot contrast, and the disposable `migration_runner` built-in advisory-lock EXECUTE check.

These are engine mechanics only. They do **not** execute an Organization first-run writer or receipt schema, do not verify atomic Organization rows/assignments/history/audit/receipt, do not exercise Organization unknown-commit recovery, and do not prove the real API database identity ACL. They must not be represented as integrated FR-01/02/05/06/07/08/09 proof.

| Failure | Required bounded result |
|---|---|
| Missing/expired/replayed local proof | Deny before DB work; no Organization write. |
| Missing, mismatched, revoked or unavailable #185 binding/claim evidence | Denied / Unavailable; no Organization write. |
| Local proof and database proof disagree on InstallationId, SetupOperationId or AccountId | Denied / RecoveryRequired; no partial writes. |
| Unknown key, wrong authorization mode, wrong MAIN/DEFAULT scope or changed fingerprint | Denied / IdempotencyConflict. |
| Lock timeout `55P03` | Roll back; bounded Retryable/Unavailable only after a fresh handshake and same operation. |
| Deadlock `40P01` | Roll back the victim transaction; retry only the same operation after fresh proofs and bounded policy. |
| Cancellation/statement timeout `57014` | Treat transaction as aborted (`25P02` on subsequent statement); explicit rollback before any reuse. |
| Connection loss during COMMIT | Unknown outcome; new read-only receipt reconciliation, never blind replay. |

## 7. Remaining acceptance and implementation gates

| Owner / gate | Still required |
|---|---|
| Platform | Accept the trusted call boundary for local #186 proof, command orchestration, transaction deadline/lease reserve, retry and unknown-commit handling; no global lock order is claimed. |
| IdentityAccess | Accept and implement the dedicated exact BOOTSTRAP_ONLY decision API, non-forgeable proof/call boundary, exact-key semantics and denial behavior; normal evaluators stay hard-deny. |
| Organization | Accept and implement one same-transaction consumer for root, Unit, Branch, Warehouse, both assignments, history, local audit intent and the v2 OrganizationCreated receipt. |
| Security / Architecture | Independently review the threat model, local-proof boundary, database-proof locks, permission evaluator, replay/consumption witness and exact-head evidence. |
| WG-0 / DBA | Decide whether and when to reserve candidate Migration 0029 and approve physical custody; no decision is inferred from this document or PR #196. |
| Product Owner | Existing bounded decisions on Issue #164 are preserved; any change to user inputs, first-run resource scope or consumption semantics requires a new explicit decision. |

## 8. Physical status and non-authorization

- Candidate Migration 0029 is **PROPOSED — NOT RESERVED** in registry-only Draft PR #196. No `database/migrations/0029_*.sql` exists.
- Migration slots 0019 and 0020 remain `RESERVED — SQL NOT AUTHORIZED`; this reconciliation does not authorize their SQL authoring or application.
- The Organization v2 command/receipt and installation-wide reconciliation in #172/#181 remain Application contracts. `IFirstRunOrganizationBootstrapService` has no production implementation, persistence adapter, durable receipt store, Host route or Wizard integration.
- No positive evaluator, consuming handler, Organization writer, SQL/DDL, schema, EF mapping, migration reservation/apply, IdentityAccess consumption table, role/grant/seed, principal, credential, Host/API/Desktop activation, G1, Runtime, LAN, production, release or Go-Live is authorized by this document.
- Ordinary Login remains a separate step after all durable module receipts for the same InstallationId + SetupOperationId are reconciled. The first-run path never creates an interactive session or authorizes Dashboard access.

**Disposition:** v0.3 reconciles the pre-login design with the accepted Issue #164 decisions. It is ready for independent IdentityAccess / Platform / Organization / Security review, but it does not itself accept every module API shape or authorize implementation. Keep the system fail-closed until the applicable gates above are closed.

**END — MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 v0.3**