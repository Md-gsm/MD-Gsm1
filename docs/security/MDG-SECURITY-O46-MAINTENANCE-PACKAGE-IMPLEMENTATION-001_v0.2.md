# O-46 — Standalone Signed Maintenance Package Implementation

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-MAINTENANCE-PACKAGE-IMPLEMENTATION-001 |
| Version / Snapshot date | 0.2 / 2026-12-08 |
| Status | **VERIFIER / PACKAGER IMPLEMENTED AND CI-PROVEN — PRODUCTION PACKAGE NOT SIGNED OR RELEASE-ACCEPTED** |
| Parent contract | MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001 v0.5 |
| Delivery tracker | [Issue #154](https://github.com/Md-gsm/MD-Gsm1/issues/154) |
| Code branch | `feature/o46-signed-maintenance-issue154` |
| Exact code-evidence SHA | `79e98460fef2cbc443049cd90524e77930a353d2` |
| Prior implementation record | v0.1 remains preserved as the earlier technical proposal snapshot |

## 1. Purpose and strict separation

This implementation is the standalone local DBA Maintenance utility required by the O-46 package contract. It is not part of the central PostgreSQL/API application installer, Setup Wizard, Setup Service, API, Desktop client, DbMigrator or the Windows Bootstrap Runtime.

- PR #149 remains the source owner for Migration 0010, the two fixed database routines, Npgsql adapter and SQL source fixtures.
- PR #150 remains the ordinary PostgreSQL/API installer and must not embed this privileged DBA package.
- PR #151 remains the Bootstrap Runtime; it never becomes a DBA actor and never receives the cluster-superuser credential.
- The standalone package is delivered and accepted separately under Issue #154.

No source SQL or PowerShell dispatcher in the repository becomes trusted merely because this implementation exists. The existing unsigned source dispatcher remains disabled and repository SQL remains source/CI fixture material.

## 2. Package layout and canonical manifest

The package archive is named `O46-Maintenance.package.zip`. It contains exactly:
- `manifest.json`: canonical UTF-8 JSON, fixed property order, no BOM, no unknown properties, no trailing commas or alternative whitespace serialization;
- `manifest.p7s`: one detached CMS signature over the exact manifest bytes;
- `O46Maintenance.exe`: the self-contained x64 Windows host;
- the nine fixed SQL resources listed below.

The manifest binds package ID/version, UTC creation time, source Git commit, HTTPS build-provenance URI, architecture, approved Windows Server build list, PostgreSQL server/client major version, contract version, fixed operation allow-list, fixed catalog postconditions, compatibility matrix, release notes, and every payload file's exact relative path, byte length and lowercase SHA-256.

The file allow-list is fixed in source and rejects any missing, extra, duplicate, case-colliding or unrecognized file:

1. `O46Maintenance.exe`
2. `sql/o46-maintenance-preflight.sql`
3. `sql/o46-provision.sql`
4. `sql/o46-install-routines.sql`
5. `sql/o46-fixed-routines.sql`
6. `sql/o46-activate-executor.sql`
7. `sql/o46-verify-deployment.sql`
8. `sql/o46-reconcile-operation.sql`
9. `sql/o46-revoke-executor.sql`
10. `sql/o46-verify-revocation.sql`

The `o46-fixed-routines.sql` dependency is mandatory: `o46-install-routines.sql` imports it through psql's relative include directive. Both resources are separately hashed and are in the signed allow-list.

The manifest enforces bounded archive/entry sizes and rejects path traversal, absolute paths, backslash aliases, reserved Windows device names, reparse points, symbolic links, duplicate paths and non-canonical encodings. The exact installed file set under Program Files is checked against the archive and signed hashes, including the running EXE and every SQL resource. Extra files and even unexpected empty directories are rejected.

## 3. Verification order before any privileged database session

The Maintenance host accepts exactly one fixed operation name. It has no caller-selected path, archive, DSN, host, port, database, role, SQL, shell command or password parameter.

Before inspecting the API service for mutating operations, prompting for the cluster-superuser password, starting psql or opening any database connection, it:
1. Requires an interactive x64 Windows Server process and the fixed `Program Files\MD-Gsm\Maintenance` location; reparse points in the install path are rejected.
2. Loads trust policy from the independently provisioned machine configuration; missing or malformed policy fails closed.
3. Finds the pinned root certificate in LocalMachine Trusted Root, verifies its CA/key-signing properties and uses it as a CustomRootTrust anchor.
4. Verifies the exact detached CMS signature over the canonical manifest with SHA-256, one signer, an allowed signature algorithm, Code Signing EKU, DigitalSignature key usage, signer validity interval, certificate chain, online revocation and an independently provisioned signer SHA-256 pin.
5. Applies an externally provisioned minimum package version to prevent downgrade.
6. Verifies the exact ZIP entry set, every file size and SHA-256, and the installed EXE/SQL mirror.
7. Checks the fixed Windows Server edition/build allow-list and fixed PostgreSQL 18 client version.
8. Only after these checks may the selected fixed operation run.

The production verifier uses online revocation and fails closed if chain/revocation evaluation cannot succeed. No command-line switch, environment variable or package field can turn revocation off or replace the independent root. An absent CRL/OCSP result is not treated as "not revoked".

## 4. Independent trust policy — implementation candidate, not owner-approved

The current verifier expects the following independent Windows machine policy at:

`HKLM\SOFTWARE\MD-Gsm\O46Maintenance\Trust`

| Value | Registry type | Meaning |
|---|---|---|
| `PackageId` | REG_SZ | Must be exactly `MDGSM.O46.MAINTENANCE` |
| `MinimumPackageVersion` | REG_SZ | Externally controlled anti-downgrade floor |
| `RootCertificateSha256` | REG_SZ | SHA-256 of DER bytes of the independently provisioned CA root |
| `AllowedSignerSha256` | REG_MULTI_SZ | One or more independently approved leaf signer certificate SHA-256 pins |

The corresponding CA root must be installed separately in `LocalMachine\Root`. It is not loaded from the package archive, the application install directory, a caller-supplied path, or a Setup Wizard payload. The verifier pins exactly one root by SHA-256 before building the signer chain.

This registry/store model is the implementation's current technical candidate; it is **not** itself a Product Owner-approved trust deployment decision. Before a production release, the owner and independent Security/Architecture reviewer must accept the out-of-band provisioning channel (for example, controlled server-image provisioning or Group Policy), ACL/custody of the machine policy, root rotation/replacement rules, signer allow-list update procedure, revocation behavior during network outage, and anti-downgrade update procedure. No trust root or signer certificate is committed or bundled by this repository.

## 5. Release signing, provenance and key custody

The separate Packager is invoked only on an approved Windows release host. It:
- builds the fixed self-contained win-x64 host;
- checks the published directory against the exact allow-list;
- requires a clean source checkout and verifies the requested commit SHA directly against Git;
- requires a successful GitHub Actions run named `O-46 Signed Maintenance Package Proof` from the exact same source SHA, retrieved through GitHub CLI;
- reads the selected certificate by thumbprint from `LocalMachine\My`;
- requires a code-signing leaf certificate with DigitalSignature key usage, Code Signing EKU and a valid chain;
- requires the signer private key to be a CNG RSA key of at least 3072 bits with `ExportPolicy=None`;
- signs the canonical manifest as detached CMS/SHA-256 without exporting the private key;
- creates the immutable ZIP with the exact signed manifest and payload resources;
- re-opens the completed archive and runs the same independent-root, signature, revocation, downgrade, exact-content and installed-file verifier against the final package before returning success.

The PowerShell release entry point is `scripts/maintenance/Build-O46MaintenancePackage.ps1`. It requires PowerShell 7 and GitHub CLI, verifies the exact Actions run and source SHA, rejects dirty or untracked source files, and requires the output directory to be outside the source repository. The Packager repeats the source/provenance checks; invoking the Packager directly cannot bypass them.

The command receives the public certificate thumbprint, not the private key or private-key bytes. The private key remains in the Windows CNG provider. The Packager is not configured with any production thumbprint in source, environment files, repository secrets or CI. The CI workflow only builds code, creates ephemeral certificates inside its disposable test process and uploads TRX test results; it never receives or outputs a production signing key or signed package artifact.

The signer certificate, issuing CA, cryptographic provider/HSM, key administrators, signing ceremony, approval/audit workflow, key backup/recovery and rotation/revocation custody are not selected here. The candidate CNG policy must not be interpreted as owner approval of a particular CA, signer, HSM or key ceremony.

## 6. Fixed execution boundary

The host only accepts the eight fixed operations:

`Preflight`, `Provision`, `Install`, `Activate`, `Verify`, `Reconcile`, `Revoke`, `VerifyRevocation`.

Mutating actions require the existing `MDGsmApi` service to be stopped and an exact interactive confirmation phrase for the named operation. The utility locates only the fixed PostgreSQL 18 client at `Program Files\PostgreSQL\18\bin\psql.exe`, verifies its version without opening a DB connection and then targets only `127.0.0.1:5432/mdgsm` as `postgres`. It uses `-X`, `ON_ERROR_STOP=1`, fixed SQL paths and the interactive psql password prompt. All inherited `PG*` environment variables are removed from the child process. The password is not placed in process arguments, environment variables, configuration, logs or package evidence.

Every SQL operation retains its own database-side session/target/version/catalog checks, including the PostgreSQL cluster-superuser identity check. The package does not create a third principal or a third routine and does not change the existing two-principal/two-routine contract.

## 7. Exact-head disposable verification

The Windows package workflow completed successfully on code-evidence SHA `79e98460fef2cbc443049cd90524e77930a353d2`:

| Gate | Exact-head evidence | Result |
|---|---|---|
| PowerShell Release script parse | run #49 | PASS |
| CMS, signature, trust, tamper, path, downgrade, manifest and installed mirror tests | run #49 — 23 tests | PASS (23/23) |
| Packager build | run #49 | PASS — 0 warnings, 0 errors |
| x64 self-contained Windows host publish | run #49 | PASS |
| Published host file-set assertion | run #49 | PASS — exactly the executable and nine fixed SQL resources |

[O-46 Signed Maintenance Package Proof — run #49](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48097468588)

The disposable tests generate an ephemeral root and leaf code-signing certificate inside the test process and cover:
- valid detached CMS package acceptance against an independent custom root and signer pin;
- payload tamper and installed executable mismatch;
- unexpected archive entry, case-colliding duplicate, unexpected installed file and unexpected empty directory;
- detached signature tampering and non-canonical manifest;
- unknown signer pin, wrong root and expired signer;
- package downgrade below the external version floor;
- absolute/traversal/backslash/double-separator/reserved Windows paths;
- null manifest collections and malformed required fields;
- missing online revocation evidence fails closed.

These certificates are for disposable CI only; they are not production trust anchors or production signers. Passing unit tests do not constitute release signing, actual production trust provisioning, full designated-host installer evidence or Product Owner acceptance.

## 8. Outstanding gates — no production release claim

1. **Owner decision required:** approve or replace the proposed out-of-band trust-anchor and registry policy provisioning mechanism, root rotation, revocation outage behavior, minimum-version update process and administrator ACL.
2. **Owner decision required:** explicitly select/approve the production signer certificate, issuing root, CNG/HSM provider, private-key custody and signing ceremony. The current code requires a LocalMachine CNG RSA 3072+ non-exportable key, but it does not select or create that key.
3. Build and verify a release package from a reviewed exact source SHA and independently verifiable build provenance; publish the manifest, archive hash, signer/root fingerprints, revocation result, build URL/commit and release notes as immutable evidence.
4. Install the root/policy independently on the designated central server; prove unknown/missing/expired/revoked signer, revoked intermediate, modified root, downgrade and offline revocation all fail before the first privileged PostgreSQL session or password prompt.
5. Verify the signed package on supported Windows Server builds against PostgreSQL 18, including complete read-only catalog preflight and all operation/postcondition and no-secret-leak cases.
6. Complete independent Security/Architecture review and exact-hash Product Owner acceptance for Issue #154.

Until every gate is accepted, **no production-signed package is delivered**, the unsigned source dispatcher remains disabled, repository SQL remains CI/source-only, and no live or designated central database maintenance operation is authorized.

**END — O-46 Maintenance Package Implementation v0.2**
