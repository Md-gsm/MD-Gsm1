# AuditSecurity Durable Acknowledgement — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-AUDITSECURITY-DURABLE-ACK-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0022 — `database/migrations/0022_auditsecurity_durable_acknowledgements.sql` |
| Owner | AuditSecurity |
| Depends on | 0011 canonical ledger contract and its accepted event identity/stream semantics |
| Status | PROPOSAL — AUDITSECURITY / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Purpose and ownership

Migration 0022 adds the durable acknowledgement/receipt record for an event already accepted into the canonical AuditSecurity ledger. AuditSecurity owns the canonical event ledger, stream order, chain hash and receipt. Migration 0011 remains the sole owner of stream heads and immutable canonical event records. Migration 0022 MUST NOT redefine or copy those objects.

The source module owns its local business facts and local transactional Outbox. Source-owned Outbox tables are excluded from 0022 and need a separate source-module contract, WG-0 reservation and SQL authorization. Platform owns endpoint authentication, service availability, worker operations and deployment trust; it does not own receipt semantics or source facts.

## 2. Proposed physical shape

Proposed schema: `audit_security`, matching the current AuditSecurity persistence adapter configuration.

### 2.1 `audit_security.append_receipts`

| Column | Proposed type | Contract |
|---|---|---|
| `receipt_id` | `uuid` | Primary key; server-generated UUIDv7 |
| `event_id` | `uuid` | NOT NULL, UNIQUE; identifies one canonical ledger event |
| `audit_stream_id` | `uuid` | NOT NULL; exact stream of the accepted event |
| `stream_sequence` | `bigint` | NOT NULL; positive sequence assigned by the 0011 stream append |
| `contract_version` | `text` | NOT NULL; exact ingestion contract version |
| `intent_digest` | `bytea` | NOT NULL; exactly 32 bytes, digest of canonical source intent |
| `event_hash` | `bytea` | NOT NULL; exactly 32 bytes, canonical chain hash |
| `accepted_at_utc` | `timestamptz` | NOT NULL; database-generated UTC time |

The receipt references the existing event using an internal same-owner FK to the 0011 event row, subject to confirmation of its final key name and exact constraint target before SQL authorization. It is not a second event payload, source Outbox record, checkpoint, anchor or hash-chain implementation. A candidate unique constraint on `(audit_stream_id, stream_sequence)` prevents two receipts from claiming the same accepted sequence; the exact relationship is verified against the 0011 canonical key.

No caller-supplied receipt timestamp, stream sequence, event hash or receipt identity is authoritative.

## 3. Atomic append and idempotency

1. AuditSecurity normalizes and validates the incoming versioned submission and computes the canonical IntentDigest before persistence.
2. One AuditSecurity-local transaction locks the relevant stream head, resolves any existing EventId, and then performs the 0011 event insert/head advance and 0022 receipt insert atomically.
3. For a new EventId, the receipt is created only after the canonical event values (stream, sequence, digest and hash) are determined, but before the same transaction commits.
4. For a replay with the same EventId and same canonical digest, return the original persisted receipt with `Duplicate=true`; do not allocate another sequence or receipt.
5. The same EventId with a different digest is an integrity conflict. Do not overwrite, rebind or silently quarantine the existing receipt.
6. If a previously committed event has no corresponding receipt, treat this as an integrity defect and fail closed. Do not synthesize a receipt from an unverified HTTP retry. A separately authorized repair/reconciliation procedure must preserve the evidence trail.
7. A 2xx HTTP response is not proof by itself. The source worker validates EventId, stream, sequence, ContractVersion, IntentDigest and EventHash against the persisted local Outbox intent and active lease before storing ACKNOWLEDGED.

This makes canonical event acceptance and durable receipt commit one atomic database outcome; a transport disconnect after commit is resolved by replaying the identical EventId and intent.

## 4. Integrity, access and retention

Receipt rows are append-only. UPDATE, DELETE and TRUNCATE are prohibited for ordinary application and worker identities. Receipt reads are event-class authorized through the AuditSecurity source contract; receipt existence does not grant access to event payloads or security-classified fields.

The proposed table stores only the bounded acknowledgement envelope. It MUST NOT store source payload copies, credentials, bearer tokens, authentication/session tokens, passwords, OTP/recovery material, private keys or unnecessary personal data. Event visibility remains separately classified and filtered.

No checkpoint/anchor, signing key, WORM reference, source delivery state, source retry counter or operational worker lease is introduced by this migration.

## 5. Required PostgreSQL 18 disposable proof

- New event + stream-head advance + receipt commit atomically; forced failure rolls all three back.
- Same EventId/same digest replay returns the identical receipt and original sequence.
- Same EventId/different digest is rejected without changing ledger or receipt.
- Concurrent duplicate submissions serialize and produce one event and one receipt.
- Receipt FK/uniqueness, exact 32-byte digests/hashes and positive sequence are enforced.
- Unknown-commit replay after server commit/connection loss returns the persisted receipt.
- Event-without-receipt and receipt-with-mismatched event/stream/sequence are detected and fail closed.
- Unauthorized UPDATE/DELETE/TRUNCATE are denied; event payload classification is unchanged.
- Source worker rejects wrong EventId, stream, sequence, ContractVersion, digest, hash or expired lease.
- Linux and Windows PostgreSQL 18 CI use marker-verified disposable databases only.

## 6. Decisions required before technical acceptance

AuditSecurity must confirm the exact event table/key names from the finalized 0011 schema, whether receipt ID is UUIDv7 or another stable opaque reference, the precise uniqueness relationship, and the repair/reconciliation policy for legacy event rows without receipts. Platform/Security must accept authenticated transport, service identity, worker lease and endpoint trust without adding production principals or grants through 0022. DBA must accept ownership, FK/constraint implementation, append-only enforcement and query plans.

## 7. Non-authorization

This is a physical design proposal only. It does not authorize 0022 SQL authoring/apply, modify Migration 0011, add source Outbox tables, create checkpoint/anchor resources, provision LOGINs/roles/grants/credentials, register a production API/worker, activate runtime/G1 or change a production database.

**END — MDG-AUDITSECURITY-DURABLE-ACK-PHYSICAL-CONTRACT-001 v0.1**
