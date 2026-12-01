# Organization Application contracts

This project defines the application boundary for the Organization module without creating a production consumer before its independent G1 authorization.

- Application depends on Organization Domain only; it does not depend on API, Desktop, PostgreSQL, or IdentityAccess implementations.
- Requests carry a server-derived opaque account actor, correlation ID, UTC request timestamp, and optional expected-version/idempotency metadata.
- `OrganizationPermissionCode` accepts only an already-canonical lowercase ASCII key shape. It does not trim, case-fold, register, grant or infer permissions; IdentityAccess remains the authority for exact-key recognition and authorization.
- Repository ports persist Organization-owned aggregates only. Account and Party references remain opaque; Organization does not own those records.
- Unit-of-work and transaction ports remain contracts. The Platform-wide lock order, lease/revocation linearization, cross-module Unit of Work and production transaction participant remain gated.
- History uses immutable, versioned transition records. The append port requires the same local transaction as the aggregate change and audit intent; the reader has no mutation operations. A durable PostgreSQL adapter is not included because product DDL/migration is not authorized.
- Legal Hold and Retention return typed outcomes. Unknown, incomplete or unavailable Hold state blocks archive/disposal; retention expiry produces human/legal review eligibility only and never authorizes deletion.
- Approval policy remains a separate ordered step. No API route, production DDL, migration, production identity, permission key, role grant or G1 activation is introduced here.
