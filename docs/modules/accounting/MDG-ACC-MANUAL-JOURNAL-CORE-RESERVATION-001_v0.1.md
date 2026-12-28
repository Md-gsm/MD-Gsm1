# MDG-ACC Manual Journal lifecycle — Migration 0057 reservation

| Field | Value |
|---|---|
| Record | MDG-ACC-MANUAL-JOURNAL-0057-RESERVATION-001 |
| Date | 2026-12-28 |
| Status | **RESERVED — SQL NOT AUTHORIZED** |
| Data owner | Accounting (ACC-01, ACC-02, FY-01) |
| Migration custody | WG-0 |
| Target migration | `0057_manual_journal_lifecycle.sql` |
| Parent baseline | `main` at `c11def6cf8b1a2c248de01d38c938b5d8e5bc218` (after PR #311) |
| Canonical storage | `accounting.journals`, `accounting.journal_lines` |

## 1. Purpose

Implement a user-entered, Accounting-owned Journal lifecycle on the existing canonical General Ledger. This is not a second ledger and must not create parallel `manual_journals` or `manual_journal_lines` financial fact stores.

The execution target is an actual PostgreSQL 18 transaction path for Draft create/edit, Finalize, Correction and Reversal, with durable command receipts, source-local AuditIntent/Outbox, append-only history, idempotent retry, optimistic concurrency and database-enforced balance/period invariants.

## 2. Existing baseline and hard boundaries

- Migration 0050 owns the opening-balance document path and its existing Journal origin.
- Migration 0053 extends the same Journal/JournalLine tables for trusted, rule-driven `GENERAL_POSTING`; it does not implement a user-entered manual voucher lifecycle.
- Migration 0054 explicitly records `MANUAL_JOURNAL = BLOCKED` for all 81 usable account definitions. Those rows remain immutable and are not rewritten.
- Migration 0055 owns the FiscalPeriod lifecycle and serializes period transitions against journal operations.
- Migration 0056 adds only `finance.period.create`; it does not authorize or activate manual voucher access.
- Accounting remains the canonical owner of ACC-01 / ACC-02 / FY-01. AuditSecurity remains the owner of the central Audit ledger. Accounting writes only its local AuditIntent/Outbox contract in the same transaction.
- No direct foreign-module FK, duplicated Party, Inventory, Treasury or Sales/Purchasing facts, second ledger, or central Audit ledger is permitted.

## 3. Reserved schema scope

Migration 0057 may extend the existing `accounting.journals` and `accounting.journal_lines` with a distinct `MANUAL_JOURNAL` origin and explicit manual document kind. It may add only supporting Accounting-owned objects needed for this aggregate:

1. **Manual account authorization** — an append-only, exact-account-definition-version gate. Its default and missing state are BLOCKED. It must not alter Migration 0054's immutable blocked dispositions, promote all 81 accounts, or infer authorization from ACTIVE lifecycle status, COA presence, opening-balance eligibility, or a successful domain test. An ALLOW requires explicit source-backed Owner decision evidence and all structural/account controls (usable non-prohibited leaf, exact current definition, verified Nature/NormalBalance, effective date, and applicable account restrictions). If that evidence is absent, finalization must fail closed.
2. **Manual command receipts** — immutable one-per-command idempotency/payload witnesses for create, draft update, finalize, correction and reversal. A repeated command with identical identity and payload returns the original committed result; reuse with a changed payload is a conflict. An ambiguous commit is reconciled from the persisted receipt, never reported as a successful rollback without evidence.
3. **Manual Journal history** — append-only lifecycle events with actor, reason, aggregate version, UTC timestamp and linked same-transaction AuditIntent. Draft edits are history-bearing; finalized facts are not overwritten.
4. **Journal lineage** — correction and reversal links on the canonical Journal, with a unique one-reversal-per-finalized-source constraint. A correction is a new Journal and never mutates its target. A reversal is a new Journal with exact debit/credit inversion and pinned account-definition snapshots.
5. **Audit Outbox vocabulary** — extend the Accounting-owned event allow-list for manual Journal creation, draft update, finalization, correction and reversal. Insert the immutable event payload and pending delivery row atomically with the Journal mutation and receipt.

No new canonical Journal/JournalLine fact tables are permitted.

## 4. Required transaction and database invariants

- Draft create/edit and all state transitions execute through one Accounting command boundary. Runtime must not receive broad direct UPDATE/DELETE access to immutable financial facts.
- Each command carries a stable command ID, idempotency identity, request digest, actor reference, reason and expected Journal version where a mutable aggregate is involved.
- Lock idempotency identity before replay detection; lock Journal and exact Organization/FiscalPeriod rows before applying a transition. Use a compare-and-swap expected version; stale writes return a conflict and cannot overwrite a concurrent edit.
- The Journal's Organization, FiscalPeriod and date must match an exact Open period. Finalization takes a lock that serializes against FiscalPeriod close and rechecks status/date under that lock.
- Drafts may be incomplete while being edited; Draft status must never be treated as posted or included in finalized-ledger balances. Finalization requires at least two valid lines, at least one Debit and one Credit, positive integer IRR on exactly one side per line, and exact equality of total Debits and Credits without bigint overflow.
- Finalized Journal headers and lines are immutable at the database boundary. Only a separate, linked Correction or Reversal can change the accounting effect.
- Reversal must invert every source line exactly, preserve its AccountId/AccountCode/definition version and dimension snapshot, use a distinct command/idempotency identity, and be impossible more than once for the same finalized Journal.
- Every committed command has exactly one durable receipt and corresponding immutable history/AuditIntent linkage. Failure before commit leaves none of those facts; unknown commit is reconciled by receipt.
- SQL constraints/triggers and deferred commit-time checks are authoritative; application-only validation is insufficient.
- All money is integer IRR (`bigint`); floats/decimal approximations are prohibited for Journal amounts.

## 5. Application/API boundary

- Add Accounting Contracts/Domain/Application/Infrastructure types for manual Journal commands and reads, reusing the canonical Journal aggregate semantics and existing PostgreSQL/IdentityAccess/AuditSecurity boundaries.
- API authorization is evaluated against the current live session and exact permission in the same request transaction. Use existing permission keys only where their semantics match: `finance.read`, `finance.voucher.create`, `finance.voucher.post`, and `finance.voucher.reverse`. Do not silently grant a new permission to employee roles or expand the approved role matrix in this migration.
- Draft create/update/correction require create permission; finalization requires post permission; reversal requires reverse permission; read requires read permission. Database account eligibility remains an independent gate.
- No source-module validator, automated Posting Rule, positive financial-event mapping, Tax rate, Tax Matrix, Inventory/Treasury side effect, or other module adapter is added.

## 6. Required disposable PostgreSQL 18 proof

The implementation PR must include fresh-database migration/replay and exact-head proofs on Linux and Windows, with the disposable marker required. At minimum:

1. Migration ordering, checksum parity, fresh apply, exact replay, changed-checksum refusal, and preservation of pre-existing 0050/0053 Journals.
2. Valid balanced manual Journal create/edit/finalize against a test-only, fully evidence-backed manual-account authorization fixture; prove that the fixture does not change any production/mainline account authorization.
3. Reject zero/one-line, unbalanced, zero/negative, both-sided, overflow, prohibited 110809, summary/non-leaf, stale definition, missing evidence, missing manual authorization, wrong organization/period/date and closed-period cases.
4. Prove create/edit draft command replay, changed-payload idempotency conflict, concurrent same-command requests, concurrent conflicting draft edits, stale expected version and exact one-commit outcome.
5. Prove concurrent Finalize versus edit, Finalize versus FiscalPeriod close, duplicate reversal races and unknown-commit receipt reconciliation.
6. Prove append-only UPDATE/DELETE/TRUNCATE guards, finalized Journal/JournalLine immutability, complete history/Outbox/receipt linkage, correction linkage and exact reversal snapshot parity.
7. Prove permission denial, revoked/expired session denial, organization-scope denial and distinct create/post/reverse permission checks; do not broaden grants.
8. Unit/domain/contract/API tests, migration registry/resource/checksum tests, and CI security checks.

## 7. Explicit exclusions

This reservation does not authorize SQL/DDL or schema apply, production database apply, runtime broad table grants, production role/LOGIN/membership/credential changes, Posting Release, automatic FE Posting, accepted Posting Rules, account-wide Manual Journal activation, bulk COA authorization, Tax activation, Inventory opening, Treasury, Sales, Purchasing, RepairOperations adapters, or Go-Live.

It reserves only the Migration 0057 slot. SQL authoring begins only after this reservation is canonical on `main` and the Product Owner's implementation authorization for this exact scope is recorded. No production database is to be migrated as part of this stage.
