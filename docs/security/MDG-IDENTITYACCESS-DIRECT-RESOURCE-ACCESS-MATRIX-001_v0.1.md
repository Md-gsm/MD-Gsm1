# IdentityAccess Direct Resource Access Matrix

**Document:** MDG-IDENTITYACCESS-DIRECT-RESOURCE-ACCESS-MATRIX-001  
**Version:** 0.1  
**Status:** BOUNDED IMPLEMENTATION CROSSWALK — NOT PRODUCTION AUTHORIZATION  
**Applies to:** PR #147, branch `slice/d-identityaccess-20261205`  
**Policy baseline:** `MDG-IDENTITYACCESS-PERMISSION-MATRIX-001_v2.0.md` (Owner-approved 2026-12-01)  
**Related reconciliation:** `MDG-IDENTITYACCESS-IA-G3-OWNERSHIP-CLOSURE-MATRIX-001_v0.1.md`

## 1. Purpose and boundary

This document closes the direct IdentityAccess Resource × Operation × Scope × Resolver × RecordAccess × ApprovalPolicy mapping for the six IdentityAccess-owned resource families identified by the Stage 1 ownership reconciliation.

It records implemented disposable-PostgreSQL source resolution and transaction-bound RecordAccess behavior. It does **not** create a production consumer, enable Runtime/G1, authorize schema changes, activate email recovery, or authorize merge.

All six resources remain `TESTED_DISPOSABLE_ONLY`. They are deliberately absent from the production `resources[]` collection. The current Resource Registry implementation document has one collected entry (`persons.party`), whose `runtimeEligible` remains false; all 42 R1 inventory entries also remain `runtimeEligible=false`.

## 2. Common authorization and transaction contract

1. Actor AccountId and SessionId are sourced from the server-validated request principal. Client-supplied actor identity, role, Permission, Scope, owner identity, or binding claims are not authorization evidence.
2. RecordAccess evaluates the exact Permission using `EvaluateCurrentPermissionInTransactionAsync` before resolving a target source row.
3. The supplied PostgreSQL connection must be open and the transaction must belong to that same connection. A mismatch fails closed; no fallback connection or transaction is opened.
4. Source Resolver queries use the caller's connection and transaction and acquire required `FOR SHARE` row locks. A Permission denial does not perform target-row resolution.
5. Owner-only reads call the immutable Product Owner authority contract. Only an exact `BoundOwner` decision for the authenticated principal proceeds. Missing, mismatched, or unavailable binding evidence returns no resource.
6. Source DTOs exclude password hashes, bearer-token digests, recovery-code digests, and secret material. Unknown Permission keys, invalid selectors, disabled accounts, stale/revoked/expired sessions, missing rows, transaction mismatch, and source failures fail closed.

The production adapter currently returns `Unavailable` for Product Owner authority because immutable owner binding is not yet implemented. Tests that exercise the positive bound-owner branch use an explicit disposable test authority. That is test evidence, not proof of a production binding source.

## 3. Six-resource mapping

| Resource family | Operation / exact Permission | Scope contract | Source Resolver | RecordAccess | ApprovalPolicy |
|---|---|---|---|---|---|
| `identity.account` | Read: `identity.accounts.read` (base grants: SA, MG) | `SELF` requires actor AccountId = target AccountId; `BUSINESS` is subject to the exact Permission and source selector | `ResolveAccountAsync` | `ResolveAccountAsync`; exact Permission first; no additional Product Owner gate | `NOT_APPLICABLE` for read |
| `identity.session` | Inspect/manage intent: `identity.sessions.revoke` (base grant: SA) | `SELF` or `BUSINESS` selector; source verifies exact target AccountId and SessionId | `ResolveSessionAsync` | `ResolveSessionAsync`; exact Permission, then immutable Product Owner binding | `NOT_APPLICABLE` for read; Owner mutation is `NO_SECOND_APPROVAL` |
| `identity.credential_recovery` | SELF recovery: `identity.recovery.execute`; BUSINESS/admin reset: `identity.credentials.reset` (both base grants: SA) | SELF must select the actor's account; BUSINESS selects the target employee account | `ResolveRecoveryChallengeAsync`; recovery-code source lookup exists but is not exposed | `ResolveRecoveryChallengeAsync`; both scopes require immutable Product Owner binding. `ResolveRecoveryCodeAsync` always returns Denied for this email-only recovery phase | `NOT_APPLICABLE` for read; Owner reset is `NO_SECOND_APPROVAL` |
| `identity.role_assignment` | Inspect/assign: `identity.roles.assign` (base grant: SA) | BUSINESS only | `ResolveRoleAssignmentAsync` | `ResolveRoleAssignmentAsync`; exact Permission, BUSINESS-only, then immutable Product Owner binding | `NOT_APPLICABLE` for read; Owner mutation is `NO_SECOND_APPROVAL` |
| `identity.permission_policy` | Inspect/manage: `identity.permissions.manage` (base grant: SA) | BUSINESS only | `ResolvePermissionPolicyAsync` | `ResolvePermissionPolicyAsync`; exact Permission, BUSINESS-only, then immutable Product Owner binding | `NOT_APPLICABLE` for read; Owner mutation is `NO_SECOND_APPROVAL` |
| `identity.session_policy` | Inspect/manage: `identity.sessions.settings.manage` (base grant: SA) | BUSINESS only | `ResolveSessionPolicyAsync` | `ResolveSessionPolicyAsync`; exact Permission, BUSINESS-only, then immutable Product Owner binding | `NOT_APPLICABLE` for read; Owner mutation is `NO_SECOND_APPROVAL` |

**Role abbreviations:** SA = `super_admin` (the single Product Owner account); MG = `manager`. Base grants are from Permission Matrix v2.0 §7.10. A role grant is not a substitute for immutable owner binding where the RecordAccess contract explicitly requires it.

## 4. Resource-specific implementation notes

### 4.1 `identity.account`

The read DTO includes only account identifier, password-change restriction metadata, credential version, bootstrap marker, and creation/update timestamps. It does not expose login secrets, password hash, token digests, saved email, or contact details. Manager and Product Owner have the base `identity.accounts.read` grant; the resolver still enforces the SELF/BUSINESS selector rules.

### 4.2 `identity.session`

The source row is resolved by exact SessionId and target AccountId. It is returned only when the account is enabled, the Session is not revoked, the credential version matches, the lease is live, inactivity is less than 15 minutes, and absolute Session age is less than 12 hours. The approved defaults are one active Session per employee and five distinct active operational accounts; the bootstrap Owner account is excluded from the employee-seat count. Heartbeat is 30 seconds and lease is 180 seconds. This source is a read Resolver; it does not itself revoke a Session or activate an administrative Host endpoint.

### 4.3 `identity.credential_recovery`

The source Resolver returns challenge state only: channel, timestamps, expiry, consumed and revoked flags. Secret challenge/code digests are never returned. Offline recovery-code access remains denied. Email recovery uses the saved owner address and a dedicated HMAC key; the feature is disabled by default and remains fail-closed when its flag, key, sender, or immutable owner binding is unavailable. The Handler tests cover saved-address-only delivery, source/account quotas, failed-delivery revocation, one-time consumption, password update, and session revocation.

### 4.4 `identity.role_assignment`

The Resolver returns the exact current AccountRole relationship and role metadata. RecordAccess rejects non-BUSINESS scope and requires Owner authority. The PR contains no employee-facing Role assignment mutation endpoint, no membership history/version write model, and no production Host registration.

### 4.5 `identity.permission_policy`

The Resolver returns the exact Role → Permission pair and Permission metadata. It validates a known Permission key and uses transaction-scoped row locks. The current authorization adapter evaluates live Role grants only. It does not yet implement per-user User Grant, User Deny, or the effective per-Permission Scope layer required by the approved precedence model. That missing persistence/runtime layer is tracked in [Issue #152](https://github.com/Md-gsm/MD-Gsm1/issues/152). No schema or migration is authorized by this matrix.

### 4.6 `identity.session_policy`

The Resolver reads the singleton `identity.system_settings` row only. The persisted values are the global active-account cap, heartbeat interval, lease duration, update time, and updater. Approved defaults also include one Session per employee, 15-minute inactivity, and 12-hour absolute lifetime. The owner-managed per-employee Session cap, its effective-dated history, reduction semantics, and audited change command are not persisted by the current schema; they are tracked in [Issue #153](https://github.com/Md-gsm/MD-Gsm1/issues/153). The current default-one rule remains enforced; the Owner-approved increase path is unavailable and must not be inferred.

## 5. ApprovalPolicy interpretation

- Resolver/RecordAccess calls in this matrix are reads; their ApprovalPolicy is `NOT_APPLICABLE`.
- Under Permission Matrix v2.0 §10.4, the Product Owner is exempt from second approval; Owner mutations use `NO_SECOND_APPROVAL`, but sensitive Owner decisions still require reason and audit attribution.
- Employee mutations that are not explicitly granted or whose ApprovalPolicy is undefined are denied. No approval path is fabricated by this document.
- The six source resolvers are read-only. This matrix does not claim that their corresponding write operations or production command/Host endpoints exist.

## 6. Related unresolved implementation and authorization gates

| Gate | Current state | Tracking / consequence |
|---|---|---|
| Immutable Product Owner binding source | Production adapter returns `Unavailable`; the binding table/source is not implemented | O-46 / Issue #118; owner-only RecordAccess stays fail-closed in production |
| User Grant, User Deny, per-Permission Scope, and their precedence | Not represented by current source schema or effective-permission adapter | [Issue #152](https://github.com/Md-gsm/MD-Gsm1/issues/152); Runtime remains disabled |
| Owner-managed per-employee Session cap | Default one is enforced; owner-specific increases/history/reduction semantics are not implemented | [Issue #153](https://github.com/Md-gsm/MD-Gsm1/issues/153); no per-account increase is activated |
| Role/Permission/AccountRole write model and history | Resolver is read-only; no authorized runtime mutation surface | Remains outside this PR's bounded direct-resolver slice |
| Canonical AuditSecurity integration for all IdentityAccess write events | Local IdentityAccess audit exists; this PR does not claim full canonical durable outbox/ack integration | AuditSecurity Host/consumer work remains separately gated |
| Production DI / Runtime / R1 activation | RecordAccess is not registered as a production consumer; all 42 R1 families remain runtime-ineligible | No G1, Runtime, or Go-Live authorization |

No DDL, migration, seed, database grant, new database identity, production consumer registration, or Runtime eligibility is authorized or introduced by this document.

## 7. Verification evidence and exit boundary

The direct resolver suite contains 19 PostgreSQL-backed/contract-focused tests, including exact Permission ordering, owner-bound positive and negative decisions, same-transaction enforcement, account secret exclusion, session liveness, challenge redaction, role assignment lookup, permission-pair lookup, and global session-policy lookup.

Additional test suites cover IdentityAccess PostgreSQL login/lockout/capacity/session validation, HTTP login and forced password change, recovery-handler behavior, and PostgreSQL recovery quotas/one-time/revocation. Exact-head CI evidence is recorded by the PR, not inferred from earlier commits.

**Bounded Stage 2 status:** direct IdentityAccess source resolution, RecordAccess gate logic, session-policy enforcement, recovery safeguards, and their disposable/CI proofs are implemented. The Stage 1 cross-resource access matrix is now explicit. The unresolved gates above remain open; therefore IA-G3 is still PARTIAL, all 42 R1 resources stay `runtimeEligible=false`, and this PR does not activate production Runtime or authorize merge.
