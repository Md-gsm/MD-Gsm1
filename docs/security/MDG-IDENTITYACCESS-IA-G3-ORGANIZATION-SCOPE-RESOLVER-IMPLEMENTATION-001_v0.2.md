# IA-G3 — Organization Branch/Warehouse Scope Resolver Implementation Record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-IA-G3-ORGANIZATION-SCOPE-RESOLVER-IMPLEMENTATION-001 |
| Version / Date | 0.2 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Predecessor exact SHA | `95e4cf63625fcbf477f9e2b0d396d7764f80c279` |
| Status | NPGSQL ADAPTER; POSTGRESQL 18 LINUX/WINDOWS DISPOSABLE PROOF PASS; TESTED_DISPOSABLE_ONLY |
| Runtime | NOT_AUTHORIZED |

## 1. Authorization boundary

The Product Owner authorized the bounded Organization physical contract and real PostgreSQL adapter only for disposable test databases on Linux and Windows. This adds no PermissionKeys, role mapping, grants, production schema, product Migration SQL, API/Worker registration, mutation commands or G1.

Migration 0019 became canonical when PR #140 was approved by `mrdeljoe4` and merged to `main` at `96975f489e032130f1f5ed4112435997d341a601`. Its reservation covers only Branch, Warehouse and their two Account assignment tables plus local constraints/indexes. It is `RESERVED — SQL NOT AUTHORIZED`.

## 2. Adapter semantics

The Application contract defines Site/Warehouse scope kinds and typed Resolved/Denied/Unavailable results. Denied/Unavailable disclose no identifiers or row versions. AccountReference is expected from the validated IdentityAccess principal; resolution is not Permission.

The Npgsql adapter requires an open connection and a transaction owned by that exact connection:
- Branch requires exact active AccountBranchAssignment plus ACTIVE Branch.
- Warehouse requires exact active AccountWarehouseAssignment plus ACTIVE Warehouse plus ACTIVE current Branch.
- Branch assignment alone never implies Warehouse access; direct Warehouse assignment does not require Branch assignment.
- `FOR SHARE` locks source rows until caller commit/rollback.
- Missing/revoked/inactive scope is Denied; transaction mismatch, integrity conflict and infrastructure failure are Unavailable.
- Cancellation propagates; no fail-open fallback exists.

Infrastructure is referenced only by the test project and is not registered in API/Desktop/Worker.

## 3. Disposable fixture safety

Before fixture DDL, the test harness reads `pg_database` database-comment metadata and refuses unless it contains `MDGSM_DISPOSABLE_TEST_DB`. Initialization uses an advisory transaction lock and validates fixture version. The fixture defines only the four reserved core tables, local constraints/indexes and no-physical-delete guards. No `database/migrations/0019_*.sql` product file is created.

## 4. PostgreSQL integration scenarios

Seven scenarios cover Branch resolution/lock retention, direct Warehouse assignment, Branch-not-Warehouse implication, inactive resources, revoked/missing assignment redaction, mismatched transaction and no-physical-delete. They passed in the predecessor exact-head Persons Module Gates workflow on Linux and Windows. This new commit must pass CI again before being called green.

## 5. Remaining conditions

There is no production Organization Repository/UnitOfWork or host consumer. OrganizationUnit, Employee, Employment and StorageLocation are outside Migration 0019. Organization Permission namespace/role mapping is unaccepted; Platform global lock order and cross-module concurrency acceptance remain open.

`g1Authorized=false`, `runtimeAuthorization=false`, and all `runtimeEligible=false` remain. No production SQL/DDL, apply, role/grant/credential, API/Worker registration, G1, Runtime or Go-Live is authorized.

**Disposition:** Branch/Warehouse scope resolution is source-backed and tested against disposable PostgreSQL only; it is not a production Resolver and does not authorize access by itself.

**END — MDG-IDENTITYACCESS-IA-G3-ORGANIZATION-SCOPE-RESOLVER-IMPLEMENTATION-001 v0.2**
