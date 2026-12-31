#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL 18 database}"
: "${ConnectionStrings__MDGsmDatabase:?Application migration-runner connection string is required}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

db="$MDGSM_TEST_DB"
migration="database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql"
proof="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-evidence-0062-proof.sql"
validator="scripts/ci/validate_accounting_coa_conflict_resolution_0062.py"
first="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-first.sql"
second="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-second.sql"
source_sha="$(sha256sum "$migration" | awk '{print $1}')"
ledger_sha="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=62;")"
history="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;")"
database_name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$database_name';")"
server_major="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;")"

if [[ ! "$database_name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] ||
   [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]] ||
   [[ "$server_major" != "18" ]]; then
    echo "Refusing Migration 0062 proof outside a marked disposable PostgreSQL 18 database." >&2
    exit 2
fi
if [[ "$history" != "53|62" ]]; then
    echo "Migration history must be 53|62 after Migration 0062; found '$history'." >&2
    exit 1
fi
if [[ "$source_sha" != "$ledger_sha" ]]; then
    echo "Migration 0062 source SHA-256 does not match the application migration ledger." >&2
    exit 1
fi

python3 "$validator" --repo-root "$repo_root"
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$proof"
echo "PASS: Migration 0062 PostgreSQL 18 evidence, source lineage, immutable guards, negative cases and Posting fail-closed proof."

# Exact replay must be a no-op; changed SQL bytes must be rejected by the runner.
replay="$(dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore 2>&1)"
echo "$replay"
grep -q 'newlyApplied=0;' <<<"$replay"

# An already-applied DISPOSABLE_ONLY migration must still fail closed after its
# marker is removed. Restore the exact original marker even when the negative
# runner assertion fails.
marker_removed=0
old_confirmation="$(printenv MDGSM_UNMARKED_DB_CONFIRMATION || true)"
restore_database_marker() {
    if [[ "$marker_removed" == 1 ]]; then
        psql -X -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE \"$database_name\" IS '$marker';" >/dev/null
        marker_removed=0
    fi
}
trap restore_database_marker EXIT
psql -X -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE \"$database_name\" IS NULL;" >/dev/null
marker_removed=1
export MDGSM_UNMARKED_DB_CONFIRMATION='APPLY-TO-NON-DISPOSABLE-DATABASE'
unmarked_tmp="$(mktemp)"
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore -- --allow-unmarked-database >"$unmarked_tmp" 2>&1
unmarked_status=$?
set -e
if [[ "$unmarked_status" -eq 0 ]] || ! grep -qi 'already contains disposable-only migration 62' "$unmarked_tmp"; then
    cat "$unmarked_tmp" >&2
    rm -f "$unmarked_tmp"
    echo "Application migration runner accepted an already-applied disposable-only migration after the database marker was removed." >&2
    exit 1
fi
rm -f "$unmarked_tmp"
restore_database_marker
trap - EXIT
if [[ -n "$old_confirmation" ]]; then export MDGSM_UNMARKED_DB_CONFIRMATION="$old_confirmation"; else unset MDGSM_UNMARKED_DB_CONFIRMATION; fi
echo "PASS: Migration 0062 remains fail-closed when an already-applied disposable-only migration loses its marker."

tmp="$(mktemp -d)"
stored="$ledger_sha"
corrupted=0
restore_checksum() {
    if [[ "$corrupted" == 1 ]]; then
        psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=62;" >/dev/null
    fi
    rm -rf "$tmp"
}
trap restore_checksum EXIT

psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=62;"
corrupted=1
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/out" 2>&1
status=$?
set -e
if [[ "$status" -eq 0 ]] || ! grep -qi 'name or checksum mismatch' "$tmp/out"; then
    cat "$tmp/out" >&2
    echo "Migration 0062 changed checksum was not rejected by the application runner." >&2
    exit 1
fi
psql -X -d "$db" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=62;"
corrupted=0
echo "PASS: Migration 0062 exact replay and changed-checksum rejection."

# The checksum fault has been fully restored; release its EXIT cleanup before
# installing the separate two-session race cleanup below.
rm -rf "$tmp"
trap - EXIT

# Real two-session race: DefinitionVersion append owns the shared advisory lock;
# a concurrent evidence insert must wait, then reject the now-stale version.
tmp_race="$(mktemp -d)"
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$first" >"$tmp_race/first.log" 2>&1 &
first_pid=$!
cleanup_race() {
    if kill -0 "$first_pid" 2>/dev/null; then wait "$first_pid" || true; fi
    rm -rf "$tmp_race"
}
trap cleanup_race EXIT
# Do not infer lock ownership from process liveness or a fixed sleep. Poll the
# transaction-scoped lock through a separate autocommit connection; a successful
# NOT pg_try_advisory_xact_lock means the first session owns the lock now.
lock_held=0
for ((attempt=0; attempt<100; attempt++)); do
    if ! kill -0 "$first_pid" 2>/dev/null; then
        cat "$tmp_race/first.log" >&2 || true
        echo "Migration 0062 concurrency winner exited before acquiring the shared account lock." >&2
        exit 1
    fi
    lock_probe="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT NOT pg_try_advisory_xact_lock(hashtext('110701'),370037);")"
    if [[ "$lock_probe" == "t" ]]; then
        lock_held=1
        break
    fi
    sleep 0.2
done
if [[ "$lock_held" -ne 1 ]]; then
    cat "$tmp_race/first.log" >&2 || true
    echo "Migration 0062 concurrency winner did not acquire the expected shared account lock within 20 seconds." >&2
    exit 1
fi
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$second" >"$tmp_race/second.log" 2>&1
wait "$first_pid"
if ! grep -q 'PASS: Migration 0062 stale evidence waited' "$tmp_race/second.log"; then
    cat "$tmp_race/first.log" "$tmp_race/second.log" >&2
    echo "Migration 0062 two-session stale-evidence race proof did not complete." >&2
    exit 1
fi
cat "$tmp_race/second.log"
rm -rf "$tmp_race"
trap - EXIT
echo "PASS: Migration 0062 PostgreSQL 18 Linux two-session advisory-lock race."
