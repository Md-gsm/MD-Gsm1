# IdentityAccess Resource Resolver Contract — Source-Owned Read Boundary

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-RESOLVER-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Owner | IdentityAccess |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Status | READ-ONLY SOURCE CONTRACT; DISPOSABLE POSTGRESQL PROOF PENDING |
| Runtime | NOT_AUTHORIZED |

## 1. Purpose

This contract defines six read-only source lookups over the existing IdentityAccess schema in Migration 0003: Account, Session, CredentialRecovery, RoleAssignment, PermissionPolicy and SessionPolicy. It creates no schema, migration, seed or production consumer.

Every method requires the exact open NpgsqlConnection and NpgsqlTransaction owned by that connection. Source rows are read with FOR SHARE and remain locked until caller commit/rollback. Cancellation propagates. Transaction mismatch or infrastructure failure returns Unavailable; missing, disabled, expired, revoked or mismatched resources return Denied.

The resolver returns facts only. It is not a Permission evaluator, Role grant engine, Product Owner binding verifier or API endpoint. Every consuming request must still evaluate the current server-validated principal, exact current Permission, required Self/Business scope, Separation of Duties, owner-binding evidence where required, and applicable audit policy within the accepted authorization boundary.

## 2. Scope semantics

- SELF requires target AccountId to equal the AccountId derived from the validated current session.
- BUSINESS allows the selector to identify a different business account/resource; it does not itself authorize the caller. Current Permission and higher-level policy remain mandatory.
- Role is an IdentityAccess fact only. It never creates Organization Branch/Warehouse, Inventory Warehouse, RepairAssignment or other domain Scope.
- Unknown Permission keys fail closed against the existing static PermissionCatalog.

## 3. Resource contracts

| Resource | Canonical source | Returned fact | Secret material excluded |
|---|---|---|---|
| identity.account | identity.accounts | exact enabled AccountId, password-change restriction, credential version, bootstrap flag and timestamps | password hash, email and phone |
| identity.session | identity.sessions + identity.accounts | exact live session, lease and credential-version state; password-change restriction | token digest, bearer token |
| identity.credential_recovery | identity.recovery_challenges / identity.recovery_codes + Account | exact challenge/code state, channel and lifecycle timestamps | challenge digest, recovery-code digest, raw OTP/code |
| identity.role_assignment | identity.account_roles + identity.roles + Account | exact current account-role relationship and role classification | credential/session material |
| identity.permission_policy | identity.roles + identity.role_permissions + identity.permissions | exact role-permission row, catalog key, risk level and active flag | no implied grant to caller |
| identity.session_policy | singleton identity.system_settings | max active users, heartbeat and session lease values | credentials and bootstrap secrets |

## 4. Inherited source limitations

Migration 0003 has no row_version on these resource families. account_roles and role_permissions have no append-only revocation history; current row presence is the persisted assignment fact. system_settings has a singleton check and update timestamp but no explicit policy version or owner-binding evidence. Recovery rows store digests only; the resolver intentionally cannot validate an OTP or recovery code. These gaps remain blockers for production RecordAccess activation and policy mutation.

No PermissionKey, Role grant, database role, seed, migration, production login or host registration is introduced. All six inventory rows remain runtimeEligible=false and may be promoted only to TESTED_DISPOSABLE_ONLY after exact-head PostgreSQL CI passes.

## 5. Required PostgreSQL evidence

Disposable tests prove SELF selector enforcement, exact row matching, live-session credential-version checks, recovery digest non-disclosure, exact RoleAssignment, known-key PermissionPolicy, singleton SessionPolicy, connection/transaction mismatch and Account row-lock retention. Production acceptance additionally requires source owner review of missing row-version/history semantics, Permission/SoD mapping and API consumer integration.

END — MDG-IDENTITYACCESS-RESOURCE-RESOLVER-CONTRACT-001 v0.1
