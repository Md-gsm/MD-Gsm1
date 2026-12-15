# MD-Gsm First-Run Completion and Login Handoff Contract v0.1

**Document ID:** MDGSM-FIRST-RUN-WIZARD-COMPLETION-AND-LOGIN-001  
**Version / Date:** 0.1 / 2026-12-15  
**Status:** IMPLEMENTATION PROPOSAL — exact-head Product Owner acceptance and independent review required  
**Product contract:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-CONTRACT-001_v1.0.md`  
**Lifecycle persistence contract:** PR #217  
**Lifecycle implementation work packages:** PRs #218–#221  
**Current Wizard checklist:** `docs/installer/MDGSM-FIRST-RUN-WIZARD-COMPLETION-CHECKLIST-001_v0.5.md`

## 1. Purpose and boundary

This contract defines the final, post-persistence First-Run Wizard stage: verify every required owner-owned result, record Platform `Completed` only after all evidence passes, close the Wizard, route the user to the normal Login window, and prevent any later launch from reopening First-Run or exposing Dashboard without authentication.

Section 6 owns durable progress, pending attempts, idempotency and recovery. Section 7 consumes that durable state and the authoritative owner-module receipts; it must not duplicate Section 6 storage logic or infer completion from its own file projection.

The accepted input contract remains exactly six fields. No additional Wizard page, customer field, setup utility, business record, database, migration, SQL privilege or remote activation is introduced here.

## 2. Verified current implementation findings

The current `main` source has the following concrete gaps:

1. `App.OnStartup` opens `O46OwnerBootstrapWizardWindow` when `O46OwnerBootstrapStartup.IsWizardModeEnabled()` returns true; otherwise it opens `MainWindow` directly. There is no global Login decision before Dashboard.
2. `IsWizardModeEnabled()` relies on the static `IdentityAccess:O46Bootstrap:ShowWizard` flag plus profile/InstallationId presence; it does not first reconcile the terminal state and cannot prove that Completed must suppress Wizard.
3. `ReadSetupProgress()` reads the schema-v1 state file and checks that OwnerBound, OrganizationCreated and InitialFiscalPeriodCreated projections say Committed and share InstallationId + SetupOperationId. It does not authoritatively read the owner modules, and does not validate the full Organization resource/assignment set or the actual persisted FiscalPeriod.
4. `O46OwnerBootstrapWizardWindow.MarkOwnerBound` intentionally disables the form after OwnerBound and explicitly reports that Organization and Accounting persistence are not yet connected.
5. The versioned IdentityAccess Login API and `IdentityAccessApiClient.LoginAsync` already exist. The WPF login UI currently lives only inside the Persons workspace, while the top-level application startup can open Dashboard without a successful Login.

These are not accepted completion behavior. They must be closed by the implementation PRs below.

## 3. Completion readiness proof — authoritative module checks

Platform must obtain fresh, authoritative read-back from each owner module for the exact same InstallationId + SetupOperationId. The Platform state projection is correlation/evidence cache only and is never the source of truth for these checks.

### 3.1 IdentityAccess Owner

Verify all of the following from the authoritative IdentityAccess binding/account readers:

- Exactly one immutable Product Owner binding exists for this InstallationId and resolves to the same AccountId returned by the OwnerBound receipt.
- The account exists and is enabled; it is not locked or deleted/disabled according to the module's authoritative lifecycle semantics.
- The username/credential identity belongs to that same AccountId. Do not compare or persist plaintext credentials in Platform.
- OwnerBound receipt ID, InstallationId, SetupOperationId, commit timestamp and any owner-issued fingerprint match the durable Platform projection.
- No second owner, replacement binding, re-enrollment or alternate bootstrap path is inferred or accepted.

A missing binding reader, unavailable database evidence, mismatched AccountId or disabled/locked account blocks completion. Username, email or role-name alone is never proof of Product Owner binding.

### 3.2 Organization resources and initial Owner assignments

Verify the authoritative OrganizationCreated receipt and resource reads for the same operation:

- One Organization root and one shop OrganizationUnit were committed.
- Exactly one accepted system Branch exists for the initial shop and its state is the contract-approved active state.
- Exactly one logical default Warehouse exists under that Branch and is in the accepted usable state.
- The two accepted initial Owner assignments exist and are active: the verified Owner AccountId is assigned to the exact BranchId and WarehouseId returned by the receipt.
- Organization receipt OwnerAccountId equals the IdentityAccess AccountId. The assignment subject and resource IDs match the receipt exactly.
- The expected receipt/resource tuple is complete and there are no duplicate or conflicting initial resources/assignments for this SetupOperationId.
- Receipt owner, step/contract version, InstallationId, SetupOperationId, fingerprint and commit timestamp match the persisted Platform projection.

The Organization module remains authoritative for what constitutes ACTIVE, current assignment and valid resource state. The verifier must consume typed owner-owned evidence; it must not invent status strings or issue cross-module writes. If the Organization contracts do not expose one of these required facts, that contract gap must be resolved by Organization before Section 7 can pass.

### 3.3 Accounting FiscalPeriod

Verify the authoritative Accounting receipt and FiscalPeriod read-back:

- The receipt matches the same InstallationId + SetupOperationId and the exact FiscalPeriodId persisted in the Platform projection.
- The FiscalPeriod exists in Accounting storage and its persisted Gregorian StartsOn/EndsOn match the selected Jalali year through the accepted PersianCalendar conversion.
- Its initial status and version match the Accounting-owned initial-period contract (the current chain specifies initial Open state/version 1).
- The period has not been deleted, replaced, closed or otherwise changed before the finalization barrier.
- No duplicate initial period or conflicting receipt exists for the same operation/installation.

Accounting owns these semantics and provides the authoritative read. Organization does not write or validate Accounting tables; Platform does not create or repair the period.

### 3.4 Cross-module and lifecycle consistency

All three module receipts must be a contiguous, unique owner-owned prefix in the exact accepted order:

`OwnerBound → OrganizationCreated → InitialFiscalPeriodCreated`

All share the same InstallationId + SetupOperationId. All cross-module IDs match. Payload fingerprints and contract versions must equal the corresponding accepted request/receipt evidence. No PendingStep, OutcomeUnknown or unresolved RecoveryRequired state may remain.

Any missing, duplicate, unavailable, stale, corrupt, non-authoritative or conflicting evidence blocks finalization and preserves the existing state for explicit recovery. No synthetic receipt, best-effort status guess, resource recreation or destructive compensation is permitted.

## 4. Platform Completed finalization barrier

Only the Platform completion finalizer may create the terminal Completed receipt/state. It must:

1. Load the latest durable lifecycle Version and verify no pending attempt/recovery marker exists.
2. Request the three authoritative owner proofs and validate every condition in §3.
3. Re-check the expected lifecycle Version and exact SetupOperationId immediately before the terminal write.
4. Append the Platform-owned Completed receipt with server-generated UTC completion time and immutable evidence references/fingerprint; atomically persist the terminal state with expected-version concurrency.
5. Read the stored state and terminal receipt back from the durable store and validate the exact InstallationId, SetupOperationId, all three owner receipts, final Version and CompletedAtUtc.
6. Return success only after durable read-back passes.

The finalizer must be idempotent: a repeated request after valid Completed returns the exact existing terminal result. A conflicting second completion, changed evidence or stale Version fails closed. Completed is immutable and cannot be demoted, cleared or regenerated by ordinary Wizard/installer repair.

The finalizer does not start a normal Login session. Completion is not authentication.

## 5. Wizard closure and application Login route

After the finalizer confirms durable Completed:

- Disable all Wizard submit/recovery controls and prevent any new setup command.
- Close the Wizard window and transfer application ownership to the normal Login window. Do not instantiate Dashboard during this transition.
- The Login window authenticates with the existing IdentityAccess HTTP Login endpoint and the current configured HTTPS API base URL. It must use a stable per-process ClientInstanceId and the existing server-side rate-limit/session-capacity behavior.
- Clear the password input after each attempt. Keep the opaque access token only in process memory; never persist it in settings, files, registry, command line or logs.
- The Login result must be complete and valid (access token + lease expiry). If MustChangePassword is true, the ordinary password-change flow must complete and a fresh Login is required before Dashboard.
- Show Dashboard/MainWindow only after successful IdentityAccess Login. The resulting authenticated session context must be supplied to MainWindow and subsequent API clients; no hidden second login inside Persons is allowed.
- Logout/revocation must occur on explicit logout and orderly application close, using the existing IdentityAccess logout endpoint. An expired/revoked session must not leave the UI in an authenticated state.

If completion cannot be verified or Login fails, remain at a non-Dashboard blocked/retry state. Never fall back to Dashboard.

## 6. Startup routing and no-reentry rule

At every application launch, a single fail-closed startup router must classify the machine's setup state before showing any business window:

| Durable state | Required route |
|---|---|
| No valid initialized installation state on a genuinely new installation, with exact installer bootstrap proof | First-Run Wizard |
| Incomplete valid setup or recoverable pending operation | Existing Wizard/recovery continuation for the same SetupOperationId |
| RecoveryRequired, corrupt, mismatched, unsupported or unavailable authoritative state | Non-business recovery/blocked state; never Dashboard or Login as a substitute for proof |
| Completed with a matching valid Platform terminal receipt and all owner evidence still valid | Normal Login |
| Completed with contradictory/missing owner evidence | Blocked recovery/security state; do not reopen first-Owner creation |

Static `ShowWizard` is only an installer/setup-mode hint; it is not authority to bypass durable lifecycle classification. A completed installation must ignore any stale ShowWizard flag and must never show the first-run form again.

The Wizard must not be re-enterable through direct window creation, command-line flags, deep links, retry buttons or a later launch once Completed is committed. A second owner creation is prohibited. Installer Repair/Update preserves the exact InstallationId, SetupOperationId, receipts and terminal state; it cannot reset Completed or reissue the first-run flow.

The Dashboard shell itself must require a valid authenticated session context. It must not be possible to instantiate/show business navigation with a null, expired, revoked or unverified session. Closing the Wizard before Completed must not trigger the current default-to-Dashboard path.

## 7. Required PR split and dependency order

### PR A — Authoritative completion readiness verifier

Implement the typed cross-module read-only verifier for Owner account/binding state, Organization resources and both initial Owner assignments, Accounting FiscalPeriod persistence, receipt identity/fingerprint, and cross-module consistency. No terminal write and no UI routing in this PR.

Depends on Section 6 PRs #218–#221 and the real owner-side durable receipt readers. The Accounting chain #213–#216 and Organization durable persistence/receipt work must pass their respective approval and migration gates.

### PR B — Platform Completed finalizer

Implement the single Platform-owned finalization use case over the Section 6 lifecycle store. It calls PR A's verifier and writes the immutable Completed receipt/state with CAS, idempotency and durable read-back. It does not create Login sessions or open Dashboard.

Depends on PR A and the completed Section 6 store/coordinator.

### PR C — Global Login and authenticated Dashboard session

Add the dedicated WPF Login window/session coordinator using the existing IdentityAccess Login API. Make MainWindow require a valid session context, move the current Persons workspace off its private Login flow, share the same in-memory token/API client, and retain logout/password-change rules. No startup Wizard re-entry logic is included here.

Depends on the accepted first-run contract and the existing IdentityAccess login/API contracts; integration with completion is gated on PR B.

### PR D — Startup router, terminal Wizard close and no-reentry E2E

Replace the binary Wizard-or-Dashboard branch with a fail-closed startup state machine; wire PR B completion to PR C Login; suppress Wizard permanently after Completed; and add Windows WPF automation/service/installer restart proofs for startup, Login, session, logout and no-reentry behavior.

Depends on PRs A–C and Section 6 evidence. No production Go-Live is implied.

## 8. Required acceptance evidence

- Owner account enabled/locked state and immutable installation binding are read from authoritative IdentityAccess stores.
- Organization root/unit/Branch/default Warehouse and exact Branch/Warehouse Owner assignments are read from Organization's committed transaction and receipt.
- Accounting initial FiscalPeriod is read from its actual persisted record and receipt; Jalali inclusive date conversion and initial state/version match the chosen year.
- All receipts share the exact operation identity; resource cross-references match; no pending/recovery marker remains.
- Completed terminal write is idempotent, CAS-protected, immutable and verified by durable read-back.
- Incomplete/corrupt/mismatched state can never expose Dashboard.
- After Completed, normal Login appears; invalid credentials, locked/disabled owner, API outage or expired session cannot display Dashboard.
- Successful Login alone opens MainWindow; Password-change-required accounts must complete the mandatory flow and re-login.
- Logout revokes server session; application close attempts logout; a fresh process always starts at Login after Completed.
- Stale ShowWizard flag, repair/update, restart, direct Wizard invocation and old session/token cannot reopen Wizard or bypass Login.
- Exact-head Windows UI automation and installer/API service E2E tests plus required portable repository CI pass. Independent review and separate Product Owner acceptance are required on exact final SHAs.

## 9. Explicit exclusions

No additional Wizard inputs/pages; no change to the accepted six-input contract; no new DB/schema/migration; no SQL/DDL or grants; no per-module tables written by Platform; no fabricated business data; no auto-login; no persisted bearer token; no second owner; no Dashboard before successful Login; no Runtime/G1/LAN/production apply, release or Go-Live authorization.

**END — MDGSM-FIRST-RUN-WIZARD-COMPLETION-AND-LOGIN-001 v0.1**
