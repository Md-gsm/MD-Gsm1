# IA-G3 — Organization Branch/Warehouse Scope Resolver Implementation Record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-IA-G3-ORGANIZATION-SCOPE-RESOLVER-IMPLEMENTATION-001 |
| Version / Date | 0.1 / 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | `security/o20-o21-final-closure` |
| Baseline SHA | `afcb78820cceab0b311137c31b43983115629aa7` |
| Status | SOURCE-BACKED TEST-ONLY ADAPTER AND POSTGRESQL 18 PROOF ADDED; EXACT-HEAD CI PENDING |
| Runtime | NOT_AUTHORIZED |

## 1. Owner authorization

The Product Owner authorized the bounded Organization physical contract and real PostgreSQL scope adapter **only for isolated disposable PostgreSQL tests on Linux and Windows**. The target contract is v1.6. No PermissionKeys, role mapping, grants, production schema, product Migration, API/worker wiring, mutation command or G1 decision is added.

## 2. Source implementation

The Application contract defines Site/Warehouse scope kinds and typed Resolved/Denied/Unavailable results. Denied/Unavailable disclose no identifiers or row versions. AccountReference must come from the server-validated IdentityAccess principal; successful scope resolution is not a Permission decision.

The Npgsql adapter requires an open connection and a transaction owned by that exact connection. Branch resolves only through exact active AccountBranchAssignment + ACTIVE Branch. Warehouse resolves only through exact active AccountWarehouseAssignment + ACTIVE Warehouse + ACTIVE current Branch. Branch assignment does not imply Warehouse access; direct Warehouse assignment does not require Branch assignment. It uses `FOR SHARE` to hold exact rows until caller commit/rollback. The adapter is referenced only by the test project and is not registered by any host.

## 3. Disposable PostgreSQL fixture

The test-only fixture defines the four O20-E core tables, local FK/check/unique indexes, revocation consistency and physical-delete guards. The R1 one-active-Branch invariant is enforced by a partial unique index.

The test harness reads the current database comment from `pg_database` and aborts before executing fixture SQL unless it contains `MDGSM_DISPOSABLE_TEST_DB`. It serializes fixture initialization with an advisory transaction lock and validates fixture version 1. No `database/migrations/0019_*.sql` product file is created.

## 4. Integration scenarios

Tests cover Branch assignment resolution and lock retention; direct Warehouse assignment without Branch assignment; Branch assignment not implying Warehouse access; inactive Warehouse/current Branch denial; revoked/missing assignment denial without identifiers; connection/transaction mismatch; and physical-delete rejection.

## 5. Migration split and remaining gates

0018 remains reserved for history, Legal Hold and Retention. 0019 is a distinct WG-0 reservation proposal in PR #140 / Issue #139 and remains `RESERVED — SQL NOT AUTHORIZED`. The fixture is not product SQL.

IdentityAccess Organization Permission namespace/role mapping/grant acceptance, Product Owner binding transaction implementation, Platform lock order, production migrations/privileges, OrganizationUnit/Employee/Employment/StorageLocation persistence, Outbox/AuditSecurity ACK, legal/records classification, Legal Hold/Retention operations, Host registration, Runtime, G1 and Go-Live remain open.

**Disposition:** a source-backed Npgsql Branch/Warehouse scope Resolver is added for disposable integration proof. Exact-head Linux/Windows CI must pass before it is marked TESTED. Production use remains NOT_AUTHORIZED.

**END — MDG-IDENTITYACCESS-IA-G3-ORGANIZATION-SCOPE-RESOLVER-IMPLEMENTATION-001 v0.1**
