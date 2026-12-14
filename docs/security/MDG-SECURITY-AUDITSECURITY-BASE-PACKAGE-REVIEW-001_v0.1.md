# AuditSecurity Base Package — Technical Review and Acceptance Readiness

| Field | Value |
|---|---|
| Record | MDG-SECURITY-AUDITSECURITY-BASE-PACKAGE-REVIEW-001 |
| Version / date | 0.1 / 2026-12-06 |
| Repository / PR | `Md-gsm/MD-Gsm1` / #145 |
| Review basis | #145 source head `5154cce3adc00134c175e62d1e77824eb79fbf80` after code/test/Windows-script corrections and before this report/manifest checksum commit |
| Base | `main` at `784e5caf78eac0e112b3941374d8f49ac10180df` |
| Review type | Internal source/contract/architecture technical pre-review |
| Independent review | NOT SUBMITTED — requested separately from `mrdeljoe4` |
| Disposition | Base architecture/code strengthened; exact-head CI and independent review remain acceptance gates |
| Authority | Does not authorize merge, SQL/DDL, production identities, API/worker activation, G1, release or Go-Live |

## 1. Scope and decision boundary

PR #145 extracts the AuditSecurity base package from historical PR #92 into a focused implementation slice. This assessment covers:

- Contracts and deterministic source-intent canonicalization;
- Domain event, canonical payload, hash-chain and checkpoint models;
- Application append/replay, verification, checkpoint and Outbox dispatch orchestration;
- PostgreSQL append and source-local Outbox adapters;
- Project references, dependency direction, contract documentation and available unit/disposable PostgreSQL tests.

This is an internal technical pre-review. It is not the independent Security/Architecture review requested for this package, and it is not the Product Owner's final package acceptance. It intentionally distinguishes source-level readiness from production operations.

## 2. Contract and architecture assessment

### 2.1 Ownership and dependency direction

The source Outbox contract v1.0 establishes the correct ownership boundary:

- Each source module owns its own business facts and source-local transactional Outbox. Its domain fact, immutable audit intent and initial delivery state must commit or roll back in the same local transaction.
- AuditSecurity owns the canonical cross-module ledger, stream order, canonical hash chain, checkpoint protocol and ingestion receipt semantics.
- AuditSecurity must not query or mutate another module's business tables. Source workers must not access the canonical ledger directly.
- Delivery is at-least-once. An unknown transport result is resolved by replaying the exact same EventId and canonical intent; it is not treated as exactly-once transport.

The project graph is directionally correct: Contracts has no project references; Domain is dependency-free; Application references only its own Domain and Contracts; shared Infrastructure references the AuditSecurity Application/Contracts ports for persistence composition. The three projects are included in the solution and architecture boundary checks.

### 2.2 Canonical intent and hash-chain design

The source contract and Domain use versioned, length-prefixed, strict UTF-8 intent serialization, NFC normalization, ordinal metadata ordering, UTC-microsecond timestamps and SHA-256. Both retain the Persian Unicode golden vector:

`E186D866975D3549541AFF549D00433BC18299E2D229A934DCD1667A65B06056`

The Domain record model carries the immutable intent digest, canonical payload, predecessor hash and event hash. The verifier checks stream identity, contiguous sequence, unique EventId, predecessor chain, canonical event payload/hash and final stream head. Checkpoint signing, trusted-key resolution and immutable anchoring are expressed as provider ports rather than fake production key or WORM implementations.

### 2.3 PostgreSQL append and source Outbox

The PostgreSQL append adapter:
- opens a local transaction, materializes/locks the stream head and obtains database time;
- resolves global EventId idempotency before sequence allocation;
- writes the canonical event and advances the stream head in the same transaction;
- refuses to commit unless both event insert and head advancement occurred;
- uses a read snapshot for chain verification.

The source Outbox adapter requires the caller's active Npgsql connection/transaction, does not create or commit a second transaction, inserts immutable intent plus initial delivery state atomically, enforces same-EventId/same-digest replay and rejects changed-digest or missing-delivery-state conflicts. The worker's schema-scoped capability is limited to reading immutable envelopes and changing delivery-state columns; the disposable proof includes negative checks against ledger and immutable payload access.

## 3. Defects found and corrected in this pre-review

The following source findings were reproducible by inspection and are corrected in the #145 branch. Exact-head test results after these commits are still required.

| Finding | Risk | Correction |
|---|---|---|
| Contracts and Domain did not apply the same required-code validation. Contracts rejected decomposed Unicode instead of canonicalizing it, accepted leading/trailing whitespace, rejected all controls and imposed a 128-character limit; Domain NFC-normalized but did not enforce the same whitespace/control/length rules. | A source worker could persist an intent accepted by Contracts which the canonical API later rejects, producing avoidable permanent quarantine; equivalent input may also be treated differently across layers. | Both normalizers now apply NFC normalization, reject leading/trailing whitespace, reject control characters, enforce the same 128-character maximum and use strict UTF-8 validation. A shared parity test covers NFC input and negative cases for whitespace, controls and excessive length. The approved golden vector remains covered. |
| Appender idempotent replay returned a receipt when only the stored IntentDigest matched; it did not revalidate the persisted canonical record. | Corrupted event payload/hash state could receive a duplicate receipt instead of failing closed. | The replay path now calls `AuditEventCanonicalizer.VerifyRecord(existing)` before returning any receipt. A corrupted-record replay test asserts fail-closed behaviour. |
| Worker options allowed `MaximumRetryDelay` values above 24 hours, while the persistence adapter accepts retry scheduling only up to 24 hours. | A transient failure could make the dispatcher call the adapter with an unsupported delay and leave the lease in flight until expiry. | Configuration validation now rejects a maximum delay over the persistence contract's 24-hour limit; a boundary test covers the excess case. |
| The previous Windows PostgreSQL 18 job installed and verified PostgreSQL, but only executed the Persons Migration 0016 test. AuditSecurity's real adapter/Outbox integration test ran on Linux only. | The required Linux/Windows PostgreSQL parity claim for the base adapters was not evidenced. | The Windows PostgreSQL script now creates a separate marker-verified disposable database named `mdgsm_identityaccess_disposable_<run>_<attempt>`, sets the test-only connection string, executes `AuditSecurityPostgresAdapterTests`, and drops the database during cleanup. The CI spec validator now fails if this Windows proof invocation is removed. |

No production SQL, DDL, role, LOGIN, membership, grant, key, credential or API endpoint was added as part of these corrections.

## 4. CI evidence and exact-head handling

### 4.1 Evidence observed before the corrective commits

On the original #145 pull-request merge ref `1556642d0a1211b29328ed00a8f3f3f14dece04a` (source head `5d2a41fc21d3f622eb4eb793d593940a1fdc2c2c)), the following workflows completed successfully:

- Project Charter Owner Gate;
- Windows Installer + API Service Integration;
- CodeQL;
- MD-Gsm Persons Module Gates (13/13 jobs).

The foundation build produced the AuditSecurity Contracts, Domain and Application assemblies with zero warnings and zero errors; the non-integration suite passed 284/284 tests. The Linux PostgreSQL 18.6 integration run explicitly passed `AuditSecurityPostgresAdapterTests.Postgres_append_and_source_outbox_are_atomic_idempotent_and_verifiable`.

The previous Windows PostgreSQL job passed its installer/migration checks and the Persons Migration 0016 archive test, but it did **not** execute the AuditSecurity adapter test. Therefore that older green result is not cross-platform AuditSecurity evidence.

### 4.2 Required post-correction evidence

The source and test corrections above changed the branch after the evidence in §4.1. Those earlier workflow successes do not transfer to the corrected HEAD. The full required workflows must pass again on the final commit containing this report and the updated checksum manifest. The Windows PostgreSQL job must now include the AuditSecurity adapter/Outbox test in its log.

## 5. Owner/contract status and explicit non-authorization

The shared Source Outbox Contract v1.0 is an implementation contract. Its status expressly leaves source-module adoption and production API/Worker acceptance open. The earlier cross-module owner disposition accepted this contract **with conditions**; it did not accept per-source adoption, production ACK implementation, API/Worker deployment or operational readiness.

The durable-ACK physical contract v0.1 remains a proposal. It identifies Migration 0022 as the candidate receipt migration, depends on the final 0011 event keys and explicitly says SQL/DDL, Runtime and G1 are NOT AUTHORIZED. The migration registry lists 0011 for the central ledger and 0022 for durable ACK/receipt scope as reserved/not SQL-authorized. The 0022 reservation text still references its WG-0 registry proposal and canonicalization through the WG-0 review/merge process; confirm that registry-only decision before treating it as canonical. No Migration 0011 or 0022 SQL is present in this PR and none is authorized by this review.

The following remain outside the accepted base package and must stay separately gated:

1. **Production durable ACK:** the physical 0022 receipt table/FK/constraints and atomic event+stream-head+receipt transaction are not implemented or deployed. An HTTP response or source-side ACK reference alone must not be described as the final production receipt implementation.
2. **API/Worker runtime:** `HttpAuditEventIngestionClient` is an outbound client and the Application adapter exists, but this PR does not add the Host API ingestion endpoint, hosted delivery worker, production authentication/mTLS configuration, scheduler, service registration or per-source runtime adoption.
3. **Per-source Outbox DDL:** each source module still needs its own accepted physical contract, migration reservation and explicit SQL authorization. Migration 0011 is not an Outbox migration.
4. **Checkpoint trust/immutability:** signer, trusted-key resolver and immutable-anchor interfaces are ports. Production HSM/KMS custody, key rotation/revocation, immutable/WORM storage, independent checkpoint verification and operational recovery evidence are not established here.
5. **Operations and compliance:** alerting, source reconciliation, replay/recovery runbooks, retention/legal-hold hand-off, backup/restore and real production least-privilege deployment remain open.
6. **Independent exact-head review:** no independent review submission was present in the initial #145 review readback. The exact final head must be reviewed by the designated independent reviewer.

## 6. Review recommendation

**Technical recommendation:** the base Contracts/Domain/Application/PostgreSQL source package is structurally coherent after the corrections in §3, subject to passing the new exact-head tests and the independent review. Preserve the current narrow authorization boundary; do not expand this PR into migration/runtime/production work.

**Do not mark PR #145 accepted or ready to merge solely from this internal assessment.** The stage exit requires:
- successful exact-head build, tests, checksum verification, Linux and Windows PostgreSQL 18 AuditSecurity adapter tests, CodeQL and the required CI/evidence jobs;
- submitted independent Security/Architecture review with no unresolved blocking finding;
- Product Owner disposition of that review and the bounded base-package acceptance.

This report itself is not a reviewer approval, owner signature, migration authorization, G1/runtime authorization, production deployment record or merge approval.

## 7. Source references

- [PR #145](https://github.com/Md-gsm/MD-Gsm1/pull/145)
- [PR #92 source/reference and successor trace](https://github.com/Md-gsm/MD-Gsm1/pull/92)
- [Source Outbox Contract v1.0](../architecture/MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001_v1.0.md)
- [Durable ACK Physical Contract Proposal v0.1](MDG-AUDITSECURITY-DURABLE-ACK-PHYSICAL-CONTRACT-001_v0.1.md)
- [Migration Sequence Registry](../data/MIGRATION_SEQUENCE_REGISTRY_FA.md)

**END — AuditSecurity Base Package Technical Review and Acceptance Readiness v0.1**
