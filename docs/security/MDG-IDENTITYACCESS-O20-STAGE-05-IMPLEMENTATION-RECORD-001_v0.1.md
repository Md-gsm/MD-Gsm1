# IdentityAccess and O-20 — Stage 5 Implementation Record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-O20-STAGE-05-IMPLEMENTATION-RECORD-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Input source/test HEAD | `f9cf0cb4f67cab8bf0fd0f98832e9d9c4d27a121` |
| Status | SOURCE IMPLEMENTATION AND TESTS RECORDED; EXACT-HEAD CI / INDEPENDENT ACCEPTANCE / PRODUCTION GATES OPEN |
| Governing authority | Architecture Master v3.0.4; IdentityAccess Permission Matrix v2.0; IA-G1 Reconciliation Register v1.7; PR #92 Scope v1.3 |

## 1. Disposition and boundary

Stage 5 covers the implementation of the IdentityAccess authorization boundary and the bounded O-20 database security controls required by PR #92. This record distinguishes source implementation, disposable verification, owner acceptance and production activation.

The repository source includes the IdentityAccess Contracts, Domain, Application, PostgreSQL adapters, API session middleware and request principal binding. The O-20 repository includes the role/object capability model, runtime grant script, catalog inventory/assertions, backup/restore proof and least-privilege tests.

This record does **not** grant IdentityAccess G1, O-20 production acceptance, production DDL, production LOGINs, membership, grants, credentials, Worker activation or Go-Live. PR #92 remains Draft/open/unmerged until its complete package scope and independent gates are accepted.

## 2. IdentityAccess implementation

### 2.1 Contract and authorization

- Public Contract v1.2 exposes current validated principal, exact current permission evaluation, transaction-scoped permission revalidation, and Product Owner authority resolution.
- The principal accessor reads only claims created by server-side session middleware. Client-supplied AccountId, role, owner flag, token metadata or permission claims are not accepted as identity authority.
- Permission evaluation binds the exact active Account, live Session, credential version and exact known permission key to the same PostgreSQL read. Transaction-scoped evaluation retains row-share locks for the complete matching grant set until the caller's transaction ends.
- Unknown keys, missing/stale principals, revoked or expired sessions, disabled Accounts, version mismatches, row identity mismatches and persistence failures never produce Allow.
- Product Owner authority remains typed `Unavailable` until the protected owner-binding source and its independent acceptance exist. It is not inferred from `super_admin`, username, email, GitHub identity or caller-supplied values.

### 2.2 Permission and resource registry

- The executable permission catalogue and role matrix are pinned to Permission Matrix v2.0 and covered by exact-catalog and exact-role-set tests.
- The catalogue contains the 63 owner-approved permission keys; no additional Organization permission, role grant, seed or wildcard was introduced.
- IA-G3 maps 42 R1 resource/relationship families and 63 approved keys. All entries remain `runtimeEligible=false`; the executable permission-enabled resource set remains limited to `persons.party`.
- Six IdentityAccess-owned source resolvers cover Account, Session, recovery challenge/code, Role assignment, Permission policy/grants and Session policy. They are read-only, use the caller's exact PostgreSQL transaction, bind SELF/BUSINESS selectors and return typed Resolved/Denied/Unavailable results. They do not expose password, bearer/session, challenge or recovery-code digests.
- Organization Branch/Warehouse and Account assignment facts, Finance subaccount and other future resources remain test-only or gated where their authoritative source/consumer acceptance is not complete. Repair R1 remains disabled; no Role-to-Repair scope fallback exists.

### 2.3 Session lifecycle and protected API

- Login issues opaque bearer tokens; only a digest is persisted. Protected API requests resolve the digest against current PostgreSQL session/account state.
- Session checks enforce enabled Account, non-revoked Session, credential-version equality, a 15-minute inactivity limit and a 12-hour absolute lifetime. The transport lease/heartbeat does not extend user activity by itself.
- Forced password change restricts the session to the password-change route. A password change advances credential version and revokes existing sessions; a fresh login is required.
- The current policy uses five failed attempts followed by a 15-minute lock, one active session per Account by default and a system-wide active-account capacity read from the singleton session-policy row. A configurable per-account multi-session exception remains outside the present accepted schema/policy.
- Sensitive Persons access uses the public IdentityAccess contract and matches the authorization decision to the exact validated Account, Session and credential version.
- Administrative password reset requires the exact approved permission and denies reset of the global Product Owner account through the ordinary reset path.

### 2.4 Session-capacity correction

The login-capacity queries now count a session only when the corresponding Account is enabled and its current credential version equals the version recorded when that session was issued. A stale-credential session therefore cannot consume per-account or global login capacity while its authentication/permission checks correctly reject it.

A dedicated PostgreSQL integration test was added to verify:
1. a future-lease, recent-activity Session with stale credential version is excluded;
2. a matching current-version Session is counted;
3. a Session belonging to a disabled Account is excluded.

The test uses only the marked, runner-created disposable IdentityAccess PostgreSQL database and cleans up its inserted rows.

## 3. O-20 database security controls

### 3.1 Capability boundaries present in source

- `mdgsm_runtime` is a NOLOGIN ACL role. The runtime grant script limits it to the IdentityAccess operations required by the current application path; it does not grant account provisioning, Role/Permission writes, broad system settings updates, schema DDL, ownership, DELETE or TRUNCATE.
- `migration_runner` is a separate LOGIN/NOINHERIT principal with a single SET-only membership edge to `mdgsm_schema_owner`; it receives no database/schema CREATE privilege directly.
- Backup/restore, reporting, emergency and audit-delivery worker capabilities are not silently inherited by the interactive runtime identity. Disposable tests exercise their candidate boundaries; identities that lack final owner/Platform ratification remain unprovisioned.
- The worker PoC splits immutable event payload from mutable delivery metadata and restricts updates to delivery-state columns. It does not grant access to IdentityAccess credentials or business aggregates.

### 3.2 PostgreSQL verification assets

- O-20-G catalog assertions verify role attributes, membership graph, ownership, effective database/schema/table/column privileges, default ACLs and absence of unexpected support identities.
- O-20-G inventory captures catalog objects and effective privileges into a commit/run-specific JSON artifact with a SHA-256 digest.
- O-20-D tests an ephemeral read-only backup identity and isolated restore, verifies migration/schema state, and checks that the backup identity cannot write, create databases or access the restore target.
- Separate PostgreSQL tests cover runtime LOGIN mapping, support identity isolation, worker least privilege, denied DDL/role escalation and relevant O-20-F / O-20-E security paths.
- The Linux PostgreSQL 18 workflow runs the catalog, backup/restore and explicit O-20 proof set. Windows PostgreSQL 18 runs the Windows migration and bounded integration workflow. Final status must be read from the exact final commit; a prior SHA result is not transferable.

## 4. Tests and evidence to retain

The source/test suite includes:
- exact permission catalogue and role matrix;
- request principal and contract status handling;
- unknown permission, stale/revoked/disabled session and transaction identity mismatch;
- transaction-scoped permission revalidation and concurrent revocation ordering;
- API login, opaque token issuance, mandatory password change, heartbeat, logout and denied unauthenticated requests;
- sensitive Persons access bound to the exact request principal;
- IdentityAccess PostgreSQL lockout, session lifetime, session capacity, resource resolver and permission-store tests;
- O-20 role mapping, support identity isolation, backup/restore, catalog/effective privilege and worker least-privilege proofs.

The new session-capacity regression test and its checksum are included in this stage record's implementation sequence. Exact-head build, PostgreSQL 18 Linux/Windows results and source-checksum verification remain CI acceptance evidence, not assumed results.

## 5. Explicit non-authorizations and open gates

| Item | Current disposition |
|---|---|
| New `organization.*` permission keys or role grants | Not accepted; do not add |
| Product Owner binding | Unavailable until protected binding source and approval exist |
| Migration 0010 / IdentityAccess schema changes | Reserved; SQL not authorized |
| Migration 0017 / O-46 bootstrap routines | Reserved; SQL not authorized |
| Production runtime LOGIN / role membership / grant / secret | Not provisioned or authorized by this stage |
| Reporting and emergency production identities | Not provisioned |
| Audit-delivery worker identity and service | Owner ratification / credential custody / deployment gates remain open |
| O-20-G final evidence acceptance | Requires exact current catalog artifact and independent security/Platform review |
| IA-G1 Runtime and Go-Live | Not authorized; `g1Authorized=false` remains in force |

No production database was modified. No migration, production role, LOGIN, membership, grant, credential, service or host registration was added by this implementation record.

## 6. Acceptance conclusion

**Source implementation:** IdentityAccess authorization/session boundary and the bounded O-20 role/privilege verification assets are present; the stale-credential session-capacity regression test has been added.

**Technical acceptance:** exact-head build, Linux/Windows PostgreSQL 18, checksum and independent review must pass on the final PR #92 head. This record itself does not claim a green result before that evidence exists.

**Operational acceptance:** IA-G1 Runtime, O-20 production identities/grants, O-46 bootstrap, worker deployment and Go-Live remain independently gated. These are not blockers to recording the source implementation, but they prevent production activation and a claim that O-20 is fully closed.

**END — IdentityAccess and O-20 Stage 5 Implementation Record v0.1**
