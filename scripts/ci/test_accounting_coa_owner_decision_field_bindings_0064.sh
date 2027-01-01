#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL 18 database}"
: "${ConnectionStrings__MDGsmDatabase:?Application migration-runner connection string is required}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

db="$MDGSM_TEST_DB"
migration="database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql"
proof="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-owner-decision-field-bindings-0064-proof.sql"
validator="scripts/ci/validate_accounting_coa_owner_decision_field_bindings_0064.py"
source_sha="$(sha256sum "$migration" | awk '{print $1}')"
ledger_sha="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=64;")"
history="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;")"
database_name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$database_name';")"
server_major="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;")"

if [[ ! "$database_name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] ||
   [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]] ||
   [[ "$server_major" != "18" ]]; then
    echo "Refusing Migration 0064 proof outside a marked disposable PostgreSQL 18 database." >&2
    exit 2
fi
if [[ "$history" != "55|65" ]]; then
    echo "Migration history must be 55|65 after Migration 0064; found '$history'." >&2
    exit 1
fi
if [[ "$source_sha" != "$ledger_sha" ]]; then
    echo "Migration 0064 source SHA-256 does not match the application migration ledger." >&2
    exit 1
fi

python3 "$validator" --repo-root "$repo_root"
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$proof"
echo "PASS: Migration 0064 reference-only binding, exact identity/version/decision/source checks, append-only guards and Posting fail-closed proof."

replay="$(dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore 2>&1)"
echo "$replay"
grep -q 'newlyApplied=0;' <<<"$replay"

tmp="$(mktemp -d)"
stored="$ledger_sha"
corrupted=0
restore_checksum() {
    if [[ "$corrupted" == 1 ]]; then
        psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=64;" >/dev/null
    fi
    rm -rf "$tmp"
}
trap restore_checksum EXIT

psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=64;"
corrupted=1
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/out" 2>&1
status=$?
set -e
if [[ "$status" -eq 0 ]] || ! grep -qi 'name or checksum mismatch' "$tmp/out"; then
    cat "$tmp/out" >&2
    echo "Migration 0064 changed checksum was not rejected by the application runner." >&2
    exit 1
fi
psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=64;"
corrupted=0
echo "PASS: Migration 0064 exact replay and changed-checksum rejection."
