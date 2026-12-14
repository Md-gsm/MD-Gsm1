# Organization Domain — Stage 2, Step 1

## Organization-owned model
- Organization root: stable OrganizationId and status; one root context, not a tenant collection
- OrganizationUnit: OrganizationUnitId, nullable ParentOrganizationUnitId, UnitCode, UnitName and status
- Employee: EmployeeId, PublicEmployeeId, EmployeeNumber (unique), optional opaque PartyId, EmployeeStatus, HireDate, EndDate and CreatedAtUtc through EmployeeProfile
- Employment: 1:N Employee history; EmploymentType, StartDate, EndDate, optional DepartmentId/PositionId and Status
- Branch/Warehouse masters with lifecycle and current Branch relationship
- Warehouse → Section → Shelf → Bin StorageLocation
- Explicit AccountBranchAssignment and AccountWarehouseAssignment

## Ownership and open policy values
Organization owns its employee, employment, organizational-unit, Branch/Warehouse/location masters and assignment facts. Persons owns Party identity/contact data; IdentityAccess owns accounts, credentials, sessions, roles and permission grants; Inventory owns stock, movements, reservations, custody and valuation. Employee-to-Party is optional; no UserAccount-to-Employee relation is assumed. EmployeeNumber, PublicEmployeeId and UnitCode are unique identifiers; persistence enforcement is step 12. PublicEmployeeId UUIDv7 generation is step 11.

Workpaper 06 does not define allowed enum members for EmployeeStatus, OrganizationUnitStatus, EmploymentType or EmploymentStatus; these are code value objects until the accepted value sets are supplied. Status changes must retain history in step 4. Organization is a single business context; no multi-company/tenant behavior is enabled. Organization root has only stable ID/status shape; status codes and any additional profile fields remain unspecified and are not invented.

## Stage 2 steps 3–6 bounded implementation

- **Step 3 — policy normalization:** BusinessCode applies Unicode NFC, outer-whitespace trim, Control/Format and embedded-whitespace rejection, case-sensitive equality, and a UTF-8 byte-order comparer. Permission keys must already be canonical lowercase ASCII; the shape check does not publish or grant keys.
- **Step 4 — change history:** the Application layer defines immutable history records, a field allow-list, actor/subject/approver attribution, effective/occurred times, aggregate version, idempotency and correlation metadata, plus append/read ports. Append requires the caller's local transaction. No durable database adapter or table is created.
- **Step 5 — Legal Hold:** the Domain layer models Clear/Active/Pending/Unknown/Unavailable outcomes and explicit evidence-surface coverage. Branch/Warehouse archive fails closed unless Clear is proven across every required surface under a versioned policy. Placement, release authority, legal operations and production resolver remain open.
- **Step 6 — Retention:** the Domain evaluator implements the owner-approved internal 10-year / 10-year / 2-year baselines and Hold-until-authorized-release rule only when versioned classification/legal evidence and trusted trigger dates are supplied. Organization lifecycle history defaults to Unclassified. Expiry returns ReviewRequired; CanDispose is always false.

## Remaining ordered work and activation boundaries

Approval policy (step 7), concurrency (step 8), idempotency (step 9), accepted global lock ordering (step 10), UUIDv7 generation (step 11), persistence and DB uniqueness (step 12 onward) remain later steps. PostgreSQL uniqueness enforcement and durable history/hold/retention adapters require separately authorized schema contracts, WG-0 reservation and explicit SQL/DDL authorization. No production API route, permission key, role grant, worker, purge endpoint, production identity or G1 activation is introduced by steps 3–6.
