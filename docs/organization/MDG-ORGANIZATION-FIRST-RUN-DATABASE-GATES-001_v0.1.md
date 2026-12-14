# First-Run Database Delivery — Five-Gate Control Plan v0.1

| Field | Value |
|---|---|
| Document ID | MDG-ORGANIZATION-FIRST-RUN-DATABASE-GATES-001 |
| Version / Date | 0.1 / 2026-12-15 |
| Repository baseline | Md-gsm/MD-Gsm1, main `1b87727514e2b246bbffc18e6004ab6418fff580` |
| Tracking | Issue #164; implementation plan PR #209 |
| Related preparation PRs | #208, #210, #211, #212; migration custody #203 |
| Scope | Durable persistence required by the six-input First-Run Wizard, including Organization's initial resources |
| Status | CONTROL PLAN — GATES 1–5 OPEN; IMPLEMENTATION AND FINAL ACCEPTANCE NOT COMPLETE |
| SQL / DDL | NOT AUTHORIZED BY THIS DOCUMENT |
| Production apply / Runtime / G1 / Go-Live | NOT AUTHORIZED |

## 1. Purpose and governing rule

This document defines one auditable route from Wizard input capture to a fully persisted first-run state. It is the control plan for the current First-Run database work; it does not create another database per module or fiscal year.

The product uses one central PostgreSQL database with logical schema and data-ownership boundaries. PostgreSQL instance/database provisioning is distinct from the first-run business schema: the existing `database/provisioning/0000`–`0003` scripts are not modified by this plan.

**No gate is passed by a reservation, a Draft PR, a green build alone, or an informal statement.** Each gate requires the listed evidence on the exact source SHA. Gates are sequential and fail closed. A later gate cannot compensate for a missing earlier gate.

A migration reservation establishes number/path custody only. It never grants permission to author SQL. SQL authoring requires a separate explicit Product Owner authorization identifying the exact migration, object scope and PR/head.

## 2. First-run data that must be durable

The Wizard has exactly six user inputs. Each value is persisted by its canonical owner; the Organization schema must not become a catch-all for data owned elsewhere.

| Wizard input | Canonical owner | Required persistence boundary |
|---|---|---|
| Owner username | IdentityAccess | Owner account record and uniqueness rules |
| Owner password | IdentityAccess | Approved password verifier/hash only; never raw password |
| Recovery email | IdentityAccess | Owner recovery contact under the approved recovery/privacy contract |
| Owner display name | IdentityAccess / owner profile contract | Canonical owner profile record |
| Shop name | Organization | `OrganizationUnit` with code `SHOP` |
| Persian fiscal year | Accounting | Canonical fiscal-period record and accepted year/calendar representation |

The Organization first-run command creates exactly: one ACTIVE Organization root; one ACTIVE SHOP unit named from Shop name; one ACTIVE MAIN Branch; one ACTIVE DEFAULT Warehouse under MAIN; one active Owner-to-Branch assignment; and one separate active Owner-to-Warehouse assignment.

It does not create Employee, Employment, StorageLocation, Section, Shelf, Bin, invoice, financial voucher, balance, stock quantity or stock movement. Branch access never implies Warehouse access.

All IDs, timestamps, status values, operation IDs, assignment IDs and receipt contents are server-generated or derived from trusted owner-side results. Client-supplied owner IDs, resource IDs, permission decisions, statuses or receipt fields are rejected. Passwords, password hashes, recovery secrets, tokens and connection strings must not enter Organization history, Audit events, receipt fingerprints, diagnostics or logs.

## 3. Five mandatory gates

### Gate 1 — Product inputs, data ownership and write contracts

**Question:** Is every Wizard input mapped to exactly one canonical owner and a concrete, versioned write contract?

Required evidence:
- the accepted six-input Wizard contract and field-level validation;
- IdentityAccess acceptance for username, password verifier, recovery email and display-name persistence;
- Organization acceptance for Shop name and the exact six initial Organization facts;
- Accounting acceptance for Persian fiscal-year persistence and its canonical period semantics;
- owner-generated IDs and durable result/receipt contracts for each owner write;
- no duplicated source of truth and no raw credential persistence.

**Pass condition:** each of the six fields has an owner, schema/table contract, command/port, validation rule, idempotency key and durable success evidence. Missing Accounting or IdentityAccess persistence details keep this gate OPEN.

### Gate 2 — Accepted physical schema and integrity

**Question:** Does the physical PostgreSQL design enforce the domain invariants itself?

Required evidence:
- Organization Migration 0018 remains the existing append-only History / Legal Hold / Retention boundary; it is not replaced or duplicated.
- 0019 has only Branch, Warehouse and the two independent Owner-assignment tables plus their accepted local constraints/indexes.
- 0020 has only Organization core resources and its accepted database-level singleton/relationship constraints.
- 0029 has only the immutable OrganizationCreated receipt and accepted installation/root/resource tuple integrity.
- the Organization source-local Outbox has its own separately accepted physical design and separately owned migration slot; it is not added to 0018, 0019, 0020 or 0029 and is not confused with AuditSecurity's central ledger or durable ACK.
- IdentityAccess and Accounting physical persistence remains owned by those modules; no private cross-schema writes or foreign keys are invented.

The database must enforce uniqueness, restrictive relationships, lifecycle/no-physical-delete rules, root singleton, installation-wide receipt uniqueness and all receipt-to-resource/assignment bindings required by the accepted contract. Application pre-checks alone are insufficient.

**Pass condition:** every owner and DBA/Platform/Security reviewer accepts the exact physical contract, object ownership, constraints, indexes, trigger behavior and cross-schema reference strategy. Any unresolved physical decision keeps this gate OPEN.

### Gate 3 — Migration custody and explicit SQL authorization

**Question:** Is every migration number, path, owner, dependency and exact DDL scope validly controlled?

Required evidence:
- WG-0 has recorded each migration in `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` with unique number, exact path, owning module, bounded object scope, dependencies and linked PR/Issue.
- the relevant reservation/custody change is canonical on `main`; a proposal or unmerged reservation PR is not treated as canonical;
- the physical design has passed Gate 2;
- the Product Owner has separately authorized SQL authoring for the exact migration(s), DDL object scope and PR/head;
- the Migration PR updates the registry and `SHA256SUMS.txt`, and never rewrites an applied migration.

Current registry entries for 0019, 0020 and 0029 say `RESERVED — SQL NOT AUTHORIZED`; the 0029 custody evidence is tracked in PR #203 and its canonical merge state must be rechecked before implementation. The source-owned Outbox has no assigned migration number in this plan. No number may be guessed or borrowed from another owner's reservation.

**Pass condition:** both canonical custody and explicit SQL authorization are evidenced for each migration. A reservation, this control-plan PR, or a request to “build the database” is not a substitute for the exact SQL authorization.

### Gate 4 — Owner-owned migrations and real persistence implementation

**Question:** Does the application actually save all six Wizard inputs and the required Organization facts through their canonical owners?

Implementation requirements:
- each owner implements its own migration, persistence adapter and write command; no module writes another module's private tables;
- IdentityAccess stores the initial owner account, password verifier, recovery contact and display name using its accepted contracts;
- Organization uses one caller-owned PostgreSQL connection/transaction for root, SHOP unit, MAIN Branch, DEFAULT Warehouse, both separate Owner assignments, accepted 0018 History, the separately accepted local Outbox intent/delivery row and immutable 0029 receipt inserted last;
- the IdentityAccess BOOTSTRAP_ONLY evaluator and transaction-bound capability are consumed on the exact same Organization connection/transaction before Organization inserts;
- Accounting stores the selected Persian fiscal year through its own canonical fiscal-period command;
- the First-Run coordinator advances only from durable owner-side results/receipts. It must not report `Completed` when any required owner write is missing, uncertain or unreconciled.

The Organization command is atomic within its accepted owner boundary. This plan does not assume a distributed transaction across IdentityAccess, Organization, Accounting and Platform. Cross-owner orchestration/recovery must use accepted durable receipts and idempotent reconciliation. No remote AuditSecurity API call or ACK wait may occur while Organization database locks are held. The policy for allowing Wizard `Completed` while a remote AuditSecurity ACK is pending must be explicitly accepted before that state transition is enabled.

**Pass condition:** real persistence exists for every input and automatic resource, writes survive reconnect/restart, exact replay returns original IDs, payload mismatch conflicts, incomplete/corrupt state fails closed, and no completion can be inferred from UI state alone.

### Gate 5 — PostgreSQL proof, independent review and Product Owner acceptance

**Question:** Has the exact implementation been proven against real PostgreSQL 18 behavior and accepted?

Required evidence on the exact final SHA:
- fresh database: ordered migrations apply successfully and a second run is a no-op with checksum/history verification;
- upgrade path from the supported prior schema, with no applied migration rewrite;
- PostgreSQL 18 disposable proof on Linux and Windows;
- positive and negative catalog/ACL checks, `session_user` / `current_user`, schema ownership and least-privilege enforcement;
- atomic commit/rollback for each owner transaction; concurrency/race and duplicate submission; idempotency and payload-mismatch conflict;
- process/service restart, connection loss and unknown-COMMIT acknowledgement recovery through durable receipts;
- Organization root/Branch/Warehouse/assignment/History/Outbox/receipt tuple integrity and immutable-row rejection;
- all six Wizard inputs are present after a fresh install and after restart; raw password and recovery secrets are absent from logs, audit, history and receipts;
- backup/restore and post-restore reconciliation, including InstallationId mismatch behavior;
- exact source/migration SHA, test run identifiers, DB version/identity, SQLSTATE and redacted durable-row/catalog evidence;
- complete CI, independent WG-QA review of the exact latest SHA, owner-module acceptances and separate Product Owner acceptance.

**Pass condition:** no critical/high findings or unresolved required gate; all required tests are green on the latest SHA; Product Owner explicitly accepts the delivered scope. Disposable verification does not authorize production apply, Runtime, G1, release or Go-Live; those remain separate decisions.

## 4. Current gate disposition (verified 2026-12-15)

| Gate | State | Current evidence / blocker |
|---|---|---|
| 1 — Owner contracts | OPEN | Six-input Wizard and Organization bootstrap shape exist; complete durable-write contracts and receipts for IdentityAccess and Accounting are not proven end-to-end. |
| 2 — Physical schema | BLOCKED | 0018 exists. 0019/0020/0029 physical proposals are under review; Outbox physical acceptance and its separate slot remain open. |
| 3 — Custody + SQL authorization | BLOCKED | 0019/0020/0029 remain SQL-not-authorized; 0029 custody PR #203 must be rechecked for canonical status; no Outbox migration slot or exact SQL authorization is established. |
| 4 — Real persistence | BLOCKED | #208 only registers the evaluator. It is not the First-Run Writer. The Organization first-run Writer/receipt reader and end-to-end IdentityAccess/Accounting persistence are not yet proven. |
| 5 — Integrated acceptance | BLOCKED | Existing PostgreSQL engine/adapter proofs are not an integrated First-Run proof for all six inputs and the actual Writer. Exact-SHA independent and Product Owner acceptance remain required. |

The five states are evidence snapshots, not permanent approvals. Recheck all referenced PRs, reservation records and exact SHAs before changing any gate state.

## 5. Delivery method — one control route, owner-scoped implementation PRs

Keep PR #209 as the single control/sequence PR for this first-run database work. Do not create a second umbrella PR that duplicates its purpose. The five gates are release conditions, not five parallel migration PRs.

Actual implementation remains split by canonical owner and dependency:
1. complete Gate 1 owner contracts and Gate 2 physical acceptance;
2. complete Gate 3 WG-0 custody and exact SQL authorization;
3. implement each owner migration in its own bounded PR (0019, 0020, 0029 and a separately reserved Outbox migration; IdentityAccess/Accounting only where their accepted schemas require changes);
4. implement owner persistence and First-Run coordination in bounded PRs after their migrations/Contracts are accepted;
5. complete Gate 5 integration proof and exact-SHA review/acceptance.

PRs #208–#212 are preparation/review records, not evidence that these gates have passed. Their open Draft status must be checked before implementation continues. PR #203 is the current 0029 custody evidence; do not assume it has merged.

## 6. Explicit exclusions

This plan adds no SQL/DDL, EF mapping, migration file, migration reservation, registry change, grant, role, LOGIN, credential, API route, Host activation, worker, Runtime, G1, production apply, release or Go-Live permission.

It does not create a PostgreSQL database per fiscal year, per module or per Wizard run. It does not write IdentityAccess or Accounting data from Organization. It does not treat the form's client-side state as durable persistence.

**END — First-Run Database Delivery Five-Gate Control Plan v0.1**
