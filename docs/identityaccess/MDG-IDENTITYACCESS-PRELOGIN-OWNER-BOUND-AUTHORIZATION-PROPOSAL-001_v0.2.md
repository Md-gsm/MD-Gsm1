# IdentityAccess Pre-Login Owner-Bound Authorization — Design Proposal

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 |
| Version / Date | 0.2 / 2026-12-13 |
| Supersedes | v0.1; exact copy archived as `MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001_v0.1_ARCHIVE_20261213.md` |
| Status | SOURCE-GROUNDED TECHNICAL RECOMMENDATION — PRODUCT OWNER DECISION AND IDENTITYACCESS / PLATFORM / SECURITY ACCEPTANCE REQUIRED |
| Related contracts | IdentityAccess Authorization API 1.2; Product Owner Principal Binding v0.2; Organization Assignment Scope v0.7; IdentityAccess ↔ Organization Permission Contract Proposal v0.7; O-46 Bootstrap Physical Schema proposal v0.4 |
| Related work | Issue #164; PR #172; PR #181; PR #183; PR #184 |

## 1. Purpose and recommendation

The first-run Wizard must create the initial Organization root, OrganizationUnit, Branch, default Warehouse, both initial Owner assignments and the durable `OrganizationCreated` receipt in one Organization-owned PostgreSQL transaction. Normal Login occurs only after the whole Wizard completes.

The existing IdentityAccess API cannot authorize this pre-login command: its transaction-scoped permission method derives the actor from a validated live request session, while the initial Owner claim deliberately creates no session, role membership or permission grant. The existing Product Owner resolver is also fail-closed and is not transaction-scoped.

**Recommended direction:** do not turn the local Central Setup `OwnerBound` file receipt into an authorization token. Instead, IdentityAccess should resolve the original Product Owner directly from its canonical PostgreSQL binding and claim-receipt records inside the very same connection and transaction that Organization uses for its first-run write. A separately attested, local-only setup-operator context should authenticate the attended pre-login Wizard action. IdentityAccess must then make a separate, exact, command-specific permission decision and atomically consume a one-time bootstrap authorization for that operation.

This is a technical recommendation for Product Owner decision and affected-owner review. It does not change current behavior or authorize implementation.

## 2. Source facts established by the current repository

### 2.1 The database already has the logical IdentityAccess evidence boundary

The O-46 physical-schema proposal defines these IdentityAccess-owned records:

- `identity.product_owner_bindings`: one immutable row per InstallationId, identifying the exact AccountId and the SetupOperationId that established the binding.
- `identity.bootstrap_operations`: the append-only claim receipt, binding SetupOperationId, InstallationId, AccountId, consumed ChallengeId and payload-fingerprint version/value.
- The claim transaction is specified to commit or roll back the Account, immutable binding, claim receipt, challenge consumption and IdentityAccess audit intent atomically.

The reviewed physical proposal does not define a numeric `binding_version` column. A schema file, proposal or disposable fixture is not evidence that production provisioning or activation has been authorized.

### 2.2 The local OwnerBound file is a Platform receipt, not the authority source

`O46FileOwnerBootstrapSetupReceiptWriter.RecordOwnerBoundAsync` writes the Central Setup file only after the PostgreSQL Claim and durable Owner Journal commit. Its `IsOwnerBoundReceiptCommittedAsync` method reads and validates that file; it does not query PostgreSQL.

That file is outside the PostgreSQL transaction. It cannot be row-locked by PostgreSQL, rolled back with the Organization transaction or made atomic with the Organization commit. It remains useful as a Platform lifecycle/progress receipt, but it must not supply the authorization AccountId or be represented as proof that IdentityAccess rows are transactionally protected.

The InstallationId and SetupOperationId used for the Organization command must come from the trusted server-side Platform installation/setup context, never from Wizard payload. IdentityAccess must independently match them against its own immutable binding and claim receipt. A mismatch, missing file, corrupt state or database inconsistency remains fail-closed / RecoveryRequired; there is no automatic reconstruction or new Owner claim.

### 2.3 The current owner lookup is not transaction-scoped

`PostgresProductOwnerBindingLookup.FindByInstallationIdAsync` opens its own connection through `NpgsqlDataSource`. It reads the binding but does not accept the Organization UnitOfWork's connection and transaction, does not retain locks through commit, and does not verify the matching `bootstrap_operations` claim receipt in that same transaction.

It is evidence that IdentityAccess already has a binding-reader concept, but it cannot be reused as the transaction participant required here. A new IdentityAccess-owned transaction overload/contract is required. It must not open another connection.

### 2.4 The current authorization contract is intentionally session-bound

`EvaluateCurrentPermissionInTransactionAsync` obtains the principal from the validated request-session accessor and checks the exact permission against live account/session/credential/grant rows. Its public contract explicitly requires a current server-validated request principal. `ProductOwnerAuthorityDecision.IsBoundOwner` also requires a PrincipalSessionId.

The current adapter returns `Unavailable / owner_binding_not_implemented` from `ResolveCurrentProductOwnerAuthorityAsync`. It must remain fail-closed; the new pre-login contract must not pretend that a normal IdentityAccess session exists.

### 2.5 The initial Owner does not yet have a normal role-grant path

The O-46 bootstrap claim boundary expressly excludes role membership, permission grants, role/permission catalog mutation and session creation. The first-run Owner therefore cannot pass the current role-based `organization.assignments.create` check by assuming a `super_admin` role or inserting a hidden role grant.

Organization Assignment Scope v0.7 still requires the approved IdentityAccess permission/authorization contract for every Owner-direct assignment. `PRODUCT_OWNER_DIRECT` removes only the second-approver/self-assignment restrictions; it does not remove authentication, command permission, resource validation, reason, idempotency, version control, history or audit intent.

The `organization.assignments.create` key appears in the IdentityAccess ↔ Organization v0.7 proposal, but that proposal says Organization keys and role mappings remain unpublished/unaccepted. No key, grant, seed or catalog change is authorized by this document.

## 3. Recommended authorization composition

The first-run operation must establish three independent facts. None substitutes for another.

### 3.1 Attended local setup authentication

The Organization stage must not reuse a closed O-46 one-time Claim pipe as though it remained an authenticated session. The current O-46 E2E path closes that Claim pipe after OwnerBound.

Platform should provide a distinct local-only setup-continuation channel (or an explicitly reviewed equivalent) for the remaining Wizard stages. It must:

- accept local IPC only; reject remote/LAN clients; have a restrictive service/operator DACL; and expose no unauthenticated HTTP, TCP or public API route;
- capture Windows token facts on the server for each request, never accept a caller-supplied SID, AuthenticationId, TokenSessionId or ServiceInstanceId;
- bind the setup request to the exact original O-46 operator evidence, InstallationId and SetupOperationId; a proposed Windows continuity check is SID + AuthenticationId/LUID + TokenSessionId against protected original claim evidence, with a fresh server challenge for the current channel;
- use a new server-side channel/session instance identifier after service restart and require a fresh local handshake. A restart must not resume a cached in-memory authorization context;
- be usable only for the remaining first-run Wizard purpose. It is not a Login session, not a general Windows-administrator bypass and not callable from an ordinary business route.

This continuity proposal is not yet a proven O-46 contract. The exact persistence, issuer, restart and recovery semantics require Platform/Security review. If original operator-session continuity cannot be proven, the operation fails closed and uses only the separately accepted local recovery procedure. A same-SID/different-logon-session request is not sufficient.

### 3.2 Transaction-bound Product Owner binding proof

Within the Organization-owned connection and transaction, IdentityAccess should resolve the AccountId only from its own database records. The recommended transaction query/guard must verify and lock, at minimum:

1. the Account row for the bound AccountId and its required bootstrap/account state;
2. exactly one `product_owner_bindings` row for the server-owned InstallationId;
3. that row's exact SetupOperationId matches the server-owned active SetupOperationId;
4. exactly one `bootstrap_operations` receipt matches the same InstallationId + SetupOperationId + AccountId and is consistent with the consumed challenge and claim fingerprint;
5. the cardinality/unique-key invariants and all required contract versions.

The Account, binding and claim-receipt rows that contribute to the decision must be protected by PostgreSQL row locks held until the same Organization transaction commits or rolls back. Missing schema/table, denied read, duplicate/corrupt records, account/binding mismatch, wrong operation, unknown contract version or persistence failure returns Unavailable/Denied, never BoundOwner.

The IdentityAccess method receives the already-open connection and its transaction and verifies that the transaction belongs to that connection. It must not call `NpgsqlDataSource.OpenConnectionAsync`, use a second connection, or rely on a point-in-time lookup.

The returned typed decision supplies the AccountId read by IdentityAccess. Organization never accepts AccountId from the Wizard, never uses AccountId from the local file as authority and never queries IdentityAccess private tables.

**Binding-version reconciliation:** the current Product Owner decision DTO requires a numeric BindingVersion, but the reviewed physical binding proposal lists no such column. Do not invent `BindingVersion = 1` or derive a version from a timestamp. IdentityAccess must either define and accept a stable binding-version representation in its controlled physical/public contract or use a distinct bootstrap decision DTO with the immutable SetupOperationId and an explicit BindingContractVersion. This is a contract decision, not a runtime assumption.

### 3.3 Separate exact command-permission decision

The Owner binding proves *who* the installation's Owner is; it does not itself grant the Organization command permission. The local setup channel proves an attended local operator is present; it does not itself grant business permission.

The candidate exact key for the combined creation of the initial Branch and Warehouse assignments is the already-proposed `organization.assignments.create`. It is not currently an accepted/published Organization permission key.

Because the initial Owner has no role membership or normal permission grant, the current role-based permission evaluator correctly cannot return Allowed before Login. The recommended design is therefore a narrowly scoped IdentityAccess bootstrap-permission evaluator which:

- recognizes only the exact, separately accepted command key (initial candidate: `organization.assignments.create`);
- returns Allowed only for the authenticated local setup context, the exact immutable Owner binding, the same InstallationId + SetupOperationId, the one initial Organization assignment command and the approved bootstrap purpose;
- creates no role, no ordinary account-role membership and no general PermissionGrant;
- cannot authorize later Branch/Warehouse assignment changes, ordinary API calls, other modules, other commands or a second setup operation;
- independently returns Denied/Unavailable for unknown, inactive, unaccepted or mismatched permission keys and all missing/corrupt evidence.

This is a new, explicit IdentityAccess permission-decision rule, not an implicit permission inferred from OwnerBound and not a bypass around the permission contract. Its exact key, active catalog semantics and one-time eligibility must be explicitly accepted by the Product Owner and IdentityAccess before it can ever return Allowed. Until then, the current fail-closed result remains mandatory.

### 3.4 Atomic one-time consumption in the same transaction

IdentityAccess should own a logical append-only `BootstrapAuthorizationConsumption` record for the exact bootstrap purpose and permission. It is a design concept only; no physical table or column is selected or authorized here.

The record binds InstallationId, SetupOperationId, resolved AccountId, exact permission key, purpose, Organization command fingerprint, contract version and consumption time. A unique identity across installation + setup operation + purpose + permission prevents a second use.

IdentityAccess writes/claims this consumption record through its public transaction participant while the Organization UnitOfWork is open. The record and all Organization resources, both assignments, immutable history, local audit intent and the OrganizationCreated receipt commit or roll back in the same PostgreSQL transaction.

- First valid call: the one-time authorization is consumed in the transaction and the typed decision is Allowed.
- Exact retry after an unknown response: only the same InstallationId + SetupOperationId + AccountId + purpose + permission + command fingerprint may reconcile as the same operation. Organization must also match its durable OrganizationCreated receipt before returning the prior result.
- Changed payload, changed permission, different owner, installation, setup operation or purpose: Conflict/Denied.
- Transaction rollback: the consumption record and Organization writes both roll back; a legitimate exact retry may start again.
- Unknown commit: perform read-only reconciliation of both the Organization receipt and IdentityAccess consumption. Both committed and matching means exact replay; neither committed means retry the same operation; only one committed, mismatched data or unavailable evidence means RecoveryRequired. Never create a new owner or SetupOperationId.

The append-only consumption record avoids letting another module update IdentityAccess tables. Only IdentityAccess can write its own record, and only through the transaction participant. Organization consumes only the public typed result.

## 4. Transaction and lock-order boundary

The complete first-run Organization write must continue to use one local PostgreSQL connection and one transaction. No distributed transaction or local-file lock is claimed.

The candidate cross-module ordering is: IdentityAccess binding/claim/one-time-consumption guard, then Organization idempotency/command receipt, then Organization root/unit/resources/assignments, then immutable assignment history and local Audit intent. This is a proposal for Platform and affected-module review only. It is not an accepted global lock order.

Before implementation, Platform and affected owners must reconcile this order against the already-defined Organization lock sequence, prove no reverse acquisition path exists, and test concurrent requests, deadlocks, timeouts, rollback and exact replay. The IdentityAccess guard and Organization mutation must use the exact same connection and transaction.

## 5. Failure and recovery semantics

| Condition | Required result |
|---|---|
| OwnerBound file says Committed but database binding/claim receipt is missing | Unavailable / RecoveryRequired; file cannot create authority |
| Database binding and claim receipt match, but local Platform state is absent/corrupt | RecoveryRequired; no automatic file reconstruction or Owner re-claim |
| Wrong InstallationId, SetupOperationId, AccountId, challenge or fingerprint | Denied / Conflict |
| Current Windows SID matches but AuthenticationId or TokenSessionId differs | Denied |
| Local pipe context is forged, expired, replayed, remote or not current | Denied |
| Owner binding exists but exact command permission is unknown, inactive or unaccepted | Denied / Unavailable |
| Owner binding or permission evidence cannot be locked/verified in the same transaction | Unavailable |
| Two first-run Organization attempts race | One transaction wins; the other exact-reconciles or conflicts |
| Exact replay with identical fingerprint and durable Organization receipt | Return the original committed result; no duplicate resources/assignments |
| Changed-payload replay or a second setup operation | Conflict / Denied |
| Rollback before commit | No Organization write and no authorization-consumption record |
| Unknown commit | Read-only dual-receipt reconciliation; inconsistent evidence blocks |

## 6. Alternatives and rejected shortcuts

- **Use the existing normal live-session permission guard unchanged:** impossible before Login; it requires a validated current IdentityAccess session.
- **Treat the local OwnerBound file or its AccountId field as authorization:** rejected; it is a Platform progress receipt outside the database transaction.
- **Treat the immutable Owner binding as the permission grant:** rejected; binding and command permission remain independent facts.
- **Skip permission because this is the Product Owner:** rejected; Organization v0.7 explicitly says the direct-owner exception does not replace the required permission contract.
- **Create a hidden `super_admin` role/grant or session during Owner claim:** rejected; it contradicts the O-46 claim boundary and expands IdentityAccess authority.
- **Move assignments after normal Login:** conflicts with the accepted first-run requirement for the initial assignments to be committed with the Organization resources. This alternative requires an explicit Product Owner change to the Wizard completion contract.

## 7. Required decisions before implementation

1. Product Owner: accept or reject the database-authoritative binding/claim-receipt proof under the Organization transaction; confirm that local OwnerBound is only a Platform lifecycle receipt.
2. Product Owner + Platform/Security: accept or reject the local-only setup-continuation channel and strict Windows-session continuity rule after OwnerBound.
3. Product Owner + IdentityAccess/Organization: accept the exact bootstrap permission decision semantics, including whether `organization.assignments.create` is the accepted exact key and whether a one-time non-role bootstrap rule is permitted. No key/catalog/grant/seed is created here.
4. IdentityAccess: accept the transaction-scoped binding lookup, binding-version representation, one-time consumption contract and exact replay behavior.
5. Platform + affected module owners: accept the cross-module lock order and transaction-participant contract.
6. All owners: accept the crash, restart, duplicate, rollback, unknown-commit and local recovery state machine.

Until these decisions are recorded, IdentityAccess must return fail-closed outcomes and Organization's first-run assignment Handler remains blocked.

## 8. Required proof before any runtime use

Disposable PostgreSQL 18 tests must prove:

- binding and claim-receipt rows are both required and match InstallationId + SetupOperationId + AccountId exactly;
- no client-supplied AccountId/installation/operation/owner/permission claim influences the result;
- owner lookup and the new transaction overload use the exact same connection/transaction, with row locks retained until commit/rollback;
- missing/duplicate/corrupt binding, claim, challenge or account fails closed;
- wrong operator SID, AuthenticationId, TokenSessionId, service instance, pipe peer or stale challenge fails closed;
- unknown/inactive/unaccepted command key fails closed even when Owner binding is valid;
- no role, role membership, general permission grant or Login session is fabricated;
- concurrent attempts serialize; exact replay returns the original result; changed-payload replay conflicts;
- rollback leaves neither a partial Organization result nor a consumed authorization;
- crash before commit, after commit and unknown commit reconcile from the durable database records;
- both assignments, Organization root/unit/resources, immutable history, local Audit intent and OrganizationCreated receipt are atomic;
- no ordinary API route, LAN client, System Manager, SuperAdmin, DBA, service identity or second SetupOperationId can invoke the bootstrap path;
- normal Login remains a separate step after Completed; the bootstrap context never creates an interactive session.

All tests remain NOT RUN unless separately evidenced on an exact commit SHA.

## 9. Scope and non-authorization

This proposal changes no source behavior and creates no public endpoint. It does not authorize a PermissionCatalog change, permission-key publication, role mapping, grant, seed, schema, table, SQL/DDL, migration, database write, G1, Runtime, LAN, production Go-Live, release or PR merge.

Candidate Migration 0029 remains PROPOSED — NOT RESERVED pending WG-0. The proposed IdentityAccess bootstrap schema remains subject to its own reservation and explicit authorization. Existing IdentityAccess APIs remain fail-closed. Organization first-run assignment implementation remains blocked until the Product Owner and accountable technical owners accept the decisions above and exact-head proofs pass.

**Disposition:** source-grounded technical recommendation ready for Product Owner and IdentityAccess / Platform / Security review; no technical approval or implementation authorization implied.

**END — MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 v0.2**
