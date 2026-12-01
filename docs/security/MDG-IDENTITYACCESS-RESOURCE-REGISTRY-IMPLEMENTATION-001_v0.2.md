# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.2 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Baseline SHA | `5920970b16d98efdf513870db6e3bc10587fa823` |
| Status | 42 RESOURCE INVENTORY PREPARED; STAGES 2–4 NOT COMPLETE / FAIL-CLOSED |
| Runtime | NOT_AUTHORIZED |

## 1. Executive disposition

The R1 inventory contains 42 resource/relationship families and covers all 63 owner-approved Permission keys. Each row identifies canonical data owner, access-relationship owner, Permission association where applicable, allowed Scope, RecordAccess boundary, current R1 disposition, Resolver status and blockers.

Only `persons.party` has an existing source-backed executable Resolver. The machine-readable `resources[]` intentionally contains only this executable mapping; `r1Inventory[]` records all required resources whether implemented, disabled or blocked.

## 2. Stage 1 — R1 Resource inventory

**INVENTORY PREPARED; OWNER ACCEPTANCE IS A SEPARATE DECISION.**

The inventory removes enumeration ambiguity and maps all 63 Permission keys without creating new PermissionKeys or grants. Dashboard/report permissions are explicit operation-level gates and do not replace source-row authorization. All rows remain non-runtime-eligible.

## 3. Stage 2 — Organization Resolver

**NOT COMPLETE — BLOCKED BY PHYSICAL SCHEMA / SQL AUTHORIZATION.**

Available source: Organization Domain models and Application contracts exist for Organization, OrganizationUnit, Employee, Employment, Branch, Warehouse, StorageLocation, AccountBranchAssignment and AccountWarehouseAssignment.

Missing:
- canonical approved Organization physical schema and table/constraint contract;
- WG-0 exact Migration number/path reservation (0010, 0011 and 0017 remain reserved and cannot be reused);
- explicit SQL/DDL authoring authorization under PR #92 SQL boundary;
- real Organization PostgreSQL repository/UnitOfWork/Resolver and host consumer;
- actual-source negative, revocation and competing-writer PostgreSQL tests.

A Resolver written against guessed table names or a disposable fixture would violate the SQL boundary and is not acceptable. No such adapter is fabricated. Organization resources remain BLOCKED/Unavailable and fail closed.

## 4. Stage 3 — RepairOperations Resolver

**R1 DISPOSITION COMPLETE AS DISABLED; RUNTIME RESOLVER NOT APPLICABLE WHILE R1 INTAKE IS DISABLED.**

RepairOperations owns repair cases and technician-to-case assignment, but no authoritative runtime assignment aggregate/repository/query/persistence contract is present. The source-event document is a proposal, not a published contract.

R1 intake/acceptance remains disabled with the exact message «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.». Therefore no synthetic RepairCase or assignment is created, no Technician scope is inferred from Role/Employment/PartyId/request identifiers, and repair permissions do not create a hidden workflow or enable R2 behavior.

## 5. Stage 4 — other resource Resolver families

**NOT COMPLETE — SOURCE MODULES OR EXECUTABLE SOURCE CONTRACTS ARE MISSING/PARTIAL.**

- Catalog and Pricing: owner identities are known; executable source contracts/resolvers absent.
- Inventory: physical design/test harness exists, but no Inventory runtime source module/authoritative Resolver exists in `src/Modules`.
- Sales/Billing, Purchasing and Treasury: executable source modules/resolvers absent.
- Finance: contracts and Party-account provisioning artifacts exist, but not ledger/voucher/period row resolvers.
- IdentityAccess: account/session/permission source exists, but full resource-specific Resolver/RecordAccess map is not implemented.
- AuditSecurity: Contracts/Domain/Application exist; host ingestion/read integration and durable central ACK evidence incomplete.
- Dashboard/Reporting remain consumers; every displayed row must be authorized by its source module.

No generic Resolver, unrestricted BUSINESS fallback or consumer-owned copy is introduced.

## 6. Existing Persons Resolver

The existing Persons Resolver requires a non-empty Party identifier, caller's open PostgreSQL connection and matching transaction, reads the exact active Party row and obtains `FOR SHARE` until transaction completion, and returns explicit Resolved/Denied/Unavailable. It does not grant Permission or infer another domain relationship.

Prior baseline notes report three PostgreSQL scenarios passing. They do not transfer to a new source SHA; exact-head CI must rerun.

## 7. Required next prerequisites

1. Owner-directed physical Organization contract and WG-0 Migration reservation, then explicit SQL authoring scope before Organization persistence work.
2. Keep RepairOperations disabled in R1 unless Owner changes product scope and approves an actual source contract.
3. Add source-owned module contracts/persistence and resource-specific Resolver before mapping each remaining family as executable.
4. Add exact-source negative, IDOR, fail-closed, rollback and concurrency PostgreSQL tests; test list/search/detail/report/print/export/count/aggregate parity.
5. Run Linux and Windows PostgreSQL verification and all required workflows on exact final SHA; inspect every job and test report.
6. The sole reviewer reports findings; the Owner alone decides their disposition and acceptance.

## 8. Non-authorization

- All 63 Permission keys and all 42 inventory rows remain `runtimeEligible=false`.
- `g1Authorized=false`; Runtime remains NOT_AUTHORIZED.
- No DDL, Migration, Seed, DB role/grant, production credential, production API/worker, Legal Hold activation/release, purge/disposal, G1, merge or Go-Live authorization is issued.
- PR #92 remains OPEN / DRAFT / UNMERGED.

**Disposition:** Stage 1 inventory prepared; Stage 2 Organization, Stage 3 RepairOperations and Stage 4 other Resolver implementations are not complete.

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.2**
