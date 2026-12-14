# Organization First-Run History and Audit Fact Mapping — Proposal v0.1

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-HISTORY-EVENT-CONTRACT-001 |
| Version / Date | 0.1 / 2026-12-15 |
| Baseline | Md-gsm/MD-Gsm1 main at `1b87727514e2b246bbffc18e6004ab6418fff580` |
| Organization contracts | First-Run Bootstrap v0.3; Assignment Scope Logical v0.7; Physical v1.7 |
| Audit contract | AuditSecurity Source Outbox v1.0 |
| First-Run decision | Issue #164 |
| Related PRs | #209, #210, #211 |
| Status | INITIAL HISTORY / AUDIT MAPPING PROPOSAL — ACCEPTANCE OPEN |
| SQL / DDL / event registration | NOT AUTHORIZED |
| Runtime / delivery / G1 | NOT AUTHORIZED |

## 1. Purpose

This proposal defines a deterministic candidate mapping for the six Organization-owned facts created by the first-run operation. It prevents the future Writer from inventing operation codes, reason strings, field serialization, idempotency keys or Audit event mappings.

It is a proposal for the Organization-owned Migration 0018 History writer and the separately owned Organization source Outbox. It does not amend Migration 0018, register AuditSecurity event types, reserve an Outbox migration, authorize SQL/DDL or enable delivery.

The First-Run Product and Organization contracts remain controlling for the business resources and Owner assignment policy.

## 2. Source-backed constraints

The current repository establishes:

- `OrganizationHistoryRecord` is immutable and requires EventId, actor, optional subject/approver, approval mode, resource, lowercase dot-separated operation code, non-empty reason, UTC occurred/effective timestamps, positive aggregate version, non-empty idempotency key, CorrelationId and at least one typed HistoryChange.
- History field codes are a closed enum; the Writer must not persist arbitrary fields or JSON snapshots.
- `ProductOwnerDirect` is permitted only for AccountBranchAssignment and AccountWarehouseAssignment history records; it requires a subject Account reference and no second approver.
- The Migration 0018 PostgreSQL writer appends header and typed before/after fields in the caller's existing transaction. Exact same-resource/idempotency replay is accepted only when the complete canonical record matches; changed payload is a conflict.
- Migration 0018 append-only History remains the source-owned domain evidence. It is not the canonical AuditSecurity shared ledger.
- The published AuditSecurity `AuditEventSubmission` carries a source EventId, SourceEventId, stream, actor/subject references, source module, correlation/causation, outcome and canonical Metadata. The generic source Outbox currently rejects all non-empty Metadata until an event-type allow-list is accepted.
- First-run command identity is the trusted InstallationId + SetupOperationId; the canonical command fingerprint binds Shop name, fixed SHOP/MAIN/DEFAULT constants, BOOTSTRAP_ONLY mode, PRODUCT_OWNER_DIRECT assignment mode and verified Owner AccountId.

## 3. Candidate initial History facts

The recommended fact granularity is one immutable History record per created Organization-owned resource/assignment. This provides a direct resource timeline for each item and makes failure/replay evidence independently inspectable. Organization must accept or revise this granularity before Writer implementation.

| # | Resource kind | Candidate operation code | Required typed after-values | Approval mode |
|---:|---|---|---|---|
| 1 | Organization | `organization.first_run.root.created` | StatusCode = ACTIVE | NotRequired |
| 2 | OrganizationUnit | `organization.first_run.shop_unit.created` | BusinessCode = SHOP; Name = normalized Shop name; StatusCode = ACTIVE | NotRequired |
| 3 | Branch | `organization.first_run.main_branch.created` | BusinessCode = MAIN; Name = «شعبه اصلی»; StatusCode = numeric code 1 | NotRequired |
| 4 | Warehouse | `organization.first_run.default_warehouse.created` | BusinessCode = DEFAULT; Name = «انبار پیش‌فرض»; BranchId = MAIN BranchId; StatusCode = numeric code 1 | NotRequired |
| 5 | AccountBranchAssignment | `organization.first_run.owner_branch_assignment.created` | AccountReference = verified Owner; BranchId = MAIN BranchId; AssignmentStatus = numeric code 1 | ProductOwnerDirect |
| 6 | AccountWarehouseAssignment | `organization.first_run.owner_warehouse_assignment.created` | AccountReference = verified Owner; WarehouseId = DEFAULT WarehouseId; AssignmentStatus = numeric code 1 | ProductOwnerDirect |

### 3.1 Status serialization

Organization and OrganizationUnit expose string status value objects; their accepted first-run code is the literal `ACTIVE`.

Branch/Warehouse use the existing enum `OrganizationResourceStatus` whose explicit values are Active=1, Inactive=2, Archived=3. AssignmentStatus uses Active=1, Revoked=2. The candidate History string representation for these enum values is invariant-culture decimal (for example `1`), not localized text or the enum member name. Organization must explicitly accept this serialization before persistence.

### 3.2 Actor, subject and approver

- The Actor AccountId for each first-run History record is the verified Owner AccountId obtained through the local #186 proof and transaction-scoped #185 binding. It is never received from the Wizard payload.
- Organization root, SHOP Unit, MAIN Branch and DEFAULT Warehouse records use `NotRequired`; their Subject and Approver are null unless Organization accepts another exact semantic.
- The Branch assignment record uses Subject = verified Owner AccountId and ApprovalMode = ProductOwnerDirect; Approver is null.
- The Warehouse assignment record uses Subject = the same verified Owner AccountId and ApprovalMode = ProductOwnerDirect; Approver is null.
- Actor may equal Subject only for these two bounded ProductOwnerDirect assignment events. This does not create an IdentityAccess role or permission grant.

### 3.3 Reason values

The History domain requires a non-empty reason. Candidate stable, non-PII reasons are:

- Resource creation: `Initial Organization resources created by the attended first-run setup operation.`
- Owner assignment: `Initial Owner resource assignment approved by the Product Owner first-run policy.`

These are source-history explanations, not free-form client input. Organization must accept exact wording or replace it with approved constants. Passwords, recovery data, tokens, secrets, email addresses and unnecessary personal data are prohibited.

### 3.4 Time and aggregate version

Candidate rule:
- Generate one server UTC operation timestamp after authorization succeeds and before the first insert.
- Use that same UTC instant for OccurredAtUtc and EffectiveAtUtc on each initial History record.
- Each newly created aggregate/resource starts at aggregate version 1.
- EventIds and resource IDs are server-generated UUIDv7.
- No client-supplied time, version, actor or identifier is accepted.

Organization must confirm that each aggregate's persisted row_version begins at 1 and that Migration 0018 History constraints accept the proposed one-record initial version for each resource.

## 4. Idempotency and correlation mapping

The command-level stable key already defined by the First-Run Application contract is:

`setup.organization.created.v2:{InstallationId:D}:{SetupOperationId:D}`

Candidate per-resource History idempotency key:

`{CommandIdempotencyKey}:history:{ResourceKind-invariant-decimal}:{ResourceId:D}`

This yields a distinct resource-scoped key for each of the six records, remains stable for exact command replay and uses the existing Migration 0018 uniqueness boundary (resource kind + resource ID + idempotency key).

Candidate CorrelationId is the trusted SetupOperationId. It is a correlation reference only, never authentication or authorization evidence. The OwnerBound receipt ID and local proof ID remain security evidence and are not serialized into free-form History values.

The exact command/history key derivation and CorrelationId mapping require Organization + Platform acceptance before implementation.

## 5. Candidate AuditSecurity event mapping

The recommended model is six fact-level source events, one for each immutable History record. This mirrors the source History timeline and avoids one opaque event concealing which individual resource/assignment fact was created. This granularity is a proposal, not an AuditSecurity registration.

| History fact | Candidate EventTypeCode | SourceEventId candidate |
|---|---|---|
| Organization root created | `organization.first_run.root.created` | Corresponding History EventId |
| SHOP Unit created | `organization.first_run.shop_unit.created` | Corresponding History EventId |
| MAIN Branch created | `organization.first_run.main_branch.created` | Corresponding History EventId |
| DEFAULT Warehouse created | `organization.first_run.default_warehouse.created` | Corresponding History EventId |
| Initial Owner Branch assignment | `organization.first_run.owner_branch_assignment.created` | Corresponding History EventId |
| Initial Owner Warehouse assignment | `organization.first_run.owner_warehouse_assignment.created` | Corresponding History EventId |

These codes are not registered or approved by this proposal. AuditSecurity must explicitly register the exact EventTypeCode, source module, schema version, outcome values, required/optional fields and Metadata policy before any source event can be enqueued or delivered.

### 5.1 Candidate submission mapping

| AuditEventSubmission field | Candidate mapping |
|---|---|
| EventId | Separate server-generated UUIDv7 persisted with the source Outbox row |
| AuditStreamId | Organization-owned stream identity; Platform/AuditSecurity decision required |
| SchemaVersion / CanonicalizationVersion | Exact versions accepted by AuditSecurity v1.0 registry |
| HashAlgorithmCode | SHA-256 |
| EventTypeCode | Exact registered code after AuditSecurity approval |
| OccurredAtUtc | Corresponding History OccurredAtUtc, canonicalized by v1.0 |
| ActorTypeCode / ActorId | Account / verified Owner AccountId |
| SubjectTypeCode / SubjectId | Account / verified Owner AccountId for assignment events; absent for resource-creation events unless a revised contract says otherwise |
| SourceModuleCode | Registered Organization source code |
| SourceEventId | Corresponding immutable Organization History EventId |
| CorrelationId | SetupOperationId |
| CausationId | Null unless Platform/AuditSecurity accepts a precise OwnerBound causation identifier |
| OutcomeCode | Registered success outcome for that exact event type |
| Metadata | Empty until a reviewed event-type allow-list is accepted |
| ContractVersion | Current published AuditSecurity Contracts version |

The submission EventId is deliberately separate from SourceEventId in this proposal. Its generation, storage and deterministic retry behavior must be part of the Outbox physical contract. A retry must reuse the persisted EventId and exact canonical intent; it must not regenerate an EventId.

### 5.2 PRODUCT_OWNER_DIRECT representation

The two Owner assignment History records carry the authoritative PRODUCT_OWNER_DIRECT mode, actor, subject, reason, idempotency key and correlation.

The current AuditEventSubmission has no dedicated approval-mode or reason fields; the current generic Outbox writer rejects non-empty Metadata. The source must not encode PRODUCT_OWNER_DIRECT in OutcomeCode or in undocumented metadata.

Before Outbox implementation, AuditSecurity + Organization + Security must choose and accept one representation:
1. register distinct event types whose semantics explicitly denote the ProductOwnerDirect initial assignment; or
2. publish a versioned per-event Metadata allow-list with a bounded approval-mode code and opaque History reference; or
3. evolve the public AuditEventSubmission contract under a separately reviewed version.

The protected Organization History remains the detailed source of truth for the reason and attribution regardless of the Audit submission mapping.

## 6. Atomicity and ordering

Within the single Organization-owned PostgreSQL transaction, the candidate History/Audit participant order is:

1. All local proofs and BOOTSTRAP_ONLY authorization have succeeded.
2. Insert Organization root, SHOP Unit, MAIN Branch, DEFAULT Warehouse and the two independent Owner assignments.
3. Append the six History records through the existing History writer.
4. Enqueue the six source-local Audit intents and initial delivery states using the accepted Outbox writer on the same connection/transaction.
5. Insert/finalize OrganizationCreated receipt last.
6. Commit once.

No AuditSecurity network request, remote durable ACK wait, delivery retry, worker claim or remote Platform lifecycle write occurs while this transaction or its domain locks are held. If any local participant fails, the whole transaction rolls back.

The source Outbox migration and accepted event types are prerequisites; this proposal does not authorize either. Whether first-run Completed is allowed while central AuditSecurity ACK remains pending is still a separate Product Owner/Security/Platform decision.

## 7. Required tests before the mapping is accepted

- All six History records have the exact proposed resource kinds, typed field changes, operation codes, reason constants and approval modes.
- ProductOwnerDirect is used only for the two assignment records and includes subject, no approver, actor/subject attribution and required reason.
- Initial enum statuses serialize using the accepted invariant representation on Linux and Windows.
- AggregateVersion, OccurredAtUtc, EffectiveAtUtc, CorrelationId and resource-scoped idempotency keys match the same operation.
- Replay of the same History idempotency key and complete canonical payload is a no-op; changed payload conflicts.
- History record failure rolls back every Organization resource and prevents the receipt commit.
- Each source audit event references the corresponding History EventId; outbox replay uses the same persisted EventId/digest.
- No AuditEventSubmission contains non-empty Metadata until an exact event-type allow-list is accepted.
- Unsupported/unregistered EventTypeCode, schema, canonicalization, outcome or source module fails before enqueue.
- All integration evidence uses actual accepted migrations and marker-verified disposable PostgreSQL 18 Linux/Windows targets; synthetic outbox fixtures are not described as an integrated Organization Writer proof.

## 8. Required acceptance

| Boundary | Required decision |
|---|---|
| Organization | Accept six History facts, operation codes, reasons, actor/subject mapping, numeric enum serialization, initial aggregate version and idempotency key derivation |
| AuditSecurity | Register event taxonomy, exact field/outcome schemas and Metadata policy; accept source-event mapping and durable ACK replay semantics |
| Platform | Accept SetupOperationId correlation, AuditStreamId/EventId generation and CausationId semantics |
| Security | Accept PRODUCT_OWNER_DIRECT disclosure and data-minimization policy in canonical audit event |
| Product Owner | Final acceptance of the overall first-run history/audit representation and the pending-ACK lifecycle rule |

The Product Owner remains the sole final project acceptance authority. Module/technical review does not itself grant SQL authorization or production delivery authority.

## 9. Ordered downstream PRs

1. This mapping proposal, with exact codes and serialization marked pending acceptance.
2. A controlled accepted successor after Organization/AuditSecurity/Platform/Security decisions; preserve v0.1 unchanged before creating a successor.
3. Outbox WG-0 slot reservation and SQL authorization, separate from 0019/0020/0029.
4. Organization History + Outbox Writer integration in the single First-Run transaction.
5. Dispatcher/worker integration after endpoint, worker identity, ACL and operational acceptance.
6. Real PostgreSQL 18 Linux/Windows integrated proof of history + Outbox + receipt atomicity and durable ACK recovery.

## 10. Explicit non-authorization

This proposal does not amend Migration 0018, authorize SQL/DDL, register event types, approve non-empty Metadata, reserve an Outbox migration number, provision a worker/LOGIN/role/grant/secret, activate delivery or Host services, or authorize Runtime, G1, production, LAN, release or Go-Live.

**Disposition:** the six initial resource facts can be mapped to the existing Organization History contract, but exact operation codes, reason strings, enum serialization, idempotency derivation and AuditSecurity event taxonomy must be accepted before Writer implementation. Keep source audit delivery disabled and all writes fail-closed until then.

**END — MDG-ORGANIZATION-FIRST-RUN-HISTORY-EVENT-CONTRACT-001 v0.1**
