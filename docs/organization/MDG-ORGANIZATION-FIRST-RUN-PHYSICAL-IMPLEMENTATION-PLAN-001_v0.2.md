# Organization First-Run Physical Implementation Plan v0.2

**Date:** 2026-12-16  
**Main baseline:** 77559ad81610a2d93e5c84ff7f42b570af323ab3  
**Predecessor:** v0.1, preserved byte-for-byte in the dated archive  
**Status:** Physical proposal decisions accepted; exact SQL scope authorized only in Draft PRs #213 and #236; persistence/final acceptance incomplete.

## 1. Stage-0 accepted business and UI shape

The customer supplies exactly six inputs in one visible WPF form: Owner username, Owner final password, recovery email, Owner display name (default «مدیر»), shop name and Jalali fiscal year. There is no second customer form/page for shop name or fiscal year. Backend module ownership and separate transactions do not change this one-form requirement.

The first-run resource shape remains one Organization root, one SHOP OrganizationUnit, one ACTIVE MAIN Branch, one logical DEFAULT Warehouse, and two distinct initial Owner assignments. Accounting creates one initial Jalali FiscalPeriod. No extra legal-company fields, Branch/Warehouse selectors, separate date boundaries, Label or Code inputs are introduced.

## 2. Current contract/review evidence

- PR #208 is merged: conditional database-composition registration of the BOOTSTRAP_ONLY evaluator. No route/Host activation is implied.
- PR #211 is merged: bounded Organization physical-contract proposal, independently approved and Owner-accepted on the exact accepted head.
- PR #212 is merged: six first-run History/Audit fact mappings, independently approved and Owner-accepted on the exact accepted head.
- PR #210 is merged: Outbox contract v0.4 design only. The six EventTypeCodes remain NOT REGISTERED; no Outbox migration slot or SQL authorization exists.
- PR #203 is merged: canonical custody for Migration 0029, not SQL authorization by itself.
- PR #213, #214, #215, #216 and #236 remain Draft/unmerged implementation work.

## 3. Migration custody and bounded authorizations

| Migration | Canonical reservation | Authorized implementation scope | State |
|---:|---|---|---|
| 0009 | PR #70 → b8c672cb70dcb2b274f43f118ac08b2eea8438c5 | PR #213: accounting.fiscal_periods + accounting.initial_fiscal_period_receipts only | AUTHORIZED_IN_PR on #213; Draft |
| 0019 | PR #140 → 96975f489e032130f1f5ed4112435997d341a601 | PR #236: Branch/Warehouse masters + two distinct Account assignments | AUTHORIZED_IN_PR on #236; Draft |
| 0020 | PR #143 → 784e5caf78eac0e112b3941374d8f49ac10180df | PR #236: Organization root + SHOP Unit only | AUTHORIZED_IN_PR on #236; Draft |
| 0029 | PR #203 → 88fde14344f4a1ad6c4ed84b6b49484ba24bb389 | PR #236: immutable OrganizationCreated receipt only | AUTHORIZED_IN_PR on #236; Draft |

Main remains RESERVED for all four because the SQL files exist only in unmerged implementation branches. Do not copy AUTHORIZED_IN_PR into main without the matching SQL file. Do not declare VERIFIED_DISPOSABLE until exact post-merge Linux and Windows PostgreSQL 18 proof passes and the SQL SHA is recorded.

0009 is limited to the initial FiscalPeriod and receipt; original COA/Journal/Posting/Tax remainder is excluded. The 0020 implementation scope excludes Employee, Employment and StorageLocation. No production apply, new principal, grant, credential, Runtime, G1, release or Go-Live is authorized.

## 4. Organization transaction boundary

PR #236 implements a bounded Organization persistence slice for the root, SHOP unit, Branch, Warehouse, two separate Owner assignments, Migration 0018 History facts and immutable receipt. It explicitly excludes the source-local Outbox. PR #210 supplies accepted Outbox design only; a separate WG-0 slot, exact SQL authorization, EventType registration and writer/delivery gates are still required before the Organization transaction can be called complete.

## 5. Ordered implementation

Active PR stack: #213 → #214 → #215 → #216 → #236. Do not merge a stacked child before its parent. Within the Organization SQL slice, the migration order is 0019 → 0020 → 0029.

Before any SQL merge, synchronize with main and require all exact-head CI checks (including Linux/Windows PostgreSQL 18 and checksum/registry parity), independent reviewer approval on the exact same SHA, and separate Product Owner acceptance on that exact SHA and bounded SQL scope.

## 6. Completion barrier

OwnerBound alone is not Setup Completed. The Wizard may complete only after matching durable receipts exist for OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated under the same InstallationId + SetupOperationId, and the normal Login window follows. No automatic sign-in or direct Dashboard transition is permitted.
