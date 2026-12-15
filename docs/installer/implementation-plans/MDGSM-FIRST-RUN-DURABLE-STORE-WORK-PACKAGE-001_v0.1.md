# Shared Central Setup Durable Store — Work Package B v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #217  
**Dependency:** Work Package A / PR A  
**Status:** IMPLEMENTED IN PR #239 — exact-head CI, independent review and Product Owner acceptance remain pending

## Objective

Implement the production `IInitialSetupLifecycleStore` over the existing installer-owned Central Setup file. The durable store is Platform-owned and remains a local coordination ledger; module-owned receipts remain authoritative.

## Required implementation

### 1. Single canonical file

Use only:

`%ProgramData%\MD-Gsm\Provisioning\Setup\setup-state.json`

Do not create a second lifecycle file, per-module state database, or new migration. Preserve the installer-provisioned SYSTEM owner and exact three-principal ACL (SYSTEM, MDGsmApi Service SID and original Setup SID). Validate security before trusted reads/writes; reject reparse paths and unexpected filesystem entries.

### 2. Versioned document

- Introduce an explicitly versioned successor document format that can represent lifecycle Version, committed Stage/receipts, PendingAttempt with ProcessInstanceId, OutcomeUnknown and bounded RecoveryRequired codes.
- Convert existing schema v1 in place only when every existing identity, receipt and timestamp can be preserved exactly.
- Never regenerate InstallationId or SetupOperationId during repair, update, restart or conversion.
- Retain the original file and enter recovery when conversion is ambiguous; no reset or best-effort data loss.
- Validate duplicate JSON keys, size/depth limits, UUIDv7 identities, UTC timestamps, receipt owner/stage mapping and resource-reference consistency.

### 3. Shared write protocol

- One shared writer for every actor that mutates the file, including the O-46 Owner receipt projection.
- Cross-process exclusive lock; optimistic expected-Version compare; append/transition validation; write-through flush; read-back validation.
- Preserve the existing file object, SYSTEM owner and ACL. Do not use a replacement/rename method that changes the protected file owner.
- Bounded backup snapshot with its own validation. A retained backup or partial write must be reconciled explicitly, never silently deleted.
- Refactor `.owner-write-backup` into the common protocol; two independent backup systems for one file are prohibited.

### 4. Dependency direction

Place the generic store in the Platform/BuildingBlocks persistence boundary. O-46-specific code may submit its verified Owner receipt through the shared store but must not gain the ability to advance Organization, Accounting or Completed stages.

## Required tests

- Load/save/reload exact round-trip and process restart; a prior process's InProgress attempt must atomically become OutcomeUnknown on first load in a new process incarnation.
- Schema v1→v2 preserving all IDs, receipts, timestamps, owner and ACL.
- Unsupported version, malformed JSON, duplicate keys, reparse path and unexpected file rejection.
- Concurrent writers, lock timeout, stale version, exact retry and conflicting retry.
- Crash during temporary/backup/main-file write; restore only a verified snapshot.
- Owner DACL/owner unchanged after write and after service restart.
- Installer repair/update retains the same InstallationId, SetupOperationId, receipts and recovery state.

## Strict boundaries

No SQL/DDL, migration reservation, role, LOGIN, grant, database changes, module resource writer, API route, WPF activation, Runtime, G1, remote/LAN exposure or production operation.

## Exit criteria

Exact-head unit, filesystem, Windows ACL and installer integration tests pass; independent security review and Product Owner acceptance are recorded on the exact final SHA.

**END — WORK PACKAGE B v0.1**
