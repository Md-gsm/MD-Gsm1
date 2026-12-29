-- Migration 0059: enforce exact-version Canonical evidence at every Manual Journal ALLOW/write boundary.
-- Migration 0057 remains immutable; Migration 0058 remains the read-only projection.
-- This migration adds only SECURITY DEFINER trigger guards and a shared evidence assertion.
-- It creates no authorization, account, Journal, source event, Posting Rule or financial fact.

DO $preflight$
DECLARE
    v_accounts integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_tree') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.manual_account_authorizations') IS NULL
       OR to_regclass('accounting.manual_account_authorization_current') IS NULL
       OR to_regclass('accounting.journals') IS NULL
       OR to_regclass('accounting.journal_lines') IS NULL
       OR to_regprocedure('accounting.read_effective_coa_account_access(date)') IS NULL
       OR to_regprocedure('accounting.manual_journal_assert_line_insert(accounting.journal_lines,accounting.journals)') IS NULL
       OR to_regprocedure('accounting.manual_journal_assert_header_update(accounting.journals,accounting.journals)') IS NULL THEN
        RAISE EXCEPTION 'Migration 0059 requires the complete 0037-0058 COA, Manual Journal and effective-access authorities.'
            USING ERRCODE='55000';
    END IF;

    IF to_regprocedure('accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)') IS NOT NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_authorization_insert()') IS NOT NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_line_insert()') IS NOT NULL
       OR to_regprocedure('accounting.manual_journal_guard_canonical_finalize()') IS NOT NULL
       OR EXISTS (
           SELECT 1 FROM pg_trigger
            WHERE tgrelid IN (
                'accounting.manual_account_authorizations'::regclass,
                'accounting.journal_lines'::regclass,
                'accounting.journals'::regclass
            )
              AND tgname IN (
                  'tr_manual_account_authorization_canonical_guard',
                  'tr_z_manual_journal_canonical_line_insert',
                  'tr_z_manual_journal_canonical_finalize'
              )
       ) THEN
        RAISE EXCEPTION 'Migration 0059 canonical guard objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;

    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
     WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809';
    IF v_accounts<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_registry r
            WHERE r.account_code='110809'
              AND (r.record_kind<>'PROHIBITED_IDENTIFIER' OR r.account_id IS NOT NULL)
       )
       OR (SELECT count(*) FROM accounting.coa_account_channel_dispositions
            WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Migration 0059 requires exactly 81 usable accounts, prohibited 110809 and the immutable 81/81 Manual BLOCKED baseline.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
         WHERE rolname='mdgsm_schema_owner'
           AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
           AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
    ) THEN
        RAISE EXCEPTION 'Migration 0059 requires the restricted NOLOGIN mdgsm_schema_owner.'
            USING ERRCODE='42501';
    END IF;
END;
$preflight$;

-- The helper reads only the same authorities used by Migration 0058.
-- No duplicate Canonical/effective-access source is introduced.
GRANT USAGE ON SCHEMA accounting TO mdgsm_schema_owner;
GRANT SELECT ON TABLE
    accounting.coa_account_registry,
    accounting.coa_account_definitions,
    accounting.coa_current_account_definitions,
    accounting.coa_current_account_tree,
    accounting.coa_current_account_canonical_features,
    accounting.coa_decision_evidence,
    accounting.coa_account_decision_links,
    accounting.manual_account_authorizations,
    accounting.manual_account_authorization_current
TO mdgsm_schema_owner;

CREATE FUNCTION accounting.manual_journal_assert_canonical_account_evidence(
    p_account_code text,
    p_definition_version integer,
    p_effective_date date,
    p_decision_ref text,
    p_decision_version smallint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_registry_id uuid;
    v_definition accounting.coa_account_definitions%ROWTYPE;
    v_has_children boolean;
    v_decision_sha char(64);
    v_decision_locator text;
BEGIN
    IF p_account_code IS NULL OR p_account_code !~ '^[1-9][0-9]{3,5}$'
       OR p_account_code='110809'
       OR p_definition_version IS NULL OR p_definition_version<=0
       OR p_effective_date IS NULL OR NOT isfinite(p_effective_date)
       OR p_decision_ref IS NULL OR btrim(p_decision_ref)=''
       OR p_decision_version IS NULL OR p_decision_version<=0 THEN
        RAISE EXCEPTION 'Manual ALLOW requires a finite date and exact usable account/definition/Owner decision identity.'
            USING ERRCODE='22023';
    END IF;

    -- Serialize with the exact Migration 0037 COA definition-append advisory key.
    -- ALLOW, line-insert and finalization paths all use this same per-account lock
    -- before reading the current definition; the finalizer pre-acquires every key
    -- in sorted order and this acquisition is re-entrant within that transaction.
    PERFORM pg_advisory_xact_lock(hashtext(p_account_code),370037);

    SELECT r.account_id
      INTO v_registry_id
      FROM accounting.coa_account_registry r
     WHERE r.account_code=p_account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
       AND r.account_code<>'110809'
     FOR KEY SHARE OF r;
    IF NOT FOUND OR v_registry_id IS NULL THEN
        RAISE EXCEPTION 'Manual ALLOW requires an exact usable COA AccountId/Code registry binding.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.*
      INTO v_definition
      FROM accounting.coa_account_definitions d
     WHERE d.account_code=p_account_code
       AND d.definition_version=p_definition_version
       AND d.definition_version=(
            SELECT max(current_definition.definition_version)
              FROM accounting.coa_account_definitions current_definition
             WHERE current_definition.account_code=p_account_code)
     FOR KEY SHARE OF d;
    IF NOT FOUND
       OR v_definition.account_status IS DISTINCT FROM 'ACTIVE'
       OR v_definition.canonical_status IS DISTINCT FROM 'CONTROL_ONLY'
       OR v_definition.nature IS NULL OR btrim(v_definition.nature)=''
       OR v_definition.normal_balance NOT IN ('DEBIT','CREDIT','EITHER')
       OR v_definition.subledger_contract IS NOT NULL
       OR v_definition.tax_mode_constraint IS NOT NULL
       OR (v_definition.effective_from IS NOT NULL AND p_effective_date<v_definition.effective_from)
       OR (v_definition.effective_to IS NOT NULL AND p_effective_date>v_definition.effective_to) THEN
        RAISE EXCEPTION 'Manual ALLOW requires the exact current ACTIVE CONTROL_ONLY definition within its Canonical effective window.'
            USING ERRCODE='23514';
    END IF;

    SELECT t.has_children
      INTO v_has_children
      FROM accounting.coa_current_account_tree t
     WHERE t.node_kind='ACCOUNT' AND t.account_code=p_account_code;
    IF NOT FOUND OR v_has_children IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Manual ALLOW requires an exact current leaf COA account.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.source_sha256,e.evidence_locator
      INTO v_decision_sha,v_decision_locator
      FROM accounting.coa_decision_evidence e
     WHERE e.decision_ref=p_decision_ref
       AND e.decision_version=p_decision_version
       AND e.evidence_status='OWNER_DECISION_RECORDED'
     FOR KEY SHARE;
    IF NOT FOUND
       OR v_decision_sha IS NULL
       OR v_decision_sha !~ '^[0-9a-f]{64}$'
       OR v_decision_locator IS NULL OR btrim(v_decision_locator)='' THEN
        RAISE EXCEPTION 'Manual ALLOW requires the exact recorded Product Owner decision evidence and source digest.'
            USING ERRCODE='23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM accounting.coa_account_decision_links link
         WHERE link.account_code=p_account_code
           AND link.decision_ref=p_decision_ref
           AND link.decision_version=p_decision_version
           AND btrim(link.link_basis)<>''
    ) THEN
        RAISE EXCEPTION 'Manual ALLOW requires an exact account-decision link for this COA account and Owner decision.'
            USING ERRCODE='23514';
    END IF;

    -- Match Migration 0058's seven required features, exact version, values,
    -- evidence status, source reference/version and source locator.
    IF EXISTS (
        WITH required(feature_name,required_status,expected_value) AS (
            VALUES
                ('AccountClass'::text,'VERIFIED'::text,COALESCE(to_jsonb(v_definition.account_class),'null'::jsonb)),
                ('Nature'::text,'VERIFIED'::text,COALESCE(to_jsonb(v_definition.nature),'null'::jsonb)),
                ('NormalBalance'::text,'VERIFIED'::text,COALESCE(to_jsonb(v_definition.normal_balance),'null'::jsonb)),
                ('EffectiveFrom'::text,
                    CASE WHEN v_definition.effective_from IS NULL THEN 'NOT_APPLICABLE' ELSE 'VERIFIED' END,
                    COALESCE(to_jsonb(v_definition.effective_from),'null'::jsonb)),
                ('EffectiveTo'::text,
                    CASE WHEN v_definition.effective_to IS NULL THEN 'NOT_APPLICABLE' ELSE 'VERIFIED' END,
                    COALESCE(to_jsonb(v_definition.effective_to),'null'::jsonb)),
                ('SubledgerContract'::text,'NOT_APPLICABLE'::text,
                    COALESCE(to_jsonb(v_definition.subledger_contract),'null'::jsonb)),
                ('TaxModeConstraint'::text,'NOT_APPLICABLE'::text,
                    COALESCE(to_jsonb(v_definition.tax_mode_constraint),'null'::jsonb))
        )
        SELECT 1
          FROM required required_feature
          LEFT JOIN accounting.coa_current_account_canonical_features feature
            ON feature.account_code=p_account_code
           AND feature.definition_version=p_definition_version
           AND feature.feature_name=required_feature.feature_name
         WHERE feature.account_code IS NULL
            OR feature.feature_status IS DISTINCT FROM required_feature.required_status
            OR feature.canonical_value IS DISTINCT FROM required_feature.expected_value
            OR feature.source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')
            OR feature.source_ref IS NULL OR btrim(feature.source_ref)=''
            OR feature.source_version IS NULL OR feature.source_version<=0
            OR feature.source_locator IS NULL OR btrim(feature.source_locator)=''
    ) THEN
        RAISE EXCEPTION 'Manual ALLOW requires complete exact-version Canonical feature evidence for AccountClass/Nature/NormalBalance/effective dates/Subledger/Tax.'
            USING ERRCODE='23514';
    END IF;
END;
$$;

CREATE FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
BEGIN
    -- A BLOCK is an additional safety denial, not a permission grant.
    IF NEW.disposition='ALLOW' THEN
        PERFORM accounting.manual_journal_assert_canonical_account_evidence(
            NEW.account_code::text,
            NEW.account_definition_version,
            NEW.effective_from,
            NEW.decision_ref,
            NEW.decision_version
        );
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER tr_manual_account_authorization_canonical_guard
BEFORE INSERT ON accounting.manual_account_authorizations
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_canonical_authorization_insert();

CREATE FUNCTION accounting.manual_journal_guard_canonical_line_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_journal accounting.journals%ROWTYPE;
    v_authorization accounting.manual_account_authorization_current%ROWTYPE;
BEGIN
    SELECT j.*
      INTO v_journal
      FROM accounting.journals j
     WHERE j.journal_id=NEW.journal_id
       AND j.posting_origin='MANUAL_JOURNAL';
    IF NOT FOUND OR v_journal.journal_kind='REVERSAL' THEN
        RETURN NEW;
    END IF;

    -- Serialize the line's latest-authorization read against concurrent ALLOW/BLOCK
    -- appends using the exact same advisory key as Migration 0057's command boundary.
    PERFORM pg_advisory_xact_lock(hashtextextended(
        'MDGSM.ACCOUNTING.MANUAL.ACCOUNT|'||NEW.account_code::text||'|'||
        NEW.account_definition_version::text,0));

    SELECT a.*
      INTO v_authorization
      FROM accounting.manual_account_authorization_current a
     WHERE a.account_code=NEW.account_code
       AND a.account_id=NEW.account_id
       AND a.account_definition_version=NEW.account_definition_version
       AND a.disposition='ALLOW'
       AND v_journal.journal_date BETWEEN a.effective_from
           AND COALESCE(a.effective_to,'infinity'::date);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual Journal line requires the latest current exact-version Manual ALLOW authorization.'
            USING ERRCODE='23514';
    END IF;

    PERFORM accounting.manual_journal_assert_canonical_account_evidence(
        NEW.account_code::text,
        NEW.account_definition_version,
        v_journal.journal_date,
        v_authorization.decision_ref,
        v_authorization.decision_version
    );
    RETURN NEW;
END;
$$;

-- Run after the existing Migration 0057 line guard. This guard adds the 0058
-- canonical-feature and decision-link invariants without replacing that guard.
CREATE TRIGGER tr_z_manual_journal_canonical_line_insert
BEFORE INSERT ON accounting.journal_lines
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_canonical_line_insert();

CREATE FUNCTION accounting.manual_journal_guard_canonical_finalize()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_line record;
    v_authorization accounting.manual_account_authorization_current%ROWTYPE;
    v_locked_account_code text;
    v_auth_lock record;
BEGIN
    IF OLD.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
       OR NEW.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
       OR OLD.status IS DISTINCT FROM 'DRAFT'
       OR NEW.status IS DISTINCT FROM 'FINALIZED'
       OR NEW.journal_kind='REVERSAL' THEN
        RETURN NEW;
    END IF;

    -- Serialize against append-only Manual ALLOW/BLOCK decisions using the
    -- same account+definition advisory key as Migration 0057. Lock all keys in
    -- deterministic order so a concurrent BLOCK cannot race the Finalize snapshot.
    FOR v_auth_lock IN
        SELECT DISTINCT l.account_code::text AS account_code,
                        l.account_definition_version AS definition_version
          FROM accounting.journal_lines l
         WHERE l.journal_id=NEW.journal_id
         ORDER BY l.account_code::text,l.account_definition_version
    LOOP
        PERFORM pg_advisory_xact_lock(hashtextextended(
            'MDGSM.ACCOUNTING.MANUAL.ACCOUNT|'||v_auth_lock.account_code||'|'||
            v_auth_lock.definition_version::text,0));
    END LOOP;

    -- Acquire COA append locks deterministically, avoiding cross-account lock-order deadlocks.
    -- Migration 0037 uses the same (hashtext(account_code), 370037) lock before a new definition.
    FOR v_locked_account_code IN
        SELECT DISTINCT l.account_code::text
          FROM accounting.journal_lines l
         WHERE l.journal_id=NEW.journal_id
         ORDER BY l.account_code::text
    LOOP
        PERFORM pg_advisory_xact_lock(hashtext(v_locked_account_code),370037);
    END LOOP;

    FOR v_line IN
        SELECT l.account_id,l.account_code,l.account_definition_version
          FROM accounting.journal_lines l
         WHERE l.journal_id=NEW.journal_id
         ORDER BY l.account_code,l.line_number
    LOOP
        SELECT a.*
          INTO v_authorization
          FROM accounting.manual_account_authorization_current a
         WHERE a.account_code=v_line.account_code
           AND a.account_id=v_line.account_id
           AND a.account_definition_version=v_line.account_definition_version
           AND a.disposition='ALLOW'
           AND NEW.journal_date BETWEEN a.effective_from
               AND COALESCE(a.effective_to,'infinity'::date);
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Manual Journal finalization requires the latest current exact-version Manual ALLOW authorization for every line account.'
                USING ERRCODE='23514';
        END IF;

        PERFORM accounting.manual_journal_assert_canonical_account_evidence(
            v_line.account_code::text,
            v_line.account_definition_version,
            NEW.journal_date,
            v_authorization.decision_ref,
            v_authorization.decision_version
        );
    END LOOP;
    RETURN NEW;
END;
$$;

-- Run after the Migration 0057 one-way status, balanced-total and account checks.
CREATE TRIGGER tr_z_manual_journal_canonical_finalize
BEFORE UPDATE ON accounting.journals
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_canonical_finalize();

ALTER FUNCTION accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_canonical_line_insert()
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_canonical_finalize()
    OWNER TO mdgsm_schema_owner;

REVOKE ALL ON FUNCTION accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)
    FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.manual_journal_guard_canonical_authorization_insert()
    FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.manual_journal_guard_canonical_line_insert()
    FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.manual_journal_guard_canonical_finalize()
    FROM PUBLIC;

COMMENT ON FUNCTION accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint) IS
    'Migration 0059 shared fail-closed assertion for exact current ACTIVE CONTROL_ONLY leaf definitions, recorded Owner decision evidence, account-decision links and the seven exact-version Canonical features required by Migration 0058. Internal trigger boundary only; no Runtime EXECUTE grant.';
COMMENT ON FUNCTION accounting.manual_journal_guard_canonical_authorization_insert() IS
    'Migration 0059 rejects Manual account ALLOW unless exact-version Canonical evidence and account-decision linkage already exist. BLOCK decisions remain appendable safety denials.';
COMMENT ON FUNCTION accounting.manual_journal_guard_canonical_line_insert() IS
    'Migration 0059 revalidates exact-version Canonical evidence and the latest effective Manual ALLOW on every non-Reversal Manual Journal line insert.';
COMMENT ON FUNCTION accounting.manual_journal_guard_canonical_finalize() IS
    'Migration 0059 revalidates every non-Reversal Manual Journal line at finalization under deterministic COA append locks; Reversal retains the exact-inverse rule from Migration 0057.';

DO $verification$
DECLARE
    v_accounts integer;
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Migration 0059 must preserve all 81 immutable Manual Journal BLOCKED channel dispositions.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
     WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809';
    IF v_accounts<>81 THEN
        RAISE EXCEPTION 'Migration 0059 must preserve exactly 81 usable current COA accounts.'
            USING ERRCODE='23514';
    END IF;

    IF (SELECT count(*) FROM pg_trigger
         WHERE tgname IN (
             'tr_manual_account_authorization_canonical_guard',
             'tr_z_manual_journal_canonical_line_insert',
             'tr_z_manual_journal_canonical_finalize'
         ) AND tgenabled<>'D')<>3 THEN
        RAISE EXCEPTION 'Migration 0059 requires all three enabled Manual Canonical evidence triggers.'
            USING ERRCODE='23514';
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
        RAISE EXCEPTION 'Migration 0059 trigger functions must be SECURITY DEFINER, owned by mdgsm_schema_owner and use a fixed search_path.'
            USING ERRCODE='42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_proc p,
               LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) acl
         WHERE p.oid='accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)'::regprocedure
           AND acl.grantee=0
           AND acl.privilege_type='EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Migration 0059 internal canonical evidence helper must not be executable by PUBLIC.'
            USING ERRCODE='42501';
    END IF;
END;
$verification$;
