# MDG-ACC Manual Journal lifecycle — Implementation record

| Field | Value |
|---|---|
| Record | MDG-ACC-MANUAL-JOURNAL-0057-IMPLEMENTATION-001 |
| Version | 0.1 |
| Date | 2026-12-28 |
| Status | **Implementation in PR — PostgreSQL 18 Linux/Windows CI and independent review pending** |
| Migration | `0057_manual_journal_lifecycle.sql` |
| Canonical ledger | `accounting.journals` / `accounting.journal_lines` |

## 1. Scope and architecture

Manual Journal is an Accounting-owned command path over the existing General Ledger. It does not create `manual_journals`, `manual_journal_lines` or any second canonical financial-fact store. Manual, Opening Balance and General Posting retain separate origin invariants while sharing the canonical `accounting.journals` and `accounting.journal_lines`.

Migration 0057 is ordered after the merged WG-0 reservation PR #312. This implementation is limited to the authorized manual lifecycle. It does not enable automatic source events, Accepted Posting Rules, Tax, Inventory/Treasury adapters, a Posting Release or Go-Live.

## 2. Database implementation

Migration 0057 extends the canonical Journal origin vocabulary with `MANUAL_JOURNAL` and adds only supporting Accounting-owned evidence:

- `manual_account_authorizations`: append-only ALLOW/BLOCK, tied to the exact current COA definition version, effective date range, recorded Owner decision evidence, source digest/locator, command identity and same-transaction AuditIntent.
- `manual_journal_command_receipts`: immutable command/idempotency/request digest/actor/result witnesses for create, draft update and finalize, plus linked correction/reversal creation.
- `manual_journal_history`: append-only lifecycle history bound to the exact command receipt and same-transaction Outbox event.

All authorization is missing/BLOCK by default. The migration seeds **zero** account authorization rows. Owner authorization requires a live Product Owner session and source-backed owner-decision evidence. An ALLOW is accepted only for an exact current ACTIVE usable leaf account with `CONTROL_ONLY`, resolved Nature/NormalBalance, supported date range and no unsupported subledger/tax contract. Prohibited 110809 is rejected. Migration 0054's 81 `MANUAL_JOURNAL = BLOCKED` dispositions are not updated.

The Manual branch is added to the existing M0050/M0053 Journal insert/update/line and deferred-balance guards. In particular, M0053's canonical deferred Journal balance trigger is extended so it does not misclassify Manual Journals as Opening Balance at COMMIT. The Outbox event allow-list preserves Opening Balance, General Posting and FiscalPeriod events from the existing migrations.

## 3. Command boundary and transactions

Runtime does not receive direct INSERT/UPDATE/DELETE/TRUNCATE access to Journal, JournalLine, authorization, receipts or history tables. It receives EXECUTE only on bounded `SECURITY DEFINER` Accounting functions.

Commands validate the live IdentityAccess session and exact permission in the same API transaction; the SQL command rechecks the live session and actor Organization. Expected aggregate versions, advisory command/idempotency/account locks, exact-period row locks, immutable receipts, unique lineage and audit linkage protect retries and concurrency.

- Draft create: one canonical header in DRAFT; a reversal draft gets exact inverted lines from its finalized source.
- Draft update: only the exact receipt-bound update command can replace lines while the aggregate remains DRAFT; every edit adds history and Outbox.
- Finalize: one-way DRAFT to FINALIZED transition; requires at least two lines, positive integer IRR on exactly one side per line, normal-side compatibility, equal totals and checked bigint range.
- Correction: a new linked Journal; never mutates its target.
- Reversal: a new linked Journal with exact source line inversion and identical AccountId/AccountCode/definition-version/snapshot/dimensions; one reversal per source.
- Unknown commit: client retains the same command identity for receipt replay/reconciliation; it does not claim rollback without proof.

Finalization is serialized with M0055 FiscalPeriod close by locking the same exact Organization/FiscalPeriod row. The DB checks both date and status under the lock.

## 4. Runtime implementation

The implementation adds Accounting Contracts, Application service, PostgreSQL persistence store, DI registrations, secured API routes, authenticated client methods and an RTL WPF workspace.

API operations:
- GET list/read and authorized account options.
- POST create manual/correction/reversal Draft.
- PUT update Draft using expected version.
- POST finalize.
- POST record evidence-backed Owner account authorization.

The desktop workspace selects a FiscalPeriod and Persian-calendar date, presents only server-authorized account options, edits integer-IRR debit/credit rows, displays lifecycle/history and requires explicit save/finalize commands. A zero-length authorized account list keeps line addition disabled. Reversal uses the dedicated `finance.voucher.reverse` permission; ordinary/correction finalization uses `finance.voucher.post`. Database authorization remains authoritative.

## 5. Disposable evidence and release gates

The PostgreSQL 18 proof is guarded by the `MDGSM_DISPOSABLE_TEST_DB` database marker and runs in an explicit transaction that is rolled back. It uses disposable account-definition versions and Owner evidence only inside that transaction. It exercises missing account authorization, exact Owner authorization/replay, prohibited 110809, balanced Draft, stale version, finalization/replay/changed payload, correction, exact reversal, duplicate reversal, immutability, read projections and preservation of the 81 blocked channel dispositions.

The proof is connected to:
- Finance 7D Linux PostgreSQL 18 runner.
- Windows PostgreSQL 18 migration runner after the FiscalPeriod lifecycle proof.
- Migration registry/checksum static validator and CI path filters.

**Evidence status:** the source, static validator and CI wiring are in the implementation branch. The Linux/Windows PostgreSQL 18 checks, exact-head .NET build/tests and independent supervisor review must pass before merge. No claim of those results is made by this record.

## 6. Explicit non-goals

No production database apply, manual-account ALLOW seed, bulk account activation, automatic Posting release, positive FE rules, module event activation, direct Runtime DML grants, production credentials, new database LOGIN/roles, tax/legal-rate activation or Go-Live is part of this PR.
