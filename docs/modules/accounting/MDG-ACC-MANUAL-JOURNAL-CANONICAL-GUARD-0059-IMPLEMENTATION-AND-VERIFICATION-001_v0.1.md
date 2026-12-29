# Migration 0059 — Manual Journal Canonical Evidence Guards

**Status:** Implemented; PostgreSQL 18 disposable proofs passed on the original PR #317 head; full CI rerun pending on the synchronized head  
**Implementation branch:** `accounting/manual-journal-canonical-guard-0059-20261229`  
**Base:** PR #316 merged to `main` at `ef44db55294eae64bb954116311316c130de09bc`; PR #317 is being synchronized onto that base  
**Migration:** `database/migrations/0059_accounting_manual_journal_canonical_evidence_guards.sql`

## Purpose

Migration 0058 exposes the effective Manual channel state only when the latest exact-definition Migration 0057 authorization is backed by recorded Product Owner decision evidence, an exact account-to-decision link and all seven required version-bound Canonical features. Migration 0057's write-time authorization and Journal guards predate that complete projection predicate. Migration 0059 closes that gap without editing either prior migration.

## Additive database boundary

Migration 0059 adds one shared SECURITY DEFINER assertion owned by the restricted `mdgsm_schema_owner`, with a fixed `pg_catalog,accounting,pg_temp` search path. It reads the same sources already used by Migration 0058:

- The immutable AccountId/AccountCode registry and exact current AccountDefinition version.
- Active, CONTROL_ONLY, leaf status, compatible effective dates and the existing subledger/tax boundary.
- The exact Product Owner decision evidence row, including evidence status, SHA-256 and locator.
- The exact `coa_account_decision_links` tuple for AccountCode + DecisionRef + DecisionVersion.
- The seven current feature rows `AccountClass`, `Nature`, `NormalBalance`, `EffectiveFrom`, `EffectiveTo`, `SubledgerContract` and `TaxModeConstraint`, including exact canonical values, expected feature state and source evidence lineage.

Three additive triggers invoke the assertion at the mutation boundaries:

The shared assertion takes the exact two-key advisory lock used by Migration 0037 (`hashtext(AccountCode), 370037`) before reading the registry/current AccountDefinition and Canonical feature state. This makes the read stable against a concurrent append of a newer account-definition version. Callers acquire the Migration 0057 account+definition authorization lock first; Finalize acquires every such key in sorted order, then every COA append key in sorted AccountCode order. The shared assertion's repeated COA lock acquisition is transaction-reentrant.

Three additive triggers invoke the assertion at the mutation boundaries:

1. **Manual authorization insert:** an ALLOW is rejected unless all exact-version Canonical evidence and account-decision linkage already exist. A BLOCK remains appendable as a safety denial.
2. **JournalLine insert:** each non-Reversal Manual Journal line first takes the same AccountCode+DefinitionVersion advisory lock used by Migration 0057 ALLOW/BLOCK commands, then the shared assertion takes the Migration 0037 COA append lock before binding current definition/evidence and the latest effective authorization.
3. **Draft-to-Finalized transition:** every line is rechecked at finalization. The same account+definition advisory lock used by Migration 0057 authorization inserts is acquired for each Manual Journal line before reading its latest authorization; at Finalize, all account+definition locks are acquired in sorted order, followed by COA append locks in sorted account-code order. The shared assertion then reuses those held COA locks. This serializes ALLOW/BLOCK changes and definition appends while avoiding cross-account lock-order deadlocks.

Reversal is deliberately excluded from new account authorization: the Migration 0057 exact-inverse Reversal contract remains the governing path. Correction and ordinary Manual Journal finalization remain subject to the new evidence requirement.

## Preserved boundaries

- Migration 0057 and Migration 0058 remain byte-identical.
- All 81 Migration 0054 Manual Journal dispositions remain immutable BLOCKED until a distinct, exact-version Product Owner decision is recorded.
- Migration 0059 seeds no Manual ALLOW/BLOCK authorization, no account, Journal, JournalLine, source event, Posting Rule, source validator or financial document.
- Opening Balance continues to use its sole Migration 0050 authority.
- Automatic Posting remains governed by Migration 0053 event/line-specific rules and validators.
- No Runtime EXECUTE grant, source-table SELECT, Journal DML grant or broad Runtime access is added.
- No production apply, Posting Release, credentials or Go-Live is authorized.

## PostgreSQL 18 disposable proof plan

The existing Manual Journal lifecycle proof is extended with two negative command-path cases:

- Recorded Product Owner decision exists, but its exact account-decision link is missing: Manual ALLOW must fail.
- Exact link exists, but the account's NormalBalance feature is BLOCKED: Manual ALLOW must fail.

The positive fixture links the two actual Journal line accounts to the exact decision and continues through Draft, balanced line insertion, finalization and the existing Reversal/Correction lifecycle. All fixture data remains in the explicitly marked disposable database and the SQL proof rolls the fixture transaction back.

A separate Migration 0059 proof checks that all three triggers are installed and enabled, all helper/trigger functions are SECURITY DEFINER under `mdgsm_schema_owner` with a fixed search path, PUBLIC and `mdgsm_runtime` cannot execute internal functions, Runtime cannot directly SELECT source evidence, and all 81 Manual channel dispositions remain BLOCKED.

## Verification record

The original PR #317 head `1452328083e4022f1678d8459df4739ff2ea458d` completed all 11 associated GitHub Actions workflow runs successfully. The successful runs included Finance 7D Acceptance Evidence, O-20 Database Security Gates, Persons Module Gates (including Linux and Windows PostgreSQL migrations), Windows Installer + API Service Integration, O-46 signed maintenance and PostgreSQL executor proofs on Linux/Windows, Windows durable Journal recovery, Project Charter Owner Gate and CodeQL.

The Migration 0059 PostgreSQL 18 Linux/Windows disposable positive/negative business-path, trigger/ACL, migration replay and changed-checksum checks were successful on that original head. A subsequent deep concurrency review found that the shared assertion's comment claimed Migration 0037 append serialization without actually acquiring its advisory key. The current patch adds that exact lock before the current-definition read and adds a PostgreSQL lock-catalog assertion to the disposable proof. The original-head evidence predates this hardening and does not verify it; the final refreshed head must pass the full required CI suite again. Until that rerun completes, the refreshed head is not considered verified.

## Acceptance criteria

- Application-owned migration runner applies 0059 exactly once and then replays with zero new migrations.
- Source SQL SHA-256 matches the migration ledger, registry and `SHA256SUMS.txt`; changing the disposable ledger witness is rejected.
- PostgreSQL 18 Linux and Windows proofs pass on the same exact synchronized PR head; prior-head success is retained only as historical evidence.
- Missing decision link and incomplete Canonical evidence cannot produce Manual ALLOW.
- Positive exact-version evidence still supports the two authorized test accounts; finalization rechecks each line.
- Reversal still obeys the Migration 0057 exact-inverse invariant.
- Runtime receives no new direct source-table ACL or internal helper EXECUTE.
- Migration 0057/0058 SQL and 81/81 blocked Manual channel dispositions remain unchanged.
- Full CI is green and independent supervisor approval is recorded on the refreshed exact head.

