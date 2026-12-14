# O-46 Legacy PR Source-to-Successor Trace and Closure Record

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-LEGACY-PR-SUCCESSOR-TRACE-001 |
| Version / date | 0.1 / 2026-12-06 |
| Repository | Md-gsm/MD-Gsm1 |
| Sources | PR #124 and PR #125 |
| Successor stack | PR #149 → PR #150 → PR #151 |
| Integrated trace head | `f3c83f7aa8a9577cde51ecac0439ce4355c8ae35` |
| Disposition | #124 and #125 superseded as source PRs; close unmerged |
| Authority | Source-trace and administrative closure record only; not policy acceptance, merge, production or release approval |

## 1. Decision and dependency graph

PR #124 is the design predecessor and PR #125 is the earlier Windows implementation predecessor. Neither is an independent package to merge beside the current stack. Their design history, file lineage and dispositions are retained in this record and the original GitHub PR histories. Close both unmerged as **superseded**; retain their branches and history.

The active integration chain is:

`#149` → `#150` → `#151`

#149 provides the PostgreSQL 18 migration, fixed O-46 Routines and disposable database proofs. #150 is the central PostgreSQL provisioning/API identity/HTTPS installer slice and has #149's exact head as its base. #151 is the integrated Windows Wizard/Named Pipe/Journal/CNG-TPM/service slice and has #150's exact head as its base.

| PR | State at trace | Base | Base SHA | Head SHA |
|---|---|---|---|---|
| #124 | Open | `main` | `fd686726f176c0eae813e105d0cf313ed5c5d26a` | `21cc633f6556db07e1c8051e3bd05d68c317f4c6` |
| #125 | Open | `main` | `f937d320bdd6ebb35344255b979764eaac79057e` | `246da95e14a31afe74515ae37271ceb2ec07834e` |
| #149 | Open | `slice/e-o20-database-security-20261205` | `1245446b439836fe3529373de5e3927aeff26567` | `b29c71dfa8a741311703991a653d1a0d4752f094` |
| #150 | Open | #149 head | `b29c71dfa8a741311703991a653d1a0d4752f094` | `e72eb349bcfd50bcd49a1afab447843951ce6218` |
| #151 | Open | #150 head | `e72eb349bcfd50bcd49a1afab447843951ce6218` | `f3c83f7aa8a9577cde51ecac0439ce4355c8ae35` |

Closing the two predecessor PRs does not alter the #149/#150/#151 refs. Do not separately merge #124 or #125 into `main`.

## 2. PR #124 — seven changed paths

| Path | Successor disposition |
|---|---|
| `.github/workflows/o46-postgres-lock-proof.yml` | Continued and evolved in the integrated #149/#151 line; use the current successor workflow |
| `SHA256SUMS.txt` | Rebuilt for the integrated tree; predecessor manifest is historical |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.1.md` | Exact content preserved in #151 and covered by its checksum manifest |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.2.md` | Exact content preserved in #151 and covered by its checksum manifest |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.3.md` | Exact content preserved in #151 and covered by its checksum manifest |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.4.md` | Exact content preserved in #151 and covered by its checksum manifest |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.5.md` | Exact content preserved in #151 and covered by its checksum manifest |

The five v0.1–v0.5 documents are immutable historical inputs. Their preservation does not assert that every historical statement remains current policy.

## 3. PR #125 — complete 32-path map

All 32 changed paths were compared with the integrated #151 tree: 8 identical, 23 evolved at the same path, and 1 absent from the successor. Hashes below are Git blob SHAs.

### 3.1 Eight unchanged paths

| Path | #125 blob = #151 blob |
|---|---|
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.1.md` | `8cc15f70e8d0e8c955b9511fd472b8648c12b949` |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.2.md` | `b5e4567b55be5a51f7ca309281c663fe52f52668` |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.3.md` | `0f2be2d55a2fe36970e04a60874fda95ca2b2c76` |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.4.md` | `5801f23aa107f4588cdee6cf4394a3e1bf7f567d` |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.5.md` | `bf2c73a7ba7e5ff58be90a61bf1312f86d05c231` |
| `docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.6.md` | `4a6e9de1e2165953852654fb611160f69e4f68c0` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46ServiceProcessIdentity.cs` | `76ceb1731291b4dadb19fe7846ea22768b0ff7d9` |
| `src/Host/Api/O46PipeEndpointLifecycleService.cs` | `c65602032192b75905a4be9d385d03cb94b9863a` |

### 3.2 Twenty-three evolved paths — #125 blob → #151 blob

| Path | Old → integrated blob SHA |
|---|---|
| `.github/workflows/o46-postgres-lock-proof.yml` | `e14149df9e16bd005592e8209d82200afa5ad451` → `32326a38d826876404bf1d04b320ca40289b6428` |
| `.github/workflows/windows-preview-installer.yml` | `fba8e6f62e6461dc8863f0469b897a2b1665d03b` → `890590748303173fad7f1ca4f7bb4110d4d5cdb9` |
| `SHA256SUMS.txt` | `f368fe39a8557686720186448724ac637ebf8a05` → `ef4104dd2fb0f83efbeb7c4c7ddd620aa09f473c` |
| `docs/security/MDG-SECURITY-O46-IMPLEMENTATION-AUTHORIZATION-001_v0.1.md` | `d9e91c68163f9f2cdc3d04308d1ca881f5959d75` → `d82b6affd85e37a28bf72e282203c58822267700` |
| `scripts/Test-WindowsServiceInstaller.ps1` | `95bb8d4f1d6f09aedd616773f2ea3f0ab293c5a2` → `94cb21c25848454a3ef19659f7153d538204e096` |
| `scripts/ci/o46_executor_invoker_setup.sql` | `b822716f406a6ebb802e63152b3055576b32c4d4` → `b284d7d2a8e484198a44cbce4ae822ad852b2d4d` |
| `scripts/ci/o46_executor_invoker_test.sql` | `bc7f3f2b2f2c70eef33c5de722a1c64755d7511d` → `06e23268966e7478fc9bc283d2eba4ed3f0df5fa` |
| `scripts/ci/run_postgres_restore_poc.sh` | `cb8135d4b15c724d1a66ff4189a18cadab1cfd28` → `9ab135ed31eb6a959ab1d280859f96a512697cea` |
| `scripts/ci/test_o46_executor_invoker_proof.sh` | `7b576e82057198cec2acaf5ba22e14f8af79be44` → `f251603d2a5058c2fda8252dc0508a04d6e0b55f` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46DurableJournalFileStore.cs` | `322c664955159ac87d0173f144cca3dd6cf857a9` → `b7a5c686c1eb7eef4c093c2af4931d05e006c82b` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46JournalRecordCodec.cs` | `1d65120d1226ffae03029613fb5340074ee22e98` → `9ff9e55dfa80e2a61dd263746f60ed9fd0c126ea` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46JournalRecoveryClassifier.cs` | `28a4dda08670694a74eead20ebd8968a96c51e78` → `13732be67034572d001ed859780e7f51c4b7f732` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46LocalNamedPipeServer.cs` | `cca290406e915f537fde8c0985f9d73feb64f01f` → `6981a1f307b6161353a4b6318f0d9ff859c61f12` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46PostgresRoutineExecutor.cs` | `dfa568971be97983122c50ffbb2fa31252ff2f95` → `3a6877569ad76dae720b280d8e37ea477fd132dd` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46WindowsCngJournalProtector.cs` | `2deadb953d7d0cf071b723741f184326f82b6e9e` → `cdc451f4c56b947a9dfd7ad6a4d303a218efcf36` |
| `src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/WindowsPipeClientIdentityCapture.cs` | `8849118dcc8d33e614560f7a52cbd79f9595508b` → `72fca7846a96b8e19115883e7d388a083ca98e02` |
| `src/Host/Api/Program.cs` | `0f6008b7a9d080b74a0bdf5b81e00d7dda24ed58` → `4910e5394a01a363db89b769194b69660299a56c` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46DurableJournalFileStoreTests.cs` | `3c670dbc9a00c292b2fe875807ea5c92cdbdf670` → `446940e3647f9c057805db14e60211f052d99081` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46JournalRecordCodecTests.cs` | `c6b05f0de6bee689df672181c69b8ae6b7a4ba29` → `761cca4d5ca2e9291f7fcccf35c9e8ebd2833219` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46JournalRecoveryClassifierTests.cs` | `cd440239050810261202e05f73adecec451f09e1` → `d9a083d6ad3a9149f38a453e7162a0b4a4d1d7c1` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46LocalNamedPipeServerIntegrationTests.cs` | `e269d511d28e73fb726f6b0484a62bbf3d4d077a` → `f6bc96e7348118de3d1674e4ecd86163e2edd0ca` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46PostgresRoutineExecutorTests.cs` | `cbadc8b9860468084eda22946e48d0a4c7e4879c` → `a0d2682865c5a61f50862a827fd1f133aa049baa` |
| `tests/MDGsm.Domain.Tests/IdentityAccess/O46WindowsLogonSessionBindingTests.cs` | `812edc53b52d0ebf345bb07903889da8762d21a6` → `cfeb142e18ea1bab14fc2b843014b66a1f74db15` |

### 3.3 One intentionally absent predecessor file

`docs/security/O46_DURABLE_JOURNAL_OPERATIONAL_RUNBOOK_FA.md` (predecessor blob `8bcf67a52f55d5d5bb6d822236d5ee493e410bd8`) is absent from #149, #150 and #151. It is retained only in #125's historical branch. It contains stale assumptions (including adapter not implemented, Migration 0017 reserved/unapproved and an older Windows service-account model). Do not use it as an active runbook or copy it unchanged into operational documentation. A current runbook requires later owner/security disposition and actual TPM/CNG operational evidence.

**Count check: 8 identical + 23 evolved + 1 absent = all 32 #125 changed paths.** No predecessor path is unaccounted for.

## 4. Behavioural lineage

- #149/#151 contain the same five material database blobs: Migration 0010 (`b820d11d066bf9574e563bb77f29835f448e3487`), fixed routines (`b103a0aa5475adff784f69b461c4787efb0b52aa`), request fingerprint (`1f2069cfbadb3f825a832e3853ab46195af137d3`), PostgreSQL executor (`3a6877569ad76dae720b280d8e37ea477fd132dd`) and executor tests (`a0d2682865c5a61f50862a827fd1f133aa049baa`).
- The only O-46 database routines remain `identity_bootstrap.issue_initial_owner_challenge_v1` and `identity_bootstrap.claim_initial_product_owner_v1`. No third routine, Reader principal, generic dispatcher or additional DB grant is introduced.
- #151's evolved Journal, Named Pipe, Windows token capture, CNG/TPM protection and tests are the integrated candidate. Do not reintroduce the old #125 versions by merging its branch.
- The current coordinator hardening separates non-mutating startup inspection from authenticated PREPARED mutation: the server-derived SID + AuthenticationId/LUID + Terminal Services SessionId is checked before TPM counter advance or pending-record finalization.
- CI/source mapping does not prove a physical TPM 2.0/CNG hardware lifecycle, power-cut durability, Windows-host PostgreSQL proof, final all-workflow success or production readiness.

## 5. Explicit unresolved ServiceInstanceId policy difference

The two generations are not fully equivalent at the service-restart boundary:

1. #124 v0.5 contains an Owner decision: ServiceInstanceId changes on every service-process start; a Journal operation tied to an earlier ServiceInstanceId must be suspended after a service restart even where SID, AuthenticationId/LUID and Terminal Services SessionId match. No automatic continuation was allowed.
2. #151 implements same-session continuation across service restart. It validates the current ServiceInstanceId for the active process, retains the original ServiceInstanceId in the Journal as immutable provenance, and resumes only after recapturing the same SID/LUID/Terminal Services SessionId.
3. The 2026-12-04 Cold Recovery Owner Decision approves the narrower Wizard/process-loss case in PREPARED_FOR_CLAIM, using the existing Claim routine for exact commit-or-revoke under the same Windows logon-session tuple and without a third principal, Routine, View or grant.
4. That 2026-12-04 decision does **not** explicitly approve continuation across a service-process restart or revoke the earlier ServiceInstanceId suspension rule. Implementation authorization authorizes technical work; it does not silently amend that specific policy.

**This mismatch remains an owner/security acceptance gate.** Do not call #151's cross-service-restart continuation owner-approved until the owner explicitly amends or reaffirms the earlier ServiceInstanceId rule. Closing #124/#125 is source consolidation only and does not resolve or waive this gate.

## 6. Closure and remaining gates

- Close #124 and #125 unmerged as **superseded by #149 → #150 → #151**. Preserve both branches and all commit history; do not delete the branches.
- Keep #149, #150 and #151 open as the active stacked PRs.
- Keep the ServiceInstanceId owner decision, independent Security/Architecture review, physical TPM/CNG proof, Windows PostgreSQL proof and exact-head all-workflow gates open until separately evidenced.
- No merge, production DDL, production role/key creation, Owner bootstrap, Wizard/Pipe activation, runtime activation, release or Go-Live is authorized by this record.

## 7. Source links

- [PR #124](https://github.com/Md-gsm/MD-Gsm1/pull/124)
- [PR #125](https://github.com/Md-gsm/MD-Gsm1/pull/125)
- [PR #149](https://github.com/Md-gsm/MD-Gsm1/pull/149)
- [PR #150](https://github.com/Md-gsm/MD-Gsm1/pull/150)
- [PR #151](https://github.com/Md-gsm/MD-Gsm1/pull/151)
- [Cross-PR behaviour reconciliation v0.1](https://github.com/Md-gsm/MD-Gsm1/blob/f3c83f7aa8a9577cde51ecac0439ce4355c8ae35/docs/security/MDG-SECURITY-O46-CROSS-PR-RECONCILIATION-001_v0.1.md)

**END — O-46 Legacy PR Source-to-Successor Trace and Closure Record v0.1**
