# Organization Owner Access Scope — Work Package B v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #227  
**Data owner:** Organization  
**Consumers:** API Host / IdentityAccess authorization composition / Desktop projection  
**Status:** PREPARED — canonical persistence, public contract and reader implementation remain outstanding

## Objective

Provide an authoritative, read-only Organization-owned way to validate Branch and Warehouse scope references for the currently authenticated AccountId. There are two paths: the immutable IdentityAccess Product Owner authority yields installation-wide application scope; ordinary accounts require the exact IdentityAccess permission/scope grant and active Organization assignment. Neither path is a substitute for a live authenticated session.

## Ownership and dependency boundary

Organization owns canonical Branch and OrganizationUnit records, Warehouse master records and their Branch relationship, current account-to-Branch/account-to-Warehouse assignment facts, and their lifecycle/history.

IdentityAccess owns the authenticated AccountId, immutable Product Owner binding/full-application authority, roles, exact permission grants and per-permission scope grants. The API Host composes these decisions using public contracts. Organization must consume a typed, server-resolved Owner capability from IdentityAccess; no caller-supplied boolean or role name is sufficient. Neither IdentityAccess nor Desktop may query Organization private tables, and Organization does not read or write IdentityAccess private tables.

The current first-run persistence and receipt chain #209–#216 remains Draft. PR #214 proposes the Organization first-run receipt contract; PRs #211–#212 define parts of the physical/history boundary. They are prerequisites, not proof that source tables, migrations or readers have been implemented or accepted.

## Required public Organization contract

Publish an Organization-owned, versioned Contracts API that can validate an exact scope reference for a trusted server-resolved principal. A candidate shape is:
- input: either (a) a typed IdentityAccess `BoundOwnerFullAccess` decision tied to the current principal and InstallationId, or (b) server-derived AccountId plus one exact ordinary-user IdentityAccess scope grant (kind and opaque resource identifier);
- output: `InstallationWideOwnerScope` for a verified bound Owner, or `Resolved`, `Denied` or `Unavailable` for an ordinary user's exact resource/assignment check, with canonical resource type/identifier and non-secret relation needed by the caller;
- no client-provided AccountId, owner flag, assignment status, branch/warehouse name or resource ownership proof;
- no public ability to create, mutate, transfer or revoke assignments through this read-only contract.

The host obtains AccountId only from the active IdentityAccess request principal. For the bound Owner it passes the non-forgeable/typed `BoundOwnerFullAccess` result and installation identity; Organization validates resource identity, active state and InstallationId containment without depending on mutable assignment rows. For ordinary accounts the host passes only the exact IdentityAccess per-permission scope and Organization validates the exact current account assignment. Do not design a generic cross-module query over Organization persistence entities.

The precise interface, DTO names and contract version must follow the existing Organization Contracts convention and be reviewed by the Organization owner and consumer. Do not make a new Organization implementation depend on IdentityAccess Domain/Application/Infrastructure; only neutral primitives or the agreed public contract may cross the boundary.

## Initial installation and Product Owner evidence

For the accepted single-branch first-run shape, the initial owner-owned resources are exactly:
- one active system Branch for the shop;
- one default logical Warehouse belonging to that Branch;
- an active Owner assignment to that exact Branch;
- an active Owner assignment to that exact Warehouse.

The reader must resolve current facts from Organization's authoritative source and reconcile the initial receipt/resource IDs for the same InstallationId + SetupOperationId where that is part of first-run readiness. Initial Owner assignment records remain mandatory first-run evidence and must be protected from later-user mutation, but they are not the authority source for ongoing Owner access: the immutable IdentityAccess binding grants the Owner installation-wide scope. Do not infer Owner authority from the existence of a Branch/Warehouse, the setup JSON projection or a role label.

For subsequent ordinary requests, current Organization assignment lifecycle is authoritative for non-owner users. A historical initial assignment receipt is not a substitute for checking whether that assignment is still active. The Owner's immutable installation-wide access is not revoked by a later user removing/changing assignment rows; Owner initial assignment evidence itself is protected from ordinary mutation. The Owner can change assignments belonging to later users through the supported, separately audited Organization commands.

This work package creates no other Branch, Warehouse, Organization, owner assignment or scope record, and does not alter the accepted one-Branch/one-default-Warehouse setup contract.

## Scope-validation rules

1. **Bound Owner:** after validating the exact typed `BoundOwnerFullAccess` capability and InstallationId, return installation-wide scope over all active Organization resources belonging to that installation. This result cannot be narrowed by a mutable assignment row or later-user action.
2. **Ordinary Branch scope:** the Branch must exist, belong to the correct Organization context, be active, and have a current assignment to the exact AccountId.
3. **Ordinary Warehouse scope:** the Warehouse must exist and be active; its canonical Branch relationship must be valid; the AccountId must have an active assignment to that exact Warehouse.
4. A Branch assignment alone does not imply access to every Warehouse for ordinary users unless an accepted Organization contract explicitly says so. The initial contract has a distinct Warehouse assignment; validate it independently.
5. An IdentityAccess scope grant of `branch:<id>` or `warehouse:<id>` for an ordinary user is only a request to validate that exact ID. It is not evidence that the resource exists or the user is assigned.
6. Organization never manufactures `all` for ordinary users. The bound Owner's separate `InstallationWideOwnerScope` is derived only from `BoundOwnerFullAccess`, not from a role, grant row or caller request.
7. For ordinary users, inactive, archived, revoked, ambiguous, duplicate, inconsistent or missing assignment evidence returns Denied; for the Owner, invalid/missing installation binding or resource-containment evidence fails closed. Database, resolver, schema or dependency failure returns Unavailable.
8. No cache may outlive assignment revocation or resource deactivation for ordinary users. The next protected operation must use current authoritative state, with transaction/concurrency controls supplied by the owning resource operation where required.
9. No branch or warehouse ID supplied by the Desktop is trusted. The client may select only from server-returned options, and each server request validates again.
10. Branch and Warehouse assignment scopes remain separate and permission-specific for ordinary accounts; do not promote one permission's scope to another permission. The Owner path is the separate immutable installation-wide authority.
11. A permission/assignment result is not an organization-administration capability. Mutating assignments requires its own separate IdentityAccess permission, Organization command contract and audit/concurrency controls.
## Read-only implementation sequence

1. Reconcile PR #209–#216 and obtain the exact accepted Organization physical schema, first-run resource/assignment receipts and migration gate evidence.
2. Publish the Organization-owned scope-validation Contracts surface. Do not make consumers reference internal Organization projects.
3. Implement a read-only reader over the real canonical Branch, Warehouse and assignment stores; use current status/version and authoritative relationships.
4. Add composition in the API Host so caller identity comes only from the validated IdentityAccess session and proposed IDs come only from IdentityAccess permission-scope evaluation.
5. Verify the Organization response is combined with the exact permission key and IdentityAccess scope grant; no standalone Organization Allow may authorize an operation.
6. Add disposable PostgreSQL integration tests against the actual Organization migration/schema. No test-only synthetic table can count as production implementation evidence.

If one of the source entities, relations, assignment tables, first-run receipt reader or public module contract is not yet implemented and accepted, stop at contract compatibility and keep the result Unavailable. Do not invent table names, migration IDs, FK relations or fallback sources.

## Tests

- BoundOwnerFullAccess resolves installation-wide scope for all active Branch/Warehouse resources belonging to the exact InstallationId, without relying on mutable assignment rows.
- A non-owner exact initial active Branch + assigned AccountId resolves successfully.
- A non-owner exact default Warehouse + correct Branch relation + active AccountId assignment resolves successfully.
- Branch assignment without Warehouse assignment does not validate Warehouse access.
- Warehouse belonging to another Branch, another Organization or an inactive Branch is denied.
- Unknown, inactive, archived, duplicate, revoked or ambiguous resource/assignment is denied.
- A different AccountId cannot present or reuse the Owner's typed capability; the server must bind it to the exact current session AccountId and InstallationId.
- A valid BoundOwnerFullAccess decision grants installation-wide resource scope; role name and caller-selected scope have no effect.
- Later-user assignment changes cannot revoke the Owner's access; Owner's own initial assignment evidence cannot be removed through ordinary assignment-management commands.
- The Owner can change/create/revoke assignments for later users through supported audited Organization commands.
- A stale first-run receipt cannot resurrect an assignment revoked after setup.
- A permission grant for a different scope or different permission cannot widen the result.
- Organization database/schema outage, migration mismatch or resolver failure returns Unavailable; no cache or `all` fallback.
- Assignment revocation/deactivation is observed by the next protected API request.
- Read-only scope validation performs no write, history append or assignment mutation.
- Contract tests and PostgreSQL integration tests run on the exact final code head and supported Linux/Windows database matrix.

## Dependencies and blockers

- Parent contract #227 and IdentityAccess access-context/scope-grant work package #228.
- Organization first-run data and receipt gates #209–#216, including the accepted public receipt Contracts #214.
- Actual canonical Organization records, assignment lifecycle and public Contracts must be accepted before runtime.
- This work package is strictly the read-only scope/resource validator. The Owner's write-side Branch/Warehouse assignment commands for later users are planned separately in PR #233; they remain Organization-owned and must not be implemented through IdentityAccess or Desktop persistence.

The current IdentityAccess schema does not yet physically persist per-permission scope grants, and its public permission decision does not return scope values. Therefore ordinary-user resource-scope validation remains unavailable until #228's IdentityAccess scope-grant contract and physical gates are delivered. The separate `BoundOwnerFullAccess` path does not depend on a mutable per-permission scope row; it still requires the live immutable binding resolver and Organization's authoritative same-InstallationId resource-containment checks.

## Strict exclusions

No IdentityAccess private-table access; no caller-supplied authority; no duplicate scope store; no new Branch/Warehouse or assignment; no scope duplication in another module; no SQL/DDL/migration or reservation here; no production seed/grant; no blanket Owner bypass; no G1, Runtime, LAN, production apply, release or Go-Live.

## Product Owner authority decision — 2026-12-15

The bound Owner has full application-wide access within the InstallationId and may administer all later users' Organization assignments. No later account or mutable assignment can remove/reduce Owner authority. Organization must use only a typed IdentityAccess Owner authority decision, validate resource identity and InstallationId containment, and keep owner assignment evidence protected. This decision does not grant cross-installation, Windows, database or infrastructure privileges.

**Preparation-only:** this document does not implement Organization Contracts, persistence, readers or tests.
