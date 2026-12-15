# Organization First-Run Audit Intent and Outbox Adoption Contract — Proposal

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-AUDIT-EVENT-OUTBOX-CONTRACT-001 |
| Version / Date | 0.4 / 2026-12-15 |
| Supersedes | v0.3 only for First-Run adoption and alignment with the published AuditSecurity Source Outbox Contract v1.0; v0.3 is archived unchanged |
| Governing architecture | MDG-ARCH-MASTER-001 v3.0.4 |
| Governing source contract | MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001 v1.0 |
| First-Run product contracts | MDGSM-FIRST-RUN-WIZARD-CONTRACT-001 v1.0; MDG-ORGANIZATION-FIRST-RUN-BOOTSTRAP-CONTRACT-001 v0.3 |
| Related decision | Issue #164 — accepted first-run transaction order |
| Related physical work | Migrations 0018, 0019, 0020 and reserved 0029 |
| Status | FIRST-RUN ADOPTION PROPOSAL — ORGANIZATION / AUDITSECURITY / PLATFORM / SECURITY ACCEPTANCE OPEN |
| SQL / DDL | NOT AUTHORIZED |
| Worker / Runtime / G1 | NOT AUTHORIZED |

## 1. Purpose and precedence

This proposal makes the Organization source-local audit-intent/outbox requirement explicit for the first-run operation that creates the installation's initial Organization resources and two initial Owner assignments.

It adopts the published AuditSecurity Source Outbox Contract v1.0 as the source-neutral contract candidate. It does not create a second canonical audit ledger, amend the AuditSecurity canonical ledger, authorize a source migration, provision a worker identity, or activate production delivery.

The First-Run Product and Organization contracts remain controlling for the business facts and transaction sequence. This document may not add Wizard inputs or change the accepted Organization resources, Owner policy, BOOTSTRAP_ONLY proof boundary, receipt semantics or transaction order.

## 2. Established ownership and published source contract

The following boundaries are already present in the repository and are not new decisions here:

1. Organization owns its Organization root, SHOP Unit, MAIN Branch, DEFAULT Warehouse, the two initial Owner assignments, their immutable domain history and its local source Outbox.
2. AuditSecurity owns the canonical shared AuditEvent/SecurityEvent ledger, stream order, canonical hash chain, durable ingestion receipt, event retention and audit access/export.
3. Platform owns endpoint authentication, service availability, worker operations and deployment trust. Organization must not query or mutate AuditSecurity private tables.
4. Delivery is at-least-once. Exactly-once transport is not claimed. A retry uses the exact same EventId and canonical intent.
5. The public source interface is `IAuditEventOutboxWriter.EnqueueAsync(DbConnection, DbTransaction, AuditEventSubmission, CancellationToken)`. It must use the caller's active connection/transaction, insert immutable intent and initial delivery state, and must not open, commit or dispose a second transaction.
6. The published `AuditEventSubmission` carries EventId, AuditStreamId, schema/canonicalization versions, SHA-256 code, fixed EventTypeCode, OccurredAtUtc, typed Actor/Subject references, SourceModuleCode, SourceEventId, CorrelationId, optional CausationId, OutcomeCode, Metadata and ContractVersion.
7. Contract v1.0 canonicalization is strict UTF-8, NFC-normalized, deterministically field-ordered and metadata-sorted, UTC-microsecond normalized, with SHA-256 over exact canonical intent bytes. Contract/domain golden-vector parity is mandatory.
8. The current generic `PostgresAuditEventOutboxStore` can be configured for one source schema and requires the caller's active Npgsql connection/transaction for Enqueue. Its current behavior rejects all non-empty Metadata until an event-type-specific allow-list is reviewed and published.
9. Each source owns two physically separate local tables: immutable `audit_outbox_events` and mutable `audit_outbox_delivery`. The latter carries PENDING / IN_FLIGHT / ACKNOWLEDGED / QUARANTINED state and finite lease/retry metadata.
10. The shared logical worker identity and candidate PostgreSQL names in the AuditSecurity contract are specifications only. No production LOGIN, ACL role, credential, service, worker or grant is provisioned by this proposal.

## 3. First-Run transaction integration

Issue #164 accepts the following Organization-owned local transaction order:

1. Reconcile any committed OrganizationCreated receipt/root after the accepted installation-scoped serialization gate.
2. Verify the local Setup proof and transaction-scoped IdentityAccess Owner binding and consume the dedicated BOOTSTRAP_ONLY capability.
3. Create the Organization root and SHOP Unit.
4. Create MAIN Branch, then DEFAULT Warehouse.
5. Create both distinct active Owner assignments.
6. Append all required Organization-owned relationship-history records through the existing Migration 0018 path.
7. Enqueue all required Organization audit intents and their initial delivery rows in the same Organization transaction.
8. Insert the immutable OrganizationCreated receipt last.
9. Commit once.

The Organization facts, 0018 history rows, source-local audit intents, initial delivery rows and OrganizationCreated receipt must either commit together or roll back together.

No HTTP call, AuditSecurity network request, ACK wait, delivery retry, worker claim or remote service interaction occurs while the Organization transaction or its domain locks are held. Delivery starts only after the local transaction commits.

The OrganizationCreated receipt is not a substitute for source audit intent. The source outbox is not a substitute for the canonical AuditSecurity ledger. The two records have separate ownership and separate purpose.

## 4. First-Run event taxonomy — proposals, not registered event types

The companion History/Audit mapping, now merged into main through PR #212, recommends six fact-level events, one for each immutable Organization History record. This proposal adopts that candidate mapping for consistency only; it does not register or approve any event type. Organization, AuditSecurity and Security must accept the fact granularity and exact event taxonomy before a source event can be enqueued or delivered.

| First-Run business fact | Candidate source EventTypeCode | SourceEventId candidate | Approval semantics | Registration state |
|---|---|---|---|---|
| Organization root created | `organization.first.run.root.created` | Corresponding History EventId | NotRequired | NOT REGISTERED |
| SHOP Unit created | `organization.first.run.shop.unit.created` | Corresponding History EventId | NotRequired | NOT REGISTERED |
| MAIN Branch created | `organization.first.run.main.branch.created` | Corresponding History EventId | NotRequired | NOT REGISTERED |
| DEFAULT Warehouse created | `organization.first.run.default.warehouse.created` | Corresponding History EventId | NotRequired | NOT REGISTERED |
| Initial Owner Branch assignment | `organization.first.run.product.owner.direct.branch.assignment.created` | Corresponding History EventId | PRODUCT_OWNER_DIRECT | NOT REGISTERED |
| Initial Owner Warehouse assignment | `organization.first.run.product.owner.direct.warehouse.assignment.created` | Corresponding History EventId | PRODUCT_OWNER_DIRECT | NOT REGISTERED |

The first four candidate EventTypeCodes exactly mirror the operation codes in PR #212. The two assignment event types use explicit `product.owner.direct` semantics so the required bounded attribution is not hidden in OutcomeCode or unapproved Metadata. The corresponding History records remain the authoritative source for actor, subject, approval mode, reason and idempotency.

These values are candidate names only. None is registered, authorized for emission or evidence of AuditSecurity acceptance. AuditSecurity must register each exact code, source module, schema version, allowed outcome values, required/optional fields and Metadata policy before any source event can be written or delivered.

The older general-purpose Branch/Warehouse/assignment event candidates in Organization Outbox v0.3 are not registrations and do not replace this distinct First-Run mapping. The six-fact granularity remains a proposal until Organization and AuditSecurity explicitly accept it.

## 5. Proposed field mapping and unresolved identity decisions

The following mapping is a review proposal, not an accepted serialization contract:

| Audit submission field | Proposed Organization source |
|---|---|
| SourceModuleCode | Fixed Organization source code, subject to AuditSecurity registration |
| ActorTypeCode / ActorId | Account reference from the verified #185 binding and #186 local continuation; never from Wizard input |
| SubjectTypeCode / SubjectId | The subject of the exact fact where applicable; for initial assignments it may identify the assigned Owner Account |
| SourceEventId | Stable ID of the corresponding immutable Organization history event |
| CorrelationId | Trusted SetupOperationId for the same first-run operation |
| CausationId | Exact OwnerBound receipt or other accepted preceding proof reference; AuditSecurity/Platform must select the canonical meaning |
| AuditStreamId | Organization-owned stream identity; AuditSecurity/Platform must define whether this is OrganizationId or another stable stream ID |
| EventId | Server-generated stable event identity. UUIDv7 is a candidate consistent with repository identifier policy, but this Outbox contract does not independently approve it |
| OccurredAtUtc | Server UTC time corresponding to the source fact; canonicalizer normalizes to UTC microseconds |
| OutcomeCode | Fixed registered success code for the accepted event type |
| Metadata | Empty under the current writer rule until an event-type-specific allow-list is accepted |

### 5.1 PRODUCT_OWNER_DIRECT attribution

The First-Run Organization contract requires the two initial assignment History records to preserve actor/subject attribution, reason, idempotency/correlation and `PRODUCT_OWNER_DIRECT` approval mode.

The current `AuditEventSubmission` has no dedicated ApprovalMode or Reason field, and the current generic Outbox writer rejects non-empty Metadata. Therefore the source must not:
- put free-form reason text in OutcomeCode;
- encode approval mode in an undocumented field;
- send non-empty Metadata before a reviewed event-type allow-list exists;
- omit the approved assignment attribution from the authoritative Organization History.

**Preferred candidate:** use the two distinct assignment EventTypeCodes in §4, which explicitly name the bounded `PRODUCT_OWNER_DIRECT` first-run assignment semantics. This is compatible with the current source submission shape and keeps Metadata empty. It is not accepted until AuditSecurity confirms these exact event semantics in its registry and Organization/Security confirm the event mapping preserves the intended source attribution and data-minimization policy.

If the event-registry approach is rejected, the only alternatives are a separately reviewed versioned event-type Metadata allow-list for a bounded approval-mode code and opaque History reference, or a separately reviewed AuditEventSubmission contract evolution. Neither alternative is authorized by this proposal. The detailed reason remains in protected Organization domain History; no free-form user data or secrets are placed in the Audit submission.

### 5.2 Stream and event identity

The current source contract does not choose Organization's AuditStreamId, source sequence semantics or UUIDv7 requirement for EventId. Platform/AuditSecurity must accept those values and the exact mapping from each Organization history fact to SourceEventId. A process-local counter or client-supplied identifier is not acceptable.

## 6. Physical storage and migration boundary

The Organization source Outbox is separate from all existing Organization migrations:

- Migration 0018 remains append-only relationship history, Legal Hold and Retention evidence.
- Migration 0019 remains Branch, Warehouse and the two account-assignment resources.
- Migration 0020 remains Organization core resources.
- Reserved Migration 0029 remains the immutable OrganizationCreated receipt only.
- None of those migration scopes may be expanded to include the Outbox.

The source contract's two-table layout is the physical design candidate under the Organization schema:
- `organization.audit_outbox_events`: immutable canonical source intent and digest;
- `organization.audit_outbox_delivery`: mutable delivery, lease, retry, ACK and quarantine metadata.

A separate Organization-owned Migration slot is required. No number or file path is selected by this proposal. WG-0 must check the canonical Migration Registry and assign a unique slot after the source contract and physical design are accepted. A later SQL PR requires separate explicit Product Owner SQL authorization.

The generic `PostgresAuditEventOutboxStore` is an existing adapter candidate, but it does not by itself establish the permitted dependency path from Organization Infrastructure. The current Organization Infrastructure project does not reference AuditSecurity Contracts; shared Infrastructure already references the published AuditSecurity Contracts. Architecture must explicitly accept the composition/adapter direction before a project reference or registration is changed. Organization must not depend on AuditSecurity Application, Domain or Infrastructure, and no dependency on the shared BuildingBlocks.Infrastructure assembly may be added to Organization Domain/Application.

No source Outbox schema, Entity Framework mapping, grant, role, LOGIN, worker registration or Host activation is authorized here.

## 7. Delivery, acknowledgement and first-run completion

After the Organization transaction commits:
- the dispatcher claims a bounded local batch using the accepted lease protocol;
- it commits the claim before sending;
- it sends the unchanged canonical submission over the authenticated AuditSecurity ingestion contract;
- transient failures use finite configured retry; permanent/version/auth/conflict failures are quarantined;
- the source row becomes ACKNOWLEDGED only after the returned durable receipt exactly matches EventId, AuditStreamId, ContractVersion, sequence, IntentDigest and EventHash and the lease remains valid;
- unknown transport outcome retries the exact same EventId and exact canonical intent;
- a same EventId with a different digest is an integrity conflict, never an update.

The first-run Organization command must not wait for remote ACK while holding DB locks. A separate Product Owner/Security/Platform decision is still required on whether Platform may progress the overall Wizard lifecycle to Completed when the local source intent is durable but its canonical AuditSecurity ACK remains pending. This proposal recommends that the local OrganizationCreated step depend on the committed Organization receipt plus local Outbox commit, not network availability; the final Completed/Go-Live gate must follow an explicit Product Owner decision and may impose an additional reconciliation requirement. The recommendation is not accepted by this document.

The dispatcher’s max attempts, max event age, batch size, lease duration, retry schedule, alert thresholds, quarantine authority, manual replay and runbook must be finitely configured and accepted. No numeric production setting is invented here.

## 8. Required acceptance and proof

| Boundary | Exact decision/evidence required |
|---|---|
| Product Owner | Accept source Outbox adoption, event fact granularity and whether pending central ACK blocks First-Run Completed |
| Organization | Accept event-to-history mapping, first-run source facts, Actor/Subject, source idempotency and one-transaction Writer boundary |
| AuditSecurity | Register exact event-type codes, schema/outcome allow-lists, canonicalization, EventId replay/digest conflict and durable ACK semantics |
| Platform | Accept AuditStreamId/EventId generation, authenticated endpoint/service boundary, delivery schedule, worker lifecycle and restore/reconciliation behavior |
| Security / DBA / WG-0 | Accept event metadata allow-list, schema/object ACL, append-only enforcement, worker effective privileges, exact source migration custody and retention/Hold treatment |

The Product Owner remains the sole final project acceptance authority. Technical review findings are not product acceptance or SQL authorization.

Required disposable PostgreSQL 18 Linux and Windows evidence:
- Organization facts + 0018 history + all outbox events + initial delivery rows + 0029 receipt commit/rollback atomically;
- exact EventId/same digest replay returns original event and retains exactly one delivery row;
- same EventId/different digest is rejected without mutating original intent;
- existing event without delivery state fails as an integrity defect;
- metadata is empty unless exact event-type allow-list tests authorize it;
- unsupported EventTypeCode/schema/canonicalization/ContractVersion fails before write;
- worker claims are concurrent-safe and leases finite; stale lease cannot ACK;
- exact durable ACK validation, unknown response retry and remote-commit/local-ACK-loss recovery;
- worker cannot UPDATE/DELETE/TRUNCATE immutable intents, access business/IdentityAccess tables or write AuditSecurity canonical ledger;
- source and worker roles are tested against effective PostgreSQL 18 ACL without implicit privilege expansion;
- all source tests use marker-verified disposable databases only.

No test using a synthetic canonical endpoint may be described as proof of a deployed production AuditSecurity service.

## 9. Ordered downstream PRs

1. **This PR — contract adoption proposal:** no SQL, no migration number, no runtime.
2. **WG-0 reservation PR:** only after Organization/AuditSecurity/Platform/Security physical acceptance; reserve one Organization-owned source Outbox migration slot.
3. **Outbox SQL PR:** only after a separate explicit Product Owner SQL authorization and exact WG-0 reservation; implement the two source-local tables and local constraints only.
4. **Organization Writer PR:** integrate the accepted Outbox writer in the real Organization transaction, using the accepted dependency path; keep all remote delivery outside the transaction.
5. **Dispatcher/worker integration PR:** only after identity/ACL/endpoint/operations decisions; use an already authorized worker identity or a separately accepted identity plan, never create one implicitly.
6. **Integrated proof PR:** real Migration + Organization Writer + source Outbox + exact durable ACK replay proof on PostgreSQL 18 Linux/Windows.

The branch/warehouse resources and Organization root/Unit migrations remain separate prerequisites under the Organization First-Run Physical Implementation Plan v0.1. No PR in this sequence is permission to implement an unaccepted physical boundary.

## 10. Explicit non-authorization

This document does not:
- authorize SQL/DDL or EF mapping for any Migration;
- reserve or assign a new Migration number;
- add Organization event types to the AuditSecurity registry;
- authorize non-empty Metadata or evolve AuditEventSubmission;
- provision a worker LOGIN, ACL role, service credential, certificate, grant or secret;
- register a production dispatcher, worker, API route or Host service;
- authorize Runtime, G1, production database apply, LAN, release or Go-Live.

**Disposition:** the six candidate first-run Audit EventTypeCodes and their mapping to the six Organization History facts are now aligned with the companion mapping merged through PR #212, including the two distinct `product.owner.direct` assignment event types. This closes the prior proposal-level gap in taxonomy and attribution representation only: all six codes remain `NOT REGISTERED` and are not authorized for enqueue or delivery. Organization first-run Outbox adoption is still pending AuditSecurity event registration and schema/outcome/Metadata acceptance; Platform/AuditSecurity decisions for AuditStreamId, EventId generation, SourceEventId semantics and CausationId; Architecture acceptance of the Organization Infrastructure dependency/composition direction; WG-0 custody for a separate Organization-owned Outbox migration; and the Product Owner/Security/Platform decision on whether pending canonical ACK blocks Wizard `Completed`. Until these decisions and exact-SHA evidence are accepted, keep delivery disabled and all source writes fail-closed.

**END — MDG-ORGANIZATION-AUDIT-EVENT-OUTBOX-CONTRACT-001 v0.4**
