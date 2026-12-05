# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.4 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Predecessor exact SHA | `47dc2f9a8d81f4d9c4d91850a5663425a06be8f3` |
| Status | STAGE 1 MAPPED; STAGE 2 TESTED-DISPOSABLE-ONLY; STAGE 3 DISABLED-R1; STAGE 4 PARTIAL WITH ONE ADDITIONAL FINANCE TEST-ONLY RESOLVER |
| Runtime | NOT_AUTHORIZED |

## 1. Owner direction and acceptance boundary

The Product Owner directed completion work across IA-G3 stages 1–4. This is continuation authority, not final acceptance. The Product Owner remains the sole final project acceptance authority. The independent reviewer reports findings only; reviewer approval does not substitute for Owner acceptance or required technical concurrence of data owners.

PR #92 remains Draft and unmerged. Only `mrdeljoe4` is requested as independent reviewer. No merge, Runtime, G1 or Go-Live is authorized by this implementation record.

## 2. Stage 1 — R1 Resource Registry

**42 resource/relationship families mapped to their primary data owner and access-relationship owner; all 63 approved Permission keys are covered by the R1 inventory and cross-cutting policies.**

- All 42 rows remain `runtimeEligible=false`.
- The executable Permission-enabled `resources[]` collection remains exactly one entry: `persons.party`.
- No new PermissionKey, role grant or seed is added.
- The permission projection in `identityaccess-permissions.json` still has unresolved Resource/Scope/Resolver details for the approved permission rows; R1 coverage is not equivalent to final activation or full permission policy completion.
- Owner inventory acceptance remains pending direct final Owner sign-off.

## 3. Stage 2 — Organization Branch/Warehouse Resolver

**Four source rows have disposable-only PostgreSQL proof.**

Migration 0019 was independently reviewed and approved by `mrdeljoe4` in PR #140, then merged to `main` at `96975f489e032130f1f5ed4112435997d341a601`. The canonical reservation is bounded to Branch, Warehouse and the two Account assignment tables plus local constraints/indexes/no-physical-delete enforcement. It remains **RESERVED — SQL NOT AUTHORIZED**.

The Npgsql adapter validates exact caller connection/transaction ownership, uses authoritative Organization assignment rows, requires an active exact Branch or direct Warehouse assignment, and locks source rows `FOR SHARE` until transaction completion. A Branch assignment alone never implies Warehouse access. Typed Denied/Unavailable results fail closed and redact identifiers.

The test-only DDL fixture runs only after the current PostgreSQL database comment is verified to contain `MDGSM_DISPOSABLE_TEST_DB`. Seven PostgreSQL integration scenarios cover Branch lock retention, direct Warehouse assignment, Branch-not-Warehouse implication, inactive resources, revoked/missing assignment redaction, mismatched transaction and no-physical-delete. This adapter is test-project-only and is not registered in API/Desktop/Worker.

## 4. Stage 3 — RepairOperations

**R1 disposition remains DISABLED.** Repair case, technician assignment and worklog remain `DISABLED_R1`. The exact response is «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.». No synthetic case, client identifier, PartyId, Employment, Role or proposed source-event document establishes technician assignment. No R2 workflow is activated.

## 5. Stage 4 — resource families

### 5.1 Finance Party subaccount

**One narrow source-owned Resolver is implemented for disposable PostgreSQL only.**

Source schema exists in `database/migrations/0006_finance_party_accounts.sql` and is Finance-owned. `PostgresPartyAccountResourceResolver`:
- receives an exact PartyId selector and caller's open NpgsqlConnection/NpgsqlTransaction;
- calls the Persons-owned `IPartyReferenceValidator` in that same transaction, locking the active Party row with `FOR SHARE`;
- reads only `account_id`, `party_id` and `created_at_utc` from the exact Finance subaccount row with `FOR SHARE`;
- returns typed Resolved/Denied/Unavailable results; Denied/Unavailable reveal no account or Party identifiers;
- performs no INSERT/UPDATE/DELETE and does not read balances, journal lines, vouchers, posting state or fiscal periods.

Disposable integration scenarios verify exact row resolution for an active Party, denial for missing subaccount, denial for inactive Party even when an account exists, and rejection of a transaction owned by another connection. Existing Finance tests already cover idempotent provisioning and caller transaction rollback; this Resolver adds read-only source evidence only.

Its registry status is `TESTED_DISPOSABLE_ONLY`. No `finance.read` resource/scope/Resolver projection, role grant, seed, production host consumer or Runtime authorization is added.

### 5.2 Remaining Finance and other modules

| Resource family | Current authoritative evidence | IA-G3 disposition |
|---|---|---|
| Finance Party subaccount | Finance table/Migration 0006, Provisioner, Persons Party validator and PostgreSQL integration tests | TESTED_DISPOSABLE_ONLY |
| Finance Ledger / Voucher / FiscalPeriod | Contracts and Accounting Domain/Application foundations; no complete row-level Ledger/Voucher/FiscalPeriod persistence Resolver | PARTIAL / FAIL-CLOSED |
| IdentityAccess Account / Session / Role / Recovery / Permission policy | Real IdentityAccess persistence exists; principal/permission boundary exists, but resource-specific RecordAccess resolver proofs and exact target-row policies are not complete | PARTIAL / FAIL-CLOSED |
| AuditSecurity event / security event | Contracts/Domain/Application and hash-chain/Outbox components; host ingestion, source adoption and durable central ACK remain incomplete | HOST INTEGRATION PENDING |
| Catalog / Pricing | No authoritative source modules/persistence in this branch | BLOCKED |
| Inventory | Design/test artifacts but no Inventory runtime source module and complete source-owned row Resolver | BLOCKED |
| Sales / Returns | No Sales source module or authoritative document persistence | BLOCKED |
| Purchasing | No Purchasing source module or authoritative document persistence | BLOCKED |
| Treasury | No Treasury source module or authoritative account/receipt/payment persistence | BLOCKED |
| Dashboard / Reporting | Consumer only; data owners must authorize source datasets | NO FALLBACK RESOLVER |

Organization root, OrganizationUnit, Employee, Employment and StorageLocation remain outside Migration 0019 and schema-gated. No generic BUSINESS fallback, cross-module table query or consumer-owned copy is introduced.

## 6. CI and exact-head evidence

The predecessor SHA `47dc2f9a8d81f4d9c4d91850a5663425a06be8f3` had Windows Installer/API integration, CodeQL, Project Charter Owner Gate and Linux Persons jobs successful; the Windows PostgreSQL integration job was still running when this record was extended. Since this update creates a new commit, all relevant CI is rerun against the new exact head. No predecessor CI result is treated as proof for the new commit.

## 7. Remaining closure gates

1. Exact-head Linux and Windows PostgreSQL integration jobs and all CI must pass on the newest commit.
2. Product Owner final acceptance is still required for the inventory and the IA-G3 evidence.
3. Explicit Organization, Platform and AuditSecurity technical concurrence remains separately required.
4. Implement additional resource resolvers only when the authoritative module source, persistence contract, security/ownership policy and schema are present and owner-authorized.
5. Every incomplete row remains fail-closed. All 42 R1 resources and all 63 Permissions remain runtime-ineligible.

**Conclusion:** Stage 1 inventory is mapped; Stage 2 Branch/Warehouse is disposable-test-only; Stage 3 RepairOperations is correctly disabled; Stage 4 includes one additional Finance subaccount disposable-only Resolver, while Ledger/Voucher/period, IdentityAccess target resources, AuditSecurity and absent modules remain partial/blocked. **IA-G3 remains PARTIAL / NOT READY FOR FINAL ACCEPTANCE.**

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.4**
