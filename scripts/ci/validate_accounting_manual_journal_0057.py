#!/usr/bin/env python3
"""Static integrity gate for Accounting Manual Journal Migration 0057."""
from __future__ import annotations

import argparse
import hashlib
import re
import sys
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--repo-root', type=Path, default=Path(__file__).resolve().parents[2])
ROOT = parser.parse_args().repo_root.resolve()


def fail(message: str) -> None:
    print(f"Manual Journal 0057 validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def read(path: str) -> str:
    target = ROOT / path
    if not target.is_file():
        fail(f"required file missing: {path}")
    return target.read_text(encoding="utf-8")


migration_path = "database/migrations/0057_manual_journal_lifecycle.sql"
migration_file = ROOT / migration_path
migration = read(migration_path)
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")
runtime_grants = read("database/operations/accounting-first-run-runtime-role-grants.sql")
proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql"
proof = read(proof_path)
manual_runner = read("scripts/ci/test_accounting_manual_journal_0057.sh")
finance_runner = read("scripts/ci/test_accounting_finance_7d.sh")
coa_concurrency_fixtures = {
    "0037": read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0037-concurrency-first.sql"),
    "0038": read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-first.sql"),
    "0039": read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0039-concurrency-first.sql"),
}
coa_concurrency_runners = {
    "0037": read("scripts/ci/test_accounting_coa_0037.sh"),
    "0038": read("scripts/ci/test_accounting_coa_0038.sh"),
    "0039": read("scripts/ci/test_accounting_coa_0039.sh"),
}

digest = hashlib.sha256(migration_file.read_bytes()).hexdigest()
row_pattern = r"^\|\s*0057\s*\|\s*`" + re.escape(migration_path) + r"`\s*\|[^\n]*$"
rows = re.findall(row_pattern, registry, re.MULTILINE)
if (len(rows) != 1 or "VERIFIED_DISPOSABLE" not in rows[0] or "PR #314" not in rows[0] or
        "e49699f3708c7f0048b0f02192b7b55c33d0d26e" not in rows[0] or "NO PRODUCTION APPLY" not in rows[0] or digest not in rows[0]):
    fail("Migration 0057 registry row must pin its merged, disposable-verified state and current SQL SHA-256.")
hash_rows = re.findall(r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$", manifest, re.MULTILINE)
if hash_rows != [digest]:
    fail("Migration 0057 requires exactly one current SHA256SUMS entry.")

required_sql = (
    "CREATE TABLE accounting.manual_account_authorizations",
    "CREATE TABLE accounting.manual_journal_command_receipts",
    "CREATE TABLE accounting.manual_journal_history",
    "posting_origin='MANUAL_JOURNAL'",
    "manual_document_reference",
    "manual_parent_journal_id",
    "CREATE FUNCTION accounting.record_manual_account_authorization(",
    "CREATE FUNCTION accounting.create_manual_journal(",
    "CREATE FUNCTION accounting.update_manual_journal_draft(",
    "CREATE FUNCTION accounting.finalize_manual_journal(",
    "CREATE FUNCTION accounting.get_manual_journal(",
    "CREATE FUNCTION accounting.list_manual_journals(",
    "CREATE FUNCTION accounting.list_manual_journal_accounts(",
    "manual_journal_assert_deferred_balance",
    "opening_balance_check_deferred_journal_balance()",
    "ManualJournalCreated",
    "ManualJournalDraftUpdated",
    "ManualJournalFinalized",
    "ManualJournalCorrectionCreated",
    "ManualJournalReversalCreated",
    "ManualAccountAuthorizationRecorded",
    "FiscalPeriodCreated",
    "FiscalPeriodClosed",
    "FiscalPeriodReopenRequested",
    "FiscalPeriodReopenApproved",
    "FiscalPeriodReopenRejected",
    "FiscalPeriodReopened",
    "identity.has_live_account_permission",
    "accounting.resolve_actor_organization_id",
    "FOR UPDATE",
    "CONTROL_ONLY",
    "110809",
    "ALTER FUNCTION accounting.create_manual_journal",
    "ALTER FUNCTION accounting.update_manual_journal_draft",
    "ALTER FUNCTION accounting.finalize_manual_journal",
    "REVOKE ALL ON FUNCTION",
    "REVOKE ALL ON TABLE accounting.manual_account_authorizations",
    "REVOKE ALL ON TABLE accounting.manual_account_authorizations,",
)
for token in required_sql:
    if token not in migration:
        fail(f"Migration 0057 is missing required database/security invariant: {token}")

if "INSERT INTO accounting.manual_account_authorizations" not in migration:
    fail("Migration must expose the Owner command but no account is to be seeded ALLOW.")
verify_block = migration.split("DO $verify$", 1)[1].split("$verify$;", 1)[0]
if "count(*) FROM accounting.manual_account_authorizations)<>0" not in verify_block:
    fail("Migration must verify zero seeded Manual account ALLOW/BLOCK authorizations.")
if "count(*) FROM accounting.coa_account_channel_dispositions" not in verify_block or "<>81" not in verify_block:
    fail("Migration must preserve all 81 blocked Manual Journal dispositions.")
if re.search(r"UPDATE\s+accounting\.coa_account_channel_dispositions", migration, re.IGNORECASE):
    fail("Migration must not mutate immutable Migration 0054 channel dispositions.")
if re.search(r"GRANT\s+(?:SELECT|INSERT|UPDATE|DELETE|TRUNCATE|ALL).*ON\s+(?:TABLE\s+)?accounting\.(?:journals|journal_lines)", migration, re.IGNORECASE):
    fail("Runtime must not receive direct Journal/JournalLine table DML.")
if "GRANT EXECUTE ON FUNCTION" not in runtime_grants or "TO mdgsm_runtime;" not in runtime_grants:
    fail("The post-migration Runtime ACL script must grant only the scoped SECURITY DEFINER command/query boundary.")
if "TO mdgsm_runtime;" in migration:
    fail("Migration 0057 must not assume the Runtime role exists before post-migration provisioning.")
if "record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text)" not in migration:
    fail("Owner account authorization function must be included in the Runtime EXECUTE grant list.")
if "opening_balance_guard_journal_insert()" not in migration or "opening_balance_guard_journal_update()" not in migration:
    fail("Existing canonical Journal guards must be extended rather than replaced with a parallel ledger.")

# Existing M0050/M0053/M0055 event vocabulary must remain accepted.
for event in (
    "OpeningBalanceDocumentCreated",
    "OpeningBalanceDocumentFinalized",
    "OpeningBalanceDocumentCorrected",
    "OpeningBalanceDocumentReversed",
    "GeneralPostingJournalCreated",
    "GeneralPostingJournalFinalized",
    "GeneralPostingJournalReversed",
    "FiscalPeriodCreated",
    "FiscalPeriodClosed",
    "FiscalPeriodReopenRequested",
    "FiscalPeriodReopenApproved",
    "FiscalPeriodReopenRejected",
    "FiscalPeriodReopened",
):
    if f"'{event}'" not in migration:
        fail(f"Migration 0057 accidentally drops a pre-existing audit/outbox event: {event}")

if "DO $guard_extensions$" not in migration or "pg_get_functiondef" not in migration:
    fail("Manual Journal branches must safely extend the canonical M0050/M0053 trigger functions.")
if "manual_journal_assert_deferred_balance(v_journal_id)" not in migration:
    fail("The canonical M0053 deferred balance trigger must route MANUAL_JOURNAL to its own invariant.")
deferred_trigger = migration.split("CREATE FUNCTION accounting.manual_journal_deferred_balance_trigger()", 1)[1].split(
    "CREATE FUNCTION accounting.manual_journal_guard_history_insert()", 1)[0]
if "SECURITY DEFINER" not in deferred_trigger or "SET search_path=pg_catalog,accounting" not in deferred_trigger:
    fail("The COMMIT-time Manual balance trigger must execute under the restricted schema owner with a fixed search_path.")
finalize_fn = migration.split("CREATE FUNCTION accounting.finalize_manual_journal(", 1)[1].split(
    "CREATE FUNCTION accounting.list_manual_journal_accounts(", 1)[0]
if "finance.voucher.reverse" not in finalize_fn or "finance.voucher.post" not in finalize_fn or "v_journal.journal_kind='REVERSAL'" not in finalize_fn:
    fail("Finalization must use finance.voucher.reverse for reversal Journals and finance.voucher.post for ordinary/correction Journals.")
if "p_line.debit_irr<=0" not in migration or "p_line.credit_irr<=0" not in migration:
    fail("Manual Journal line insertion must respect the current account NormalBalance.")
if "d.normal_balance='DEBIT' AND l.debit_irr>0" not in migration or "d.normal_balance='CREDIT' AND l.credit_irr>0" not in migration:
    fail("Manual finalization must recheck account NormalBalance against every stored line.")

# Disposable PostgreSQL proof must roll back all account/Journals/Owner decision fixtures.
for token in (
    "MDGSM_DISPOSABLE_TEST_DB",
    "BEGIN;",
    "ROLLBACK;",
    "SET CONSTRAINTS ALL IMMEDIATE",
    "accounting.create_manual_journal",
    "accounting.update_manual_journal_draft",
    "accounting.finalize_manual_journal",
    "accounting.record_manual_account_authorization",
    "accounting.get_manual_journal",
    "accounting.list_manual_journal_accounts",
    "Manual Journal accepted an account without a manual authorization",
    "Manual Journal accepted prohibited account 110809",
    "stale expected version",
    "Manual Journal command accepted a changed payload",
    "Manual Journal accepted a second reversal",
    "TRUNCATE accounting.manual_journal_command_receipts",
    "accounting.close_fiscal_period",
    "An open Manual Journal Draft must block FiscalPeriod close",
    "Manual Journal finalized an unbalanced Debit/Credit total",
    "Rejected unbalanced finalization left a partial status/version/receipt mutation",
    "Reversal lines are not the exact debit/credit inverse",
    "manual_journal_concurrency_setup",
    "mdgsm_ci_manual_journal_0057_concurrency_fixture",
):
    if token not in proof:
        fail(f"PostgreSQL 18 disposable proof is missing required scenario: {token}")
if proof.count("FOR v_org_period_count IN 1..2") != 1:
    fail("PostgreSQL proof must execute two exact account-authorization decision cases.")
if (
    "WHERE channel='MANUAL_JOURNAL' AND disposition<>'BLOCKED'" not in proof
    or "JOIN accounting.coa_account_channel_dispositions c" not in proof
    or "c.definition_version=d.definition_version" not in proof
    or "c.channel='MANUAL_JOURNAL'" not in proof
    or "c.disposition='BLOCKED'" not in proof
    or ")<>81" not in proof
):
    fail("PostgreSQL proof must verify all historical Manual dispositions stay BLOCKED and exactly 81 current-version Manual rows remain BLOCKED.")
if "ROLLBACK;" not in proof.split("DO $proof$", 1)[1]:
    fail("PostgreSQL proof must retain an explicit default rollback path.")
if "COMMIT;" not in proof or r"\if :{?manual_journal_commit_fixture}" not in proof:
    fail("PostgreSQL proof may commit only behind the explicit disposable-fixture psql switch.")
for token in (
    "FullyQualifiedName~ManualJournalLifecycleServiceTests",
    "manual-journal-lifecycle-unit.trx",
    "manual_journal_commit_fixture=1",
    "mdgsm.manual_journal_concurrency_setup='on'",
    "pg_sleep(2)",
    "FINALIZED REPLAYED",
    "idempotency payload conflict",
):
    if token not in manual_runner:
        fail(f"Disposable PostgreSQL runner is missing the actual two-session Finalize race: {token}.")
if finance_runner.find("test_accounting_manual_journal_0057.sh") < finance_runner.find("run_finance_7d_acceptance.py"):
    fail("Manual Journal committed concurrency proof must run after all baseline Finance acceptance tests.")

for version, fixture in coa_concurrency_fixtures.items():
    if (
        "JOIN accounting.coa_account_channel_dispositions c" not in fixture
        or "c.definition_version=d.definition_version-1" not in fixture
        or "c.disposition" not in fixture
    ):
        fail(f"COA {version} concurrency fixture must append both version-bound channel dispositions.")
    runner = coa_concurrency_runners[version]
    if '"81|81|162"' not in runner or "disposition<>'BLOCKED'" not in runner:
        fail(f"COA {version} runner must assert 81 current Manual + 81 current Automatic BLOCKED rows and all history remains blocked.")

if (
    "INSERT INTO accounting.coa_account_channel_dispositions" not in proof
    or "c.definition_version=v_old_definition_version" not in proof
    or "v_new_definition_version" not in proof
    or "disposition='BLOCKED')<>2" not in proof
):
    fail("Manual Journal CONTROL_ONLY fixtures must carry both exact-version BLOCKED channels; Owner ALLOW must remain separate.")

contracts = read("src/Modules/Accounting/Contracts/ManualJournalContracts.cs")
application = read("src/Modules/Accounting/Application/ManualJournalLifecycleService.cs")
store = read("src/Modules/Accounting/Infrastructure/PostgresManualJournalPersistenceStore.cs")
registration = read("src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs")
api = read("src/Host/Api/Accounting/AccountingManualJournalEndpoints.cs")
program = read("src/Host/Api/Program.cs")
client = read("src/Host/Client/ManualJournalApiClient.cs")
desktop_connection = read("src/Host/Desktop/DesktopApiConnection.cs")
desktop_ui = read("src/Host/Desktop/ManualJournalWindow.xaml.cs")
desktop_xaml = read("src/Host/Desktop/ManualJournalWindow.xaml")
main_window = read("src/Host/Desktop/MainWindow.xaml.cs")
client_project = read("src/Host/Client/MDGsm.Host.Client.csproj")
desktop_project = read("src/Host/Desktop/MDGsm.Desktop.csproj")

for token in ("ManualJournalCreateRequest", "ManualJournalDraftUpdateRequest", "ManualJournalFinalizeRequest",
              "ManualAccountAuthorizationRequest", "ManualJournalAccountOption"):
    if token not in contracts:
        fail(f"Manual Journal API contract is missing {token}.")
for token in ("IManualJournalLifecycleService", "IdempotencyKey(", "SHA256.HashData", "ValidateLine",
              "ListAuthorizedAccountsAsync"):
    if token not in application:
        fail(f"Manual Journal application boundary is missing {token}.")
for token in ("accounting.create_manual_journal", "accounting.update_manual_journal_draft",
              "accounting.finalize_manual_journal", "accounting.get_manual_journal",
              "accounting.list_manual_journals", "accounting.record_manual_account_authorization",
              "accounting.list_manual_journal_accounts"):
    if token not in store:
        fail(f"PostgreSQL persistence store is not wired to {token}.")
if "IManualJournalLifecycleService, ManualJournalLifecycleService" not in registration:
    fail("Manual Journal application service is not registered in Accounting DI.")
for route in (
    "/api/v1/accounting/manual-journals",
    "/api/v1/accounting/manual-journals/{journalId:guid}",
    "/api/v1/accounting/manual-journals/{journalId:guid}/draft",
    "/api/v1/accounting/manual-journals/{journalId:guid}/finalize",
    "/api/v1/accounting/manual-account-authorizations",
    "/api/v1/accounting/manual-journal-accounts",
):
    if route not in api:
        fail(f"Secured Manual Journal API route is missing: {route}.")
if "EvaluateCurrentPermissionInTransactionAsync" not in api or "identity.has_live_account_permission" in migration:
    # Live-session SQL check is deliberately in the SECURITY DEFINER routines,
    # while the API evaluates the same permission in the same Npgsql transaction.
    if "EvaluateCurrentPermissionInTransactionAsync" not in api or "identity.has_live_account_permission" not in migration:
        fail("Manual Journal must recheck a live IdentityAccess session in both API and PostgreSQL command boundary.")
if "app.MapAccountingManualJournals();" not in program:
    fail("Manual Journal API endpoints are not mapped by the API host.")
if "PostgresManualJournalPersistenceStore" not in registration:
    fail("Manual Journal PostgreSQL store is not registered.")
if "ManualJournalApiClient = new ManualJournalApiClient(httpClient)" not in desktop_connection:
    fail("Desktop authenticated session does not provide the Manual Journal API client.")
if "FiscalPeriodApiClient = new FiscalPeriodApiClient(httpClient)" not in desktop_connection:
    fail("Desktop authenticated session does not provide the FiscalPeriod read client.")
if "ManualJournalApiClient" not in client or "Bearer" not in client:
    fail("Desktop client must use the authenticated Bearer API, not direct database access.")
if "MapAccountingManualJournals" not in program or "ACC-001" not in main_window or "new ManualJournalWindow" not in main_window:
    fail("The desktop menu must open the Manual Journal workspace through the authenticated session.")
if "FlowDirection=\"RightToLeft\"" not in desktop_xaml or "FinalizeButton_Click" not in desktop_xaml:
    fail("Manual Journal Desktop view must be RTL and expose the guarded lifecycle actions.")
for token in ("PersianCalendar", "TryParsePersianDate", "ListAuthorizedAccountsAsync",
              "NewJournalButton_Click", "finance.voucher.post", "finance.voucher.reverse", "HasBalancedLines"):
    if token not in desktop_ui:
        fail(f"Manual Journal desktop logic is missing {token}.")
if "MDGsm.Accounting.Contracts.csproj" in client_project or "MDGsm.Accounting.Contracts.csproj" in desktop_project:
    fail("Host.Client and Desktop must not reference Accounting module Contracts directly; use the versioned HTTP wire boundary.")
wire_contracts = (ROOT / "src/Host/Client/AccountingApiContracts.cs").read_text(encoding="utf-8")
wire_tests = (ROOT / "tests/MDGsm.Domain.Tests/Accounting/AccountingClientWireContractTests.cs").read_text(encoding="utf-8")
for contract_type in (
    "FiscalPeriodDto", "ManualJournalLineInput", "ManualJournalCreateRequest",
    "ManualJournalDraftUpdateRequest", "ManualJournalFinalizeRequest",
    "ManualJournalCommandResponse", "ManualJournalListItem", "ManualJournalReadResponse",
    "ManualJournalAccountOption", "ManualAccountAuthorizationRequest",
    "ManualAccountAuthorizationResponse",
):
    if f"record {contract_type}" not in wire_contracts:
        fail(f"Cross-platform Accounting HTTP wire contract is missing {contract_type}.")
if "MDGsm.Accounting.Contracts" not in wire_tests or "MDGsm.Host.Client" not in wire_tests:
    fail("Accounting client wire models must be regression-tested against server-owned Accounting Contracts.")
for linked_client in ("FiscalPeriodApiClient.cs", "ManualJournalApiClient.cs"):
    if f'<Compile Remove="{linked_client}' in client_project or f'..\\Client\\{linked_client}' in desktop_project:
        fail(f"Accounting HTTP API adapter {linked_client} must remain compiled inside Host.Client.")

print("PASS: Migration 0057 registry/checksum, blocked COA baseline, canonical Journal guards, API, desktop and PostgreSQL proof wiring.")
