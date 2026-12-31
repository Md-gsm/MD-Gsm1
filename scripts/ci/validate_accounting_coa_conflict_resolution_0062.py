#!/usr/bin/env python3
"""Static integrity gate for Accounting COA conflict-resolution evidence Migration 0062."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path

EXPECTED = {
    "primary": {
        "path": "src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs",
        "sha256": "8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c",
        "blob": "682a3796edd3421041255913c8a517994173b387",
        "decision": "COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001",
        "owner_path": "docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md",
        "owner_sha256": "afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a",
        "owner_blob": "74aa3daf999691eb73c9782cd7d74383f8cfdebb",
    },
    "supplemental": {
        "path": "src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs",
        "sha256": "fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b",
        "blob": "68ab87e0ebf8dac1475268b20188aa2517197751",
        "decision": "COA-STAGE1-REMAINING-ACTIVATION-OWNER-001",
        "owner_path": "docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md",
        "owner_sha256": "18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e",
        "owner_blob": "ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab",
    },
}

ROOT = Path(__file__).resolve().parents[2]
MIGRATION = "database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql"
PROOF = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-evidence-0062-proof.sql"
LINUX = "scripts/ci/test_accounting_coa_conflict_resolution_0062.sh"
WINDOWS_CHECKSUM = "scripts/ci/Test-AccountingCoa0062Checksum.ps1"
WINDOWS_CONCURRENCY = "scripts/ci/Test-AccountingCoa0062Concurrency.ps1"
REGISTRY = "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"
MANIFEST = "SHA256SUMS.txt"


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: Accounting COA Migration 0062: {message}")


def read(path: str) -> str:
    target = ROOT / path
    if not target.is_file():
        fail(f"required file is missing: {path}")
    return target.read_text(encoding="utf-8")


def sha256(path: str) -> str:
    return hashlib.sha256((ROOT / path).read_bytes()).hexdigest()


def git_blob_sha(path: str) -> str:
    payload = (ROOT / path).read_bytes()
    header = b"blob " + str(len(payload)).encode("ascii") + b"\0"
    return hashlib.sha1(header + payload).hexdigest()


def split_call_arguments(body: str) -> list[str]:
    args: list[str] = []
    start = 0
    paren = brace = bracket = 0
    quoted = escaped = False
    for index, char in enumerate(body):
        if quoted:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                quoted = False
            continue
        if char == '"':
            quoted = True
        elif char == "(":
            paren += 1
        elif char == ")":
            paren -= 1
        elif char == "{":
            brace += 1
        elif char == "}":
            brace -= 1
        elif char == "[":
            bracket += 1
        elif char == "]":
            bracket -= 1
        elif char == "," and paren == brace == bracket == 0:
            args.append(body[start:index].strip())
            start = index + 1
    args.append(body[start:].strip())
    return args


def extract_strings(expression: str) -> list[str]:
    values: list[str] = []
    for match in re.finditer(r'"((?:\\.|[^"\\])*)"', expression, re.S):
        try:
            values.append(json.loads('"' + match.group(1) + '"'))
        except json.JSONDecodeError as exc:
            fail(f"cannot decode a C# catalog string literal: {exc}")
    return values


def parse_domain_catalog(source: str, label: str) -> list[dict]:
    entries: list[dict] = []
    position = 0
    while True:
        position = source.find("Entry(", position)
        if position < 0:
            break
        cursor = position + len("Entry(")
        depth = 1
        quoted = escaped = False
        while cursor < len(source) and depth:
            char = source[cursor]
            if quoted:
                if escaped:
                    escaped = False
                elif char == "\\":
                    escaped = True
                elif char == '"':
                    quoted = False
            elif char == '"':
                quoted = True
            elif char == "(":
                depth += 1
            elif char == ")":
                depth -= 1
            cursor += 1
        if depth:
            fail(f"{label} contains an unterminated Entry(...) call.")
        args = split_call_arguments(source[position + len("Entry("):cursor - 1])
        position = cursor
        # Ignore the helper method declaration and non-catalog calls.
        if len(args) != 7 or not args[0].startswith('"'):
            continue
        status = re.search(r"CoaConflictResolutionStatus\.(\w+)", args[2])
        if not status:
            fail(f"{label} has an Entry(...) without a typed status.")
        values = [extract_strings(args[index]) for index in (0, 1, 3, 4, 5, 6)]
        if len(values[0]) != 1 or len(values[1]) != 1 or len(values[2]) != 1:
            fail(f"{label} Entry(...) identity/text arguments are malformed.")
        entries.append({
            "conflictId": values[0][0],
            "subject": values[1][0],
            "status": status.group(1),
            "acceptedResolution": values[2][0],
            "accountCodes": values[3],
            "remainingBlockers": values[4],
            "sourceReferences": values[5],
        })
    return entries


def sql_snapshot(migration: str, source_id: str) -> list[dict]:
    # The row includes several quoted provenance fields before the JSON payload.
    # Anchor on source_id, then match decision_version=1 immediately before the
    # JSON literal; this avoids ambiguity from escaped apostrophes inside JSON.
    marker = f"(1,'{source_id}',"
    start = migration.find(marker)
    if start < 0:
        fail(f"the seeded {source_id} source row is missing.")
    match = re.search(r",\s*1,\s*'((?:''|[^'])*)'::jsonb\)", migration[start:], re.S)
    if not match:
        fail(f"the seeded {source_id} JSON snapshot literal is missing.")
    encoded = match.group(1).replace("''", "'")
    try:
        value = json.loads(encoded)
    except json.JSONDecodeError as exc:
        fail(f"{source_id} JSON snapshot is invalid: {exc}")
    if not isinstance(value, list):
        fail(f"{source_id} snapshot must be a JSON array.")
    return value


def main() -> int:
    migration = read(MIGRATION)
    proof = read(PROOF)
    concurrency_second = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-second.sql")
    linux = read(LINUX)
    windows_checksum = read(WINDOWS_CHECKSUM)
    windows_concurrency = read(WINDOWS_CONCURRENCY)
    windows_installer_workflow = read(".github/workflows/windows-preview-installer.yml")
    windows_provisioner = read("installer/Provision-MDGsmCentralDatabase.ps1")
    registry = read(REGISTRY)
    manifest = read(MANIFEST)
    migration_runner = read("src/BuildingBlocks/MDGsm.Infrastructure/Persistence/DatabaseMigrationRunner.cs")
    migrator_program = read("tools/MDGsm.DbMigrator/Program.cs")
    deployment_migrator = read("installer/Apply-MDGsmApplicationMigrations.ps1")
    windows_migration_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    migration_scope_tests = read("tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs")
    posting_matrix_gate = read("scripts/ci/validate_accounting_posting_matrix_0047.py")
    manual_journal_gate = read("scripts/ci/validate_accounting_manual_journal_0059.py")
    domain_primary = read(EXPECTED["primary"]["path"])
    domain_supplemental = read(EXPECTED["supplemental"]["path"])

    parsed = {
        "primary": parse_domain_catalog(domain_primary, "primary Domain catalog"),
        "supplemental": parse_domain_catalog(domain_supplemental, "supplemental Domain catalog"),
    }
    for key, spec in EXPECTED.items():
        source_path = spec["path"]
        owner_path = spec["owner_path"]
        if sha256(source_path) != spec["sha256"] or git_blob_sha(source_path) != spec["blob"]:
            fail(f"{source_path} changed from the exact version pinned by the reservation.")
        if sha256(owner_path) != spec["owner_sha256"] or git_blob_sha(owner_path) != spec["owner_blob"]:
            fail(f"{owner_path} changed from the exact Owner Decision bytes pinned by the reservation.")
        if len(parsed[key]) != (21 if key == "primary" else 12):
            fail(f"{key} Domain catalog entry count changed.")
        if sql_snapshot(migration, "DOMAIN_PRIMARY" if key == "primary" else "DOMAIN_SUPPLEMENTAL") != parsed[key]:
            fail(f"the seeded {key} JSON snapshot differs from the exact C# Domain catalog.")

    all_entries = parsed["primary"] + parsed["supplemental"]
    conflict_ids = [entry["conflictId"] for entry in all_entries]
    all_pairs = [
        (entry["conflictId"], code)
        for entry in all_entries
        for code in entry["accountCodes"]
    ]
    codes = {code for entry in all_entries for code in entry["accountCodes"]}
    excluded_codes = {"110301", "2115", "620202", "7101", "110809"}
    excluded_pairs = [(conflict, code) for conflict, code in all_pairs if code in excluded_codes]
    if (len(all_entries) != 33 or len(set(conflict_ids)) != 33
            or len(all_pairs) != 127 or len(set(all_pairs)) != 127
            or len(codes) != 54 or len(excluded_pairs) != 6
            or len(all_pairs) - len(excluded_pairs) != 121):
        fail("Domain catalog reconciliation no longer equals 33/54/127/6/121.")

    for token in (
        "CREATE TEMP TABLE coa_0062_baseline_invariants ON COMMIT DROP AS",
        "CREATE TEMP TABLE coa_0062_current_invariants ON COMMIT DROP AS",
        "CREATE TEMP TABLE coa_0062_baseline_decision_evidence ON COMMIT DROP AS",
        "opening_balance_account_eligibility",
        "opening_balance_current_account_eligibility",
        "coa_current_account_canonical_completion",
        "coa_account_canonical_field_evidence",
        "coa_account_canonical_feature_evidence",
        "EXCEPT ALL",
        "modified prior decision evidence or inserted an unapproved Owner DecisionRef/Version",
    ):
        if token not in migration:
            fail(f"Migration 0062 is missing the exact pre/post invariant preservation proof: {token}")

    for token in (
        "CREATE TABLE accounting.coa_conflict_catalog_sources",
        "CREATE TABLE accounting.coa_conflict_catalog_account_links",
        "CREATE TABLE accounting.coa_conflict_resolution_evidence",
        "OWNER_DECISION_RECORDED",
        "source_sha256",
        "source_blob_sha",
        "catalog_snapshot",
        "entry_snapshot",
        "resolution_snapshot",
        "definition_version",
        "account_id",
        "pg_advisory_xact_lock(hashtext(NEW.account_code),370037)",
        "v_exact_bindings<>121",
        "v_excluded_catalog_pairs<>6",
        "pg_catalog.regexp_match(",
        "mdgsm_first_run_org_([0-9]+)_([0-9a-f]{32})",
        "first-run-organization-integration",
        "v_allowlist<>121",
        "v_evidence<>121",
        "posting_eligibility<>'BLOCKED'",
        "count(*) FROM accounting.coa_financial_events)<>39",
        "status='ACCEPTED'",
        "status='ACTIVE'",
        "v_table||'_immutable_0062'",
        "v_table||'_no_truncate_0062'",
        "NEW.catalog_version<>1",
        "NEW.source_id='DOMAIN_PRIMARY'",
        "NEW.source_id='DOMAIN_SUPPLEMENTAL'",
        "NEW.source_sha256 IS DISTINCT FROM",
        "NEW.source_blob_sha IS DISTINCT FROM",
    ):
        if token not in migration:
            fail(f"SQL migration is missing required guard/invariant: {token}")

    for token in (
        "prior_evidence_count",
        "prior_max_evidence_version",
        "v_evidence_count<>v_seed.prior_evidence_count",
        "v_evidence_max IS DISTINCT FROM v_seed.prior_max_evidence_version",
        "coa_0062_stale_evidence_snapshot",
        "JOIN accounting.coa_current_account_definitions d",
    ):
        if token not in concurrency_second:
            fail(f"PostgreSQL stale-evidence race proof is missing required baseline assertion: {token}")

    raw_pair_aggregate = (
        "SELECT count(DISTINCT catalog_entry.entry->>'conflictId')::integer, "
        "count(*)::integer, "
        "count(DISTINCT account_ref.account_code)::integer "
        "INTO v_conflicts,v_raw_pairs,v_distinct_codes"
    )
    if raw_pair_aggregate not in " ".join(migration.split()):
        fail("SQL migration must count expanded ConflictId × AccountCode rows exactly once (COUNT(*) after LATERAL expansion).")
    if raw_pair_aggregate not in " ".join(proof.split()):
        fail("PostgreSQL proof must independently count each expanded ConflictId × AccountCode row exactly once.")

    if re.search(r"(?im)^\s*(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM|TRUNCATE)\s+accounting\.coa_account_decision_links\b", migration):
        fail("Migration 0062 must not mutate coa_account_decision_links.")
    if "CREATE OR REPLACE FUNCTION accounting.manual_journal_assert_canonical_account_evidence" in migration:
        fail("Migration 0062 must not replace or weaken Migration 0059's Manual Journal guard.")
    if re.search(r"(?im)^\s*GRANT\b.*\bTO\s+mdgsm_runtime\b", migration):
        fail("Migration 0062 must not grant Runtime permissions.")
    if "INSERT INTO accounting.coa_account_decision_links" in migration:
        fail("Migration 0062 must not create decision links as a side effect.")

    atomic_rollback_guard = (
        "Atomic-rollback AccountDefinition append fixture",
        "Disposable Migration 0062 atomic-rollback AccountDefinition append",
        "exact latest immutable AccountDefinition version",
        "coa_account_canonical_field_evidence",
        "coa_account_canonical_feature_evidence",
        "atomic rollback left partial AccountDefinition",
        "Atomic-rollback proof inserts exact current evidence before advancing AccountDefinitionVersion",
        "v_original_evidence_count",
        "v_rolled_back_evidence_count IS DISTINCT FROM v_original_evidence_count",
    )
    for token in atomic_rollback_guard:
        if token not in proof:
            fail(f"PostgreSQL proof is missing the real AccountDefinition atomic-rollback assertion: {token}")

    for token in (
        "server_version_num",
        "v_sources<>2",
        "v_entries<>33",
        "v_conflicts<>33",
        "v_raw_pairs<>127",
        "v_distinct_codes<>54",
        "v_excluded_pairs<>6",
        "v_registered_codes<>49",
        "v_allowlist<>121",
        "v_evidence<>121",
        "v_exact_bindings<>121",
        "JOIN accounting.coa_account_definitions d",
        "AccountId/AccountCode",
        "exact latest immutable AccountDefinition version",
        "UPDATE unexpectedly succeeded",
        "DELETE unexpectedly succeeded",
        "TRUNCATE unexpectedly succeeded",
        "atomic rollback",
        "has_table_privilege('mdgsm_runtime'",
        "pg_advisory_xact_lock(hashtext(NEW.account_code),370037)",
        "pg_advisory_xact_lock(hashtext(p_account_code),370037)",
    ):
        if token not in proof:
            fail(f"PostgreSQL proof is missing required negative/positive assertion: {token}")

    for token in (
        "history",
        "53|62",
        "MDGSM_DISPOSABLE_TEST_DB",
        "server_version_num",
        "newlyApplied=0;",
        "name or checksum mismatch",
        "coa-conflict-resolution-0062-concurrency-first.sql",
        "coa-conflict-resolution-0062-concurrency-second.sql",
    ):
        if token not in linux:
            fail(f"Linux PostgreSQL 18 runner is missing {token}.")

    execution_scope_guard = (
        "-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY",
        "DO $execution_scope_gate$",
        "mdgsm_ci_disposable_[0-9]+_[0-9]+",
        "mdgsm_identityaccess_disposable_[0-9]+_[0-9]+",
        "mdgsm_stage7_disposable_[0-9]{8}_[0-9]{6}",
        "mdgsm_first_run_org_([0-9]+)_([0-9a-f]{32})",
        "v_first_run_parts IS NOT NULL",
        "MDGSM_DISPOSABLE_TEST_DB;%",
        "NO PRODUCTION APPLY",
        "ERRCODE='55000'",
        "pg_catalog.current_database()='mdgsm'",
        "windows-preview-installer-ci",
        "MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;[0-9]+;[0-9]+$",
    )
    for token in execution_scope_guard:
        if token not in migration:
            fail(f"Migration 0062 is missing the disposable-only/no-production-apply guard: {token}.")
    first_run_tests = read("tests/MDGsm.Domain.Tests/Organization/FirstRunOrganizationPostgresIntegrationTests.cs")
    for token in (
        "mdgsm_first_run_org_{Environment.ProcessId}_{disposableRunId}",
        "MDGSM_DISPOSABLE_TEST_DB;first-run-organization-integration;{Environment.ProcessId};{disposableRunId}",
        "Assert.Equal(disposableMarker, (string?)await verifyMarker.ExecuteScalarAsync())",
        "Assert.Equal(53, firstMigrationRun.NewlyAppliedVersions.Count)",
        "Assert.Equal(62, firstMigrationRun.NewlyAppliedVersions.Max())",
    ):
        if token not in first_run_tests:
            fail(f"First-run Organization disposable marker/history contract is missing {token}.")

    if not (
        migration.index("DO $execution_scope_gate$")
        < migration.index("DO $prerequisite_check$")
        < migration.index("CREATE TABLE accounting.coa_conflict_catalog_sources")
    ):
        fail("Migration 0062 execution-scope gate must run before prerequisite reads, locks or any DDL.")

    if "MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE: 'true'" not in windows_installer_workflow:
        fail("Windows installer CI workflow must explicitly opt in to its run-scoped disposable database marker.")
    for token in (
        "$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 53 } else { 52 }",
        "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 62 } else { 61 }",
    ):
        if token not in manual_journal_gate:
            fail(f"Manual Journal CI gate must respect the deployment migration boundary: {token}")
    for token in (
        "$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 53 } else { 52 }",
        "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 62 } else { 61 }",
        "$env:GITHUB_ACTIONS -ceq 'true'",
        "$env:MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE -ceq 'true'",
        "$env:GITHUB_RUN_ID -notmatch '^[0-9]+$'",
        "$env:GITHUB_RUN_ATTEMPT -notmatch '^[0-9]+$'",
        "COMMENT ON DATABASE mdgsm IS",
        "windows-preview-installer-ci;",
    ):
        if token not in windows_provisioner:
            fail(f"Windows provisioner is missing its tightly-scoped fresh-disposable CI marker: {token}")
    create_database_at = windows_provisioner.index("Get-ProvisioningSql '0000-create-database.sql'")
    marker_at = windows_provisioner.index("COMMENT ON DATABASE mdgsm IS")
    migration_runner_at = windows_provisioner.index("$migrationStageOutput = @(& $ApplicationMigrationScriptPath @migrationArguments)")
    if not (create_database_at < marker_at < migration_runner_at):
        fail("Windows preview installer disposable marker must be written only after fresh DB creation and before migrations.")
    readiness_probe = "pg_try_advisory_xact_lock(hashtext('110701'),370037)"
    binding_query = proof[proof.index("INTO v_exact_bindings"):proof.index("WHERE e.catalog_version=1;", proof.index("INTO v_exact_bindings"))]
    if "JOIN accounting.coa_current_account_definitions" in binding_query:
        fail("Migration 0062 proof must bind historical evidence to retained immutable definitions, not a future current projection.")
    if "JOIN accounting.coa_account_definitions d" not in binding_query:
        fail("Migration 0062 proof is missing the exact immutable AccountDefinition version proof.")
    if readiness_probe not in linux or "lock_held=1" not in linux or "sleep 1" in linux:
        fail("Linux two-session race must poll the exact advisory lock before starting the stale-evidence loser.")
    for token in ("53|62", "migration_version=62", "newlyApplied=0;", "name or checksum mismatch", "coa-conflict-resolution-evidence-0062-proof.sql"):
        if token not in windows_checksum:
            fail(f"Windows checksum/replay runner is missing {token}.")
    for token in ("coa-conflict-resolution-0062-concurrency-first.sql", "coa-conflict-resolution-0062-concurrency-second.sql", "PASS: Migration 0062 stale evidence waited"):
        if token not in windows_concurrency:
            fail(f"Windows two-session concurrency runner is missing {token}.")
    if readiness_probe not in windows_concurrency or "Start-Sleep -Seconds 1" in windows_concurrency:
        fail("Windows two-session race must poll the exact advisory lock before starting the stale-evidence loser.")
    if (
        windows_concurrency.count("[CmdletBinding()]") != 1
        or windows_concurrency.count("param(") != 1
        or windows_concurrency.count("finally {") != 1
        or windows_concurrency.count("Write-Host 'PASS: Migration 0062 PostgreSQL 18 Windows two-session") != 1
        or "$DatabaseName -notmatch '^mdgsm_ci_disposable_([0-9]+)_([0-9]+)
        "IsAuthorizedDisposableMigrationTarget(",
        "var hasDisposableMarker = databaseMarker.Contains(DisposableMarker",
        "if (requireDisposableMarker && !hasDisposableMarker)",
        "mdgsm_ci_disposable_[0-9]+_[0-9]+",
        "mdgsm_first_run_org_",
        "windows-preview-installer-ci",
        'Environment.GetEnvironmentVariable("GITHUB_ACTIONS")',
        'Environment.GetEnvironmentVariable("MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE")',
        "IsDisposableOnlyMigration(sql)",
        "migration.RequiresDisposableDatabase && !isDisposableDatabase",
        "skippedDisposableOnlyVersions",
        "Cannot apply migration",
        "Disposable-only migration",
    ):
        if token not in migration_runner:
            fail(f"DatabaseMigrationRunner is missing the disposable-only deployment boundary: {token}")
    for token in (
        "Migration_0062_is_embedded_with_disposable_only_execution_scope",
        "Migration_scope_requires_an_exact_run_scoped_database_marker",
        "DatabaseMigrationRunner.IsAuthorizedDisposableMigrationTarget",
    ):
        if token not in migration_scope_tests:
            fail(f"Migration runner scope tests are missing {token}.")
    for token in (
        "mdgsm_ci_deploy_skip_$PID",
        "skippedDisposableOnly=62",
        "52|61",
        "COMMENT ON DATABASE $deploymentSkipDatabaseName IS NULL",
    ):
        if token not in windows_migration_runner:
            fail(f"Windows PostgreSQL 18 must prove the unmarked deployment migration boundary: {token}")
    for token in (
        "$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 53 } else { 52 }",
        "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 62 } else { 61 }",
    ):
        if token not in posting_matrix_gate:
            fail(f"Posting Matrix CI gate must respect the deployment migration boundary: {token}")
    for token in ("SkippedDisposableOnlyVersions", "skippedDisposableOnly="):
        if token not in migrator_program:
            fail(f"DbMigrator must report skipped disposable-only migrations: {token}")
    for token in (
        "$env:GITHUB_ACTIONS -ceq 'true'",
        "$env:MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE -ceq 'true'",
        "-not [string]::IsNullOrWhiteSpace($migrationCiRunId)",
        "$migrationCiRunId -notmatch '[^0-9]'",
        "-not [string]::IsNullOrWhiteSpace($migrationCiRunAttempt)",
        "$migrationCiRunAttempt -notmatch '[^0-9]'",
        "$databaseMarker -ceq ('MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;' +",
    ):
        if token not in deployment_migrator or token not in windows_provisioner:
            fail(f"Installer must bind the mdgsm disposable marker to the active GitHub run: {token}")
    for token in ("52|61", "53|62", "skippedDisposableOnly=62"):
        if token not in deployment_migrator:
            fail(f"Windows deployment installer is missing the 0062 production/CI history boundary: {token}")

    row = [line for line in registry.splitlines() if line.startswith("| 0062 |")]
    if len(row) != 1 or "AUTHORIZED_IN_PR" not in row[0] or "SQL SHA-256" not in row[0]:
        fail("the WG-0 registry must contain exactly one AUTHORIZED_IN_PR row for Migration 0062.")
    digest = sha256(MIGRATION)
    if digest not in row[0]:
        fail("the registry row does not pin the exact Migration 0062 SQL SHA-256.")
    for token in ("NO PRODUCTION APPLY", "Posting Release", "39", "121"):
        if token not in row[0]:
            fail(f"the registry row is missing the non-Posting boundary or evidence count: {token}")

    required_files = [
        MIGRATION, PROOF, LINUX, WINDOWS_CHECKSUM, WINDOWS_CONCURRENCY,
        "scripts/ci/validate_accounting_coa_conflict_resolution_0062.py",
        ".github/workflows/persons-module-gates.yml",
        ".github/workflows/windows-preview-installer.yml",
        "installer/Provision-MDGsmCentralDatabase.ps1",
        REGISTRY,
        "installer/Apply-MDGsmApplicationMigrations.ps1",
        "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1",
        "src/BuildingBlocks/MDGsm.Infrastructure/Persistence/DatabaseMigrationRunner.cs",
        "tools/MDGsm.DbMigrator/Program.cs",
        "tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs",
        "scripts/ci/validate_accounting_posting_matrix_0047.py",
        "scripts/ci/validate_accounting_manual_journal_0059.py",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-second.sql",
    ]
    for path in required_files:
        lines = re.findall(r"^([0-9a-f]{64})  " + re.escape(path) + r"$", manifest, re.M)
        if lines != [sha256(path)]:
            fail(f"SHA256SUMS must contain one exact current entry for {path}.")

    infrastructure_project = read("src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj")
    try:
        project_xml = ET.fromstring(infrastructure_project)
    except ET.ParseError as exc:
        fail(f"MDGsm.Infrastructure.csproj is not valid XML: {exc}")
    migration_wildcards = []
    for resource in project_xml.iter():
        if resource.tag.split("}")[-1] != "EmbeddedResource":
            continue
        include = resource.attrib.get("Include", "").replace("\\", "/")
        if include.endswith("../../../database/migrations/**/*.sql"):
            migration_wildcards.append(resource)
    if len(migration_wildcards) != 1:
        fail("Migration 0062 must be covered by exactly one application EmbeddedResource wildcard rooted at database/migrations.")
    wildcard = migration_wildcards[0]
    excluded = [item.replace("\\", "/") for item in wildcard.attrib.get("Exclude", "").split(";") if item]
    if any(item.endswith("/0062_accounting_coa_conflict_resolution_evidence.sql") for item in excluded):
        fail("Migration 0062 is explicitly excluded from the application EmbeddedResource wildcard.")
    logical_name = next((child.text or "").strip() for child in wildcard if child.tag.split("}")[-1] == "LogicalName")
    if logical_name != "MDGsm.Migrations.%(Filename)%(Extension)":
        fail("Migration 0062 EmbeddedResource wildcard must preserve the canonical migration logical name.")
    resource_tests = read("tests/MDGsm.Domain.Tests/Persons/MigrationResourceTests.cs")
    if '.Where(row => row.Status.StartsWith("RESERVED", StringComparison.Ordinal))' not in resource_tests:
        fail("MigrationResourceTests must continue to enforce reservation-vs-SQL consistency.")

    print("PASS: Migration 0062 exact Domain and Owner source pins; 33 ConflictIds, 54 catalog codes, 49 real account codes, 121 exact allowlist/evidence pairs; PostgreSQL 18 immutable, concurrency, replay, checksum, rollback and Posting fail-closed gates.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SystemExit:
        raise
    except Exception as exc:
        print(f"FAIL: Accounting COA Migration 0062 validator: {exc}")
        raise SystemExit(1)
" not in windows_concurrency
        or "MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt" not in windows_concurrency
        or "$DatabaseName -notmatch '^mdgsm_ci_disposable_([0-9]+)_([0-9]+)$root" in windows_concurrency
    ):
        fail("Windows Migration 0062 concurrency runner must be one well-formed PowerShell script with exact run-scoped marker validation.")
    if "MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt" not in windows_checksum:
        fail("Windows Migration 0062 checksum proof must require the exact run-scoped disposable database marker.")
    if "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt';" not in windows_migration_runner:
        fail("Windows PostgreSQL migration runner must create the exact run-scoped database marker.")

    for token in (
        "IsAuthorizedDisposableMigrationTarget(",
        "var hasDisposableMarker = databaseMarker.Contains(DisposableMarker",
        "if (requireDisposableMarker && !hasDisposableMarker)",
        "mdgsm_ci_disposable_[0-9]+_[0-9]+",
        "mdgsm_first_run_org_",
        "windows-preview-installer-ci",
        'Environment.GetEnvironmentVariable("GITHUB_ACTIONS")',
        'Environment.GetEnvironmentVariable("MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE")',
        "IsDisposableOnlyMigration(sql)",
        "migration.RequiresDisposableDatabase && !isDisposableDatabase",
        "skippedDisposableOnlyVersions",
        "Cannot apply migration",
        "Disposable-only migration",
    ):
        if token not in migration_runner:
            fail(f"DatabaseMigrationRunner is missing the disposable-only deployment boundary: {token}")
    for token in (
        "Migration_0062_is_embedded_with_disposable_only_execution_scope",
        "Migration_scope_requires_an_exact_run_scoped_database_marker",
        "DatabaseMigrationRunner.IsAuthorizedDisposableMigrationTarget",
    ):
        if token not in migration_scope_tests:
            fail(f"Migration runner scope tests are missing {token}.")
    for token in (
        "mdgsm_ci_deploy_skip_$PID",
        "skippedDisposableOnly=62",
        "52|61",
        "COMMENT ON DATABASE $deploymentSkipDatabaseName IS NULL",
    ):
        if token not in windows_migration_runner:
            fail(f"Windows PostgreSQL 18 must prove the unmarked deployment migration boundary: {token}")
    for token in (
        "$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 53 } else { 52 }",
        "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 62 } else { 61 }",
    ):
        if token not in posting_matrix_gate:
            fail(f"Posting Matrix CI gate must respect the deployment migration boundary: {token}")
    for token in ("SkippedDisposableOnlyVersions", "skippedDisposableOnly="):
        if token not in migrator_program:
            fail(f"DbMigrator must report skipped disposable-only migrations: {token}")
    for token in (
        "$env:GITHUB_ACTIONS -ceq 'true'",
        "$env:MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE -ceq 'true'",
        "-not [string]::IsNullOrWhiteSpace($migrationCiRunId)",
        "$migrationCiRunId -notmatch '[^0-9]'",
        "-not [string]::IsNullOrWhiteSpace($migrationCiRunAttempt)",
        "$migrationCiRunAttempt -notmatch '[^0-9]'",
        "$databaseMarker -ceq ('MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;' +",
    ):
        if token not in deployment_migrator or token not in windows_provisioner:
            fail(f"Installer must bind the mdgsm disposable marker to the active GitHub run: {token}")
    for token in ("52|61", "53|62", "skippedDisposableOnly=62"):
        if token not in deployment_migrator:
            fail(f"Windows deployment installer is missing the 0062 production/CI history boundary: {token}")

    row = [line for line in registry.splitlines() if line.startswith("| 0062 |")]
    if len(row) != 1 or "AUTHORIZED_IN_PR" not in row[0] or "SQL SHA-256" not in row[0]:
        fail("the WG-0 registry must contain exactly one AUTHORIZED_IN_PR row for Migration 0062.")
    digest = sha256(MIGRATION)
    if digest not in row[0]:
        fail("the registry row does not pin the exact Migration 0062 SQL SHA-256.")
    for token in ("NO PRODUCTION APPLY", "Posting Release", "39", "121"):
        if token not in row[0]:
            fail(f"the registry row is missing the non-Posting boundary or evidence count: {token}")

    required_files = [
        MIGRATION, PROOF, LINUX, WINDOWS_CHECKSUM, WINDOWS_CONCURRENCY,
        "scripts/ci/validate_accounting_coa_conflict_resolution_0062.py",
        ".github/workflows/persons-module-gates.yml",
        ".github/workflows/windows-preview-installer.yml",
        "installer/Provision-MDGsmCentralDatabase.ps1",
        REGISTRY,
        "installer/Apply-MDGsmApplicationMigrations.ps1",
        "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1",
        "src/BuildingBlocks/MDGsm.Infrastructure/Persistence/DatabaseMigrationRunner.cs",
        "tools/MDGsm.DbMigrator/Program.cs",
        "tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs",
        "scripts/ci/validate_accounting_posting_matrix_0047.py",
        "scripts/ci/validate_accounting_manual_journal_0059.py",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-second.sql",
    ]
    for path in required_files:
        lines = re.findall(r"^([0-9a-f]{64})  " + re.escape(path) + r"$", manifest, re.M)
        if lines != [sha256(path)]:
            fail(f"SHA256SUMS must contain one exact current entry for {path}.")

    infrastructure_project = read("src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj")
    try:
        project_xml = ET.fromstring(infrastructure_project)
    except ET.ParseError as exc:
        fail(f"MDGsm.Infrastructure.csproj is not valid XML: {exc}")
    migration_wildcards = []
    for resource in project_xml.iter():
        if resource.tag.split("}")[-1] != "EmbeddedResource":
            continue
        include = resource.attrib.get("Include", "").replace("\\", "/")
        if include.endswith("../../../database/migrations/**/*.sql"):
            migration_wildcards.append(resource)
    if len(migration_wildcards) != 1:
        fail("Migration 0062 must be covered by exactly one application EmbeddedResource wildcard rooted at database/migrations.")
    wildcard = migration_wildcards[0]
    excluded = [item.replace("\\", "/") for item in wildcard.attrib.get("Exclude", "").split(";") if item]
    if any(item.endswith("/0062_accounting_coa_conflict_resolution_evidence.sql") for item in excluded):
        fail("Migration 0062 is explicitly excluded from the application EmbeddedResource wildcard.")
    logical_name = next((child.text or "").strip() for child in wildcard if child.tag.split("}")[-1] == "LogicalName")
    if logical_name != "MDGsm.Migrations.%(Filename)%(Extension)":
        fail("Migration 0062 EmbeddedResource wildcard must preserve the canonical migration logical name.")
    resource_tests = read("tests/MDGsm.Domain.Tests/Persons/MigrationResourceTests.cs")
    if '.Where(row => row.Status.StartsWith("RESERVED", StringComparison.Ordinal))' not in resource_tests:
        fail("MigrationResourceTests must continue to enforce reservation-vs-SQL consistency.")

    print("PASS: Migration 0062 exact Domain and Owner source pins; 33 ConflictIds, 54 catalog codes, 49 real account codes, 121 exact allowlist/evidence pairs; PostgreSQL 18 immutable, concurrency, replay, checksum, rollback and Posting fail-closed gates.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SystemExit:
        raise
    except Exception as exc:
        print(f"FAIL: Accounting COA Migration 0062 validator: {exc}")
        raise SystemExit(1)
