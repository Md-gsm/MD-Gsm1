#!/usr/bin/env python3
"""Static integrity gate for Accounting Migration 0058 and its public read contract."""
from __future__ import annotations

import hashlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    path = ROOT / relative
    if not path.is_file():
        raise SystemExit(f"FAIL: required 0058 source file is missing: {relative}")
    return path.read_text(encoding="utf-8")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")


migration_path = "database/migrations/0058_accounting_coa_effective_access_read_model.sql"
migration = read(migration_path)
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")
backup_path = "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261229T083000Z_PRE-0058-AUTOMATIC-COUNTS.txt"
read(backup_path)
read(backup_path + ".meta.md")

actual_sha = hashlib.sha256((ROOT / migration_path).read_bytes()).hexdigest()
manifest_rows = [line for line in manifest.splitlines() if line.endswith(f"  {migration_path}")]
require(len(manifest_rows) == 1, "SHA256SUMS.txt must contain exactly one 0058 SQL row.")
require(manifest_rows[0].split("  ", 1)[0] == actual_sha, "Migration 0058 SHA-256 differs from SHA256SUMS.txt.")

registry_rows = [line for line in registry.splitlines() if line.startswith("| 0058 |")]
require(len(registry_rows) == 1, "Migration registry must contain exactly one 0058 row.")
registry_sha = re.search(r"SQL SHA-256 .([0-9a-f]{64}).", registry_rows[0])
require(registry_sha is not None and registry_sha.group(1) == actual_sha, "Migration registry 0058 SQL SHA-256 is stale.")
require("VERIFIED_DISPOSABLE" in registry_rows[0] and "PR #316" in registry_rows[0] and "ef44db55294eae64bb954116311316c130de09bc" in registry_rows[0] and "NO PRODUCTION APPLY" in registry_rows[0], "Migration 0058 must reflect its merged, verified disposable state without production apply.")

required_sql = (
    "CREATE FUNCTION accounting.read_effective_coa_account_access(p_effective_date date)",
    "LANGUAGE plpgsql", "STABLE", "SECURITY DEFINER",
    "SET search_path=pg_catalog,accounting,pg_temp",
    "GRANT USAGE ON SCHEMA accounting TO mdgsm_schema_owner",
    "has_schema_privilege('mdgsm_schema_owner','accounting','USAGE')",
    "ALTER FUNCTION accounting.read_effective_coa_account_access(date) OWNER TO mdgsm_schema_owner",
    "REVOKE ALL ON FUNCTION accounting.read_effective_coa_account_access(date) FROM PUBLIC",
    "v_accounts<>81", "accounting.manual_account_authorizations",
    "manual_auth.account_definition_version=c.definition_version",
    "ORDER BY manual_auth.authorization_version DESC",
    "decision.evidence_status='OWNER_DECISION_RECORDED'",
    "accounting.coa_account_decision_links", "link.account_code=c.account_code",
    "accounting.coa_current_account_canonical_features", "feature.definition_version=c.definition_version",
    "accounting.opening_balance_current_account_eligibility",
    "accounting.coa_event_account_dispositions", "rule.status='ACCEPTED'",
    "source.status='ACTIVE'", "THEN 'EVENT_SCOPED'",
)
for fragment in required_sql:
    require(fragment in migration, f"Migration 0058 is missing SQL guard: {fragment}")

require("CREATE TABLE" not in migration.upper(), "Migration 0058 must remain a read-only projection.")
require(not re.search(r"(?im)^\s*(?:INSERT\s+INTO|UPDATE\s+accounting\.|DELETE\s+FROM\s+accounting\.)", migration),
        "Migration 0058 must not mutate channel authorities or ledger data.")
automatic_case = migration[migration.index("CASE WHEN assessed.automatic_blocker"):migration.index("FROM assessed")]
require("EVENT_SCOPED" in automatic_case and "'ALLOW'" not in automatic_case,
        "Automatic projection must never emit account-wide ALLOW.")
require("candidate.account_code=c.account_code" in migration,
        "Automatic event, rule and validator evaluation must be scoped to candidate events for the same account.")

runtime_grants = read("database/operations/accounting-first-run-runtime-role-grants.sql")
require("GRANT EXECUTE ON FUNCTION accounting.read_effective_coa_account_access(date) TO mdgsm_runtime" in runtime_grants,
        "Runtime is missing the exact 0058 EXECUTE grant.")
for table in (
    "manual_account_authorizations", "opening_balance_account_eligibility",
    "posting_rule_versions", "posting_source_module_registry",
    "coa_account_canonical_feature_evidence", "coa_account_decision_links",
    "coa_decision_evidence",
):
    require(f"has_table_privilege('mdgsm_runtime','accounting.{table}','SELECT')" in runtime_grants,
            f"Runtime negative SELECT ACL is not checked for {table}.")

proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-effective-access-0058-proof.sql")
for fragment in (
    "SET ROLE mdgsm_runtime", "read_effective_coa_account_access(current_date)",
    "v_rows<>81", "v_unique_accounts<>81", "account_code='110809'",
    "v_opening_allowed NOT IN (0,2)", "v_opening_fixture_allowed<>v_opening_allowed",
    "MDGSM-TEST-ONLY-OPENING", "disposable PostgreSQL 18 integration fixture",
    "('1101','2101')",
    "has_function_privilege", "manual_account_authorizations",
    "opening_balance_account_eligibility", "posting_rule_versions", "posting_source_module_registry",
):
    require(fragment in proof, f"PostgreSQL 18 proof is missing assertion: {fragment}")

contracts = read("src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs")
service = read("src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs")
store = read("src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs")
endpoint = read("src/Host/Api/Accounting/AccountingChartOfAccountsEndpoints.cs")
wire_models = read("src/Host/Client/ChartOfAccountsApiModels.cs")
wire_client = read("src/Host/Client/ChartOfAccountsApiClient.cs")
desktop = read("src/Host/Desktop/ChartOfAccountsWindow.xaml.cs")

require("ChartOfAccountsEffectiveAccessDto" in contracts and "DateOnly? EffectiveDate" in contracts,
        "Server query contract must carry the effective date and channel DTOs.")
require('"ChartOfAccounts/2.2"' in service and "ValidateEffectiveAccess" in service,
        "Server query service must emit and validate ChartOfAccounts/2.2.")
require("read_effective_coa_account_access(@effective_date)" in store and
        "access.definition_version=c.definition_version" in store and "NpgsqlDbType.Date" in store,
        "PostgreSQL store must join by exact version and bind the evaluation date.")
require('private const string ReadPermission = "finance.read"' in endpoint and
        "IsolationLevel.RepeatableRead" in endpoint and "DateOnly.TryParseExact" in endpoint,
        "COA API must retain live finance.read RepeatableRead and strict date parsing.")
require("ChartOfAccountsEffectiveAccessDto" in wire_models and '"ChartOfAccounts/2.2"' in wire_client,
        "Client contract must use the ChartOfAccounts/2.2 wire model.")
require('access.Automatic.Status is not ("BLOCKED" or "EVENT_SCOPED")' in wire_client,
        "Client must reject account-wide Automatic ALLOW.")
for channel in ("Manual Journal", "Opening Balance", "Automatic Posting"):
    require(channel in desktop, f"Desktop card is missing the {channel} effective status.")
require("EffectiveDatePicker" in read("src/Host/Desktop/ChartOfAccountsWindow.xaml"),
        "Desktop must expose the effective-date selector.")

finance_script = read("scripts/ci/test_accounting_finance_7d.sh")
require("test_accounting_coa_access_0058.sh" in finance_script, "Finance 7D must execute the 0058 PostgreSQL 18 proof.")
read("scripts/ci/test_accounting_coa_access_0058.sh")
read("scripts/ci/Test-AccountingCoa0058Checksum.ps1")
windows_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
require("Test-AccountingCoa0058Checksum.ps1" in windows_runner and
        "chart-of-accounts-effective-access-0058-proof.sql" in windows_runner,
        "Windows PostgreSQL 18 runner must execute the 0058 checksum and Runtime ACL proofs.")

print(f"PASS: Accounting Migration 0058 static contract, registry SHA {actual_sha}, channel gates, Runtime ACL and Linux/Windows proof wiring.")
