# O-46 / IdentityAccess — Stage 02 execution record: PCP/CNG Journal path

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-STAGE-02-EXECUTION-001 |
| Version / Date | 0.3 / 2026-12-09 |
| Status | **S2-01 + S2-02 TEST IMPLEMENTATION COMPLETE — CLEANUP GUARD HARDENED — REAL TPM HARDWARE RUN PENDING — NO PRODUCTION PROVISIONING / NO ACTIVATION** |
| Repository / PR | `Md-gsm/MD-Gsm1` / #151 |
| Baseline main | `3b23354ffc28c3a2e0d245824bd405de21c0a1b4` |
| Branch head at implementation start | `2c16ae33821cc5c762a30102b97c6db682edbf71` |

## 1. Accepted implementation direction

This execution record applies the accepted Stage-02 architecture recommendation without relaxing the existing O-46 owner/security contract:

1. **Journal confidentiality and integrity keys:** Windows CNG through the exact `Microsoft Platform Crypto Provider` (PCP). The DEK-wrapping key is RSA and Decryption-only; the checkpoint key is ECDSA P-256 and Signing-only. Both remain machine-scoped, non-exportable and persistent. Stable key names and metadata versions must survive application update/repair.
2. **TPM monotonic counter:** TSS.MSR / Windows TBS remains narrowly responsible for the already-provisioned TPM NV counter's read/increment operations. It is not the Journal signing/wrapping key store.
3. **DPAPI:** retained only for approved ancillary local metadata, provisioning Intent and authorization material. It is not a Journal-key fallback.
4. **No fallback:** PCP or TPM failure is a blocking error for O-46 hardware-backed Bootstrap. No software key, TSS persistent Journal-key substitution, exportable private key or silent DPAPI downgrade is allowed.
5. **Customer installation:** O-46 provisioning remains an internal phase of the one Central Server Setup owned by #150. No second customer-facing installer or separate manual customer workflow is introduced.
6. **Client machines:** Windows client systems connect to the central API over HTTPS and do not need local O-46 TPM keys. TPM 2.0 is a prerequisite on the central server only when the O-46 hardware-backed Bootstrap path is enabled; this does not impose a TPM requirement on every client.

The existing `O46OwnerBootstrapApplicationRegistration` remains the runtime composition authority: PCP/CNG is selected for `IO46JournalProtector`; TSS/TBS is selected for `IO46TpmNvCounterSessionFactory`. The older TSS persistent-object Journal provisioner is not selected or registered.

## 2. S2-01 — PCP capability probe

A dedicated Windows-only xUnit hardware probe and a separate GitHub Actions workflow have been added.

The probe is deliberately isolated from production names and installation data. It:

- requires the test process to run as `NT AUTHORITY\SYSTEM`;
- requires a present, ready TPM 2.0;
- creates a disposable Windows service definition solely to resolve a real Service SID;
- creates two uniquely named, machine-scoped temporary PCP keys: ECDSA P-256 (Signing only) and RSA (Decryption only);
- supplies a protected descriptor containing exactly SYSTEM and the disposable Service SID;
- reads back the provider's Security Descriptor Support property and persisted Owner/DACL;
- applies the current strict parser, which requires exactly two ordinary Allow ACEs and `SE_DACL_PROTECTED`;
- reopens the persisted keys, checks provider/algorithm/usage/non-exportability, and performs sign/verify plus RSA-OAEP-SHA256 wrap/unwrap;
- deletes the two temporary keys, the disposable service definition and its temporary files in cleanup.

The test uses `GENERIC_ALL` only on these uniquely named disposable probe keys. This is a provider-capability diagnostic, **not** the final production access-mask decision. It does not prove Service-SID process use or denial of other users; those are separate S2-02 checks.

The hardware workflow is not part of ordinary hosted CI. It targets only a dedicated, isolated, ephemeral self-hosted Windows runner labelled `o46-pcp-tpm-lab`, running as LocalSystem, without production data or credentials. Hosted `windows-latest` is not accepted as physical TPM evidence. The workflow is branch/path restricted, actor-restricted to the repository owner, and uploads a TRX artifact.

## 2.1 S2-02 — Service-SID access from an SCM-created LocalService process

The disposable hardware test now validates the positive Service-SID access path using an actual Windows service process, rather than relying on LocalSystem to stand in for the application service:

- The test creates a temporary SCM service with the exact service name `MDGsmApi`, account `NT AUTHORITY\LocalService`, and `SERVICE_SID_TYPE_UNRESTRICTED`. If an `MDGsmApi` service already exists on the isolated runner, the test refuses to alter or replace it.
- After SCM registration, the test resolves the actual `NT SERVICE\\MDGsmApi` SID and creates the two temporary PCP keys with a protected DACL containing only SYSTEM and that Service SID.
- A separate test-only .NET service host is copied to a temporary directory with an explicit SYSTEM/LocalService ACL. SCM starts it as LocalService under the registered `MDGsmApi` identity; the host checks the LocalService user SID (`S-1-5-19`) and verifies that the exact Service SID is enabled in its own process token using `CheckTokenMembership`.
- From that service process, the host reopens the persisted PCP keys and executes ECDSA sign/verify plus RSA-OAEP-SHA256 decrypt/unwrap. It reports only a pass/fail marker and the two SIDs; no key material or plaintext is written.
- The same service is started twice as separate processes against the same persisted key names, proving key use across a service-process restart. This is not an operating-system reboot test.
- The helper project is a test-only build output. It is not referenced by the product API host, Central Server Setup or customer installer. The disposable service, keys and temporary directories are removed by the test.

This is a positive Service-SID process-use proof design with the same SCM service name/account/SID configuration as the installed API service. It does **not** execute the production API binary, prove Installer-to-provisioner integration, test ordinary-user or unrelated-service denial, or decide local-administrator behavior. Those remain separate gates. The code implementation is present, but no S2-02 hardware evidence exists until the isolated TPM runner executes it successfully.

## 2.2 Full-suite isolation correction — 2026-12-09

The first exact-head full-suite execution exposed that the physical PCP test was registered as an ordinary `[Fact]` and therefore ran on standard Windows-hosted CI under the hosted runner's non-SYSTEM account. This is not a PCP hardware failure; it is a test-discovery isolation defect. The test stopped at the LocalSystem precondition before creating a key, and consequently blocked both Foundation tests and installer packaging.

The test now uses `O46PcpHardwareFactAttribute`. At xUnit v2 discovery it marks the test skipped unless `O46_PCP_PROBE_ID` is supplied and the discovery process is LocalSystem on Windows. The PowerShell harness sets that value only after it verifies LocalSystem and a ready TPM 2.0. The test itself creates the disposable `MDGsmApi` LocalService service and resolves its Service SID after SCM registration. Standard full-suite, installer and hosted Windows runs discover the hardware test as skipped; only the isolated hardware job can satisfy the gate and execute it.

The initial failing execution passed compilation but failed the generic suite at the LocalSystem precondition; 596 other tests passed. It did not create either disposable PCP key. The follow-up exact-head runs must confirm the hardware test is skipped in ordinary suites and still executes on the explicitly isolated TPM runner. No PCP hardware outcome is inferred from this isolation correction.

## 2.3 Cleanup ownership hardening — 2026-12-09

Review of the S2-02 harness found a race in its cleanup condition. The test originally checked that an `MDGsmApi` service did not exist, but its `finally` block would also delete a service if one appeared after that check and before its own `sc.exe create` call succeeded. Cleanup is now conditional only on the local `serviceCreated` flag, which is set only after this test's SCM creation command succeeds. If the service creation fails or another service appears concurrently, the test will not delete that service. The test still refuses to start when `MDGsmApi` is already registered.

## 3. What S2-01 does not authorize or prove

The probe does not:

- create, replace, rotate or delete either production key name;
- issue any TPM NV DefineSpace, UndefineSpace, Increment or other counter command;
- mutate the pinned production NV index or DPAPI metadata;
- enable the production Pipe or Wizard;
- perform initial Owner creation or call the PostgreSQL claim routine;
- activate G1, O-46 Runtime or Go-Live;
- prove denial of ordinary users or unrelated services, administrator privilege behavior, actual product API-host/installer integration, operating-system reboot continuity, backup/restore or TPM replacement recovery.

A successful S2-01 run means only that the PCP API sequence and the persisted protected descriptor round-trip worked on the identified TPM 2.0 lab host for disposable keys. A successful S2-02 run additionally proves that a real SCM-created LocalService token with the MDGsmApi Service SID can reopen and use those same disposable keys twice across service-process starts. Neither result is production authorization.

## 4. Remaining Stage-02 sequence

| Step | Required evidence | Status |
|---|---|---|
| S2-01 | PCP persisted key creation, provider-scoped security-descriptor support/readback, protected DACL parser, reopen, exact key usage, non-exportability and real crypto operation on TPM 2.0 | **Probe implemented; hardware run pending** |
| S2-02 | SCM-created LocalService process with the actual MDGsmApi Service SID opens the persisted keys and signs/decrypts twice across separate service-process starts | **Probe implemented; hardware run pending** |
| S2-03 | Prove denial for ordinary users/unrelated services, document the local-administrator trust boundary, and freeze provider-specific production access masks/DACL contract; if Protected DACL cannot be proven through a supported API, stop and return for an Owner architecture decision | **Not started; depends on S2-01/S2-02 hardware evidence** |
| S2-04 | Implement PCP key provisioning as an idempotent, non-overwriting internal phase of the existing Central Server Setup; preserve existing keys during repair/update/reinstall; no second installer | **Not started** |
| S2-05 | Prove Setup recovery, same InstallationId/key continuity, service-process restart, backup/restore boundary, and safe behavior on TPM clear/replacement | **Not started** |
| S2-06 | Independent Security/Architecture review on the final exact PR head, followed by separate Product Owner acceptance | **Not started** |

## 5. Activation and recovery gates

Until S2-01 through S2-05 are evidenced and accepted:

- `O46TpmProvisioningCli` remains fail-closed;
- `EnablePipe=false` and `ShowWizard=false`;
- no production PCP key creation or rotation occurs;
- no TSS persistent signing/wrapping key is used as a substitute for PCP;
- a missing, changed, inaccessible or unprovable key fails closed;
- repair, update and reinstall must preserve the stable InstallationId and existing key identities; they must never silently generate replacement keys.

If the PCP provider cannot persist/read back the required protected DACL through a supported API, the implementation must stop. The existing JRN-SEC-01 decision is not silently rewritten and no fallback is activated; a separate Owner change decision is required.

## 6. Evidence references

- Existing PCP/CNG Journal implementation: `O46WindowsCngJournalProtector`.
- Existing runtime composition: `O46OwnerBootstrapApplicationRegistration`.
- Current DACL proof boundary: `MDG-SECURITY-O46-TPM-CNG-DACL-PROOF-GAP-001_v0.2`.
- Hardware test: `O46WindowsPcpHardwareProbeTests`.
- Isolated hardware workflow: `o46-pcp-hardware-proof.yml`.
- Hardware invocation: `Invoke-O46PcpHardwareProof.ps1`.

**END — Stage 02 execution record v0.1**
