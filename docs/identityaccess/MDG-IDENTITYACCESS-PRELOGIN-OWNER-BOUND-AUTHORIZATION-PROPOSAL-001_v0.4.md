# IdentityAccess Pre-Login Owner-Bound Authorization — Proof Boundary Proposal

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 |
| Version / Date | 0.4 / 2026-12-14 |
| Supersedes | v0.3; exact copy archived as `MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001_v0.3_ARCHIVE_20261214.md` |
| Baseline | `main` at `8c1f46f2111155e3f87c06a9c80a019c2a978e85` (PR #197 merge) |
| Related | Issue #164; #185; #186; #187; #189; #172; #181; #191; PR #195; PR #196; PR #197 |
| Status | **PROPOSED CROSS-ASSEMBLY CONTRACT — MODULE ACCEPTANCE AND IMPLEMENTATION GATES OPEN** |
| Source / SQL / DDL / Runtime | **NOT AUTHORIZED** |

## 1. Purpose and disposition

Version 0.3 reconciled the permission key, one-shot receipt and bounded first-run order. A source-level inspection now identifies one missing enforceable boundary: the Pipe handshake context is one-use, but the `InitialSetupLocalContinuationProof` returned by the verifier is not itself one-use. Its current type is also located in Infrastructure, while IdentityAccess.Application is intentionally dependent only on IdentityAccess Domain and Contracts. The Organization first-run service port currently has no explicit parameter for carrying this proof from the trusted Platform/Infrastructure caller.

This version proposes a narrow, in-process contract split for review by Platform, IdentityAccess, Organization and Security. It does **not** implement the local proof capability, the BOOTSTRAP_ONLY evaluator, the Organization writer or any runtime activation. Until all owners accept the exact type ownership, dependency direction, consumption semantics and transaction boundary, ordinary and BOOTSTRAP_ONLY authorization remain fail-closed.

The accepted one-shot durable witness remains the single immutable Organization-owned `OrganizationCreated` receipt, inserted last in the same transaction as the first-run resources and required evidence. No separate IdentityAccess consumption row is introduced.

## 2. Source facts verified on the baseline

The following source facts were checked against `main` `8c1f46f2111155e3f87c06a9c80a019c2a978e85`:

1. `AuthenticatedLocalSetupPipeClient` has an atomic one-use `TryConsume()` and a short-lived authenticated Pipe context. `InitialSetupLocalContinuationVerifier.VerifyAsync` consumes that context before reading the read-only O-46 Journal and checking the Platform `OwnerBound` receipt.
2. On success, the verifier creates `InitialSetupLocalContinuationProof`. That class has an internal constructor and immutable correlation properties, but no atomic proof-level consumption method. The existing `A_local_handshake_context_is_one_use` test consumes the same handshake context twice; it does not attempt to reuse the same returned proof.
3. The current proof type resides in `MDGsm.Infrastructure.IdentityAccess.Bootstrap`. `MDGsm.IdentityAccess.Application.csproj` references IdentityAccess Domain and Contracts, not Infrastructure. Making the Application module reference Infrastructure to use this type would reverse the existing dependency boundary.
4. `MDGsm.IdentityAccess.Contracts` is the published cross-module IdentityAccess boundary. Organization must not reference IdentityAccess Domain, Application or Infrastructure.
5. The current Organization port `IFirstRunOrganizationBootstrapService.ExecuteAsync` accepts the Organization command and cancellation token only. It has no explicit, typed, in-process local-continuation proof parameter.
6. `BootstrapOwnerBindingDecision` from #185 is a public record. It is a useful result/evidence value, but its public constructor means a caller can construct a lookalike value. A future positive evaluator must resolve #185 through its trusted IdentityAccess-owned dependency in the same transaction; it must not accept a caller-supplied `BootstrapOwnerBindingDecision` as proof.
7. PR #197 is merged as documentation-only commit `8c1f46f2111155e3f87c06a9c80a019c2a978e85`. PR #196 remains a separate WG-0 registry proposal; Migration 0029 remains `PROPOSED — NOT RESERVED`.

## 3. Proposed capability separation

The proposal separates two different capabilities, minted by different trusted assemblies and consumed at different boundaries.

### 3.1 Local attended-operator proof — neutral Setup Contracts

**Preferred placement:** a minimal new `MDGsm.Setup.Contracts` assembly under the BuildingBlocks contract layer. This assembly has no dependency on IdentityAccess, Organization, Infrastructure, ASP.NET, PostgreSQL provider packages or UI projects. It contains only the opaque in-process capability type and BCL-level correlation data.

The Infrastructure verifier remains the only minting authority. It performs all Windows Pipe, SID/LUID/Terminal Services SessionId, current ServiceInstanceId, read-only Journal and Platform OwnerBound receipt checks before it constructs the capability.

Proposed public surface (illustrative, not committed source):

```csharp
public sealed class InitialSetupLocalContinuationProof
{
    internal InitialSetupLocalContinuationProof(
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid ownerReceiptId,
        Guid currentServiceInstanceId,
        string contractVersion);

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public Guid AccountId { get; }
    public Guid OwnerReceiptId { get; }
    public Guid CurrentServiceInstanceId { get; }
    public string ContractVersion { get; }

    // Atomic; succeeds only once. This consumes no database state.
    public bool TryConsume();
}
```

Construction access is proposed to be granted only to the trusted `MDGsm.Infrastructure` assembly through a narrowly scoped friend-assembly declaration on `MDGsm.Setup.Contracts`. IdentityAccess.Application and Organization.Application do not receive constructor/factory access. The public atomic `TryConsume()` method does not mint or authorize anything; a caller holding a genuine proof can only consume it once, including by accidentally invalidating it. That is a fail-closed denial/availability risk, not a way to create a proof.

The capability contains only the correlation facts needed by the evaluator. Windows SID, LUID, token handles, journal bytes, keys, secrets and filesystem paths remain private to Infrastructure and do not enter a cross-module DTO. The type is not a record, has no public constructor or public minting factory, is not accepted by HTTP/Wizard DTOs, is not placed in claims/configuration/AsyncLocal, and has no supported serialization/deserialization format. It is process-local and cannot be persisted or replayed after process restart.

A separate neutral assembly is preferred over putting the local proof directly in IdentityAccess.Contracts: it keeps the local-proof minting authority limited to Infrastructure without granting IdentityAccess.Application broad friend access to the constructor of a proof it must only consume.

### 3.2 Transaction-bound BOOTSTRAP_ONLY capability — IdentityAccess Contracts

IdentityAccess owns the positive policy decision. A separate sealed capability type is proposed in `MDGsm.IdentityAccess.Contracts`, with an internal constructor available only to the trusted IdentityAccess.Application evaluator. Organization receives the issued object and may consume it, but cannot construct or deserialize one.

Illustrative shape:

```csharp
public sealed class BootstrapOnlyTransactionAuthorization
{
    internal BootstrapOnlyTransactionAuthorization(
        DbConnection connection,
        DbTransaction transaction,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        string stepCode,
        int contractVersion,
        string permissionKey,
        string authorizationMode,
        string payloadFingerprint);

    public bool TryConsumeFor(
        DbConnection connection,
        DbTransaction transaction,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        string stepCode,
        int contractVersion,
        string permissionKey,
        string authorizationMode,
        string payloadFingerprint);
}
```

The constructor stores private references to the exact `DbConnection` and `DbTransaction` objects used by the evaluator. `TryConsumeFor` must succeed only when:

- the same connection object and same live transaction object are supplied by reference;
- the connection is still open and the transaction is still active and belongs to that connection;
- InstallationId, SetupOperationId, AccountId, step, contract version, permission key, mode and canonical fingerprint match exactly;
- the capability has not already been consumed.

The operation is atomic and single-use. The method is a capability-consumption operation, not a Boolean permission evaluator. The object cannot be reused with another transaction, another connection, another command or changed fingerprint. It contains no persistent database token, access token, role, session or general-purpose permission.

Only the IdentityAccess.Application assembly may construct this capability. Organization.Application may call its public `TryConsumeFor` method, but that method cannot create a capability. A second call, wrong transaction, transaction/connection mismatch, changed command or expired/disposed transaction returns false and leaves the caller fail-closed.

## 4. Proposed call and transaction sequence

This proposed sequence preserves the already accepted bounded transaction order from Issue #164. It does not claim a Platform-wide global lock order.

| Stage | Owner | Required action |
|---|---|---|
| Before DB | Infrastructure / Platform | Complete #186 local verification, consume the Pipe context, verify the read-only Journal and exact OwnerBound receipt, then mint one `InitialSetupLocalContinuationProof`. |
| Command boundary | Platform → Organization | Pass the same opaque proof explicitly as an in-process method argument. Do not copy its fields into Wizard or HTTP payloads. |
| Rank 00 | Organization UoW | Acquire the accepted installation-scoped transaction advisory lock on the caller-owned connection/transaction. |
| Rank 10 | Organization UoW | Reconcile the installation-wide OrganizationCreated receipt/root state. Exact replay returns read-only; a mismatched or different operation fails closed. |
| Rank 20–30 | Organization → IdentityAccess | If no committed receipt/root exists, pass the local proof, server-derived command context, canonical fingerprint, and the same open connection/transaction to the dedicated IdentityAccess evaluator. |
| IdentityAccess | IdentityAccess.Application | Atomically consume the local proof; independently call the trusted #185 binding participant on the same connection/transaction; match InstallationId, SetupOperationId and AccountId; enforce the exact BOOTSTRAP_ONLY key/mode and fixed first-run contract; mint the transaction-bound capability. |
| Before writes | Organization.Application | Consume the capability with the exact same connection, transaction, command context and canonical fingerprint. If consumption fails, do not write. |
| Ranks 40–90 | Organization UoW | Create root/SHOP Unit, MAIN Branch, DEFAULT Warehouse, both initial Owner assignments, immutable history, local audit intent, then insert the OrganizationCreated receipt last. Commit once. |
| After transaction | Platform | Reconcile all durable module receipts for the same InstallationId + SetupOperationId, then proceed to normal Login. No auto-login or Dashboard access is created by bootstrap. |

### 4.1 Command context and fingerprint

The evaluator's request DTO is not itself a capability. It may carry only server-derived correlation and operation facts:

- InstallationId and SetupOperationId from the trusted Organization command/Platform context;
- StepCode exactly `OrganizationCreated`;
- ContractVersion exactly the accepted Organization v2 contract;
- PermissionKey exactly `organization.bootstrap.assign_initial_owner_resources`;
- AuthorizationMode exactly `BOOTSTRAP_ONLY`;
- the Organization command's canonical SHA-256 payload fingerprint.

The request does not accept an Owner AccountId. The local proof's AccountId may be used by Organization to calculate the existing v2 fingerprint, but it is **only a correlation input** at that point. IdentityAccess must independently resolve #185 in the same transaction and compare the database-bound AccountId with the local proof's AccountId before issuing the capability. A mismatch denies the operation; the local Journal/OwnerBound receipt is not a substitute for the database proof.

The accepted canonical fingerprint continues to include the fixed Organization scope: SHOP, MAIN, DEFAULT, both initial assignment kinds, exact permission key/mode, contract version, installation, setup operation, shop display name and the resolved Owner AccountId. Organization must consume the returned capability only against its own recomputed fingerprint for the command being written.

### 4.2 Trusted #185 resolution

The evaluator must call the actual IdentityAccess-owned #185 resolver through its injected trusted implementation, not accept a caller-supplied `BootstrapOwnerBindingDecision`. It must use the Organization-owned connection and its transaction. The current #185 locks remain on the same transaction and preserve the accepted participant footprint: immutable binding → enabled Account → matching append-only claim and consumed/unrevoked challenge, with `FOR SHARE`.

No second connection, SQL from Organization into private `identity.*` tables, caller-supplied AccountId, caller-created Owner decision, role membership, session, PermissionGrant or database-role shortcut is allowed.

## 5. Consumption and recovery semantics

- **Proof minted:** only after #186 succeeds; Pipe context is already consumed; proof is process-local.
- **Proof consumed:** IdentityAccess atomically consumes the proof once when evaluating the exact first-run request. It cannot be reused for another evaluator call.
- **DB evidence failure:** the transaction is rolled back; no Organization write occurs. The consumed local proof is discarded. Retry of the same SetupOperationId requires a fresh local Pipe handshake and a newly minted local proof.
- **Capability minted:** only after local proof and #185 database binding agree on InstallationId, SetupOperationId and AccountId, and the fixed policy/command checks pass.
- **Capability consumed:** Organization consumes it once immediately before the first protected write and only on the exact live connection/transaction and exact command fingerprint.
- **Rollback:** in-memory proof/capability consumption is not persisted. A retry requires fresh proof and fresh same-transaction #185 evidence. No separate IdentityAccess consumption row is created.
- **Unknown COMMIT acknowledgement:** discard in-memory capabilities; open a new read-only reconciliation transaction and query the authoritative OrganizationCreated receipt by InstallationId. Exact matching receipt means Replayed; absent receipt with no partial root permits only same-operation retry after fresh proofs; mismatched/partial evidence requires RecoveryRequired.
- **Exact replay:** after fresh local attended-operator proof, reconcile the committed receipt before resolving #185 or minting a new positive capability. The original receipt is the only durable one-shot witness.

## 6. Required tests before any implementation acceptance

### 6.1 Local proof capability tests

1. The public API has no public constructor, factory, setter, record `with`-copy path or supported deserialization path.
2. The same genuine proof object succeeds on its first atomic `TryConsume` and fails on every later call.
3. Two concurrent attempts to consume the same object produce exactly one success.
4. A proof for another InstallationId, SetupOperationId, AccountId, OwnerBound receipt or service instance is denied by the evaluator.
5. A changed Windows SID, AuthenticationId/LUID or Terminal Services SessionId is denied by the Infrastructure verifier before the proof is minted.
6. An expired/replayed Pipe context cannot mint a proof; Journal corruption, missing OwnerBound receipt and recovery-required states remain fail-closed.
7. No public Wizard/API DTO, HTTP binder, claim, configuration or durable store can provide or reconstruct the capability.

### 6.2 Transaction capability tests

1. Capability construction is inaccessible outside the trusted IdentityAccess.Application assembly.
2. A capability succeeds only once for the exact connection/transaction instance that produced it.
3. A different transaction on the same connection, a transaction on another connection, a different connection wrapper, a completed/disposed transaction, or a connection/transaction mismatch is denied.
4. Changed InstallationId, SetupOperationId, AccountId, StepCode, ContractVersion, permission key, authorization mode or fingerprint is denied.
5. A wrong or reused local proof, a caller-constructed #185 decision, missing/revoked binding evidence, disabled Account or mismatched claim/challenge never produces a capability.
6. The Organization consumer cannot start writes before successful capability consumption; failed consumption yields zero Organization writes.
7. Concurrent duplicate first-run commands serialize on the accepted rank-00 gate; at most one OrganizationCreated receipt and one set of initial assignments can commit.
8. Rollback, cancellation, deadlock and unknown COMMIT behavior follow the accepted Issue #164 semantics; the durable receipt remains the only one-shot witness.

### 6.3 Architecture and threat-model tests

- No dependency from IdentityAccess.Application to Infrastructure, Organization or UI.
- No dependency from Organization to IdentityAccess Domain/Application/Infrastructure or private IdentityAccess persistence.
- Only Infrastructure can mint the local proof; only IdentityAccess.Application can mint the transaction capability.
- No client-visible endpoint or normal session/role evaluator can issue the BOOTSTRAP_ONLY capability.
- Ordinary evaluators continue hard-denying `organization.bootstrap.assign_initial_owner_resources`.
- The new contract assemblies expose no credentials, secrets, Windows handles, session tokens or persistence entities.
- Tests must run on the relevant build matrix; Windows-specific Pipe/token checks remain Windows-only, while contract/evaluator and PostgreSQL same-transaction tests run on supported Linux and Windows CI environments.

## 7. Open owner decisions before implementation

| Owner / gate | Decision still required |
|---|---|
| Platform | Accept or revise the explicit proof handoff from the local verifier to the Organization Application call; define the lifetime boundary and ensure no ambient/client propagation. |
| IdentityAccess | Accept or revise the dedicated evaluator API; confirm it consumes the local proof, resolves #185 internally on the same transaction and is the sole minting authority for the transaction capability. |
| Organization | Accept or revise the service signature and one-use capability consumption point before any first-run write. Confirm fingerprint recomputation and the fixed resource scope. |
| Security / Architecture | Review the threat model, trusted assembly/friend-assembly boundaries, public deserialization surface, capability replay/DoS properties, transaction object identity checks and fail-closed semantics. |
| Product Owner | Decide any change to the user-visible first-run inputs, fixed Organization resources, Owner assignment semantics or one-shot receipt. No new such decision is requested by this document. |
| WG-0 / DBA | Separately decide whether and when to reserve Migration 0029. PR #196 is still only a registry proposal and is not changed by v0.4. |

**Preferred architectural direction:** keep the local proof in a neutral `MDGsm.Setup.Contracts` assembly with minting restricted to Infrastructure; keep the transaction-bound positive capability in IdentityAccess.Contracts with minting restricted to IdentityAccess.Application; make Organization only the explicit receiver/consumer of both capabilities. The exact assembly/project names and API signatures remain subject to owner review.

## 8. Physical status and non-authorization

- PR #197 documentation reconciliation v0.3 is merged to `main` at `8c1f46f2111155e3f87c06a9c80a019c2a978e85`.
- Candidate Migration 0029 remains **PROPOSED — NOT RESERVED** in Draft PR #196. No `database/migrations/0029_*.sql` exists. PR #196 still requires a separate WG-0 custody/reservation decision and current-main reconciliation after PR #197.
- Migration slots 0019 and 0020 remain `RESERVED — SQL NOT AUTHORIZED`. Accounting 0009 remains `RESERVED — SQL NOT AUTHORIZED`.
- The positive BOOTSTRAP_ONLY evaluator, both capability types, Organization first-run writer/receipt persistence, Accounting FiscalPeriod persistence, Platform durable lifecycle store/coordinator and first-run Host orchestration remain unimplemented.
- No source code, public API implementation, permission catalog change, evaluator, handler, transaction adapter, SQL/DDL, schema, EF mapping, migration reservation/apply, principal, credential, role/grant/seed, Host/API/Desktop activation, G1, Runtime, LAN, production, release or Go-Live is authorized by this document.
- Normal Login remains a separate step after all durable module receipts for the same InstallationId + SetupOperationId have been reconciled. The first-run path never creates an interactive session or authorizes Dashboard access.

**Disposition:** v0.4 is a design proposal for the missing non-forgeable proof/call boundary. It is ready for independent review, but it does not itself close any module owner gate or grant implementation authority. Keep all existing hard-deny behavior in force.

**END — MDG-IDENTITYACCESS-PRELOGIN-OWNER-BOUND-AUTHORIZATION-PROPOSAL-001 v0.4**
