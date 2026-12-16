# MD-Gsm First-Run — Stage-0 Authority and Registry Reconciliation v0.1

| Field | Value |
|---|---|
| Date | 2026-12-16 |
| Main baseline | `77559ad81610a2d93e5c84ff7f42b570af323ab3` |
| Scope | Migration reservation/SQL authorization reconciliation and one-form six-input Wizard baseline |
| Governing form contract | `MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.0.md` |

## 1. Reservation custody is canonical

| Migration | Owner | Canonical reservation evidence |
|---:|---|---|
| 0009 | Accounting | PR #70 merged at `b8c672cb70dcb2b274f43f118ac08b2eea8438c5`; reservation request Issue #69. |
| 0019 | Organization | PR #140 merged at `96975f489e032130f1f5ed4112435997d341a601`; reservation request Issue #139. |
| 0020 | Organization | PR #143 merged at `784e5caf78eac0e112b3941374d8f49ac10180df`. |
| 0029 | Organization | PR #203 merged at `88fde14344f4a1ad6c4ed84b6b49484ba24bb389`; Product Owner RESERVE decision Issue #199. |

Historical statements that these reservation PRs were still pending merge are stale snapshots. Their custody is canonical on main.

## 2. SQL authorization is distinct from reservation custody

| Migration | Exact implementation authorization | Staged branch state |
|---:|---|---|
| 0009 | PR #213: `accounting.fiscal_periods` + `accounting.initial_fiscal_period_receipts` only. Product Owner authorization 2026-12-15. | `AUTHORIZED_IN_PR`; Draft/unmerged. |
| 0019 | PR #236: Branch/Warehouse masters + two independent assignment tables and local integrity only. Product Owner authorization 2026-12-15. | `AUTHORIZED_IN_PR`; Draft/unmerged. |
| 0020 | PR #236: Organization root + first-run SHOP OrganizationUnit only. Employee/Employment/StorageLocation excluded. | `AUTHORIZED_IN_PR`; Draft/unmerged. |
| 0029 | PR #236: immutable OrganizationCreated receipt only, inserted last, with installation-wide uniqueness and local resource/assignment references. | `AUTHORIZED_IN_PR`; Draft/unmerged. |

Main correctly remains `RESERVED — SQL NOT AUTHORIZED` because those SQL files and `AUTHORIZED_IN_PR` rows are only on the unmerged implementation branches. Do not mark main `VERIFIED_DISPOSABLE` until exact post-merge Linux/Windows PostgreSQL proof passes. 0009 does not authorize COA/Journal/Posting/Tax; 0020's current authorization does not cover Employee/Employment/StorageLocation; Outbox has no migration slot or SQL authorization.

## 3. One customer-facing form with six inputs

The accepted Wizard is one WPF window, one visible form and one normal setup submission with exactly six inputs:

1. Owner username.
2. Owner final password.
3. Recovery email.
4. Owner display name (default «مدیر», editable).
5. Shop name.
6. Jalali fiscal year (current Jalali year default, editable).

No second page/form is shown for shop name or fiscal year. There are no additional legal-company fields, branch/warehouse selectors, separate date, Label or Code inputs. Recovery remains a separate action only for a suspended Owner claim; it is not a second customer data-entry step.

Module persistence remains owner-separated behind the one form: IdentityAccess owns the first four fields, Organization owns shop name, and Accounting owns Jalali fiscal year. The current code still stops after OwnerBound and has not persisted shop name/year; this backend gap is not a reason to create a second form.

## 4. Merged decisions and open implementation

- PR #208 is merged: conditional database-composition registration of the BOOTSTRAP_ONLY evaluator; no Host/API/Desktop route activation.
- PR #211 is merged: Organization physical-contract proposal accepted on the exact approved head.
- PR #212 is merged: six first-run History/Audit fact mappings accepted on the exact approved head.
- PR #210 is merged: Outbox contract v0.4 design accepted; it does not reserve an Outbox migration, authorize its SQL or register EventTypeCodes.
- PR #203 is merged: canonical custody for Migration 0029, not SQL authorization.
- PR #213 → #214 → #215 → #216 → #236 remain Draft/unmerged implementation work.

PR #236 excludes the Organization source Outbox; it is a bounded persistence slice, not the complete accepted Organization transaction. A separate Outbox migration and event/worker gates remain.

## 5. Implementation order and merge stop condition

Active PR stack: `#213 → #214 → #215 → #216 → #236`. Organization migration order inside #236: `0019 → 0020 → 0029`. Do not merge a stacked child before its parent.

No SQL may merge until all required checks—including Linux and Windows PostgreSQL 18 migration/integration proofs and checksum/registry parity—pass on the exact final SHA, an independent reviewer approves that same SHA, and the Product Owner accepts that same SHA and bounded SQL scope. No production apply, Runtime, G1, release or Go-Live is implied.

## 6. Issue state

- #69, #139 and #199 are reservation/decision issues whose requested outcomes are complete through merged PRs #70, #140 and #203.
- #164 remains open because durable Organization/Accounting receipts, Platform lifecycle/Completed, normal Login hand-off and integrated acceptance remain incomplete.
