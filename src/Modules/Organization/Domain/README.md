# Organization Domain — Stage 2, Step 1

## Organization-owned model
- OrganizationUnit: stable ID, parent hierarchy, UnitCode, UnitName and status code
- Employee: EmployeeId, PublicEmployeeId, optional opaque PartyId and EmployeeProfile
- EmployeeProfile: unique EmployeeNumber, EmployeeStatus, HireDate, EndDate and CreatedAtUtc
- Employment: 1:N Employee history; EmploymentType, dates, optional DepartmentId/PositionId and status
- Branch/Warehouse masters and Warehouse → Section → Shelf → Bin StorageLocation
- Explicit AccountBranchAssignment and AccountWarehouseAssignment

## Ownership and open policy values
Persons owns Party identity/contact data; IdentityAccess owns accounts, credentials, sessions, roles and permissions; Inventory owns stock, movements, reservations, custody and valuation. Employee-to-Party is optional; no UserAccount-to-Employee relation is assumed. Employment and Employee status changes require append-only history in Stage 2 step 4. EmployeeStatus, OrganizationUnitStatus, EmploymentType and EmploymentStatus are code value objects because Workpaper 06 does not define allowed enum members. EmployeeNumber, PublicEmployeeId and UnitCode are unique business identifiers; database enforcement is step 12.

Organization is a single business context; no multi-company/tenant behavior or OrganizationId partition is introduced. Root Organization profile fields/status remain unspecified and are not invented. OrganizationUnit parent-chain cycle detection requires validated ancestor data from Application.

## Deliberate Stage 2 sequencing
Application contracts (step 2), code canonicalization (step 3), append-only history/audit (step 4), Legal Hold (step 5), retention (step 6), approval (step 7), concurrency (step 8), idempotency (step 9), global lock ordering (step 10), UUIDv7 generation (step 11), persistence and DB uniqueness (step 12 onward) remain later steps. No SQL, migration, API route, permission key, role grant, production identity, or G1 activation is introduced.
