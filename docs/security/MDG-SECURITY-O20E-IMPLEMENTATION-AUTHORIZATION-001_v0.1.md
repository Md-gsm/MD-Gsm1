# O20-E Organization Implementation Authorization — Owner Decision Record

| Field | Value |
|---|---|
| Document ID | MDG-SECURITY-O20E-IMPLEMENTATION-AUTHORIZATION-001 |
| Version / Date | 0.1 / 2026-12-20 |
| Authority | Product Owner `Md-gsm` |
| Decision source | Explicit Product Owner instruction in the 2026-12-20 project conversation |
| Scope policy | O20-E Data Ownership v0.7; Organization Assignment Logical Design v0.7; Physical Design v1.8 |
| Machine gate | `docs/security/organization-g1-implementation-authorization.json` |
| Status | OWNER IMPLEMENTATION AUTHORIZATION ACTIVE; TECHNICAL G1 ACCEPTANCE AND PRODUCTION ACTIVATION NOT GRANTED |

## 1. Owner decision

The Product Owner explicitly authorizes immediate implementation work to complete the Organization Branch/Warehouse assignment capability and its real IdentityAccess integration. This is the current owner authorization for the bounded implementation scope below. It supersedes earlier status statements that prohibited beginning Organization G1/Runtime implementation, but it does not convert an implementation authorization into technical G1 acceptance or production release permission.

The authorization is recorded as `ownerAuthorizedG1Implementation=true`, `organizationImplementationAuthorized=true`, `runtimeHostCompositionAuthorized=true`, `nonProductionRuntimeExecutionAuthorized=true`, `ddlAuthoringWithinReservedScopeAuthorized=true`, `migrationRunnerImplementationAuthorized=true`, and `disposableMigrationApplyAuthorized=true`.

## 2. Bounded implementation scope

The authorized module owner is Organization. Work is limited to the already reserved Migration 0019/0020 scope and the corresponding real module implementation:

- `organization.branches`;
- `organization.warehouses`;
- `organization.account_branch_assignments`;
- `organization.account_warehouse_assignments`.

Implementation may include Domain/Application handlers, repositories, PostgreSQL adapters, exact Organization scope resolution, transaction-scoped IdentityAccess permission and Product Owner binding integration, API contracts/endpoints, Host composition, migration-runner integration, and automated tests.

The authorized work must implement explicit assignment facts. Employment, role names, branch membership, a caller-supplied scope ID, or a Branch assignment must never be treated as proof of Warehouse access. Warehouse access requires an explicit active assignment to the exact WarehouseId plus an active Warehouse and valid active current Branch. IdentityAccess permission and Organization assignment are conjunctive and fail closed.

The approved Product Owner exception remains limited to Organization Branch/Warehouse assignment create/change/revoke. Non-owner self-assignment remains prohibited; non-owner assignment commands require the accepted distinct second approver. No owner exception may bypass authentication, exact permission, exact-resource validation, version checks, idempotency, immutable history, local audit intent, or transaction consistency.

## 3. DDL and migration scope

SQL/DDL authoring and execution are authorized only within the existing, canonical Organization reservations 0019 and 0020 and only for marked disposable PostgreSQL 18 validation databases. The migration runner and installer/upgrade execution path may be implemented and tested.

Migration history is immutable: no already merged or applied migration may be edited in place. Any additive or fix-forward migration must first receive its own WG-0 sequence reservation and explicit bounded Product Owner authorization. No unrelated schema, table, principal, role, LOGIN, membership, GRANT, credential, secret or privilege expansion is included.

## 4. Runtime boundary

Organization API/Host composition and non-production execution are authorized for implementation and controlled integration testing. Production request serving, external listener activation and production runtime enablement remain disabled until technical G1 is accepted on the exact final source SHA and every dependent owner/security/release gate is closed.

The runtime must not become permissive while a required IdentityAccess contract, immutable Product Owner binding, commit-time guard, Platform lock order, Organization assignment, AuditSecurity evidence, or SQL RowScope result is missing or unavailable.

## 5. Gates retained before production

The owner authorization does not waive or substitute for:

1. Completed assignment handlers, persistence, transaction and failure/replay recovery tests.
2. IdentityAccess public contract acceptance and commit-time authorization guard behavior on the same transaction.
3. Proof of immutable installation-scoped Product Owner binding and same-AccountId recovery/consistency.
4. Platform acceptance of the global cross-module lock order and transaction/concurrency protocol.
5. AuditSecurity canonical event/evidence and durable delivery integration for protected operations.
6. SQL RowScope and exact Branch/Warehouse resource tests across every implemented query/read path.
7. PostgreSQL 18 Linux and Windows exact-head migration, idempotence, rollback, concurrency, recovery and ACL proofs.
8. Independent Architecture/Security/DBA review of the exact final SHA, with findings and retests recorded.
9. Legal/Records classification and operational Legal Hold controls applicable to the actual operator and records.
10. Production target backup/restore, privilege inventory, preflight and change-window acceptance.

Only after those gates pass may a separate exact-SHA technical G1 decision set `g1Authorized=true`. Production apply and Go-Live remain separate release decisions.

## 6. Explicit non-authorization

This record does **not** authorize:

- `g1Authorized=true`, production Runtime activation, public/external listener enablement, release or Go-Live;
- applying any migration or DDL to a production/customer/operational business database;
- production LOGINs, DB roles, memberships, GRANTs, credentials, secrets or privilege expansion;
- modifying IdentityAccess account, credential, session, role or permission records from Organization;
- editing merged/applied migrations or using unreserved migration numbers;
- warehouse access through branch inheritance;
- automatic deletion, purge, anonymization, masking or retention shortening.

The machine-readable gate deliberately enforces these exclusions and is run in CI. The user instruction is recorded as Product Owner authorization, not as an independent reviewer signature or DBA approval.

**Disposition:** bounded Organization implementation, Host composition, migration-runner implementation and disposable PostgreSQL execution are OWNER-AUTHORIZED. Technical G1 is NOT ACCEPTED; production Runtime is DISABLED; production migration apply is NOT AUTHORIZED; production credentials/grants and Go-Live remain NOT AUTHORIZED.

**END — O20-E Organization Implementation Authorization v0.1**
