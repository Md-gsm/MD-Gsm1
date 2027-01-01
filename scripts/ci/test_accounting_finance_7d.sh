#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB is required}"
: "${ConnectionStrings__MDGsmDatabase:?Application migration-runner connection string is required}"
: "${MDGSM_ACCOUNTING_TEST_CONNECTION_STRING:?Disposable PostgreSQL 18 opening-balance test connection string is required}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
python3 scripts/ci/validate_accounting_opening_balance_0050.py --repo-root "$root"
python3 scripts/ci/validate_accounting_coa_runtime_read_model_0052.py --repo-root "$root"
python3 scripts/ci/validate_accounting_general_posting_0053.py --repo-root "$root"
python3 scripts/ci/validate_accounting_coa_canonical_completion_0054.py --repo-root "$root"
python3 scripts/ci/validate_accounting_fiscal_period_lifecycle_0055.py --repo-root "$root"
if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]]; then echo "Refusing 7D proof on a non-CI-disposable database: $MDGSM_TEST_DB" >&2; exit 2; fi
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then echo "Refusing 7D proof: disposable database marker is absent." >&2; exit 2; fi

MDGSM_TEST_DB="$MDGSM_TEST_DB" bash scripts/ci/test_accounting_posting_matrix_0047.sh
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f database/operations/accounting-first-run-runtime-role-grants.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-runtime-read-privileges-0052-proof.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0051-all-active-proof.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/opening-balance-0050-proof.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/finance-7d-acceptance-proof.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-canonical-0054-proof.sql
bash scripts/ci/test_accounting_fiscal_period_0055.sh

bash scripts/ci/test_accounting_coa_access_0058.sh

bash scripts/ci/test_accounting_coa_domain_fields_0060.sh
bash scripts/ci/test_accounting_coa_header_attributes_0061.sh

# Export the exact current 81 x 30 Canonical evidence after all 0060/0061 writes.
mkdir -p artifacts/finance-7d
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-canonical-81x30-audit.sql

mkdir -p artifacts/finance-7d/TestResults
dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
  --filter "FullyQualifiedName~OpeningBalancePostgresIntegrationTests|FullyQualifiedName~ChartOfAccountsPostgresIntegrationTests|FullyQualifiedName~AccountClassVocabularyPostgresIntegrationTests" \
  --logger "trx;LogFileName=accounting-postgres-integration.trx" \
  --results-directory artifacts/finance-7d/TestResults

dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
  --filter "FullyQualifiedName~GenericPostingWriterTests" \
  --logger "trx;LogFileName=generic-posting-writer.trx" \
  --results-directory artifacts/finance-7d/TestResults

dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
  --filter "FullyQualifiedName~GenericPostingPostgresIntegrationTests" \
  --logger "trx;LogFileName=generic-posting-postgres.trx" \
  --results-directory artifacts/finance-7d/TestResults

dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
  --filter "FullyQualifiedName~FiscalPeriodLifecycleServiceTests|FullyQualifiedName~Fiscal_period_close_requires_all_reconciliations_and_reopen_requires_independent_approval" \
  --logger "trx;LogFileName=fiscal-period-lifecycle-unit.trx" \
  --results-directory artifacts/finance-7d/TestResults

schema="mdgsm_7d_probe_${GITHUB_RUN_ID:-0}_${GITHUB_RUN_ATTEMPT:-0}"
if [[ ! "$schema" =~ ^mdgsm_7d_probe_[0-9]+_[0-9]+$ ]]; then echo "Invalid 7D disposable probe schema." >&2; exit 2; fi
cleanup() { psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "DROP SCHEMA IF EXISTS \"$schema\" CASCADE;" >/dev/null 2>&1 || true; }
trap cleanup EXIT
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "CREATE SCHEMA \"$schema\";"
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "CREATE TABLE \"$schema\".identity_probe (
  source_module text NOT NULL, source_document_id text NOT NULL, source_event_id text NOT NULL,
  posting_purpose text NOT NULL, source_version text NOT NULL,
  PRIMARY KEY (source_module,source_document_id,source_event_id,posting_purpose,source_version)
);"

# Engine-level unique-key race only; this does not assert an Accounting application adapter.
(psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "BEGIN;
 INSERT INTO \"$schema\".identity_probe VALUES ('Sales','7d-sale-1','handover','SALE','1');
 SELECT pg_sleep(2); COMMIT;" >/tmp/finance-7d-first.log 2>&1) &
first_pid=$!
sleep 0.25
set +e
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "INSERT INTO \"$schema\".identity_probe VALUES ('Sales','7d-sale-1','handover','SALE','1');" >/tmp/finance-7d-second.log 2>&1
second_status=$?
set -e
wait "$first_pid"
if [[ "$second_status" -eq 0 ]] || ! grep -qi 'duplicate key value violates unique constraint' /tmp/finance-7d-second.log; then
  cat /tmp/finance-7d-first.log /tmp/finance-7d-second.log >&2
  echo "Concurrent duplicate-key probe did not reject the duplicate." >&2
  exit 1
fi
rows="$(psql -XAt -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM \"$schema\".identity_probe;")"
[[ "$rows" == "1" ]]
echo "PASS: PostgreSQL concurrent unique-key primitive; one row committed."

export MDGSM_7D_POSTGRES_PROOF=PASS
export MDGSM_7D_REPLAY_PROOF=PASS
export MDGSM_7D_CONCURRENCY_PROOF=PASS
export MDGSM_7D_ROLLBACK_PROOF=PASS
export MDGSM_7D_IMMUTABILITY_PROOF=PASS
python3 scripts/ci/run_finance_7d_acceptance.py --repo-root "$root" --database "$MDGSM_TEST_DB"

# Prove the pristine post-migration 0063 N/A baseline before stateful Manual/0062 fixtures append new COA definition versions.
bash scripts/ci/test_accounting_coa_not_applicable_evidence_0063.sh
# Migration 0064 persists exact Owner-decision field bindings and proves they cannot promote Canonical evidence.
bash scripts/ci/test_accounting_coa_owner_decision_field_bindings_0064.sh
bash scripts/ci/test_accounting_tax_field_ownership_0065.sh

# Manual Journal proof runs last: its concurrency fixture is committed only to this
# marked disposable database after all baseline Accounting/Finance acceptance gates.
bash scripts/ci/test_accounting_manual_journal_0057.sh
bash scripts/ci/test_accounting_manual_journal_0059.sh

dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
  --filter "FullyQualifiedName~AccountingClientWireContractTests" \
  --logger "trx;LogFileName=accounting-wire-contract-0058.trx" \
  --results-directory artifacts/finance-7d/TestResults

bash scripts/ci/test_accounting_coa_conflict_resolution_0062.sh
