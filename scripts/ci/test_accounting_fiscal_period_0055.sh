#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must point to a marked disposable PostgreSQL 18 database}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
db="$MDGSM_TEST_DB"
name="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c 'SELECT current_database();')"
marker="$(psql -XAt -d postgres -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$name';")"
if [[ ! "$name" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]] || [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
    echo "Refusing FiscalPeriod proof outside a marked disposable database." >&2
    exit 2
fi

psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$root/tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/fiscal-period-lifecycle-0055-proof.sql"

fixture="$(psql -XAt -F '|' -d "$db" -v ON_ERROR_STOP=1 -c "
SELECT a.account_id::text || '|' || s.session_id::text || '|' ||
       (SELECT period_id::text FROM accounting.fiscal_periods WHERE starts_on=DATE '2054-03-21') || '|' ||
       (SELECT period_id::text FROM accounting.fiscal_periods WHERE starts_on=DATE '2055-03-21')
  FROM identity.accounts a
  JOIN identity.sessions s ON s.account_id=a.account_id
 WHERE a.login_name_normalized='FP_PROOF_ACCOUNTANT' AND s.revoked_at_utc IS NULL
 ORDER BY s.created_at_utc DESC LIMIT 1;")"
IFS='|' read -r actor session period_insert period_close <<< "$fixture"
for id in "$actor" "$session" "$period_insert" "$period_close"; do
    [[ "$id" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "Invalid FiscalPeriod proof fixture: $id" >&2; exit 1; }
done

tmp="$(mktemp -d)"
first_pid=""
close_pid=""
cleanup() {
    [[ -z "$first_pid" ]] || kill "$first_pid" 2>/dev/null || true
    [[ -z "$close_pid" ]] || kill "$close_pid" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT

# Race 1: a Draft document insert locks the period first. Close must wait,
# observe the committed Draft and reject.
cat >"$tmp/insert-first.sql" <<SQL
BEGIN;
SET application_name='fp-lifecycle-insert-first';
SELECT uuidv7() AS document_id, uuidv7() AS event_id \\gset
INSERT INTO accounting.audit_outbox_events
    (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
VALUES (:'event_id'::uuid,'OpeningBalanceDocumentCreated',:'document_id'::uuid,1,'$actor',uuidv7()::text,
        jsonb_build_object('proof','concurrent insert wins period lock'));
INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES (:'event_id'::uuid);
INSERT INTO accounting.opening_balance_documents
    (document_id,organization_id,fiscal_period_id,document_kind,document_date,
     source_document_reference,status,created_by,created_audit_intent_id)
SELECT :'document_id'::uuid,organization_id,period_id,'OPENING',starts_on,
       'FP-LIFECYCLE-RACE-INSERT-'||:'document_id','DRAFT','$actor',:'event_id'::uuid
  FROM accounting.fiscal_periods WHERE period_id='$period_insert'::uuid;
SELECT pg_sleep(2);
COMMIT;
SQL
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$tmp/insert-first.sql" >"$tmp/insert-first.out" 2>&1 &
first_pid=$!

ready=0
for _ in $(seq 1 80); do
    active="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='fp-lifecycle-insert-first' AND state='active' AND query ILIKE '%pg_sleep%';")"
    if [[ "$active" == "1" ]]; then ready=1; break; fi
    sleep 0.1
done
if [[ "$ready" != "1" ]]; then
    cat "$tmp/insert-first.out" >&2 || true
    echo "Draft insert writer did not reach the lock barrier." >&2
    exit 1
fi

set +e
psql -X -d "$db" -v ON_ERROR_STOP=1 -c "
SELECT * FROM accounting.close_fiscal_period(
 '$actor'::uuid,'$session'::uuid,1,uuidv7(),'$period_insert'::uuid,1,
 repeat('b',64),'Concurrent close waits for a draft insert',
 TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);" >"$tmp/close-after-insert.out" 2>&1
close_insert_status=$?
set -e
wait "$first_pid"
first_pid=""
if [[ "$close_insert_status" -eq 0 ]] || ! grep -qi 'draft Journals or opening-balance documents remain' "$tmp/close-after-insert.out"; then
    cat "$tmp/insert-first.out" "$tmp/close-after-insert.out" >&2
    echo "Insert-first race did not block close behind the unfinalized document." >&2
    exit 1
fi
state="$(psql -XAt -F '|' -d "$db" -v ON_ERROR_STOP=1 -c "
SELECT p.status || '|' || (SELECT count(*) FROM accounting.opening_balance_documents d
 WHERE d.fiscal_period_id=p.period_id AND d.status='DRAFT')
FROM accounting.fiscal_periods p WHERE p.period_id='$period_insert'::uuid;")"
[[ "$state" == "Open|1" ]] || { echo "Unexpected insert-first state: $state" >&2; exit 1; }

# Race 2: close obtains the period row lock first. Draft insert waits and
# then fails when it rechecks the Closed period.
cat >"$tmp/close-first.sql" <<SQL
BEGIN;
SET application_name='fp-lifecycle-close-first';
SELECT * FROM accounting.close_fiscal_period(
 '$actor'::uuid,'$session'::uuid,1,uuidv7(),'$period_close'::uuid,1,
 repeat('c',64),'Close holds the period lock before the competing insert',
 TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
SELECT pg_sleep(2);
COMMIT;
SQL
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$tmp/close-first.sql" >"$tmp/close-first.out" 2>&1 &
close_pid=$!

ready=0
for _ in $(seq 1 80); do
    active="$(psql -XAt -d "$db" -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='fp-lifecycle-close-first' AND state='active' AND query ILIKE '%pg_sleep%';")"
    if [[ "$active" == "1" ]]; then ready=1; break; fi
    sleep 0.1
done
if [[ "$ready" != "1" ]]; then
    cat "$tmp/close-first.out" >&2 || true
    echo "Close-first writer did not reach the lock barrier." >&2
    exit 1
fi

cat >"$tmp/insert-after-close.sql" <<SQL
BEGIN;
SELECT uuidv7() AS document_id, uuidv7() AS event_id \\gset
INSERT INTO accounting.audit_outbox_events
    (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
VALUES (:'event_id'::uuid,'OpeningBalanceDocumentCreated',:'document_id'::uuid,1,'$actor',uuidv7()::text,
        jsonb_build_object('proof','closed period insert must reject'));
INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES (:'event_id'::uuid);
INSERT INTO accounting.opening_balance_documents
    (document_id,organization_id,fiscal_period_id,document_kind,document_date,
     source_document_reference,status,created_by,created_audit_intent_id)
SELECT :'document_id'::uuid,organization_id,period_id,'OPENING',starts_on,
       'FP-LIFECYCLE-RACE-CLOSED-'||:'document_id','DRAFT','$actor',:'event_id'::uuid
  FROM accounting.fiscal_periods WHERE period_id='$period_close'::uuid;
COMMIT;
SQL
set +e
psql -X -d "$db" -v ON_ERROR_STOP=1 -f "$tmp/insert-after-close.sql" >"$tmp/insert-after-close.out" 2>&1
insert_close_status=$?
set -e
wait "$close_pid"
close_pid=""
if [[ "$insert_close_status" -eq 0 ]] || ! grep -qi 'FiscalPeriod' "$tmp/insert-after-close.out"; then
    cat "$tmp/close-first.out" "$tmp/insert-after-close.out" >&2
    echo "Close-first race allowed a Draft insert after close." >&2
    exit 1
fi
state="$(psql -XAt -F '|' -d "$db" -v ON_ERROR_STOP=1 -c "
SELECT p.status || '|' || (SELECT count(*) FROM accounting.opening_balance_documents d
 WHERE d.fiscal_period_id=p.period_id)
FROM accounting.fiscal_periods p WHERE p.period_id='$period_close'::uuid;")"
[[ "$state" == "Closed|0" ]] || { echo "Unexpected close-first state: $state" >&2; exit 1; }

echo "PASS: PostgreSQL 18 both FiscalPeriod insert/close lock-order races."
