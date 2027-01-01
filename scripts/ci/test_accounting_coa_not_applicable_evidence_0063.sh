#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must point to a marked disposable PostgreSQL 18 database}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
db="$MDGSM_TEST_DB"
name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$name';")"
server_major="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;")"
history="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;")"
source_sha="$(sha256sum database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql | awk '{print $1}')"
ledger_sha="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=63;")"

if [[ ! "$name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] ||
   [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]] ||
   [[ "$server_major" != "18" ]]; then
    echo "Refusing Migration 0063 proof outside a marked disposable PostgreSQL 18 database." >&2
    exit 2
fi
if [[ "$history" != "56|65" ]]; then
    echo "Migration history must be 56|65 before Migration 0063 proof; found '$history'." >&2
    exit 1
fi
if [[ "$source_sha" != "$ledger_sha" ]]; then
    echo "Migration 0063 source SHA-256 does not match the application migration ledger." >&2
    exit 1
fi

python3 scripts/ci/validate_accounting_coa_not_applicable_evidence_0063.py --repo-root "$root"
psql -X -d "$db" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-not-applicable-evidence-0063-proof.sql
echo "PASS: Migration 0063 exact N/A source/account/field/version guard, legacy EffectiveTo quarantine, PostgreSQL 18 proof and Posting fail-closed boundary."
