#!/usr/bin/env bash
set -euo pipefail

setup_sql="scripts/ci/o46_executor_invoker_setup.sql"
test_sql="scripts/ci/o46_executor_invoker_test.sql"
summary_file="${RUNNER_TEMP:-/tmp}/o46-executor-invoker-proof-summary.txt"

test -f "$setup_sql"
test -f "$test_sql"

server_version="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version;')"
server_version_num="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version_num;')"
[[ "$server_version" == 18.6* ]]
[[ "$server_version_num" == 180006 ]]

{
  printf 'Scope: CI_DISPOSABLE_POSTGRESQL_18_6_ONLY\n'
  printf 'Server: %s (%s)\n' "$server_version" "$server_version_num"
  printf 'Setup: create only disposable O-46 fixture roles/schema/routines\n'
} | tee "$summary_file"

psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -f "$setup_sql" | tee -a "$summary_file"
psql -X -U mdgsm_api_runtime -d postgres -v ON_ERROR_STOP=1 -f "$test_sql" | tee -a "$summary_file"

printf 'PASS: disposable O-46 invoker-edge proof complete\n' | tee -a "$summary_file"
