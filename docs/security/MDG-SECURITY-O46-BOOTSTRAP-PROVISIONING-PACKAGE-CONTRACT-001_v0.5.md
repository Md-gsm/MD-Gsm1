# O-46 — Bootstrap Provisioning Package and Maintenance Operation Contract

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001 |
| Version / Date | 0.5 / 2026-12-08 |
| Status | **OWNER-APPROVED CONTRACT BOUNDARIES; BOUNDED SOURCE IMPLEMENTATION / DISPOSABLE PROOFS ONLY; NO PRODUCTION OR RELEASE AUTHORITY** |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #149 Draft |
| Supersedes | v0.4 for Fingerprint v1 approval-status reconciliation and current implementation/status alignment; unchanged technical boundaries remain binding |

## 1. Purpose and controlling boundary

This contract describes a future, signed and versioned maintenance package used only by the existing central-server PostgreSQL cluster-administrator root of trust. It may provision and verify the two owner-approved PostgreSQL principals, install/upgrade/verify the exact two IdentityAccess bootstrap routines, and independently revoke the executor after the claim.

The package is a local maintenance tool, not an application service. It is invoked explicitly and interactively on the designated central Windows Server. It is not part of the Setup Wizard, Setup Service, API, Desktop client or DbMigrator. It does not use the Setup Named Pipe, a TCP/HTTP endpoint, scheduled task, service, background worker or remote execution path.

The cluster-administrator credential is never stored in or exposed to the package, Wizard, Setup Service, API, Desktop client, DbMigrator, executor, process arguments, environment variables, source, logs or evidence. It is supplied only through the already-approved local administrative authentication channel; exact credential-entry mechanics remain OPEN.

## 2. Owner-approved invariants

1. The only maintenance actor is the pre-existing approved PostgreSQL cluster superuser/root of trust. Database-owner-only, migration, runtime, executor and ordinary user identities are rejected.
2. No third persistent deployment LOGIN or any new role/membership edge is created.
3. The five N.6 operational identities and existing `migration_runner → mdgsm_schema_owner` SET-only membership remain unchanged.
4. The only two new PostgreSQL principals are `mdgsm_identity_bootstrap_fn_owner` (NOLOGIN) and `mdgsm_bootstrap_executor` (initially NOLOGIN).
5. Exactly two fixed-signature SECURITY DEFINER routines may be installed:
   - `identity_bootstrap.issue_initial_owner_challenge_v1(...)`
   - `identity_bootstrap.claim_initial_product_owner_v1(...)`
6. Both routines are owned by the NOLOGIN function-owner. Executor receives only schema USAGE and EXECUTE on those two exact signatures after separate activation gates. It has no direct table/sequence privilege, membership, ownership, schema CREATE, DDL or role administration.
7. Function-owner grants are aggregate at role level. The approved challenge issuer delta is exact challenge-column INSERT plus conditional UPDATE of `revoked_at_utc` only; this is not a per-function database sandbox. Fixed reviewed bodies, signatures and separate fingerprints must enforce intended side-effect separation, with independent Security/Architecture risk acceptance.
8. Provisioning and routine installation do not create an Account, challenge, Owner binding, Owner credential, session, role/permission assignment or business data.

## 3. Signed package and trust

Each immutable release contains a typed manifest, fixed executable/dependencies, only allow-listed SQL resources, detached signature, canonical manifest/file SHA-256 hashes, source commit/build provenance, PostgreSQL 18 and Windows compatibility declaration, exact expected catalog postconditions, compatibility matrix and release note.

The trust anchor is provisioned independently of the bundle. Signature, signer, revocation/validity, canonical manifest and every file hash are verified before opening a privileged database session. Reject unknown/expired/revoked signers, hash mismatch, downgrade, path traversal, duplicate or unexpected files. Package integrity is not Owner approval, independent review, CI evidence or production authorization.

No password, connection string, secret, private key, raw challenge, Owner credential or environment-specific value is included in the bundle.

## 4. Fixed operation surface

Only these typed operations are allowed:

- `Preflight` — read-only checks.
- `ProvisionPrincipals` — create or exact-match verify the two accepted roles, both initially NOLOGIN.
- `InstallRoutinePair` — install/upgrade only the exact two approved routines and their exact metadata/ACLs atomically.
- `VerifyDeployment` — read-only catalog and fingerprint comparison.
- `RevokeExecutor` — independent post-claim NOLOGIN/session termination and cleanup verification.
- `VerifyRevocation` — read-only proof of revocation and cleanup.
- `ReconcileOperation` — read-only classification of an interrupted/unknown operation.

No arbitrary SQL, shell, generic dispatcher, caller-supplied role/schema/routine/database name, free-form file path or connection string is accepted. The package resolves the designated target from trusted local deployment metadata and verifies it against the signed manifest.

### 4.1 Owner Account input contract — Product Owner accepted

The initial Product Owner Account profile is exactly these three user-supplied fields:

| Wizard field | IdentityAccess persistence mapping | Requirement |
|---|---|---|
| `username` | `identity.accounts.login_name` and its established `login_name_normalized` value | Required; the existing username normalization/uniqueness policy remains authoritative. No new login identifier is introduced. |
| `display_name` | New nullable-for-legacy `identity.accounts.display_name` column | Required for the initial Product Owner; non-empty after the IdentityAccess input validator. |
| `email` | Existing `identity.accounts.email` column | Required for the initial Product Owner; non-empty and validated by the IdentityAccess email validator. It remains a contact/recovery address, not a login identifier. |

No mobile/phone field is collected or required by this bootstrap contract. The existing `phone_e164` column is not populated by this flow. No extra profile field is implied.

The existing base migration names the login field `login_name`, not `username`, and already has nullable `email` and `phone_e164`; it has no `display_name`. Therefore the future reserved IdentityAccess migration must add `identity.accounts.display_name` as nullable for compatibility with existing non-bootstrap accounts, and add a CHECK constraint requiring non-empty `display_name` and `email` whenever `is_bootstrap_account = TRUE`. The Owner claim must set `is_bootstrap_account = TRUE`, `must_change_password = FALSE`, and supply all three approved fields. It must not set a phone number or create any role/permission/session data.

The accepted field set is frozen. Email syntax/canonicalization and display-name validation details must reuse a reviewed IdentityAccess validator; this decision does not invent trimming, case folding, email canonicalization or new Unicode rules. For fingerprinting, the exact validated strings are encoded as UTF-8 without any additional transformation; username fingerprint input is the established `login_name_normalized`, not the raw Wizard spelling.
### 4.2 Accepted payload fingerprint v1 — algorithm and serialization owner-approved

The Product Owner approved Fingerprint v1 as the canonical O-46 Claim payload-fingerprint algorithm and serialization contract on **2026-11-24**. The controlling IdentityAccess policy record is [MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2, “Fingerprint v1 owner acceptance”](https://github.com/Md-gsm/MD-Gsm1/blob/main/docs/architecture/MDG-IDENTITYACCESS-MODULE-BASELINE-001_v1.2.md) (lines 127–131 in that source). This approval is limited to the algorithm and serialization. It does not approve any particular durable password-hash custody mechanism, restart-recovery design, implementation evidence, release, or production operation.

The approved fingerprint is SHA-256 over this deterministic binary envelope, computed by the trusted IdentityAccess server boundary:

1. ASCII domain tag `MDGSM-O46-OWNER-CLAIM-FP`, followed by unsigned 16-bit big-endian version `1`.
2. InstallationId, SetupOperationId and AccountId as 16-byte RFC 4122/network-order UUID values, in that order.
3. The following UTF-8 strings, each prefixed by its unsigned 32-bit big-endian byte length: `login_name_normalized`, validated `display_name`, validated `email`, and the exact final persisted `password_hash` output, in that order.
4. `password_hash_version` as unsigned 16-bit big-endian integer.

String bytes are strict UTF-8 of the exact post-validation values; no additional trimming, case folding or Unicode normalization is performed by the fingerprint layer. Username normalization remains governed by the existing IdentityAccess username policy. The envelope excludes raw password, raw challenge, challenge digest, operator SID, private keys and transport secrets. It includes the exact salted/versioned password-hash output so the fingerprint binds the persisted credential result; it is an idempotency/integrity identifier, not a password verifier or authentication factor.

The durable receipt stores `payload_fingerprint_version=1` and exactly 32 digest bytes. For the same SetupOperationId, an identical v1 fingerprint is a reconciliation match; a different fingerprint is a hard conflict and never updates or replaces the prior receipt. .NET and PostgreSQL-facing contract code must share golden test vectors, including UUID byte order, UTF-8 byte lengths, malformed/invalid inputs, integer overflow and boundary cases. A mismatch or non-reproducible canonical encoding fails closed; no alternate serialization or implicit fallback is allowed.

**Restart-safe hash custody and idempotency gate — unresolved and release-blocking:** the current `PlatformPasswordHasher` uses ASP.NET Core Identity V3 PBKDF2, and the current `IPasswordHasher.Hash(password)` contract has no caller-supplied salt; each call generates a fresh random salt. Therefore hashing the same human-entered password again after restart produces a different encoded hash. Since the approved fingerprint binds the exact persisted hash bytes, recomputing it from a newly generated hash can produce a different fingerprint for the same SetupOperationId. Algorithm approval does not approve re-hashing, a salt strategy, a local storage location, or any secret-custody mechanism. Before same-operation restart/unknown-commit recovery can be accepted, IdentityAccess must select and independently threat-review a mechanism that preserves or securely recovers the exact final hash and fingerprint already bound to that SetupOperationId. No such mechanism is selected or authorized by this contract. The system must never silently regenerate a different hash under the same operation ID. A new SetupOperationId is permitted only after authoritative read-only reconciliation proves that no immutable Owner binding or durable Claim receipt committed and the prior Challenge cannot later claim Owner authority. If exact state cannot be recovered, the operation remains fail-closed.

## 5. State machine and hard gates

| State | Meaning | Transition |
|---|---|---|
| S0 Absent | No O46 objects expected | Verified package → S1 |
| S1 PackageTrusted | Signature, hashes, host and target pass | Read-only preflight → S2 |
| S2 PreflightPassed | Correct cluster superuser, host, PostgreSQL 18, DB, installation and clean catalog | Provision two dormant principals → S3 |
| S3 PrincipalsProvisioned | Exact roles; executor NOLOGIN; zero memberships | Install exact routine pair atomically → S4 |
| S4 RoutinePairInstalledDormant | Function owner/schema/routines/ACL/fingerprints verified; executor NOLOGIN | Separate secret/HBA/loopback authorization and proof only → S5 |
| S5 ExecutorEnabled | Narrow executor capability separately authorized for initial claim | Durable claim receipt and binding independently verified → S6 |
| S6 ClaimCommitted | Original InstallationId/SetupOperationId has one immutable binding and matching receipt | Independent maintenance revocation → S7 |
| S7 Revoked | Executor NOLOGIN, sessions absent, credential erased, Setup channel closed | Final evidence verified → S8 |
| S8 Closed | All postconditions verified | Terminal |

Any unexpected state or mismatch is FailClosed. No automatic repair, takeover, destructive cleanup, second Owner claim or return to S0 is permitted. No package operation automatically advances S4 to S5; activation requires a separate explicit authorization.

## 6. Operation contracts

### 6.1 Preflight

Read-only. Verify local interactive execution on the designated central Windows Server, trusted package, approved cluster-superuser session identity, PostgreSQL major 18, target DB/InstallationId, migration/schema compatibility, backup/change-control preconditions, and complete role/membership/ownership/schema/routine/ACL/default-ACL inventory. Reject database-owner-only, migration_runner, mdgsm_schema_owner, runtime, executor and all non-approved actors. No catalog mutation.

### 6.2 ProvisionPrincipals

Create exactly the two accepted roles with exact flags. Both are NOLOGIN at creation. The executor remains NOLOGIN; no password/secret is assigned. Existing roles are accepted only on exact catalog equality; any unexpected attributes, memberships, ownership or ACL cause hard stop. No third LOGIN, role or membership is created.

### 6.3 InstallRoutinePair

Preconditions: WG-0 has reserved the IdentityAccess migration number; the approved table-only migration is applied; exact IdentityAccess tables/constraints and reviewed function-owner grants are present; package compatibility is verified.

In one transaction, use the authenticated cluster-superuser session with transaction-local `SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner` to create/replace exactly the two named fixed-signature routines. Pin safe `search_path` with `pg_temp` last, fully qualify references, prohibit dynamic SQL and caller-selected identifiers, revoke PUBLIC EXECUTE, then grant executor schema USAGE and EXECUTE only on the two exact signatures. Verify owners, SECURITY DEFINER, signatures, definitions, separate fingerprints, exact ACLs, default privileges and effective grants before commit. No intermediate PUBLIC-executable state is allowed. The executor remains NOLOGIN.

The package must not install any third routine, helper callable by executor, generic dispatcher or unrelated object.

### 6.4 VerifyDeployment

Read-only verification of role flags, memberships, database CONNECT, schema USAGE/CREATE, exact routine EXECUTE, direct/effective table and sequence privileges, ownership, PUBLIC/default ACL, function security attributes, search_path, definition fingerprints, migration version and no change to N.6 or migration membership graph. Any mismatch fails; no repair.

### 6.5 Executor activation — separate authorization

Activation is not part of provisioning or routine installation. It remains blocked until the final authentication method, Setup Service secret custody, loopback-only connection path, full effective `pg_hba.conf` ordering and negative remote/non-target database tests are proven. The package does not choose DPAPI, Credential Manager, CNG, certificate authority or another secret technology. Executor LOGIN remains NOLOGIN until a separate explicit authorization.

### 6.6 RevokeExecutor / VerifyRevocation

Only after the exact claim receipt and immutable binding are independently reconciled, the existing cluster-superuser maintenance actor sets executor NOLOGIN, terminates all executor backends, verifies no session remains, verifies zero membership/object ownership, and verifies the Setup Service credential is erased and the local Setup Named Pipe path is closed. The executor cannot revoke itself. Cleanup is retryable against the same InstallationId/SetupOperationId and never permits another claim.

### 6.7 ReconcileOperation

Read-only first. Reconcile using the same operation ID, package hash, InstallationId and target database. Durable receipt and immutable binding determine claim outcome. Client timeout is not success. No new claim, owner, binding or operation identity is created to resolve ambiguity.

## 7. Channel separation — mandatory interpretation

There are two different local channels and they must never be conflated:

- **Maintenance channel:** explicit interactive local administrative operation using the existing cluster-superuser root. It is used only for principal/schema/routine provisioning, verification and post-claim executor revocation. It is not a Named Pipe, Setup Service, Wizard or application endpoint.
- **Setup channel:** authenticated local Windows Named Pipe between the Setup Wizard and Setup Service, used for operator SID attestation and one-time challenge delivery/claim orchestration. It never carries the cluster-superuser credential and cannot perform DDL or role provisioning.

The Setup Service may use the executor only after separate activation gates. It never becomes a maintenance actor.

## 8. Evidence, failures and acceptance

Evidence records operation/package IDs, signer, source commit, hashes, authenticated maintenance identity, host, target InstallationId/database, PostgreSQL version, before/after catalog fingerprints, exact allowed delta, migration version, pre/postcondition outcomes, transaction/reconciliation/cleanup result and timestamps. It excludes secrets, passwords, hashes/verifiers, raw challenge, private keys and connection strings.

Signed-package O46-PKG acceptance remains **NOT RUN / NOT VERIFIED** and is separately tracked by [Issue #154](https://github.com/Md-gsm/MD-Gsm1/issues/154). Required package cases include detached-signature and trust-anchor verification; signer validity/revocation; canonical manifest and file-hash verification; tamper/downgrade/path/duplicate/unexpected-file rejection; local-only and approved-superuser-only preflight; exact two-role/membership graph; atomic exact routine pair; aggregate function-owner ACL side-effect tests; no PUBLIC/default EXECUTE; no executor access outside two routines; no secret leakage; unknown-commit reconciliation; independent revocation; restore continuity; Windows central-host proof; PostgreSQL 18 catalog proof; and independent review. The passing disposable PostgreSQL source/integration tests in PR #149 are not package acceptance and do not close Issue #154.

## 9. Non-authorization

Any separately granted authority for source implementation and disposable CI proofs is limited to those activities. This contract does not authorize applying Migration 0010 or any maintenance SQL to a production or designated central database; creating/changing live roles, memberships, grants or credentials; provisioning production secrets or trust anchors; activating Executor LOGIN, the Setup Wizard, Owner binding, recovery, G1, release or Go-Live. Disposable CI success never grants live-operation authority. The signed package and its release acceptance remain separate under Issue #154.

**END — v0.5**
