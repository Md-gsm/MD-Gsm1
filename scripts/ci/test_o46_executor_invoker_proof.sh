#!/usr/bin/env bash
set -euo pipefail

setup_sql="scripts/ci/o46_executor_invoker_setup.sql"
test_sql="scripts/ci/o46_executor_invoker_test.sql"
test_project="tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj"
summary_file="o46-executor-invoker-proof-summary.txt"

test -f "$setup_sql"
test -f "$test_sql"
test -f "$test_project"

server_version="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version;')"
server_version_num="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version_num;')"
[[ "$server_version" == 18.6* ]]
[[ "$server_version_num" == 180006 ]]

{
  printf 'Scope: CI_DISPOSABLE_POSTGRESQL_18_6_ONLY\n'
  printf 'Server: %s (%s)\n' "$server_version" "$server_version_num"
  printf 'Setup: create a dedicated disposable mdgsm database and O-46 fixture roles/schema/routines\n'
} | tee "$summary_file"

psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -c 'CREATE DATABASE mdgsm;' | tee -a "$summary_file"
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f "$setup_sql" | tee -a "$summary_file"
psql -X -U mdgsm_api_runtime -d mdgsm -v ON_ERROR_STOP=1 -f "$test_sql" | tee -a "$summary_file"

export MDGSM_O46_TEST_CONNECTION_STRING="Host=127.0.0.1;Port=5432;Database=mdgsm;Username=mdgsm_api_runtime;Timeout=15;Command Timeout=30;Pooling=true"
export MDGSM_O46_REQUIRE_POSTGRES_TESTS=true
dotnet test "$test_project" --configuration Release \
  --filter "FullyQualifiedName~O46PostgresRoutineExecutorTests" \
  --logger "console;verbosity=normal" 2>&1 | tee -a "$summary_file"

dotnet test "$test_project" --configuration Release \
  --filter "FullyQualifiedName~O46JournalRecoveryClassifierTests|FullyQualifiedName~O46JournalRecordCodecTests" \
  --logger "console;verbosity=normal" 2>&1 | tee -a "$summary_file"

sha256sum \
  .github/workflows/windows-preview-installer.yml \
  .github/workflows/o46-postgres-executor-proof.yml \
  docs/security/MDG-SECURITY-O46-REPLAY-RECONCILIATION-PROPOSAL-001_v0.6.md \
  scripts/ci/o46_executor_invoker_setup.sql \
  scripts/ci/o46_executor_invoker_test.sql \
  scripts/ci/test_o46_executor_invoker_proof.sh \
  src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46PostgresRoutineExecutor.cs \
  src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapCoordinator.cs \
  tests/MDGsm.Domain.Tests/IdentityAccess/O46PostgresRoutineExecutorTests.cs \
  tests/MDGsm.Domain.Tests/IdentityAccess/O46InitialProductOwnerBootstrapCoordinatorTests.cs | tee -a "$summary_file"

printf 'PASS: disposable O-46 SQL invoker proof and C# dedicated routine executor integration tests complete\n' | tee -a "$summary_file"
