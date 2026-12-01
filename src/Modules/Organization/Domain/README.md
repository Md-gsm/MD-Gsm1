# Organization Domain — Stage 2, Step 1

Core domain model only: OrganizationUnit grouping (no parent-tree rule is assumed); Employee/Employment with optional opaque Party link; Branch/Warehouse; Warehouse → Section → Shelf → Bin StorageLocation; explicit AccountBranchAssignment and AccountWarehouseAssignment; typed identifiers and opaque Account/Party references.

Organization owns its masters and assignment facts. Persons owns Party identity/contact data; IdentityAccess owns accounts, credentials, sessions, roles and permission grants; Inventory owns stock, movements, reservations, custody and valuation. Employment does not grant access. Branch assignment does not imply Warehouse assignment. Warehouse assignments remain bound to WarehouseId through permitted Branch reassignment.

This step intentionally excludes Application contracts (step 2), code canonicalization (step 3), append-only history/audit (step 4), Legal Hold (step 5), retention enforcement (step 6), approval (step 7), concurrency/version linearization (step 8), idempotency (step 9), global lock ordering (step 10), and ID generation/UUIDv7 (step 11). No SQL, migration, API route, permission key, role grant, production identity, or G1 activation is introduced. ID value types validate non-empty UUIDs but do not generate them pending Platform policy in step 11.
