#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must point to a marked disposable PostgreSQL 18 database}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
db="$MDGSM_TEST_DB"
name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$name';")"
if [[ ! "$name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] || [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
    echo "Refusing Manual Journal proof outside a marked CI-disposable PostgreSQL database." >&2
    exit 2
fi

python3 scripts/ci/validate_accounting_manual_journal_0057.py --repo-root "$root"
psql -X -d "$db" -v ON_ERROR_STOP=1 \
    -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql

echo "PASS: Migration 0057 Manual Journal lifecycle PostgreSQL 18 disposable proof."
