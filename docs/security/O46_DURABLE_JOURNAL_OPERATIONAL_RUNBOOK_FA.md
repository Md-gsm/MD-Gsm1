# O-46 — Durable Journal Operational Runbook (FA)

Status: **Owner-approved implementation work; production activation remains blocked**  
Scope: O-46 bootstrap Journal persistence and TPM-counter recovery  
Applies to: PR #125 implementation branch  
Last reviewed against implementation: 2026-12-03

## 1. Purpose and safety boundary

This runbook defines the operational sequence and evidence required before the O-46 durable Journal can be enabled on a real Windows installation.

The current implementation includes:
- bounded serialization of protected Journal records;
- a Windows file-store implementation using write-through temporary files and same-volume atomic publication;
- read-back and cryptographic verification after publication;
- a cross-process exclusive lock;
- strict Service SID / SYSTEM directory ACL validation;
- fail-closed classification of PREPARED/COMMITTED records against an authoritative monotonic counter;
- Windows CI integration tests using a test-only protector, directory policy and in-memory counter.

This is **not** a production activation authorization. No production TPM NV index is created, initialized, reset, incremented or otherwise modified by CI or by this runbook. No real owner credential or bootstrap record is written by tests.

## 2. Required production components — none may be substituted

A production host must supply all of the following, separately reviewed components:

1. **Service identity**
   - Dedicated Windows service account with a product Service SID.
   - Service SID is the only non-SYSTEM principal permitted by the Journal and CNG private-key ACLs.
   - No interactive user, Administrators group, installer account, database role or other service SID may receive access.
   - The service must not run as LocalSystem.

2. **Journal directory**
   - Pre-provisioned fixed path:
     `%ProgramData%\\MD-Gsm\\IdentityAccess\\O46\\Journal\\<InstallationId-N>\\`
   - Root DACL protected from inheritance; exactly one explicit FullControl ACE for the product Service SID and one for SYSTEM; no other ACEs.
   - Owner is SYSTEM or the product Service SID.
   - `committed` and `prepared` children inherit only those two ACEs.
   - Every path component must be free of reparse points.
   - Directory creation and ACL setup must be performed by a separately authorized installer/provisioning operation and verified before service start.

3. **CNG keys**
   - Existing machine keys only:
     - `MDGsm.O46.Journal.Sign.v1` — ECDSA P-256 signing key.
     - `MDGsm.O46.Journal.Wrap.v1` — RSA >= 2048-bit DEK-wrapping key.
   - Microsoft Platform Crypto Provider; private keys non-exportable.
   - Protected DACL with exactly the product Service SID and SYSTEM.
   - The runtime must open and validate existing keys; it must not create, repair, replace, rotate or fall back to software/DPAPI.

4. **Monotonic counter**
   - An independently reviewed `IO46MonotonicCounter` implementation backed by an already provisioned TPM 2.0 NV counter.
   - Counter index, attributes, authorization policy, ownership and recovery procedures must be documented and approved before provisioning.
   - Increment must be single-operation and response-loss aware. If the command result or subsequent read is unknown, stop and classify the same PREPARED record; never issue a blind second increment.
   - The current repository provides the interface only. A production TPM adapter and its hardware proof are still outstanding.

5. **Database routine boundary**
   - Migration 0017 remains reserved until its WG-0 registry reservation is merged and SQL is separately authorized.
   - Only the two fixed-signature O-46 Issue/Claim routines may be considered within the reserved scope.
   - No LOGIN/principal, role membership, credential, grant, extra table, sequence, view or routine may be added by this Journal runbook.
   - No runtime enablement until real PostgreSQL catalog/owner/ACL preflight passes on the exact approved schema and service database role.

## 3. Startup preflight — read-only, fail closed

Before opening the runtime endpoint, the service must complete all checks below:

- Validate InstallationId is non-empty and matches the fixed directory binding.
- Validate service SID identity and service process identity.
- Validate root and child directory DACLs, owner, inheritance and reparse-point absence.
- Validate the two existing CNG keys: exact names, provider, algorithm, key size, usage, non-exportability and exact DACL.
- Read the TPM NV counter; do not create or reset it.
- Enumerate every Journal entry. Reject unknown filenames, directories, reparse points, malformed records, duplicate sequences, multiple PREPARED records and out-of-bound file sizes.
- Cryptographically verify every protected record before setting AuthenticationVerified.
- Verify committed sequence continuity, previous-record hash chain, one InstallationId, one SetupOperationId and exact payload/metadata binding.
- Run `O46JournalRecoveryClassifier.Classify`.
- Permit only `Healthy` to open normal runtime. A pending disposition must enter the restricted recovery coordinator. `Blocked` must keep the endpoint disabled and produce a redacted security event.

No preflight check may “repair” missing or corrupt evidence.

## 4. Allowed durable transition order

### Genesis

1. Confirm Journal directories are empty, including all filesystem entries.
2. Confirm TPM NV counter is already zero.
3. Validate and protect the exact sequence-zero COMMITTED genesis payload.
4. Publish using write-through temporary file and atomic same-volume move.
5. Reopen, byte-compare and cryptographically verify.
6. If any step fails, do not recreate or overwrite genesis automatically.

### PREPARED

1. Acquire the cross-process Journal lock.
2. Require classifier disposition Healthy and counter == latest COMMITTED sequence.
3. Build one immutable payload with sequence = latest + 1 and exact previous-record hash.
4. Protect and publish the PREPARED record.
5. Reopen and verify the exact bytes.
6. Do not increment the TPM counter until this durable proof succeeds.

### TPM increment and COMMIT

1. Re-read the authoritative counter while holding the Journal lock.
2. Require the exact pending transition and classifier disposition RetryExactPendingTransition.
3. Issue one increment command.
4. Read the authoritative counter regardless of whether the increment call returns or throws.
5. If counter remains unchanged, only the same exact pending transition may be retried.
6. If counter is exactly pending sequence, classifier must return FinalizeExactPreparedRecord.
7. Protect and publish the COMMITTED record as a new immutable sequence file; never overwrite the prior COMMITTED file.
8. Reopen, verify cryptography, metadata and byte-identical plaintext.
9. Only then remove PREPARED.
10. If cleanup fails, stop and recover through exact-state verification; do not accept two differing records.

## 5. Forbidden recovery behavior

- No automatic counter reset or decrement.
- No automatic reconstruction of missing PREPARED/COMMITTED payloads.
- No re-issue with a new SetupOperationId after ambiguous TPM outcome.
- No overwrite of a committed sequence.
- No acceptance of a stale or unauthenticated AuthenticationVerified flag from disk.
- No software key, DPAPI, plaintext, memory-only or temporary-key fallback.
- No production database routine call before SQL reservation/authorization and catalog ACL preflight.
- No G1 or Runtime enablement based solely on a successful Windows CI test.

## 6. Required evidence package for operational acceptance

The production acceptance record must contain, with secrets redacted:

- exact reviewed commit SHA and signed independent Security/Architecture review;
- Windows OS build, service SID and service executable hash;
- Journal directory ACL/owner/reparse-point preflight output;
- CNG provider/key properties and ACL evidence (never private key material);
- TPM manufacturer/model/firmware, NV counter index attributes and before/after counter readings (no authorization secrets);
- disposable/approved test results for genesis, PREPARED, successful increment, lost acknowledgement after increment, failed increment before advance, power/process interruption at every publication boundary, tampered file, missing file, duplicate sequence, unexpected directory entry, ACL drift and reparse point;
- PostgreSQL migration/catalog/owner/ACL preflight output for the exact permitted routines;
- runtime registration evidence proving the production adapters are selected and test-only adapters cannot be registered;
- independent reviewer approval on the exact final SHA;
- explicit Product Owner G1/Runtime activation decision after all above are complete.

## 7. Current status / blocking items

| Gate | Status |
|---|---|
| Product Owner authorization to continue implementation | Granted in conversation |
| Durable file-store implementation and test-only Windows proof | Implemented; exact PR CI still completing |
| Production NTFS directory provisioning adapter/script | Not yet accepted |
| Production TPM NV monotonic-counter adapter and hardware proof | Not implemented / not proven |
| Production runtime composition and fail-closed registration | Not yet proven |
| Migration 0017 registry reservation merge and SQL authorization | Still separate; do not infer from owner approval to continue |
| Real PostgreSQL catalog/ACL preflight for Issue/Claim routines | Pending |
| Independent Security/Architecture review on final SHA | Pending |
| Explicit G1/Runtime activation | Not granted by this runbook |

**Operational conclusion:** O-46 durable Journal code is progressing under the owner-approved implementation path. Production activation must remain disabled until all blocking evidence and independent approvals above are recorded.