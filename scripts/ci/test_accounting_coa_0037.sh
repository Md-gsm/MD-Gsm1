#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL database}"
if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_(ci_disposable|identityaccess_disposable)_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing COA 0037 proof on non-disposable database name: $MDGSM_TEST_DB" >&2
  exit 2
fi
marker="$(psql -d postgres -tA -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing COA 0037 proof: database marker is absent." >&2
  exit 2
fi

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0037-proof.sql

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0037-concurrency-first.sql >"$tmp/first.out" 2>"$tmp/first.err" &
first_pid=$!
ready=false
for _ in $(seq 1 50); do
  active="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND state='active' AND query LIKE 'SELECT pg_sleep(5)%';")"
  if [[ "$active" == '1' ]]; then ready=true; break; fi
  sleep 0.1
done
if [[ "$ready" != true ]]; then
  if kill -0 "$first_pid" 2>/dev/null; then kill "$first_pid" || true; fi
  wait "$first_pid" || true
  cat "$tmp/first.out" "$tmp/first.err" >&2
  echo 'First concurrent writer did not reach its lock-holding phase; see the SQL output above.' >&2
  exit 1
fi
set +e
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0037-concurrency-second.sql >"$tmp/second.out" 2>"$tmp/second.err"
second_status=$?
wait "$first_pid"
first_status=$?
set -e
if [[ "$first_status" -ne 0 ]]; then cat "$tmp/first.err" >&2; echo 'First concurrent definition writer unexpectedly failed.' >&2; exit 1; fi
if [[ "$second_status" -eq 0 ]]; then echo 'Concurrent duplicate definition version was unexpectedly accepted.' >&2; exit 1; fi
if ! grep -q 'definition version must advance exactly once' "$tmp/second.err"; then cat "$tmp/second.err" >&2; echo 'Second writer failed for an unexpected reason.' >&2; exit 1; fi
state="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='1101';")"
expected_state="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT max(definition_version)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='1101';")"
if [[ "$state" != "$expected_state" ]]; then echo "Concurrent version state mismatch: expected $expected_state, found $state" >&2; exit 1; fi
current_channels="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "
SELECT
 count(*) FILTER (WHERE c.channel='MANUAL_JOURNAL' AND c.disposition='BLOCKED')::text
 || '|' ||
 count(*) FILTER (WHERE c.channel='AUTOMATIC_POSTING' AND c.disposition='BLOCKED')::text
 || '|' || count(c.account_code)::text
FROM accounting.coa_current_account_definitions d
JOIN accounting.coa_account_registry r
  ON r.account_code=d.account_code
 AND r.record_kind='ACCOUNT'
 AND r.account_id IS NOT NULL
 AND r.account_code<>'110809'
LEFT JOIN accounting.coa_account_channel_dispositions c
  ON c.account_code=d.account_code
 AND c.definition_version=d.definition_version
 AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING');
")"
if [[ "$current_channels" != "81|81|162" ]]; then
  echo "Current COA channel dispositions must remain 81 Manual + 81 Automatic BLOCKED (162 rows); found $current_channels" >&2
  exit 1
fi
if [[ "$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM accounting.coa_account_channel_dispositions WHERE disposition<>'BLOCKED';")" != "0" ]]; then
  echo "Historical channel dispositions must all remain BLOCKED." >&2
  exit 1
fi


: "${ConnectionStrings__MDGsmDatabase:?The application migration runner connection string is required for checksum proof}"
: "${MDGSM_MIGRATION_LOGIN_ROLE:?Migration LOGIN role is required for checksum proof}"
: "${MDGSM_MIGRATION_OWNER_ROLE:?Schema-owner role is required for checksum proof}"
original_sha="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=37;")"
if [[ ! "$original_sha" =~ ^[0-9a-f]{64}$ ]]; then echo 'Migration 0037 checksum witness is missing or malformed.' >&2; exit 1; fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=37;"
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/checksum.out" 2>&1
checksum_status=$?
set -e
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original_sha' WHERE migration_version=37;"
if [[ "$checksum_status" -eq 0 ]] || ! grep -q 'name or checksum mismatch' "$tmp/checksum.out"; then cat "$tmp/checksum.out" >&2; echo 'Migration runner did not reject a changed applied checksum.' >&2; exit 1; fi

echo 'PASS: COA 0037 PostgreSQL 18 registry, provenance, fail-closed, immutability, version, cycle, rollback, concurrency, replay and changed-checksum proofs.'
