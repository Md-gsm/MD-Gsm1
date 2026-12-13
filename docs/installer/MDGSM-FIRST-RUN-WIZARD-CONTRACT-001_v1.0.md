# MD-Gsm First-Run Wizard — Unified Product Contract

**Document ID:** MDGSM-FIRST-RUN-WIZARD-CONTRACT-001  
**Version:** 1.0  
**Date:** 2026-12-13  
**Reason:** Consolidate the Product Owner's six-input Wizard decision from 2026-12-12 and resolve conflicting predecessor Accounting inputs.  
**Supersedes:** The first-run input and completion requirements in checklist v0.2. Earlier documents remain preserved unchanged.  
**Authority:** Product Owner decisions recorded in Issue #164 and the 2026-12-12 conversation.

## 1. Scope

One Windows installer and one integrated in-app first-run Wizard. No second setup utility, manual SQL/PowerShell, or customer-entered PostgreSQL credentials. This is a product contract; it does not authorize SQL/DDL, migration changes, production apply, new principals/grants, Runtime, LAN, release or Go-Live.

## 2. Exactly six customer inputs

| # | Input | Rule | Owner |
|---|---|---|---|
| 1 | Owner username | Required; username is a login identifier | IdentityAccess |
| 2 | Owner password | Required; final password set in Wizard; never logged or copied into Platform state | IdentityAccess |
| 3 | Recovery email | Required; recovery/receiving only, not a login identifier; no customer SMTP | IdentityAccess |
| 4 | Display name | Default «مدیر», editable; distinct from username | IdentityAccess |
| 5 | Shop name | Required; stored as OrganizationUnit name, not legal-company profile | Organization |
| 6 | Fiscal year | Current Jalali year by default, editable | Accounting |

One logical form contains exactly these six inputs. No mobile, legal-company details, address, extra branch/warehouse selector, separate date, Label or Code inputs.

## 3. Fiscal-year interpretation

The sixth input is one Jalali year, not separate start/end dates.

- Resolve the current Jalali year when the form is first displayed; retain that default while the form remains open.
- Derive the period start from Jalali 01/01 and inclusive end from the last valid day of month 12 (29 or 30 according to PersianCalendar leap-year rules).
- Convert both boundaries to Gregorian `DateOnly` for the existing Accounting `StartsOn` / `EndsOn` fields.
- Do not require or invent persisted Label/Code fields absent from the accepted FiscalPeriod Domain/PDS.
- Accounting overlap/concurrency rules and initial Open/Active semantics remain separate acceptance gates; this contract does not invent them.

## 4. Automatic first-run creation

After submission, automatically orchestrate:
1. exactly one first Owner;
2. one technical Organization root;
3. one shop OrganizationUnit containing the entered shop name;
4. one system-managed ACTIVE Branch;
5. exactly one logical default Warehouse under that Branch;
6. one initial FiscalPeriod for the selected Jalali year.

No further customer selection is required. The Warehouse is a logical inventory resource, not a claim of a separate physical warehouse. No extra Branch, Warehouse, Section, Shelf or Bin is created. System codes/labels and canonical Organization status constants remain subject to Organization contract acceptance. Initial Owner Branch/Warehouse assignments require the separately accepted narrow server-only bootstrap path.

## 5. Ownership, lifecycle and recovery

Business writes stay in owning modules and their own authorized transactions:
- IdentityAccess owns Owner/Account, credentials, Owner binding and `OwnerBound`.
- Organization owns Organization, OrganizationUnit, Branch, Warehouse, accepted initial assignments and `OrganizationCreated`.
- Accounting owns FiscalPeriod and `InitialFiscalPeriodCreated`.
- Platform owns only InstallationId, SetupOperationId, orchestration state and receipt verification.

Lifecycle: `NotStarted → OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated → Completed`. Ambiguous, mismatched, corrupt or unprovable state is `RecoveryRequired` and fails closed.

All receipts must match the same InstallationId + SetupOperationId. Exact replay returns the original committed result; changed-payload replay conflicts. Recovery reads the owning module's authoritative receipt. Never fabricate receipts, destructively undo committed module records, create duplicates or skip a stage.

## 6. Financial and inventory boundary

First run creates only the required master/setup records and technical receipts. It must not create sales/purchase invoices, receipts, payments, cash/bank transactions, vouchers, journal postings, opening balances, fabricated customers/suppliers/history, stock movements, stock quantities or stock valuation.

A Warehouse master is permitted; inventory balance/movement is not. A FiscalPeriod is permitted; accounting posting is not.

## 7. Completed and mandatory Login

Platform may set `Completed` only after durable matching receipts for OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated.

After Completed, show the normal Login window. The Owner must authenticate with username/password. Dashboard opens only after successful Login. No automatic sign-in and no direct Wizard-to-Dashboard transition. Later launches must not reopen first-Owner creation or recreate initial resources.

## 8. Separate authorization gates

Organization migration order remains 0019 → 0020 → candidate 0029 receipt, subject to WG-0 acceptance; candidate 0029 is not SQL-authorized by this contract. Accounting 0009 remains separately reserved and SQL-not-authorized until its contract, migration custody and explicit authorization are complete. No SQL/DDL, EF mapping, production apply, grants, Runtime, LAN, G1, release or Go-Live is authorized here.

## 9. Acceptance

- Exactly the six inputs in §2; display-name and Jalali-year defaults are editable.
- Jalali boundaries derive correctly, including leap years.
- One Organization root, one shop unit, one ACTIVE Branch, one default Warehouse and one initial FiscalPeriod are created automatically.
- No fabricated financial document, balance or inventory quantity is created.
- All module receipts match the same installation and operation.
- Completed follows all receipts; Login follows Completed; Dashboard follows successful Login.

**END — MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.0**
