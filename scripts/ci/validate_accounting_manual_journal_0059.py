#!/usr/bin/env python3
"""Static integrity gate for Accounting Manual Journal canonical-evidence Migration 0059."""
from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def fail(message: str) -> None:
    print(f"Manual Journal 0059 validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def read(relative: str) -> str:
    target = ROOT / relative
    if not target.is_file():
        fail(f"required file missing: {relative}")
    return target.read_text(encoding="utf-8")


migration_path = "database/migrations/0059_accounting_manual_journal_canonical_evidence_guards.sql"
proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-canonical-evidence-0059-proof.sql"
migration_file = ROOT / migration_path
migration = read(migration_path)
proof = read(proof_path)
manual_proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql")
manual_0057_validator = read("scripts/ci/validate_accounting_manual_journal_0057.py")
manual_0057_runner = read("scripts/ci/test_accounting_manual_journal_0057.sh")
runner = read("scripts/ci/test_accounting_manual_journal_0059.sh")
windows_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
windows_checksum = read("scripts/ci/Test-AccountingManualJournal0059Checksum.ps1")
finance_runner = read("scripts/ci/test_accounting_finance_7d.sh")
finance_workflow = read(".github/workflows/finance-7d-acceptance.yml")
o20_workflow = read(".github/workflows/o20-database-security.yml")
installer_provision = read("installer/Provision-MDGsmCentralDatabase.ps1")
installer_apply = read("installer/Apply-MDGsmApplicationMigrations.ps1")
installer_test = read("scripts/Test-WindowsServiceInstaller.ps1")
disposable = read("scripts/Start-MDGsm-DisposableTest.ps1")
smoke = read("scripts/Invoke-Stage7-PostgresSmokeTest.ps1")
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")
finance_acceptance = read("scripts/ci/run_finance_7d_acceptance.py")

digest = hashlib.sha256(migration_file.read_bytes()).hexdigest()
manifest_rows = re.findall(r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$", manifest, re.MULTILINE)
if manifest_rows != [digest]:
    fail("Migration 0059 requires exactly one current SHA256SUMS entry.")

registry_rows = [line for line in registry.splitlines() if line.startswith("| 0059 |")]
if (len(registry_rows) != 1 or "VERIFIED_DISPOSABLE" not in registry_rows[0] or
        "PR #317" not in registry_rows[0] or "b0412b87a01068728be2e04b6fa1a7aa029d645a" not in registry_rows[0] or
        "NO PRODUCTION APPLY" not in registry_rows[0] or digest not in registry_rows[0]):
    fail("Migration 0059 registry must record the merged, disposable-verified state with the current SQL SHA-256.")
if not re.search(r"^\| 0057 \| .*Migration SHA-256 `a28ac698315e3a4d209505c7ae93b14c8f350144d14c1481ac816cefeee4f5d4`", registry, re.MULTILINE):
    fail("The immutable Migration 0057 registry source reference changed unexpectedly.")
if not re.search(r"^\| 0058 \| .*SQL SHA-256 `f32d124168903dcaf0542fe132556d207144bbdb061400e103de2675efff60e2`", registry, re.MULTILINE):
    fail("The immutable Migration 0058 registry source reference changed unexpectedly.")

for old_path, old_sha in (
    ("database/migrations/0057_manual_journal_lifecycle.sql", "a28ac698315e3a4d209505c7ae93b14c8f350144d14c1481ac816cefeee4f5d4"),
    ("database/migrations/0058_accounting_coa_effective_access_read_model.sql", "f32d124168903dcaf0542fe132556d207144bbdb061400e103de2675efff60e2"),
):
    matches = re.findall(r"^([0-9a-f]{64})  " + re.escape(old_path) + r"$", manifest, re.MULTILINE)
    if matches != [old_sha]:
        fail(f"Migration source {old_path} must remain byte-identical and checksummed.")

required_sql = (
    "Migration 0059",
    "accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)",
    "SECURITY DEFINER",
    "SET search_path=pg_catalog,accounting,pg_temp",
    "pg_advisory_xact_lock(hashtext(v_locked_account_code),370037)",
    "pg_advisory_xact_lock(hashtext(p_account_code),370037)",
    "'MDGSM.ACCOUNTING.MANUAL.ACCOUNT|'",
    "v_auth_lock.definition_version::text",
    "NEW.account_definition_version::text",
    "ORDER BY l.account_code::text,l.account_definition_version",
    "replace(split_part(config.setting_value,'=',2),' ','')='pg_catalog,accounting,pg_temp'",
    "accounting.coa_current_account_canonical_features",
    "accounting.coa_account_decision_links",
    "accounting.coa_decision_evidence",
    "e.evidence_status='OWNER_DECISION_RECORDED'",
    "feature.source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')",
    "('AccountClass'::text,'VERIFIED'::text",
    "('Nature'::text,'VERIFIED'::text",
    "('NormalBalance'::text,'VERIFIED'::text",
    "('SubledgerContract'::text,'NOT_APPLICABLE'::text",
    "('TaxModeConstraint'::text,'NOT_APPLICABLE'::text",
    "NEW.disposition='ALLOW'",
    "tr_manual_account_authorization_canonical_guard",
    "tr_z_manual_journal_canonical_line_insert",
    "tr_z_manual_journal_canonical_finalize",
    "manual_account_authorization_current",
    "v_journal.journal_kind='REVERSAL'",
    "NEW.journal_kind='REVERSAL'",
    "ORDER BY l.account_code::text",
    "ALTER FUNCTION accounting.manual_journal_assert_canonical_account_evidence",
    "ALTER FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()",
    "ALTER FUNCTION accounting.manual_journal_guard_canonical_line_insert()",
    "ALTER FUNCTION accounting.manual_journal_guard_canonical_finalize()",
    "REVOKE ALL ON FUNCTION accounting.manual_journal_assert_canonical_account_evidence",
    "FROM PUBLIC",
    "81 immutable Manual Journal BLOCKED channel dispositions",
)
for token in required_sql:
    if token not in migration:
        fail(f"Migration 0059 is missing a required canonical/security invariant: {token}")

helper = migration.split(
    "CREATE FUNCTION accounting.manual_journal_assert_canonical_account_evidence(", 1
)[1].split("CREATE FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()", 1)[0]
if "pg_advisory_xact_lock(hashtext(p_account_code),370037)" not in helper:
    fail("The shared assertion must acquire the exact Migration 0037 COA append lock.")
if helper.find("pg_advisory_xact_lock(hashtext(p_account_code),370037)") > helper.find("SELECT r.account_id"):
    fail("The COA append lock must be acquired before reading the registry/current definition.")

if "CREATE TABLE" in migration.upper():
    fail("Migration 0059 must reuse existing authorities and must not create parallel tables.")
if re.search(r"(?im)^\s*(?:INSERT\s+INTO|UPDATE\s+accounting\.|DELETE\s+FROM\s+accounting\.|TRUNCATE\s+accounting\.)", migration):
    fail("Migration 0059 must not mutate existing account, authorization, Journal or ledger facts.")
if re.search(r"(?im)^\s*GRANT\s+(?:EXECUTE|ALL).*TO\s+mdgsm_runtime", migration):
    fail("Migration 0059 must not add Runtime EXECUTE privileges.")
if "CREATE TABLE accounting.manual_account_authorizations" in migration or "INSERT INTO accounting.manual_account_authorizations" in migration:
    fail("Migration 0059 must not create or seed Manual account authorizations.")

authorization_trigger = migration.split(
    "CREATE FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()", 1
)[1].split("CREATE TRIGGER tr_manual_account_authorization_canonical_guard", 1)[0]
if "IF NEW.disposition='ALLOW' THEN" not in authorization_trigger or "manual_journal_assert_canonical_account_evidence" not in authorization_trigger:
    fail("The authorization insert guard must validate ALLOW only; BLOCK decisions remain appendable denials.")

line_trigger = migration.split(
    "CREATE FUNCTION accounting.manual_journal_guard_canonical_line_insert()", 1
)[1].split("CREATE TRIGGER tr_z_manual_journal_canonical_line_insert", 1)[0]
if "manual_account_authorization_current" not in line_trigger or "journal_date" not in line_trigger or "v_journal.journal_kind='REVERSAL'" not in line_trigger or "NEW.account_definition_version::text" not in line_trigger or "pg_advisory_xact_lock(hashtextextended(" not in line_trigger:
    fail("Every non-Reversal Manual Journal line must serialize against ALLOW/BLOCK, then bind the latest exact effective authorization and Canonical evidence.")

finalize_trigger = migration.split(
    "CREATE FUNCTION accounting.manual_journal_guard_canonical_finalize()", 1
)[1].split("CREATE TRIGGER tr_z_manual_journal_canonical_finalize", 1)[0]
if "OLD.status IS DISTINCT FROM 'DRAFT'" not in finalize_trigger or "NEW.status IS DISTINCT FROM 'FINALIZED'" not in finalize_trigger:
    fail("The new finalization guard must cover only the one-way Draft-to-Finalized boundary.")
if "NEW.journal_kind='REVERSAL'" not in finalize_trigger or "manual_account_authorization_current" not in finalize_trigger:
    fail("Finalization must preserve the exact-inverse Reversal exception and recheck latest Manual ALLOW.")

for token in (
    "MDGSM_DISPOSABLE_TEST_DB",
    "tr_manual_account_authorization_canonical_guard",
    "tr_z_manual_journal_canonical_line_insert",
    "tr_z_manual_journal_canonical_finalize",
    "mdgsm_runtime",
    "manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)",
    "pg_advisory_xact_lock(hashtext(p_account_code),370037)",
    "coa_guard_definition_insert()",
    "has_table_privilege('mdgsm_runtime','accounting.coa_account_decision_links','SELECT')",
    "has_table_privilege('mdgsm_runtime','accounting.coa_decision_evidence','SELECT')",
    "replace(split_part(config.setting_value,'=',2),' ','')='pg_catalog,accounting,pg_temp'",
    "Manual Journal BLOCKED channel dispositions",
    "SET ROLE mdgsm_runtime",
    "insufficient_privilege",
    "RESET ROLE",
):
    if token not in proof:
        fail(f"PostgreSQL 18 Migration 0059 ACL/schema proof is missing {token}.")

for token in (
    "v_canonical_blocked_code",
    "coa_account_decision_links",
    "NormalBalance",
    "Deliberately BLOCKED NormalBalance evidence",
    "Migration 0059 accepted Manual ALLOW without an exact account-decision link",
    "Migration 0059 accepted Manual ALLOW with BLOCKED NormalBalance Canonical evidence",
    "account-decision link",
    "Canonical feature evidence",
    "accounting.record_manual_account_authorization",
    "accounting.update_manual_journal_draft",
    "accounting.finalize_manual_journal",
    "pg_locks",
    "hashtext(v_account_code)",
    "objsubid=2",
    "pg_backend_pid()",
    "370037",
    "ROLLBACK;",
):
    if token not in manual_proof:
        fail(f"Existing PostgreSQL 18 Manual Journal lifecycle proof lacks the Migration 0059 integration case: {token}.")
if manual_proof.count("FOR v_org_period_count IN 1..2 LOOP") != 1:
    fail("Manual Journal positive authorization proof must continue to authorize only its two actual Journal line accounts.")

for token in (
    "validate_accounting_manual_journal_0059.py",
    "manual-journal-canonical-evidence-0059-proof.sql",
    "56|65",
    "newlyApplied=56",
    "Test-AccountingManualJournal0059Checksum.ps1",
):
    if token not in runner and token not in windows_runner and token not in windows_checksum:
        fail(f"Linux/Windows Migration 0059 runner wiring is incomplete: {token}.")

if "bash scripts/ci/test_accounting_manual_journal_0057.sh" not in finance_runner or    finance_runner.find("test_accounting_manual_journal_0059.sh") < finance_runner.find("test_accounting_manual_journal_0057.sh"):
    fail("Finance 7D must run the existing Manual lifecycle proof before the Migration 0059 schema/ACL proof.")
if "test_accounting_manual_journal_0059.sh" not in finance_workflow or migration_path not in finance_workflow:
    fail("Finance 7D workflow must upload/execute the Migration 0059 exact source gate.")
if "test_accounting_manual_journal_0059.sh" not in o20_workflow or migration_path not in o20_workflow:
    fail("O-20 workflow must execute the Migration 0059 static and disposable proof.")

if ("$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 55 } else { 52 }" not in installer_provision
        or "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 64 } else { 61 }" not in installer_provision
        or "$state['ApplicationMigrationCount'] = $applicationMigrationCount" not in installer_provision
        or "$state['ApplicationMigrationMaxVersion'] = $applicationMigrationMaxVersion" not in installer_provision
        or "ApplicationMigrationCount -Value $applicationMigrationCount" not in installer_provision
        or "ApplicationMigrationMaxVersion -Value $applicationMigrationMaxVersion" not in installer_provision):
    fail("Central database provisioner must persist the exact 52|61 deployment or 56|65 disposable-acceptance migration boundary for both state paths.")
if "ApplicationMigrationCount -ne 55" not in installer_test or "ApplicationMigrationMaxVersion -ne 64" not in installer_test or "'56|65'" not in installer_test:
    fail("Windows installer acceptance must require 56 migrations through version 65.")
if "newlyApplied=56" not in windows_runner or "'56|65'" not in windows_runner:
    fail("Windows PostgreSQL runner must apply and replay exactly 56 migrations through version 65.")
for path, body in (
    ("installer/Apply-MDGsmApplicationMigrations.ps1", installer_apply),
    ("scripts/Start-MDGsm-DisposableTest.ps1", disposable),
    ("scripts/Invoke-Stage7-PostgresSmokeTest.ps1", smoke),
):
    if "56|65" not in body:
        fail(f"{path} does not enforce migration history 56|65.")

for validator_path in (
    "scripts/ci/validate_accounting_posting_matrix_0047.py",
    "scripts/ci/validate_accounting_coa_canonical_completion_0054.py",
    "scripts/ci/validate_accounting_fiscal_period_lifecycle_0055.py",
    "scripts/ci/validate_accounting_opening_balance_0050.py",
    "scripts/ci/validate_accounting_coa_runtime_read_model_0052.py",
    "scripts/ci/validate_coa_hierarchy_0043.py",
    "scripts/ci/validate_coa_subledger_reconciliation_0046.py",
    "scripts/ci/validate_accounting_manual_journal_0057.py",
):
    body = read(validator_path)
    if "56|65" not in body and validator_path not in (
        "scripts/ci/validate_accounting_manual_journal_0057.py",
    ):
        fail(f"Existing Accounting validator was not advanced to the Migration 0059 chain: {validator_path}")

for checksum_path in (
    "scripts/ci/Test-AccountingCoa0044Checksum.ps1",
    "scripts/ci/Test-AccountingCoa0045Checksum.ps1",
    "scripts/ci/Test-AccountingCoa0046Checksum.ps1",
    "scripts/ci/Test-AccountingCoa0052Checksum.ps1",
    "scripts/ci/Test-AccountingCoa0058Checksum.ps1",
    "scripts/ci/Test-AccountingPostingCore0053Checksum.ps1",
    "scripts/ci/Test-AccountingPostingMatrix0047Checksum.ps1",
):
    if "56|65" not in read(checksum_path):
        fail(f"Existing checksum/replay proof was not advanced through Migration 0060: {checksum_path}")

if '"migrationHistory55_64":db["migrationHistory"]["count"]==55 and db["migrationHistory"]["maxVersion"]==64' not in finance_acceptance:
    fail("Finance 7D acceptance must require the exact 56 migrations through version 65; stale migration-chain assertions are forbidden.")

for token in (
    migration_path,
    proof_path,
    "scripts/ci/validate_accounting_manual_journal_0059.py",
    "scripts/ci/test_accounting_manual_journal_0059.sh",
    "scripts/ci/Test-AccountingManualJournal0059Checksum.ps1",
    "database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql",
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-evidence-0062-proof.sql",
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-first.sql",
    "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-second.sql",
    "scripts/ci/validate_accounting_coa_conflict_resolution_0062.py",
    "scripts/ci/test_accounting_coa_conflict_resolution_0062.sh",
    "scripts/ci/Test-AccountingCoa0062Checksum.ps1",
    "scripts/ci/Test-AccountingCoa0062Concurrency.ps1",
):
    if token not in finance_acceptance:
        fail(f"Finance 7D acceptance file/checksum registry is missing {token}.")

print(f"PASS: Migration 0059 SQL SHA {digest}; exact 0058 Canonical evidence/link guards; Manual ALLOW/line/finalization triggers; Reversal exception; disposable PostgreSQL proof; no Runtime privilege widening; 56|65 migration chain.")
