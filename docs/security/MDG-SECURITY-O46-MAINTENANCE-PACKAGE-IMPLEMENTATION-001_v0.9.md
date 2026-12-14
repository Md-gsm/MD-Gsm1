# O-46 — Standalone Signed Maintenance Package Implementation

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-MAINTENANCE-PACKAGE-IMPLEMENTATION-001 |
| Version / Snapshot date | 0.9 / 2026-12-08 |
| Status | **OWNER-APPROVED TRUST MODEL; VERIFIER / PACKAGER / PROVISIONING IMPLEMENTED AND CI-PROVEN — PRODUCTION PACKAGE NOT YET SIGNED OR RELEASE-ACCEPTED** |
| Parent contract | MDG-SECURITY-O46-BOOTSTRAP-PROVISIONING-PACKAGE-CONTRACT-001 v0.5 |
| Delivery tracker | [Issue #154](https://github.com/Md-gsm/MD-Gsm1/issues/154) |
| Code branch | `feature/o46-signed-maintenance-issue154` |
| Exact implementation-proof SHA | `db6291adbdc89a072c6066648328a72a64f8006b` |
| Prior implementation records | v0.1 through v0.8 remain preserved as earlier implementation snapshots |
| Owner decision | Accepted in Issue #154 comment 7522957833 (2026-12-08) |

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

## 4. Independent trust policy — Product Owner approved on 2026-12-08

The Product Owner approved this independent trust and key-custody model in GitHub Issue #154 on 2026-12-08. The implementation uses the following Windows machine policy at:

`HKLM\SOFTWARE\MD-Gsm\O46Maintenance\Trust`

| Value | Registry type | Meaning |
|---|---|---|
| `TrustPolicyVersion` | REG_SZ | Must be exactly `1` |
| `PackageId` | REG_SZ | Must be exactly `MDGSM.O46.MAINTENANCE` |
| `MinimumPackageVersion` | REG_SZ | Externally controlled anti-downgrade floor |
| `RootCertificateSha256` | REG_SZ | SHA-256 of DER bytes of the independently provisioned CA root |
| `AllowedSignerSha256` | REG_MULTI_SZ | One or more independently approved leaf signer certificate SHA-256 pins |
| `ReleaseSignerSid` | REG_SZ, release-host only | Optional exact dedicated release signer Windows SID; grants ReadKey only on the release host. Omit/clear on the target server. |

The corresponding CA root must be installed separately in `LocalMachine\Root`. It is not loaded from the package archive, the application install directory, a caller-supplied path, or a Setup Wizard payload. The verifier pins exactly one root by SHA-256 before building the signer chain.

This registry/store model and its operating rules are **Product Owner-approved**. The root is provisioned out-of-band through controlled server-image provisioning or Group Policy; the machine policy is ACL-protected so exactly LOCAL SYSTEM and BUILTIN Administrators receive FullControl. The Maintenance host checks this exact ACL on every trust-policy load and fails closed on inheritance, extra principals, Deny entries, duplicate rules or non-exact rights. The `TrustPolicyVersion=1` value is mandatory. Root pin rotation requires an explicit `-ReplaceRootPin`; signer rotation is additive by default and replacement requires the explicit `-ReplaceSignerAllowList`; the minimum package version cannot be lowered by the provisioning utility. The root SHA-256 and signer SHA-256 values are independently verified before provisioning. No trust root or signer certificate is committed or bundled by this repository.

## 5. Release signing, provenance and key custody

The separate Packager is invoked only on an approved Windows release host. The Owner-approved signer model requires a non-CA Code Signing leaf with DigitalSignature key usage and Code Signing EKU; an RSA 3072+ private key backed by Windows CNG or a CNG-compatible HSM/KSP; `ExportPolicy=None`; and a protected key DACL limited to LOCAL SYSTEM and the exact approved release-signing identity. Its root and leaf pins are provisioned independently on both release host and designated server. The Packager:
- builds the fixed self-contained win-x64 host;
- checks the published directory against the exact allow-list;
- requires a clean source checkout and verifies the requested commit SHA directly against Git;
- requires a successful GitHub Actions run named `O-46 Signed Maintenance Package Proof` from the exact same source SHA, retrieved through GitHub CLI;
- reads the selected certificate by thumbprint from `LocalMachine\My`;
- requires a code-signing leaf certificate with DigitalSignature key usage, Code Signing EKU and a valid chain;
- requires the signer private key to be a persistent machine CNG RSA key of at least 3072 bits with `ExportPolicy=None`;
- reads the persisted key Security Descriptor via `NCryptGetProperty` and requires Owner = current release identity and a protected DACL with exactly two non-inherited Allow ACEs: GenericAll for LOCAL SYSTEM and that exact signer SID; extra/deny/inherited ACEs, alternate owners, excess rights or KSPs that do not expose the descriptor fail closed;
- signs the canonical manifest as detached CMS/SHA-256 without exporting the private key;
- creates the immutable ZIP with the exact signed manifest and payload resources;
- re-opens the completed archive and runs the same independent-root, signature, revocation, downgrade, exact-content and installed-file verifier against the final package before returning success.

The PowerShell release entry point is `scripts/maintenance/Build-O46MaintenancePackage.ps1`. It requires PowerShell 7 and GitHub CLI, verifies the exact Actions run and source SHA, rejects dirty or untracked source files, and requires the output directory to be outside the source repository. The Packager repeats the source/provenance checks; invoking the Packager directly cannot bypass them.

The approved provisioning workflow is implemented by four separate scripts outside the Maintenance payload:
- `New-O46MaintenanceSignerRequest.ps1` uses `certreq -new -machine` to generate a PKCS#10 request and a non-exportable machine CNG key (`Exportable=FALSE`, RSA 3072+). It requires the exact `SignerIdentitySid`, and the current Windows identity must equal that SID; being an Administrator under a different SID is insufficient. The INF `SecurityDescriptor` sets the owner to that SID and a protected DACL with GenericAll only for that SID and LOCAL SYSTEM. Everyone, Authenticated Users, BUILTIN Users and Administrators are rejected as signer identities. The dedicated signer identity must have an elevated Administrator token only for the CSR/key-creation step. The CSR is submitted to the selected approved organizational/private CA; the key remains on the release host/HSM.
- `Install-O46MaintenanceTrust.ps1` accepts public root/leaf/intermediate certificates only, requires independently supplied SHA-256 fingerprints, validates the root CA and signer Code Signing/DigitalSignature properties, verifies the signer chain using online revocation, installs only the public root into LocalMachine Trusted Root, creates the policy key, applies and verifies the exact writer ACL plus optional signer reader ACL, and only afterwards writes the versioned registry policy values. Pass `-ReleaseSignerIdentitySid <SID>` on the release host to add the `ReleaseSignerSid` REG_SZ value and a third ReadKey-only ACE; omit that parameter or use `-ClearReleaseSignerIdentity` on the designated target server so it keeps only the two FullControl writer ACEs. The script re-reads the persisted ACL and verifies every ACE. Validated public intermediate CA certificates are also installed into `LocalMachine\CA` (not into the trust-anchor store) so the Release Host can construct the complete chain without downloading certificates. It refuses root replacement without `-ReplaceRootPin`, never decreases the minimum package version, and is additive for signer pins unless `-ReplaceSignerAllowList` is explicitly supplied.
- `Import-O46MaintenanceSignerCertificate.ps1` accepts the CA-issued public leaf on the same host that created the CSR, invokes `certreq -accept -machine`, then proves the matching private key is CNG RSA 3072+ and non-exportable. It requires `SignerIdentitySid` and enforces that the current Windows identity is that exact SID; it also requires an elevated token for the LocalMachine certificate-store step. No other Administrator identity can accept the certificate against the restricted key. After provisioning, remove temporary administrative membership; normal package signing runs as the dedicated signer identity without granting it broad administrative rights. The release host must be provisioned with `ReleaseSignerSid` so this account can read (but not write) the independent trust policy after elevation is removed. It never accepts a PFX or imports private-key bytes.
- `Test-O46MaintenanceTrust.ps1` independently checks policy version/types, exact root pin, certificate properties, exact two- or three-principal registry ACL, and optionally the local non-exportable signer key (`-RequireSigningKey -SignerCertificateSha256`). It rejects all built-in broad/service SIDs and permits only ReadKey for the exact `ReleaseSignerSid`; it checks CNG RSA 3072+ and `ExportPolicy=None`; the Packager performs the additional authoritative owner/DACL check immediately before signing. On the target server it runs without `-RequireSigningKey` and without `ReleaseSignerSid`; the target server never receives the signing private key.

The sequence is: resolve and record the approved release identity SID; temporarily grant that exact dedicated identity the required elevated machine-administration token; generate the CSR on the release host while logged on as that exact signer SID, so the creator can use the newly restricted CNG key; have the approved CA issue the leaf; provision the public root, intermediate(s) and signer pin independently on both release host and target; accept the issued public certificate onto the existing CNG key while still operating as the exact release identity with the required elevated token; run `Test-O46MaintenanceTrust.ps1` in signing-host mode and target-verifier mode; remove temporary administrative membership; then invoke the release builder as the dedicated signer identity from a clean, exact-SHA checkout with successful exact-SHA GitHub Actions provenance.

Before creating a package signature, the Packager calls `CngKeySecurity`, which reads the persisted CNG `Security Descr` property using `NCryptGetProperty` with DACL and Owner information. It requires the owner SID to equal the current release identity and requires a protected DACL with exactly two non-inherited Allow ACEs: GenericAll for LOCAL SYSTEM and that exact signer SID. Deny ACEs, extra principals, additional rights, an alternate owner, an unprotected DACL, an unreadable descriptor, or a KSP that does not expose the descriptor all fail closed. The Packager also requires a persistent machine CNG key, RSA 3072+, and `ExportPolicy=None`. There is no fallback to a broader ACL, an exportable key or a non-CNG provider.

The release builder parameter `-SignerStoreThumbprintSha1` is the 40-character Windows certificate-store SHA-1 thumbprint used only to locate the certificate in `LocalMachine\My`; the trust scripts and `Test-O46MaintenanceTrust.ps1 -SignerCertificateSha256` use the independent SHA-256 certificate pin. Neither value is a private key or key-export format. The private key remains in the Windows CNG provider. The Packager is not configured with any production thumbprint in source, environment files, repository secrets or CI. The CI workflow only builds code, creates ephemeral certificates inside its disposable test process and uploads TRX test results; it never receives or outputs a production signing key or signed package artifact.

The governance model for the signer, key custody, registry ACL, root rotation, signer-pin rotation, revocation and anti-downgrade was explicitly approved by the Product Owner in Issue #154 comment 7522957833. What remains is the external operational provisioning: the concrete approved CA/root and issued leaf certificates, their independently verified SHA-256 fingerprints, the dedicated release-signing account SID, the actual CNG-compatible KSP/HSM instance and the release-host/target-host certificate-store installation. None of these actual PKI/private-key assets is invented, generated in CI or stored in this repository. The certificate issuance and acceptance scripts create/use the private key only on the approved release host.

## 6. Fixed execution boundary

The host only accepts the eight fixed operations:

`Preflight`, `Provision`, `Install`, `Activate`, `Verify`, `Reconcile`, `Revoke`, `VerifyRevocation`.

Mutating actions require the existing `MDGsmApi` service to be stopped and an exact interactive confirmation phrase for the named operation. The utility locates only the fixed PostgreSQL 18 client at `Program Files\PostgreSQL\18\bin\psql.exe`, verifies its version without opening a DB connection and then targets only `127.0.0.1:5432/mdgsm` as `postgres`. It uses `-X`, `ON_ERROR_STOP=1`, fixed SQL paths and the interactive psql password prompt. All inherited `PG*` environment variables are removed from the child process. The password is not placed in process arguments, environment variables, configuration, logs or package evidence.

Every SQL operation retains its own database-side session/target/version/catalog checks, including the PostgreSQL cluster-superuser identity check. The package does not create a third principal or a third routine and does not change the existing two-principal/two-routine contract.

## 7. Exact-head disposable verification

The Windows package workflow completed successfully on exact implementation-proof SHA `db6291adbdc89a072c6066648328a72a64f8006b`:

| Gate | Exact-head evidence | Result |
|---|---|---|
| Five PowerShell trust/release administration script parses | run #184 | PASS |
| Provisioning-order assertion (protected exact ACL applied/verified before Root/Signer pin writes) | run #184 | PASS |
| CMS, signature, trust, tamper, path, downgrade, manifest, installed mirror, registry ACL, RSA strength and CNG-key-DACL tests | run #184 — 51 tests | PASS (51/51) |
| Exact release-signer ReadKey ACL tests (allow only the bound SID; reject FullControl, other SID, unbound SID and built-in/service SIDs) | run #184, included in 51 tests | PASS |
| Packager build | run #184 | PASS — 0 warnings, 0 errors |
| Self-contained x64 release Packager publish | run #184 | PASS — EXE verified |
| x64 self-contained Windows Maintenance host publish | run #184 | PASS |
| Published host file-set assertion | run #184 | PASS — exactly the executable and nine fixed SQL resources |

[O-46 Signed Maintenance Package Proof — run #184](https://github.com/Md-gsm/MD-Gsm1/actions/runs/48119190576)

The O-46 PostgreSQL 18.6 integration proof (#848), Project Charter Owner Gate (#4768), CodeQL (#4566) and Windows Installer + API Service Integration (#6085) are all PASS on the exact branch SHA `0ffd8d07377ecf15e47426917a7d73b6549adb35`. Persons Module Gates (#4938) has all jobs PASS except `persons-postgres-windows-migrations`, which remains in progress at this snapshot; it is not represented as a completed gate.

The disposable tests generate an ephemeral root and leaf code-signing certificate inside the test process and cover:
- valid detached CMS package acceptance against an independent custom root and signer pin;
- payload tamper and installed executable mismatch;
- unexpected archive entry, case-colliding duplicate, unexpected installed file and unexpected empty directory;
- detached signature tampering and non-canonical manifest;
- unknown signer pin, wrong root and expired signer;
- package downgrade below the external version floor;
- absolute/traversal/backslash/double-separator/reserved Windows paths;
- null manifest collections and malformed required fields;
- missing online revocation evidence fails closed;
- RSA 2048 signer certificates are rejected even with a valid CMS signature and trust chain;
- CNG key descriptors accept only the exact SYSTEM + release-identity DACL and reject extra principals, Administrators, deny ACEs, inherited DACLs, non-FullControl rights and a wrong owner.

These certificates are for disposable CI only; they are not production trust anchors or production signers. Passing unit tests do not constitute release signing, actual production trust provisioning, full designated-host installer evidence or Product Owner acceptance.

## 8. Remaining operational release gates — trust model already Owner-approved

1. Obtain the actual public Root/CA, intermediate certificate(s) and issued Code Signing leaf from the selected approved organizational/private CA. Independently validate and record DER SHA-256 fingerprints; these public certificates are external PKI inputs, not generated by CI or fabricated by the repository.
2. Confirm the dedicated release-signing Windows account/service SID and the approved CNG-compatible KSP/HSM instance. Generate the CSR on the release host with New-O46MaintenanceSignerRequest.ps1 and the approved SID; submit it to the approved CA; install public trust inputs independently on release host and target; accept the public leaf on the same release host; then run Test-O46MaintenanceTrust.ps1 in signing-host mode with the SHA-256 pin.
3. Ensure the exact approved release identity is the owner of the persisted CNG key and that Packager can read the key descriptor. The Packager itself re-verifies the owner and protected SYSTEM+signer DACL immediately before signing; broader ACLs and KSPs that cannot expose the descriptor are rejected.
4. Build and verify a production package from a reviewed exact source SHA and successful GitHub Actions provenance; publish the canonical manifest, archive SHA-256, signer/root fingerprints, revocation result, build URL/commit and release notes as immutable evidence. No private key or PFX is copied to the build output.
5. On the designated Windows Server + PostgreSQL 18 host, provision only the public root, intermediate(s), signer pin and anti-downgrade policy; run verifier-mode trust checks without installing the signer private key. Prove missing/unknown/expired/revoked signer, revoked intermediate, altered root, downgrade and unavailable revocation fail before any privileged PostgreSQL session or password prompt. Then execute full read-only preflight and all operation/postcondition/no-secret-leak tests in a controlled disposable environment.
6. Complete independent Security/Architecture review and exact-hash Product Owner acceptance for Issue #154. The trust/key-custody model is already accepted; the concrete CA certificate inputs, signing SID and designated KSP/HSM/host provisioning remain to be executed and evidenced.

Until these operational gates are satisfied, **no production-signed package is delivered**, the unsigned source dispatcher remains disabled, repository SQL remains CI/source-only, and no live or designated central database maintenance operation is authorized.

**END — O-46 Maintenance Package Implementation v0.9**
