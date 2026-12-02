# Organization Core Resources — PostgreSQL Physical Contract Proposal

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-CORE-RESOURCES-PHYSICAL-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-02 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Migration | 0020 — database/migrations/0020_organization_core_resources.sql |
| Status | PROPOSAL — OWNER / PLATFORM / DBA / SECURITY ACCEPTANCE REQUIRED |
| SQL / DDL | NOT AUTHORIZED |
| Runtime / G1 | NOT AUTHORIZED |

## 1. Scope and ownership

This proposal defines the physical boundary for the five resources reserved in Migration 0020: Organization, OrganizationUnit, Employee, Employment and StorageLocation. It follows the current Organization Domain model in src/Modules/Organization/Domain/OrganizationDomainModel.cs and does not add business fields absent from that model.

Excluded: Branch, Warehouse and Account assignments (0019); relationship history, Legal Hold and Retention evidence (0018); source-owned Outbox; Persons Party records; IdentityAccess Account/Session/Role/Permission/Grant; Inventory stock; Finance/Accounting facts; credentials, grants and production runtime.

Organization is the single installation-level business root, not a multi-company/tenant collection. No tenant selector is introduced.

## 2. Schema and dependencies

Proposed schema: organization, owned by Organization.

Migration 0020 depends on the Warehouse table from 0019 because StorageLocation references Warehouse. WG-0 must confirm the exact migration dependency and compatibility with 0018 history/Hold tables before SQL authoring. No product SQL is included.

All primary identifiers are server-generated UUIDv7. AccountId, ActorId, PartyId and PositionId are opaque cross-module UUID references; no cross-schema foreign key or private-table read is permitted. Party identity/contact data remains Persons-owned.

## 3. Table contract

### 3.1 organizations

- organization_id UUID PK, server-generated UUIDv7.
- status_code TEXT NOT NULL, nonblank OrganizationStatus code.
- row_version BIGINT NOT NULL, positive concurrency token.
- created_at_utc TIMESTAMPTZ NOT NULL, server UTC.
- created_by_account_id UUID NOT NULL, opaque server-authenticated AccountId.
- updated_at_utc TIMESTAMPTZ and updated_by_account_id UUID, server attribution.

The Domain currently exposes only OrganizationId and OrganizationStatus. No legal name, address, tax identity or contact fields are added. Canonical-root creation, singleton enforcement and recovery are Platform/Bootstrap acceptance items.

### 3.2 organization_units

- organization_unit_id UUID PK; organization_id UUID FK to the Organization root.
- parent_organization_unit_id UUID NULL; self-reference constrained to the same Organization.
- unit_code TEXT NOT NULL; BusinessCode normalization: NFC, trim outer whitespace, reject internal whitespace/control/format characters; case-sensitive ordinal UTF-8 byte equality.
- unit_name TEXT NOT NULL, required trimmed name.
- status_code TEXT NOT NULL, nonblank OrganizationUnitStatus.
- row_version BIGINT positive; created/updated UTC and opaque actor attribution.

Constraints: unique organization_id + unit_code using C collation; composite parent FK within Organization; parent cannot equal self; physical DELETE RESTRICT. Domain rejects cycles using a validated ancestor chain. Concurrent parent changes require an accepted transactional cycle-prevention mechanism; an application-only precheck is insufficient. Platform lock rank and enforcement method remain OPEN.

### 3.3 employees

- employee_id UUID PK; organization_id UUID FK.
- public_employee_id UUID NOT NULL, unique within Organization.
- employee_number TEXT NOT NULL, required EmployeeNumber.
- party_id UUID NULL, opaque Persons PartyId; no cross-module FK.
- status_code TEXT NOT NULL, EmployeeStatus.
- hire_date DATE; end_date DATE NULL and not earlier than hire_date.
- row_version BIGINT positive; created_at_utc TIMESTAMPTZ server UTC.

Constraints: unique organization_id + public_employee_id; unique organization_id + employee_number using C collation; end_date >= hire_date when present; physical DELETE RESTRICT. EmployeeNumber normalization/reuse requires owner decision. PartyId remains optional.

### 3.4 employments

- employment_id UUID PK; organization_id UUID FK; employee_id UUID FK to Employee within same Organization.
- employment_type_code TEXT NOT NULL.
- start_date DATE; end_date DATE NULL and not earlier than start_date.
- department_organization_unit_id UUID NULL, scoped to same Organization.
- position_id UUID NULL, opaque PositionReference; Position owner/schema is outside 0020.
- status_code TEXT NOT NULL; row_version BIGINT positive; server UTC and actor attribution.

The Domain model is 1:N per Employee and does not define a no-overlap rule. Concurrent/overlapping employment policy and status/type catalogs are OPEN owner decisions. Employment never creates an IdentityAccess role or Permission.

### 3.5 storage_locations

- storage_location_id UUID PK; warehouse_id UUID FK to 0019 Warehouse.
- code TEXT NOT NULL, BusinessCode normalization; name TEXT NOT NULL, trimmed.
- kind SMALLINT: 1=Section, 2=Shelf, 3=Bin.
- parent_storage_location_id UUID NULL, parent within the same Warehouse.
- row_version BIGINT positive; server UTC and actor attribution.

Constraints: unique warehouse_id + code using C collation; composite parent FK within Warehouse; physical DELETE RESTRICT. Domain rules: Section is root; Shelf requires Section parent; Bin requires Shelf parent; parent and child share Warehouse; creation requires active Warehouse. Cross-row kind and active-Warehouse enforcement needs an accepted transactional mechanism and concurrent-change proof. Domain has no StorageLocation lifecycle/status; none is invented here.

## 4. Persistence invariants

- Persist BusinessCode exactly after Domain normalization; PostgreSQL UTF-8 C collation provides deterministic equality.
- Names are trimmed/nonblank; no implicit case-folding.
- DateOnly uses DATE; instants use TIMESTAMPTZ UTC.
- row_version is a concurrency proof only when Application commands carry and validate it.
- Restrictive foreign keys for Organization-owned relationships; no physical DELETE of these five resources.
- History/Hold is owned by 0018; 0020 must not duplicate it.
- Outbox remains source-owned and requires its own reservation and SQL authorization.
- Missing, ambiguous, stale or unavailable source/authorization returns Denied/Unavailable; Employee/Employment or OrganizationUnit never implies access.

## 5. Minimum indexes

- Unique OrganizationUnit code per Organization; index OrganizationUnit parent traversal.
- Unique EmployeeNumber and PublicEmployeeId per Organization.
- Employment by Organization + Employee + StartDate; optional Department index.
- Unique StorageLocation code per Warehouse; parent/kind index.
- Final names, include columns and query plans require PostgreSQL 18 EXPLAIN evidence against actual Resolver queries.

## 6. Required disposable PostgreSQL 18 tests

Root/bootstrap duplicate and recovery; UUIDv7 round-trip; Unicode BusinessCode normalization and uniqueness; same-Organization parent FK, self/cycle rejection and concurrent opposite-parent changes; Employee uniqueness, optional PartyId and date/terminal-end rules; Employment scope/date/1:N and owner-approved overlap; StorageLocation same-Warehouse and Section/Shelf/Bin rules, active Warehouse and concurrent parent change; stale row_version, idempotency, unknown-commit replay and rollback; restrictive deletion/history preservation; exact-row Resolver, permission denial and no cross-module private-table access. Linux and Windows tests must use marker-verified disposable databases only.

## 7. Decisions required before acceptance

Organization + Platform/Bootstrap: canonical root creation, singleton and recovery.
Organization: EmployeeNumber normalization/reuse; status/type catalogs; employment overlap; StorageLocation lifecycle and parent-change rules.
Organization + future Position owner: PositionId contract.
Organization + Platform: cycle prevention, lock rank, row-version and idempotency transaction semantics.
Organization + AuditSecurity + Records authority: 0018 history/Hold/retention integration.
Product Owner + WG-0 + schema owner/DBA + Security: exact SQL authoring authorization and Migration 0020 contents.

## 8. Non-authorization

This is a physical design proposal only. It does not authorize product SQL/DDL, Migration 0020 authoring/apply, production schema, grants/roles/credentials, host registration, Permission keys/role grants, source Outbox, Legal Hold operations, Runtime, G1, merge or Go-Live. Migration 0020 remains RESERVED — SQL NOT AUTHORIZED.

**Disposition: 0020 physical contract proposal prepared from the current Organization Domain model. Owner/Platform/DBA/Security acceptance and explicit SQL authorization remain OPEN.**

**END — MDG-ORGANIZATION-CORE-RESOURCES-PHYSICAL-CONTRACT-001 v0.1**
