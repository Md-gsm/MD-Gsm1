# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.1 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Baseline source SHA | e79b1a87f5bbe80121432ff0fb66d194988bd492 |
| Status | PARTIAL — ONE SOURCE-BACKED PERSONS RESOURCE MAPPED; FULL IA-G3 NOT CLOSED |
| Runtime | NOT_AUTHORIZED |

## 1. Decision

IA-G3 implementation has advanced from an empty template to a machine-readable, fail-closed registry with one source-backed resource mapping: `persons.party`.

The mapping is deliberately marked `MAPPED`, not `OWNER_ACCEPTED` or `TESTED`, and `runtimeEligible=false`. The current registry status is `IMPLEMENTATION_PENDING`. This record does not claim that all R1 resources have been enumerated or accepted.

## 2. Source-backed implementation

The Persons owner module now publishes `IPartyResourceResolver` in its Contracts assembly and `PostgresPartyResourceResolver` in Persons Infrastructure. The adapter:

- accepts only a non-empty PartyId and an already-open PostgreSQL connection with its matching caller transaction;
- reads the exact Persons-owned `persons` row;
- requires `is_active=true`;
- obtains `FOR SHARE` on that row and retains the lock until the caller transaction ends;
- returns explicit `Resolved`, `Denied` or `Unavailable` outcomes;
- returns no resource identifier for Denied/Unavailable and never turns dependency failure into Resolved;
- does not infer a Role, assignment, Branch, Warehouse, Product Owner binding or permission.

The API Party detail route now combines:
1. the existing explicit Technician denial while RepairOperations assignment evidence is absent;
2. `persons.read` evaluated through IdentityAccess' transaction-scoped public contract;
3. Persons' authoritative active-Party Resolver;
4. Party materialization through the same caller transaction.

The IdentityAccess guard locks its current principal/session/grant rows while Persons locks the exact Party row. A denial, unavailability or mismatch does not return Party content. Sensitive fields remain behind the separate `persons.sensitive.read` authorization in the Persons repository path. The local Persons access audit is not represented as a central AuditSecurity ACK.

## 3. Registry entry

The current machine-readable registry is `docs/security/identityaccess-resource-registry.json`.

| Resource | Owner | Relationship owner | Resolver | Scope | Permission | Record access |
|---|---|---|---|---|---|---|
| persons.party | Persons | Persons | PostgresPartyResourceResolver | BUSINESS | persons.read | Active Party only; Technician denied pending RepairOperations resolver; sensitive fields separately gated |

The mapping is intentionally limited to the exact read resource proved by current source. It does not silently map `persons.create`, `persons.update`, `persons.archive`, repairs, reports, exports, or unrelated modules onto this resolver.

## 4. Remaining blockers preventing complete IA-G3

### 4.1 Organization Branch/Warehouse

Organization currently has Domain and Application contracts, but no accepted durable PostgreSQL persistence adapter or production Resolver for Branch, Warehouse, AccountBranchAssignment and AccountWarehouseAssignment. The current Organization adapter gate document requires physical-schema acceptance, WG-0 migration reservation, explicit SQL authorization, DBA/Platform/Security acceptance and concurrency proofs. The reserved migrations 0010, 0011 and 0017 must not be repurposed. Until those gates are satisfied, Branch/Warehouse remains Unavailable/Denied and absent from the accepted registry.

### 4.2 RepairAssignment

RepairOperations is the declared domain owner, but its current Contracts README explicitly says no runtime repair source-event contract is published. There is no authoritative assignment aggregate/repository/query/persistence path from which IdentityAccess could resolve `assigned`. The Technician denial remains. No role, Employment, PartyId or client-supplied RepairCaseId is a substitute.

### 4.3 Other resource families and R1 inventory

The 63-row permission projection still has unresolved Resource/Scope/RecordAccess metadata. The baseline requires all R1 resources to have accepted owners, relationship owners, Resolver, Scope and RecordAccess, but the current controlled baseline does not provide a complete enumerated R1 resource inventory. The architecture data-ownership registry establishes conceptual owners for several domains; it does not, by itself, prove executable source contracts, resolvers, row predicates, or owner acceptance.

Sales, Purchasing, Cash/Treasury, Inventory, Finance/Accounting, Reporting/Dashboard, AuditSecurity and other domain-specific resources must be mapped only when their resource contracts and source-level resolvers are available and accepted. No blanket BUSINESS scope, generic resolver or fallback is inferred for these resources.

## 5. CI and acceptance

The implementation adds:
- a structural validator for the registry/schema and exact source/test references;
- contract tests proving the registry contains only the one mapped resource and all permissions remain non-runtime-authorized;
- PostgreSQL tests for active resolution, Denied behavior, transaction mismatch and the row-share lock through transaction end;
- an API contract assertion that permission evaluation precedes resource resolution and materialization in the same transaction.

The resource remains `MAPPED` pending owner/independent acceptance. A green exact-head CI result will prove only the listed tests and source state; it will not close missing module resolvers, legal/physical schema gates, IA-G4, IA-G5, IA-G6 or IA-G7.

## 6. Non-authorization

This work creates no Organization or RepairOperations database schema, migration, seed, PermissionKey, role grant, database login, credential, worker, production service or runtime activation. All 63 permission projection rows remain `runtimeEligible=false`; `g1Authorized=false` and Runtime remains `NOT_AUTHORIZED`.

**Disposition: IA-G3 remains PARTIAL. The Persons Party resource is mapped to a real source-owned Resolver; full IA-G3 cannot be marked COMPLETE until every R1 resource is enumerated and has an accepted Owner, Relationship Owner, Resolver, Scope, RecordAccessPolicy and evidence.**

**END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.1**
