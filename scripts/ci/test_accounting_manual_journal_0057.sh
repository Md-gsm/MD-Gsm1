#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must point to a marked disposable PostgreSQL 18 database}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
db="$MDGSM_TEST_DB"
name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$name';")"
server_major="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;")"
if [[ ! "$name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] ||
   [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]] ||
   [[ "$server_major" != "18" ]]; then
    echo "Refusing Manual Journal proof outside a marked disposable PostgreSQL 18 database." >&2
    exit 2
fi

python3 scripts/ci/validate_accounting_manual_journal_0057.py --repo-root "$root"

dotnet test tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj --configuration Release --no-restore \
    --filter "FullyQualifiedName~ManualJournalLifecycleServiceTests" \
    --logger "trx;LogFileName=manual-journal-lifecycle-unit.trx" \
    --results-directory artifacts/finance-7d/TestResults

proof="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql"
# First pass proves all database constraints, exact retries, Draft/Finalize/CORRECTION/REVERSAL
# and immutability, then rolls every fixture back.
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$proof"

# Second pass deliberately commits a single balanced Draft only inside this marked
# disposable database so two independent PostgreSQL sessions can race the real Finalize routine.
psql -X -d "$db" -v ON_ERROR_STOP=1 -v manual_journal_commit_fixture=1 \
    -c "SET mdgsm.manual_journal_concurrency_setup='on';" -f "$proof"

fixture="$(psql -XAt -F '|' -d "$db" -v ON_ERROR_STOP=1 -c "
    SELECT actor_account_id,session_id,credential_version,journal_id,command_id,
           idempotency_key,request_sha256,reason
      FROM public.mdgsm_ci_manual_journal_0057_concurrency_fixture
     WHERE fixture_key='single-finalize-race';")"
if [[ -z "$fixture" ]]; then
    echo "Manual Journal concurrent Finalize fixture was not committed to the disposable database." >&2
    exit 1
fi
IFS='|' read -r actor session credential journal command idem digest reason <<< "$fixture"
for value in "$actor" "$session" "$journal" "$command" "$idem" "$digest"; do
    [[ -n "$value" ]] || { echo "Manual Journal concurrency fixture has a missing identity/digest." >&2; exit 1; }
done

first_log="/tmp/manual-journal-0057-first-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}.log"
second_log="/tmp/manual-journal-0057-second-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}.log"
conflict_log="/tmp/manual-journal-0057-conflict-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}.log"

(
    psql -XAt -d "$db" -v ON_ERROR_STOP=1 \
        -v actor="$actor" -v session="$session" -v credential="$credential" \
        -v command="$command" -v idem="$idem" -v digest="$digest" \
        -v journal="$journal" -v reason="$reason" >"$first_log" 2>&1 <<'SQL'
BEGIN;
SELECT outcome FROM accounting.finalize_manual_journal(
    :'actor'::uuid,:'session'::uuid,:credential::bigint,:'command'::uuid,
    :'idem',:'digest',:'journal'::uuid,2,:'reason');
SELECT pg_sleep(2);
COMMIT;
SQL
) &
first_pid=$!
sleep 0.25
(
    psql -XAt -d "$db" -v ON_ERROR_STOP=1 \
        -v actor="$actor" -v session="$session" -v credential="$credential" \
        -v command="$command" -v idem="$idem" -v digest="$digest" \
        -v journal="$journal" -v reason="$reason" >"$second_log" 2>&1 <<'SQL'
SELECT outcome FROM accounting.finalize_manual_journal(
    :'actor'::uuid,:'session'::uuid,:credential::bigint,:'command'::uuid,
    :'idem',:'digest',:'journal'::uuid,2,:'reason');
SQL
) &
second_pid=$!
wait "$first_pid"
wait "$second_pid"

race_outcomes="$(cat "$first_log" "$second_log" | grep -E '^(FINALIZED|REPLAYED)$' | sort | tr '\n' ' ')"
if [[ "$race_outcomes" != "FINALIZED REPLAYED " ]]; then
    cat "$first_log" "$second_log" >&2
    echo "Concurrent Manual Journal Finalize did not produce exactly one FINALIZED and one REPLAYED result: $race_outcomes" >&2
    exit 1
fi

committed="$(psql -XAt -F '|' -d "$db" -v ON_ERROR_STOP=1 -c "
    SELECT j.status,j.version,
           (SELECT count(*) FROM accounting.manual_journal_command_receipts r WHERE r.command_id='$command')::text,
           (SELECT count(*) FROM accounting.manual_journal_history h
             WHERE h.journal_id='$journal' AND h.event_type='FINALIZED')::text
      FROM accounting.journals j WHERE j.journal_id='$journal';")"
if [[ "$committed" != "FINALIZED|3|1|1" ]]; then
    echo "Concurrent Manual Journal Finalize left an unexpected canonical aggregate/receipt/history: $committed" >&2
    exit 1
fi

# Reusing the same command identity with a different digest must return 23505,
# not a second finalization or a fabricated successful replay.
set +e
psql -XAt -d "$db" -v ON_ERROR_STOP=1 \
    -v actor="$actor" -v session="$session" -v credential="$credential" \
    -v command="$command" -v idem="$idem" -v digest="$(printf '0%.0s' {1..64})" \
    -v journal="$journal" -v reason="$reason" >"$conflict_log" 2>&1 <<'SQL'
SELECT outcome FROM accounting.finalize_manual_journal(
    :'actor'::uuid,:'session'::uuid,:credential::bigint,:'command'::uuid,
    :'idem',:'digest',:'journal'::uuid,2,:'reason');
SQL
conflict_status=$?
set -e
if [[ "$conflict_status" -eq 0 ]] || ! grep -qi 'idempotency payload conflict' "$conflict_log"; then
    cat "$conflict_log" >&2
    echo "Manual Journal changed-payload replay was not rejected by the command boundary." >&2
    exit 1
fi

psql -X -d "$db" -v ON_ERROR_STOP=1 \
    -c "DROP TABLE IF EXISTS public.mdgsm_ci_manual_journal_0057_concurrency_fixture;"
echo "PASS: PostgreSQL 18 Manual Journal command lifecycle and two-session Finalize/replay race."
