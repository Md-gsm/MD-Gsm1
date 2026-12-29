#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB is required}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing Migration 0058 proof on a non-CI-disposable database: $MDGSM_TEST_DB" >&2
  exit 2
fi

server_version="$(psql -XAt -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c 'SHOW server_version_num;')"
if [[ ! "$server_version" =~ ^18[0-9]{4}$ ]]; then
  echo "Migration 0058 proof requires PostgreSQL 18; found $server_version." >&2
  exit 2
fi

marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing Migration 0058 proof: disposable database marker is absent." >&2
  exit 2
fi

python3 scripts/ci/validate_accounting_coa_effective_access_0058.py
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f database/operations/accounting-first-run-runtime-role-grants.sql
psql -X -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-effective-access-0058-proof.sql
echo "PASS: Migration 0058 effective COA access on PostgreSQL 18."
