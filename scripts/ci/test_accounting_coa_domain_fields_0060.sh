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
source_sha="$(sha256sum database/migrations/0060_accounting_coa_domain_field_evidence.sql | awk '{print $1}')"
ledger_sha="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=60;")"

if [[ ! "$name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] ||
   [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]] ||
   [[ "$server_major" != "18" ]]; then
    echo "Refusing Migration 0060 proof outside a marked disposable PostgreSQL 18 database." >&2
    exit 2
fi
if [[ "$history" != "55|65" ]]; then
    echo "Migration history must be 55|65 before Migration 0060 proof; found '$history'." >&2
    exit 1
fi
if [[ "$source_sha" != "$ledger_sha" ]]; then
    echo "Migration 0060 source SHA-256 does not match the application migration ledger." >&2
    exit 1
fi

python3 scripts/ci/validate_accounting_coa_domain_fields_0060.py --repo-root "$root"
psql -X -d "$db" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-domain-field-evidence-0060-proof.sql
echo "PASS: Migration 0060 exact source/ledger hash, preserved 81x30 historical evidence and current 81x28 projection, append-only guard, Manual ALLOW gate and Runtime read-only projection."
