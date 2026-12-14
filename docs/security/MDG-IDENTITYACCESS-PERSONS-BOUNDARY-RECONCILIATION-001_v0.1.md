# IdentityAccess / Persons Boundary Reconciliation

| Field | Value |
|---|---|
| Document | MDG-IDENTITYACCESS-PERSONS-BOUNDARY-RECONCILIATION-001 |
| Version / date | 0.1 / 2026-12-07 |
| Repository / PR | Md-gsm/MD-Gsm1 / PR #147 |
| Reconciled source head | `3ebf3945217c77dd42bdfc474bde0dc30ee623de` |
| Decision | **BOUNDARY CLARIFIED — PERSONS SOURCE RESOLVER CO-DELIVERED AS A SOURCE-OWNED DEPENDENCY** |

## 1. Finding

PR #147 contained four Persons-specific changes:

- `src/Modules/Persons/Contracts/PartyResourceResolver.cs`
- `src/Modules/Persons/Infrastructure/PostgresPartyResourceResolver.cs`
- a registration of `IPartyResourceResolver` in `PersonsInfrastructureRegistration.AddPersonsInfrastructure()`
- `tests/MDGsm.Domain.Tests/Persons/PartyResourceResolverPostgresTests.cs`

The resolver is not part of the six IdentityAccess-owned direct RecordAccess paths: `IdentityAccessRecordAccessResolver` and `PostgresIdentityAccessResourceResolver` do not consume `IPartyResourceResolver`. However, PR #147 also introduces the Persons Party detail Host endpoint in `src/Host/Api/Program.cs`. That endpoint explicitly injects `IPartyResourceResolver`, checks that the resolver is registered before enabling the Persons persistence routes, evaluates `persons.read`, and resolves the exact Party row in the same caller-owned PostgreSQL transaction before materialization. The dependency is therefore a real Host → Persons source-contract dependency, not an IdentityAccess-owned Resolver.

The source contract and PostgreSQL implementation are correctly located under `src/Modules/Persons/Contracts` and `src/Modules/Persons/Infrastructure`. `PersistenceRegistration` composes `AddPersonsInfrastructure()`, and the resolver is registered only by the Persons-owned composition extension. The initial attempt to remove the resolver caused compile failures in `Program.cs` (CS0246 at the Host injection and availability gate); that attempt is reverted in the final branch state.

## 2. Ownership decision

1. **Persons remains the sole owner** of Party persistence, Party lifecycle, PartyId canonicalization, and the Party source Resolver contract and implementation.
2. **IdentityAccess remains a consumer only.** It may validate an opaque PartyId and evaluate the exact Permission independently; it does not own or implement Persons source resolution.
3. **Bounded co-delivery exception for PR #147:** because this PR introduces the Host Persons Party detail endpoint that requires the source Resolver, it co-delivers the small source-owned contract/adapter/test under the Persons module paths. This is a dependency-closure exception in PR packaging only; no ownership, module boundary, or future Persons workstream responsibility is transferred to IdentityAccess.
4. The Persons resolver is registered only through `AddPersonsInfrastructure()`; it is not registered from IdentityAccess or from a new cross-module adapter. The Host endpoint requires the exact `persons.read` Permission and resolves the Party row in the caller's transaction. No Technician assignment fallback is enabled.
5. No R1 Runtime eligibility, G1, new Permission, role grant, schema, migration, database grant, or source ownership transfer is created by this reconciliation.

## 3. Final boundary state in PR #147

- Retain `PartyResourceResolver.cs`, `PostgresPartyResourceResolver.cs`, and `PartyResourceResolverPostgresTests.cs` as **Persons-owned source code**. Their paths, namespaces, project ownership, and source tests remain inside the Persons module.
- Retain the `IPartyResourceResolver` registration inside `PersonsInfrastructureRegistration.AddPersonsInfrastructure()` because the new Host Persons detail endpoint consumes it and the shared persistence composition invokes this Persons-owned extension.
- Keep the Host as a consumer of the Persons source contract. It must not reference Persons Infrastructure directly; it receives the abstraction through DI.
- Keep all six IdentityAccess-owned resolver and RecordAccess implementations separate and unchanged. They do not consume the Persons resolver.
- Retain the 42-resource ownership crosswalk: `persons.party` remains Persons-owned and `runtimeEligible=false`; all 42 R1 resources remain runtime-ineligible.

## 4. Verification obligations

The exact updated PR head must rerun the complete required CI suite, including Foundation Build/Release, Persons architecture boundary, consumer registry, Linux and Windows PostgreSQL 18 migration gates, IdentityAccess PostgreSQL/HTTP tests, CodeQL, installer/API integration, and commit-bound checksum evidence.

A green result on the prior head does not transfer to the updated head. This reconciliation does not constitute independent reviewer approval or Product Owner merge acceptance.

**Disposition:** the final branch keeps the Persons resolver because the Host Persons endpoint introduced in #147 consumes it, while explicitly retaining Persons as the source owner. The resolver is co-delivered only as a bounded source-owned dependency; it is not counted among the six IdentityAccess direct resources and does not authorize R1 Runtime/G1. Future Party lifecycle, resolver evolution, and source ownership remain with Persons.
