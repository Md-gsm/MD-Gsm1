# Platform Settings — Physical Resource Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-PLATFORM-SETTINGS-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 (through a reviewable child PR) |
| Migration reservation | 0021 — `database/migrations/0021_platform_versioned_settings.sql` |
| Status | **PLATFORM CONTRACT PROPOSAL — OWNER / DBA / SECURITY ACCEPTANCE OPEN** |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Purpose and ownership

Migration 0021 is reserved for the Platform-owned authoritative installation settings resource, `platform.settings`, with ownership, revision/concurrency and audit metadata.

Platform owns the resource, key namespace, validation and mutation policy. Other modules may consume only published Platform contracts; they must not read or write Platform tables directly. IdentityAccess `identity.system_settings` remains IdentityAccess-owned and is not a substitute for Platform settings.

This proposal does not claim that a Platform persistence module, table, resolver or migration already exists. The current repository tree contains no accepted Platform settings source/schema, and the O20/O21 owner decision packet v0.7 does not ratify a concrete physical shape.

## 2. Bounded scope

Included in 0021 proposal:
- Current authoritative value for each stable Platform setting key.
- Explicit value schema/version.
- Monotonic revision used for compare-and-swap updates.
- Creation/update attribution and UTC timestamps.
- Local integrity, uniqueness and indexes required by the above.

Excluded:
- IdentityAccess session/credential/recovery policies and `identity.system_settings`.
- Secrets, passwords, tokens, private keys, connection strings or credential material.
- Outbox tables (source-owned), central AuditSecurity ledger/ACK tables, Legal Hold and Retention.
- User preferences, business-module configuration, tax/legal rates or any owner-specific data.
- Database roles/LOGINs/grants, provisioning, runtime registration, production apply or G1.

## 3. Proposed physical shape

Proposed schema: `platform`, owned by Platform.

### `platform.settings` — current state

| Column | Proposed type | Contract |
|---|---|---|
| `setting_key` | `text` | PK; stable namespaced key; normalized and validated by Platform |
| `value_json` | `jsonb` | Non-secret setting value; validated against the key's published schema |
| `value_schema_version` | `integer` | Positive schema version for the value contract |
| `revision` | `bigint` | Positive, monotonically increasing revision; compare-and-swap token |
| `created_at_utc` | `timestamptz` | Server-generated UTC |
| `created_by_account_id` | `uuid` | Opaque server-authenticated AccountId |
| `updated_at_utc` | `timestamptz` | Server-generated UTC on accepted mutation |
| `updated_by_account_id` | `uuid` | Opaque server-authenticated AccountId |

The table shape is a proposal, not accepted DDL. It intentionally does not define a JSON payload schema, setting catalog, default value, or key list. Those must be published by Platform as versioned contracts before a setting can be added or consumed.

## 4. Mutation and concurrency contract

- Every mutation is a Platform-owned command with an authenticated server principal, explicit permission, reason, expected revision and idempotency key.
- Create requires expected absence; update/delete require exact expected revision. A stale revision returns a typed conflict and performs no write.
- Revision increments exactly once per accepted value change; no-op semantics must be explicitly specified and tested.
- The setting value, revision and audit intent are committed atomically in one Platform local transaction.
- No cross-module transaction or network call is held inside the settings row lock.
- Duplicate command key + same request fingerprint returns the original durable result; same key + different fingerprint is denied.
- Unknown-commit replay must recover the original setting revision and command result without duplicating audit intent.
- Only transient, classified database errors may be retried, with bounded retries; authorization, validation and concurrency conflicts are not retried as success.

## 5. Value validation and read behavior

- Values are JSON data only; never deserialize arbitrary CLR types or execute expressions from stored values.
- Each key has a Platform-published schema version, type, range/format, default/absence semantics and compatibility policy.
- Unknown key, unsupported schema version, malformed value or unavailable source fails closed for security-critical behavior.
- Consumers use a typed Platform contract/API and may cache only with a documented revision/invalidation rule. Direct SQL reads by other modules are prohibited.
- Secrets are not stored in `platform.settings`; secret references, if ever needed, require a separately approved secret-store contract and are not introduced by 0021.
- Settings affecting authorization, lockout, retention, legal/tax behavior or financial controls cannot be changed through generic unrestricted key/value CRUD. Each such setting requires a named owner, bounded command and independent approval policy.

## 6. Audit and history boundary

Platform owns command attribution and the local transaction boundary. AuditSecurity owns the canonical audit ledger and durable acknowledgement contract.

The source transaction may persist an AuditIntent/Outbox record only under the accepted source-owned Outbox contract and its own separately authorized schema reservation. Migration 0021 must not create a duplicate central ledger, ACK store or source Outbox.

The owner must decide whether setting history is represented by immutable AuditSecurity events only or also retained in a Platform-owned append-only revision table. No second history table is included until Platform, AuditSecurity and Records/Retention owners accept the retention, correction and Legal Hold semantics.

## 7. Required indexes and constraints

Minimum candidates:
- Primary key on `setting_key`.
- Check `revision > 0`.
- Check `value_schema_version > 0`.
- Non-null current value and required creation attribution.
- Index on `updated_at_utc` only if an accepted Platform maintenance/report query requires it; no speculative indexes.

Final collation/normalization of `setting_key`, maximum length, allowed namespace syntax and key retirement behavior require Platform decision.

## 8. Required PostgreSQL 18 disposable tests

1. Schema ownership and least-privilege denial for non-Platform writers/readers.
2. Key normalization, uniqueness and namespace rejection.
3. JSON value/schema-version validation at the Platform application boundary.
4. Create-if-absent and expected-revision compare-and-swap.
5. Two concurrent updates using the same expected revision: exactly one succeeds.
6. Revision monotonicity and overflow behavior.
7. Same idempotency key/same fingerprint replay; same key/different fingerprint denial.
8. Unknown commit replay returns the original result without duplicate revision or audit intent.
9. Atomic rollback of value/revision/audit intent on failure.
10. Outbox/AuditSecurity outage behavior: local intent durable, no false ACK.
11. Unsupported/unknown key and malformed critical setting fail-closed behavior.
12. Cross-module API contract tests proving no direct private-table access.
13. Linux and Windows PostgreSQL 18 CI against marker-verified disposable databases only.

## 9. Platform decisions required for acceptance

Platform must ratify:
- Key grammar, normalization, case sensitivity, length and namespace ownership.
- JSONB vs typed columns for any key that needs stronger database-level constraints.
- Whether revisions are per-key monotonic counters and exact create/update/no-op/delete semantics.
- Value schema publication, compatibility and migration policy.
- Setting deletion/retirement semantics; physical deletion is not assumed.
- Cache/invalidation contract and read availability behavior.
- Which settings are security-critical and their dedicated authorization/approval policies.
- Audit/history source, revision retention and Legal Hold interaction.
- Source Outbox table owner, reservation and SQL authorization, if audit delivery is implemented in this scope.
- Final table ownership, grants, SQL authoring authorization and exact Migration 0021 contents.

## 10. Non-authorization

This document is a design proposal only. It does not authorize product SQL/DDL, Migration 0021 authoring/apply, production schema, roles/LOGINs/grants/credentials, API/Desktop/Worker registration, permission keys/grants, source Outbox, Runtime, G1, merge or Go-Live.

**Disposition:** the 0021 resource boundary and review/test matrix are documented. Platform technical acceptance, exact physical semantics and explicit SQL authorization remain OPEN. Migration 0021 remains **RESERVED — SQL NOT AUTHORIZED**.

**END — MDG-PLATFORM-SETTINGS-PHYSICAL-CONTRACT-001 v0.1**
