# Organization First-Run Source Outbox — Execution Specification

| Field | Value |
|---|---|
| Document | MDG-ORGANIZATION-OUTBOX-EXECUTION-SPEC-001 |
| Version / date | 0.1 / 2026-12-17 |
| Governing architecture | MDG-ARCH-MASTER-001 v3.0.4 |
| Parent contract | MDG-ORGANIZATION-AUDIT-EVENT-OUTBOX-CONTRACT-001 v0.4 |
| Source-neutral contract | MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001 v1.0 |
| Implementation branch | feature/organization-outbox-wg0-implementation-20261217 |
| Status | IMPLEMENTATION IN PR #248 — MIGRATION 0030 + LINUX/WINDOWS POSTGRESQL PROOFS ADDED |
| WG-0 | 0030 assigned in PR #248; Registry update included in this PR |
| Migration number / path | 0030 / `database/migrations/0030_organization_audit_outbox.sql` |
| SQL / DDL / EF physical mapping | SQL/DDL implemented in this PR; disposable proof pending exact-head CI |
| Runtime delivery / worker / G1 | Worker/remote delivery remains disabled; local source write is composed with Organization persistence |

## 1. Purpose

This specification defines the executable source-side behavior required to add Organization-owned AuditIntent/Outbox to the existing First-Run Organization transaction. It supplements, and does not silently amend, the v0.4 proposal. It is intentionally implementation-specific: method boundaries, call order, invariants, failure behavior, test evidence and activation gates are normative for this implementation proposal.

The implementation must not claim a complete Organization transaction until source intents and initial delivery rows participate in the same PostgreSQL transaction as Organization facts, Migration 0018 History facts and the immutable OrganizationCreated receipt.

## 2. Exact transaction order

The only allowed First-Run Organization write order is:

1. Acquire the existing installation-scoped serialization lock.
2. Reconcile the authoritative OrganizationCreated receipt; exact replay remains read-only.
3. Validate and consume the one-use local continuation proof.
4. Evaluate and consume IdentityAccess BOOTSTRAP_ONLY authorization on the exact caller-owned PostgreSQL transaction.
5. Insert Organization root and SHOP unit.
6. Insert MAIN Branch and DEFAULT Warehouse.
7. Insert the two distinct Product Owner assignment facts.
8. Append exactly six immutable Migration 0018 History records.
9. Enqueue exactly six source-local AuditEventSubmission intents and their six initial delivery rows through IAuditEventOutboxWriter, using the same open NpgsqlConnection and NpgsqlTransaction.
10. Insert OrganizationCreated receipt as the final SQL write.
11. Commit once.

No second connection, transaction, commit, savepoint-based partial success, remote request, worker claim, ACK wait or delivery retry is permitted inside this transaction. Any exception before commit aborts all Organization facts, History, source intents, delivery rows and receipt together. Unknown commit outcome is reconciled only through the immutable OrganizationCreated receipt; the command is never blindly re-executed.

## 3. Source code contract implemented in this branch

### 3.1 Application boundary

IOrganizationFirstRunAuditOutbox is an Organization Application port. It accepts the exact DbConnection and DbTransaction already owned by the Organization UnitOfWork, plus the six authoritative OrganizationHistoryRecord objects. It does not expose AuditSecurity persistence types to Organization Domain or Application and does not own transaction lifecycle.

The PostgreSQL Organization command invokes this port immediately after all six History appends and immediately before the final OrganizationCreated receipt insert.

### 3.2 Shared Infrastructure bridge

OrganizationFirstRunAuditOutbox maps the six History operation codes to AuditEventSubmission values and delegates each to the published IAuditEventOutboxWriter. The bridge validates the exact six-fact set, unique History EventIds and idempotency keys, one server-verified Owner actor and SetupOperation correlation, the exact open caller connection/transaction and a non-empty configured AuditStreamId. It requires six explicit per-operation registration objects. Each object carries the exact candidate EventTypeCode, accepted schema and canonicalization versions, the exact registered success OutcomeCode for that EventType and an explicit nullable CausationId decision. SourceModuleCode is supplied as the exact fixed Organization source code accepted by AuditSecurity; this implementation selects no literal before that registration. The EventTypeCode must match the six-fact mapping in §4 exactly; no arbitrary operation-to-event remapping is accepted. A blank source module/outcome, non-positive versions, missing registrations and extra registrations fail before the first Writer call.

The six EventTypeCodes remain NOT REGISTERED in the governing v0.4 proposal. The registration object is a composition input that may be supplied only after the external registration/acceptance decisions are completed; it is not evidence that the current registry already contains those codes. The live composition remains fail-closed and does not register the concrete bridge.

The bridge emits no free-form Metadata. The canonicalizer remains the published AuditSecurity Contracts v1 implementation. SourceModuleCode is the exact registered Organization source code supplied by the accepted composition; OutcomeCode is the exact registered success code for the corresponding EventType. Neither literal is guessed or defaulted by this mapper before AuditSecurity registration. SourceEventId is the exact immutable History EventId; CorrelationId is the trusted SetupOperationId already stored in that History fact; Actor and Subject are copied from the server-verified History attribution. CausationId is taken only from the explicit per-operation registration decision; null is not silently selected by the bridge. The bridge does not derive a stream identity, EventTypeCode or OutcomeCode from user input.

EventId is generated server-side as UUIDv7 for each intent, still subject to the Platform/AuditSecurity identity decision. Exact first-run retries do not regenerate or enqueue events because the OrganizationCreated receipt is reconciled before the write path. An unknown commit is resolved by the same receipt, not by resubmitting a new set of EventIds.

### 3.3 Fail-closed activation

The default persistence composition registers UnavailableOrganizationFirstRunAuditOutbox. Therefore a composition that has not received the required event registration, stream identity, physical schema and custody approvals cannot silently skip Outbox work or report Organization creation as successful.

The concrete bridge exists as source code but is not registered for live use. Unit tests cover the six-fact shape, exact candidate EventType mapping, mandatory non-empty source-module and per-event outcome registration inputs, attribution, pre-validation, fixed-order emission and immutable ordinal registration snapshot.

Two disposable PostgreSQL integration layers now exercise the code:

1. AuditSecurityPostgresAdapterTests invokes the Organization mapper and the real generic PostgresAuditEventOutboxStore against disposable source tables. It verifies six initial event/delivery rows, exact SourceEventId/EventType/Actor/Subject mapping, empty Metadata, explicit null CausationId, and caller-transaction commit/rollback.
2. FirstRunOrganizationPostgresIntegrationTests invokes the actual PostgresFirstRunOrganizationBootstrapService with the concrete Organization mapper and the real PostgresAuditEventOutboxStore. Its test fixture creates only the two source-local Outbox tables in a marker-verified disposable database; it does not add a product Migration. The full bootstrap proof verifies that the six Organization resources, six Migration 0018 History records, six source intents, six PENDING delivery rows and final OrganizationCreated receipt commit together. Separate cases prove concurrent Created/Replayed behavior, later exact retry without duplicate Outbox rows, unknown COMMIT acknowledgement reconciliation without re-enqueue, and failure of the final receipt insert rolling back all Organization/History/Outbox writes.

These proofs exercise the full application transaction in a disposable test database with test-only Outbox DDL. A separate fault-injection case wraps the real PostgreSQL writer, permits the first two source intents to be inserted, and throws on the third call; the First-Run service must return Unavailable and the test verifies that Organization resources, six History records, receipt, Outbox events and delivery rows are all absent after rollback. This is not production-schema migration/custody evidence, does not prove actual EventType registry acceptance or canonical AuditSecurity ACK/delivery, and does not authorize a production slot or apply.

## 4. Six History-to-Audit facts

The implementation maps the six current History operation codes to the exact six EventTypeCode candidates recorded in the parent v0.4 proposal. The candidate codes remain NOT REGISTERED; this table is a fixed mapping guard, not an active registration.

| Organization History operation | Exact candidate EventTypeCode | Approval attribution |
|---|---|---|
| organization.first.run.created | organization.first.run.root.created | NotRequired |
| organization.unit.first.run.created | organization.first.run.shop.unit.created | NotRequired |
| organization.branch.first.run.created | organization.first.run.main.branch.created | NotRequired |
| organization.warehouse.first.run.created | organization.first.run.default.warehouse.created | NotRequired |
| organization.assignment.branch.first.run.created | organization.first.run.product.owner.direct.branch.assignment.created | PRODUCT_OWNER_DIRECT |
| organization.assignment.warehouse.first.run.created | organization.first.run.product.owner.direct.warehouse.assignment.created | PRODUCT_OWNER_DIRECT |

The six-operation order is fixed in source code. The complete History envelope is validated for exact operation/resource/approval semantics, unique EventId and idempotency identities, and shared Owner actor/SetupOperation correlation before the first call to IAuditEventOutboxWriter.

Each submission has empty Metadata. The two assignment facts preserve the Product Owner direct attribution in Organization History and use the exact server-derived Actor/Subject references. No reason text, account display name, shop name, password, credential, token or personal data is copied into Audit Metadata.

## 5. Physical contract candidate for WG-0 review

The physical design remains the two-table source-local layout already specified by AuditSecurity Source Outbox v1.0:

- immutable `organization.audit_outbox_events`: canonical source envelope, canonical intent digest and creation timestamp;
- mutable `organization.audit_outbox_delivery`: delivery state, attempts, next-attempt time, lease expiry/token, worker marker, last failure code, ACK reference and update timestamp.

The exact columns, types, nullability, constraints, indexes, trigger behavior, ownership, grants and worker column-level privileges must be reconciled against the existing generic PostgresAuditEventOutboxStore and accepted by Organization, AuditSecurity, Platform, Security and DBA before WG-0 assigns a migration slot.

The source schema must enforce:
- one immutable event per EventId;
- EventId replay with equal digest is idempotent and creates no second delivery row;
- EventId replay with changed digest is an integrity conflict;
- every event has exactly one initial delivery row;
- delivery state cannot exist without its immutable event;
- source intent cannot be updated/deleted/truncated by source or worker identities;
- worker updates are limited to accepted delivery columns and valid current lease;
- stale/expired lease cannot ACK, retry or quarantine;
- all FK/unique/check constraints are local to Organization's own schema.

No SQL or EF mapping is included in this branch. No Migration number or file path is selected.

## 6. Delivery boundary

This implementation only writes local source intents inside the Organization transaction. It does not register a dispatcher, worker, hosted service, endpoint, API route, worker identity, LOGIN, ACL role, grant, credential or certificate.

After a separately accepted worker is enabled, delivery must be at-least-once. Claim commits before network I/O. The same EventId and exact canonical intent are used for retries. Durable ACK must match EventId, AuditStreamId, ContractVersion, sequence, IntentDigest and EventHash. ACK state changes only under the exact unexpired lease. A transport timeout is an unknown outcome, not proof of rejection.

## 7. Mandatory proof matrix

| Proof | Required assertion |
|---|---|
| Transaction identity | Outbox writer receives the exact open NpgsqlConnection and active NpgsqlTransaction used by the Organization UnitOfWork |
| Mapper/writer atomic commit (disposable) | all six source intents and six initial delivery rows commit with the six fixture source facts in the exact caller transaction |
| Mapper/writer atomic rollback (disposable) | rolling back the caller transaction removes all six source intents, six delivery rows and six fixture source facts |
| Mid-stream Writer failure (disposable end-to-end) | an injected failure on the third Writer call after two real PostgreSQL inserts returns Unavailable and rolls back all Organization resources, six History records, receipt, Outbox intents and delivery rows |
| Full Organization transaction (disposable, proven) | the actual PostgresFirstRunOrganizationBootstrapService, six Organization facts, six Migration 0018 History records, six Outbox intents, six PENDING delivery rows and final OrganizationCreated receipt commit together; an injected final-receipt failure rolls all of them back |
| Concurrent first run and later exact replay | concurrent Created/Replayed requests produce one receipt/resource set/six Outbox intents; later exact retry does not increase event or delivery counts |
| Unknown commit | a lost COMMIT acknowledgement reconciles the committed receipt and does not enqueue a second set |
| Production physical custody (not proven/authorized) | after physical contract acceptance and a separately authorized Migration, production PostgreSQL proof must repeat full atomicity against the accepted Organization source tables and privileges |
| Exact replay | same EventId + same digest retains one event and one delivery row |
| Payload collision | same EventId + changed digest fails and does not mutate the original intent |
| Missing delivery | existing event without delivery state fails closed |
| Registration gate | missing/incomplete accepted registration objects, a candidate EventTypeCode mismatch, non-positive schema/canonicalization version, blank registered Organization SourceModuleCode or blank per-event success OutcomeCode blocks before the first Writer call; actual AuditSecurity registry acceptance remains an external gate |
| Stream gate | empty or unaccepted AuditStreamId blocks before any Organization receipt can be committed |
| Metadata | non-empty Metadata rejected until exact per-event allow-list acceptance exists |
| Canonicalization | Contract and Domain golden vectors match byte-for-byte; NFC, strict UTF-8 and UTC microsecond rules match |
| Concurrency | two concurrent first-run attempts produce one resource set, six History facts, six source intents and six delivery rows |
| Unknown commit | a lost COMMIT acknowledgement reconciles the original receipt and does not enqueue a second set; the disposable end-to-end proof verifies no second Outbox set |
| Lease / ACK | worker cannot ACK after lease expiry or with mismatched stream, version, digest or hash |
| ACL | effective PostgreSQL 18 privileges prove source append-only and worker delivery-column-only access |
| Platform parity | disposable PostgreSQL 18 proof passes on Linux and Windows |

All PostgreSQL proofs must create and use marker-verified disposable databases. No persistent/customer database is permitted.

## 8. Required decisions before physical reservation or live activation

1. Organization accepts the exact six History-to-Audit fact mapping and same-transaction writer boundary.
2. AuditSecurity registers the six exact EventTypeCodes, source module, schema version, outcome values, metadata policy and durable ACK semantics.
3. Platform and AuditSecurity accept AuditStreamId ownership/generation, EventId replay semantics and the CausationId decision (or explicitly accept its absence for these facts).
4. Security/DBA accept table custody, immutable-intent enforcement, worker effective privileges, retention and Legal Hold interaction.
5. Architecture accepts the dependency/composition direction for the shared Infrastructure bridge.
6. Product Owner decides whether pending canonical AuditSecurity ACK blocks overall Wizard Completed. Local source commit is not central ledger acceptance.
7. WG-0 independently checks the current canonical Migration Sequence Registry and all concurrent reservations, then assigns one unique Organization-owned slot. This specification does not propose a number.
8. A separate explicit Product Owner authorization is required before SQL authoring. A later separate gate is required before any persistent database apply.

## 9. Explicit prohibitions

Until the above decisions are accepted, do not:
- replace the fail-closed registration with the concrete bridge in production composition;
- add a source Outbox migration or SQL/DDL/EF mapping;
- alter Migrations 0018, 0019, 0020 or 0029;
- register the six candidate event types as if approved;
- provision a worker LOGIN, ACL role, grant, secret, credential or certificate;
- register a worker, dispatcher, API endpoint or Host service;
- claim the First-Run Organization transaction is complete or allow Wizard Completed based only on the OrganizationCreated receipt;
- enable Runtime, G1, LAN, production apply, release or Go-Live.

**END — MDG-ORGANIZATION-OUTBOX-EXECUTION-SPEC-001 v0.1**


## Implementation update — 2026-12-17

Migration 0030 now owns `organization.audit_outbox_events` and `organization.audit_outbox_delivery`. First-Run integration tests use the application-owned Migration 0030 on PostgreSQL 18; the former synthetic Outbox table fixture has been removed. The stable AuditStreamId is resolved from the Organization root History fact. Worker identity, grants, remote dispatch and canonical ACK integration are not activated in this implementation.
