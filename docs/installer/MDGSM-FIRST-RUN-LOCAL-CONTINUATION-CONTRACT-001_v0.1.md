# First-run Local Setup Continuation Contract

| Field | Value |
|---|---|
| Document ID | MDGSM-FIRST-RUN-LOCAL-CONTINUATION-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-13 |
| Status | IMPLEMENTATION SLICE — NOT HOST-ACTIVATED; TECHNICAL ACCEPTANCE REQUIRED |
| Related decisions | Product Owner disposition in PR #184, §7 decisions 1, 2, 4 and 6 |
| Related implementation | PR #186 |

## 1. Purpose

After the one-time O-46 Owner creation Claim succeeds, its Named Pipe endpoint must remain closed. The Desktop Wizard still needs a separate local proof that the same interactive Windows logon is present when it continues the first-run workflow. This contract defines a second, local-only continuation Pipe. It does not reopen, extend or add commands to the O-46 Owner creation Pipe.

## 2. Dedicated local channel

- Pipe name: `MDGsm.Setup.Continuation.v1`, distinct from `MDGsm.O46.OwnerBootstrap.v1`.
- One bounded fixed handshake frame is accepted per connection. The request contains no AccountId, InstallationId, SetupOperationId, SID, role, PermissionKey or authorization claim.
- The server captures the impersonated client token only after the complete frame is read, through the existing WindowsPipeClientIdentityCapture implementation. RevertToSelf remains mandatory; a failed revert quarantines the worker.
- The DACL admits only the exact, pre-authorized local Setup operator SID. Broad user/admin/service aliases are rejected and remote clients are disabled.
- A fixed acknowledgement is sent and drained before an in-process authenticated context is returned. The context has an absolute one-minute monotonic lifetime and is consumable once; expiration or first consumption invalidates it. A new proof requires a fresh handshake. The client cannot construct that context through a public constructor.
- The endpoint has no Issue or Claim operation and is not registered or activated by Host in this change.

## 3. Continuation verification

The verifier consumes the one-use handshake context and checks:
1. The binding is server-captured and its ServiceInstanceId equals the current service process.
2. The latest O-46 Journal record is cryptographically authenticated and committed for the exact trusted InstallationId + SetupOperationId.
3. Its phase is `Claimed`, AccountId is non-empty, and the immutable ReceiptId equals the exact SetupOperationId.
4. The current binding is the same Windows logon session as the original Claim binding: exact SID, AuthenticationId/LUID and Terminal Services SessionId. ServiceInstanceId is deliberately allowed to differ after service restart, but the current value must be the current process's instance.
5. The Central Setup OwnerBound lifecycle receipt is committed for the exact AccountId + ReceiptId.

Journal inspection is read-only. A PREPARED transition, corrupt evidence, missing receipt or any infrastructure failure never creates a positive continuation result. The same handshake context cannot be consumed twice.

## 4. Independent authorization boundaries

This contract authenticates only the local Windows operator continuation and verifies Platform's OwnerBound lifecycle receipt. It is not:
- a normal IdentityAccess Login session;
- the canonical Product Owner binding proof (that remains IdentityAccess-owned PostgreSQL evidence);
- an exact Organization command-specific permission decision;
- a bootstrap authorization consumption record;
- permission to write Organization or other module data.

Before any Organization write, the consumer must also receive the independent transaction-scoped IdentityAccess owner-binding proof, an accepted exact active command permission decision, and the Platform-approved global lock order and replay/recovery proof.

## 5. Activation and release boundary

This implementation slice creates the separate endpoint and verifier types and tests. It does not add HostedService registration, public API routes, automatic startup activation, Runtime, G1, LAN or Go-Live. Host activation requires a later explicit implementation and operational gate. It adds no SQL/DDL, schema object, permission key, catalog change, role mapping, grant, seed or migration. Candidate Migration 0029 remains PROPOSED — NOT RESERVED.

**END — MDGSM-FIRST-RUN-LOCAL-CONTINUATION-CONTRACT-001 v0.1**
