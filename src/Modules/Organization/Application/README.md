# Organization Application contracts

This project defines the application boundary for the real Organization module.

- Application depends on Organization Domain only; it does not depend on API, Desktop, PostgreSQL, or IdentityAccess implementations.
- Requests carry an opaque account actor, correlation ID, UTC request timestamp, and optional expected-version/idempotency metadata.
- Authorization is an explicit fail-closed port. Permission-code normalization is intentionally implemented in Stage 2 step 3.
- Repository ports persist Organization-owned aggregates only. Account and Party references remain opaque; Organization does not own those records.
- Unit-of-work and transaction ports are contracts only. Lock ordering, concurrency, retries and idempotency behavior are implemented in their later ordered steps.
- History, Legal Hold, retention and approval policy ports are declared for stable dependency direction; their actual behavior is implemented in steps 4–7.
- No API route, production DDL, migration, production identity, grant or G1 activation is introduced here.
