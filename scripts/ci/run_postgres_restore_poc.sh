#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must name the run-scoped disposable database}"
: "${GITHUB_RUN_ID:?GITHUB_RUN_ID is required}"
: "${GITHUB_RUN_ATTEMPT:?GITHUB_RUN_ATTEMPT is required}"
: "${GITHUB_SHA:?GITHUB_SHA is required}"

if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_ci_disposable_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing non-disposable source database: $MDGSM_TEST_DB" >&2
  exit 2
fi

marker="$(psql -d "$MDGSM_TEST_DB" -At -v ON_ERROR_STOP=1 -c "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();")"
if [[ "$marker" != MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Source database marker is missing; refusing restore PoCs." >&2
  exit 2
fi

run_tag="${GITHUB_RUN_ID}_${GITHUB_RUN_ATTEMPT}"
tmp="${RUNNER_TEMP:-/tmp}/mdgsm-restore-poc-$run_tag"
mkdir -p "$tmp" artifacts

new_target() {
  local suffix="$1"
  local db="mdgsm_restore_poc_disposable_${run_tag}_${suffix}"
  if [[ ! "$db" =~ ^mdgsm_restore_poc_disposable_[0-9]+_[0-9]+_[a-z0-9]+$ ]]; then
    echo "Invalid restore target name: $db" >&2
    exit 2
  fi
  createdb "$db"
  psql -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE \"$db\" IS 'MDGSM_DISPOSABLE_TEST_DB; Gate D restore PoC; run $run_tag';" >/dev/null
  printf '%s' "$db"
}

snapshot() {
  local db="$1"
  psql -d "$db" -At -v ON_ERROR_STOP=1 -c "
    SELECT
      (SELECT count(*) FROM information_schema.tables WHERE table_schema='identity' AND table_type='BASE TABLE')::text || '|' ||
      (SELECT count(*) FROM identity.system_settings)::text || '|' ||
      (SELECT count(*) FROM identity.accounts)::text || '|' ||
      (SELECT count(*) FROM identity.sessions)::text || '|' ||
      (SELECT count(*) FROM identity.security_audit_events)::text || '|' ||
      (SELECT count(*) FROM mdgsm_migration_history)::text || '|' ||
      (SELECT max(migration_version)::text FROM mdgsm_migration_history);
  "
}

source_snapshot="$(snapshot "$MDGSM_TEST_DB")"
# Structural parity: normalized pg_dump schema covers columns/types, constraints,
# indexes, triggers, routines, sequences, extensions and schema-owned objects.
# Ownership and ACL/default-ACL are fingerprinted separately (except DR-07).
# Session-local pg_temp namespaces are ephemeral and are intentionally excluded from durable restore parity.
check_catalog_dump() {
  local db="$1"
  psql -d "$db" -At -v ON_ERROR_STOP=1 -c "
    SELECT jsonb_build_array(
      n.nspname, COALESCE(c.relname,t.typname,''), con.conname, con.contype,
      con.convalidated, con.condeferrable, con.condeferred, con.conislocal,
      con.coninhcount, COALESCE((
        SELECT jsonb_agg(a.attname ORDER BY k.ord)
        FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, ord)
        JOIN pg_attribute a
          ON a.attrelid=con.conrelid
         AND a.attnum=k.attnum
         AND NOT a.attisdropped
      ), '[]'::jsonb)::text, COALESCE(con.confkey::text,''),
      COALESCE(con.confrelid::regclass::text,''), con.confupdtype, con.confdeltype,
      con.confmatchtype
    )::text
    FROM pg_constraint con
    LEFT JOIN pg_class c ON c.oid=con.conrelid
    LEFT JOIN pg_type t ON t.oid=con.contypid
    JOIN pg_namespace n ON n.oid=COALESCE(c.relnamespace,t.typnamespace)
    WHERE con.contype='c'
      AND n.nspname NOT IN ('pg_catalog','information_schema')
      AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
    ORDER BY n.nspname, COALESCE(c.relname,t.typname,''), con.conname;
  "
}

schema_fingerprint() {
  local db="$1"
  # pg_dump's per-invocation restrict token and CHECK expression pretty-printing
  # are not stable across a restore/re-dump. Preserve all other DDL in the dump
  # fingerprint, and compare CHECK constraint inventory/metadata via pg_catalog.
  local ddl_hash
  ddl_hash="$(pg_dump --schema-only --no-owner --no-privileges "$db" |
    sed -E '/^--/d; /^$/d; /^\\(un)?restrict /d; /^[[:space:]]*CONSTRAINT .* CHECK /d' |
    sha256sum | awk '{print $1}')"
  local check_hash
  # CHECK column identity is compared by column name, not attnum: pg_dump/restore can compact dropped-column gaps.
  # Retain constraint identity, validation, deferrability, inheritance and all remaining metadata.
  check_hash="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c "
    SELECT md5(COALESCE(jsonb_agg(jsonb_build_array(
      n.nspname, COALESCE(c.relname,t.typname,''), con.conname, con.contype,
      con.convalidated, con.condeferrable, con.condeferred, con.conislocal,
      con.coninhcount, COALESCE((
        SELECT jsonb_agg(a.attname ORDER BY k.ord)
        FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, ord)
        JOIN pg_attribute a
          ON a.attrelid=con.conrelid
         AND a.attnum=k.attnum
         AND NOT a.attisdropped
      ), '[]'::jsonb)::text, COALESCE(con.confkey::text,''),
      COALESCE(con.confrelid::regclass::text,''), con.confupdtype, con.confdeltype,
      con.confmatchtype
    ) ORDER BY n.nspname, COALESCE(c.relname,t.typname,''), con.conname)::text, '[]'))
    FROM pg_constraint con
    LEFT JOIN pg_class c ON c.oid=con.conrelid
    LEFT JOIN pg_type t ON t.oid=con.contypid
    JOIN pg_namespace n ON n.oid=COALESCE(c.relnamespace,t.typnamespace)
    WHERE con.contype='c'
      AND n.nspname NOT IN ('pg_catalog','information_schema')
      AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%';
  ")"
  printf '%s|%s' "$ddl_hash" "$check_hash"
}

security_catalog_dump() {
  local db="$1"
  psql -d "$db" -At -v ON_ERROR_STOP=1 -c "
    SELECT item::text
    FROM (
      SELECT jsonb_build_array('namespace', n.nspname, pg_get_userbyid(n.nspowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(n.nspacl, acldefault('n', n.nspowner))) x WHERE NOT (x.grantee= n.nspowner AND x.grantor= n.nspowner)), '')) AS item
      FROM pg_namespace n WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('relation', n.nspname, c.relname, c.relkind, pg_get_userbyid(c.relowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(c.relacl, acldefault(CASE WHEN c.relkind='S' THEN 's'::\"char\" ELSE 'r'::\"char\" END, c.relowner))) x WHERE NOT (x.grantee= c.relowner AND x.grantor= c.relowner)), '')) AS item
      FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('routine', n.nspname, p.proname, pg_get_userbyid(p.proowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) x WHERE NOT (x.grantee= p.proowner AND x.grantor= p.proowner)), '')) AS item
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('type', n.nspname, t.typname, pg_get_userbyid(t.typowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(t.typacl, acldefault('T', t.typowner))) x WHERE NOT (x.grantee= t.typowner AND x.grantor= t.typowner)), '')) AS item
      FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('default_acl', COALESCE(n.nspname,''), d.defaclobjtype, pg_get_userbyid(d.defaclrole), COALESCE(d.defaclacl::text,'')) AS item
      FROM pg_default_acl d LEFT JOIN pg_namespace n ON n.oid=d.defaclnamespace
      UNION ALL
      SELECT jsonb_build_array('role', r.rolname, r.rolsuper, r.rolinherit, r.rolcreaterole,
        r.rolcreatedb, r.rolcanlogin, r.rolreplication, r.rolbypassrls, r.rolconnlimit) AS item
      FROM pg_roles r WHERE r.rolname !~ '^pg_'
      UNION ALL
      SELECT jsonb_build_array('role_membership', pg_get_userbyid(m.roleid), pg_get_userbyid(m.member),
        pg_get_userbyid(m.grantor), m.admin_option) AS item
      FROM pg_auth_members m JOIN pg_roles member_role ON member_role.oid=m.member
      WHERE member_role.rolname !~ '^pg_'
    ) objects
    ORDER BY item::text;
  "
}

security_catalog_fingerprint() {
  local db="$1"
  psql -d "$db" -At -v ON_ERROR_STOP=1 -c "
    SELECT md5(COALESCE(jsonb_agg(item ORDER BY item::text)::text, '[]'))
    FROM (
      SELECT jsonb_build_array('namespace', n.nspname, pg_get_userbyid(n.nspowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(n.nspacl, acldefault('n', n.nspowner))) x WHERE NOT (x.grantee= n.nspowner AND x.grantor= n.nspowner)), '')) AS item
      FROM pg_namespace n WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('relation', n.nspname, c.relname, c.relkind, pg_get_userbyid(c.relowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(c.relacl, acldefault(CASE WHEN c.relkind='S' THEN 's'::\"char\" ELSE 'r'::\"char\" END, c.relowner))) x WHERE NOT (x.grantee= c.relowner AND x.grantor= c.relowner)), '')) AS item
      FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('routine', n.nspname, p.proname, pg_get_userbyid(p.proowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) x WHERE NOT (x.grantee= p.proowner AND x.grantor= p.proowner)), '')) AS item
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('type', n.nspname, t.typname, pg_get_userbyid(t.typowner), COALESCE((SELECT string_agg(format('%s:%s:%s:%s', x.grantee, x.privilege_type, x.is_grantable, x.grantor), ',' ORDER BY x.grantee, x.privilege_type, x.is_grantable, x.grantor) FROM aclexplode(COALESCE(t.typacl, acldefault('T', t.typowner))) x WHERE NOT (x.grantee= t.typowner AND x.grantor= t.typowner)), '')) AS item
      FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
      AND n.nspname NOT LIKE 'pg_temp_%'
      AND n.nspname NOT LIKE 'pg_toast_temp_%'
      UNION ALL
      SELECT jsonb_build_array('default_acl', COALESCE(n.nspname,''), d.defaclobjtype, pg_get_userbyid(d.defaclrole), COALESCE(d.defaclacl::text,'')) AS item
      FROM pg_default_acl d LEFT JOIN pg_namespace n ON n.oid=d.defaclnamespace
      UNION ALL
      SELECT jsonb_build_array('role', r.rolname, r.rolsuper, r.rolinherit, r.rolcreaterole,
        r.rolcreatedb, r.rolcanlogin, r.rolreplication, r.rolbypassrls, r.rolconnlimit) AS item
      FROM pg_roles r WHERE r.rolname !~ '^pg_'
      UNION ALL
      SELECT jsonb_build_array('role_membership', pg_get_userbyid(m.roleid), pg_get_userbyid(m.member),
        pg_get_userbyid(m.grantor), m.admin_option) AS item
      FROM pg_auth_members m
      JOIN pg_roles member_role ON member_role.oid=m.member
      WHERE member_role.rolname !~ '^pg_'
    ) objects;
  "
}

source_schema_fingerprint="$(schema_fingerprint "$MDGSM_TEST_DB")"
source_security_fingerprint="$(security_catalog_fingerprint "$MDGSM_TEST_DB")"
check_equal() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" != "$actual" ]]; then
    echo "FAIL $label expected=$expected actual=$actual" >&2
    if [[ "$label" == schema\ catalog* ]]; then
      pg_dump --schema-only --no-owner --no-privileges "$MDGSM_TEST_DB" |
        sed -E '/^--/d; /^$/d; /^\\(un)?restrict /d; /^[[:space:]]*CONSTRAINT .* CHECK /d' > "$tmp/source.schema.sql"
      target_db="${label#schema catalog }"
      pg_dump --schema-only --no-owner --no-privileges "$target_db" |
        sed -E '/^--/d; /^$/d; /^\\(un)?restrict /d; /^[[:space:]]*CONSTRAINT .* CHECK /d' > "$tmp/target.schema.sql"
      echo "Schema parity diff (first 120 lines):" >&2
      diff -u "$tmp/source.schema.sql" "$tmp/target.schema.sql" | head -120 >&2 || true
      echo "CHECK constraint metadata diff:" >&2
      check_catalog_dump "$MDGSM_TEST_DB" > "$tmp/source.checks.txt"
      check_catalog_dump "$target_db" > "$tmp/target.checks.txt"
      diff -u "$tmp/source.checks.txt" "$tmp/target.checks.txt" | head -120 >&2 || true
    fi
    if [[ "$label" == security\ catalog* ]]; then
      target_db="${label#security catalog }"
      security_catalog_dump "$MDGSM_TEST_DB" > "$tmp/source.security.txt"
      security_catalog_dump "$target_db" > "$tmp/target.security.txt"
      echo "Security catalog parity diff (first 120 lines):" >&2
      diff -u "$tmp/source.security.txt" "$tmp/target.security.txt" | head -120 >&2 || true
    fi
    return 1
  fi
  echo "PASS $label"
}
source_version="$(psql -d "$MDGSM_TEST_DB" -At -v ON_ERROR_STOP=1 -c 'SHOW server_version;')"
drills=()

write_evidence() {
  local exit_code="$1"
  local overall="PASS"
  [[ "$exit_code" -eq 0 ]] || overall="FAIL"
  local script_hash=""
  local dump_hash=""
  if [[ -f "$0" ]]; then script_hash="$(sha256sum "$0" | awk '{print $1}')"; fi
  if [[ -f "$tmp/full.custom" ]]; then dump_hash="$(sha256sum "$tmp/full.custom" | awk '{print $1}')"; fi
  local joined=""
  if (( ${#drills[@]} > 0 )); then joined="$(IFS=,; echo "${drills[*]}")"; fi
  printf '{\n  "evidenceVersion": "1.0",\n  "evidenceId": "EVD-GATED-RESTORE-POC",\n  "overallStatus": "%s",\n  "exitCode": %s,\n  "repository": "Md-gsm/MD-Gsm1",\n  "commit": "%s",\n  "workflowRunId": "%s",\n  "workflowRunAttempt": "%s",\n  "postgresServerVersion": "%s",\n  "sourceDatabase": "%s",\n  "sourceDatabaseMarker": "MDGSM_DISPOSABLE_TEST_DB",\n  "sourceSnapshot": "%s",\n  "sourceSchemaFingerprint": "%s",\n  "sourceSecurityCatalogFingerprint": "%s",\n  "restoreScriptSha256": "%s",\n  "fullCustomDumpSha256": "%s",\n  "scope": "PostgreSQL logical restore PoC against current IdentityAccess/infrastructure schema only; includes 15 valid/invalid behavior vectors for all 14 validated IdentityAccess CHECK constraints on source and each successful restore target; not full Gate D recovery.",\n  "drills": [\n    %s\n  ]\n}\n' "$overall" "$exit_code" "$GITHUB_SHA" "$GITHUB_RUN_ID" "$GITHUB_RUN_ATTEMPT" "$source_version" "$MDGSM_TEST_DB" "$source_snapshot" "$source_schema_fingerprint" "$source_security_fingerprint" "$script_hash" "$dump_hash" "$joined" > artifacts/restore-poc-evidence.json
}

finish() {
  local exit_code="$?"
  trap - EXIT
  write_evidence "$exit_code"
  if [[ "$exit_code" -eq 0 ]]; then
    echo "PASS: all eight PostgreSQL logical restore PoCs and the 14-constraint IdentityAccess behavior matrix completed on PostgreSQL $source_version."
  else
    echo "FAIL: restore PoC stopped after ${#drills[@]} successful scenario(s); partial EVD written."
  fi
  exit "$exit_code"
}
trap finish EXIT

record() {
  local id="$1" target="$2" detail="$3"
  drills+=("{\"id\":\"$id\",\"status\":\"PASS\",\"targetDatabase\":\"$target\",\"detail\":\"$detail\"}")
  echo "PASS $id — $detail"
}


# Execute one valid and one invalid write for every IdentityAccess CHECK in migration 0003.
# The matrix is run against the source and each successful restore target; all probes
# run inside one transaction and are rolled back, so evidence collection is non-mutating.
check_identityaccess_constraints() {
  local db="$1"
  local label="$2"
  local marker
  marker="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();")"
  if [[ "$marker" != MDGSM_DISPOSABLE_TEST_DB* ]]; then
    echo "Refusing CHECK probes against an unmarked database: $db" >&2
    return 2
  fi

  local sql_file="$tmp/check-constraints-$label.sql"
  local log_file="$tmp/check-constraints-$label.log"
  cat > "$sql_file" <<'SQL'
BEGIN;
CREATE TEMP TABLE check_probe_results(constraint_name text NOT NULL);
CREATE OR REPLACE FUNCTION pg_temp.assert_check(p_name text, p_valid_sql text, p_invalid_sql text)
RETURNS void
LANGUAGE plpgsql
AS $body$
DECLARE
  actual_constraint text;
BEGIN
  EXECUTE p_valid_sql;
  BEGIN
    EXECUTE p_invalid_sql;
    RAISE EXCEPTION 'Expected CHECK constraint % to reject the invalid probe', p_name
      USING ERRCODE = 'P0001';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS actual_constraint = CONSTRAINT_NAME;
    IF actual_constraint IS DISTINCT FROM p_name THEN
      RAISE EXCEPTION 'Expected CHECK constraint %, but PostgreSQL rejected with %',
        p_name, actual_constraint;
    END IF;
  END;
  INSERT INTO pg_temp.check_probe_results(constraint_name) VALUES (p_name);
END;
$body$;

-- Parent row for sessions and recovery objects. Every probe uses fixed IDs in this
-- isolated transaction; ROLLBACK at the end prevents any fixture from persisting.
INSERT INTO identity.accounts
  (account_id, login_name, login_name_normalized, password_hash, password_hash_version)
VALUES
  ('00000000-0000-7000-8000-000000000010', 'gate_check_parent', 'GATE_CHECK_PARENT', 'probe', 1);

-- Schema-only restore targets intentionally have no seeded policy row.
INSERT INTO identity.system_settings
  (settings_id, max_active_users, heartbeat_interval_seconds, session_lease_seconds)
VALUES (1, 5, 30, 180)
ON CONFLICT (settings_id) DO NOTHING;

-- Assert the exact fourteen constraints owned by migration 0003 still exist and are validated.
DO $inventory$
DECLARE
  constraint_count integer;
  unvalidated_count integer;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE NOT con.convalidated)
    INTO constraint_count, unvalidated_count
  FROM pg_constraint con
  JOIN pg_namespace n ON n.oid = con.connamespace
  WHERE n.nspname = 'identity'
    AND con.contype = 'c'
    AND con.conname = ANY (ARRAY[
      'accounts_password_hash_version_check',
      'ck_identity_accounts_failed_attempt_count',
      'ck_identity_accounts_credential_version',
      'ck_identity_permissions_risk_level',
      'sessions_credential_version_at_issue_check',
      'ck_identity_sessions_token_digest_length',
      'ck_identity_login_attempts_digest_lengths',
      'ck_identity_recovery_codes_digest_length',
      'ck_identity_recovery_challenges_digest_length',
      'ck_identity_recovery_challenges_channel',
      'ck_identity_system_settings_singleton',
      'ck_identity_system_settings_max_users',
      'ck_identity_system_settings_heartbeat',
      'ck_identity_system_settings_lease'
    ]);
  IF constraint_count <> 14 OR unvalidated_count <> 0 THEN
    RAISE EXCEPTION 'Expected 14 validated migration-0003 CHECK constraints; found %, unvalidated %',
      constraint_count, unvalidated_count;
  END IF;
END
$inventory$;

-- 1. accounts.password_hash_version >= 1
SELECT pg_temp.assert_check(
  'accounts_password_hash_version_check',
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version)
    VALUES('00000000-0000-7000-8000-000000000001','gate_hash_valid','GATE_HASH_VALID','probe',1)$probe$,
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version)
    VALUES('00000000-0000-7000-8000-000000000002','gate_hash_invalid','GATE_HASH_INVALID','probe',0)$probe$
);

-- 2. accounts.failed_attempt_count >= 0
SELECT pg_temp.assert_check(
  'ck_identity_accounts_failed_attempt_count',
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version,failed_attempt_count)
    VALUES('00000000-0000-7000-8000-000000000003','gate_fail_valid','GATE_FAIL_VALID','probe',1,0)$probe$,
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version,failed_attempt_count)
    VALUES('00000000-0000-7000-8000-000000000004','gate_fail_invalid','GATE_FAIL_INVALID','probe',1,-1)$probe$
);

-- 3. accounts.credential_version >= 1
SELECT pg_temp.assert_check(
  'ck_identity_accounts_credential_version',
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version,credential_version)
    VALUES('00000000-0000-7000-8000-000000000005','gate_cred_valid','GATE_CRED_VALID','probe',1,1)$probe$,
  $probe$INSERT INTO identity.accounts(account_id,login_name,login_name_normalized,password_hash,password_hash_version,credential_version)
    VALUES('00000000-0000-7000-8000-000000000006','gate_cred_invalid','GATE_CRED_INVALID','probe',1,0)$probe$
);

-- 4. permissions.risk_level is one of standard/sensitive/critical.
SELECT pg_temp.assert_check(
  'ck_identity_permissions_risk_level',
  $probe$INSERT INTO identity.permissions(permission_id,permission_key,display_name,risk_level)
    VALUES('00000000-0000-7000-8000-000000000011','gate.check.valid','Gate check valid','standard')$probe$,
  $probe$INSERT INTO identity.permissions(permission_id,permission_key,display_name,risk_level)
    VALUES('00000000-0000-7000-8000-000000000012','gate.check.invalid','Gate check invalid','unclassified')$probe$
);

-- 5. sessions.credential_version_at_issue >= 1
SELECT pg_temp.assert_check(
  'sessions_credential_version_at_issue_check',
  $probe$INSERT INTO identity.sessions(session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,lease_expires_at_utc,credential_version_at_issue,client_instance_id)
    VALUES('00000000-0000-7000-8000-000000000020','00000000-0000-7000-8000-000000000010',decode(repeat('11',32),'hex'),now(),now(),now()+interval '3 minutes',1,'00000000-0000-7000-8000-000000000021')$probe$,
  $probe$INSERT INTO identity.sessions(session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,lease_expires_at_utc,credential_version_at_issue,client_instance_id)
    VALUES('00000000-0000-7000-8000-000000000022','00000000-0000-7000-8000-000000000010',decode(repeat('22',32),'hex'),now(),now(),now()+interval '3 minutes',0,'00000000-0000-7000-8000-000000000023')$probe$
);

-- 6. sessions.token_digest has exactly 32 bytes.
SELECT pg_temp.assert_check(
  'ck_identity_sessions_token_digest_length',
  $probe$INSERT INTO identity.sessions(session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,lease_expires_at_utc,credential_version_at_issue,client_instance_id)
    VALUES('00000000-0000-7000-8000-000000000024','00000000-0000-7000-8000-000000000010',decode(repeat('33',32),'hex'),now(),now(),now()+interval '3 minutes',1,'00000000-0000-7000-8000-000000000025')$probe$,
  $probe$INSERT INTO identity.sessions(session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,lease_expires_at_utc,credential_version_at_issue,client_instance_id)
    VALUES('00000000-0000-7000-8000-000000000026','00000000-0000-7000-8000-000000000010',decode(repeat('33',31),'hex'),now(),now(),now()+interval '3 minutes',1,'00000000-0000-7000-8000-000000000027')$probe$
);

-- 7. Both login_attempts digests must have exactly 32 bytes (two negative vectors).
SELECT pg_temp.assert_check(
  'ck_identity_login_attempts_digest_lengths',
  $probe$INSERT INTO identity.login_attempts(attempt_id,login_name_digest,source_key_digest,outcome,occurred_at_utc)
    VALUES('00000000-0000-7000-8000-000000000030',decode(repeat('44',32),'hex'),decode(repeat('55',32),'hex'),'failure',now())$probe$,
  $probe$INSERT INTO identity.login_attempts(attempt_id,login_name_digest,source_key_digest,outcome,occurred_at_utc)
    VALUES('00000000-0000-7000-8000-000000000031',decode(repeat('44',31),'hex'),decode(repeat('55',32),'hex'),'failure',now())$probe$
);
SELECT pg_temp.assert_check(
  'ck_identity_login_attempts_digest_lengths',
  $probe$INSERT INTO identity.login_attempts(attempt_id,login_name_digest,source_key_digest,outcome,occurred_at_utc)
    VALUES('00000000-0000-7000-8000-000000000032',decode(repeat('66',32),'hex'),decode(repeat('77',32),'hex'),'failure',now())$probe$,
  $probe$INSERT INTO identity.login_attempts(attempt_id,login_name_digest,source_key_digest,outcome,occurred_at_utc)
    VALUES('00000000-0000-7000-8000-000000000033',decode(repeat('66',32),'hex'),decode(repeat('77',31),'hex'),'failure',now())$probe$
);

-- 8. recovery_codes.code_digest has exactly 32 bytes.
SELECT pg_temp.assert_check(
  'ck_identity_recovery_codes_digest_length',
  $probe$INSERT INTO identity.recovery_codes(recovery_code_id,account_id,code_digest,created_at_utc)
    VALUES('00000000-0000-7000-8000-000000000040','00000000-0000-7000-8000-000000000010',decode(repeat('88',32),'hex'),now())$probe$,
  $probe$INSERT INTO identity.recovery_codes(recovery_code_id,account_id,code_digest,created_at_utc)
    VALUES('00000000-0000-7000-8000-000000000041','00000000-0000-7000-8000-000000000010',decode(repeat('88',31),'hex'),now())$probe$
);

-- 9. recovery_challenges.challenge_digest has exactly 32 bytes.
-- Both vectors use the currently permitted channel so the digest CHECK is isolated.
SELECT pg_temp.assert_check(
  'ck_identity_recovery_challenges_digest_length',
  $probe$INSERT INTO identity.recovery_challenges(challenge_id,account_id,challenge_digest,channel,created_at_utc,expires_at_utc)
    VALUES('00000000-0000-7000-8000-000000000050','00000000-0000-7000-8000-000000000010',decode(repeat('99',32),'hex'),'sms',now(),now()+interval '10 minutes')$probe$,
  $probe$INSERT INTO identity.recovery_challenges(challenge_id,account_id,challenge_digest,channel,created_at_utc,expires_at_utc)
    VALUES('00000000-0000-7000-8000-000000000051','00000000-0000-7000-8000-000000000010',decode(repeat('99',31),'hex'),'sms',now(),now()+interval '10 minutes')$probe$
);

-- 10. recovery_challenges.channel is SMS-only.
SELECT pg_temp.assert_check(
  'ck_identity_recovery_challenges_channel',
  $probe$INSERT INTO identity.recovery_challenges(challenge_id,account_id,challenge_digest,channel,created_at_utc,expires_at_utc)
    VALUES('00000000-0000-7000-8000-000000000052','00000000-0000-7000-8000-000000000010',decode(repeat('aa',32),'hex'),'sms',now(),now()+interval '10 minutes')$probe$,
  $probe$INSERT INTO identity.recovery_challenges(challenge_id,account_id,challenge_digest,channel,created_at_utc,expires_at_utc)
    VALUES('00000000-0000-7000-8000-000000000053','00000000-0000-7000-8000-000000000010',decode(repeat('bb',32),'hex'),'email',now(),now()+interval '10 minutes')$probe$
);

-- 11. system_settings is a singleton with settings_id = 1.
SELECT pg_temp.assert_check(
  'ck_identity_system_settings_singleton',
  $probe$UPDATE identity.system_settings SET settings_id=1 WHERE settings_id=1$probe$,
  $probe$INSERT INTO identity.system_settings(settings_id,max_active_users,heartbeat_interval_seconds,session_lease_seconds)
    VALUES(2,5,30,180)$probe$
);

-- 12. system_settings.max_active_users >= 1.
SELECT pg_temp.assert_check(
  'ck_identity_system_settings_max_users',
  $probe$UPDATE identity.system_settings SET max_active_users=5 WHERE settings_id=1$probe$,
  $probe$UPDATE identity.system_settings SET max_active_users=0 WHERE settings_id=1$probe$
);

-- 13. system_settings.heartbeat_interval_seconds > 0.
SELECT pg_temp.assert_check(
  'ck_identity_system_settings_heartbeat',
  $probe$UPDATE identity.system_settings SET heartbeat_interval_seconds=30,session_lease_seconds=180 WHERE settings_id=1$probe$,
  $probe$UPDATE identity.system_settings SET heartbeat_interval_seconds=0 WHERE settings_id=1$probe$
);

-- 14. system_settings.session_lease_seconds > heartbeat_interval_seconds.
SELECT pg_temp.assert_check(
  'ck_identity_system_settings_lease',
  $probe$UPDATE identity.system_settings SET heartbeat_interval_seconds=30,session_lease_seconds=180 WHERE settings_id=1$probe$,
  $probe$UPDATE identity.system_settings SET heartbeat_interval_seconds=30,session_lease_seconds=30 WHERE settings_id=1$probe$
);

DO $verify$
DECLARE
  probe_count integer;
  distinct_constraint_count integer;
BEGIN
  SELECT count(*), count(DISTINCT constraint_name)
    INTO probe_count, distinct_constraint_count
  FROM pg_temp.check_probe_results;
  IF probe_count <> 15 OR distinct_constraint_count <> 14 THEN
    RAISE EXCEPTION 'Expected 15 behavior vectors for 14 CHECK constraints; got % vectors / % constraints',
      probe_count, distinct_constraint_count;
  END IF;
  RAISE NOTICE 'CHECK_CONSTRAINT_MATRIX_PASS: 15 valid/invalid behavior vectors across all 14 migration-0003 constraints';
END
$verify$;
ROLLBACK;
SQL

  if ! psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname "$db" --file "$sql_file" > "$log_file" 2>&1; then
    echo "FAIL IdentityAccess CHECK behavior matrix on $db ($label)" >&2
    cat "$log_file" >&2
    return 1
  fi
  if ! grep -q "CHECK_CONSTRAINT_MATRIX_PASS" "$log_file"; then
    echo "CHECK behavior matrix did not emit its completion marker on $db ($label)" >&2
    cat "$log_file" >&2
    return 1
  fi
  record "CHECKS-$label" "$db" "15 valid/invalid behavior vectors passed for all 14 validated migration-0003 CHECK constraints; probe transaction rolled back"
}

check_identityaccess_constraints "$MDGSM_TEST_DB" source

# DR-01: PostgreSQL custom-format full logical backup and restore.
pg_dump --format=custom --file "$tmp/full.custom" "$MDGSM_TEST_DB"
db="$(new_target dr01)"
pg_restore --exit-on-error --dbname "$db" "$tmp/full.custom"
check_equal "snapshot $db" "$source_snapshot" "$(snapshot "$db")"
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_equal "security catalog $db" "$source_security_fingerprint" "$(security_catalog_fingerprint "$db")"
check_identityaccess_constraints "$db" DR01
record DR-01 "$db" "custom-format full database restore; schema/data snapshot matches"

# DR-02: Plain SQL full backup and restore.
pg_dump --format=plain --file "$tmp/full.sql" "$MDGSM_TEST_DB"
db="$(new_target dr02)"
psql -d "$db" -v ON_ERROR_STOP=1 -f "$tmp/full.sql" >/dev/null
check_equal "snapshot $db" "$source_snapshot" "$(snapshot "$db")"
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_equal "security catalog $db" "$source_security_fingerprint" "$(security_catalog_fingerprint "$db")"
check_identityaccess_constraints "$db" DR02
record DR-02 "$db" "plain SQL full database restore; schema/data snapshot matches"

# DR-03: Directory archive with parallel dump and restore.
pg_dump --format=directory --jobs=2 --file "$tmp/full.directory" "$MDGSM_TEST_DB"
db="$(new_target dr03)"
pg_restore --jobs=2 --exit-on-error --dbname "$db" "$tmp/full.directory"
check_equal "snapshot $db" "$source_snapshot" "$(snapshot "$db")"
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_equal "security catalog $db" "$source_security_fingerprint" "$(security_catalog_fingerprint "$db")"
check_identityaccess_constraints "$db" DR03
record DR-03 "$db" "directory archive parallel restore; schema/data snapshot matches"

# DR-04: Schema-only restore creates the same IdentityAccess table set without row data.
echo "START DR-04 schema-only restore"
if ! pg_dump --schema-only --format=custom --file "$tmp/schema.custom" "$MDGSM_TEST_DB"; then
  echo "FAIL DR-04: schema-only pg_dump failed." >&2
  exit 1
fi
source_tables="$(psql -d "$MDGSM_TEST_DB" -At -v ON_ERROR_STOP=1 -c "SELECT table_name FROM information_schema.tables WHERE table_schema='identity' AND table_type='BASE TABLE' ORDER BY table_name;")"
archive_identity_tables="$(pg_restore --list "$tmp/schema.custom" | grep -E '; [0-9]+ [0-9]+ TABLE identity ' || true)"
db="$(new_target dr04)"
echo "DR-04 target database: $db"
if ! pg_restore --verbose --exit-on-error --dbname "$db" "$tmp/schema.custom" >"$tmp/dr04.pg_restore.log" 2>&1; then
  cat "$tmp/dr04.pg_restore.log" >&2
  echo "FAIL DR-04: schema-only pg_restore failed for $db." >&2
  exit 1
fi
target_tables="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c "SELECT table_name FROM information_schema.tables WHERE table_schema='identity' AND table_type='BASE TABLE' ORDER BY table_name;")"
schema_tables="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='identity' AND table_type='BASE TABLE';")"
source_table_count="$(printf '%s\n' "$source_tables" | sed '/^$/d' | wc -l | tr -d ' ')"
target_table_count="$(printf '%s\n' "$target_tables" | sed '/^$/d' | wc -l | tr -d ' ')"
settings_rows="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c 'SELECT count(*) FROM identity.system_settings;')"
missing_tables="$(comm -23 <(printf '%s\n' "$source_tables" | sed '/^$/d' | sort) <(printf '%s\n' "$target_tables" | sed '/^$/d' | sort) || true)"
unexpected_tables="$(comm -13 <(printf '%s\n' "$source_tables" | sed '/^$/d' | sort) <(printf '%s\n' "$target_tables" | sed '/^$/d' | sort) || true)"
echo "DR-04 observed IdentityAccess tables=$schema_tables; source=$source_table_count; target=$target_table_count; system_settings rows=$settings_rows; expected source/target parity; expected rows=0"
echo "DR-04 source table names: $(printf '%s' "$source_tables" | paste -sd, -)"
echo "DR-04 archive identity TABLE entries:"
printf '%s\n' "$archive_identity_tables"
echo "DR-04 target table names: $(printf '%s' "$target_tables" | paste -sd, -)"
echo "DR-04 missing from target: $(printf '%s' "$missing_tables" | paste -sd, -)"
echo "DR-04 unexpected in target: $(printf '%s' "$unexpected_tables" | paste -sd, -)"
echo "DR-04 pg_restore trace (last 35 lines):"
tail -n 35 "$tmp/dr04.pg_restore.log"
if [[ "$schema_tables" != "$source_table_count" || "$target_table_count" != "$source_table_count" ||
      "$target_tables" != "$source_tables" || -n "$missing_tables" || -n "$unexpected_tables" ||
      "$settings_rows" != "0" ]]; then
  echo "FAIL DR-04: schema-only restore must reproduce the exact source IdentityAccess table set and zero system_settings rows." >&2
  exit 1
fi
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_equal "security catalog $db" "$source_security_fingerprint" "$(security_catalog_fingerprint "$db")"
check_identityaccess_constraints "$db" DR04
record DR-04 "$db" "schema-only restore; exact IdentityAccess table set matches source and data is absent"

# DR-05: Data-only restore into a schema-only target.
pg_dump --data-only --format=custom --file "$tmp/data.custom" "$MDGSM_TEST_DB"
db="$(new_target dr05)"
pg_restore --exit-on-error --dbname "$db" "$tmp/schema.custom"
# The schema-only target already contains BEFORE/constraint triggers. The
# privileged restore operator temporarily disables them for the bulk COPY, then
# pg_restore restores their enabled state. The snapshot and catalog fingerprints
# below verify exact data parity and that no trigger/ACL state was altered.
pg_restore --data-only --disable-triggers --exit-on-error --dbname "$db" "$tmp/data.custom"
check_equal "snapshot $db" "$source_snapshot" "$(snapshot "$db")"
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_equal "security catalog $db" "$source_security_fingerprint" "$(security_catalog_fingerprint "$db")"
check_identityaccess_constraints "$db" DR05
record DR-05 "$db" "data-only restore after schema restore; schema/data snapshot matches"

# DR-06: Selective restore of the session policy table into a schema-only target.
db="$(new_target dr06)"
pg_restore --exit-on-error --dbname "$db" "$tmp/schema.custom"
echo "START DR-06 selective system settings restore"
pg_restore --data-only --schema=identity --table=system_settings --exit-on-error --dbname "$db" "$tmp/data.custom"
settings="$(psql -d "$db" -At -v ON_ERROR_STOP=1 -c "SELECT max_active_users::text || '|' || heartbeat_interval_seconds::text || '|' || session_lease_seconds::text FROM identity.system_settings WHERE settings_id=1;")"
[[ "$settings" == "5|30|180" ]]
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_identityaccess_constraints "$db" DR06
record DR-06 "$db" "selective system settings restore; session policy values preserved"

# DR-07: Restore without source ownership/ACL dependencies.
db="$(new_target dr07)"
pg_restore --no-owner --no-privileges --exit-on-error --dbname "$db" "$tmp/full.custom"
check_equal "snapshot $db" "$source_snapshot" "$(snapshot "$db")"
# DR-07 intentionally omits owner/ACL; structural schema must still match.
check_equal "schema catalog $db" "$source_schema_fingerprint" "$(schema_fingerprint "$db")"
check_identityaccess_constraints "$db" DR07
record DR-07 "$db" "ownership-independent restore into a fresh target; schema/data snapshot matches"

# DR-08: Corrupt archive must fail closed and must not be accepted as a successful restore.
cp "$tmp/full.custom" "$tmp/full.corrupt"
size="$(stat -c '%s' "$tmp/full.corrupt")"
if (( size < 256 )); then echo "Archive unexpectedly small." >&2; exit 1; fi
truncate -s "$((size - 128))" "$tmp/full.corrupt"
db="$(new_target dr08)"
if pg_restore --single-transaction --exit-on-error --dbname "$db" "$tmp/full.corrupt" >/dev/null 2>&1; then
  echo "Corrupted archive was accepted; DR-08 failed." >&2
  exit 1
fi
record DR-08 "$db" "truncated archive rejected by pg_restore; target remains disposable/quarantined"
