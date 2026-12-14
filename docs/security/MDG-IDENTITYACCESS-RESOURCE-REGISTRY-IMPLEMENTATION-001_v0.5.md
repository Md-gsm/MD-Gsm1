# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.5 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Predecessor exact SHA | `dccbb139ed3bc2a11f24c2c505b19bcad36d7d79` |
| Status | STAGE 1 MAPPED; STAGE 2 TESTED-DISPOSABLE-ONLY; STAGE 3 DISABLED-R1; STAGE 4 PARTIAL WITH FINANCE SUBACCOUNT TEST-ONLY RESOLVER AND REGISTERED PARTY CONSUMER |
| Runtime | NOT_AUTHORIZED |

## 1. Owner direction and acceptance

The Product Owner directed completion work across IA-G3 stages 1–4. This direction authorizes scoped implementation and verification only; it is not final acceptance. The Product Owner remains the sole final project acceptance authority. The independent reviewer reports findings only.

PR #92 remains Draft and unmerged. Only `mrdeljoe4` is requested as independent reviewer. No merge, Runtime, G1 or Go-Live is authorized by this record.

## 2. Stage 1 — R1 Resource Registry

**42 resource/relationship families and all 63 approved Permission keys are covered by the R1 inventory and cross-cutting policies.**

- All 42 rows remain `runtimeEligible=false`.
- The executable Permission-enabled `resources[]` collection remains exactly one entry: `persons.party`.
- No new PermissionKey, role grant or seed is added.
- The permission projection in `identityaccess-permissions.json` still has unresolved Resource/Scope/Resolver details for the approved permission rows; R1 coverage is not final Permission activation.
- Owner inventory acceptance remains pending direct final Owner sign-off.

## 3. Stage 2 — Organization Branch/Warehouse Resolver

**Four source rows have disposable-only PostgreSQL proof.**

Migration 0019 was independently reviewed and approved by `mrdeljoe4` in PR #140, then merged to `main` at `96975f489e032130f1f5ed4112435997d341a601`. The reservation is limited to Branch, Warehouse and two Account assignment tables plus local constraints/indexes/no-physical-delete enforcement. It remains **RESERVED — SQL NOT AUTHORIZED**.

The Organization Npgsql adapter validates the exact caller connection/transaction, requires an active exact Branch or direct Warehouse assignment, and locks source rows `FOR SHARE` through transaction completion. A Branch assignment alone never implies Warehouse access. Typed Denied/Unavailable results fail closed and redact identifiers.

The test DDL fixture runs only after verifying the current PostgreSQL database comment contains `MDGSM_DISPOSABLE_TEST_DB`. Seven scenarios cover Branch lock retention, direct Warehouse assignment, Branch-not-Warehouse implication, inactive resources, revoked/missing assignment redaction, mismatched transaction and no-physical-delete. The adapter is test-project-only and is not registered in API/Desktop/Worker.

## 4. Stage 3 — RepairOperations

**R1 disposition remains DISABLED.** Repair case, technician assignment and worklog remain `DISABLED_R1`. The exact response is «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.». No synthetic case, client identifier, PartyId, Employment, Role or proposed source-event document establishes technician assignment. No R2 workflow is activated.

## 5. Stage 4 — resource families

### 5.1 Finance Party subaccount

**One source-owned read-only Resolver is implemented for disposable PostgreSQL only, and its PartyId use is registered.**

Source schema exists in `database/migrations/0006_finance_party_accounts.sql`. `PostgresPartyAccountResourceResolver` validates the active Party through Persons' `IPartyReferenceValidator` in the exact caller transaction, reads only `account_id`, `party_id` and `created_at_utc` from the Finance-owned row with `FOR SHARE`, and returns typed Resolved/Denied/Unavailable results. Denied/Unavailable return no account or Party identifiers. It performs no writes and reads no balances, journal lines, vouchers, posting state or fiscal periods.

The source path is explicitly registered in `docs/persons/consumer-registry.json` as a read-only Finance consumer with `mergeParticipant=false`. The existing `PostgresPartyAccountMergeParticipant` remains the merge participant for the persisted Finance account link; no new participant or duplicate merge action is introduced.

PostgreSQL integration tests verify exact row resolution for an active Party, denial for missing subaccount, denial for inactive Party even when an account exists, and rejection of a transaction owned by another connection. Its registry status remains `TESTED_DISPOSABLE_ONLY`.

No `finance.read` resource/scope/Resolver projection, role grant, seed, production host consumer or Runtime authorization is added.

### 5.2 Remaining Finance and other modules

| Resource family | Current authoritative evidence | IA-G3 disposition |
|---|---|---|
| Finance Party subaccount | Finance table/Migration 0006, provisioner, Persons Party validator and PostgreSQL integration tests | TESTED_DISPOSABLE_ONLY |
| Finance Ledger / Voucher / FiscalPeriod | Contracts and Accounting Domain/Application foundations; no complete row-level persistence Resolver | PARTIAL / FAIL-CLOSED |
| IdentityAccess Account / Session / Role / Recovery / Permission policy | Real persistence and principal/permission boundary exist; resource-specific RecordAccess proofs and exact target-row policies are incomplete | PARTIAL / FAIL-CLOSED |
| AuditSecurity event / security event | Contracts/Domain/Application and hash-chain/Outbox components; host ingestion, source adoption and durable central ACK remain incomplete | HOST INTEGRATION PENDING |
| Catalog / Pricing | No authoritative source modules/persistence in this branch | BLOCKED |
| Inventory | Design/test artifacts but no Inventory runtime source module and complete source-owned row Resolver | BLOCKED |
| Sales / Returns | No Sales source module or authoritative document persistence | BLOCKED |
| Purchasing | No Purchasing source module or authoritative document persistence | BLOCKED |
| Treasury | No Treasury source module or authoritative account/receipt/payment persistence | BLOCKED |
| Dashboard / Reporting | Consumer only; data owners must authorize source datasets | NO FALLBACK RESOLVER |

Organization root, OrganizationUnit, Employee, Employment and StorageLocation remain outside Migration 0019 and schema-gated. No generic BUSINESS fallback, cross-module table query or consumer-owned copy is introduced.

## 6. CI and closure gates

The predecessor SHA had both Persons consumer-registry and merge gates reject the new resolver because its PartyId source path had not yet been registered. The consumer registry is now updated instead of weakening the gate. The fresh exact-head CI must confirm both gates pass, alongside Linux/Windows PostgreSQL, foundation, security, CodeQL, Windows installer and Project Charter gates.

Final Product Owner acceptance and explicit Organization, Platform and AuditSecurity technical concurrence remain required. Every incomplete row remains fail-closed. All 42 R1 resources and all 63 Permissions remain runtime-ineligible.

**Conclusion:** Stage 1 is mapped; Stage 2 Branch/Warehouse is disposable-only; Stage 3 RepairOperations is correctly disabled; Stage 4 adds one Finance subaccount disposable-only Resolver with its PartyId consumer registration. Ledger/Voucher/period, IdentityAccess target resources, AuditSecurity and absent modules remain partial/blocked. **IA-G3 remains PARTIAL / NOT READY FOR FINAL ACCEPTANCE.**

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.5**
