# MD-Gsm Security — O-46 Signed Maintenance Package — Implementation v1.1

**Status:** Source implementation revision under PR #155. This document does not assert that a production CA, release signature, or production Maintenance deployment has been completed.

**Date:** 2026-12-14  
**Supersedes for current implementation status:** v1.0  
**Scope:** The standalone, locally invoked O-46 Maintenance package and its fixed Windows Host.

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

The Host verifies that the product PostgreSQL service is running under the recorded LocalService identity and that its registered executable/data paths correspond to the fixed product installation. It uses the managed client at \`%ProgramFiles%\\MD-Gsm-PostgreSQL\\18\\bin\\psql.exe\`, verifies its exact 18.7 version, and uses the installer-recorded port only within the product-owned 5432–5500 range. Before running any operation SQL, it connects only to loopback and compares the live server version and immutable cluster system identifier with the protected installation state.

## 2. Protected installer ACL and DPAPI boundary

The installer protects the PostgreSQL state directory, \`cluster-state.json\`, and \`cluster-admin.dpapi\` with inheritance disabled. Each resource is owned by the original Setup administrator and has exactly two explicit Allow principals: that administrator and LocalSystem, both FullControl. The Host independently verifies the owner SID, protected ACL, absence of inherited/extra/duplicate ACEs, exact FullControl rights, and the appropriate file-versus-directory inheritance flags for all three resources.

This check occurs after the Host verifies the executing administrator matches \`ProvisioningAdminSid\`, but before it reads and unprotects the DPAPI credential. LocalMachine DPAPI is machine-scoped; the exact file ACL is therefore part of the secret confidentiality boundary, not a cosmetic installer setting. Any extra principal, inherited rule, missing ACE, unexpected owner, Deny rule or rights mismatch fails closed.

The ACL proof has four Windows tests: exact directory ACL accepted; exact credential-file ACL accepted; additional Everyone Read rejected; unexpected owner SID rejected.

## 3. Credential handling

The Host does not accept a connection string, host, port, database, role, executable path, SQL path, or password from command-line arguments.

After signature/package verification, local installation-state validation, original administrator identity validation, and exact provisioning ACL attestation, the Host reads the existing \`cluster-admin.dpapi\` file and unprotects it with Windows DPAPI LocalMachine scope. The credential is not prompted from the operator, written to command-line arguments, or emitted in logs. The plaintext byte buffers are cleared after unprotection. \`PGPASSWORD\` is scoped to the child \`psql\` process environment and removed from the managed process-start environment immediately after launch/exit; raw PostgreSQL diagnostics are discarded.

The Host does not create, rotate, or copy a second database credential. It uses only the existing installation credential and fails closed if the protected state, DPAPI unprotection, original administrator identity, provisioning ACL, service, version, database identity, or cluster identifier does not validate.

## 4. Fixed operations and service gates

The only accepted command-line form remains one exact operation name:

\`Preflight\`, \`Provision\`, \`Install\`, \`Activate\`, \`Verify\`, \`Reconcile\`, \`Revoke\`, or \`VerifyRevocation\`.

Each operation selects its SQL resource from the signed package's fixed allow-list. The caller cannot supply a different SQL file.

The Host requires the \`MDGsmApi\` service to be stopped and an exact typed local confirmation before the mutating operations \`Provision\`, \`Install\`, \`Activate\`, and \`Revoke\`. \`Preflight\`, \`Verify\`, \`Reconcile\`, and \`VerifyRevocation\` are read-only paths and do not demand a mutation confirmation. SQL remains responsible for enforcing its operation-specific database preconditions and postconditions.

## 5. Windows compatibility

The signed package manifest carries generic Windows build fields rather than a Windows Server-only contract. The initial allow-list is:

- Windows 10 x64 build 19045
- Windows Server 2022 build 20348
- Windows 11 x64 builds 22000, 22621, 22631, 26100 and 26200

The Host remains x64 and interactive because it is a local privileged DBA utility. It is not limited to Windows Server. The package still requires the product-managed PostgreSQL 18.7 service on the same host; this is not a remote DBA client.

Manifest contract version is 0.6. A package that declares an unapproved Windows build or an incompatible manifest contract is rejected.

## 6. Package authenticity and central setup

The previously accepted independent PKI model remains in force for this PR: public Root/intermediate trust, signer SHA-256 pins, protected machine trust policy, online revocation checking that fails closed, and an independently controlled anti-downgrade floor.

This does not create a second customer installation workflow. As recorded in the Product Owner decision on Issue #154, the one Central Server Setup is responsible for internally provisioning and verifying public trust material idempotently when the real production PKI/release inputs are available. The customer is not asked to run a separate trust installer or import certificates manually.

The release-signing private key, release identity and CNG-compatible KSP/HSM remain in the controlled publisher release environment. They are never generated on, installed on, or copied to the customer's server. Disposable CI certificates are test-only and are not production trust anchors.

## 7. Verification evidence and remaining release gate

The PR workflow verifies PowerShell syntax, trust ACL policy, detached CMS/package verifier tests, the fixed manifest and file allow-list, Packager build/publish, Host self-contained publish, static assertions that the Host uses the product-managed PostgreSQL state, dynamic port, DPAPI credential and exact provisioning ACL validator. The Windows unit suite covers package tampering, trust boundaries, manifest compatibility and exact provisioning ACL acceptance/rejection.

These source/CI checks are not a production release. Production CA issuance, independent DER fingerprint verification, controlled release signing, actual production package publication, target-host verification, one-Central-Setup public-trust provisioning/readback, and a real Host invocation against a disposable product-layout PostgreSQL 18.7 service remain release/deployment acceptance gates. No production O-46 SQL operation, Executor activation, G1, Owner claim, or Go-Live is authorized by this document.

**END**
