# O-46 — ServiceInstanceId restart isolation implementation record

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-SERVICE-INSTANCE-RESTART-ISOLATION-IMPLEMENTATION-001 |
| Version / date | 0.1 / 2026-12-09 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #151 |
| Baseline implementation head before correction | `074b60be40bddd1f1f796ab007d0bb45a71f9869` |
| Corrected implementation head before mainline display-name sync | `95d72ff6633159607578fa7b73365ac978603abb` |
| Disposition | **SOURCE CORRECTION IMPLEMENTED; EXACT-HEAD ORDINARY CI PASS FOR JOURNAL / DATABASE / CODEQL; PHYSICAL TPM AND RELEASE GATES OPEN** |
| Authority | Existing O-46 v0.6 rule: immutable ServiceInstanceId restart isolation; no new policy or authority is introduced by this record. |

## 1. Purpose

This record documents correction of an implementation mismatch between the O-46 Windows Bootstrap runtime and the effective ServiceInstanceId restart-isolation rule preserved by O-46 Replay Reconciliation v0.6.

The correction is fail-closed. It does not add a cold-start recovery path, allow a replacement challenge, or change the Product Owner's accepted bootstrap policy.

## 2. Defect found

The previous implementation could continue a pending Owner bootstrap transition after the API service process restarted when the connecting Wizard still presented the same Windows SID, AuthenticationId/LUID and Terminal Services SessionId.

That behavior did not satisfy the accepted invariant that an O-46 Journal operation is bound to the exact original ServiceInstanceId as well as the exact Windows logon session. The original process identity is immutable operation provenance; a new service process must not inherit authority to continue the previous process's pending operation solely because the interactive Windows logon is unchanged.

This is distinct from S2-02's PCP capability test. Starting a disposable SCM service twice to prove that the same already-provisioned disposable CNG keys can be used across service-process starts is a hardware key-use test. It does not authorize a PREPARED Owner-claim Journal transition to continue across a service-process restart.

## 3. Source correction

The correction is implemented in PR #151 in these paths:

- `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapCoordinator.cs`
- `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/WindowsLogonSessionBinding.cs`
- `src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs`
- `tests/MDGsm.Domain.Tests/IdentityAccess/O46InitialProductOwnerBootstrapCoordinatorTests.cs`
- `tests/MDGsm.Domain.Tests/IdentityAccess/O46DurableJournalFileStoreTests.cs`
- `SHA256SUMS.txt`

The runtime now enforces the following order:

1. Recapture and validate the client Windows token at the Named Pipe boundary.
2. Require the current request's ServiceInstanceId to match the currently running API service process.
3. Compare it with the immutable ServiceInstanceId stored in the original Journal record.
4. If the values differ, throw the typed `O46BootstrapSuspendedAfterServiceRestartException` before TPM NV counter mutation, PREPARED-file finalization, PostgreSQL Claim invocation or challenge re-issuance.
5. If the ServiceInstanceId matches, still require the exact original Windows logon identity; SID-only matching is insufficient.

The Journal append path also rejects a payload bound to a different ServiceInstanceId. A process restart therefore leaves the original PREPARED record intact and suspended. The original Challenge is not automatically replayed or replaced, and no new AccountId, SetupOperationId or Owner binding is created.

The Wizard's retry guidance now distinguishes same-process transport retry from service-process restart. The restart status explicitly states that automatic continuation, replacement Challenge and creation of a second Owner are not permitted.

## 4. Regression evidence added

The prior positive tests that allowed service-process restart continuation were replaced with tests that assert suspension even when the same Windows logon session remains active:

- Issue after service-process restart is suspended without another Issue routine call, rehash, AccountId or SetupOperationId.
- Claim after service-process restart is suspended; the original PREPARED_FOR_CLAIM record and identifiers remain unchanged, no Claim routine is called, and the in-memory raw challenge is cleared.
- The Windows durable Journal integration test creates a pending PREPARED Claim under a previous ServiceInstanceId, then proves that the new service process cannot increment the TPM counter or finalize/delete the PREPARED record.
- A separate negative test still rejects a different Windows logon session even when the ServiceInstanceId is unchanged.
- SHA-256 manifest entries are refreshed for all modified source, UI and test files.

## 5. Verification status and limits

On corrected pre-sync head `95d72ff6633159607578fa7b73365ac978603abb`:

- O-46 Windows durable PREPARED Journal workflow: **SUCCESS**, run `48359045109`.
- O-46 PostgreSQL 18.6 Executor integration: **SUCCESS**, run `48359044878`.
- O-46 PostgreSQL 18 Windows Executor proof on the earlier code-only correction head: **SUCCESS**, run `48358666978`.
- CodeQL: **SUCCESS**, run `48359045041`.
- Foundation build/test and all completed Persons gates: **SUCCESS**; the Windows Persons PostgreSQL migration and Windows Installer/API integration were still running at the last status check.
- No physical PCP/TPM hardware result is claimed. The dedicated self-hosted `o46-pcp-tpm-lab` job had no assigned runner.
- S2-03 denial/DACL/access-mask proof, S2-04 PCP/CNG + TPM NV provisioning, S2-05 repair/restore/TPM replacement proof and S2-06 final independent review / Owner acceptance remain open.

These CI results are evidence for their stated commit heads only. They are not merge, production provisioning, Wizard activation, G1, release or Go-Live authorization.

## 6. Activation boundary

The following controls remain unchanged:

- `O46TpmProvisioningCli` remains fail-closed.
- `EnablePipe=false` and `ShowWizard=false`.
- No production PCP key creation, TPM NV mutation or first Owner claim is performed.
- No TSS, DPAPI or software key fallback replaces the selected PCP/CNG Journal keys.
- PR #151 remains Draft/open/unmerged pending physical hardware proof, all S2 gates, exact-final-head CI, independent Security/Architecture review and separate Product Owner acceptance.

**END — ServiceInstanceId restart isolation implementation record v0.1**
