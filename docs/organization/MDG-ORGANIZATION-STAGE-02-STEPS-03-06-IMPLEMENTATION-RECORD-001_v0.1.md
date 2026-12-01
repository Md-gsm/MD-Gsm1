# Organization Stage 2 — implementation record for steps 3–6

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-STAGE-02-STEPS-03-06-IMPLEMENTATION-RECORD-001 |
| Version / Date | 0.1 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Status | DOMAIN / APPLICATION LOGIC AND TESTS ADDED; EXACT-HEAD CI / DURABLE PERSISTENCE / LEGAL OPERATIONS / G1 OPEN |
| Governing authority | MDG-ARCH-MASTER-001 v3.0.4; O20-E Data Ownership v0.7; O20-E Records Retention v0.7 |

## 1. Scope and authority boundary

This record covers Stage 2 steps 3 through 6 in their required order. It records source-level policy behavior and its unit/contract tests only. It does not authorize or claim production Organization activation, schema changes, DDL, migrations, database grants, API exposure, workers, data deletion, Legal Hold operations, or Go-Live. PR #92 remains Draft/open/unmerged.

## 2. Step 3 — policy normalization

Implemented in `OrganizationDomainModel.cs` and `OrganizationPermissionCode.cs`:

- BusinessCode validates UTF-16 scalar correctness, normalizes to Unicode NFC, trims outer Unicode whitespace, rejects Control and Format characters and any remaining whitespace, and preserves case, punctuation, non-ASCII letters and digits.
- `BusinessCodeUtf8Comparer` compares normalized code values by UTF-8 bytes for deterministic PostgreSQL UTF-8 C-collation-compatible ordering; equality remains exact ordinal equality.
- Permission codes must already be lowercase ASCII, dot-separated, and syntactically valid. The value is not rewritten and syntax validation does not mean IdentityAccess recognizes the key.
- No `organization.*` key, role mapping, seed or grant was added. The existing IdentityAccess PermissionCatalog remains the authority; the candidate `organization.branches.read` key remains unknown.
- Tests cover NFC equivalence, outer trim, case sensitivity, Persian digits, embedded whitespace, controls, format characters, exact permission syntax and unknown-key denial boundary.

**Boundary:** PostgreSQL unique indexes, collision reports against existing persisted rows and database collation integration remain unverified because product DDL is not authorized.

## 3. Step 4 — immutable change history

Implemented in `OrganizationHistoryRecord.cs` and Application contracts:

- History records require immutable event ID, actor, optional subject, approval mode and valid approver attribution, resource, canonical operation code, reason, UTC occurrence/effective times, positive aggregate version, idempotency key and correlation ID.
- Changed fields are constrained by an explicit Organization-owned field allow-list; each record requires at least one real before/after transition and rejects duplicate fields.
- Input collections are copied and exposed read-only.
- `IOrganizationHistoryWriter.AppendAsync` requires the same `IOrganizationTransaction` as the aggregate change; `IOrganizationHistoryReader` is read-only. There is no update/delete port.

**Boundary:** this is the immutable record and transactional application contract, not durable persistence. No history table, PostgreSQL adapter, migration, retention worker or production writer is created. The accepted Platform lock order and G1 consumer gate remain open.

## 4. Step 5 — Legal Hold

Implemented in Domain and Application contracts:

- Legal Hold states are `Clear`, `Active`, `Pending`, `Unknown`, and `Unavailable`.
- A non-blocking result requires a versioned policy and verified coverage of primary records, historical versions, local outbox, replicas, exports, backup media and external immutable evidence.
- Partial coverage, missing policy version, active/pending/unresolved state or resolver unavailability blocks archive/disposal.
- Branch and Warehouse archive preconditions now require a Legal Hold evaluation; the Domain rejects any result that is not authoritatively clear.
- Application exposes only an evaluation port; it does not add a place/release command or infer who may exercise legal authority.

**Boundary:** legal/records authority, hold trigger taxonomy, review/release workflow, evidence verification for actual media, backup/export integrations, operational alerts, production resolver and destructive-disposal controls remain open. The test-generated clear evidence is a fixture only, not production proof.

## 5. Step 6 — Retention Policy

Implemented in `OrganizationRetentionPolicy.cs` and Application contracts:

- The evaluator recognizes the owner-approved internal v0.7 baselines: 10 years from the financial-year-end anchor for commercial/financial evidence; 10 years from the sensitive-change anchor for permission/role/ownership changes; and 2 years from the later of log creation or approved event-closure anchor for technical/security logs that are not linked to commercial/financial evidence.
- Overlapping classes use the latest applicable expiry. A technical-only classification linked to financial evidence is rejected as a classification conflict.
- Judicial/audit/Legal Hold evidence remains retained until formal authorized release.
- A missing class, missing/unknown schedule version, unconfirmed legal classification, missing trigger date, unresolved Hold, or incomplete Hold coverage never creates an expiry date.
- Branch/Warehouse and Account assignment history are not silently assigned a 10-year period; without separate accountable record-class evidence they remain Unclassified.
- A passed period returns `ReviewRequired` only. `CanDispose` is deliberately always false; there is no delete/purge operation.

**Boundary:** the internal baselines are not a legal opinion or universal classification. Iran counsel/records authority must classify the operator and actual record classes, confirm controlling Persian law and triggers, approve media treatment, hold authority/release and lawful disposal. No purge worker, deletion grant, DDL or production schedule is authorized.

## 6. Ordered acceptance status

| Step | Source-level outcome | Remaining independent acceptance |
|---|---|---|
| 3. Policy normalization | Implemented with unit tests | Exact-head CI; PostgreSQL collision/uniqueness proof after DDL authorization |
| 4. Change history | Immutable record and transactional ports implemented | Durable PostgreSQL adapter and end-to-end atomic integration after G1/schema authorization |
| 5. Legal Hold | Typed fail-closed evaluation and archive guard implemented | Legal/records authority, operational placement/release, complete real-media coverage and independent proof |
| 6. Retention Policy | Versioned internal-baseline evaluator implemented; no disposal path | Operator/record-class legal classification, approved trigger/schedule, Hold/disposal operations and independent proof |

Steps 3–6 do not close Organization G1, O20-E, O-20, O-21, production PostgreSQL/API identity, AuditSecurity durable ACK, or Gate D. PR #92 must remain Draft until all its binding packages and independent gates are accepted.

**END — implementation record v0.1**
