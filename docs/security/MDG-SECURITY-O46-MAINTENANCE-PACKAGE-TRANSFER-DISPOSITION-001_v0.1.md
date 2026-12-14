# O-46 — Signed Maintenance Package Transfer Disposition

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-MAINTENANCE-PACKAGE-TRANSFER-DISPOSITION-001 |
| Version / Date | 0.1 / 2026-12-08 |
| Status | **FORMAL SCOPE TRANSFER RECORDED — SIGNED PACKAGE STILL OPEN / RELEASE-BLOCKING** |
| Product Owner | Product Owner remains the sole owner and acceptance authority |
| Source PR | #149 — O-46 PostgreSQL migration, routines and disposable database proofs |
| Separate delivery tracker | GitHub Issue #154 — O-46 signed standalone Maintenance package |

## 1. Decision

The signed/versioned O-46 Maintenance package is not completed in PR #149. Its implementation and release responsibility is formally transferred to a separate, standalone package deliverable tracked by Issue #154.

This is a scope transfer only. It does not waive the owner-approved O-46 Provisioning Package Contract v0.4, reduce any security requirement, authorize a production database operation, or imply that PR #149 is ready to merge.

The Product Owner remains the sole project owner and acceptance authority. No separate module owner is created by this transfer. Independent Security/Architecture review remains mandatory for the package and its privileged operation boundary.

## 2. Evidence and reason for transfer

1. The governing `MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001_v0.4.md` §3 requires an immutable signed/versioned release, canonical typed manifest, fixed executable/dependencies, allow-listed SQL resources, detached signature, canonical manifest and file SHA-256 hashes, source/build provenance, PostgreSQL 18 and Windows compatibility, expected catalog postconditions, compatibility matrix and release notes.
2. Contract v0.4 §3 requires an independently provisioned trust anchor and verification of signature, signer validity/revocation, canonical manifest and every file hash **before opening a privileged database session**. It requires fail-closed rejection of unknown/expired/revoked signers, altered hashes, downgrade, path traversal, duplicate files and unexpected content.
3. `MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001_v0.1.md` §4.1 explicitly records that the current Preflight and PowerShell/SQL operations are source scaffolding, not a signed/versioned Maintenance bundle. Detached-signature validation, independent trust-anchor verification, signer revocation/validity checks, canonical manifest verification and release-provenance verification are not implemented.
4. The current `scripts/maintenance/Invoke-O46Maintenance.ps1` selects fixed SQL resources and invokes `psql.exe`, but it does not verify a package signature, trusted signer, canonical manifest, package provenance or complete bundle hashes before prompting for privileged database authentication.
5. PR #150 owns central PostgreSQL/API installation and service lifecycle; its scope explicitly excludes the privileged O-46 DBA initializer from the normal installer package. PR #151 owns the Windows Bootstrap Runtime (Wizard, Named Pipe, Journal and TPM/CNG); it does not own the DBA Maintenance package.

There is therefore no existing PR that owns delivery of the signed Maintenance package. Keeping that work in #149 would blur database-source ownership, normal application installation and the separate local DBA trust boundary.

## 3. Ownership and package boundary after transfer

### PR #149 — database source

PR #149 continues to own:
- IdentityAccess Migration 0010 and the exact two fixed-signature O-46 PostgreSQL routines;
- the Npgsql routine adapter and database-side contracts;
- the fixed SQL source resources for Provision, Install, Activate, Verify, Reconcile, Revoke and VerifyRevocation;
- disposable PostgreSQL 18.6 proofs and source checksums.

PR #149 does **not** deliver a signed Maintenance executable, a release manifest, a detached production signature, a production trust anchor or production release-signing custody.

### Issue #154 — separate signed package

Issue #154 owns the standalone immutable package, canonical manifest, detached signature, independent trust-anchor verifier, fixed local-only operation interface, release provenance, Windows packaging and package-level acceptance tests. It consumes the exact reviewed SQL source resources from #149; it must not copy stale routines or modify the approved PostgreSQL principal/two-routine boundary.

### PR #150 — normal application installer

The signed DBA Maintenance package must not be embedded in the normal central PostgreSQL/API application installer. The application installer must not silently create O-46 principals, install routines, activate Executor, perform Owner claim or execute DBA Maintenance.

### PR #151 — Windows Bootstrap Runtime

The Wizard, Named Pipe and Setup Service remain the Setup channel only. They never receive the cluster-superuser credential and never perform role/schema/routine maintenance.

## 4. Issue #154 acceptance boundary

The separate deliverable must, at minimum:
- define a canonical typed manifest and exact allow-list of package files;
- bind every resource by SHA-256 and source/build provenance;
- verify a detached signature against a trust anchor provisioned independently of the bundle;
- reject unknown, invalid, expired or revoked signer; signature/hash mismatch; non-canonical manifest; downgrade; path traversal; duplicate or unexpected files; unsupported host/database/version; and catalog drift before any privileged session is opened;
- expose only the fixed local interactive operations approved by the O-46 contract, with no arbitrary SQL, shell, DSN, role/object names or caller-selected paths;
- run complete read-only catalog preflight and verify exact role, membership, ownership, schema, routine, PUBLIC/default ACL, object ACL, effective privilege and RLS postconditions;
- preserve the two-principal/two-routine limit, fail-closed behavior, separate activation and independent post-claim revocation;
- keep the PostgreSQL cluster-superuser credential out of package files, source, process arguments, environment variables, application configuration, logs and evidence;
- provide tamper, signer/revocation, downgrade, path, host, target, catalog-drift, secret-leak, Windows central-host and PostgreSQL 18 disposable tests;
- receive independent Security/Architecture review and exact-hash Product Owner acceptance.

The signer identity, certificate/trust-chain anchor, revocation/validity policy, independent trust-anchor installation mechanism and release-signing custody are not established by #149, #150 or #151. They must be explicitly resolved and approved before a production-signing claim is made. Private signing keys must not be committed, packaged, uploaded as CI artifacts or placed in the runtime installer. A self-signed developer/test certificate is not a production trust anchor.

## 5. Immediate safety control

Until Issue #154 delivers an accepted signed package:
- all O-46 SQL files in this repository are source/CI fixtures only;
- they must not be executed against a production or designated central database;
- the repository PowerShell source dispatcher is disabled with an unconditional fail-closed refusal;
- disposable CI continues to call the fixed SQL fixtures directly against explicitly marked PostgreSQL 18 test databases;
- successful disposable CI does not authorize a live Maintenance operation, production Provision/Install/Activate/Revoke, Owner claim, G1, release or Go-Live.

## 6. Merge and release interpretation

This transfer removes the signed package artifact from the implementation scope of PR #149; it does **not** mark PR #149 complete or merge-ready. PR #149 retains its exact-head CI, independent review, Product Owner acceptance and other existing merge gates.

Issue #154 remains a mandatory production/release prerequisite. No live Maintenance operation against a designated central or production database may occur before the signed package, independent trust-anchor verification, package-level tests and independent review are accepted.

**END — O-46 Maintenance Package Transfer Disposition v0.1**
