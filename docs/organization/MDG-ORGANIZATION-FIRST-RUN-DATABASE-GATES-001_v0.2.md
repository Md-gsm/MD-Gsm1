# First-Run Database Delivery Gates v0.2

**Date:** 2026-12-16  
**Supersedes:** v0.1 for current Stage-0 authority, registry and PR-state reconciliation. v0.1 is preserved in the dated archive.  
**Main baseline inspected:** 77559ad81610a2d93e5c84ff7f42b570af323ab3  
**Governing form contract:** Wizard v1.0; six inputs, one visible form.  
**Status:** Reservation custody reconciled; SQL authorization staged on Draft branches only; implementation/final acceptance incomplete.

## 1. One customer-facing form with six inputs

The accepted UI is one WPF window, one visible form and one normal setup submission with exactly six inputs: Owner username; Owner final password; recovery email; Owner display name (default «مدیر»); shop name; and Jalali fiscal year (current Jalali year default, editable).

No second page/form is shown for shop name or fiscal year. No extra legal-company fields, Branch/Warehouse selectors, separate start/end dates, Label or Code inputs are added. Recovery remains a separate action only for a suspended Owner claim; it is not a second setup-data-entry step.

Module ownership remains separate behind the one form: IdentityAccess owns the first four values, Organization owns shop name, and Accounting owns Jalali fiscal year. The current main WPF code renders all six fields in one panel, but still stops after OwnerBound and has not durably persisted shop name/year. That is an implementation gap, not a second input form.

## 2. Canonical migration custody and exact SQL authorization

A canonical reservation records slot custody only. SQL authoring permission is a separate Owner decision. AUTHORIZED_IN_PR on an implementation branch is not a merged migration, disposable verification or production permission.

| Migration | Canonical reservation | Exact SQL scope in implementation PR | State |
|---:|---|---|---|
| 0009 / Accounting | PR #70 → b8c672cb70dcb2b274f43f118ac08b2eea8438c5; Issue #69 | PR #213: accounting.fiscal_periods + accounting.initial_fiscal_period_receipts only; Owner authorization 2026-12-15. | AUTHORIZED_IN_PR in #213, Draft/unmerged. |
| 0019 / Organization | PR #140 → 96975f489e032130f1f5ed4112435997d341a601; Issue #139 | PR #236: Branch/Warehouse masters + distinct AccountBranchAssignment and AccountWarehouseAssignment tables, local integrity only. | AUTHORIZED_IN_PR in #236, Draft/unmerged. |
| 0020 / Organization | PR #143 → 784e5caf78eac0e112b3941374d8f49ac10180df | PR #236: Organization root + first-run SHOP OrganizationUnit only; Employee/Employment/StorageLocation excluded. | AUTHORIZED_IN_PR in #236, Draft/unmerged. |
| 0029 / Organization | PR #203 → 88fde14344f4a1ad6c4ed84b6b49484ba24bb389; Issue #199 | PR #236: immutable OrganizationCreated receipt only, inserted last with installation-wide uniqueness. | AUTHORIZED_IN_PR in #236, Draft/unmerged. |

Main remains RESERVED because those SQL files currently exist only on unmerged implementation branches. Do not promote main to VERIFIED_DISPOSABLE before exact post-merge Linux/Windows PostgreSQL 18 proof. The 0009 scope is narrower than the original COA/Journal/Posting proposal. The 0020 implementation scope excludes Employee/Employment/StorageLocation.

## 3. Five-gate current disposition

| Gate | State | Evidence / remaining work |
|---|---|---|
| 1 — Owner inputs/data ownership | Accepted | Wizard v1.0 and main WPF form define six inputs in one panel; shop/year persistence is still missing. |
| 2 — Physical contract/integrity | Accepted for bounded design | PR #211 physical contract and PR #212 History/Audit mapping are merged with exact-head review/Owner acceptance. PR #210 Outbox v0.4 design is merged but does not reserve/authorize Outbox SQL or register EventTypeCodes. |
| 3 — Custody + SQL authorization | Staged in Draft PRs | Canonical custody exists for all four slots; exact 0009 is in #213 and 0019/0020/0029 in #236. Exact-head acceptance/merge remains open. |
| 4 — Owner-owned persistence | In progress | Active stack #213 → #214 → #215 → #216 → #236. All remain Draft/unmerged; children must not be merged independently. |
| 5 — PostgreSQL proof + final acceptance | Incomplete | Latest #236 note on 2026-12-16 reports Linux PostgreSQL 18 proof passing at head ee804cb09f0d21b827f6f766a867029e7b73fa70; Windows PostgreSQL 18.6 integration was still in setup and installer integration was building. No exact-head review or Owner acceptance for #213/#236 is recorded. |

## 4. Outbox and full Organization transaction

PR #210 (Outbox v0.4) and PR #212 (History/Audit mapping) are merged design decisions. This does not mean Outbox SQL, a canonical migration slot, EventType registry entries, worker identity/ACL/credential or delivery activation exist.

PR #236 explicitly excludes the source-local Outbox. It is a bounded Organization persistence slice, not proof that the full accepted first-run transaction (resources + Migration 0018 History + Outbox intents/delivery rows + final OrganizationCreated receipt) is complete. A separate Outbox migration requires its own WG-0 slot and exact-scope Product Owner SQL authorization.

## 5. Ordered implementation and merge policy

Current stack: #213 → #214 → #215 → #216 → #236. Organization migration order inside #236: 0019 → 0020 → 0029. Do not merge a stacked child before its parent.

Before any SQL merge require exact-head green CI (including Linux/Windows PostgreSQL 18 and checksum/registry parity), independent review on the same SHA, and separate Product Owner acceptance on the same SHA and bounded scope.

## 6. Issue reconciliation

- Issue #69 (0009 reservation request) is fulfilled by merged PR #70; the bounded First-Run SQL authorization is staged separately in #213.
- Issue #139 (0019 reservation request) is fulfilled by merged PR #140.
- Issue #199 (0029 RESERVE/REJECT/DEFER decision) is fulfilled by the Owner RESERVE decision and merged PR #203.
- Issue #164 remains OPEN because durable Organization/Accounting receipts, Platform lifecycle/Completed, normal Login hand-off and integrated acceptance remain incomplete.

## 7. Completion rule

The Wizard may not set Completed, enable LAN/business use or bypass normal Login until durable matching receipts exist for OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated under the same InstallationId + SetupOperationId. The final hand-off opens ordinary Login.
