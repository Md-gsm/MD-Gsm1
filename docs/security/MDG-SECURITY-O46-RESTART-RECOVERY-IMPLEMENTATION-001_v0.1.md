# O-46 — Service-Restart PREPARED Recovery Implementation Record

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-RESTART-RECOVERY-IMPLEMENTATION-001 |
| Version / date | 0.1 / 2026-12-04 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Parent source SHA | 960344e4bdb5fff80d0b066989d8a2d48187d9e5 |
| Authority | Product Owner O-46 Implementation Authorization v0.1 |
| Disposition | SAME-SERVICE-RESTART RECOVERY IMPLEMENTED IN SOURCE; COLD-START CLAIM RECONCILIATION AND HARDWARE GATES OPEN |

## 1. Scope

This record implements the 2026-12-04 Product Owner authorization to complete O-46's local Wizard/Pipe path and PREPARED recovery inside PR #92. It is a bounded implementation record, not release acceptance.

The changes preserve these existing limits:
- The Journal remains encrypted/authenticated and TPM-counter-bound.
- The raw Challenge and verifier digest are never written to the Journal or another durable file.
- The original SetupOperationId, AccountId, password hash, Claim fingerprint and original Windows-session binding are immutable.
- Exactly two PostgreSQL principals and exactly two fixed SECURITY DEFINER routines remain the only O-46 database boundary.
- No additional database role, grant, migration, routine, credential or production activation is introduced.

## 2. Implemented behavior

### 2.1 Recover the exact PREPARED transition after API service restart

The Journal adapter no longer rejects a cryptographically authenticated PREPARED record solely because its immutable ServiceInstanceId belongs to the previous API-service process.

On the first authenticated O-46 operation after restart, the adapter:
1. Reads and authenticates the existing Journal records and installation binding.
2. Verifies the complete committed sequence/hash chain and the single pending PREPARED record.
3. Reads the authoritative TPM NV counter.
4. Uses the existing recovery classifier to distinguish (a) the exact next transition whose counter has not advanced from (b) the exact pending transition whose increment already completed.
5. Issues at most the exact pending increment when the counter proves it is still required.
6. Finalizes only the same authenticated PREPARED payload and verifies the COMMITTED read-back before removing the pending file.

An unavailable or contradictory TPM state, malformed/corrupt record, multiple pending records, sequence/hash mismatch or unknown increment outcome remains blocked. No replacement payload or new SetupOperationId is created to bypass uncertain state.

### 2.2 Reauthenticate the same Windows logon session

A restarted service receives a new ServiceInstanceId. That value is still checked against the current server process for every new Pipe request.

Continuation of an existing owner operation now requires the current server-captured token to match the original Journal binding in all three user-session dimensions:
- User SID;
- AuthenticationId / logon LUID;
- Terminal Services SessionId.

A matching SID alone is not sufficient. A different AuthenticationId, different Terminal Services session or incomplete token binding is denied. The original ServiceInstanceId is retained unchanged inside the protected Journal as provenance; no identity field is rewritten during recovery.

### 2.3 Exact Claim retry while the Wizard process remains alive

The attended Wizard now retains the 32-byte raw Challenge only in volatile process memory after Issue succeeds. If the Claim response is lost because the API service or local Pipe restarts, the retry action resends the exact same ChallengeId and Challenge bytes. It does not issue another Challenge, create another SetupOperationId, rehash the password or change the immutable owner profile.

The existing Claim routine serializes by InstallationId and returns COMMITTED_MATCH for an exact receipt/binding/fingerprint replay. Thus:
- if the first Claim committed but its acknowledgement was lost, the exact retry recognizes the committed receipt;
- if the first Claim rolled back, the exact retry may perform the one atomic Claim;
- if the first Claim remains in flight, the installation-scoped transaction lock serializes the retry behind it.

The Wizard zeroes the volatile Challenge on success or window close. No raw Challenge is persisted to disk.

## 3. Tests added or updated

The change set adds/updates tests for:
- PREPARED-for-Claim finalization from a previous service process;
- exactly one TPM increment when the counter has not yet advanced;
- service-process ID changes while the same SID/LUID/Terminal Services session remains authenticated;
- denial when AuthenticationId or Terminal Services SessionId changes;
- exact Claim retry using the existing immutable challenge after a service restart;
- challenge replacement for an unclaimed Issue operation without changing SetupOperationId, AccountId, password hash or Claim fingerprint.

The exact-head Windows Journal, PostgreSQL 18.6 Executor, API/Installer, build/test and checksum workflows must pass before this record is treated as verified.

## 4. Explicit remaining boundary — cold start after Wizard/process loss

This implementation handles API-service restarts while the attended Wizard process and its one-time Challenge remain alive. It does **not** solve a full machine reboot or Wizard-process termination after the operation has entered PREPARED_FOR_CLAIM.

That boundary is deliberate:
- The raw Challenge is not recoverable from the Journal because the approved Journal contract prohibits persisting it.
- Reissuing a new Challenge after PREPARED_FOR_CLAIM would be unsafe until PostgreSQL proves whether the original Claim committed.
- The owner-approved JRN-REC-01 design requires a read-only reconciliation View using a pre-existing, already-authorized SELECT execution path, plus the same InstallationId-scoped serialization barrier and a fresh READ COMMITTED snapshot.
- The checked-in Grant Matrix does not establish an existing SELECT path for that View. The approved Executor must not receive SELECT; no third principal or privilege expansion may be invented.

Therefore a cold-start PREPARED_FOR_CLAIM remains fail-closed until the existing-role/View ownership and SELECT route are proven or the Product Owner explicitly changes that boundary. No new SetupOperationId, AccountId, challenge, binding or password hash is generated for an unknown Claim outcome.

## 5. Separate hardware and release gates

The following remain outside this source change and must not be reported as completed:
- Real TPM 2.0 NV index enrollment, full Name/attributes and owner-authorization custody.
- Production CNG key provisioning, exact key-use ACL rights and atomic protected authorization-file lifecycle.
- TPM/CNG restart, power-loss, reset/loss and replacement tests on the designated Windows hardware.
- Signed/versioned Maintenance bundle, detached signature and independently trusted verification key.
- End-to-end Windows hardware proof from attended Wizard through Pipe/token capture, Journal/CNG/TPM, PostgreSQL 18 and immutable Owner Binding.
- Independent Security/Architecture review and exact-final-SHA approval.

No production database was contacted or changed; no production role/grant/credential/key/TPM index/Owner Binding was provisioned; the Pipe and Wizard deployment flags remain disabled by default. PR #92 remains OPEN / DRAFT / UNMERGED.
