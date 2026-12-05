# IdentityAccess IA-G3 — Resource Registry and Resolver implementation record

| Field | Value |
|---|---|
| Document ID | MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 |
| Version / Date | 0.8 / 2026-12-03 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Supersedes | v0.6 only for IdentityAccess resolver verification/status and the exact disposable evidence recorded below |
| Predecessor exact SHA | 6624b4917d2cd242796489509230540ef1b7ee10 |
| Status | 42 R1 FAMILIES / 63 PERMISSION KEYS INVENTORIED; SOURCE RESOLVERS AND ORGANIZATION 0018 ADAPTERS HAVE DISPOSABLE PROOFS; ONLY PERSONS PARTY IS PERMISSION-ENABLED; IA-G3 PARTIAL |
| Runtime | NOT_AUTHORIZED |

## 1. Owner authority and cross-module contract decisions

The Product Owner is the sole final project acceptance authority under GOV-IDENTITYACCESS-OWNER-001 v0.3. The independent reviewer mrdeljoe4 is reviewer-only. GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 records Organization, Platform and AuditSecurity contracts as ACCEPT WITH CONDITIONS — DESIGN/CONTRACT SCOPE ONLY. This acceptance does not waive implementation evidence or explicit non-authorizations.

Organization acceptance is limited to the agreed ownership and Branch/Warehouse/assignment model; Platform acceptance is limited to the bounded PR #92 Organization transaction lock order; AuditSecurity acceptance is limited to the v1.0 shared Outbox/canonical-event contract. These records are present; no fresh signature is requested for the same unchanged designs.

## 2. Stage 1 — Resource Registry

The R1 inventory contains 42 resource/relationship families and maps all 63 approved Permission keys. All 42 entries remain runtimeEligible=false. The executable Permission-enabled resources collection remains exactly persons.party; no new key, grant, seed, wildcard or role change is added.

## 3. Stage 2 — Organization and Finance

Four Organization resource facts (Branch, Warehouse and two Account assignments) plus Finance Party subaccount are source-backed and tested only in marker-verified disposable PostgreSQL. Migration 0019 is canonical reservation only; it remains RESERVED — SQL NOT AUTHORIZED. The test adapters are not registered in API/Desktop/Worker and do not establish Permission or Runtime authorization.

## 4. Stage 3 — RepairOperations

Repair case, technician assignment and worklog remain DISABLED_R1. The exact response is «پذیرش تعمیر در نسخهٔ بعدی فعال می‌شود.». No synthetic assignment or Role-to-Repair Scope fallback exists.

## 5. Stage 4 — IdentityAccess source implementation

Migration 0003 already owns the six source tables/relationships below. A read-only Npgsql adapter is being added within the existing shared Infrastructure persistence boundary; no new module dependency, schema, product migration or host registration is required.

| Resource | Source fact | Production blockers |
|---|---|---|
| identity.account | exact enabled Account security state under SELF/BUSINESS selector | no Permission activation, no row_version, no host consumer |
| identity.session | exact live Session plus current credential version/lease; must-change-password remains restricted | no API RecordAccess registration; token digest excluded |
| identity.credential_recovery | exact challenge/code lifecycle metadata | no digest or OTP returned; no owner reset/recovery execution authorized by this resolver |
| identity.role_assignment | exact current Account-Role relationship | no append-only role assignment history or row version; Role never grants domain Scope |
| identity.permission_policy | exact Role-Permission row plus current catalog risk/active flag | no explicit policy version/history; no Permission evaluation or role grant change |
| identity.session_policy | singleton session-capacity/heartbeat/lease policy row | no policy version or owner-binding proof; read-only only |

The resolver accepts only the caller's exact Npgsql connection and transaction, takes FOR SHARE locks, returns typed Resolved/Denied/Unavailable results and fails closed on mismatch/DB failure. Password hashes, email/phone, bearer/session digests, OTP/challenge digests and recovery-code digests are never returned.

The six resolver integration cases passed on the IdentityAccess implementation evidence head `65bf5c2009201f9fd09a198d5aee678768c9883a` using marked disposable PostgreSQL 18 databases on both operating systems:
- Linux: Persons PostgreSQL gates workflow run `46933471389`, job `persons-postgres-migrations` (`143648652936`); the Category=Integration suite and live authorization proofs passed.
- Windows: the same workflow run, job `persons-postgres-windows-migrations` (`143648653136`); the IdentityAccess PostgreSQL filter passed all six resource resolver integration tests, the session/credential lifecycle tests, the HTTP F-03 runtime identity proof, and the transaction-scoped authorization proofs.

The six registry rows are now `TESTED_DISPOSABLE_ONLY`, not `IMPLEMENTED_TESTED`. Their status records source-backed resolver behavior on disposable evidence only. They remain `runtimeEligible=false`, stay out of executable `resources[]`, and do not receive production host registration, Permission activation, owner binding, DDL, role/grant changes or Runtime authorization. The current registry validator and contract test enforce this distinction on subsequent PR heads.

## 6. Platform settings boundary

platform.settings remains NOT_IMPLEMENTED: Migration 0001 covers only Infrastructure schema version; IdentityAccess identity.system_settings is owned by IdentityAccess and is not a substitute for Platform installation/system settings. No Platform source table, versioned setting contract or Platform-owned persistence module is present. The bounded Platform lock-order acceptance does not authorize creation of Platform settings schema or migration.

## 7. AuditSecurity boundary

AuditSecurity Domain/Application/Contracts and hash-chain/Outbox code exists, and the O-21 disposable PostgreSQL hash-chain proof is included in CI. Migration 0011 remains RESERVED — SQL NOT AUTHORIZED; source modules still require their own Outbox reservations and schema/SQL authorization. The current PR has no accepted canonical central event-store read Resolver/production API host or durable end-to-end ACK evidence. The local IdentityAccess identity.security_audit_events table is not the central AuditSecurity ledger and is not substituted for it.

## 8. Organization aggregates outside the bounded 0019 slice

Organization root, OrganizationUnit, Employee, Employment and StorageLocation have domain concepts and ownership mapping but no authorized product schema/persistence source. Migration 0018 is reserved for History/Legal Hold/Retention evidence only; Migration 0019 is reserved for Branch/Warehouse/assignments only. Neither slot authorizes these additional aggregates or product SQL. Their resolvers remain blocked until a separately authorized schema/contract exists.

## 9. Remaining gates

1. Product Owner final acceptance of the complete IA-G3 registry and exact resolver evidence remains open; the independent reviewer remains review-only.
2. Row-version/history requirements, effective RecordAccess integration and protected Product Owner binding remain separate owner/architecture gates.
3. Do not invent a Platform settings table or central AuditSecurity Resolver without canonical schema and explicit SQL/DDL authorization.
4. Do not expand Migration 0019 to Organization root/unit/employee/employment/storage location.
5. Keep all unimplemented resources fail-closed; all 42 R1 entries and 63 Permission entries remain runtime-ineligible.

Conclusion: Stage 1 is mapped; Organization/Finance source facts have disposable-only proof; RepairOperations is correctly disabled; IdentityAccess has six real source resource families with read-only source resolvers tested only on marked disposable PostgreSQL 18. All six remain non-runtime-eligible and production-blocked pending Owner acceptance, version/history prerequisites and the protected API/Worker consumer gates. Platform.settings, AuditSecurity central ledger reads, and five Organization aggregates still require separately authorized source schemas and implementation. IA-G3 is not yet ready for final acceptance or Runtime.

END — MDG-IDENTITYACCESS-RESOURCE-REGISTRY-IMPLEMENTATION-001 v0.7


---

## 10. Current exact-head reconciliation — 2026-12-03

- Current PR #92 HEAD: `955138787b7acb0c6a9b16c59acb6381ca2c11cd`; Persons Module Gates `46958367454`: 13/13 SUCCESS; PostgreSQL 18 Linux/Windows jobs `143739384439` / `143739384669`: SUCCESS; CodeQL, Project Charter and Windows Installer workflows SUCCESS.
- Organization History/Hold/Retention adapters and Migration 0018 proofs pass on both disposable platforms. This updates source implementation evidence; it does not convert an Organization Resolver or Permission into production-enabled status.

R1 remains 42 resource/relationship families and 63 approved Permission keys. All 42 remain `runtimeEligible=false`; executable Permission-enabled `resources[]` remains only `persons.party`. Organization Branch/Warehouse and Account assignment facts have disposable resolver proofs; 0019 SQL is unauthorized. Organization 0018 persistence evidence does not provide the complete resource Scope/RecordAccess resolver matrix. Six IdentityAccess resolvers remain TESTED_DISPOSABLE_ONLY. Platform.settings and central AuditSecurity resolvers remain unimplemented against authorized schema; 0021/0022 are reserved only. Catalog through Treasury contracts have Product Owner acceptance, not implementation acceptance; 0023–0028 SQL remains unauthorized. RepairOperations R1 remains disabled.

**Remaining:** complete Resource × Operation × Scope × Resolver × RecordAccess × ApprovalPolicy mapping; source-owned resolvers and row-version protections; actual Organization API transaction integration after 0019/0020 authorization; complete source predicates for list/search/detail/count/export/report; Platform and AuditSecurity resources after schema authorization; fail-closed unknown/unmapped behavior.

**Disposition:** IA-G3 remains PARTIAL. 0018 adapter progress is acknowledged; the broader 42-family Registry is not complete and Runtime eligibility is unchanged.

**Version control:** the full predecessor is preserved in the timestamped `backups/` archive. This is a status-report successor only and does not expand any owner decision, migration reservation, SQL authorization, Runtime permission or release gate.
