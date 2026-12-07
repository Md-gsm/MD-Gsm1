# IdentityAccess / Persons Boundary Reconciliation

| Field | Value |
|---|---|
| Document | MDG-IDENTITYACCESS-PERSONS-BOUNDARY-RECONCILIATION-001 |
| Version / date | 0.1 / 2026-12-07 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #147 |
| Reconciled source head | `3ebf3945217c77dd42bdfc474bde0dc30ee623de` |
| Decision | **BOUNDARY CORRECTED — PERSONS SOURCE RESOLVER EXCLUDED FROM #147** |

## 1. Finding

PR #147 contained four Persons-specific changes:

- `src/Modules/Persons/Contracts/PartyResourceResolver.cs`
- `src/Modules/Persons/Infrastructure/PostgresPartyResourceResolver.cs`
- a registration of `IPartyResourceResolver` in `PersonsInfrastructureRegistration.AddPersonsInfrastructure()`
- `tests/MDGsm.Domain.Tests/Persons/PartyResourceResolverPostgresTests.cs`

The resolver code is located in the Persons module, but the implementation was not part of the six IdentityAccess-owned direct RecordAccess paths. Inspection of `IdentityAccessRecordAccessResolver` and `PostgresIdentityAccessResourceResolver` confirms that neither consumes `IPartyResourceResolver` or invokes the Persons adapter. It therefore added an independent source capability without closing an IdentityAccess consumer dependency.

The registration was consequential: `PersistenceRegistration` calls `AddPersonsInfrastructure()`, so registering the resolver there made it available in the shared application composition rather than keeping it as an isolated test-only adapter. No IdentityAccess production consumer required that registration.

## 2. Ownership decision

1. **Persons remains the sole owner** of Party persistence, Party lifecycle, PartyId canonicalization, and any future Party source Resolver contract and implementation.
2. **IdentityAccess remains a consumer only.** It may validate an opaque PartyId and combine source-approved Party facts with an independently evaluated exact Permission; it must not own or implement Persons source resolution.
3. The current bounded #147 slice does not include a Party RecordAccess endpoint or a call site requiring this resolver. A future source Resolver must be introduced by a Persons-owned workstream with its own contract, migration/transaction, tests, consumer registration, and acceptance.
4. No Runtime eligibility, production authorization, new Permission, role grant, schema, migration, database grant, or source ownership transfer is created by this reconciliation.

## 3. Changes applied to PR #147

- Removed the unused Persons resolver contract and PostgreSQL implementation from this PR.
- Removed the corresponding Persons infrastructure DI registration, preventing accidental availability through the shared `AddPersonsInfrastructure()` composition.
- Removed the standalone resolver integration test, which tested the unconsumed adapter rather than an IdentityAccess RecordAccess path.
- Retained all six IdentityAccess-owned resolver and RecordAccess implementations and their direct tests unchanged.
- Retained the 42-resource ownership crosswalk: `persons.party` remains Persons-owned and `runtimeEligible=false`; all 42 R1 resources remain runtime-ineligible.

## 4. Verification obligations

The exact updated PR head must rerun the complete required CI suite, including Foundation Build/Release, Persons architecture boundary, consumer registry, Linux and Windows PostgreSQL 18 migration gates, IdentityAccess PostgreSQL/HTTP tests, CodeQL, installer/API integration, and commit-bound checksum evidence.

A green result on the prior head does not transfer to the updated head. This reconciliation does not constitute independent reviewer approval or Product Owner merge acceptance.

**Disposition:** the Persons boundary mismatch within PR #147 is corrected by removing the unused source-owned implementation and its composition registration. Future Party Resolver work remains with Persons and must be delivered through its own authorized source workstream.
