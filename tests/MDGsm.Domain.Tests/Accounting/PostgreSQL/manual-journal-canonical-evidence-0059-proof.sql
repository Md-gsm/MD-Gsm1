-- Migration 0059: PostgreSQL 18 disposable proof for canonical Manual Journal guards.
-- Positive and negative business-path cases are exercised by the 0057 lifecycle proof:
-- valid linked evidence finalizes; missing decision link and BLOCKED NormalBalance evidence fail.
-- This proof verifies the installed trigger/ACL boundary after Runtime grants are provisioned.

DO $marker$
BEGIN
    IF COALESCE((
        SELECT shobj_description(oid,'pg_database')
          FROM pg_database
         WHERE datname=current_database()
    ),'') NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Migration 0059 proof outside a marked disposable database.';
    END IF;
END;
$marker$;

DO $proof$
DECLARE
    v_trigger_count integer;
BEGIN
    IF to_regprocedure('accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)') IS NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_authorization_insert()') IS NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_line_insert()') IS NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_finalize()') IS NULL THEN
        RAISE EXCEPTION 'Migration 0059 canonical Manual Journal functions are missing.';
    END IF;

    IF position(
           'pg_advisory_xact_lock(hashtext(p_account_code),370037)'
           IN pg_get_functiondef('accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)'::regprocedure)
       )=0
       OR position(
           'pg_advisory_xact_lock(hashtext(NEW.account_code),370037)'
           IN pg_get_functiondef('accounting.coa_guard_definition_insert()'::regprocedure)
       )=0 THEN
        RAISE EXCEPTION 'Migration 0059 shared assertion must take the exact Migration 0037 COA definition-append lock before reading current Canonical state.';
    END IF;

    SELECT count(*)::integer INTO v_trigger_count
      FROM pg_trigger t
      JOIN pg_class c ON c.oid=t.tgrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='accounting'
       AND NOT t.tgisinternal
       AND t.tgenabled<>'D'
       AND (
           (c.relname='manual_account_authorizations'
            AND t.tgname='tr_manual_account_authorization_canonical_guard')
        OR (c.relname='journal_lines'
            AND t.tgname='tr_z_manual_journal_canonical_line_insert')
        OR (c.relname='journals'
            AND t.tgname='tr_z_manual_journal_canonical_finalize')
       );
    IF v_trigger_count<>3 THEN
        RAISE EXCEPTION 'Migration 0059 must install exactly three enabled canonical Manual Journal triggers; found %.',v_trigger_count;
    END IF;

    IF (SELECT count(*) FROM pg_proc p
         WHERE p.oid IN (
             'accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)'::regprocedure,
             'accounting.manual_journal_guard_canonical_authorization_insert()'::regprocedure,
             'accounting.manual_journal_guard_canonical_line_insert()'::regprocedure,
             'accounting.manual_journal_guard_canonical_finalize()'::regprocedure
         )
           AND p.prosecdef
           AND p.proowner=(SELECT oid FROM pg_roles WHERE rolname='mdgsm_schema_owner')
           AND EXISTS (
               SELECT 1
                 FROM unnest(COALESCE(p.proconfig,ARRAY[]::text[])) AS config(setting_value)
                WHERE split_part(config.setting_value,'=',1)='search_path'
                  AND replace(split_part(config.setting_value,'=',2),' ','')='pg_catalog,accounting,pg_temp'
           )
       )<>4 THEN
        RAISE EXCEPTION 'Migration 0059 functions must be SECURITY DEFINER, owned by mdgsm_schema_owner and use a fixed search_path.';
    END IF;

    IF has_function_privilege('mdgsm_runtime',
          'accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)','EXECUTE')
       OR has_function_privilege('mdgsm_runtime',
          'accounting.manual_journal_guard_canonical_authorization_insert()','EXECUTE')
       OR has_function_privilege('mdgsm_runtime',
          'accounting.manual_journal_guard_canonical_line_insert()','EXECUTE')
       OR has_function_privilege('mdgsm_runtime',
          'accounting.manual_journal_guard_canonical_finalize()','EXECUTE') THEN
        RAISE EXCEPTION 'Runtime must not execute Migration 0059 internal helper or trigger functions.';
    END IF;

    IF has_table_privilege('mdgsm_runtime','accounting.coa_account_registry','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_account_definitions','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_account_decision_links','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_decision_evidence','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.manual_account_authorizations','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_feature_evidence','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_current_account_canonical_features','SELECT') THEN
        RAISE EXCEPTION 'Migration 0059 must not widen Runtime SELECT on Manual/COA evidence authorities.';
    END IF;

    -- Channel dispositions are bound to immutable definition versions. Later
    -- Canonical migrations may supersede some definitions and append matching
    -- BLOCKED rows; verify all history remains blocked and every one of the 81
    -- current definitions has its own exact-version Manual disposition.
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition<>'BLOCKED'
    ) THEN
        RAISE EXCEPTION 'Migration 0059 must preserve every historical Manual Journal BLOCKED channel disposition; no version may be ALLOW.';
    END IF;

    IF (
        SELECT count(*)
          FROM accounting.coa_current_account_definitions d
          JOIN accounting.coa_account_registry r
            ON r.account_code=d.account_code
           AND r.record_kind='ACCOUNT'
           AND r.account_id IS NOT NULL
           AND r.account_code<>'110809'
          JOIN accounting.coa_account_channel_dispositions c
            ON c.account_code=d.account_code
           AND c.definition_version=d.definition_version
           AND c.channel='MANUAL_JOURNAL'
           AND c.disposition='BLOCKED'
    )<>81
       OR EXISTS (
           SELECT 1
             FROM accounting.coa_current_account_definitions d
             JOIN accounting.coa_account_registry r
               ON r.account_code=d.account_code
              AND r.record_kind='ACCOUNT'
              AND r.account_id IS NOT NULL
              AND r.account_code<>'110809'
            WHERE NOT EXISTS (
                SELECT 1 FROM accounting.coa_account_channel_dispositions c
                 WHERE c.account_code=d.account_code
                   AND c.definition_version=d.definition_version
                   AND c.channel='MANUAL_JOURNAL'
                   AND c.disposition='BLOCKED'
            )
       ) THEN
        RAISE EXCEPTION 'Migration 0059 must preserve all 81 current-version Manual Journal BLOCKED channel dispositions.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_proc p,
               LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) acl
         WHERE p.oid='accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)'::regprocedure
           AND acl.grantee=0 AND acl.privilege_type='EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Migration 0059 helper is executable by PUBLIC.';
    END IF;
END;
$proof$;

SET ROLE mdgsm_runtime;
DO $runtime_negative$
BEGIN
    BEGIN
        PERFORM accounting.manual_journal_assert_canonical_account_evidence(
            '1101',1,current_date,'MIGRATION-0059-RUNTIME-NEGATIVE',1::smallint);
        RAISE EXCEPTION 'Runtime executed the internal Migration 0059 helper.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$runtime_negative$;
RESET ROLE;

SELECT 'PASS: Migration 0059 installs the three canonical Manual Journal guards; Runtime cannot execute internal functions or read source evidence; all 81 current-version Manual Journal channel dispositions and all historical Manual versions remain BLOCKED.' AS result;
