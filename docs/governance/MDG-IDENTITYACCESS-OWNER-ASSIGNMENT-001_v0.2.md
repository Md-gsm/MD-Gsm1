# IdentityAccess Ownership and Cross-Module Acceptance Assignment

| Field | Value |
|---|---|
| Decision ID | GOV-IDENTITYACCESS-OWNER-001 |
| Version | 0.2 |
| Date | 2026-12-01 |
| Repository | Md-gsm/MD-Gsm1 |
| Status | OWNER-DIRECTED GOVERNANCE ASSIGNMENT — CROSS-MODULE ACCEPTANCE SIGNATORY DESIGNATED |
| Governing authority | GOV-001; explicit Product Owner instruction recorded for PR #92 on 2026-12-01 |
| Supersedes | v0.1 only for the additional cross-module acceptance responsibility; v0.1 remains preserved historical evidence |

## 1. Human participation constraint

The project remains restricted to exactly the two existing GitHub accounts already authorized for this work. This successor adds no person, collaborator, GitHub Team, organization, developer, DBA, Legal/Records authority, or independent reviewer.

The current repository permissions were checked when this decision was recorded:
- `Md-gsm`, account ID `349556089`: repository permission `admin`.
- `mrdeljoe4`: repository permission `write`.

The repository CODEOWNERS file names these same two accounts and states that dedicated WG teams are not provisioned. The assignment below does not change repository permissions or CODEOWNERS.

## 2. Responsibility assignment

| Responsibility | Assigned identity | Authority and limits |
|---|---|---|
| Product Owner / final product authority | `Md-gsm` (GitHub account ID `349556089`) | Final product policy, module-scope decisions, Architecture change control, and final product acceptance, subject to all technical, legal, security, CI, independent-review and release gates. |
| IdentityAccess Module Owner / technical owner | `Md-gsm` (same existing account) | Owns IdentityAccess data, domain boundaries, public contracts, implementation correctness and IdentityAccess acceptance. |
| **Acting Cross-Module Technical Acceptance Respondent / accountable signatory for PR #92** | **`Md-gsm` (same existing account; no additional person)** | Authorized to issue traceable `ACCEPT`, `ACCEPT WITH CONDITIONS`, or `REJECT` decisions for the bounded Organization, Platform and AuditSecurity contracts within PR #92. Must state exact document version/blob, accepted scope, conditions, evidence, and non-authorizations. This is a project-level accountable signatory capacity; it does not transfer module data ownership, appoint separate module owners, or confer production/DBA/Legal authority. |
| Independent Security / Architecture Reviewer | `mrdeljoe4` (already requested on PR #92) | Independently reviews exact-SHA code, architecture, contracts, security controls, tests and acceptance evidence; records formal findings and review outcome. Cannot replace the accountable signatory, accept a module contract on behalf of its owner, or waive Product Owner policy. |

## 3. Scope of the cross-module signatory assignment

The `Md-gsm` account is the accountable human response/signature for the following bounded contract decisions in this repository and PR #92:

1. **Organization:** logical/physical ownership boundary for Organization-owned Employee/Employment/OrganizationUnit, Branch/Warehouse, AccountBranchAssignment/AccountWarehouseAssignment, relationship history, Legal Hold state/evidence and retention-classification/trigger evidence; plus the Organization-to-IdentityAccess authorization and resource-scope contract.
2. **Platform:** the transaction envelope and scoped lock order required for the PR #92 Organization mutation path, including IdentityAccess authorization linearization, approvals, resource aggregates, immutable history and local Outbox.
3. **AuditSecurity:** the canonical source-event/Outbox contract, canonicalization, durable receipt/ACK, at-least-once delivery, retry/quarantine/replay and cross-surface evidence hand-off.

This is an acceptance responsibility, not a claim that the signatory personally implements every module or becomes the canonical data owner. Organization remains the domain owner of Organization data; Platform remains responsible for the accepted transaction protocol; AuditSecurity remains the owner of the canonical cross-module audit ledger.

## 4. Decision authority and boundaries

The acting signatory may accept a bounded contract with conditions when:
- the exact source document/version and evidence are identified;
- the accepted design boundary is explicit;
- conditions are measurable and assigned to later implementation/verification gates;
- all unsafe or unproven behavior remains fail-closed;
- no external legal, regulatory, DBA or independent-review decision is inferred.

The acting signatory may not:
- approve legal classification, jurisdiction, a Legal/Records authority appointment, retention duration, or legal release instrument;
- invent or enable Organization PermissionKeys, role grants, wildcard scope, or SuperAdmin exceptions;
- reserve or invent a Migration number, authorize SQL/DDL authoring/apply, create production DB principals/grants/credentials, or authorize production provisioning;
- treat disposable proof, CI success, local append-only audit, HTTP 2xx, or a proposed lock rank as production acceptance;
- issue IA-G1 runtime activation, global G1, release, merge, or Go-Live authorization merely by accepting a design contract.

## 5. Separation, conflict and review controls

1. Product Owner, IdentityAccess Module Owner and Cross-Module Technical Acceptance Respondent are capacities held by the same existing `Md-gsm` account; they are not separate people or memberships.
2. The independent reviewer remains `mrdeljoe4`. No reviewer substitution or self-review is permitted.
3. Any code or document authored/committed by `Md-gsm` remains subject to exact-SHA review by `mrdeljoe4` before IA-G7/release/merge acceptance.
4. Conditional owner acceptance does not waive implementation evidence, negative security tests, PostgreSQL Linux/Windows evidence, migration custody, Legal/Records authority, CI, or independent review.
5. The assignment does not appoint a separate Platform Technical Owner or create new WG teams; it designates one existing project-owner signatory to make the bounded cross-module acceptance decisions needed by the two-account governance model.

## 6. Immediate execution record

Under this assignment, the signatory records the bounded Organization, Platform and AuditSecurity decisions in:

`docs/governance/MDG-CROSS-MODULE-OWNER-ACCEPTANCE-001_v0.1.md`

The decisions are `ACCEPT WITH CONDITIONS` at design/contract level. Conditions involving source adapters, authoritative resolvers, WG-0 migration reservations, real multi-module transaction proofs, central AuditSecurity delivery and Legal/Records classification remain explicit blockers for their own gates.

## 7. Preserved non-authorizations

This assignment creates no runtime permission, PermissionKey, Role grant, Resource Registry entry, DDL, migration, seed, DB grant, credential, service identity, production API, worker, Legal Hold activation/release authority, G1, merge or Go-Live permission.

`g1Authorized=false`, `runtimeAuthorization=false`, and all `runtimeEligible=false` remain unchanged.

**END — GOV-IDENTITYACCESS-OWNER-001 v0.2**
