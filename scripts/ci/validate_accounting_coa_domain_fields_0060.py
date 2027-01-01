#!/usr/bin/env python3
"""Static integrity gate for the full 30-field Accounting Domain Canonical Migration 0060."""
from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def fail(message: str) -> None:
    print(f"Accounting COA Domain Canonical 0060 validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def read(relative: str) -> str:
    target = ROOT / relative
    if not target.is_file():
        fail(f"required file missing: {relative}")
    return target.read_text(encoding="utf-8")


migration_path = "database/migrations/0060_accounting_coa_domain_field_evidence.sql"
proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-domain-field-evidence-0060-proof.sql"
migration_file = ROOT / migration_path
migration = read(migration_path)
proof = read(proof_path)
domain = read("src/Modules/Accounting/Domain/AccountDefinition.cs")
contracts = read("src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs")
client_models = read("src/Host/Client/ChartOfAccountsApiModels.cs")
service = read("src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs")
store = read("src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs")
client = read("src/Host/Client/ChartOfAccountsApiClient.cs")
desktop = read("src/Host/Desktop/ChartOfAccountsWindow.xaml.cs")
integration = read("tests/MDGsm.Domain.Tests/Accounting/ChartOfAccountsPostgresIntegrationTests.cs")
wire = read("tests/MDGsm.Domain.Tests/Accounting/AccountingClientWireContractTests.cs")
manual_proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql")
coa44_proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0044-canonical-features-proof.sql")
coa39_proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0039-proof.sql")
runner = read("scripts/ci/test_accounting_coa_domain_fields_0060.sh")
windows_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
windows_checksum = read("scripts/ci/Test-AccountingCoa0060Checksum.ps1")
finance_runner = read("scripts/ci/test_accounting_finance_7d.sh")
finance_workflow = read(".github/workflows/finance-7d-acceptance.yml")
o20_workflow = read(".github/workflows/o20-database-security.yml")
persons_workflow = read(".github/workflows/persons-module-gates.yml")
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")

historical_fields = [
    "AccountId", "AccountCode", "TitleFa", "TitleEn", "ParentAccountId", "Level",
    "AccountClass", "Nature", "NormalBalance", "Postable", "DirectPostingAllowed",
    "Status", "EffectiveFrom", "EffectiveTo", "SubledgerType", "FinancialEventEligibility",
    "TaxMode", "TaxTreatment", "RecognitionGate", "ReconciliationPolicy", "AgingPolicy",
    "StatementMapping", "SourceReference", "DecisionReference", "ChangeRequestReference",
    "DefinitionVersion", "AuditReference", "TaxModeConstraint", "RecognitionRule", "Dimensions",
]
historical_required_verified = [
    "AccountId", "AccountCode", "TitleFa", "Level", "AccountClass",
    "Postable", "DirectPostingAllowed", "Status", "EffectiveFrom", "SubledgerType",
    "FinancialEventEligibility", "TaxMode", "TaxTreatment", "RecognitionGate",
    "ReconciliationPolicy", "AgingPolicy", "StatementMapping", "SourceReference",
    "DecisionReference", "DefinitionVersion", "AuditReference",
]
required_fields = [field for field in historical_fields if field not in {"TaxMode", "TaxTreatment"}]
required_verified = [field for field in historical_required_verified if field not in {"TaxMode", "TaxTreatment"}]

def extract_csharp_list(source: str, marker: str) -> list[str]:
    try:
        block = source.split(marker, 1)[1].split("];", 1)[0]
    except IndexError:
        fail(f"Domain model does not declare {marker}.")
    return re.findall(r'"([^"]+)"', block)


if extract_csharp_list(domain, "RequiredFields") != required_fields:
    fail("The SQL/HTTP Domain contract does not match CanonicalAccountAttributes.RequiredFields.")
if extract_csharp_list(domain, "RequiredVerifiedFields") != required_verified:
    fail("The SQL Manual ALLOW gate does not match CanonicalAccountAttributes.RequiredVerifiedFields.")

field_table = migration.split(
    "CREATE TABLE accounting.coa_account_canonical_field_evidence", 1
)[1].split(");", 1)[0]
sql_fields = re.findall(r"'([A-Za-z][A-Za-z0-9]+)'", field_table.split("field_name IN (", 1)[1].split(")", 1)[0])
if sql_fields != historical_fields:
    fail("Migration 0060 must retain the exact, ordered historical 30-field contract.")

manual_helper = migration.split(
    "CREATE FUNCTION accounting.manual_journal_assert_domain_canonical_fields(", 1
)[1].split("CREATE FUNCTION accounting.manual_journal_guard_domain_authorization_insert()", 1)[0]
if "v_rows<>30 OR v_distinct<>30" not in manual_helper:
    fail("Manual ALLOW helper does not require exactly 30 unique Domain fields.")
helper_value_blocks = re.findall(
    r"FROM\s*\(VALUES(.*?)\)\s+required\(field_name\)",
    manual_helper,
    flags=re.DOTALL,
)
if len(helper_value_blocks) != 2:
    fail("Manual ALLOW helper must declare separate exact 30-field and 21-RequiredVerified membership sets.")
helper_all_fields = re.findall(r"\('([A-Za-z][A-Za-z0-9]+)'\)", helper_value_blocks[0])
helper_verified_fields = re.findall(r"\('([A-Za-z][A-Za-z0-9]+)'\)", helper_value_blocks[1])
if helper_all_fields != historical_fields:
    fail("Migration 0060 historical Manual ALLOW helper must retain the exact 30-field membership set.")
if helper_verified_fields != historical_required_verified:
    fail("Migration 0060 historical Manual ALLOW helper must retain the exact 21-field RequiredVerified set.")

normalized_helper = " ".join(manual_helper.split())
conditional_guard = (
    "SELECT d.definition_version,d.postable INTO v_current_version,v_postable" in normalized_helper
    and "v_postable IS TRUE" in normalized_helper
    and "AND e.field_name IN ('Nature','NormalBalance','TaxModeConstraint','RecognitionRule') "
        "AND e.field_status='VERIFIED')<>4" in normalized_helper
)
if ("v_postable boolean;" not in manual_helper or not conditional_guard or
        "complete Domain Canonical evidence:" not in normalized_helper):
    fail("Manual ALLOW must match Domain IsCompleteFor's conditional posting fields and preserve the PostgreSQL 0057 diagnostic contract.")

expected_definition_backed = [
    "AccountId", "AccountCode", "TitleFa", "TitleEn", "ParentAccountId", "Level",
    "AccountClass", "Nature", "NormalBalance", "Postable", "DirectPostingAllowed",
    "Status", "EffectiveFrom", "EffectiveTo", "SubledgerType", "FinancialEventEligibility",
    "ReconciliationPolicy", "SourceReference", "DefinitionVersion", "TaxModeConstraint",
    "RecognitionRule", "Dimensions",
]
backed_region = migration.split(") AS is_definition_backed", 1)[0].rsplit("NEW.field_name IN (", 1)[1]
definition_backed = re.findall(r"'([A-Za-z][A-Za-z0-9]+)'", backed_region)
if definition_backed != expected_definition_backed:
    fail("Migration 0060 must keep the exact allow-list of 22 fields with authoritative definition/source projections.")

field_source_attributes = {
    "TaxMode": "tax_mode",
    "TaxTreatment": "tax_treatment",
    "RecognitionGate": "recognition_gate",
    "AgingPolicy": "aging_policy",
    "StatementMapping": "statement_mapping",
    "DecisionReference": "decision_reference",
    "ChangeRequestReference": "change_request_reference",
    "AuditReference": "audit_reference",
}
unbacked_fields = [field for field in required_fields if field not in expected_definition_backed]
if [field for field in historical_fields if field not in expected_definition_backed] != list(field_source_attributes):
    fail("Migration 0060 non-definition-backed fields differ from the explicit field-source map.")

for token in (
    "NEW.field_status='VERIFIED' AND NOT v_is_definition_backed AND NOT EXISTS",
    "FROM accounting.coa_account_definition_sources s",
    "s.account_code=NEW.account_code",
    "s.definition_version=NEW.definition_version",
    "s.source_value IS NOT DISTINCT FROM NEW.canonical_value",
    "s.source_locator=NEW.source_locator",
    "s.source_ref=NEW.source_ref",
    "s.source_version=NEW.source_version",
    "s.decision_ref IS NOT DISTINCT FROM NEW.decision_ref",
    "s.decision_version IS NOT DISTINCT FROM NEW.decision_version",
    "NEW.source_kind='OWNER_DECISION'",
    "NEW.source_evidence_status='OWNER_DECISION_REFERENCE'",
    "evidence_status='OWNER_DECISION_RECORDED'",
    "NEW.source_kind IN ('SOURCE_REGISTER','CONTROLLED_WORKPAPER')",
    "NEW.source_evidence_status='VERIFIED_SOURCE_FACT'",
    "evidence_status='SOURCE_REFERENCE'",
    "source_sha256 IS NOT NULL",
    "source_blob_sha IS NOT NULL",
):
    if token not in migration:
        fail(f"Migration 0060 lacks exact field-source binding: {token}")

for field, attribute in field_source_attributes.items():
    if f"WHEN '{field}' THEN '{attribute}'" not in migration:
        fail(f"Migration 0060 field-source mapping is missing {field} -> {attribute}.")

if "unsupported_source_guard" not in proof or "no exact field-specific authoritative source projection" not in proof or "v_bad_unbacked_verified" not in proof:
    fail("PostgreSQL proof must reject generic/unrelated VERIFIED source evidence and count unsupported current fields.")

manual_fixture_source_fields = [
    "TaxMode", "TaxTreatment", "RecognitionGate", "AgingPolicy",
    "StatementMapping", "DecisionReference", "AuditReference",
]
for field in manual_fixture_source_fields:
    attribute = field_source_attributes[field]
    if f"'{attribute}'" not in manual_proof or f"field={field}" not in manual_proof:
        fail(f"Manual Journal 0057 proof must register a field-specific source row and locator for {field}.")
if "'ChangeRequestReference','NOT_APPLICABLE'" not in manual_proof:
    fail("Manual Journal 0057 fixture must keep ChangeRequestReference explicitly NOT_APPLICABLE unless a field-specific source is recorded.")


digest = hashlib.sha256(migration_file.read_bytes()).hexdigest()
manifest_rows = re.findall(
    r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$",
    manifest, re.MULTILINE
)
if manifest_rows != [digest]:
    fail("Migration 0060 requires exactly one current SHA256SUMS entry.")
registry_rows = [line for line in registry.splitlines() if line.startswith("| 0060 |")]
if (len(registry_rows) != 1
        or not any(status in registry_rows[0] for status in ("AUTHORIZED_IN_PR", "VERIFIED_DISPOSABLE"))
        or digest not in registry_rows[0]):
    fail("Migration 0060 registry must contain exactly one authorized/verified row with the current SQL SHA-256.")

for path, expected in (
    ("database/migrations/0057_manual_journal_lifecycle.sql", "a28ac698315e3a4d209505c7ae93b14c8f350144d14c1481ac816cefeee4f5d4"),
    ("database/migrations/0058_accounting_coa_effective_access_read_model.sql", "f32d124168903dcaf0542fe132556d207144bbdb061400e103de2675efff60e2"),
    ("database/migrations/0059_accounting_manual_journal_canonical_evidence_guards.sql", "ee94160a4508b780e59864d64dae2a961c30073e2596adb88e152c7043a6151c"),
):
    matches = re.findall(r"^([0-9a-f]{64})  " + re.escape(path) + r"$", manifest, re.MULTILINE)
    if matches != [expected]:
        fail(f"Migration source {path} must remain byte-identical and checksummed.")

for token in (
    "PRIMARY KEY (account_code,definition_version,field_name)",
    "FOREIGN KEY (account_code,definition_version)",
    "FOREIGN KEY (source_ref,source_version)",
    "FOREIGN KEY (decision_ref,decision_version)",
    "tr_coa_domain_field_insert_guard",
    "tr_coa_domain_field_immutable",
    "tr_coa_domain_field_no_truncate",
    "tr_coa_definition_requires_domain_fields",
    "exactly 30 Domain Canonical field records",
    "pg_advisory_xact_lock(hashtext(NEW.account_code),370037)",
    "manual_journal_assert_domain_canonical_fields",
    "NEW.disposition='ALLOW'",
    "81",
    "2430",
    "v_complete_accounts<>0",
    "v_manual_blocked<>81",
    "accounting.read_effective_coa_account_access(current_date)",
    "CREATE OR REPLACE VIEW accounting.coa_current_chart_of_accounts",
    "COALESCE(dfe.items,'[]'::jsonb) AS canonical_field_evidence",
    "REVOKE ALL ON TABLE accounting.coa_current_account_canonical_fields FROM PUBLIC",
    "has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT')",
):
    if token not in migration:
        fail(f"Migration 0060 is missing required data/security invariant: {token}")

if "CREATE TABLE accounting.manual_account_authorizations" in migration or "INSERT INTO accounting.manual_account_authorizations" in migration:
    fail("Migration 0060 must not create or seed Manual account authorizations.")
if re.search(r"(?im)^\s*GRANT\s+(?:SELECT|EXECUTE|ALL).*TO\s+mdgsm_runtime", migration):
    fail("Migration 0060 must not add direct Runtime access to canonical evidence tables or helper functions.")
if "posting_eligibility<>'BLOCKED'" not in migration or "postable IS TRUE" not in migration or "direct_posting_allowed IS TRUE" not in migration:
    fail("Migration 0060 must preserve global Posting fail-closed boundaries.")
if "EffectiveFrom" not in migration or "FinancialEventEligibility" not in migration or "110809" not in migration:
    fail("Migration 0060 must keep dates, event eligibility and the prohibited identifier explicitly bounded.")

if ("v_bad_evidence_groups" not in proof or
        "v_orphaned_evidence_versions" not in proof or
        "v_persisted_evidence_rows<v_rows" not in proof):
    fail("PostgreSQL proof must validate all append-only 30-field history groups while keeping the current 81x28 projection exact.")

if "ChartOfAccounts/2.2" not in service or "RequiredCanonicalFields" not in service:
    fail("Server COA query service must emit ChartOfAccounts/2.2 and validate all 28 current fields.")
if "CanonicalFields" not in contracts or "ChartOfAccountsCanonicalFieldEvidenceDto" not in contracts:
    fail("Accounting server contract must expose 28-field evidence.")
if "CanonicalFields" not in client_models or "ChartOfAccountsCanonicalFieldEvidenceDto" not in client_models:
    fail("HTTP client wire model must expose 28-field evidence.")
if "canonical_field_evidence::text" not in store or "reader.GetString(81)" not in store or "canonicalFields" not in store:
    fail("PostgreSQL Query Store must read the appended 28-field payload through the single Runtime view.")
if "ChartOfAccounts/2.2" not in client or "ExpectedCanonicalFields" not in client:
    fail("HTTP client must validate the ChartOfAccounts/2.2 28-field wire contract.")
if "۳۰ فیلد Canonical و شواهد Domain" not in desktop or "account.CanonicalFields" not in desktop:
    fail("Desktop must render the full 28-field status/source/candidate/blocker evidence.")
if '"ChartOfAccounts/2.2"' not in integration or "Assert.Equal(28, account.CanonicalFields.Count)" not in integration:
    fail("PostgreSQL integration tests must prove the 81x28 current read path.")
if "ChartOfAccountsCanonicalFieldEvidenceDto" not in wire or "ChartOfAccounts/2.2" not in wire:
    fail("HTTP wire-equivalence tests must include the 28-field DTO.")

if "complete Domain Canonical evidence" not in manual_proof or "INSERT INTO accounting.coa_account_canonical_field_evidence" not in manual_proof:
    fail("Manual Journal lifecycle proof must reject production incomplete evidence and build exact disposable 28-field positive fixtures.")
if "'LOCAL_MANUAL_JOURNAL_NO_EXTERNAL_STATEMENT'" not in manual_proof:
    fail("Manual positive proof must explicitly satisfy the required StatementMapping field.")
if "30-field Domain evidence contract" not in coa44_proof:
    fail("Legacy COA 0044 proof must isolate the extra 30-field version guard.")
if ("exact 30-field Domain snapshot" not in coa39_proof or
        "Every new COA definition version requires matching account_status source evidence" not in coa39_proof):
    fail("Legacy COA 0039 negative proof must populate 30 BLOCKED Domain fields and assert the exact missing lifecycle-source rejection.")
for path in (
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0037-concurrency-first.sql",
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-first.sql",
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0039-concurrency-first.sql",
):
    body = read(path)
    if "INSERT INTO accounting.coa_account_canonical_field_evidence" not in body:
        fail(f"{path} must append all 30 fields to its new definition version.")

if "55|65" not in runner or "migration_version=60" not in runner or "coa-domain-field-evidence-0060-proof.sql" not in runner:
    fail("Linux Migration 0060 runner is not pinned to migration history 55|65 and the exact PostgreSQL proof.")
if "validate_accounting_coa_domain_fields_0060.py" not in runner:
    fail("Linux runner must execute the Migration 0060 static validator.")
if "coa-domain-field-evidence-0060-proof.sql" not in windows_runner or "Test-AccountingCoa0060Checksum.ps1" not in windows_runner:
    fail("Windows PostgreSQL runner must execute Migration 0060 proof and checksum/replay rejection.")
if "55|65" not in windows_checksum or "migration_version=60" not in windows_checksum:
    fail("Windows Migration 0060 checksum verifier must require 55|65 and version 60.")
if "test_accounting_coa_domain_fields_0060.sh" not in finance_runner:
    fail("Finance 7D runner must execute the new Domain evidence PostgreSQL proof.")
for workflow_name, workflow in (
    ("Finance 7D", finance_workflow),
    ("O-20", o20_workflow),
):
    if migration_path not in workflow or proof_path not in workflow:
        fail(f"{workflow_name} workflow paths must trigger on Migration 0060 and its PostgreSQL proof.")
    if "test_accounting_coa_domain_fields_0060.sh" not in workflow:
        fail(f"{workflow_name} workflow must execute the Migration 0060 static/PostgreSQL proof.")

if ("validate_accounting_coa_domain_fields_0060.py" not in persons_workflow or
        "Invoke-PostgreSQL18WindowsMigrationTest.ps1" not in persons_workflow):
    fail("Persons Module Gates must run the Migration 0060 static validator and Windows PostgreSQL 18 migration/proof chain.")

print("PASS: Migration 0060 Domain Canonical 30-field schema, all 81 account projections with 28 current fields, Manual ALLOW gate, API/Desktop contract, Runtime ACL and Linux/Windows proof wiring.")
