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

## Deliberate Stage 2 sequencing
Application contracts (step 2), code canonicalization (step 3), append-only history/audit (step 4), Legal Hold (step 5), retention (step 6), approval (step 7), concurrency (step 8), idempotency (step 9), global lock ordering (step 10), UUIDv7 generation (step 11), persistence and DB uniqueness (step 12 onward) remain later steps. No SQL, migration, API route, permission key, role grant, production identity, or G1 activation is introduced.
