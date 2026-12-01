# IdentityAccess Ownership and Project Acceptance Authority

| Field | Value |
|---|---|
| Decision ID | GOV-IDENTITYACCESS-OWNER-001 |
| Version | 0.3 |
| Date | 2026-12-01 |
| Repository | Md-gsm/MD-Gsm1 |
| Status | OWNER-ONLY FINAL ACCEPTANCE; REVIEWER-ONLY INDEPENDENT REVIEW |
| Supersedes | v0.2 only for project acceptance authority and reviewer powers; v0.1/v0.2 remain preserved historical records |

## 1. Binding Owner instruction

From 2026-12-01, the Owner is the only authority permitted to accept or reject any project decision or deliverable. This applies across all modules and workstreams: product policy, architecture, data ownership, public contracts, source implementation, tests, security controls, CI evidence, documentation, module gates, cross-module integration, merge readiness and release readiness.

No module, domain, platform, security, architecture, DBA or other technical role is a separate project acceptance authority. Domain ownership remains with the owning module for data custody and source-of-truth responsibilities; that ownership does not confer an independent human acceptance/sign-off power.

## 2. Sole acceptance authority

| Capacity | Authority |
|---|---|
| Product Owner / project Owner | Sole final authority for project acceptance, rejection, conditional acceptance, scope decisions, supersession and disposition of review findings |
| Module/data owner | Owns canonical facts, source contracts and implementation boundary; supplies evidence and technical position, but does not independently accept project deliverables |
| Independent reviewer | Reviews exact source/document versions, reports defects, risks and recommendations; has no acceptance, rejection, waiver, release, merge or runtime-authorization power |

The current Owner identity is the existing project-owner account `Md-gsm`. This decision appoints no additional person, team or collaborator.

## 3. Reviewer-only boundary

The project retains one independent reviewer: `mrdeljoe4`.

The reviewer may inspect exact commit SHAs, source diffs, documents, tests, CI evidence and security/architecture boundaries, then report findings with severity, affected path/line, reproduction evidence and recommended disposition.

The reviewer may not accept/reject a module, contract, resource, gate or project deliverable; become a substitute Product Owner/data owner/module signatory; waive a project requirement; authorize DDL, migrations, grants, production identities, Runtime, G1, merge or Go-Live; or change a project decision by review status alone.

A GitHub `APPROVED`, `CHANGES_REQUESTED`, comment or unresolved review thread is review evidence only. It does not itself change project acceptance state. The Owner alone decides the disposition of every review finding and records acceptance against an exact version/SHA and evidence set.

## 4. Acceptance record requirements

Every formal Owner acceptance identifies the exact document version/source SHA, accepted scope and owning source modules, evidence actually inspected (including negative/concurrency evidence where applicable), outstanding conditions and blockers, and explicit non-authorizations that remain in force.

CI success, reviewer approval, source existence, a mock, a disposable fixture or a passing unit test is not a substitute for evidence required by the relevant gate. No acceptance is inferred from silence or another person's review.

## 5. Preserved external and technical boundaries

This decision changes who may accept project work. It does not replace an external statutory/legal instrument, regulator, cloud/provider permission or other separately required third-party authorization.

It also does not reserve a Migration or WG-0 slot; authorize SQL/DDL authoring or production apply; create database principals, credentials, grants or worker identities; authorize production APIs/consumers or data migrations; add PermissionKeys, Role grants, Seed data or wildcard scopes; or activate G1, Runtime, release, merge or Go-Live.

Those operations still require their own explicit, change-specific authorization and technical evidence. Sole acceptance authority must not be confused with an operation permission that has not been granted.

## 6. Supersession

This v0.3 supersedes v0.2 only where v0.2 described a bounded cross-module signatory and made independent review a co-equal acceptance condition. From this version onward:
- `Md-gsm` is the sole project acceptance authority for all areas;
- `mrdeljoe4` is the one reviewer and reviewer only;
- no additional acceptance signatory is appointed;
- module data ownership is unchanged;
- the explicit non-authorizations in §5 remain binding.

**END — GOV-IDENTITYACCESS-OWNER-001 v0.3**
