#!/usr/bin/env python3
from __future__ import annotations
import argparse, hashlib, json
from pathlib import Path

EXPECTED_EVENTS = [*(f"FE-{i:02d}" for i in range(1, 11)), "FE-10b", *(f"FE-{i:02d}" for i in range(11, 39))]
EXPECTED_R2 = {"FE-24", "FE-25", "FE-26", "FE-31", "FE-32", "FE-37"}
REQUIRED_FIELDS = ["FEId","EventName","SourceEvent","Trigger","Preconditions","RecognitionTime","SourceDocument","DebitAccountCode","DebitCondition","CreditAccountCode","CreditCondition","AmountBasis","CostBasis","TaxMode","SubledgerUpdates","Dimensions","InventoryEffect","PartyEffect","PostingIdentity","IdempotencyKey","ReversalRule","PeriodRule","AtomicityBoundary","RetryBehavior","Authorization","AuditEvents","TestCaseIDs","EvidenceRequirements","SourceRefs","DesignStatus","OpenIssueIDs"]
PROPOSALS = {"SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2","REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2","INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"}

def require(ok: bool, message: str) -> None:
    if not ok: raise SystemExit(f"FAIL: {message}")
def read(p: Path) -> str: return p.read_text(encoding="utf-8")

def main() -> int:
    p=argparse.ArgumentParser()
    for name in ("matrix","migration","proof","domain","domain-project","tests","registry","manifest","windows-runner","windows-checksum","persons-workflow","o20-workflow","installer-provision","installer-apply","windows-service-tests","disposable-script","smoke-script","validator-0043","shell-0044","shell-0045","shell-0046","checksum-0045","checksum-0046","organization-tests"):
        p.add_argument("--"+name,required=True,type=Path)
    a=p.parse_args()
    mt=read(a.matrix); mb=a.matrix.read_bytes(); m=json.loads(mt); sql=read(a.migration); proof=read(a.proof)
    domain=read(a.domain); project=read(a.domain_project); tests=read(a.tests); registry=read(a.registry); manifest=read(a.manifest)
    windows=read(a.windows_runner); wchecksum=read(a.windows_checksum); persons=read(a.persons_workflow); o20=read(a.o20_workflow)
    provision=read(a.installer_provision); apply=read(a.installer_apply); service=read(a.windows_service_tests)
    disposable=read(a.disposable_script); smoke=read(a.smoke_script); v43=read(a.validator_0043)
    s44=read(a.shell_0044); s45=read(a.shell_0045); s46=read(a.shell_0046); c45=read(a.checksum_0045); c46=read(a.checksum_0046); orgtests=read(a.organization_tests)
    matrix_sha=hashlib.sha256(mb).hexdigest()
    require(m.get("matrixId")=="MDG-COA-7B-POSTING-MATRIX" and m.get("version")==1,"Matrix identity/version invalid.")
    require(m.get("authority")=="MDG-ARCH-MASTER-001 v3.0.4","Current architecture authority missing.")
    require(m.get("designStatus")=="DESIGN_COMPLETE_WITH_BLOCKERS" and m.get("postingRelease")=="NOT_GRANTED" and m.get("runtimePostingEnabled") is False and m.get("acceptedPositivePostingRules")==0,"Posting boundary weakened.")
    require(m.get("requiredFields")==REQUIRED_FIELDS,"Required 31-field contract incomplete.")
    events=m.get("events",[])
    require([e.get("eventCode") for e in events]==EXPECTED_EVENTS and len(events)==39,"Expected exact 39-event sequence.")
    require({e["eventCode"] for e in events if e.get("scopeClassification")=="R2"}==EXPECTED_R2,"R2 event set changed.")
    evidence={x["reference"]:x for x in m.get("sourceEvidence",[])}
    for ref in ("MDG-ARCH-MASTER-001-V3.0.4","WP06-7B-v0.2","WP06-7C-v0.4","WP06-7D-v0.2","OWN-7C-043","OWN-FE-01-02-001","OWN-INV-018-v1.1"):
        require(ref in evidence,f"Evidence ref {ref} missing.")
    require(PROPOSALS <= set(evidence) and all(evidence[x]["status"]=="PROPOSAL_ONLY" for x in PROPOSALS),"Source module proposals were promoted or omitted.")
    for e in events:
        code=e["eventCode"]; f=e["fields"]
        require(e.get("postingEligibility")=="BLOCKED" and e.get("postingRuleId") is None and e.get("acceptedPositivePostingRule") is False,f"{code} is not Posting-blocked.")
        require(set(f)==set(REQUIRED_FIELDS) and len(f)==31,f"{code} field contract incomplete.")
        require(e.get("eventDisposition")==("SCOPE_BLOCKED_R1" if code in EXPECTED_R2 else "POSTING_BLOCKED"),f"{code} R1/R2 state invalid.")
        for name,field in f.items():
            require(field.get("status") in {"VERIFIED_REFERENCE","POLICY_DEFINED","PARTIAL","BLOCKED"},f"{code}/{name} status invalid.")
            require(isinstance(field.get("value"),str) and field["value"].strip(),f"{code}/{name} value empty.")
            require(field.get("sources") and field.get("decisions"),f"{code}/{name} source/decision lineage missing.")
            if field["status"] in {"BLOCKED","PARTIAL"}: require(field.get("blockers"),f"{code}/{name} blocker missing.")
        lines=e.get("lines",[])
        require(len(lines)==2 and {x.get("side") for x in lines}=={"DEBIT","CREDIT"},f"{code} debit/credit line slots incomplete.")
        require(all(x.get("status")=="BLOCKED" and x.get("accountCode") is None and x.get("candidateAccountCodes")==[] and x.get("blockers") for x in lines),f"{code} has an assigned debit/credit line.")
        for c in e.get("accountCandidates",[]):
            require(c.get("mappingSide")=="UNASSIGNED" and c.get("postingEligible") is False and c.get("accountCode") not in {"110809","2115"},f"{code} has an active/mapped/prohibited candidate.")
    fe12=next(e for e in events if e["eventCode"]=="FE-12")
    require(any(c["accountCode"]=="2107" and c["disposition"]=="FORBIDDEN_FOR_ROLE" for c in fe12["accountCandidates"]),"2107 must not be Refund Payable.")
    fe33=next(e for e in events if e["eventCode"]=="FE-33")
    require({c["accountCode"] for c in fe33["accountCandidates"]}>={"2107","110703"},"Incoming/outgoing unallocated directions conflated.")
    fe07=next(e for e in events if e["eventCode"]=="FE-07")
    require(any(c["accountCode"]=="110801" and c["disposition"]=="CONTROL_ONLY" for c in fe07["accountCandidates"]),"110801 sole control missing.")
    require({c["accountCode"] for c in fe07["accountCandidates"] if c["disposition"]=="CLASSIFICATION_ONLY"}=={f"11080{i}" for i in range(2,7)},"Inventory classification rollup incomplete.")
    for code in ("FE-34","FE-38"):
        e=next(x for x in events if x["eventCode"]==code)
        require(any(c["accountCode"]=="3199" and c["disposition"]=="TEMPORARY_CONTROL_ONLY" for c in e["accountCandidates"]),f"{code} 3199 cannot be equity.")
    require(matrix_sha in sql,"SQL migration does not pin exact JSON source digest.")
    for marker in ("Migration 0047","coa_posting_matrix_event_versions","coa_posting_matrix_field_dispositions","coa_posting_matrix_line_dispositions","coa_posting_matrix_account_candidates","coa_posting_matrix_event_evidence","BEFORE UPDATE OR DELETE","BEFORE TRUNCATE"):
        require(marker in sql,f"Migration 0047 missing {marker}.")
    require("v_events<>39 OR v_fields<>1209 OR v_lines<>78 OR v_candidates<>76" in sql,"SQL cardinality assertion is incomplete.")
    require("chart-of-accounts-0047" not in proof and "TRUNCATE accounting.coa_posting_matrix_line_dispositions" in proof and "FE-01" in proof,"PostgreSQL proof/immutability checks missing.")
    require("PostingMatrixDesignCatalog" in domain and "UNKNOWN_FINANCIAL_EVENT" in domain,"Domain catalog does not fail closed.")
    require("MDGsm.Accounting.Domain.PostingMatrix.coa-7b-v1.json" in project,"JSON design source is not embedded.")
    require("Matrix_contains_exact_39_events" in tests and "No_event_has_an_accepted_positive_posting_rule" in tests,"Domain completeness/fail-closed tests missing.")
    sql_sha=hashlib.sha256(a.migration.read_bytes()).hexdigest()
    require("SQL SHA-256 " + chr(96) + sql_sha + chr(96) in registry,"Migration registry does not pin the exact SQL digest.")
    require(sql_sha+"  database/migrations/0047_accounting_coa_posting_matrix_design.sql" in manifest and matrix_sha+"  src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json" in manifest,"SHA256SUMS missing exact 0047 source hashes.")
    require("'55|64'" in persons and "test_accounting_posting_matrix_0047.sh" in persons,"Persons migration gates not wired through 0047.")
    require("'55|64'" in o20 and "test_accounting_posting_matrix_0047.sh" in o20,"O-20 migration gates not wired through 0047.")
    require("newlyApplied=54" in windows and "'55|64'" in windows and "chart-of-accounts-0047-posting-matrix-proof.sql" in windows and "Test-AccountingPostingMatrix0047Checksum.ps1" in windows,"Windows PostgreSQL runner not wired through 0047.")
    require("'55|64'" in wchecksum and "migration_version=47" in wchecksum,"Windows 0047 checksum/replay guard incomplete.")
    require("$applicationMigrationCount = if ($isDisposableMigrationDatabase) { 54 } else { 52 }" in provision and "$applicationMigrationMaxVersion = if ($isDisposableMigrationDatabase) { 63 } else { 61 }" in provision and "$state['ApplicationMigrationCount'] = $applicationMigrationCount" in provision and "$state['ApplicationMigrationMaxVersion'] = $applicationMigrationMaxVersion" in provision and "ApplicationMigrationCount -Value $applicationMigrationCount" in provision and "ApplicationMigrationMaxVersion -Value $applicationMigrationMaxVersion" in provision,"Installer state must record the authorized 52|61 deployment or 55|64 disposable migration boundary for both state paths.")
    require("'55|64'" in apply and "'55|64'" in service,"Installer migration history not advanced to 49/58.")
    require("'55|64'" in disposable and "'55|64'" in smoke,"Disposable/smoke migration expectations are stale.")
    require("'55|64'" in v43 and "55|64" in s44 and "55|64" in s45 and "55|64" in s46 and "'55|64'" in c45 and "'55|64'" in c46,"Prior COA proof/checksum scripts not advanced.")
    require("Assert.Equal(54, firstMigrationRun.NewlyAppliedVersions.Count)" in orgtests and "Assert.Contains(61, firstMigrationRun.NewlyAppliedVersions)" in orgtests and "Assert.Equal(63, firstMigrationRun.NewlyAppliedVersions.Max())" in orgtests,"Organization migration-chain assertions must include Migration 0061 and the 55|64 full chain.")
    print("PASS: COA 0047 exact 39-event, 31-field, 78-line design matrix; evidence lineage; Posting-blocked/R2-safe contract; Linux/Windows migration and replay wiring.")
    return 0

if __name__=="__main__": raise SystemExit(main())
