#!/usr/bin/env python3
"""Static integrity gate for Accounting Migration 0065 tax-field ownership."""
from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def fail(message: str) -> None:
    print(f"Accounting tax-field ownership 0065 validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def read(relative: str) -> str:
    target = ROOT / relative
    if not target.is_file():
        fail(f"required file missing: {relative}")
    return target.read_text(encoding="utf-8")


migration_path = "database/migrations/0065_accounting_tax_field_ownership_contract.sql"
archive_path = "docs/modules/accounting/sources/MDG-ACC-TAX-FIELD-OWNERSHIP-DECISIONS-001_v1.0.md"
migration_file = ROOT / migration_path
migration = read(migration_path)
archive = read(archive_path)
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")
domain = read("src/Modules/Accounting/Domain/AccountDefinition.cs")
rule_domain = read("src/Modules/Accounting/Domain/PostingRuleDefinition.cs")
preflight = read("src/Modules/Accounting/Application/PostingPreflightService.cs")
writer = read("src/Modules/Accounting/Application/GenericPostingWriter.cs")
catalogs = read("src/Modules/Accounting/Infrastructure/PostgresPostingCatalogs.cs")
persistence = read("src/Modules/Accounting/Infrastructure/PostgresGenericPostingPersistenceStore.cs")
registration = read("src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs")
query_service = read("src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs")
client = read("src/Host/Client/ChartOfAccountsApiClient.cs")
proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/tax-field-ownership-0065-proof.sql")
integration_test = read("tests/MDGsm.Domain.Tests/Accounting/GenericPostingPostgresIntegrationTests.cs")
installer = read("installer/Apply-MDGsmApplicationMigrations.ps1")
windows_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
design = read("docs/modules/accounting/MDG-ACC-POSTING-MULTILINE-DESIGN-001_v0.2.md")
seven_d = read("docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.3.md")

expected_fields = [
    "AccountId", "AccountCode", "TitleFa", "TitleEn", "ParentAccountId", "Level",
    "AccountClass", "Nature", "NormalBalance", "Postable", "DirectPostingAllowed",
    "Status", "EffectiveFrom", "EffectiveTo", "SubledgerType", "FinancialEventEligibility",
    "RecognitionGate", "ReconciliationPolicy", "AgingPolicy", "StatementMapping",
    "SourceReference", "DecisionReference", "ChangeRequestReference", "DefinitionVersion",
    "AuditReference", "TaxModeConstraint", "RecognitionRule", "Dimensions",
]
expected_verified = [
    "AccountId", "AccountCode", "TitleFa", "Level", "AccountClass", "Postable",
    "DirectPostingAllowed", "Status", "EffectiveFrom", "SubledgerType",
    "FinancialEventEligibility", "RecognitionGate", "ReconciliationPolicy", "AgingPolicy",
    "StatementMapping", "SourceReference", "DecisionReference", "DefinitionVersion", "AuditReference",
]


def extract_list(source: str, marker: str) -> list[str]:
    try:
        block = source.split(marker, 1)[1].split("];", 1)[0]
    except IndexError:
        fail(f"Domain model does not declare {marker}.")
    return re.findall(r'"([^"]+)"', block)


if extract_list(domain, "RequiredFields") != expected_fields:
    fail("AccountDefinition Canonical v2 must contain exactly the 28 account-owned fields.")
if extract_list(domain, "RequiredVerifiedFields") != expected_verified:
    fail("AccountDefinition Canonical v2 must require exactly the 19 approved fields.")
if "int? TaxMode" in domain or "string? TaxTreatment" in domain:
    fail("AccountDefinition still contains account-scoped TaxMode or TaxTreatment.")
if "string? TaxModeConstraint" not in domain:
    fail("AccountDefinition must retain TaxModeConstraint.")

archive_sha = hashlib.sha256((ROOT / archive_path).read_bytes()).hexdigest()
archive_rows = re.findall(r"^([0-9a-f]{64})  " + re.escape(archive_path) + r"$", manifest, re.MULTILINE)
if archive_rows != [archive_sha]:
    fail("Owner/Architecture decision archive checksum is missing or incorrect.")

sql_sha = hashlib.sha256(migration_file.read_bytes()).hexdigest()
sql_rows = re.findall(r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$", manifest, re.MULTILINE)
if sql_rows != [sql_sha]:
    fail("Migration 0065 requires exactly one current SHA256SUMS entry matching the SQL bytes.")
registry_rows = [line for line in registry.splitlines() if line.startswith("| 0065 |")]
if len(registry_rows) != 1 or "AUTHORIZED_IN_PR" not in registry_rows[0] or sql_sha not in registry_rows[0]:
    fail("Migration 0065 registry must contain exactly one AUTHORIZED_IN_PR row with the current SQL SHA-256.")
if "PR #339" not in registry_rows[0] or "NO PRODUCTION APPLY" not in registry_rows[0]:
    fail("Migration 0065 must retain the approved WG-0 reservation and no-production-apply boundary.")

for token in (
    "ARRAY['AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level'",
    "'TaxModeConstraint','RecognitionRule','Dimensions']",
    "v_current_rows<>2268",
    "v_history_rows<>2550",
    "v_bindings<>81",
    "v_tax_history<>170",
    "HAVING count(*)=30 AND count(DISTINCT e.field_name)=30",
    "v_events<>39",
    "CHECK (tax_mode=0)",
    "CREATE TABLE accounting.tax_matrix_versions",
    "CREATE TABLE accounting.tax_matrix_entries",
    "tax_treatment text NOT NULL",
    "item_service_classification text NOT NULL",
    "taxpayer_status text NOT NULL",
    "jurisdiction_code text NOT NULL",
    "legal_source_sha256 char(64) NOT NULL",
    "COA-TAX-FIELD-OWNERSHIP-0065-OWNER",
    "COA-TAX-FIELD-OWNERSHIP-0065-ARCH",
    "ARCHITECTURE_DECISION_RECORDED",
    "coa_account_canonical_contract_binding_guard_0065",
    "coa_domain_field_require_complete_definition",
    "manual_journal_assert_domain_canonical_fields",
):
    if token not in migration:
        fail(f"Migration 0065 is missing required ownership/security invariant: {token}")

if "-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY" not in migration:
    fail("Migration 0065 must carry the deployment runner disposable-only marker.")
if "skippedDisposableOnly=62,63,64,65" not in installer or "skippedDisposableOnly=62,63,64,65" not in windows_runner:
    fail("Production installer and Windows runner must skip disposable-only migrations through 0065.")
if re.search(r"AS \$(?!\$)", migration):
    fail("Migration 0065 contains an unterminated PL/pgSQL dollar-quote delimiter.")
if "accounting.tax_matrix_versions" not in integration_test or "accounting.tax_matrix_entries" not in integration_test or "posting_tax_policy_snapshots" in integration_test:
    fail("PostgreSQL integration counts must use the new Tax Matrix tables, not the retired snapshot table.")
if "DROP TABLE accounting.posting_tax_policy_snapshots" not in migration or "RENAME COLUMN tax_policy_snapshot TO tax_matrix_snapshot" not in migration:
    fail("Migration 0065 must retire the old tax-policy snapshot and rename the journal snapshot column.")
if "PostgresPostingTaxMatrixCatalog" not in integration_test or "PostgresPostingTaxPolicyCatalog" in integration_test:
    fail("PostgreSQL integration tests must exercise the event-scoped Tax Matrix catalog.")
if "TaxMode=0" not in migration or "NO PRODUCTION APPLY" not in migration:
    fail("Migration 0065 must retain explicit fail-closed and production-apply exclusions.")
if "FinancialEventTaxMode" not in rule_domain or "HasVerifiedMatchingEntry" not in rule_domain:
    fail("Posting Domain must model event-owned TaxMode and require a verified matching Tax Matrix entry.")
if "line.TaxModeDefinition" in preflight or "rule.FinancialEventTaxMode == 0" not in preflight:
    fail("Preflight must use FinancialEvent.TaxMode, never a line/account tax override.")
if "IPostingTaxMatrixCatalog" not in writer or "TaxMatrixSnapshot" not in writer:
    fail("Posting writer must use the Tax Matrix catalog, not the legacy Tax Policy snapshot.")
if "e.tax_mode" not in catalogs or "accounting.tax_matrix_versions" not in catalogs:
    fail("PostgreSQL catalogs must read FinancialEvent.TaxMode and the versioned Tax Matrix.")
if "tax_mode" not in persistence or "request.TaxMatrix" not in persistence:
    fail("The transactional writer must revalidate event TaxMode and Tax Matrix.")
if "IPostingTaxMatrixCatalog, PostgresPostingTaxMatrixCatalog" not in registration:
    fail("Tax Matrix catalog must be registered in the Accounting persistence composition root.")
if "ChartOfAccounts/2.2" not in query_service or "ChartOfAccounts/2.2" not in client:
    fail("The COA HTTP contract must be versioned to 2.2 for Canonical v2.")

line_contract = rule_domain.split("public sealed record PostingRuleDefinition", 1)[0]
if "TaxMode" in line_contract or "TaxTreatment" in line_contract:
    fail("PostingRuleLine must not contain event TaxMode or matrix-owned TaxTreatment.")
if "HasVerifiedMatchingEntry" not in rule_domain or "financialEventTaxMode == 0" not in persistence:
    fail("Tax execution must require a verified matching matrix entry and recheck event TaxMode transactionally.")

if "v_historical_fields<>2550" not in proof or "v_current_definition_fields<>2430" not in proof:
    fail("PostgreSQL proof must preserve all 2,550 historical rows and verify 2,430 current-definition rows.")
if "TaxMode" in expected_fields or "TaxTreatment" in expected_fields:
    fail("Moved tax fields leaked back into the Canonical v2 field list.")
if "A posting line carries Sequence, AccountCode, Side, ConditionId, AmountBasis" not in design or "It does **not** carry TaxMode." not in design:
    fail("7B design must keep TaxMode event-owned and remove line-level TaxMode.")
if "MDG-FIN-TAX-0065-001" not in seven_d or "MDG-FIN-TAX-0065-006" not in seven_d:
    fail("Finance 7D must include the Migration 0065 ownership and historical-preservation acceptance cases.")

print("PASS: Migration 0065 decision pins, 81x28 current projection, 2,550 historical rows and 2,430 current-definition rows, event-owned TaxMode=0, empty versioned Tax Matrix, Domain/API and transactional fail-closed guards.")
