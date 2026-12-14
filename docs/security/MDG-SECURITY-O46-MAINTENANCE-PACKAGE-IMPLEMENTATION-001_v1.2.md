# MD-Gsm Security — O-46 Signed Maintenance Package — Implementation v1.2

**Status:** Source implementation and disposable Host E2E evidence recorded under PR #155. This document does not assert that a production CA, production signing key, production-signed package, or production Maintenance deployment has been completed.

**Date:** 2026-12-14  
**Supersedes for current implementation status:** v1.1  
**Scope:** Standalone, locally invoked O-46 Maintenance package, verifier, release Packager, and fixed Windows Host.

## 1. Product installation boundary

The Host consumes the PostgreSQL installation already provisioned by the MD-Gsm Central Server Setup. It does not install, discover, or adopt an unrelated PostgreSQL instance.

The fixed product contract is:

- PostgreSQL binaries: \`%ProgramFiles%\\MD-Gsm-PostgreSQL\\18\`
- PostgreSQL data: \`%ProgramData%\\MD-Gsm\\PostgreSQL\\18\\data\`
- Windows service: \`MDGsmPostgreSQL18\`
- Protected installer state: \`%ProgramData%\\MD-Gsm\\Provisioning\\PostgreSQL\\cluster-state.json\`
- DPAPI-protected cluster credential: \`%ProgramData%\\MD-Gsm\\Provisioning\\PostgreSQL\\cluster-admin.dpapi\`
- Database: \`mdgsm\`
- Cluster-superuser identity used by the fixed DBA operations: \`postgres\`
- Managed PostgreSQL version: \`18.7\`

The Host validates that the installation state is complete and ready, the database name/runtime identity/version/port are within the product contract, the immutable PostgreSQL system identifier is present, and the installation identifier is a UUIDv7. It requires the current elevated local administrator SID to match the original \`ProvisioningAdminSid\` recorded by Central Setup.

The Host verifies that the product PostgreSQL service is running under the recorded LocalService identity and that its registered executable/data paths correspond to the fixed product installation. It uses the managed client at \`%ProgramFiles%\\MD-Gsm-PostgreSQL\\18\\bin\\psql.exe\`, verifies its exact 18.7 version, and uses the installer-recorded port only within the product-owned 5432–5500 range. Before running any operation SQL, it connects only to loopback and compares the live server version and immutable PostgreSQL system identifier with the protected installation state.

## 2. Protected installer ACL and DPAPI boundary

The installer protects the PostgreSQL state directory, \`cluster-state.json\`, and \`cluster-admin.dpapi\` with inheritance disabled. Each resource is owned by the original Setup administrator and has exactly two explicit Allow principals: that administrator and LocalSystem, both FullControl. The Host independently verifies the owner SID, protected ACL, absence of inherited/extra/duplicate ACEs, exact FullControl rights, and the appropriate file-versus-directory inheritance flags for all three resources.

This check occurs after the Host verifies the executing administrator matches \`ProvisioningAdminSid\`, but before it reads and unprotects the DPAPI credential. LocalMachine DPAPI is machine-scoped; the exact file ACL is part of the secret confidentiality boundary. Any extra principal, inherited rule, missing ACE, unexpected owner, Deny rule, or rights mismatch fails closed.

The ACL proof has four Windows tests: exact directory ACL accepted; exact credential-file ACL accepted; additional Everyone Read rejected; unexpected owner SID rejected.

## 3. Credential handling

The Host does not accept a connection string, host, port, database, role, executable path, SQL path, or password from command-line arguments.

After signature/package verification, local installation-state validation, original administrator identity validation, and exact provisioning ACL attestation, the Host reads the existing \`cluster-admin.dpapi\` file and unprotects it with Windows DPAPI LocalMachine scope. The credential is not prompted from the operator, written to command-line arguments, or emitted in logs. The plaintext byte buffers are cleared after unprotection. \`PGPASSWORD\` is scoped to the child \`psql\` process environment; raw PostgreSQL diagnostics are discarded.

The Host does not create, rotate, or copy a second database credential. It uses only the existing installation credential and fails closed if the protected state, DPAPI unprotection, original administrator identity, provisioning ACL, service, version, database identity, or cluster identifier does not validate.

## 4. Fixed operations and service gates

The only accepted command-line form remains one exact operation name:

\`Preflight\`, \`Provision\`, \`Install\`, \`Activate\`, \`Verify\`, \`Reconcile\`, \`Revoke\`, or \`VerifyRevocation\`.

Each operation selects its SQL resource from the signed package's fixed allow-list. The caller cannot supply a different SQL file.

The Host requires the \`MDGsmApi\` service to be stopped and an exact typed local confirmation before the mutating operations \`Provision\`, \`Install\`, \`Activate\`, and \`Revoke\`. \`Preflight\`, \`Verify\`, \`Reconcile\`, and \`VerifyRevocation\` are read-only paths and do not demand a mutation confirmation. SQL remains responsible for enforcing its operation-specific database preconditions and postconditions.

## 5. Windows compatibility and package bounds

The signed package manifest uses generic Windows build fields rather than a Windows Server-only contract. The initial allow-list is:

- Windows 10 x64 build 19045
- Windows Server 2022 build 20348
- Windows 11 x64 builds 22000, 22621, 22631, 26100 and 26200

The Host remains x64 and interactive because it is a local privileged DBA utility. It is not limited to Windows Server. The package still requires the product-managed PostgreSQL 18.7 service on the same host; this is not a remote DBA client.

Manifest contract version is 0.6. A package that declares an unapproved Windows build or an incompatible manifest contract is rejected. The self-contained Host EXE has a 128 MiB signed file-size ceiling; each SQL/resource entry remains limited to 64 MiB and the package aggregate uncompressed size is limited to 192 MiB.

## 6. Package authenticity and Central Setup

The previously accepted independent PKI model remains in force for this PR: public Root/intermediate trust, signer SHA-256 pins, protected machine trust policy, online revocation checking that fails closed, and an independently controlled anti-downgrade floor.

This does not create a second customer installation workflow. As recorded in the Product Owner decision on Issue #154, the one Central Server Setup is responsible for internally provisioning and verifying public trust material idempotently when the real production PKI/release inputs are available. The customer is not asked to run a separate trust installer or import certificates manually.

The release-signing private key, release identity and CNG-compatible KSP/HSM remain in the controlled publisher release environment. They are never generated on, installed on, or copied to the customer's server. Disposable CI certificates are test-only and are not production trust anchors.

## 7. Disposable Windows Host E2E evidence

The exact PR-head workflow run [#49365758429](https://github.com/Md-Gsm/MD-Gsm1/actions/runs/49365758429) completed successfully on source SHA \`34ba0adfdc1d06935f1f0b2ef11e2e5f9d51dccb\`.

Evidence from that run:

- The package verifier/CMS/trust/tamper Windows suite passed **57/57**, with zero failures and zero skipped tests.
- The controlled Packager built and published successfully as self-contained x64.
- The actual self-contained x64 Maintenance Host published successfully; the published directory contained exactly the EXE and nine fixed SQL resources.
- The published EXE rejected a caller-selected connection argument before any DB or credential access.
- The EDB PostgreSQL 18.7 archive matched the product-approved SHA-256, and the runner's Microsoft-signed Visual C++ runtime was verified before provisioning.
- The disposable environment ran the authoritative Central PostgreSQL provisioner in Windows PowerShell 5.1, the same host used by the product Setup path. The resulting product service, installation state, immutable cluster ID, DPAPI credential and protected ACLs were consumed by the Host path.
- Only the required IdentityAccess migrations \`0003_identityaccess_core.sql\` and \`0010_identityaccess_owner_bootstrap.sql\` were applied to the disposable database before the O-46 package test.
- The E2E test packaged the bytes of the published Host EXE and the fixed SQL resources into a detached-CMS-signed disposable package, verified the archive and installed mirror, then exercised the Host control flow against the disposable PostgreSQL 18.7 database.
- The test proved tampered installed SQL is rejected before the DPAPI credential is read. It then exercised \`Preflight\`, \`Provision\`, \`Install\`, \`Activate\`, \`Verify\` and \`Reconcile\`. Those operations completed successfully.
- The disposable database had no Owner claim/binding/receipt. \`Revoke\` was therefore expected to fail closed; a subsequent \`Verify\` succeeded, proving the rejected revocation had not damaged the active pre-Owner catalog. \`VerifyRevocation\` also refused because its Owner/receipt precondition was absent.
- The dedicated E2E test passed **1/1**. The always-run cleanup step then removed the disposable product-managed PostgreSQL service, binaries, data, installation state, credential and Maintenance test directory.

The E2E test invokes the production Host control flow inside the test assembly with an ephemeral, injected test trust provider; the signed archive contains the exact published Host executable bytes, and the published EXE is separately launched for its caller-argument boundary smoke test. This is a disposable CI proof, not a production certificate-chain verification or a production-signed package release.

## 8. Remaining production/release and acceptance gates

The source implementation and disposable product-layout Host E2E proof are complete on the evidence above. These external production/release gates remain open:

1. Obtain the actual approved production Root/intermediate certificate chain and issued Code Signing leaf; independently verify the DER SHA-256 fingerprints.
2. Confirm the dedicated release-signing identity/SID and provision the approved CNG-compatible KSP/HSM in the controlled publisher release environment.
3. Build and sign the production package from a clean, reviewed exact source SHA with successful same-SHA provenance; publish immutable package hash, signer/root fingerprints, revocation outcome, build provenance and release notes.
4. Verify the actual production-signed package and trust chain on the designated target host, without installing or copying the private signing key there.
5. Complete and evidence the one-Central-Setup idempotent public-trust provisioning/readback against those real public PKI inputs.

These are production release/deployment acceptance gates, not prerequisites to rerun the source/CI Host proof. This PR does not claim that they have been performed. No production O-46 SQL operation, Executor activation, G1, Owner claim, or Go-Live is authorized by this document.

**END**
