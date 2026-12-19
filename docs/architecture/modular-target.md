# Modular target architecture — MD-Gsm

**Repository authority:** `Md-gsm/MD-Gsm1` is the single active repository. No parallel `md-gsm` repository is part of this project.

## Physical source topology

The actual tree must not be confused with the intended target layout:

```text
src/
  BuildingBlocks/
    MDGsm.Domain/Persons/                 # transitional domain implementation
    MDGsm.Application/Persons/            # transitional application implementation
    MDGsm.Infrastructure/Persons/         # transitional repository/validator
    MDGsm.Infrastructure/IdentityAccess/  # IdentityAccess persistence
    MDGsm.Client/
  Host/Api/
  Host/Desktop/
  Modules/
    Persons/Contracts/                    # real Contracts project
    Persons/Domain/                       # README marker only
    Persons/Application/                  # README marker only
    Persons/Infrastructure/               # README marker only
    IdentityAccess/Domain/
    IdentityAccess/Application/
    IdentityAccess/Contracts/
    Finance/Contracts/
    Finance/Infrastructure/               # narrow runtime slice
    Accounting/Contracts/                 # versioned public boundary (PR #66)
    Accounting/Domain/                    # initial GL/Journal domain kernel (PR #66)
    Accounting/Application/               # read-only posting preflight (PR #66)
    RepairOperations/Contracts/           # boundary marker only
```

The Persons module internal implementation remains transitional under BuildingBlocks; the Modules Persons Domain/Application/Infrastructure folders are README boundary markers, not relocated source. IdentityAccess persistence remains in BuildingBlocks. Finance has Contracts and a narrow runtime provisioner; RepairOperations currently has Contracts only. The target topology is not a statement of current physical placement.
## Module ownership boundaries

- **Persons:** PartyId, natural/legal party identity, contact methods, and technician work-role identity.
- **RepairOperations:** technician skills, capabilities, scheduling, and assignment.
- **Accounting:** canonical Chart of Accounts, fiscal periods, Journal/JournalLine and General Ledger posting (ACC-01, ACC-02, FY-01).
- **Finance/Payroll:** salary, commission, payroll and financial records; Finance retains Party subledger-account identity.
- **IdentityAccess:** opaque access-token lifecycle, account/session state, authentication and authorization.
- **Organization:** branch and warehouse master records, organizational structure, and user membership/scope. Inventory owns quantities, stock movements, and transfers.
- Each module publishes versioned Contracts. Consumers depend on Contracts, not another module's internal Domain or Infrastructure implementation.
- Cross-module database atomicity follows ADR-0005.
- Access-token behavior follows ADR-0006.
- **Pre-login Setup composition:** Shared Infrastructure may reference the Organization Infrastructure assembly only to register the module-owned first-run bootstrap writer behind its Application contract. The API Host still depends on Shared Infrastructure rather than Organization Infrastructure directly; ordinary Organization runtime handlers, resolvers, retention and API capabilities remain unregistered by this narrow Setup composition.

## Platform baseline

- PostgreSQL 18.6 is the V1 database baseline.
- Windows is a first-class validation target, including PostgreSQL 18 integration validation on Windows.
- Default phone region is IR (+98); digit normalization and domestic mobile normalization follow ADR-0004.
- Secrets are supplied through protected environment/configuration facilities and must never enter this public repository.

## Current implementation status (main, 2026-11-08)

The topology and ownership rules above describe the target boundaries; the following records the actual implementation without changing those boundaries.

- **Persons:** partial business implementation exists. The shared BuildingBlocks transition placement currently contains the Party domain/application/infrastructure implementation; a protected `GET /api/v2/persons/{partyId}` detail API is present, with PostgreSQL-backed persistence and sensitive-field permission enforcement. Persons business migration(s) are present in the application-owned migration runner. Create/search APIs, complete Contact Point lifecycle, full operational UI, temporary-data cleanup runtime and merge execution are not complete.
- **IdentityAccess:** server-side security/session runtime is present. HTTP login and password-change paths have been implemented and covered by disposable PostgreSQL/API integration tests; HTTP login remains feature-gated and disabled by default. Production bootstrap, final admin recovery, production listener/TLS rollout and independent security acceptance remain open.
- **Contracts:** seven separately compiled Contracts projects are present and included in the solution. Organization.Contracts currently publishes the immutable OrganizationCreated receipt only; it does not imply Organization persistence, API registration or a first-run writer. Contracts do not imply complete business implementations in RepairOperations or Finance.
- **Persistence validation:** current main CI validated the application migration runner against disposable PostgreSQL 18 on Linux and Windows. No production/real-data database migration is claimed.
- **Desktop:** the preview dashboard/Persons panel still uses synthetic preview data; it is not the complete operational Persons UI and does not prove end-to-end write flows.

## Explicit non-claims

This repository is **not** a fully implemented ERP, and Persons/IdentityAccess are not complete or G1-authorized. The presence of a partial API, runtime components, business migrations or Contracts projects must not be described as completion of the whole module. `g1Authorized=false` remains in force. No production authentication deployment, production data migration, or activation of Persons is authorized by this status description.

## Current main integration status after PR #50

PR #50 was reviewed and merged into main at `2754e261d05f1e0410de51dbfbd5909ad638eb33`; PR #51 is the subsequent evidence reconciliation and current main is `f011c94d52bc06c7e213abb6e480180e9ea73f40`.

- Main now contains a partial Persons temporary-workflow persistence/retention slice: encrypted payload storage, bounded expiry/renewal, purge worker and alert adapter.
- Main now contains a partial transactional Party-merge coordinator with a Finance participant for Finance-owned Party subledger account references.
- Finance account identity provisioning and versioned Persons/Finance contracts are integrated; Finance runtime remains a separate project and consumes published contracts.
- Migrations `0006_finance_party_accounts.sql`, `0007_persons_temporary_workflows.sql`, and `0008_persons_party_merge.sql` follow the accepted 0001–0005 baseline. The duplicate national-identifier migration and obsolete intermediate row-version migration from PR #47 were not imported.
- The integration preserves main's newer Persons Contracts 2.0 API surface, sensitive-data authorization, IdentityAccess persistence and host composition; no main-only files were removed.

These are partial runtime slices, not complete Persons or Finance modules. AC-31..AC-45 remain `UNMAPPED` in the executable acceptance map; some focused tests exist, but they do not prove the complete acceptance criteria. PostgreSQL validation is limited to disposable CI databases. PR-head Persons gates run `42408907287`, CodeQL run `42408907310`, Windows Preview Installer run `42408907249`, and Charter Gate run `42409265387` succeeded on PR head `3c113e77169c8b6e1ab882df2ef49d2c39f0222c`. PR #51 reconciled evidence and pushed current main SHA `f011c94d52bc06c7e213abb6e480180e9ea73f40`; push-triggered CI passed: Persons Gates 13/13, CodeQL and Charter Gate (15/15 check-runs). Windows Preview Installer did not run on this SHA. No production migration, G1 activation, or change to `g1Authorized=false` is authorized.


## Governance/workgroup execution update (2026-11-08)

WG-001 was merged by PR #54 at main commit `4933cc9abda03568a23979e3ac25a085981ff84e`. PR #53 branch-protection helper hardening is also present in main through base commit `30e8a4d4b667ca08d6df18dd94b9e3a82030c4c1`. PR #54's head SHA `83b551683b0dbd7fa8bc383ec4c21469e0e45149` passed 18/18 check-runs. The merge commit's own CI snapshot is 13/15 successful, with `persons-postgres-windows-migrations` and `codeql-csharp` still in progress; no failures were observed at this snapshot. This is governance documentation only and does not change module runtime scope, data ownership, or G1 authorization.

The next execution priority remains Persons/IdentityAccess acceptance preparation. AC-31..AC-49 criterion-level traceability, Persons create/search and full ContactPoint lifecycle, operational Desktop wiring, IdentityAccess bootstrap/recovery and production hardening, ADR-0014 source relocation, independent security/architecture evidence, and Windows/backup-restore acceptance remain open gates. `g1Authorized=false`; no production migration or module activation is authorized.


## Accounting foundation implementation update — PR #66 (2026-11-18)

This is an owner-authorized foundational implementation slice. It does not change the approved phase order and does not claim Accounting Phase 8 completion.

- Data ownership follows ACC-01 (Chart of Accounts/GL), ACC-02 (Journal/JournalLine) and FY-01 (Fiscal Period).
- The canonical implementation location is `src/Modules/Accounting/{Contracts,Domain,Application}`.
- The first code slice enforces integer-only IRR, deterministic largest-remainder allocation, fail-closed account eligibility, fiscal-period posting/close/reopen guards, balanced journals, immutable finalization, separate reversals and stable Posting Identity.
- `PostingPreflightService` is read-only. It requires a complete accepted 7B rule, eligible canonical 7C accounts and an open fiscal period; tax lines additionally require a verified tax policy. It does not create Journal records or mutate data.
- Inventory remains a prerequisite for Inventory-dependent event posting. No Inventory, Treasury, Sales, Purchasing or RepairOperations event adapter is included.
- Migration 0009 is reserved separately by PR #70. No SQL or database persistence may be added until the reservation PR is merged to `main`.
- No COA seed, guessed AccountId/Parent/Nature/NormalBalance/effective date, positive FE rule, Tax Matrix, production migration, Posting Release or G1 activation is implied.
