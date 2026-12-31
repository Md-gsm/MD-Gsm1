#!/usr/bin/env python3
"""Static contract checks for Accounting Migration 0054; PostgreSQL proofs run separately."""
from __future__ import annotations
import argparse, hashlib
from pathlib import Path

def read(root: Path, rel: str) -> str:
    p=root/rel
    if not p.is_file(): raise ValueError(f"Missing required file: {rel}")
    return p.read_text(encoding="utf-8")

def require(ok: bool, msg: str) -> None:
    if not ok: raise ValueError(msg)

def main() -> int:
    ap=argparse.ArgumentParser()
    ap.add_argument("--repo-root",type=Path,default=Path.cwd())
    root=ap.parse_args().repo_root.resolve()
    migration_path="database/migrations/0054_accounting_coa_canonical_completion.sql"
    proof_path="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-canonical-0054-proof.sql"
    migration=read(root,migration_path)
    proof=read(root,proof_path)
    registry=read(root,"docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
    manifest=read(root,"SHA256SUMS.txt")
    shell=read(root,"scripts/ci/test_accounting_finance_7d.sh")
    windows=read(root,"scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    setup_e2e=read(root,"scripts/ci/Invoke-O46SetupCompletionE2E.ps1")
    workflow=read(root,".github/workflows/finance-7d-acceptance.yml")

    for marker in (
        "LOCK TABLE accounting.coa_account_registry",
        "opening_balance_account_eligibility",
        "posting_rule_versions",
        "posting_source_module_registry",
        "definition_version',d.definition_version+1",
        "definition_reason LIKE 'Migration 0054:%'",
        "v_new_rows<>81",
        "v_new_accounts<>81",
        "v_current_rows<>81",
        "v_new_definitions<>81",
        "INSERT INTO accounting.coa_account_definition_sources",
        "INSERT INTO accounting.coa_account_canonical_feature_evidence",
        "CREATE TABLE accounting.coa_account_channel_dispositions",
        "'MANUAL_JOURNAL','BLOCKED'",
        "'AUTOMATIC_POSTING','BLOCKED'",
        "CREATE VIEW accounting.coa_current_account_canonical_completion",
        "account_definition_version=d.definition_version",
        "REVOKE ALL ON TABLE accounting.coa_account_channel_dispositions FROM PUBLIC",
        "REVOKE ALL ON TABLE accounting.coa_current_account_canonical_completion FROM PUBLIC",
        "v_accounts<>81",
        "v_features<>972",
        "v_channels<>162",
        "v_projection<>81",
        "5106",
        "110701",
        "110809",
        "2115",
    ):
        require(marker in migration,f"Migration 0054 is missing required guard/contract: {marker}")

    require("FROM accounting.coa_account_definitions\n     WHERE definition_reason LIKE 'Migration 0054:%'" in proof,
            "PostgreSQL 0054 proof must count immutable historical 0054 versions, not only definitions still current after later writers.")
    require(proof.count("JOIN accounting.coa_account_definitions d") >= 3 and
            proof.count("d.definition_reason LIKE 'Migration 0054:%'") >= 4,
            "PostgreSQL 0054 channel proofs must bind counts and immutability checks to the exact historical 0054 version.")
    require("'coa_account_channel_dispositions'" in setup_e2e and
            "'coa_account_canonical_field_evidence'" in setup_e2e and
            "First-run created forbidden Finance/Inventory rows" in setup_e2e,
            "First-Run negative data proof must allow immutable 0054/0060 COA policy metadata while still rejecting operational rows.")

    require("CREATE TABLE accounting.opening_balance_account_eligibility" not in migration,
            "Migration 0054 must not create a parallel Opening Balance eligibility authority.")
    require("INSERT INTO accounting.opening_balance_account_eligibility" not in migration,
            "Migration 0054 must not seed or copy Opening Balance eligibility.")
    require("INSERT INTO accounting.posting_rule_versions" not in migration and
            "INSERT INTO accounting.posting_source_module_registry" not in migration,
            "Migration 0054 must not create Accepted Posting Rules or activate source validators.")
    require("disposition text NOT NULL CHECK (disposition='BLOCKED')" in migration,
            "Manual/Automatic channel table must be incapable of storing ALLOW.")
    for marker in (
        "v_accounts<>81","v_current<>81","v_new_versions<>81","v_new_accounts<>81","v_prior_preserved<>81","v_features<>972","v_channels<>162",
        "v_manual_blocked<>81","v_automatic_blocked<>81","v_projection<>81","UPDATE","DELETE","TRUNCATE","5106","110701","110809","2115",
    ):
        require(marker in proof,f"PostgreSQL 0054 proof is missing {marker}.")

    require("validate_accounting_coa_canonical_completion_0054.py" in shell and
            "coa-canonical-0054-proof.sql" in shell,
            "Linux Finance 7D script does not execute static and PostgreSQL 0054 proofs.")
    require("coa-canonical-0054-proof.sql" in windows and "newlyApplied=54" in windows and
            "54|63" in windows,
            "Windows PostgreSQL runner does not apply/replay and prove Migration 0054.")
    require(migration_path in workflow and '54|63' in workflow,
            "Finance 7D workflow does not trigger on Migration 0054 or expect its exact migration history.")

    row=next((x for x in registry.splitlines() if x.startswith("| 0054 |")),"")
    require(("AUTHORIZED_IN_PR" in row or "VERIFIED_DISPOSABLE" in row) and
            migration_path in row and "PR #" in row,
            "Migration 0054 registry must identify its authorized implementation PR and may progress from AUTHORIZED_IN_PR to VERIFIED_DISPOSABLE.")
    digest=hashlib.sha256((root/migration_path).read_bytes()).hexdigest()
    require(f"{digest}  {migration_path}" in manifest,
            "SHA256SUMS does not pin the exact Migration 0054 SQL bytes.")
    require(f"SQL SHA-256 `{digest}`" in row,
            "Migration registry does not pin the exact Migration 0054 SQL digest.")

    print(f"PASS: Migration 0054 static contract and SQL SHA-256 {digest}.")
    return 0

if __name__=="__main__":
    try: raise SystemExit(main())
    except Exception as exc:
        print(f"FAIL: Migration 0054 static contract: {exc}")
        raise SystemExit(1)
