# Cross-Module Owner and Technical Acceptance Record — PR #92

| Field | Value |
|---|---|
| Decision ID | GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 |
| Version | 0.1 |
| Date | 2026-12-01 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #92 |
| Branch | security/o20-o21-final-closure |
| Accountable signatory | `Md-gsm`, GitHub account ID `349556089`, repository Admin |
| Signatory capacity | Product Owner + Acting Cross-Module Technical Acceptance Respondent under GOV-IDENTITYACCESS-OWNER-001 v0.2 |
| Independent reviewer | `mrdeljoe4`, repository Write; reviewer requested on PR #92, formal review still separate |
| Overall result | **THREE OWNER CONTRACTS ACCEPTED WITH CONDITIONS — DESIGN/CONTRACT SCOPE ONLY** |
| Runtime / G1 / Merge | NOT AUTHORIZED |

## 1. Authority and interpretation

The Product Owner's direct instruction on 2026-12-01 authorizes the existing `Md-gsm` account to act as the single accountable human signatory for bounded Organization, Platform and AuditSecurity contract responses within PR #92. The assignment adds a capacity to an existing account; it creates no new person, module team or repository collaborator.

The signatory's repository permission was verified as `admin`; `mrdeljoe4` was verified as `write`. The latter remains the independent reviewer and is not being treated as an Organization, Platform, AuditSecurity or Legal/Records owner.

The following decisions are formal owner/accountable-signatory responses on exact, identified contract versions. They are **not** claims of production implementation acceptance, DBA/Legal external authority, deployment readiness or independent review. `ACCEPT WITH CONDITIONS` means the contract boundary is accepted and the listed conditions remain mandatory before the dependent implementation or activation can proceed.

## 2. Organization — ACCEPT WITH CONDITIONS

**Accepted documents/evidence**

| Artifact | Exact version / blob SHA | Accepted scope |
|---|---|---|
| Organization Assignment Scope Physical Design | v1.5 / `0570e69674879b8fd0b36fbad9a7dd5dd4e8fb38` | Authorization composition, Product Owner binding as an additional independent predicate, transaction/history/outbox rules and fail-closed boundaries |
| Organization Assignment Scope Logical Design | v0.7 / `a78e9d564fd05571d31feb74494c8a1e58cceab0` | Logical ownership and Branch/Warehouse assignment model |
| Organization Domain README | current branch blob `9ddb43f5447f19cc8b2727d428747624a92f8aac` | Organization-owned data boundary and single-business-context policy |
| Organization Application Contracts | current branch blob `564e69ed27a8396781795e15ee3a219b599e4653` | Command context, authorization port, UnitOfWork and repository contract boundary |
| IdentityAccess OrganizationScope Fail-Closed Contract | v0.1 / `b3ff805427c8dbe087a9f0a0c6437323ce02bc8c` | Consumer-side Deny/Unavailable and no client/cache/role fallback |

**Formal acceptance**

The signatory accepts the bounded Organization ownership and authorization design with these conditions:

1. Organization remains the sole domain owner of Employee, Employment, OrganizationUnit, Branch/Warehouse masters, Warehouse-to-Branch relation, AccountBranchAssignment, AccountWarehouseAssignment, Organization relationship history, Hold state/decision evidence and Organization retention-classification/trigger evidence.
2. Persons remains the owner of Party identity/contact data; IdentityAccess remains owner of Account, Credential, Session, Role, Permission and Grant; Inventory remains owner of stock/movement/reservation/valuation; AuditSecurity remains owner of the canonical cross-module ledger.
3. Every protected Organization command must satisfy exact IdentityAccess Permission AND authoritative Organization resource Scope AND applicable DataClassification. Product Owner binding is a distinct additional fact; it never substitutes for the exact permission.
4. Branch Scope requires the exact active Branch and an effective assignment for the current server-authenticated Account. Warehouse Scope requires the exact active Warehouse assignment, an active Warehouse and a valid current Branch relationship. Branch assignment alone does not grant every Warehouse.
5. Non-owner assignment changes require maker-checker approval bound to the exact command fingerprint/version and a distinct approver. The direct Product Owner path is available only through the protected server-side binding for the same current authenticated principal, and still requires the exact permission and all other transaction/resource/history/audit controls.
6. Missing or unavailable source/Resolver is Unavailable; absent, inactive, revoked or mismatched assignment is Denied. No role, client identifier, cache, synthetic fixture or caller-selected AccountId can create Scope.
7. The Organization mutation, IdentityAccess transaction guard, required immutable history and source-local audit intent/Outbox must share one accepted local transaction. External AuditSecurity delivery occurs only after commit.

**Conditions / non-authorizations**

- This acceptance does not claim that durable Organization PostgreSQL adapters, canonical persistence, production Resolver, production UnitOfWork, or production API consumer are complete.
- The physical object schema and exact Migration number/path still require WG-0 registry preflight and formal reservation. No number such as 0018 is presumed free. Reservation alone is not SQL/DDL authoring authorization.
- Product Owner binding remains Unavailable until its protected binding/enrollment/recovery and commit-time consistency lifecycle are implemented and accepted.
- The eight proposed `organization.*` capabilities remain NOT ACTIVE. No PermissionCatalog entry, role grant, seed, wildcard or SuperAdmin bypass is approved by this decision.
- Legal/Records classification, jurisdiction, record classes, trusted trigger anchors and competent authority appointment remain separate. Hold activation/release stays unavailable without that authority; Pending/Unknown/Unavailable remain protective. Retention expiry is ReviewRequired only; automatic disposal remains prohibited.

**Organization result: ACCEPT WITH CONDITIONS — bounded ownership and contract design accepted; physical implementation, WG-0 custody and activation remain gated.**

## 3. Platform — ACCEPT WITH CONDITIONS

**Accepted documents/evidence**

| Artifact | Exact version / blob SHA | Accepted scope |
|---|---|---|
| Platform Global Lock-Order Registry | v0.7 / `ea5437dfadc08947f9df6f3b35be9c13d071c56d` | Candidate transaction envelope and bounded resource ordering for PR #92 |
| IdentityAccess Platform Lock Participant Contract | v0.1 / `195a0df6fa66588b8ffa8a3600c075598ee08e70` | Actual IdentityAccess row-lock footprint and transaction-scoped guard behavior |
| IdentityAccess Contracts README | v1.2 semantics; current branch file | Public guard API and same-transaction boundary |
| PostgreSQL transaction-guard proof | exact tested source SHA `90fdf4a37409e32bc78695542166d31f33fed6d4` | Actual IdentityAccess guard holds Account/Session/AccountRole/Role/RolePermission/Permission locks through transaction completion; competing revocation/permission changes serialize behind the protected write |

**Accepted bounded order**

For the PR #92 Organization mutation envelope, the following ordered participants are accepted as the design baseline:

| Rank | Participant | Required rule |
|---:|---|---|
| 00 | Command idempotency receipt / request fingerprint | Stable actor + operation + key digest; serialize duplicate command and recover the same durable result |
| 10 | IdentityAccess authorization facts | Server-derived current principal; exact permission guard; retain all effective Account/Session/AccountRole/Role/RolePermission/Permission row-share locks through caller commit/rollback |
| 20 | Maker-checker approval request | RequestId order; bind to immutable command fingerprint and expected aggregate version; distinct actor |
| 30 | Organization Branch aggregate | Canonical deterministic resource-ID ordering |
| 40 | Organization Warehouse aggregate | Canonical deterministic resource-ID ordering |
| 50 | Organization Account-Branch / Account-Warehouse assignment aggregates | Resource type, resource ID, AssignmentId/AccountId deterministic tie-breaker |
| 60 | Immutable Organization history | Append only after required mutable aggregate locks; no ordinary prior-history-row lock |
| 70 | Source-local AuditIntent / Outbox | Insert atomically after domain facts/history in the same local transaction; worker network delivery only after commit |

Within one rank, identifiers must be sorted by the canonical deterministic comparator accepted for the relevant resource type. A transaction must never acquire a lower accepted rank after a higher one. The order is scoped to the current Organization mutation path; it does not silently enlist Finance/Accounting or Inventory data.

**Conditions / non-authorizations**

1. Finance/Accounting and Inventory data are explicitly outside this bounded transaction scope. No combined Organization+Finance/Accounting/Inventory production writer is authorized under this acceptance. Any such integration requires a versioned order extension, each affected data owner's response and new competing-writer PostgreSQL proofs before implementation use.
2. The current disposable proofs support the IdentityAccess guard and tested synthetic Organization participants; they do not prove every actual cross-module production UnitOfWork. No test fixture is promoted to production evidence.
3. Platform must define and test the maximum protected-transaction duration, cancellation/deadline behavior, lease-expiry margin/commit reserve, lock/statement timeout, SQLSTATE deadlock classification, bounded retry, rollback, crash-before-commit, unknown-commit and idempotent replay before production activation.
4. Network delivery to AuditSecurity must remain outside the protected domain transaction and outside domain-lock ownership.
5. No cross-module production mutation, global ERP-wide lock order, or Runtime activation is granted by this bounded acceptance.

**Platform result: ACCEPT WITH CONDITIONS — bounded PR #92 Organization transaction order accepted; ERP-wide Finance/Inventory integration and production timing/failure proofs remain gated.**

## 4. AuditSecurity — ACCEPT WITH CONDITIONS

**Accepted documents/evidence**

| Artifact | Exact version / blob SHA | Accepted scope |
|---|---|---|
| AuditSecurity Source Outbox Contract | v1.0 / `5ee6c1503e4124b713a60e8cb0b55925ca5897ed` | Canonical event intent, source-local Outbox, authenticated delivery, durable ACK, retry/quarantine/replay and worker least-privilege boundary |
| IdentityAccess AuditSecurity Non-Adoption Contract | v0.1 / `e5fdd203ff43e8b86bebe2ccc3f0694338fef4a3` | Accurate separation of local IdentityAccess audit from central AuditSecurity adoption/ACK |

**Formal acceptance**

The signatory accepts AuditSecurity v1.0 as the shared source-event / canonical-ledger contract with these mandatory conditions:

1. Each source module owns its own immutable `audit_outbox_events` and mutable `audit_outbox_delivery` tables in its own schema boundary; AuditSecurity owns only the canonical cross-module ledger, stream order, hash chain, checkpoint and durable ingestion receipt.
2. Delivery is at-least-once. A replay must use the same EventId and canonical intent; the canonical service must return the original durable receipt for the same digest. A 2xx response alone is not ACK.
3. Canonicalization remains deterministic and byte-identical across Contracts/Domain. Event type and actor/subject references must be server-derived. Metadata remains empty until a specific event-type allow-list is versioned and approved. Secrets and unnecessary personal data are prohibited.
4. Source fact, immutable event intent and initial delivery metadata commit in the same source-local transaction. The worker claims a bounded lease in a short transaction, commits the claim, then performs authenticated delivery; no source-domain lock is held during network calls.
5. ACK requires matching EventId, stream, contract version, sequence, IntentDigest and EventHash, an active lease token and durable receipt. Transient failures retry within bounded policy; permanent rejection/integrity errors quarantine. No silent discard or unbounded retry.
6. The delivery worker uses the least-privilege source-local identity; it cannot mutate immutable payload, read business data, access credentials/sessions or connect directly to canonical ledger tables.

**Conditions / non-authorizations**

- Migration 0011 is reserved for the central canonical ledger only. Every source module needs its own WG-0 Migration reservation, schema-owner acceptance and explicit SQL/DDL authorization before its Outbox schema is authored/applied.
- IdentityAccess currently retains its local append-only `identity.security_audit_events`. That is not the canonical AuditSecurity ledger, not the source-local Outbox pair and not a durable central ACK. IdentityAccess source adoption remains NOT IMPLEMENTED / NOT ACCEPTED.
- Organization source Outbox adoption, production AuditSecurity API/Worker, worker credentials, authenticated host transport, KMS/HSM custody, external immutable anchor and operational alert/runbook remain gated.
- Retention/Legal Hold coverage across source Outbox, canonical ledger, replicas, backups, exports and external immutable surfaces requires each surface owner's durable evidence. No Legal/Records authority is appointed by this decision.

**AuditSecurity result: ACCEPT WITH CONDITIONS — shared contract v1.0 accepted; source adoption and production service/ACK remain gated.**

## 5. Accountable technical response and review

The authorized accountable technical respondent for all three decisions above is:

**`Md-gsm` — Product Owner and Acting Cross-Module Technical Acceptance Respondent, account ID `349556089`.**

This designation is made under assignment successor GOV-IDENTITYACCESS-OWNER-001 v0.2, pursuant to the Product Owner's explicit instruction on 2026-12-01. It solves the missing human signatory within the existing two-account restriction; it does not create separate module owners or transfer the domain ownership listed above.

`mrdeljoe4` remains the independent Security/Architecture reviewer, not the technical owner/signatory. The exact-SHA review is still required for IA-G7 and PR #92 readiness. At the time this record is created, no independent review submission is being claimed.

## 6. Gate disposition

The three requested design/contract owner responses are now formally recorded as ACCEPT WITH CONDITIONS. The following are separate implementation/release conditions and are not represented as satisfied:

- Organization durable persistence/Resolver, WG-0 Migration reservation and exact SQL authorization;
- Platform deadline/lease margin and actual multi-module competing-writer/failure proofs;
- AuditSecurity source adoption, durable central ACK, production API/Worker and recovery/operations evidence;
- Legal/Records authority and record-classification decisions;
- IA-G3 Resource Registry, IA-G4 metadata, IA-G5 Seed Plan, IA-G6 full security/Scope/SoD/Session proofs and IA-G7 independent review / explicit release authorization;
- exact-head CI for every successor commit and explicit Product Owner readiness/merge decision.

The bounded acceptances in this document close the **human accountable-response and design/contract acceptance** gap for the three requested areas. They do not close the implementation or release gates.

## 7. Explicit non-authorizations

This decision does not:
- activate any of the eight Organization candidate PermissionKeys or add any role grant;
- authorize DDL, Migration, Seed, DB Grant, principal, credential, production API/Worker, binding, Legal Hold activation/release or data disposal;
- authorize a production Organization UnitOfWork or cross-module writer;
- promote any synthetic fixture to production evidence;
- waive independent review, required exact-head CI or legal/security gates;
- mark PR #92 ready, merge it, or authorize G1/Runtime/Go-Live.

`g1Authorized=false`, `runtimeAuthorization=false`, and all `runtimeEligible=false` remain unchanged.

**END — GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1**
