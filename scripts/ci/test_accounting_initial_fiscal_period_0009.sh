#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must point to the marked disposable PostgreSQL database}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
db="$MDGSM_TEST_DB"

db_name="$(psql -d "$db" -Atq -v ON_ERROR_STOP=1 -c "SELECT current_database();")"
db_marker="$(psql -d "$db" -Atq -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = current_database();")"
if [[ ! "$db_name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] || [[ "$db_marker" != MDGSM_DISPOSABLE_TEST_DB* ]]; then
    echo "Refusing Migration 0009 proof outside the marked run-scoped disposable database." >&2
    exit 2
fi

psql -d "$db" -v ON_ERROR_STOP=1 -f "$root/tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/initial-fiscal-period-0009-proof.sql"
echo "PASS: Migration 0009 initial FiscalPeriod and immutable receipt proof completed on PostgreSQL 18 disposable database."
