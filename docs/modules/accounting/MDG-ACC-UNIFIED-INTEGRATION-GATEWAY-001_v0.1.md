# MDG-ACC Unified Accounting Integration Gateway

| Field | Value |
|---|---|
| Record | MDG-ACC-UNIFIED-INTEGRATION-GATEWAY-001 |
| Version | 0.1 |
| Date | 2026-12-28 |
| Status | **Owner-authorized implementation baseline; technical acceptance and Posting Release pending** |
| Owner | Accounting (ACC-01 / ACC-02 / FY-01) |
| Canonical ledger | `accounting.journals` / `accounting.journal_lines` |

## 1. Decision

MD-Gsm1 shall use one Accounting-owned integration gateway for every module. Manual and automatic Journal creation use the same canonical ledger and central accounting invariants. A module does not implement a separate accounting engine, choose arbitrary debit/credit accounts, write Journal rows, or mutate the COA.

The gateway is a single policy and transaction boundary, not a second ledger and not a mechanism for Accounting to own another module's business data.

## 2. Ownership and dependency rules

1. **Accounting owns** the Chart of Accounts, canonical Journal / JournalLine, FiscalPeriod, accepted Posting Rules, per-channel/account eligibility, manual Journal lifecycle, Posting receipts/history, local Accounting AuditIntent/Outbox and final posting transaction.
2. **Each source module owns** its operational documents, source state, source evidence, event identity, and its outbox entry created atomically with the source business transaction.
3. **AuditSecurity owns** the central Audit ledger. Accounting emits its local immutable AuditIntent/Outbox contract; it must not create a duplicate central audit ledger.
4. Consumers depend only on published module Contracts. Accounting must not query private tables of another module, infer source events from them, or copy that module's subledger facts.
5. The COA is exposed through read-only Accounting Contracts. No source module receives write access to COA definitions, eligibility, Posting Rules, Journals or FiscalPeriods.

## 3. Two posting channels, one ledger

### 3.1 Manual Journal

The user enters a draft through an Accounting command/API. Accounting validates the live session and exact permission, organization, open period/date, exact current COA definition version, account-level manual eligibility, dimensions/subledger obligations and evidence. Finalize is atomic and database-enforced. A finalized Journal is immutable; correction and reversal are new linked Journal aggregates. Draft editing is optimistic-versioned and idempotent.

Manual posting is never enabled merely because an account is ACTIVE in the COA. An explicit, evidence-backed, exact-definition-version manual authorization is required. Structural summary/non-leaf, prohibited, inactive, unresolved, or otherwise restricted accounts remain blocked. Manual account decisions are separate from Automatic Posting Rule authorization.

### 3.2 Automatic Posting

A source module commits its own business state and immutable outbox event in one source transaction. A dispatcher delivers the event at least once to the Accounting gateway. The gateway resolves the exact module/event validator, verifies source-owned committed state/evidence, loads the effective ACCEPTED Posting Rule and server-owned Tax Policy, calculates lines through registered deterministic handlers, checks event-specific account permission and exact organization/open period, then persists canonical Journal/JournalLine, snapshots, receipt, append-only history and local AuditIntent/Outbox atomically.

The source module supplies business facts, never arbitrary Journal lines or trusted account choices. Unknown modules, event types, validator versions, rules, tax policies, evidence, account permissions or periods fail closed.

## 4. Standard module integration contract

Every future source adapter uses the same versioned envelope and transport semantics. It contains source module and event type; source contract version distinct from aggregate version; immutable event and aggregate IDs; organization, period and effective date; canonical payload digest; evidence, actor and correlation references; and a stable idempotency identity.

The source module's outbox is written in the same transaction as the source business transition. Events are immutable; the source adapter must prove the committed source snapshot. Delivery may be retried. Exact identity and digest replay returns the same Accounting receipt; changed-payload reuse conflicts. An ambiguous Accounting commit is reconciled from the persisted receipt, never guessed.

The database-owned validator registry is keyed by `(source_module, source_event_type, validator_version)`, with no more than one ACTIVE version per module/event type. The runtime adapter is bound to the exact registry tuple; no fallback to another module/event validator is allowed.

## 5. Central rules and account permissions

- Posting Rules are immutable, versioned and effective-dated. Acceptance requires source evidence, owner decision, exact event contract, reviewed line definitions and independent technical controls.
- Rule definitions are declarative. Only pre-registered deterministic condition and amount-basis handlers execute. No SQL, script, arbitrary expression, reflection, client callback or user-supplied code is evaluated.
- Automatic account permission is event/line/rule-specific and tied to the exact current account definition, date, organization, source module, event and dimensions; it is not blanket account-level ALLOW.
- Manual account permission is separately version-bound and evidence-backed. Manual ALLOW never implies Automatic ALLOW, or vice versa.
- COA lifecycle status, COA visibility, Opening Balance eligibility, Manual Journal eligibility and Automatic Posting eligibility are independent gates.
- Prohibited account `110809` remains unusable in every channel. Parent/summary nodes and subledger-only classifications are not directly postable.

## 6. Shared transaction and evidence invariants

- IRR uses positive integer `bigint`; floating-point amounts are prohibited.
- Finalized Journals have at least two lines, both Debit and Credit, exactly one positive side per line, equal totals and checked overflow.
- Finalize and FiscalPeriod close/reopen serialize on the same period lock.
- Organization, date and exact FiscalPeriod must agree and be open at finalization.
- Commands are idempotent. Exact replay returns original result; changed-payload reuse conflicts.
- Concurrency uses stable lock order, aggregate versions, uniqueness constraints and append-only receipts/history.
- A failure before commit leaves no financial fact or committed receipt. A connection loss after a commit attempt is unknown until reconciled by receipt.
- Corrections and reversals create new Journals with lineage; original finalized rows are never edited/deleted.

## 7. Security and runtime boundaries

- User-driven manual operations check live IdentityAccess session and exact permission for read/create/post/reverse in the same request transaction.
- Module-to-Accounting authentication is separate from human permissions. A module identity can submit only registered event types and cannot invoke manual commands or modify COA/Rules.
- Runtime database roles receive only minimum execute/read privileges required by the approved command boundary; no broad table UPDATE/DELETE.
- Audit Outbox delivery, failed delivery, retry, dead-letter/recovery and receipt reconciliation are observable and operationally controlled.
- No production credentials, grants, production migration apply or Posting Release are implied by this architecture baseline.

## 8. Current repository facts at baseline

- Migration 0053 provides the beginnings of one canonical General Ledger Posting core: source registry, versioned rules, receipts/history, snapshot fields, deterministic writer and PostgreSQL transactional persistence.
- Migration 0053 seeds zero ACTIVE source validators and zero ACCEPTED Posting Rules. GenericPostingWriter is deliberately not host-registered.
- Migration 0054 records the 81 usable account definitions as ACTIVE lifecycle records but keeps Manual Journal and Automatic Posting channel dispositions BLOCKED. ACTIVE is not postable.
- Existing Financial Event rows are not a Posting Release. Source contracts/proposals do not constitute a runtime adapter or source proof.
- Sales and Inventory do not yet have accepted source event runtime adapters; Treasury runtime is absent; the general module README records a partial module runtime.
- PR #312 reserves Migration 0057 for the Accounting-owned Manual Journal lifecycle. It is merged to main as of 2026-12-28; the reservation is canonical, but SQL is not yet implemented.

## 9. Ordered implementation sequence

| Sequence | Work package | Required outcome |
|---|---|---|
| ACC-MJ-1 | Manual Journal database lifecycle | Implement reserved 0057: manual origin, version-bound account authorization, idempotent command receipts, append-only history, correction/reversal lineage, exact balance/period/concurrency/immutability constraints; PostgreSQL 18 Linux and Windows disposable proof. |
| ACC-MJ-2 | Manual Journal runtime/API | Domain/Application/Infrastructure/Contracts, API routes, live-session permission checks, read model, UI client, DI, permission/organization scope and end-to-end proofs. |
| ACC-GW-1 | Standard source contract and exact validator routing | Public versioned source-event contract; module/event/validator registration; module-owned outbox publishing interface; durable Accounting dispatch/inbox boundary; exact validator mapping and contract-version compatibility tests. |
| ACC-GW-2 | Automatic Posting hardening | Integrate active validator catalog, accepted rule/effective-date binding, tax policy, event-specific account authorization, receipt reconciliation, dispatcher retry/recovery, atomic Journal/outbox proof. |
| ACC-GW-3 | Source adapters | Implement and prove one source adapter at a time after the source module itself owns the required committed business facts and outbox: Sales, Inventory, Treasury, RepairOperations and later modules as authorized. |
| ACC-GW-4 | Acceptance and controlled release | Independent evidence, threat/security tests, concurrency and replay proofs, operational reconciliation/monitoring, exact migration checksum parity on Linux/Windows; separate owner and supervisor release decision. |

Future migration numbers are assigned only after the current migration registry is re-read. Do not fork/parallelize sequence numbers or edit old migrations.

## 10. Completion definition

This area is complete only when both channels use the same canonical ledger and every applicable acceptance item has real evidence:

- Manual create/edit/finalize/correct/reverse works through Accounting API against PostgreSQL, with balanced integer-IRR posting, per-account authorization, exact open period, permissions, idempotency, append-only evidence and concurrency proofs.
- At least one real source module completes its business transition plus source outbox, delivers an event through the common versioned contract and obtains a balanced canonical Journal through an Accepted Rule; exact retry, changed-payload conflict and unknown-commit recovery are proven.
- The dispatcher, registry, validators, rule catalog, account gate, period gate, local AuditIntent/Outbox and central AuditSecurity delivery are integrated and observable.
- All planned R1 modules have per-event source contracts, event rules and accepted account eligibility, or remain visibly BLOCKED with reason/evidence. No fake adapters or artificial source events are used to claim completion.
- Linux and Windows PostgreSQL 18 disposable tests, CI security gates, migration checksums, and independent review all pass.
- Production apply, Posting Release and Go-Live are separate decisions and are not inferred from code completion.
