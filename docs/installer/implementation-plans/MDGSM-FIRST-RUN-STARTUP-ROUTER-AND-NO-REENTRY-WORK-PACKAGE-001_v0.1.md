# Startup Router, Wizard Closure and No-Reentry Proof — Work Package D v0.1

**Date:** 2026-12-15  
**Parent contract:** PR #222  
**Dependencies:** PR A (#223) → PR B (#224) → PR C (#225); Section 6 PRs #217–#221  
**Status:** PREPARED — routing implementation and end-to-end test evidence remain outstanding

## Objective

Make startup a fail-closed state machine that decides exactly one next application surface: First-Run Wizard, recovery/blocked state, or normal Login. Dashboard must never be selected by default.

## Required startup state machine

| Authoritative status | Required behavior |
|---|---|
| New installer-proven installation with valid protected state and no owner receipt | Open the existing integrated First-Run Wizard |
| Incomplete valid lifecycle with a pending step or recoverable same-operation result | Resume the same Wizard/recovery operation with the same SetupOperationId |
| RecoveryRequired, corrupt, unsupported, mismatched, unverified or unavailable store/module evidence | Open a non-business blocked/recovery surface; no Dashboard or completion claim |
| Completed with exact terminal receipt and still-valid authoritative Owner/Organization/Accounting evidence | Open the global Login window |
| Completed but terminal or owner evidence contradictory/missing/disabled | Block; do not reopen Owner creation or silently show Login/Dashboard |

Static ShowWizard is only a signal that installer/bootstrap setup mode was prepared. It cannot override the durable lifecycle state. A stale true flag after Completed must be ignored. A false/missing flag must never make an incomplete or unverifiable installation fall through to MainWindow.

## Wizard terminal hand-off

- PR B reports success only after the immutable Completed state and terminal receipt are durably read back.
- On that confirmed result, disable every Wizard action, clear sensitive in-memory buffers, close the Wizard and transfer control to the single global Login window.
- Do not show/construct Dashboard between those windows.
- If the Wizard is closed before Completed, terminate the business UI path or show the blocked/recovery surface. The current behavior of selecting MainWindow when Wizard mode is false must be removed.
- Wizard constructor, startup router, command handlers and any internal launch path must all reject invocation after Completed. This is a hard no-reentry invariant, not merely a hidden button.

## Repeated launches and installer repair

- Every new app process reloads durable state and authoritative completion evidence before selecting a window.
- Completed always means Login, not Wizard and not automatic sign-in.
- No saved password/token/session is loaded on a subsequent process.
- Installer Repair/Update preserves InstallationId, SetupOperationId, owner receipts, module receipts, Platform terminal receipt, completion time and file ACL; it cannot clear state or make the installer think the installation is new.
- Re-launch/retry cannot create a second Owner, Organization root, Branch, default Warehouse, Owner assignment or FiscalPeriod.
- A machine state reset/rollback, invalid DACL or evidence mismatch blocks rather than bypasses security.

## WPF and installer E2E matrix

1. Fresh install → Wizard only; no Dashboard.
2. OwnerBound-only state → Wizard continuation; owner creation controls remain disabled/recovery-only as appropriate.
3. Organization-only/fiscal-period-pending stages → same-operation continuation; no new owner.
4. PendingStep/OutcomeUnknown after service or Wizard process death → reconcile same operation; no duplicates.
5. RecoveryRequired/corrupt/unknown schema/wrong InstallationId/SetupOperationId → blocked/recovery UI; no Dashboard.
6. Valid three-module receipts but no Platform Completed terminal receipt → do not show Login as complete and do not show Dashboard; continue finalization/recovery.
7. Valid Completed terminal state → Login on first launch after completion.
8. Invalid credentials, disabled/locked owner or API outage → remain Login; no MainWindow.
9. Successful Login → MainWindow with the same in-memory authenticated session used by all modules.
10. MustChangePassword → change, clear old session, require a fresh Login before MainWindow.
11. Explicit logout/session expiry → Login; protected modules and dashboard remain blocked.
12. Reopen app after Completed → Login only; Wizard never appears.
13. Stale ShowWizard=true after Completed → Login only.
14. Attempt to instantiate or invoke Wizard after Completed → explicit refusal and audit-safe diagnostic; no Owner write.
15. Close Wizard before Completed → app stays blocked/exits, never falls through to Dashboard.
16. Installer Repair/Update and service restart preserve the exact lifecycle and no-reentry behavior.

Use genuine owner-module receipts and the real WPF/IdentityAccess integration on success paths. Synthetic states are allowed only as isolated fixtures for negative startup classifier tests and cannot serve as success evidence.

## Security and diagnostic rules

- Never persist or log passwords, access tokens, raw state JSON, receipt IDs, SIDs or raw credentials.
- The startup router consumes trusted typed verdicts, not ad-hoc UI file parsing.
- All failures fail closed and use bounded user-facing categories.
- Dashboard/MainWindow requires the valid in-memory session context introduced by PR C.

## Strict exclusions

No extra Wizard field/page; no automatic sign-in; no persisted bearer token; no new SQL/DDL/migration or database principal; no Runtime, G1, LAN, production apply, release or Go-Live.

## Exit criteria

- State classifier unit tests cover every matrix row.
- Windows WPF automation verifies all surfaces and hand-offs.
- Windows installer repair/update + API service restart evidence proves persistent identity and no re-entry.
- Exact-head full CI, independent security/architecture review and Product Owner acceptance are recorded.

**END — WORK PACKAGE D v0.1**
