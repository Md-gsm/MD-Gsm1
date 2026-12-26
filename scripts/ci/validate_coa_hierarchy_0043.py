#!/usr/bin/env python3
from __future__ import annotations
import argparse
import re
from collections import Counter
from pathlib import Path

OWNER = {
 "110401":"1104","110402":"1104","110403":"1104","110404":"1104",
 "110601":"1106","110602":"1106","110701":"1107","110702":"1107","110703":"1107",
 "110801":"1108","110802":"1108","110803":"1108","110804":"1108",
 "110805":"1108","110806":"1108","110807":"1108","110808":"1108"
}
WORKPAPER = {"110302":"1103","610801":"6108","620201":"6202"}
GROUPS = {"1":30,"2":14,"3":6,"4":10,"5":6,"6":15}

def main() -> int:
 p=argparse.ArgumentParser()
 for name in ("migration","proof","windows-runner","workflow","registry","domain-definition","domain-validator","domain-tests"):
  p.add_argument("--"+name,required=True,type=Path)
 a=p.parse_args()
 migration=a.migration.read_text(encoding="utf-8")
 proof=a.proof.read_text(encoding="utf-8")
 windows=a.windows_runner.read_text(encoding="utf-8")
 workflow=a.workflow.read_text(encoding="utf-8")
 registry=a.registry.read_text(encoding="utf-8")
 domain_definition=a.domain_definition.read_text(encoding="utf-8")
 domain_validator=a.domain_validator.read_text(encoding="utf-8")
 domain_tests=a.domain_tests.read_text(encoding="utf-8")
 match=re.search(r"INSERT INTO _coa_stage2_hierarchy\s*\(.*?\)\s*VALUES\s*(.*?);\s*\nDO \$preflight\$",migration,re.S|re.I)
 if not match: raise ValueError("The hierarchy seed insert is missing.")
 pattern=re.compile(r"\('(?P<code>\d{4,6})','(?P<group>[1-6])',(?:(?:NULL)|'(?P<parent>\d{4,6})'),(?:(?:NULL)|'(?P<parent_group>[1-6])'),'(?P<node>\d{1,6})','(?P<kind>GROUP|ACCOUNT)',(?P<level>[23]),'C\.[2-6]','(?P<evidence>ARCHITECTURE|WORKPAPER|OWNER_DECISION)'",re.I)
 rows=[m.groupdict() for m in pattern.finditer(match.group(1))]
 codes=[r["code"] for r in rows]
 if len(rows)!=81 or len(set(codes))!=81: raise ValueError(f"Expected 81 unique accounts, got {len(rows)}.")
 if dict(Counter(r["group"] for r in rows))!=GROUPS: raise ValueError("COA group distribution is incorrect.")
 if Counter(int(r["level"]) for r in rows)!=Counter({2:61,3:20}): raise ValueError("COA level distribution is incorrect.")
 owner={r["code"]:r["parent"] for r in rows if r["evidence"]=="OWNER_DECISION"}
 workpaper={r["code"]:r["parent"] for r in rows if r["evidence"]=="WORKPAPER"}
 if owner!=OWNER: raise ValueError("The 17 owner-confirmed parent links differ from the accepted map.")
 if workpaper!=WORKPAPER: raise ValueError("The three 7C v0.4 parent links differ from verified source facts.")
 for r in rows:
  if r["group"]!=r["code"][0] or int(r["level"])!=(2 if len(r["code"])==4 else 3): raise ValueError(f"Invalid group/level for {r['code']}.")
  if int(r["level"])==2 and (r["kind"]!="GROUP" or r["node"]!=r["group"] or r["parent"] is not None): raise ValueError(f"Invalid level-2 parent for {r['code']}.")
  if int(r["level"])==3 and (r["kind"]!="ACCOUNT" or r["node"]!=r["parent"]): raise ValueError(f"Invalid level-3 parent for {r['code']}.")
 for token in ("coa_account_hierarchy_versions","coa_account_hierarchy_nodes","coa_account_hierarchy_sources",
               "coa_current_account_tree","coa_guard_hierarchy_node_insert","coa_require_hierarchy_node_sources",
               "COA hierarchy parent relationship creates a cycle.","same-group level-2 total",
               "explicitly non-postable","MDG-ARCH-MASTER-001-V3.0.4","COA-HIERARCHY-OWNER-APPROVAL-0043"):
  if token not in migration: raise ValueError("Migration missing enforcement token: "+token)
 for token in ("COA_STAGE2_CYCLE_WAS_NOT_REJECTED","COA_STAGE2_CROSS_GROUP_PARENT_WAS_NOT_REJECTED",
               "COA_STAGE2_PARENT_DIRECT_POSTING_WAS_NOT_REJECTED","COA_STAGE2_HIERARCHY_MUTATION_WAS_NOT_REJECTED"):
  if token not in proof: raise ValueError("PostgreSQL proof missing: "+token)
 if "newlyApplied=41" not in windows or "'41|51'" not in windows or "chart-of-accounts-0043-hierarchy-proof.sql" not in windows:
  raise ValueError("Windows PostgreSQL 18 hierarchy proof is not wired.")
 if "'41|51'" not in workflow or "test_accounting_coa_0043.sh" not in workflow or "test_accounting_coa_0045.sh" not in workflow:
  raise ValueError("Linux PostgreSQL 18 hierarchy proof is not wired.")
 if "| 0043 |" not in registry: raise ValueError("Migration 0043 is missing from migration registry.")
 if "HasValidCanonicalHierarchyShape" not in domain_definition:
  raise ValueError("Domain posting path does not fail closed for orphan or malformed hierarchy codes.")
 if "ParentMustBeNonPostable" not in domain_validator:
  raise ValueError("Domain validator does not enforce non-postable parents.")
 if "MDG-COA-GATE-024" not in domain_tests:
  raise ValueError("Domain posting hierarchy tests are missing.")
 print("PASS: COA 0043 source map — 81 accounts, six groups, 61 totals, 20 subsidiaries, 17 owner links and three 7C source links.")
 return 0
if __name__=="__main__": raise SystemExit(main())
