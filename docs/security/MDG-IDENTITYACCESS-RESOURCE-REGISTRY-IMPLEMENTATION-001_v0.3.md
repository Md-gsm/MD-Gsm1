# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.3 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Predecessor exact SHA | `95e4cf63625fcbf477f9e2b0d396d7764f80c279` |
| Status | STAGE 1 MAPPED; STAGE 2 TESTED-DISPOSABLE-ONLY; STAGE 3 DISABLED-R1; STAGE 4 SOURCE-MAPPED WITH BLOCKERS |
| Runtime | NOT_AUTHORIZED |

## 1. Owner direction

The Product Owner directed completion of the remaining IA-G3 stages. This continuation direction is distinct from final acceptance. The Product Owner alone accepts project deliverables. The independent reviewer reports findings only and cannot accept on the Owner's behalf or substitute for Organization, Platform or AuditSecurity concurrence.

The predecessor commit `95e4cf63625fcbf477f9e2b0d396d7764f80c279` passed all 13 Persons Module Gate jobs, Windows Installer/API integration, CodeQL and Project Charter Owner Gate. That evidence applies only to the predecessor. CI must rerun on this update.

## 2. Stage 1 — Resource Registry

**42 R1 resource/relationship families mapped; all 63 approved Permission keys covered; no new Permission or grant.**

All 42 inventory entries remain `runtimeEligible=false`. The `resources[]` Permission-enabled executable mapping remains limited to `persons.party`. Organization candidate capabilities remain unaccepted and absent from PermissionCatalog; no role, including `super_admin`, receives an Organization grant.

## 3. Stage 2 — Organization Branch/Warehouse Resolver

**Source-backed Npgsql Branch/Warehouse scope adapter: TESTED_DISPOSABLE_ONLY.**

Migration 0019 was approved by `mrdeljoe4` in PR #140 and merged to `main` at `96975f489e032130f1f5ed4112435997d341a601`. Its canonical reservation is bounded to Branch, Warehouse and the two Account assignment tables plus local constraints/indexes/no-physical-delete enforcement.

The adapter requires the exact open NpgsqlConnection and its own NpgsqlTransaction. Branch resolution requires an exact active AccountBranchAssignment and ACTIVE Branch. Warehouse resolution requires an exact active AccountWarehouseAssignment, ACTIVE Warehouse and ACTIVE current Branch. Branch assignment alone does not grant Warehouse. It locks relevant rows `FOR SHARE` through caller commit/rollback. Typed Resolved/Denied/Unavailable results fail closed and Denied/Unavailable redact identifiers.

The test fixture executes DDL only after checking the current database comment for `MDGSM_DISPOSABLE_TEST_DB`, then serializes initialization with an advisory transaction lock and validates fixture version. Seven PostgreSQL integration scenarios cover Branch lock retention, direct Warehouse assignment, Branch-not-Warehouse implication, inactive resources, revoked/missing assignment redaction, mismatched transaction and no-physical-delete.

The adapter is referenced only by the test project; it is not registered in API/Desktop/Worker. Migration 0019 remains `RESERVED — SQL NOT AUTHORIZED`. No product Migration SQL exists. This does not constitute a production repository/UnitOfWork, host consumer, permission grant or runtime authorization.

## 4. Stage 3 — RepairOperations

**R1 disposition complete as DISABLED.** Repair case, technician assignment and worklog remain `DISABLED_R1`. The exact message is «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.». No synthetic case, client identifier, PartyId, Employment, Role or proposed event document creates assignment proof. No R2 workflow is activated.

## 5. Stage 4 — other resource families

The registry maps resource owners and relationships, but source-owned executable row Resolvers are incomplete for missing or incomplete modules:

| Family | Current source evidence | Disposition |
|---|---|---|
| Catalog / Pricing | No Catalog/Pricing source module | BLOCKED |
| Inventory | Design and test artifacts, no Inventory runtime source module | BLOCKED |
| Sales / Returns | No Sales source module or document persistence | BLOCKED |
| Purchasing | No Purchasing source module or document persistence | BLOCKED |
| Treasury | No Treasury source module or account/receipt/payment persistence | BLOCKED |
| Finance / Accounting | Finance Contracts/provisioning and Accounting Domain/Application foundations; no complete row Resolver/Infrastructure query | PARTIAL |
| IdentityAccess | Account/session/permission principal foundations; no generic resource RecordAccess Resolver | PARTIAL |
| AuditSecurity | Contracts/Domain/Application and hash-chain/Outbox parts; host ingestion/source adoption/durable ACK remain incomplete | PARTIAL |
| Dashboard / Reporting | Consumers, not source owners | NO FALLBACK RESOLVER |

Organization root, OrganizationUnit, Employee, Employment and StorageLocation remain outside Migration 0019 and schema-gated. No generic BUSINESS fallback, cross-module table query or consumer-owned copy is introduced.

## 6. Closure conditions

1. Exact-head Linux/Windows CI and validator/test evidence on the new commit.
2. Final Product Owner acceptance of the registry inventory and IA-G3 evidence.
3. Explicit Organization/Platform/AuditSecurity technical concurrence; no missing signatory is inferred.
4. Resource-specific implementation only where the actual source module, authoritative persistence contract and authorized schema exist.
5. Every incomplete row remains fail-closed; all Permission/runtime eligibility flags remain false.

**Conclusion:** Stage 1 is mapped; Stage 2 Branch/Warehouse scope is tested against disposable PostgreSQL only; Stage 3 is correctly disabled for R1; Stage 4's source map is recorded but executable resolvers remain partial/blocked. **IA-G3 remains PARTIAL / NOT READY FOR FINAL ACCEPTANCE.**

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.3**
