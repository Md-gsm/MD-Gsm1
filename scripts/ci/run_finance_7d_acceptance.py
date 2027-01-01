#!/usr/bin/env python3
from __future__ import annotations
import argparse, hashlib, json, os, re, subprocess, sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

FE=[f"MDG-FIN-GATE-{i:03d}" for i in range(1,40)]
COA=[f"MDG-COA-GATE-{i:03d}" for i in range(1,17)]
SHARED=["MDG-FIN-ATOMIC-001","MDG-FIN-ATOMIC-002","MDG-FIN-ATOMIC-003",
        "MDG-FIN-IDEM-001","MDG-FIN-IDEM-002","MDG-FIN-REV-001","MDG-FIN-PERIOD-001",
        "MDG-FIN-COA-001","MDG-FIN-COA-002","MDG-FIN-TAX-001","MDG-FIN-SUBLEDGER-001","MDG-FIN-IMEI-001"]
BLOCKED={
 "MDG-FIN-ATOMIC-001":"No Sales/Purchasing source-event and Inventory movement path is transactionally connected to the opening-only Accounting Journal writer.",
 "MDG-FIN-ATOMIC-002":"No persisted Inventory valuation/stock movement path is connected to the Accounting Journal writer; opening-balance atomicity is tested separately.",
 "MDG-FIN-ATOMIC-003":"Refund Posting Rule is not accepted and the opening-only Journal writer cannot post refunds.",
 "MDG-FIN-IMEI-001":"No current Inventory physical schema/active-IMEI unique index is present in this COA scope."
}
FILES=[
 "docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md",
 "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md",
 "SHA256SUMS.txt",
 "database/migrations/0047_accounting_coa_posting_matrix_design.sql",
 "database/migrations/0050_accounting_opening_balances.sql",
 "database/migrations/0052_accounting_coa_runtime_read_model.sql",
 "database/migrations/0053_accounting_general_ledger_posting_core.sql",
 "database/migrations/0054_accounting_coa_canonical_completion.sql",
 "database/migrations/0055_accounting_fiscal_period_lifecycle.sql",
 "database/migrations/0056_identityaccess_fiscal_period_create_permission.sql",
  "database/migrations/0057_manual_journal_lifecycle.sql",
  "database/migrations/0058_accounting_coa_effective_access_read_model.sql",
  "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-effective-access-0058-proof.sql",
  "scripts/ci/validate_accounting_coa_effective_access_0058.py",
  "scripts/ci/test_accounting_coa_access_0058.sh",
  "scripts/ci/Test-AccountingCoa0058Checksum.ps1",
  "database/migrations/0059_accounting_manual_journal_canonical_evidence_guards.sql",
  "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-canonical-evidence-0059-proof.sql",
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
 "database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-not-applicable-evidence-0063-proof.sql",
 "scripts/ci/validate_accounting_coa_not_applicable_evidence_0063.py",
 "scripts/ci/test_accounting_coa_not_applicable_evidence_0063.sh",
 "scripts/ci/Test-AccountingCoa0063Checksum.ps1",
 "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261231T180655_PRE-0063-IMPLEMENTATION.txt",
 "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261231T180655_PRE-0063-IMPLEMENTATION.txt.meta.md",
 "tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs",
  "docs/modules/accounting/MDG-ACC-MANUAL-JOURNAL-CANONICAL-GUARD-0059-IMPLEMENTATION-AND-VERIFICATION-001_v0.1.md",
  "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261229T150000Z_PRE-0059-AUTHORIZED-IN-PR.txt",
  "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261229T150000Z_PRE-0059-AUTHORIZED-IN-PR.txt.meta.md",
  "src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs",
  "src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs",
  "src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs",
  "src/Host/Api/Accounting/AccountingChartOfAccountsEndpoints.cs",
  "src/Host/Client/ChartOfAccountsApiModels.cs",
  "src/Host/Client/ChartOfAccountsApiClient.cs",
  "src/Host/Desktop/ChartOfAccountsWindow.xaml",
  "src/Host/Desktop/ChartOfAccountsWindow.xaml.cs",
  "tests/MDGsm.Domain.Tests/Accounting/AccountingClientWireContractTests.cs",
  "database/operations/accounting-first-run-runtime-role-grants.sql",
  "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql",
  "scripts/ci/validate_accounting_manual_journal_0057.py",
  "scripts/ci/test_accounting_manual_journal_0057.sh",
  "tests/MDGsm.Domain.Tests/Accounting/ManualJournalLifecycleServiceTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/fiscal-period-lifecycle-0055-proof.sql",
 "scripts/ci/test_accounting_fiscal_period_0055.sh",
 "scripts/ci/Test-AccountingFiscalPeriod0055Concurrency.ps1",
 "scripts/ci/validate_accounting_fiscal_period_lifecycle_0055.py",
 "src/Modules/Accounting/Domain/FiscalPeriod.cs",
 "src/Modules/Accounting/Contracts/FiscalPeriodLifecycleContracts.cs",
 "src/Modules/Accounting/Application/FiscalPeriodLifecycleService.cs",
 "src/Modules/Accounting/Infrastructure/PostgresFiscalPeriodLifecycleStore.cs",
 "src/Host/Api/Accounting/AccountingFiscalPeriodEndpoints.cs",
 "src/Modules/IdentityAccess/Domain/PermissionCatalog.cs",
 "identityaccess-permissions.json",
 "docs/security/identityaccess-resource-registry.json",
 "tests/MDGsm.Domain.Tests/Accounting/FiscalPeriodLifecycleServiceTests.cs",
 "tests/MDGsm.Domain.Tests/IdentityAccess/ApprovedPermissionCatalogMatrixTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-canonical-0054-proof.sql",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0040-proof.sql",
 "scripts/ci/validate_accounting_coa_canonical_completion_0054.py",
 "src/Modules/Accounting/Application/GenericPostingWriter.cs",
 "src/Modules/Accounting/Application/PostingPreflightService.cs",
 "src/Modules/Accounting/Infrastructure/PostgresGenericPostingPersistenceStore.cs",
 "src/Modules/Accounting/Infrastructure/PostgresPostingCatalogs.cs",
 "tests/MDGsm.Domain.Tests/Accounting/GenericPostingWriterTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/GenericPostingPostgresIntegrationTests.cs",
 "scripts/ci/Test-AccountingPostingCore0053Checksum.ps1",
 "scripts/ci/validate_accounting_general_posting_0053.py",
 "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1",
 "database/operations/accounting-first-run-runtime-role-grants.sql",
 "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json",
 "src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs",
 "src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs",
 "src/Modules/Accounting/Application/OpeningBalancePosting.cs",
 "src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs",
 "src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs",
 "src/Modules/Accounting/Infrastructure/PostgresOpeningBalancePersistenceStore.cs",
 "src/Host/Api/Accounting/AccountingChartOfAccountsEndpoints.cs",
 "src/Host/Api/Program.cs",
 "src/Host/Api/Security/SessionAuthenticationMiddleware.cs",
 "src/Host/Client/ChartOfAccountsApiClient.cs",
 "src/Host/Client/ChartOfAccountsApiModels.cs",
 "src/Host/Desktop/ChartOfAccountsWindow.xaml",
 "src/Host/Desktop/ChartOfAccountsWindow.xaml.cs",
 "src/Host/Desktop/DesktopApiConnection.cs",
 "src/Host/Desktop/MainWindow.xaml.cs",
 "src/Modules/Accounting/Contracts/AccountClassVocabularyContracts.cs",
 "src/Modules/Accounting/Application/AccountClassVocabularyService.cs",
 "src/Modules/Accounting/Infrastructure/PostgresAccountClassVocabularyQueryStore.cs",
 "tests/MDGsm.Domain.Tests/Accounting/AccountClassVocabularyServiceTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/AccountClassVocabularyPostgresIntegrationTests.cs",
 "scripts/ci/validate_accounting_coa_owner_decision_field_bindings_0064.py",
  "tests/MDGsm.Domain.Tests/Persons/MigrationResourceTests.cs",
  "scripts/ci/validate_accounting_conflict_registry.py",
  "docs/modules/accounting/MDG-ACC-CONFLICT-REGISTRY-001_v0.1.md",
   "docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md",
   "docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md",
   "docs/architecture/MDG-ARCH-BASELINE-REGISTRATION-001_v1.3.md",
   "docs/finance/workpapers/p4h/MDG-WP06-DOCUMENT-REGISTER-001_v2.1.md",
   "docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md",
   "docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md",
   "docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md",
   "docs/finance/workpapers/p4h/integration/MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md",
   "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json",
   "src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs",
   "src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs",
   "tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs",
   "tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs",
   "tests/MDGsm.Domain.Tests/Accounting/PostingPreflightServiceTests.cs",
   "src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs",
   "src/Modules/Accounting/Infrastructure/PostgresPostingCatalogs.cs",
  "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20270101T194453Z_PRE-0063-0064-STATUS-RECONCILIATION.txt",
  "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20270101T194453Z_PRE-0063-0064-STATUS-RECONCILIATION.txt.meta.md",
 "docs/security/accounting-runtime-privilege-matrix-fa.md",
 "tests/MDGsm.Domain.Tests/Accounting/ChartOfAccountsPostgresIntegrationTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/OpeningBalancePostgresIntegrationTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-runtime-read-privileges-0052-proof.sql",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/opening-balance-0050-proof.sql",
 "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/finance-7d-acceptance-proof.sql",
 "tests/MDGsm.Domain.Tests/Accounting/PostingMatrixDesignTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/AccountCanonicalGateTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/AccountingDomainTests.cs",
 "tests/MDGsm.Domain.Tests/Accounting/SubledgerReconciliationTests.cs",
 "scripts/ci/Test-AccountingCoa0052Checksum.ps1",
 "scripts/ci/validate_accounting_coa_runtime_read_model_0052.py",
 "scripts/ci/validate_accounting_opening_balance_0050.py",
 "scripts/ci/test_accounting_finance_7d.sh",
 "scripts/ci/run_finance_7d_acceptance.py",
 ".github/workflows/finance-7d-acceptance.yml"
]
def command(args,cwd):
    p=subprocess.run(args,cwd=cwd,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    if p.returncode: raise RuntimeError(f"Command failed: {' '.join(args)}\n{p.stdout}")
    return p.stdout
def load(path): return path.read_text(encoding="utf-8")
def trait_map(root):
    result={}
    trait=re.compile(r'\[Trait\("TestId",\s*"([^"]+)"\)\]')
    method=re.compile(r'\b(?:public|private|internal)\s+(?:async\s+)?(?:Task(?:<[^>]+>)?|void|bool|[A-Za-z_]\w*(?:<[^>]+>)?)\s+([A-Za-z_]\w*)\s*\(',re.M)
    for p in (root/"tests/MDGsm.Domain.Tests/Accounting").rglob("*.cs"):
        text=load(p)
        for m in trait.finditer(text):
            found=method.search(text[m.end():m.end()+1400])
            if found: result.setdefault(m.group(1),[]).append(found.group(1))
    return result
def query_db(db,root):
    q=r"""
WITH t AS (SELECT table_schema,table_name FROM information_schema.tables WHERE table_type='BASE TABLE'),
f AS (SELECT count(*) n,count(*) FILTER(WHERE e.event_code IS NULL) orphan FROM accounting.coa_posting_matrix_field_dispositions x LEFT JOIN accounting.coa_posting_matrix_event_versions e USING(event_code,matrix_version)),
l AS (SELECT count(*) n,count(*) FILTER(WHERE e.event_code IS NULL) orphan FROM accounting.coa_posting_matrix_line_dispositions x LEFT JOIN accounting.coa_posting_matrix_event_versions e USING(event_code,matrix_version)),
c AS (SELECT count(*) n,count(*) FILTER(WHERE e.event_code IS NULL) orphan,count(*) FILTER(WHERE a.account_code IS NULL) bad_account FROM accounting.coa_posting_matrix_account_candidates x LEFT JOIN accounting.coa_posting_matrix_event_versions e USING(event_code,matrix_version) LEFT JOIN accounting.coa_account_registry a USING(account_code)),
x AS (SELECT count(*) n,count(*) FILTER(WHERE e.event_code IS NULL) orphan FROM accounting.coa_posting_matrix_event_evidence x LEFT JOIN accounting.coa_posting_matrix_event_versions e USING(event_code,matrix_version)),
a AS (SELECT count(*) n,count(*) FILTER(WHERE r.account_code IS NULL) orphan FROM accounting.coa_current_account_definitions d LEFT JOIN accounting.coa_account_registry r USING(account_code)),
s AS (SELECT count(*) n,count(*) FILTER(WHERE r.account_code IS NULL) orphan FROM accounting.coa_current_subledger_contracts d LEFT JOIN accounting.coa_account_registry r USING(account_code))
SELECT jsonb_build_object(
 'database',current_database(),'serverVersion',current_setting('server_version'),'serverVersionNum',current_setting('server_version_num')::integer,
 'migrationHistory',(SELECT jsonb_build_object('count',count(*),'maxVersion',max(migration_version)) FROM mdgsm_migration_history),
 'matrix',jsonb_build_object('events',(SELECT count(*) FROM accounting.coa_current_posting_matrix_design),'fields',(SELECT n FROM f),'lines',(SELECT n FROM l),'candidates',(SELECT n FROM c),'evidence',(SELECT n FROM x),'acceptedPositivePostingRules',(SELECT count(*) FROM accounting.coa_current_posting_matrix_design WHERE accepted_positive_posting_rule),'postingBlocked',(SELECT count(*) FROM accounting.coa_current_posting_matrix_design WHERE posting_eligibility='BLOCKED')),
 'orphanCounts',jsonb_build_object('fieldRows',(SELECT orphan FROM f),'lineRows',(SELECT orphan FROM l),'candidateRows',(SELECT orphan FROM c),'evidenceRows',(SELECT orphan FROM x),'candidateAccountsNotInRegistry',(SELECT bad_account FROM c),'accountDefinitionsNotInRegistry',(SELECT orphan FROM a),'subledgerContractsNotInRegistry',(SELECT orphan FROM s),
 'eventsMissingFieldRows',(SELECT count(*) FROM accounting.coa_current_posting_matrix_design e WHERE (SELECT count(*) FROM accounting.coa_posting_matrix_field_dispositions z WHERE z.event_code=e.event_code AND z.matrix_version=e.matrix_version)<>31),
 'eventsMissingLineSlots',(SELECT count(*) FROM accounting.coa_current_posting_matrix_design e WHERE (SELECT count(*) FROM accounting.coa_posting_matrix_line_dispositions z WHERE z.event_code=e.event_code AND z.matrix_version=e.matrix_version)<>2)),
 'canonicalBaseline',jsonb_build_object('registry',(SELECT count(*) FROM accounting.coa_account_registry),'accountDefinitions',(SELECT n FROM a),'subledgerContracts',(SELECT n FROM s),
 'postingEligibleAccounts',(SELECT count(*) FROM accounting.coa_current_account_definitions WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE),
 'runtimeReconciliationEnabled',(SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE runtime_reconciliation_enabled IS TRUE)),
 'runtimeSurfaces',jsonb_build_object(
 'journalHeaderTables',(SELECT count(*) FROM t WHERE table_schema='accounting' AND table_name IN ('journal','journals')),
 'journalLineTables',(SELECT count(*) FROM t WHERE table_schema='accounting' AND table_name IN ('journal_lines','journallines')),
 'postingRuleTables',(SELECT count(*) FROM t WHERE table_schema='accounting' AND table_name IN ('posting_rules','posting_rule_versions')),
 'inventorySerialTables',(SELECT count(*) FROM t WHERE table_schema='inventory' AND table_name ILIKE '%serial%'),
 'inventoryImeiColumns',(SELECT count(*) FROM information_schema.columns WHERE table_schema='inventory' AND column_name ILIKE '%imei%'))
)::text;
"""
    return json.loads(command(["psql","-XAt","-v","ON_ERROR_STOP=1","-d",db,"-c",q],root))
def trx_results(path):
    root=ET.parse(path).getroot()
    return [{"name":e.attrib.get("testName",""),"outcome":e.attrib.get("outcome","")} for e in root.iter() if e.tag.endswith("UnitTestResult")]
def main():
    ap=argparse.ArgumentParser(); ap.add_argument("--repo-root",type=Path,default=Path.cwd()); ap.add_argument("--database",required=True); a=ap.parse_args()
    root=a.repo_root.resolve(); out=root/"artifacts/finance-7d"; trdir=out/"TestResults"; trdir.mkdir(parents=True,exist_ok=True)
    command([sys.executable,"scripts/ci/validate_accounting_conflict_registry.py","--repo-root",str(root)],root)
    doc=load(root/"docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md")
    ids=re.findall(r'^\|\s*((?:MDG-FIN-GATE|MDG-COA-GATE)-\d{3}|MDG-FIN-(?:ATOMIC|IDEM|REV|PERIOD|COA|TAX|SUBLEDGER|IMEI)-\d{3})\s*\|',doc,re.M)
    expected=FE+COA+SHARED
    if len(ids)!=67 or len(set(ids))!=67 or set(ids)!=set(expected): raise RuntimeError("The controlled 7D registry is not exactly 67 unique Test IDs.")
    paths=trait_map(root)
    src=load(root/"tests/MDGsm.Domain.Tests/Accounting/AccountingDomainTests.cs")
    block=re.search(r'FinancialEventCases[\s\S]{0,100}?=\s*\[(.*?)\n\s*\];',src,re.S)
    if not block or re.findall(r'"(MDG-FIN-GATE-\d{3})"',block.group(1))!=FE: raise RuntimeError("FE 39-case theory crosswalk is incomplete.")
    theory="Every_financial_event_without_an_accepted_rule_is_blocked"
    runnable=FE+COA+[x for x in SHARED if x not in BLOCKED]
    for item in COA+[x for x in SHARED if x not in BLOCKED]:
        if not paths.get(item): raise RuntimeError(f"No xUnit TestId method exists for {item}.")
    trx=trdir/"finance-7d.trx"
    output=command(["dotnet","test","tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj","--configuration","Release","--no-restore",
      "--filter","FullyQualifiedName~MDGsm.Domain.Tests.Accounting&Category!=Integration",
      "--logger","trx;LogFileName=finance-7d.trx","--results-directory",str(trdir)],root)
    (trdir/"dotnet-test.log").write_text(output,encoding="utf-8")
    if not trx.exists():
        found=list(trdir.rglob("*.trx"))
        if not found: raise RuntimeError("dotnet test produced no TRX file.")
        trx=found[-1]
    tests=trx_results(trx); good=[t for t in tests if t["outcome"].lower()=="passed"]
    bad=[t for t in tests if t["outcome"].lower() not in ("passed","skipped","notexecuted")]
    results={}
    for item in FE:
        ok=[t["name"] for t in good if theory in t["name"] and item in t["name"]]
        fail=[t["name"] for t in bad if theory in t["name"] and item in t["name"]]
        results[item]={"status":"PASS" if len(ok)==1 and not fail else "FAIL","testNames":ok+fail}
    for item in COA+[x for x in SHARED if x not in BLOCKED]:
        names=paths.get(item,[])
        ok=[t["name"] for t in good if any(name in t["name"] for name in names)]
        fail=[t["name"] for t in bad if any(name in t["name"] for name in names)]
        results[item]={"status":"PASS" if ok and not fail else "FAIL","methods":names,"testNames":ok+fail}
    for item,reason in BLOCKED.items(): results[item]={"status":"BLOCKED","reason":reason}
    if set(results)!=set(expected): raise RuntimeError("Executed results are not the exact controlled 67-ID set.")
    failed=[x for x,v in results.items() if v["status"]=="FAIL"]; passed=sum(v["status"]=="PASS" for v in results.values()); blocked=sum(v["status"]=="BLOCKED" for v in results.values())
    db=query_db(a.database,root); orphans=db["orphanCounts"]; m=db["matrix"]
    assertions={
      "PostgreSQL18":db["serverVersionNum"]//10000==18,
      "migrationHistory55_64":db["migrationHistory"]["count"]==55 and db["migrationHistory"]["maxVersion"]==64,
      "events39":m["events"]==39,"fields1209":m["fields"]==1209,"lines78":m["lines"]==78,"candidates76":m["candidates"]==76,
      "allEventsPostingBlocked":m["postingBlocked"]==39,"noAcceptedPositiveRules":m["acceptedPositivePostingRules"]==0,
      "allOrphanCountsZero":all(v==0 for v in orphans.values())
    }
    db_fail=[k for k,v in assertions.items() if not v]
    if os.environ.get("MDGSM_7D_POSTGRES_PROOF")!="PASS" or os.environ.get("MDGSM_7D_REPLAY_PROOF")!="PASS" or os.environ.get("MDGSM_7D_CONCURRENCY_PROOF")!="PASS" or os.environ.get("MDGSM_7D_ROLLBACK_PROOF")!="PASS" or os.environ.get("MDGSM_7D_IMMUTABILITY_PROOF")!="PASS":
        raise RuntimeError("One or more PostgreSQL proof steps did not record PASS.")
    sha=command(["git","rev-parse","HEAD"],root).strip(); workflow_sha=os.environ.get("GITHUB_SHA")
    hashes={p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in FILES if (root/p).is_file()}
    decision="BLOCKED" if blocked or failed or db_fail else "READY_FOR_INDEPENDENT_REVIEW"
    payload={"schemaVersion":1,"stage":"COA-7D","generatedAtUtc":datetime.now(timezone.utc).isoformat(),"gitSha":sha,"workflowEventSha":workflow_sha,
      "testRegistryCount":67,"passed":passed,"blocked":blocked,"failed":len(failed),"results":results,
      "trxPath":str(trx.relative_to(root)),"database":db,"databaseAssertions":assertions,"databaseFailures":db_fail,
      "environmentProofs":{"postgres":"PASS","replay":"PASS","concurrency":"PASS_ENGINE_PRIMITIVE_ONLY","rollback":"PASS_SUBTRANSACTION_PRIMITIVE_ONLY","immutability":"PASS"},
      "sourceSha256":hashes,"acceptanceDecision":decision,"evidenceStatus":"NOT_ACCEPTED","independentReview":"PENDING","postingRelease":"NOT_GRANTED",
      "remainingDifferences":["The four BLOCKED tests need real Accounting transaction/Inventory runtime paths.","No accepted positive Posting Rules exist; journal posting remains blocked.","Migration 0050 now implements and tests opening-balance-only Journal/JournalLine persistence; general FE Posting remains gated because positive 7B rules and source adapters are absent.","The current COA scope does not contain Inventory active-IMEI physical uniqueness.","The database concurrency and rollback probes prove PostgreSQL primitives, not business-level financial atomicity.","No production database was accessed or changed."]}
    out.mkdir(parents=True,exist_ok=True)
    (out/"acceptance.json").write_text(json.dumps(payload,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
    (out/"orphan-report.json").write_text(json.dumps(orphans,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
    summary=["# COA 7D Execution Evidence","",f"- SHA: `{sha}`",f"- PostgreSQL: {db['serverVersion']}",f"- Test IDs: 67",f"- PASS: {passed}",f"- BLOCKED: {blocked}",f"- FAIL: {len(failed)}",f"- Orphan rows: {sum(orphans.values())}",f"- Acceptance: {decision}","- Independent review: PENDING","- Posting Release: NOT_GRANTED","","## Blocked IDs",""]
    summary += [f"- {i}: {v['reason']}" for i,v in results.items() if v["status"]=="BLOCKED"]
    summary += ["","## Runtime surfaces",""]+[f"- {k}: {v}" for k,v in db["runtimeSurfaces"].items()]
    summary += ["","## Database assertions",""]+[f"- {'PASS' if v else 'FAIL'}: {k}" for k,v in assertions.items()]
    summary += ["","This evidence does not establish production Posting, financial GL/Inventory rollback or IMEI uniqueness where no persistent runtime path exists.",""]
    (out/"acceptance-summary.md").write_text("\n".join(summary),encoding="utf-8")
    print(f"7D evidence SHA={sha}: PASS={passed}, BLOCKED={blocked}, FAIL={len(failed)}, databaseFailures={len(db_fail)}, decision={decision}")
    return 1 if failed or db_fail else 0
if __name__=="__main__":
    try: raise SystemExit(main())
    except Exception as e:
        print(f"7D evidence collection failed: {e}",file=sys.stderr); raise SystemExit(1)
