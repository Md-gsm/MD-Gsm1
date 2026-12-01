# PR #92 SQL / DDL Authorization Boundary

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-PR92-SQL-AUTHORIZATION-BOUNDARY-001 |
| Version / Date | 1.1 / 2026-12-01 |
| Supersedes | v1.0 only for the Owner-authorized, marker-guarded disposable Organization scope fixture described in §9 |\n| Status | **TEST-FIXTURE DDL AUTHORIZED ONLY — PRODUCT MIGRATION SQL / PRODUCTION DDL NOT AUTHORIZED** |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 Draft |
| Branch / input HEAD | `security/o20-o21-final-closure` / `7a244be6bff301c8fb3374169a93bf8682bcbd0d` |
| Authority reference | `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` (WG-0 canonical registry) |

## 1. Purpose

This record determines which implementation work in PR #92 can proceed without SQL/DDL and which work must stop for explicit Migration-custody, schema-owner, Product Owner, DBA/Platform or Security authorization. It is an inventory and boundary only. It does not reserve a migration, grant SQL authoring permission, authorize DDL or authorize applying anything to a live database.

## 2. Work permitted to proceed in PR #92 without new product SQL/DDL

The following may proceed, subject to normal module ownership and security review, where it does not require changing a persisted schema or production database:

- Contracts, Domain and Application implementation in C#;
- authorization, fail-closed behavior, domain policy and application orchestration;
- API middleware and dependency-injection composition using existing authorized contracts;
- Infrastructure adapter code that targets an already approved schema contract without silently changing that schema;
- unit tests, architecture tests, API tests and disposable PostgreSQL test harnesses;
- ephemeral test-only fixture setup/cleanup inside an explicitly disposable isolated PostgreSQL instance, with no production credentials or reusable product Migration file;
- Linux/Windows workflow, source checksum tooling, documentation and evidence generation;
- role/object catalog inspection code and negative privilege assertions against disposable fixtures;
- provider-neutral abstractions for keys, checkpointing, immutable storage and authenticated ingestion, without creating live resources or secrets.

A test fixture may create isolated temporary objects/roles only inside its explicitly disposable database and must clean up. Such fixture SQL is not a product migration and cannot be represented as production provisioning.

## 3. Reserved Migration slots — SQL authoring remains NOT AUTHORIZED

| Slot | Reserved scope | Current authorization | Permitted action now |
|---|---|---|---|
| 0009 | Accounting core (COA/fiscal period/journal scope) | RESERVED — SQL NOT AUTHORIZED YET | No SQL authoring/apply in PR #92; Accounting/WG-0 authority only |
| 0010 | IdentityAccess initial Owner bootstrap tables/column and related constraints/indexes, within the narrow registered scope | RESERVED — SQL NOT AUTHORIZED | Contract/design reconciliation and tests may proceed; no Migration SQL/DDL until explicit WG-0 and required owner/security gates |
| 0011 | AuditSecurity canonical ledger stream heads/events and registered constraints/indexes only | RESERVED — SQL NOT AUTHORIZED | Canonical contracts, Domain/Application and disposable fixture tests may proceed; no ledger Migration SQL/DDL until explicit WG-0 and schema-owner authorization |
| 0017 | Exactly the two fixed-signature O-46 Issue/Claim routines | RESERVED — SQL NOT AUTHORIZED | Read-only catalog/ACL preflight and routine design review; no SQL file or routine installation until Issue #126 prerequisites and explicit authorization |

The reservation of 0010 does not authorize roles, LOGINs, memberships, grants, credentials, permission/account seeds, sessions, ordinary business data or runtime activation.

The reservation of 0011 does not authorize source-module Outbox tables, checkpoint/anchor resources, roles, LOGINs, credentials, grants, operational routines or runtime activation.

The reservation of 0017 does not authorize extra tables, Views, sequences, principals, memberships, grants, broader ACLs or routines beyond the two fixed-signature functions.

## 4. Organization and source-module Outbox SQL needs

No Organization-specific Migration number/path is assigned by the current registry. PR #92 must not assume that 0018 (or any other free-looking number) is available.

Before authoring any Organization schema Migration, the following are required:

1. an owner-accepted physical contract and precise Organization data ownership;
2. a WG-0 reservation in the canonical registry with exact path, owner, bounded contents and dependencies;
3. schema-owner/Platform/Security review of objects, constraints, ACL and migration ordering;
4. explicit authorization to author SQL and run disposable PostgreSQL 18 verification.

Source-module Outbox tables are owned by their respective source modules and must not be placed in AuditSecurity Migration 0011. Each adopting source module requires its own owner-approved schema contract and WG-0 migration reservation before its product SQL is authored.

If a PR #92 implementation requires an unreserved or unauthorized schema change, record the exact dependency and keep that portion blocked. Do not use ad-hoc production SQL, an unrelated reserved slot, an unregistered migration, or a fake fixture to conceal the dependency.

## 5. O-20 physical role, LOGIN and grant changes

The O-20 role/object matrix and disposable privilege tests may be implemented and improved in source. The following actions are not authorized by this PR or by a migration reservation alone:

- create or alter any production PostgreSQL LOGIN or role;
- add role membership or change ADMIN/INHERIT/SET options;
- issue production schema/table/column/view/sequence/function grants;
- provision a service identity, worker credential, API credential or secret;
- change the live API connection identity or pool role-reset behavior against a real target;
- alter object ownership or run production DDL.

These require the exact role/object contract, accepted owner bindings, WG-0 custody where schema/Migration work is involved, and independent DBA/Platform/Security evidence. CI disposable LOGIN shims are test fixtures only.

## 6. Existing migrations and their evidence class

Migrations 0001–0008 and 0012–0016 exist in the branch and have recorded disposable verification status in the canonical registry. `VERIFIED_DISPOSABLE` means the named migration passed the recorded disposable verification; it is not permission for production apply. PR #92 must preserve their immutable checksums and must not rewrite a migration to carry unrelated O20/O21/Organization work.

## 7. Authorization decision table

| Work | Decision now |
|---|---|
| Contracts / Domain / Application code | **PERMITTED** within accepted ownership and security rules |
| C# adapters targeting already-approved schema contracts | **PERMITTED**, no schema mutation |
| Disposable PostgreSQL fixture SQL and isolated test roles | **PERMITTED** only inside disposable test DBs |
| New Organization product Migration SQL | **BLOCKED — WG-0 reservation and explicit authorization required** |
| Migration 0010 SQL | **BLOCKED — RESERVED / SQL NOT AUTHORIZED** |
| Migration 0011 SQL | **BLOCKED — RESERVED / SQL NOT AUTHORIZED** |
| Migration 0017 SQL | **BLOCKED — RESERVED / SQL NOT AUTHORIZED; Issue #126 prerequisites remain open** |
| Production LOGIN / role / membership / grant / credentials | **NOT AUTHORIZED** |
| Production DDL or migration apply | **NOT AUTHORIZED** |
| G1 / runtime activation / Go-Live | **NOT GRANTED by this record** |

## 8. Required handling in PR #92

- Work permitted under §2 must proceed in PR #92.
- Work blocked under §§3–5 must be linked to its exact authority and dependency; do not silently omit it from the five-package Definition of Done.
- A package cannot be labelled fully implemented while an essential schema dependency is unauthorized.
- Once WG-0/owners authorize a required SQL scope, its SQL, registry row, migration tests and SHA256 entry must be updated together. The authorization must be explicit and independently visible.
- This document does not modify the canonical Migration registry or close Issues #93, #118, #121 or #126.

**END — PR #92 SQL / DDL Authorization Boundary v1.0**


## 9. Owner-authorized test-only Organization fixture — 2026-12-01

The Product Owner authorizes DDL only in `tests/MDGsm.Domain.Tests/Fixtures/OrganizationResourceScopeFixture.sql` for disposable Organization Branch/Warehouse proof. Test code reads the current database comment from `pg_database` and aborts unless it contains `MDGSM_DISPOSABLE_TEST_DB`; this check occurs before fixture DDL. The fixture runs only in PostgreSQL 18 disposable Linux/Windows CI databases and is never embedded as a product Migration.

The Npgsql scope Resolver is referenced only by the test project, not by API/Desktop/Worker hosts. It uses exact caller connection/transaction, Organization-owned active assignment/resource predicates and `FOR SHARE`; returns typed Denied/Unavailable without identifiers; and never decides Permission.

This exception does not authorize `database/migrations/0018_*.sql` or `0019_*.sql`, product schema/apply, LOGIN/role/membership/GRANT/credentials/seeds, production API/worker, Outbox, AuditSecurity ACK, Legal Hold operations, Retention disposal, Runtime, G1 or Go-Live. Migration 0018 remains reserved for history/Legal Hold/Retention. Migration 0019 is a separate WG-0 reservation proposal in PR #140 / Issue #139 and remains `RESERVED — SQL NOT AUTHORIZED`. The fixture is not product SQL.
