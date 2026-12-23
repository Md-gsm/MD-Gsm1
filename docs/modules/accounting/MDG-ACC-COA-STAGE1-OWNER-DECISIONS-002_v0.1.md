# COA Stage 1 Owner Decisions — Addendum 002

Recorded: 2026-12-23
Status: owner-approved product decisions; no Posting Release is granted.

This document records the Owner's explicit decisions. Recording a decision or completing COA structure does not authorize posting, account activation, production database changes, or Go-Live.

## 1. Conflicts and account status

| Code | Owner decision | Operational boundary |
|---|---|---|
| 2102 | Remains inactive | No new posting; preserve history. |
| 2106 | Remains inactive | No new posting until role and evidence are independently resolved. |
| 2107 | Unallocated receipt, not customer refund payable | Must not be used for Refund Payable. |
| 3101–3105 | Architecture titles and P-02 decision for 3101–3104 accepted | 7C mapping and opening balances remain unresolved; posting stays blocked. |

Customer refunds remain blocked until a separate refund account is defined and approved. 2115 is only a candidate code; do not create it until its role, parent, subledger, permitted events, and non-duplication with Treasury/Finance are proven.

## 2. Headers and detail accounts

- Creation of 1104, 1106, 1107, and 1108 as non-postable headers is approved.
- Canonical Persian/English titles for these four headers have not been explicitly supplied. Do not infer titles from code or child names; leave titles unresolved until owner approval.
- A parent account with children is not directly postable.
- 110302 remains the PSP reconciliation/control account. 110301 is only a candidate for a separate operational detail; do not create it until a distinct role is proven.
- 620201 already exists below 6202 but is inactive. 110801 remains the sole GL inventory control; 110808 is an existing control account. Clarify balance ownership and double-count prevention before adding another detail. 620202 is only a candidate for review.

## 3. Nature, NormalBalance, and posting permissions

- 5106: Nature=Expense and NormalBalance=Debit are accepted at design level only. It remains DESIGN_ONLY, locked, and non-postable until its effective date and evidence are approved.
- Do not automatically apply proposed Nature/NormalBalance values to other accounts.
- Active, Postable, and DirectPostingAllowed are separate concepts. A header may be Active while Postable=false and DirectPostingAllowed=false; its Nature/NormalBalance may be NotApplicable.
- A control account may accept permitted system-generated events while manual user posting remains prohibited. This is not a Posting Release.

## 4. Temporary and historical accounts

- 4201, 4202, and 4203 remain Draft; preserve temporary title and reason code and prohibit posting.
- 6204 and 6205 remain inactive historical accounts and cannot be used for new posting.

## 5. Effective date and definition version

- EffectiveFrom must be an explicit, evidenced date for each account. Approval date, row insertion date, or migration date is not a substitute.
- Until an explicit date is recorded, the account remains blocked for posting.
- Every future JournalLine must persist AccountCode and the exact AccountDefinitionVersion (or equivalent FK) used, so later definition changes cannot reinterpret historical documents.
- Reversals must preserve the exact account-definition version of each original line.

## 6. Financial events and tax

- Design order: sales, receipts, purchases.
- A financial event may produce multiple conditional lines; it is not limited to one debit and one credit.
- Each line must capture sequence, side, account, condition, amount basis, Tax Mode, Subledger/Party effects, and evidence references.
- A tax line must pin the exact Tax Matrix version, source, and EffectiveFrom/EffectiveTo. Tax rates must not be hard-coded.
- Posting remains blocked until condition evaluation, amount/balance evaluation, mappings, and tests are complete.

## 7. Identifiers and architecture reference

Existing AccountIds must not change. Account 1101 in Migration 0037 matches standard UUIDv5 (URL namespace and name mdgsm:coa:1101). The MD5 wording in the initial proposal is a documentation error and must not trigger AccountId changes.

## 8. Execution boundary

These decisions define COA structure and design contracts only. Journal writer, Posting runtime, tax execution, financial/inventory effects, runtime grants, production apply, and Go-Live are outside this approval. Posting remains closed.
