# Organization Contracts

Contract version: **1.0** (published first-run OrganizationCreated receipt).

Organization owns the Organization root, OrganizationUnit, Branch, Warehouse, initial resource assignments and the durable OrganizationCreated result. Consumers must reference this Contracts assembly; they must not reference Organization Domain, Application or Infrastructure.

The initial public contract is FirstRunOrganizationReceipt. It is immutable evidence of a committed Organization first-run operation and carries the opaque OrganizationId together with the same InstallationId, SetupOperationId, step/contract version, resource identifiers, verified Owner subject, canonical payload fingerprint and UTC commit timestamp.

The receipt constructor and factory are internal to the trusted Organization.Application assembly. Other modules can consume a receipt obtained from the Organization-owned service/reader, but cannot create or modify one. The matching of a receipt against an Organization command remains in Organization.Application and is not part of this public DTO.

This contract does not create Organization persistence, a PostgreSQL table, a migration, a Foreign Key, a Host endpoint, or an active first-run writer. Migrations 0019, 0020 and candidate 0029 retain their separately governed SQL authorization gates.
