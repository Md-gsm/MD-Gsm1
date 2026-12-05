#!/usr/bin/env bash
set -euo pipefail

setup_sql="scripts/ci/o46_executor_invoker_setup.sql"
test_sql="scripts/ci/o46_executor_invoker_test.sql"
verify_sql="scripts/ci/o46_executor_invoker_verify.sql"
dormant_sql="scripts/ci/o46_executor_dormant_test.sql"
activate_sql="scripts/maintenance/o46-activate-executor.sql"
test_project="tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj"
summary_file="o46-executor-invoker-proof-summary.txt"

test -f "$setup_sql"
test -f "$test_sql"
test -f "$verify_sql"
test -f "$dormant_sql"
test -f "$activate_sql"
maintenance_dispatcher="scripts/maintenance/Invoke-O46Maintenance.ps1"
test -f "$maintenance_dispatcher"
grep -Fq "Get-Service -Name 'MDGsmApi'" "$maintenance_dispatcher"
grep -Fq "Stop the MDGsmApi Windows Service before O-46" "$maintenance_dispatcher"
test -f "scripts/ci/o46_executor_expired_challenge_seed.sql"
test -f "$test_project"

server_version="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version;')"
server_version_num="$(psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SHOW server_version_num;')"
[[ "$server_version" == 18.6* ]]
[[ "$server_version_num" == 180006 ]]

{
  printf 'Scope: CI_DISPOSABLE_POSTGRESQL_18_6_ONLY\n'
  printf 'Server: %s (%s)\n' "$server_version" "$server_version_num"
  printf 'Setup: apply IdentityAccess 0003 + 0010 and the actual two-function O-46 Maintenance SQL source\n'
  printf 'Security: API-to-Executor SET-only edge; no direct relation privileges; no PUBLIC EXECUTE\n'
} | tee "$summary_file"

psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -c 'CREATE DATABASE mdgsm;' | tee -a "$summary_file"
psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE mdgsm IS 'MDGSM_DISPOSABLE_TEST_DB';" | tee -a "$summary_file"
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f "$setup_sql" | tee -a "$summary_file"

# Capture a full, read-only catalog snapshot before testing negative/activation paths.
psql -X -h 127.0.0.1 -U postgres -d mdgsm -v ON_ERROR_STOP=1 -v o46_allow_disposable_remote=true -f scripts/maintenance/o46-maintenance-preflight.sql | tee -a "$summary_file"
grep -Fq "PASS: O-46 read-only local PostgreSQL 18 preflight and catalog inventory completed." "$summary_file"

# Security-negative proof: Provision must reject ACL drift rather than REVOKE it.
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -c \
  "GRANT SELECT ON identity.accounts TO mdgsm_identity_bootstrap_fn_owner;" | tee -a "$summary_file"
if psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/maintenance/o46-provision.sql >> "$summary_file" 2>&1; then
  printf 'FAIL: Provision silently accepted/repaired an unexpected table ACL.\\n' | tee -a "$summary_file"
  exit 1
fi
table_drift="$(psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -Atqc \
  "SELECT has_table_privilege('mdgsm_identity_bootstrap_fn_owner','identity.accounts','SELECT');")"
[[ "$table_drift" == "t" ]]
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -c \
  "REVOKE SELECT ON identity.accounts FROM mdgsm_identity_bootstrap_fn_owner;" | tee -a "$summary_file"
# Restore the exact approved column-level ACL matrix after the deliberately
# broad table-level test grant was removed from this disposable fixture.
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/maintenance/o46-provision.sql | tee -a "$summary_file"
printf 'PASS: Provision rejected unexpected table ACL; fixture restored the exact approved column grants.\\n' | tee -a "$summary_file"

psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -c \
  "GRANT USAGE ON SCHEMA identity_bootstrap TO mdgsm_bootstrap_executor;" | tee -a "$summary_file"
if psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/maintenance/o46-provision.sql >> "$summary_file" 2>&1; then
  printf 'FAIL: Provision silently accepted/repaired premature Executor schema USAGE.\\n' | tee -a "$summary_file"
  exit 1
fi
executor_schema_drift="$(psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -Atqc \
  "SELECT has_schema_privilege('mdgsm_bootstrap_executor','identity_bootstrap','USAGE');")"
[[ "$executor_schema_drift" == "t" ]]
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -c \
  "REVOKE USAGE ON SCHEMA identity_bootstrap FROM mdgsm_bootstrap_executor;" | tee -a "$summary_file"
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/maintenance/o46-provision.sql | tee -a "$summary_file"
printf 'PASS: Provision rejected premature Executor schema USAGE and the clean fixture re-provisioned.\\n' | tee -a "$summary_file"

psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/maintenance/o46-install-routines.sql | tee -a "$summary_file"
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f scripts/ci/o46_executor_expired_challenge_seed.sql | tee -a "$summary_file"
psql -X -U mdgsm_api_runtime -d mdgsm -v ON_ERROR_STOP=1 -f "$dormant_sql" | tee -a "$summary_file"
psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f "$activate_sql" | tee -a "$summary_file"
psql -X -U mdgsm_api_runtime -d mdgsm -v ON_ERROR_STOP=1 -f "$test_sql" | tee -a "$summary_file"

export MDGSM_O46_TEST_CONNECTION_STRING="Host=127.0.0.1;Port=5432;Database=mdgsm;Username=mdgsm_api_runtime;Timeout=15;Command Timeout=30;Pooling=true"
export MDGSM_O46_REQUIRE_POSTGRES_TESTS=true
dotnet test "$test_project" --configuration Release \
  --filter "FullyQualifiedName~O46PostgresRoutineExecutorTests" \
  --logger "console;verbosity=normal" 2>&1 | tee -a "$summary_file"

psql -X -U postgres -d mdgsm -v ON_ERROR_STOP=1 -f "$verify_sql" | tee -a "$summary_file"

dotnet test "$test_project" --configuration Release \
  --filter "FullyQualifiedName~O46InitialProductOwnerBootstrapCoordinatorTests|FullyQualifiedName~O46OwnerBootstrapPipeDispatcherTests" \
  --logger "console;verbosity=normal" 2>&1 | tee -a "$summary_file"

dotnet test "$test_project" --configuration Release \
  --filter "FullyQualifiedName~O46JournalRecoveryClassifierTests|FullyQualifiedName~O46JournalRecordCodecTests" \
  --logger "console;verbosity=normal" 2>&1 | tee -a "$summary_file"

sha256sum \
  .github/workflows/o46-postgres-executor-proof.yml \
  .github/workflows/o46-windows-journal-recovery-proof.yml \
  database/migrations/0003_identityaccess_core.sql \
  database/migrations/0010_identityaccess_owner_bootstrap.sql \
  scripts/maintenance/o46-fixed-routines.sql \
  docs/security/MDG-SECURITY-O46-EXECUTION-AUTHORIZATION-ADDENDUM-001_v0.1.md \
  docs/security/MDG-SECURITY-O46-IMPLEMENTATION-STATUS-ADDENDUM-001_v0.1.md \
  scripts/ci/o46_executor_invoker_setup.sql \
  scripts/ci/o46_executor_invoker_test.sql \
  scripts/ci/o46_executor_invoker_verify.sql \
  scripts/ci/o46_executor_expired_challenge_seed.sql \
  scripts/ci/test_o46_executor_invoker_proof.sh \
  scripts/maintenance/o46-maintenance-preflight.sql \
  scripts/maintenance/o46-provision.sql \
  scripts/maintenance/o46-install-routines.sql \
  scripts/maintenance/o46-activate-executor.sql \
  scripts/ci/o46_executor_dormant_test.sql \
  scripts/maintenance/o46-verify-deployment.sql \
  scripts/maintenance/o46-reconcile-operation.sql \
  scripts/maintenance/o46-revoke-executor.sql \
  scripts/maintenance/o46-verify-revocation.sql \
  src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj \
  src/BuildingBlocks/MDGsm.Infrastructure/Persistence/DatabaseMigrationRunner.cs \
  scripts/maintenance/Invoke-O46Maintenance.ps1 \
  src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46PostgresRoutineExecutor.cs \
  src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapCoordinator.cs \
  tests/MDGsm.Domain.Tests/IdentityAccess/O46PostgresRoutineExecutorTests.cs | tee -a "$summary_file"

printf 'PASS: O-46 disposable PostgreSQL 18.6 real-routine proof and adapter tests complete\n' | tee -a "$summary_file"
