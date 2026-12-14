# O-46 — Implementation Status and Remaining Verification

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001 |
| Version / Snapshot date | 0.2 / 2026-12-08 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #149 |
| Branch | `slice/g-o46-database-20261205` |
| Code evidence SHA | `1e61d2d55704d8e8134e266a43baa28c9510e0b9` (documentation-only successor changes follow this evidence snapshot) |
| PR state at snapshot | OPEN / DRAFT / UNMERGED |
| Disposition | SOURCE CANDIDATE WITH PASSING DISPOSABLE POSTGRESQL PROOFS — NOT HARDWARE-VERIFIED, NOT PRODUCTION-READY, NOT RELEASE-AUTHORIZED |
| Supersedes | v0.1 as the current O-46 implementation/status snapshot; v0.1 remains historical evidence |

## 1. Executive status

O-46 has advanced beyond the earlier source-only snapshot. PR #149 now contains Migration 0010 source, the exact two fixed-signature PostgreSQL routines, the Npgsql routine adapter, database-side contracts and disposable PostgreSQL 18.6 integration proofs. The active-Challenge race for different SetupOperationIds under one InstallationId has been closed by serializing on the installation/purpose invariant and rejecting a conflicting live Challenge. A two-Executor concurrency test exercises that invariant.

The exact code-evidence SHA `1e61d2d55704d8e8134e266a43baa28c9510e0b9` passed its O-46 PostgreSQL 18.6 PR workflow (#776) and push workflow (#775), each with 7/7 integration tests. The proof includes the concurrent Challenge-operation conflict test, exact replay and failure paths, Verify, strict Executor revocation, and a live PowerShell test showing that the unsigned source dispatcher refuses execution before service inspection, credential prompting or database connection. O-20 database security, Windows Installer/API integration, Persons gates, CodeQL and Project Charter Owner Gate also passed on that exact SHA (see §6).

PR #149 remains **OPEN / DRAFT / UNMERGED**. The evidence is limited to disposable CI; it does not prove designated-host TPM hardware behavior, full Windows Wizard-to-PostgreSQL operation, production readiness, or release authorization. The subsequent documentation-only successor commit must run its own exact-head checks before any final acceptance.

## 2. Controlling decisions and documents

1. **Fingerprint v1 algorithm approval:** the Product Owner approved the algorithm and serialization on 2026-11-24 in [MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 — “Fingerprint v1 owner acceptance”](https://github.com/Md-gsm/MD-Gsm1/blob/main/docs/architecture/MDG-IDENTITYACCESS-MODULE-BASELINE-001_v1.2.md), lines 127–131. Approval is limited to the canonical envelope and serialization; it does not approve credential-hash custody, restart recovery, implementation acceptance or release.
2. **Current O-46 contract:** [MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001 v0.5](MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001_v0.5.md) reconciles the older v0.4 status with the accepted IdentityAccess policy while preserving the unresolved restart-safe hash-custody gate.
3. **Maintenance package transfer:** [MDG-SECURITY-O46-MAINTENANCE-PACKAGE-TRANSFER-DISPOSITION-001 v0.1](MDG-SECURITY-O46-MAINTENANCE-PACKAGE-TRANSFER-DISPOSITION-001_v0.1.md) formally transfers the separate signed package to [Issue #154](https://github.com/Md-gsm/MD-Gsm1/issues/154). This is a scope transfer, not a waiver.
4. The earlier [status snapshot v0.1](MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001_v0.1.md) is retained unchanged as historical evidence.

## 3. PR #149 — database source and disposable proof

PR #149 owns:
- IdentityAccess Migration 0010 source and the exact two fixed-signature O-46 PostgreSQL routines;
- the Npgsql routine adapter and database-side contracts;
- canonical request/claim fingerprint source implementation;
- fixed SQL source fixtures for Provision, Install, Activate, Verify, Reconcile, Revoke and VerifyRevocation;
- disposable PostgreSQL 18.6 integration tests, migration registry reconciliation and source checksums.

The Challenge race correction enforces one unrevoked/unconsumed Challenge per InstallationId and purpose. A different SetupOperationId cannot create a second active Challenge; the conflict is fail-closed. Expired Challenge replacement and exact replay remain distinct supported cases. The new concurrent test uses two independent Executors, then safely retires the disposable test Challenge before the strict post-test revocation proof.

The O-46 PR workflow reports 7/7 tests successful. CI applies the migration and fixed SQL only to explicitly disposable PostgreSQL databases; it does not apply them to the production or designated central database.

## 4. Signed Maintenance package — responsibility transferred, delivery open

The signed/versioned Maintenance executable, canonical manifest, detached signature, independently provisioned trust anchor, signer validity/revocation checks, source/build provenance, package tamper/downgrade/path tests, Windows packaging and package-level acceptance are **not delivered by PR #149**. These requirements belong to Issue #154.

PR #149 retains the database source/routines/adapter only. PR #150 remains the normal PostgreSQL/API installer and must not embed the DBA Maintenance package. PR #151 remains the Windows Bootstrap Runtime and must not become a DBA actor or receive the cluster-superuser credential.

The repository PowerShell source dispatcher is disabled with an unconditional fail-closed refusal. The exact-SHA workflow invokes it under PowerShell and proves refusal occurs before service inspection, credential prompt or database access. SQL files remain source/CI fixtures only.

## 5. Fingerprint v1 — algorithm accepted; durable hash custody unresolved

### 5.1 Accepted owner decision

The canonical v1 envelope is approved as a product/security policy. It is domain-separated and version-tagged; includes InstallationId, SetupOperationId and AccountId in RFC 4122/network-order UUID bytes; includes normalized username, validated display name, validated email and the exact final persisted versioned/salted password-hash output as strict UTF-8 length-prefixed fields; appends the 16-bit big-endian password-hash version; and produces a 32-byte SHA-256 digest. Raw password, Challenge bytes/digest, operator SID, private keys and transport secrets are excluded.

This is algorithm/serialization approval only. Shared golden vectors, .NET/PostgreSQL-facing parity, Unicode/length/overflow/parser edge cases, adversarial tests and independent implementation review remain required.

### 5.2 Unresolved and blocking: same-operation hash preservation

The current `PlatformPasswordHasher` uses ASP.NET Core Identity V3 PBKDF2 with a random salt generated on each call; the current hasher contract does not accept a caller-supplied salt. Re-hashing the same password after process restart therefore produces a different encoded hash and a different v1 fingerprint.

No durable credential-hash/salt custody or restart-reconciliation mechanism has been selected or accepted. The exact previously persisted hash and corresponding fingerprint must be securely retained or recovered for the same SetupOperationId; the system must not silently re-hash and replace them. Same-operation replay/recovery must fail closed if the exact prior state cannot be reconstructed. A new SetupOperationId is allowed only after authoritative read-only reconciliation proves that no immutable Owner binding or durable receipt committed and that the previous Challenge cannot later claim Owner authority.

This open item is not a request to approve Fingerprint v1 again. It is a separate architecture/security decision and implementation gate.

## 6. Exact-SHA CI evidence (code-evidence SHA)

All listed runs below completed successfully on `1e61d2d55704d8e8134e266a43baa28c9510e0b9` before the successor documentation-only changes:

| Workflow | Run | Result | Evidence |
|---|---:|---|---|
| O-46 PostgreSQL 18.6 PR integration | #776 | PASS — 7/7 | [Run #776](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081747917) |
| O-46 PostgreSQL 18.6 push proof | #775 | PASS — 7/7 | [Run #775](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081733255) |
| O-20 Database Security Gates | #95 | PASS | [Run #95](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081747838) |
| Windows Installer + API Service Integration | #6001 | PASS | [Run #6001](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081747695) |
| Persons Module Gates | #4871 | PASS | [Run #4871](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081747774) |
| CodeQL | #4499 | PASS | [Run #4499](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48081747706) |
| Project Charter Owner Gate | #4692 | PASS | [Run #4692](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48082167628) |

These are exact-head results for the code-evidence SHA above. They are not represented as checks on a later documentation commit; the latest PR head must pass its own required checks.

## 7. Remaining acceptance gates

1. Select, threat-review, implement and test the durable same-operation password-hash/fingerprint custody and restart/unknown-commit reconciliation strategy.
2. Complete shared Fingerprint v1 golden vectors and adversarial serialization tests, then verify the .NET implementation against the accepted contract.
3. Complete cross-ServiceInstanceId Journal recovery under the accepted isolation rule, including actual service termination/restart and network-level ambiguous COMMIT fault injection.
4. Prove CNG key rights, TPM 2.0 NV identity/attributes/authorization custody, protected-file lifecycle, crash/power-loss and restore behavior on the designated Windows Server/TPM hardware.
5. Deliver and independently verify the signed Maintenance package under Issue #154; do not use the unsigned repository source dispatcher against any production or designated central database.
6. Obtain independent Security/Architecture review on the final exact source SHA and record Product Owner acceptance of PR #149 only after its implementation scope and merge gates are complete.

## 8. Non-authorization and production boundary

No production Migration 0010, maintenance SQL, role/membership/grant/credential creation, production secret or trust-anchor provisioning, Executor activation, Named Pipe/Wizard activation, Owner claim, G1, production release or Go-Live is authorized by these source proofs. No production database was contacted or changed; no production credential, private signing key, CNG key or TPM NV index was provisioned. The signed package and all live operations remain independently gated.

**Disposition:** the database-source race fix and exact-head disposable PostgreSQL proof are complete on the code-evidence SHA; signed package responsibility has been transferred; Fingerprint v1 is owner-approved at algorithm level; durable hash custody/restart recovery, hardware proof, signed package delivery, independent review and final acceptance remain open.

**END — O-46 Implementation Status Addendum v0.2**
