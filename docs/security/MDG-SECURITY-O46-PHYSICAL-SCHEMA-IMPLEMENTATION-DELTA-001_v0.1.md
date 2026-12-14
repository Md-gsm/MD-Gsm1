# O-46 Physical Schema Implementation Delta — Migration 0010

| Field | Value |
|---|---|
| Record | MDG-SECURITY-O46-PHYSICAL-SCHEMA-IMPLEMENTATION-DELTA-001 |
| Version / date | 0.1 / 2026-12-04 |
| Related reservation | Migration 0010 — IdentityAccess schema-only |
| Related design | O-46 replay/idempotency proposal v0.5 |
| Status | IMPLEMENTED IN SOURCE; INDEPENDENT REVIEW REQUIRED |

## 1. Purpose

This delta records two physical-schema details required to implement the fixed O-46 Issue/Claim contract without adding a fourth table, a third routine, a View, or a new database principal.

## 2. Issue request fingerprint

The v0.5 Issue signature receives `p_request_fingerprint` and requires an exact replay of the same immutable Issue request. The earlier physical-schema proposal described the challenge verifier and identifiers but did not persist the Issue fingerprint.

Migration 0010 therefore adds `identity.bootstrap_challenges.issue_request_fingerprint bytea NOT NULL`, constrained to 32 bytes. The fixed Issue routine must compare this value when the same `installation_id + setup_operation_id + challenge_request_id` is retried. Reuse of that request identifier with any changed immutable field or fingerprint must fail as a conflict. The raw challenge remains absent from PostgreSQL; only the SHA-256 verifier and the non-secret request fingerprint are stored.

## 3. Receipt identity

Migration 0010 uses `bootstrap_operations.setup_operation_id` as the stable receipt identity returned as `receipt_id`. The table has exactly one row per `setup_operation_id`, and the Claim routine returns the same immutable identifier on `COMMITTED_MATCH`. No separate receipt table or fourth table is introduced.

## 4. Constraints preserved

- Exactly three O-46 state tables: `product_owner_bindings`, `bootstrap_challenges`, and `bootstrap_operations`.
- One nullable `identity.accounts.display_name` column, constrained only for bootstrap accounts.
- No role, LOGIN, membership, grant, routine, View, sequence, trigger, seed, credential, or runtime activation is created by Migration 0010.
- The owner-binding row is append-only for the function owner; the routine-owner/ACL package is separate from this schema migration.
- The migration is source-only until PostgreSQL 18 disposable tests and independent review pass. No Production database has been changed.

## 5. Required review

The independent reviewer must verify the new Issue fingerprint column, the receipt identity mapping, every FK/unique/partial index, and the migration's exact scope against the v0.5 replay contract before the SQL/DDL package is accepted for deployment.
