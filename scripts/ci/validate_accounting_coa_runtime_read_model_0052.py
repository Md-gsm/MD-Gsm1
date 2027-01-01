#!/usr/bin/env python3
"""Static contract validation for Accounting COA read-only projection Migration 0052."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path


def read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        raise RuntimeError(f"Required Accounting COA 0052 file is missing: {relative}")
    return path.read_text(encoding="utf-8")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    root = args.repo_root.resolve()

    migration_path = "database/migrations/0052_accounting_coa_runtime_read_model.sql"
    grant_path = "database/operations/accounting-first-run-runtime-role-grants.sql"
    registry_path = "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"
    manifest_path = "SHA256SUMS.txt"
    store_path = "src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs"
    app_path = "src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs"
    api_path = "src/Host/Api/Accounting/AccountingChartOfAccountsEndpoints.cs"
    middleware_path = "src/Host/Api/Security/SessionAuthenticationMiddleware.cs"
    client_path = "src/Host/Client/ChartOfAccountsApiClient.cs"
    contract_path = "src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs"
    wire_model_path = "src/Host/Client/ChartOfAccountsApiModels.cs"
    window_path = "src/Host/Desktop/ChartOfAccountsWindow.xaml.cs"
    integration_path = "tests/MDGsm.Domain.Tests/Accounting/ChartOfAccountsPostgresIntegrationTests.cs"
    proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-runtime-read-privileges-0052-proof.sql"
    checksum_test_path = "scripts/ci/Test-AccountingCoa0052Checksum.ps1"

    migration = read(root, migration_path)
    grants = read(root, grant_path)
    registry = read(root, registry_path)
    manifest = read(root, manifest_path)
    store = read(root, store_path)
    application = read(root, app_path)
    api = read(root, api_path)
    middleware = read(root, middleware_path)
    client = read(root, client_path)
    contracts = read(root, contract_path)
    wire_models = read(root, wire_model_path)
    window = read(root, window_path)
    integration = read(root, integration_path)
    proof = read(root, proof_path)
    checksum_test = read(root, checksum_test_path)

    sql_sha = hashlib.sha256((root / migration_path).read_bytes()).hexdigest()
    require(f"{sql_sha}  {migration_path}" in manifest,
            "SHA256SUMS.txt does not contain the exact Migration 0052 SQL digest.")
    registry_rows = [line for line in registry.splitlines() if line.startswith("| 0052 |")]
    require(len(registry_rows) == 1, "The migration registry must contain exactly one Migration 0052 row.")
    require(f"SQL SHA-256 `{sql_sha}`" in registry_rows[0],
            "Migration 0052 registry digest does not match the SQL bytes.")
    require("VERIFIED_DISPOSABLE" in registry_rows[0] and "PR #306" in registry_rows[0] and "e2a8acdacbc371dbcabfe02c68fabb161b94ba53" in registry_rows[0] and "NO PRODUCTION APPLY" in registry_rows[0],
            "Migration 0052 must reflect its merged, verified disposable state without production apply.")

    for marker in (
        "CREATE VIEW accounting.coa_current_chart_of_accounts",
        "WITH (security_barrier=true)",
        "REVOKE ALL ON TABLE accounting.coa_current_chart_of_accounts FROM PUBLIC",
        "v_accounts<>81",
        "v_catalog<>81",
        "v_groups<>6",
        "v_hierarchy<>81",
        "v_features<>972",
        "v_subledgers<>81",
        "WHERE c.account_code<>'110809'",
        "account_status<>'ACTIVE'",
        "posting_eligibility<>'BLOCKED'",
        "postable IS TRUE",
        "direct_posting_allowed IS TRUE",
        "jsonb_array_length(feature_evidence)=12",
        "jsonb_array_length(definition_sources)>0",
        "jsonb_array_length(hierarchy_sources)=3",
        "s.runtime_reconciliation_enabled",
    ):
        require(marker in migration, f"Migration 0052 is missing required guard/projection marker: {marker}")

    require("CREATE TABLE " not in migration.upper(),
            "Migration 0052 must be a projection-only migration and must not add parallel COA source tables.")
    require(not re.search(r"\b(?:INSERT\s+INTO|UPDATE\s+accounting\.|DELETE\s+FROM|TRUNCATE)\b",
                          migration, re.IGNORECASE),
            "Migration 0052 must not mutate canonical Accounting data.")
    require("CREATE VIEW accounting.coa_current_chart_of_accounts" in migration,
            "The single canonical COA view is missing.")

    require("JOIN accounting.coa_current_account_definitions d" in migration and
            "d.dimensions" in migration and "d.recognition_rule" in migration and
            "v_definitions<>81" in migration,
            "Late-added canonical feature fields must be sourced from the current immutable definition view and matched to the title-catalog version.")

    require("GRANT SELECT ON TABLE accounting.coa_current_chart_of_accounts TO mdgsm_runtime;" in grants,
            "Runtime must receive SELECT on the one read-only COA projection.")
    for forbidden in (
        "GRANT SELECT ON TABLE accounting.coa_account_registry",
        "GRANT SELECT ON TABLE accounting.coa_account_groups",
        "GRANT SELECT ON TABLE accounting.coa_account_hierarchy_versions",
        "GRANT SELECT ON TABLE accounting.coa_account_hierarchy_nodes",
        "GRANT SELECT ON TABLE accounting.coa_current_account_catalog",
        "GRANT SELECT ON TABLE accounting.coa_current_account_canonical_features",
        "GRANT SELECT ON TABLE accounting.coa_account_definition_sources",
        "GRANT SELECT ON TABLE accounting.coa_current_subledger_contracts",
    ):
        require(forbidden not in grants, f"Runtime base/source access is prohibited: {forbidden}")
    for marker in (
        "has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.coa_account_registry', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.coa_account_definition_sources', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.coa_current_subledger_contracts', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.journals', 'INSERT')",
        "has_table_privilege(current_user, 'accounting.journal_lines', 'INSERT')",
    ):
        require(marker in grants, f"Runtime negative/positive ACL proof is missing: {marker}")

    require("FROM accounting.coa_current_chart_of_accounts" in store,
            "PostgreSQL query store must read the single approved COA projection.")
    require("FROM accounting.coa_account_registry" not in store and
            "FROM accounting.coa_current_account_catalog" not in store and
            "FROM accounting.coa_current_subledger_contracts" not in store,
            "PostgreSQL query store must not bypass the single COA view.")
    require("definition_sources::text" in store and
            "ChartOfAccountsDefinitionEvidenceDto" in store and
            "ValidateDefinitionEvidence" in store,
            "The query store must return and validate definition-source provenance.")
    require("ChartOfAccountsDefinitionEvidenceDto" in contracts and
            "DefinitionSources" in contracts and
            "ChartOfAccountsCanonicalFieldEvidenceDto" in contracts and
            "CanonicalFields" in contracts and
            "ChartOfAccountsDefinitionEvidenceDto" in wire_models and
            "ChartOfAccountsCanonicalFieldEvidenceDto" in wire_models and
            "DefinitionSources" in wire_models,
            "Definition-source provenance must remain in the application and HTTP response contracts.")
    require("ChartOfAccounts/2.2" in application and
            "RequiredCanonicalFields" in application and
            "account.CanonicalFields.Count != RequiredCanonicalFields.Count" in application and
            "account.DefinitionSources" in application and
            "account.DefinitionSources.Count == 0" in application,
            "The application boundary must fail closed when definition-source evidence is missing.")
    require("hierarchy_sources::text" in store and
            "ChartOfAccountsHierarchyEvidenceDto" in store,
            "The query store must return all three hierarchy provenance records.")

    require('private const string ReadPermission = "finance.read"' in api and
            "EvaluateCurrentPermissionInTransactionAsync" in api and
            "IsolationLevel.RepeatableRead" in api,
            "The Accounting endpoint must authorize finance.read in the same repeatable-read transaction.")
    require('private const string AccountingPrefix = "/api/v1/accounting"' in middleware and
            "isAccountingRequest" in middleware,
            "Accounting API requests must pass through authenticated-session middleware.")
    require("ChartOfAccounts/2.2" in client and
            "ExpectedCanonicalFields" in client and
            "account.CanonicalFields.Count != ExpectedCanonicalFields.Count" in client and
            "account.DefinitionSources" in client and
            "account.DefinitionSources.Count == 0" in client and
            "account.HierarchyEvidence" in client and
            "account.Subledger.PostingEligibility != \"BLOCKED\"" in client and
            "account.Subledger.RuntimeReconciliationEnabled" in client,
            "The client boundary must reject incomplete hierarchy/subledger evidence or opened runtime gates.")
    require("account.DefinitionSources" in window and
            "account.HierarchyEvidence" in window and
            "account.CanonicalFields" in window and
            "field.FieldStatus" in window and
            "feature.FeatureStatus" in window and
            "subledger.GlOwnerModule" in window,
            "The Accounting chart window must show structural lineage, canonical feature status and subledger ownership.")

    for marker in (
        "Assert.Equal(81, all.Length)",
        "Assert.Equal(12, account.Features.Count)",
        "Assert.Equal(28, account.CanonicalFields.Count)",
        "Assert.NotEmpty(account.DefinitionSources)",
        "evidence.SourceValue.ValueKind",
        "account.DefinitionSources",
        "account.HierarchyEvidence",
        "Assert.Equal(\"BLOCKED\", account.PostingEligibility)",
        "110809",
    ):
        require(marker in integration, f"PostgreSQL COA integration test is missing: {marker}")
    for marker in (
        "SET ROLE mdgsm_runtime",
        "v_accounts<>81",
        "v_features<>972",
        "v_definition_sources<81",
        "jsonb_array_length(definition_sources)=0",
        "v_hierarchy_sources<>243",
        "v_subledger_contracts<>81",
        "v_groups<>6",
        "coa_current_chart_of_accounts",
    ):
        require(marker in proof, f"Runtime PostgreSQL 18 ACL proof is missing: {marker}")
    require("migration_version=52" in checksum_test and "55|65" in checksum_test and
            "Changed Migration 0052 checksum" in checksum_test,
            "Windows migration replay/checksum rejection proof is incomplete.")

    print("PASS: Migration 0052 checksum/registry, immutable 81-account read projection, one-view-only Runtime ACL, finance.read API, client evidence validation and Posting fail-closed contract.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"Accounting COA 0052 validation failed: {error}")
        raise SystemExit(1)
