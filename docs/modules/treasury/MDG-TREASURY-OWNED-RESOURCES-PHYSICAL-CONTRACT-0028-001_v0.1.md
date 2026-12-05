# Treasury-Owned Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-TREASURY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0028-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Migration | 0028 — `database/migrations/0028_treasury_owned_resources.sql` |
| Owner | Treasury |
| Depends on | Sales 0026 and Purchasing 0027 source-obligation contracts; Persons Party; Platform/IdentityAccess authorization |
| Status | PROPOSAL — TREASURY / SALES / PURCHASING / PERSONS / ACCOUNTING / PLATFORM / DBA / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / Posting / G1 | NOT AUTHORIZED |

## 1. Ownership boundary

Treasury exclusively owns cash/bank accounts, payment-instrument metadata, actual receipts/payments, allocation of received/paid amounts to source obligations, refund execution, cheque lifecycle and bank reconciliation facts.

Sales owns invoices/returns; Purchasing owns supplier obligations/corrections; Persons owns Party identities; Accounting owns ledgers, posting and fiscal-period decisions. Treasury does not rewrite a Sales/Purchase document or create Accounting journal lines. A commercial return approval is not a cash refund; only Treasury creates the refund fact.

Migration 0028 excludes sales/purchase document ownership, Accounting GL, raw card/bank credentials, PAN/CVV, passwords, bearer/session tokens, source Outbox and production principals/grants.

## 2. Proposed schema and tables

Proposed schema: `treasury`, owned by Treasury. IDs are UUIDv7. All monetary values are exact integer IRR in the current Iran-market profile; float/double is prohibited. Any future multi-currency support needs an explicit currency/FX contract and must preserve currency on every amount.

### 2.1 `treasury.cash_accounts`

Stable CashAccountId, unique business code, account kind (cash drawer/bank/provider settlement or another owner-approved kind), display name, currency, lifecycle status, row_version and actor/UTC attribution. Bank account details are limited to non-secret display/reference metadata. Access to account identifiers is separately classified. No bank login, password, CVV, PIN, PAN or connection credential is stored.

### 2.2 `treasury.payment_instruments`

A payment-instrument record references a CashAccount and bounded instrument kind/status with opaque external provider token/reference where applicable. Token references are not bearer secrets and may be stored only when approved by Security/Payment owner. Full PAN, CVV, PIN, track data, banking passwords and raw authentication tokens are prohibited. The instrument is never a substitute for an Account identity or IdentityAccess credential.

### 2.3 `treasury.receipts` and `treasury.receipt_allocations`

A receipt is an immutable fact of money received: ReceiptId, cash/payment channel, received-at UTC, business date, exact amount/currency, opaque payer PartyId, external reference, idempotency key/fingerprint, actor/reason and status. An allocation links the exact ReceiptId to an opaque source module/document/version/obligation/line reference and allocated amount. A single receipt may be split across multiple obligations and an obligation may receive multiple receipts. Aggregate allocation may not exceed the receipt amount or source open amount at commit.

### 2.4 `treasury.payments` and `treasury.payment_allocations`

A payment is an immutable fact of money paid, with exact amount/currency, payee PartyId reference, cash account/instrument, beneficiary reference, external bank/provider reference, approval/actor/time/idempotency metadata. Allocations identify the source obligation and the amount settled. The amount of active allocations cannot exceed the payment amount or the currently payable source obligation.

### 2.5 `treasury.refunds` and `treasury.refund_allocations`

Refunds are new immutable Treasury facts linked to the original receipt/payment and an approved source return/correction reference. Refund allocations must be bounded by the refundable amount and cannot silently rewrite the original receipt or Sales return. Duplicate gateway callbacks are idempotent by provider reference + stable request identity; contradictory payloads are conflicts.

### 2.6 `treasury.cheques`

Stores cheque identity/reference, issuing/receiving party references, dates, exact amount/currency, linked cash account, status and append-only lifecycle evidence. Cheque numbers and bank identifiers use the owner-approved normalization/uniqueness rules. It never stores credentials or card security data. Cheque status changes are versioned source facts, not direct state mutation by Sales/Purchasing.

### 2.7 `treasury.bank_reconciliations` and `bank_statement_lines`

A reconciliation aggregate binds a CashAccount, statement period, source statement artifact/version, import digest, status, row_version and actor/time. Statement lines are immutable imported evidence with stable row identity/digest and external transaction reference. Match/unmatch decisions are separately versioned/append-only evidence linking a statement line to an existing Treasury transaction; they do not create or alter the original receipt/payment. Conflicts remain visible for resolution.

## 3. Atomic allocation and lifecycle rules

- Receipt/payment/refund creation and its initial local audit intent commit atomically in one Treasury transaction.
- Allocation commands lock source obligation/account balances in a deterministic order, revalidate the source obligation with its owner, and use expected versions to prevent concurrent over-allocation.
- A same idempotency key/provider reference and identical fingerprint returns the existing transaction; changed amount, Party, currency or source obligation under the same key is rejected.
- Reversals/corrections use linked compensating transactions/allocations. Posted Treasury facts are not overwritten or deleted.
- A source document's balance/open amount is validated by its source owner contract; Treasury does not read or write Sales/Purchasing private tables directly.
- Refund requires an accepted source return/credit entitlement and Treasury authorization; neither approval nor return creation itself sends money.
- Bank reconciliation is a control/evidence process; it cannot silently rewrite committed transactions.
- Financial accounting/posting is a separate Accounting command. Treasury does not choose COA accounts, journal lines or recognition dates.

## 4. Resolver and R1 permission boundary

Proposed Resolver: `ITreasuryResourceResolver`, not implemented.

| R1 resource | Required source lookup | Permission / Scope |
|---|---|---|
| `treasury.cash_account` | Exact active cash/bank account projection; redact classified identifiers | `cash.read` / BUSINESS |
| `treasury.receipt` | Exact immutable receipt and allocation set | `cash.read`, `cash.receipt.create` / BUSINESS |
| `treasury.payment` | Exact immutable payment, beneficiary and source obligation references | `cash.read`, `cash.payment.create` / BUSINESS |
| `treasury.reconciliation` | Exact statement period/account and reconciliation evidence | `cash.read`, `cash.reconcile` / BUSINESS |
| `treasury.cheque` | Exact cheque and lifecycle record; sensitive bank metadata redacted | `cash.read` / BUSINESS |

Resolver returns Treasury-owned facts only. Source document and Party existence/state are verified by their owners. No resolver response exposes credential material. All list/search/count/export/print/report paths apply the same exact business scope and data classification before materialization. Failure is DEFAULT_DENY.

## 5. Required PostgreSQL 18 disposable tests

Atomic receipt/payment/refund + audit intent; exact integer arithmetic; duplicate provider callback/idempotency replay; changed payload conflict; concurrent receipt/payment allocation with no over-allocation; source owner unavailable/closed obligation; Party and document reference validation; refund above refundable balance denied; cheque lifecycle/uniqueness; bank statement digest/duplicate detection; reconciliation conflict evidence; original transactions immutable after correction; secret-column absence/negative scan; exact Resolver/classification behavior; rollback/unknown commit; Linux/Windows marker-verified disposable parity.

## 6. Decisions required before acceptance

Treasury must ratify account/instrument kinds, identifiers and classification, external provider token policy, receipt/payment/cheque statuses, allocation grain and partial settlement, overpayment/advance handling, refund entitlement/caps, source obligation protocol, statement import/digest format, reconciliation lifecycle and permissions/SoD. Sales, Purchasing, Persons and Accounting must accept source and posting boundaries. Platform/DBA/Security must accept protected data, locking, audit transport and physical grants.

## 7. Non-authorization

No SQL/DDL or Migration 0028 file is authorized. No real bank/provider connection, payment execution, credentials, PAN/CVV collection, seed/import, production settlement, GL posting, LOGIN/role/grant, runtime, production apply, G1 or Go-Live is authorized.

**END — MDG-TREASURY-OWNED-RESOURCES-PHYSICAL-CONTRACT-0028-001 v0.1**
