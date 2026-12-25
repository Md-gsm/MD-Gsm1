#!/usr/bin/env python3
from __future__ import annotations

import argparse
from pathlib import Path

CONTRACTS = (
    "COA-S4-FE20-2114",
    "COA-S4-ROUNDING-4107-5106",
    "COA-S4-EQUITY-3101-3105",
    "COA-S4-CONTRA-REVENUE-4201-4203",
    "COA-S4-CHEQUE-CYCLE-110401-110404",
    "COA-S4-TRADEIN-110803-2111",
    "COA-S4-INVENTORY-SHORTAGE-110808-620201",
    "COA-S4-CUSTOMER-REFUND-2115",
)

def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--migration", required=True, type=Path)
    parser.add_argument("--proof", required=True, type=Path)
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument("--windows-runner", required=True, type=Path)
    parser.add_argument("--workflow", required=True, type=Path)
    args = parser.parse_args()

    migration = args.migration.read_text(encoding="utf-8")
    proof = args.proof.read_text(encoding="utf-8")
    registry = args.registry.read_text(encoding="utf-8")
    windows = args.windows_runner.read_text(encoding="utf-8")
    workflow = args.workflow.read_text(encoding="utf-8")

    require("Migration 0045" in migration, "Migration identity is missing.")
    for contract in CONTRACTS:
        require(contract in migration and contract in proof, f"Contract {contract} is missing from migration or proof.")
    require("DEFERRABLE INITIALLY DEFERRED" in migration and "account_codes" in migration,
            "The database does not enforce complete normalized contract coverage.")
    require(migration.count("'account_codes',jsonb_build_array") == 8
            and "'account_codes,jsonb_build_array" not in migration,
            "All eight normalized contract account_codes JSON arrays must have valid SQL quoting.")
    require("FOREIGN KEY (source_ref,source_version)" in migration
            and "FOREIGN KEY (decision_ref,decision_version)" in migration,
            "Source and owner-decision lineage is not enforced by foreign keys.")
    require("BEFORE UPDATE OR DELETE" in migration and "BEFORE TRUNCATE" in migration,
            "Sensitive conflict contracts are not immutable.")
    require("posting_eligibility text NOT NULL DEFAULT 'BLOCKED' CHECK (posting_eligibility='BLOCKED')" in migration,
            "Contract-level Posting block is missing.")
    require("account_posting_eligibility text NOT NULL DEFAULT 'BLOCKED'" in migration,
            "Account-level Posting block is missing.")
    require("2115" in migration and "NOT_CREATED_NOT_RESERVED_NOT_ACTIVE" in migration,
            "2115 candidate/no-creation boundary is missing.")
    require("2107_ROLE" in migration.upper() or "UNALLOCATED_INCOMING_RECEIPTS_NOT_REFUND_PAYABLE" in migration,
            "2107 refund separation is missing.")
    require("AWAYFROMZERO" in migration.upper() and "ROUNDING_GAIN" in migration and "ROUNDING_LOSS" in migration,
            "The separate 4107/5106 rounding contract is incomplete.")
    require("P-02" in migration and "3105" in migration,
            "The equity scope and unresolved mapping boundary are missing.")
    require("ReasonCode" in migration and "DRAFT_BLOCKED" in migration,
            "4201-4203 ReasonCode and Draft boundary is missing.")
    require("ChequeId" in migration and "110404" in migration
            and "PROPOSED_NOT_SOURCE_VERIFIED" in migration
            and "candidate_lifecycle" in migration,
            "Cheque roles, candidate lifecycle and source-verification boundary are incomplete.")
    require("TITLE_ONLY_PRIOR_PERIOD_ADJUSTMENTS_UNRESOLVED" in migration,
            "3105 must remain a title-only unresolved role, not an accepted equity mapping.")
    require("110803" in migration and "2111" in migration and "net or offset" in migration,
            "Trade-In GL/Subledger and no-netting boundary is missing.")
    require("InventoryCountId" in migration and "620201" in migration,
            "Inventory shortage identity and duplicate-control boundary is missing.")
    require("'financial_event_code','FE-20'" in migration
            and "'financial_event_code','FE-12'" in migration
            and "'financial_event_code','FE-13'" in migration
            and "'financial_event_code','FE-14'" in migration
            and "'financial_event_code','FE-16'" in migration
            and "'financial_event_code','FE-21'" in migration
            and "'financial_event_code','FE-38'" in migration,
            "A sensitive FE-12/13/14/16/20/21/38 contract is missing its blocked event identity.")
    require("financial_event_code text REFERENCES accounting.coa_financial_events(event_code)" in migration,
            "Financial event identity is not relationally constrained.")
    require("service actually delivered" in migration and "purchase order alone" in migration,
            "FE-20 service acceptance and PO-only rejection are missing.")
    require("REFUND" in proof and "immutability" in proof,
            "PostgreSQL proof coverage is incomplete.")
    require("DO $event_links$" in proof
            and all(event in proof for event in ("FE-14", "FE-16", "FE-21", "FE-38")),
            "PostgreSQL proof does not verify cheque, equity, inventory-shortage and Trade-In event lineage.")
    require("| 0045 | `database/migrations/0045_accounting_coa_sensitive_conflict_contracts.sql` |" in registry,
            "Migration 0045 is not registered.")
    require("Test-AccountingCoa0045Checksum.ps1" in windows
            and "chart-of-accounts-0045-sensitive-conflicts-proof.sql" in windows,
            "Windows runner does not execute the Stage 4 PostgreSQL proof.")
    require("test_accounting_coa_0045.sh" in workflow,
            "Linux workflow does not execute the Stage 4 PostgreSQL proof.")
    migration_identity = '$env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"'
    checksum_invocation = '& $coa0045ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject'
    require(migration_identity in windows and checksum_invocation in windows
            and windows.rfind(migration_identity) < windows.rfind(checksum_invocation),
            "Windows COA 0045 checksum replay must restore the dedicated migration LOGIN before invocation.")

    print("PASS: COA 0045 eight sensitive-conflict contracts, immutable lineage, account coverage and fail-closed boundaries.")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
