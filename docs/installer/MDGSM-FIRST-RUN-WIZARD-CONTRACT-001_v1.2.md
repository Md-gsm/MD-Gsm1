# MD-Gsm First-Run Wizard — Unified Product Contract

**Document ID:** MDGSM-FIRST-RUN-WIZARD-CONTRACT-001  
**Version:** 1.2  
**Date:** 2026-12-22  
**Reason:** Define Wizard-only generation and enrollment of the offline Owner recovery key, remove recovery-key enrollment from normal Login, and make Dashboard access depend only on successful normal authentication and permissions.  
**Supersedes:** Version 1.1, including its incorrect post-Login recovery-key gate. Version 1.1 remains a historical record, not an active product requirement.  
**Authority:** Product Owner correction recorded 2026-12-22.

## 1. Scope

One Windows installer and one integrated in-app first-run Wizard. No second setup utility, manual SQL/PowerShell, customer-entered PostgreSQL credentials, or second data-entry form.

This contract defines product behavior. It does not authorize production database application, unrelated schema changes, new principals/grants, LAN activation, release or Go-Live.

## 2. Exactly six customer inputs

The one visible form contains exactly these six inputs, in this order:

| # | Input | Rule | Owning module |
|---|---|---|---|
| 1 | Owner username | Required; the login identifier | IdentityAccess |
| 2 | Owner password | Required; final password set in Wizard; never logged or copied into Platform state | IdentityAccess |
| 3 | Owner mobile number for recovery SMS | Required; normalized to Iranian E.164 form and stored as Owner contact. It is not a login identifier. | IdentityAccess |
| 4 | Owner display name | Default «مدیر», editable; distinct from username | IdentityAccess |
| 5 | Shop name | Required; stored as OrganizationUnit name, not as a legal-company profile | Organization |
| 6 | Jalali fiscal year | Defaults to the current Solar Hijri year when the form first appears; editable | Accounting |

There is no recovery-email input. No email address, SMTP setting, Gmail OAuth credential, mail sender, or email-based challenge is collected or used for Owner recovery. A narrowly isolated, read-only validator may still authenticate an existing protected O-46 v1 setup Journal during upgrade; it cannot issue or complete recovery, is never used for new claims, and v2 Journal payloads contain the mobile number only.

The mobile number is collected now so the Owner contact is available to the product. **Collecting and persisting the number does not activate SMS delivery or online SMS password recovery.** Both SMS recovery request and completion remain fail-closed with HTTP 503 until the user-management milestone, provider contract, provider selection/settings and separate acceptance are complete. No Kavenegar or FarazSMS provider is selected, configured or contacted by this Wizard.

No mobile verification code, second phone field, legal-company details, address, extra branch/warehouse selector, separate date, Label or Code inputs are added.

## 3. Fiscal-year interpretation

The sixth input is one Jalali year, not separate start/end dates.

- Resolve the current Jalali year when the form is first displayed; retain that default while the form remains open.
- Derive the period start from Jalali 01/01 and inclusive end from the last valid day of month 12 (29 or 30 according to PersianCalendar leap-year rules).
- Convert both boundaries to Gregorian DateOnly for Accounting StartsOn / EndsOn.
- Do not require or invent persisted Label/Code fields absent from the accepted FiscalPeriod model.
- Accounting overlap/concurrency rules and initial Open/Active semantics remain owned by Accounting.

## 4. Automatic first-run master records

After the one submission, the application automatically orchestrates:

1. exactly one immutable first Owner and its Owner binding;
2. one technical Organization root;
3. one shop OrganizationUnit containing the entered shop name;
4. one system-managed ACTIVE Branch;
5. exactly one logical default Warehouse under that Branch;
6. one initial FiscalPeriod for the selected Jalali year.

No further customer selection is required. The Warehouse is a logical inventory resource, not a claim of a separate physical warehouse. No extra Branch, Warehouse, Section, Shelf or Bin is created.

### 4.1 Store identity versus later settings

The shop name is the OrganizationUnit display/business name. It does not create or populate a legal-company record.

The Wizard does not collect or configure legal registration data, tax identifiers, addresses, contact channels other than the Owner mobile number, invoice series, VAT/tax rates, bank/cash accounts, payment gateways, SMS provider credentials, inventory opening quantities, or accounting opening balances. These belong to their owning modules and later settings workflows. The Wizard also does not seed a canonical chart of accounts; any future chart-of-accounts baseline requires a separately approved source and evidence.

## 5. Exact opening-document boundary

The opening stage creates **master/setup records only**:

- Owner account and immutable Owner binding;
- Organization root and shop OrganizationUnit;
- main Branch and default Warehouse masters;
- one FiscalPeriod;
- technical, durable module receipts and Platform setup state.

The opening stage creates **no business or financial documents**. In particular it creates no:

### 5.1 Two separate opening documents after Login

After Wizard completion and successful Owner Login, two distinct business workflows are expected; neither is part of First-Run and neither may delay the mandatory Login handoff:

1. **Opening inventory document:** captures all products/items, categories, quantities, purchase cost and sale price. It is not a purchase invoice, has no seller, and creates no payable or ordinary purchase transaction.
2. **Initial accounting balances document:** records who/what is owed and the corresponding debit/credit balances. It is independent of opening inventory and does not require or create a purchase or sales invoice.

These documents are entered from inside the product after Login, using real business data. They are not inferred, fabricated or prefilled by the installer/Wizard. They are independent documents with their own module ownership, validation, authorization and audit trail.


- sales or purchase invoice;
- customer receipt, supplier payment, cash/bank transaction or payment order;
- accounting voucher, journal entry, ledger posting or opening-balance document;
- stock receipt, stock issue, stock movement, inventory count, stock quantity or stock valuation;
- fabricated customer, supplier, product transaction or historical business activity.

A Warehouse master is permitted; inventory balance/movement is not. A FiscalPeriod is permitted; accounting posting is not. Opening balances and any accounting/inventory opening documents, if required by the business, are separate later workflows and must not be synthesized by first-run setup.

## 6. Ownership, lifecycle and recovery

Business writes stay in owning modules and their own authorized transactions:

- IdentityAccess owns Owner/Account, credentials, normalized Owner mobile contact, Owner binding and OwnerBound.
- Organization owns Organization, OrganizationUnit, Branch, Warehouse, accepted initial assignments and OrganizationCreated.
- Accounting owns FiscalPeriod and InitialFiscalPeriodCreated.
- Platform owns only InstallationId, SetupOperationId, orchestration state and receipt verification.

Lifecycle: `NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`. Ambiguous, mismatched, corrupt or unprovable state is RecoveryRequired and fails closed.

All receipts must match the same InstallationId + SetupOperationId and the correct owning-module resource IDs. Exact replay returns the original committed result; changed-payload replay conflicts. Recovery reads the owning module's authoritative receipt. Never fabricate receipts, destructively undo committed module records, create duplicates or skip a stage.

## 7. Owner recovery policy

Only these two Owner password-recovery proofs are active in the accepted offline recovery design:

1. the Owner-held offline recovery key generated by MD-Gsm during the First-Run Wizard;
2. a signed offline Support response generated by the separate Support Recovery tool.

Both proofs are used only in the distinct forgotten-password recovery flow. They reset only the immutable bound Owner account, increment credential version, revoke active sessions and write the required security audit evidence.

### 7.1 Wizard-only recovery-key generation and delivery

- After the immutable Owner has been successfully bound, and before the Wizard permits setup continuation, MD-Gsm generates a 256-bit random recovery key.
- The Wizard displays the raw key once. The Owner copies/prints/stores it outside the shared shop computer and confirms the last six characters.
- PostgreSQL stores only the SHA-256 digest; the raw key is never persisted, written to the setup Journal, logged, or included in command-line arguments.
- If the Wizard resumes after OwnerBound, it authenticates the same Owner inside the Wizard solely to check whether the key has already been enrolled. It does not issue a second key when an active verifier already exists.
- The temporary enrollment session is closed by the Wizard before setup continues. It is not the normal app Login flow and is not transferred to the Dashboard.

### 7.2 Forgotten-password recovery only

The key is entered only after the Owner explicitly chooses the forgotten-password recovery flow. A normal Login never requests, displays, checks, registers, rotates or consumes this key.

The key is one-time. Successful use consumes/revokes it atomically with the password reset. The signed offline Support response remains the independent recovery route. Consuming a key or using Support recovery does not create a new normal-Login prerequisite and never triggers key enrollment during a later Login.

Email recovery is retired: no email recovery API route, handler, sender, Gmail OAuth configuration, email challenge issuance/consumption rule, or email recovery setting remains in the active implementation.

The Owner mobile number is a stored contact for the future SMS channel; it does not make SMS recovery active. Online SMS request/completion return the stable deferred response and do not issue or send a code. SMS provider work (including Kavenegar/FarazSMS and a future extensible provider adapter) belongs to the later user-management acceptance milestone.

## 8. Completed and normal Login

Platform may set Completed only after durable matching receipts for:

- OwnerBound from IdentityAccess;
- OrganizationCreated from Organization;
- InitialFiscalPeriodCreated from Accounting.

The final Platform completion receipt must bind the same InstallationId, SetupOperationId and exact resource/receipt IDs. A local UI status or OwnerBound alone is never sufficient.

After Completed, show the normal Login window. The Owner authenticates with username and password. After successful authentication, the Dashboard opens when the account has the required Dashboard permission.

Normal Login does not inspect recovery-key registration status and does not prompt for, display, register, rotate, or consume an offline recovery key. The Dashboard has no active-key prerequisite. No automatic sign-in and no direct Wizard-to-Dashboard transition. Later launches must not reopen first-Owner creation or recreate initial resources.

## 9. Acceptance criteria

- Exactly the six inputs in §2 appear in one form; no email input exists.
- Iranian mobile normalization and durable Owner mobile persistence are proven by Migration 0035 and its PostgreSQL proof.
- Migration 0036 removes legacy email recovery challenge rows and constrains the dormant challenge channel to SMS only.
- Legacy email recovery endpoints return 404; SMS recovery request/completion return 503 with `identity_sms_recovery_deferred`.
- The offline Owner key is generated, shown and enrolled only during First-Run Wizard; the signed Support response remains the independent forgotten-password recovery proof.
- Login source contains no recovery-key status, enrollment or registration flow; normal Login and Dashboard require successful username/password authentication and the ordinary access permission only.
- Exactly the master/setup records in §4 are created; no financial or inventory opening document is created.
- Completed follows all three durable module receipts; Login follows Completed; Dashboard follows successful normal Login.

**END — MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.2**
