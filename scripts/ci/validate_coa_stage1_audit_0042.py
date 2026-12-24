#!/usr/bin/env python3
"""Static integrity gate for the COA Stage 1 audit-register migration."""
from __future__ import annotations

import argparse
import hashlib
import re
import sys
from pathlib import Path


EXPECTED_SOURCE_HASHES = {
    "5721ba8db3b355dad26752be49fa9a5f1603620a411a4e675a42f9e281f586b0":
        "COA v1.2",
    "b21bb4a9999f6b503c9e3c215a3b5db6029d659a17587e8f7359280c9450e3f8":
        "COA v1.5",
    "78c3793c075ff4aaebef4b86230411d3dca52233f0cca3c81278b2f4607acbb1":
        "original 76-row source register",
    "1e71b55daa338e6d60a6f007b59f6294bcdd7baf8fc55302986db20e53ad9bc9":
        "Owner Decision Addendum 002",
    "b55dfd82ab1aaa7af0f6bb7bf79dfba731c22cd12fd4e140f22b0aeaa1c9065a":
        "Architecture v3.0.4",
}

EXPECTED_NULL_ATTRIBUTES = {
    "canonical_title_fa", "canonical_title_en", "parent_account_code",
    "canonical_level", "account_class", "nature", "normal_balance",
    "postable", "direct_posting_allowed", "subledger_contract",
    "tax_mode_constraint", "effective_from", "effective_to",
}

EXPECTED_CANONICAL_SOURCE_KEYS = {
    "ParentAccountId",
    "CanonicalParentAccountId",
    "CanonicalAccountId",
    "Level / سطح",
    "CanonicalLevel",
    "AccountClass",
    "Nature / ماهیت",
    "CanonicalNature",
    "NormalBalance",
    "CanonicalNormalBalance",
    "Postable",
    "CanonicalPostable",
    "DirectPostingAllowed",
    "CanonicalDirectPostingAllowed",
    "SubledgerRequired",
    "CanonicalSubledgerRequired",
    "EffectiveFrom",
    "CanonicalEffectiveFrom",
    "EffectiveTo",
    "CanonicalEffectiveTo",
    "TaxModeConstraint",
    "CanonicalTaxModeConstraint",
    "CanonicalStatus",
    "CanonicalRowStatus",
}

EXPECTED_FIRST_RUN_ALLOWED_TABLES = {
    "coa_stage1_source_documents",
    "coa_stage1_source_records",
    "coa_stage1_reconciliation_batches",
    "coa_stage1_account_audit",
    "coa_stage1_findings",
}

REQUIRED_OBJECTS = {
    "accounting.coa_stage1_source_documents",
    "accounting.coa_stage1_source_records",
    "accounting.coa_stage1_reconciliation_batches",
    "accounting.coa_stage1_account_audit",
    "accounting.coa_stage1_findings",
    "accounting.coa_stage1_source_differences",
    "accounting.coa_stage1_source_attribute_register",
    "accounting.coa_stage1_null_attribute_register",
    "accounting.coa_stage1_reconciliation_summary",
}


def fail(message: str) -> None:
    raise ValueError(message)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate(migration_path: Path, proof_path: Path, first_run_e2e_script_path: Path) -> None:
    migration = migration_path.read_text(encoding="utf-8")
    proof = proof_path.read_text(encoding="utf-8")
    first_run_e2e_script = first_run_e2e_script_path.read_text(encoding="utf-8")

    if not migration.startswith("-- Migration 0042:"):
        fail("Migration file header is not COA 0042.")
    if re.search(r"^\s*(?:BEGIN|COMMIT|ROLLBACK)\s*;", migration, re.IGNORECASE | re.MULTILINE):
        fail("Migration 0042 must rely on the application migration runner's outer transaction and must not commit independently.")

    for object_name in REQUIRED_OBJECTS:
        if object_name not in migration:
            fail(f"Missing audit-register database object: {object_name}")

    # Keep the first-run negative Finance/Inventory catalog scan synchronized
    # with every immutable Migration 0042 base table.
    # Strip whole-line SQL comments before parsing the NOT IN list. A comment
    # may contain parentheses; including it truncates the regex before the names.
    first_run_e2e_sql = re.sub(r"(?m)^\s*--.*$", "", first_run_e2e_script)
    allowlist_match = re.search(
        r"namespace\.nspname\s*=\s*'accounting'\s+AND\s+relation\.relname\s+NOT\s+IN\s*\((?P<names>.*?)\)",
        first_run_e2e_sql,
        re.IGNORECASE | re.DOTALL,
    )
    if allowlist_match is None:
        fail("First-run Finance/Inventory negative scan has no Accounting metadata allowlist.")
    allowed_tables = set(re.findall(r"'([a-z0-9_]+)'", allowlist_match.group("names")))
    actual_stage1_tables = set(re.findall(
        r"(?im)^\s*CREATE\s+TABLE(?:\s+IF\s+NOT\s+EXISTS)?\s+accounting\.(coa_stage1_[a-z0-9_]+)\s*\(",
        migration,
    ))
    if actual_stage1_tables != EXPECTED_FIRST_RUN_ALLOWED_TABLES:
        fail(
            "Migration 0042 base-table scope changed; review and update the "
            f"first-run metadata whitelist explicitly: {sorted(actual_stage1_tables)}"
        )
    missing_allowlist = actual_stage1_tables - allowed_tables
    if missing_allowlist:
        fail(
            "First-run Finance/Inventory negative scan rejects Migration 0042 "
            f"metadata tables: {sorted(missing_allowlist)}"
        )

    for source_hash, source_name in EXPECTED_SOURCE_HASHES.items():
        if source_hash not in migration:
            fail(f"Missing pinned SHA-256 for {source_name}.")

    # Both owner decisions already exist in Migration 0037 decision evidence.
    # Migration 0042 must expose them as first-class source-document rows,
    # retaining the single 7C v0.4 blob identity and precise section locators.
    owner_document_select_start = migration.find(
        "SELECT e.decision_ref,e.decision_version,e.source_ref,"
    )
    owner_document_select_end = migration.find(
        "INSERT INTO accounting.coa_stage1_source_records",
        owner_document_select_start,
    )
    if owner_document_select_start < 0 or owner_document_select_end < 0:
        fail("Owner decision source-document insertion block is missing.")
    owner_document_select = migration[owner_document_select_start:owner_document_select_end]
    for decision_ref in ("OWN-7C-043", "OWN-7C-004-R1"):
        if owner_document_select.count(f"'{decision_ref}'") != 3:
            fail(f"{decision_ref} must be classified, authority-ranked and included in the source-document allowlist.")
    for evidence_fragment in (
        "a1669c342a1ac45bbfac88f0ca05e56e6499622e",
        "§1, §5, §7",
        "§5.1",
    ):
        if evidence_fragment not in migration:
            fail(f"Migration 0042 does not pin owner-decision source lineage: {evidence_fragment}")


    start = migration.find("INSERT INTO accounting.coa_stage1_source_records")
    if start < 0:
        fail("Complete source-row snapshot insertion is missing.")
    end = migration.find("INSERT INTO accounting.coa_stage1_reconciliation_batches", start)
    if end < 0:
        fail("Source-row snapshot insertion boundary is malformed.")
    source_rows = migration[start:end]
    actual_source_counts = {
        "v1.2": len(re.findall(r",'V12:", source_rows)),
        "v1.5": len(re.findall(r",'V15:", source_rows)),
        "CSV": len(re.findall(r",'CSV:", source_rows)),
    }
    expected_source_counts = {"v1.2": 76, "v1.5": 78, "CSV": 76}
    if actual_source_counts != expected_source_counts:
        fail(f"Embedded source row counts differ: {actual_source_counts}.")
    if sum(actual_source_counts.values()) != 230:
        fail("Expected exactly 230 source row snapshots.")

    if source_rows.count("COA-76-SOURCE-REGISTER-ORIGINAL") < 76:
        fail("Original source-register rows are not fully represented.")
    if "jsonb_object_keys(source_payload)" not in proof:
        fail("PostgreSQL proof does not verify all 39 original source columns with supported JSONB functions.")
    if "<>230" not in proof or "<>729" not in proof:
        fail("PostgreSQL proof does not assert the exact snapshot and comparison-view counts.")
    if "'source_attribute_records',3658" not in migration or "<>3658" not in proof:
        fail("Complete 3,658-row attribute-level source register is not asserted.")
    if "jsonb_each(s.source_payload)" not in proof:
        fail("PostgreSQL proof does not verify each captured source attribute against its immutable payload.")


    for attribute in EXPECTED_NULL_ATTRIBUTES:
        if f"'{attribute}'" not in migration:
            fail(f"Exact canonical NULL attribute not represented: {attribute}")

    source_attribute_view_start = migration.find(
        "CREATE VIEW accounting.coa_stage1_source_attribute_register AS"
    )
    source_attribute_view_end = migration.find(
        "CREATE VIEW accounting.coa_stage1_null_attribute_register AS",
        source_attribute_view_start,
    )
    if source_attribute_view_start < 0 or source_attribute_view_end < 0:
        fail("Source attribute register view boundaries are missing.")
    source_attribute_view = migration[source_attribute_view_start:source_attribute_view_end]
    for source_key in EXPECTED_CANONICAL_SOURCE_KEYS:
        if f"'{source_key}'" not in source_attribute_view:
            fail(f"Source attribute register omits canonical-field projection: {source_key}")
    if "SOURCE_VALUE_PRESENT_CANONICAL_NULL_RETAINED" not in source_attribute_view:
        fail("Source values that have no canonical value must remain explicitly visible as unresolved comparisons.")
    if "SOURCE_VALUE_REQUIRES_SEMANTIC_CROSSWALK" not in source_attribute_view:
        fail("Non-identical source/canonical values must retain a semantic-crosswalk status.")

    if "canonical_null_attributes" not in migration or "coa_stage1_null_attribute_register" not in proof:
        fail("Exact current canonical NULL attribute register is incomplete.")

    required_findings = (
        "OWNER_ROLE_TITLE_CONFLICT_110701",
        "OWNER_ROLE_TITLE_CONFLICT_6104",
        "SOURCE_ROLE_CONFLICT_2106",
        "SOURCE_ROLE_CONFLICT_2107_REFUND_PAYABLE_REJECTED",
        "CUSTOMER_REFUND_PAYABLE_CANDIDATE_NOT_CREATED",
        "PROHIBITED_IDENTIFIER_EXCLUDED_FROM_USABLE_ACCOUNT_AUDIT",
        "ROUNDING_GAIN_LOSS_NAMESPACE_PROOF_OPEN",
        "2110_NOT_SERVICE_GRNI",
    )
    for finding in required_findings:
        if finding not in migration or finding not in proof:
            fail(f"Missing auditable finding / PostgreSQL assertion: {finding}")

    for fixed_fact in (
        "COA-STAGE1-AUDIT-0042",
        "AUDIT_REGISTER_COMPLETE_WITH_CANONICAL_GAPS_RETAINED",
        "7C-OPEN-001",
        "7C-OPEN-016",
        "NOT_GRANTED",
        "COA-MASTER-V1.2-BASELINE",
        "COA-MASTER-V1.5-SUPPLEMENTARY",
        "COA-76-SOURCE-REGISTER-ORIGINAL",
    ):
        if fixed_fact not in migration:
            fail(f"Missing reconciliation receipt invariant: {fixed_fact}")

    # This migration must only snapshot the existing COA. It cannot alter the
    # source registry, title catalog, account definitions, Journal or Posting.
    forbidden_mutations = (
        "INSERT INTO accounting.coa_account_registry",
        "INSERT INTO accounting.coa_account_definitions",
        "INSERT INTO accounting.coa_account_title_versions",
        "CREATE TABLE accounting.journal",
        "CREATE TABLE accounting.journal_lines",
        "CREATE TABLE accounting.posting_rules",
    )
    for statement in forbidden_mutations:
        if statement.lower() in migration.lower():
            fail(f"Migration 0042 contains an out-of-scope write: {statement}")
    if re.search(r"(?im)^\s*GRANT\s", migration):
        fail("Migration 0042 must not add executable database grants.")
    if re.search(r"(?im)^\s*UPDATE\s+accounting\.coa_(?:account_registry|account_definitions|account_title_versions)", migration):
        fail("Migration 0042 must not mutate existing COA definitions or titles.")
    if re.search(r"(?im)^\s*UPDATE\s+accounting\.coa_stage1_(?:source_documents|source_records|account_audit|findings)\b", migration):
        fail("Migration 0042 may not mutate its own immutable snapshots.")

    # to_jsonb(anyelement) is polymorphic. PostgreSQL cannot infer the type
    # of an untyped string literal or NULL, so reject both before DB execution.
    if re.search(r"\bto_jsonb\s*\(\s*'(?:''|[^'])*'\s*\)", migration, re.IGNORECASE):
        fail("to_jsonb() string literals must be explicitly cast to text.")
    if re.search(r"\bto_jsonb\s*\(\s*NULL\s*\)", migration, re.IGNORECASE):
        fail("to_jsonb(NULL) is polymorphic-ambiguous; use an explicitly typed NULL.")
    if re.search(r"\bjsonb_object_length\s*\(", proof, re.IGNORECASE):
        fail("jsonb_object_length() is unsupported; count jsonb_object_keys() instead.")
    if re.search(r"\bs\.account_code\s+IN\s*\(", migration, re.IGNORECASE):
        fail("Persistent source views must use explicit text-array predicates so pg_dump and restored view deparsing remain byte-stable.")



    if "postable IS TRUE" not in migration or "direct_posting_allowed IS TRUE" not in migration:
        fail("Preflight does not explicitly preserve the no-Posting baseline.")
    if "posting_release='NOT_GRANTED'" not in migration:
        fail("Migration 0042 must not record a Posting Release.")

    # The SQL proof itself must test both read-protection and append-only guards.
    for phrase in (
        "SQLSTATE '55000'",
        "UPDATE accounting.coa_stage1_account_audit",
        "DELETE FROM accounting.coa_stage1_findings",
        "TRUNCATE TABLE accounting.coa_stage1_source_records",
        "COA 0042",
    ):
        if phrase not in proof:
            fail(f"PostgreSQL 18 proof is missing a required assertion: {phrase}")

    for owner_evidence in (
        "OWN-7C-043",
        "OWN-7C-004-R1",
        "OWNER_DECISION",
        "OWNER_APPROVED",
        "§1, §5, §7",
        "§5.1",
    ):
        if owner_evidence not in proof:
            fail(f"PostgreSQL proof does not verify owner-decision source lineage: {owner_evidence}")


    print(
        "PASS: COA 0042 static integrity; "
        "76 v1.2 + 78 v1.5 + 76×39 source snapshots; "
        "81-account audit contract; exact NULL/conflict register; "
        "no account mutation or Posting grant."
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--migration", type=Path, required=True)
    parser.add_argument("--proof", type=Path, required=True)
    parser.add_argument("--first-run-e2e-script", type=Path, required=True)
    args = parser.parse_args()
    try:
        validate(args.migration, args.proof, args.first_run_e2e_script)
    except (OSError, UnicodeError, ValueError) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
