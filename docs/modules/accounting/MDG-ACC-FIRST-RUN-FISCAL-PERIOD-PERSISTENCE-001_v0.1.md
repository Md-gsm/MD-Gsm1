# Accounting First-Run FiscalPeriod Persistence Contract

**Document ID:** MDG-ACC-FIRST-RUN-FISCAL-PERIOD-PERSISTENCE-001  
**Version:** 0.1  
**Date:** 2026-12-15  
**Status:** OWNER-AUTHORIZED SQL SCOPE — IMPLEMENTATION REVIEW AND DISPOSABLE PG18 PROOF REQUIRED  
**Owner:** Accounting  
**Migration:** `0009_accounting_core.sql`  
**Authority:** Product Owner's explicit instruction on 2026-12-15 to begin SQL/DDL for Migration 0009, limited to the initial FiscalPeriod and its durable receipt.

## 1. Exact scope

Migration 0009 creates only:

1. `accounting.fiscal_periods`, the Accounting-owned FiscalPeriod store.
2. `accounting.initial_fiscal_period_receipts`, the immutable Accounting-owned `InitialFiscalPeriodCreated` receipt.

This is a narrowing of the original Migration 0009 proposal. COA metadata, Journal headers/lines, posting identity/idempotency, accounting audit linkage beyond the opaque field on FiscalPeriod, period transition history, Tax, Outbox, external-module integration, grants and principals are not part of this migration. Any later Accounting schema slice requires its own migration-custody and authorization decision; the already numbered 0009 file must not be extended after it is applied.

## 2. First-run FiscalPeriod row

The sixth Wizard input is one Jalali year. Existing `InitialFiscalPeriodInput` converts Jalali 01/01 and the last valid day of Esfand to inclusive Gregorian `DateOnly` boundaries. The SQL stores only:

- `period_id`: application-generated UUID;
- `organization_id`: opaque Organization-owned identifier returned only by the verified OrganizationCreated receipt; no FK to the Organization schema is created;
- `starts_on`, `ends_on`: finite inclusive Gregorian dates;
- `status`: initially `Open`;
- `version`: initially 1.

No Label or Code column is invented. The table rejects an empty period identifier, invalid ranges and overlapping inclusive date ranges, regardless of period status. The initial-state trigger requires Open/version 1 and NULL last-change metadata. The future transition metadata tuple is all-null or fully populated with a finite UTC timestamp; the receipt timestamp is also finite. This migration intentionally blocks UPDATE, DELETE and TRUNCATE on FiscalPeriod; status transitions are not enabled until the separately authorized period-transition persistence slice exists. It does not fabricate an AuditSecurity event. The nullable last-change fields remain available for the future transition contract.

## 3. Durable receipt contract

The receipt's stable identity is `SetupOperationId`. Each InstallationId, OrganizationId, SetupOperationId and FiscalPeriodId can appear in at most one initial receipt. Its `organization_id` is the same opaque Organization-owned identifier stored on FiscalPeriod. A composite FK inside Accounting proves that the receipt's OrganizationId matches its period; there is no FK or direct dependency on Organization tables. The table has no UPDATE, DELETE or TRUNCATE path.

Stored receipt fields:

- `installation_id` and `setup_operation_id`: the same Platform identifiers carried through the First-Run lifecycle;
- `organization_id`: the exact OrganizationId read from the committed OrganizationCreated receipt;
- `period_id`: the committed Accounting period;
- `payload_fingerprint_version`: exactly 1;
- `payload_fingerprint`: exactly 32 bytes (SHA-256);
- `created_at_utc`: database timestamp.

### Canonical fingerprint v1

The application computes SHA-256 over these exact UTF-8 bytes, with no BOM and no trailing newline:

`MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD|v1|PERSIAN|{organizationId:D}|{jalaliYear:0000}|{startsOn:yyyy-MM-dd}|{endsOn:yyyy-MM-dd}`

`organizationId` is the lowercase canonical UUID `D` representation. All numeric and date values use invariant ASCII digits. The dates are the Gregorian inclusive boundaries derived from `PersianCalendar`.

For the same InstallationId and SetupOperationId, the same version and digest is an exact replay and returns the original FiscalPeriod. A changed version or digest is a conflict. A second setup operation for an installation, reuse of a SetupOperationId by another installation, or a second receipt for the same period is rejected by unique constraints. The SQL constraints serialize uniqueness; the future writer must compare the stored fingerprint and recover an unknown commit by reading this authoritative receipt on a new connection.

The FiscalPeriod insert and receipt insert must occur in one Accounting-owned PostgreSQL transaction. The receipt must never be written before the period. If either insert or commit fails, both writes roll back; a commit-acknowledgement loss is resolved by reading the receipt, never by creating a second period.

## 4. Ownership and authorization boundaries

Accounting owns both tables and the write transaction. Platform only supplies InstallationId and SetupOperationId and verifies the returned receipt. No cross-module foreign key is added. The `OrganizationId` is a reference only; Accounting does not create, update or own Organization records. The receipt contains no owner credentials, email, password, shop data or customer data.

This migration creates no role, LOGIN, membership, grant, credential, API/Host registration, worker, Runtime, G1, release or production deployment action. The database migration runner is the only migration execution path; the migration itself does not apply itself at API startup.

## 5. Financial and inventory exclusions

This migration creates no COA, account, Journal, JournalLine, posting identity, payment, invoice, opening balance, voucher, stock movement, inventory quantity, tax table, tax rate, Tax Line, Outbox or fabricated history. It stores a FiscalPeriod master record and its technical setup receipt only.

## 6. Required disposable verification

The final exact SHA must pass:

- MigrationResource registry/file/embedded-resource parity;
- clean PostgreSQL 18 Linux and Windows migration-runner apply;
- second run with zero newly applied migrations and unchanged SHA history;
- inclusive boundary and overlap constraints;
- receipt PK/unique/FK/check constraints;
- receipt UPDATE/DELETE/TRUNCATE rejection;
- FiscalPeriod initial-state, UPDATE/DELETE/TRUNCATE rejection;
- same-transaction rollback and backup/restore;
- independent exact-SHA review and Product Owner acceptance.

Passing these tests is disposable schema evidence only. No real or production database may be migrated by this PR.

**END — MDG-ACC-FIRST-RUN-FISCAL-PERIOD-PERSISTENCE-001 v0.1**
