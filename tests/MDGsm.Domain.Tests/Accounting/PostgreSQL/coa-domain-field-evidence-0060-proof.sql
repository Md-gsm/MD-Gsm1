-- Migration 0060/0065: PostgreSQL 18 proof that historical 30-field evidence is preserved while the current Canonical v2 projection is 28 fields.
-- This proof is deliberately read-only except for rolled-back negative fixtures.
\set ON_ERROR_STOP on

DO $marker$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Migration 0060 proof outside a marked disposable database.';
    END IF;
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0060 proof requires PostgreSQL 18.';
    END IF;
END;
$marker$;

BEGIN;

DO $baseline$
DECLARE
    v_accounts integer;
    v_rows integer;
    v_complete integer;
    v_manual_blocked integer;
    v_missing_fields integer;
    v_verified_required integer;
    v_event_verified integer;
    v_bad_event_format integer;
    v_bad_blocker_rationale integer;
    v_bad_verified_evidence integer;
    v_bad_unbacked_verified integer;
    v_bad_not_applicable integer;
    v_persisted_evidence_rows integer;
    v_bad_evidence_groups integer;
    v_orphaned_evidence_versions integer;
    v_bad_event_like integer;
    v_prohibited_110809_rows integer;
    v_forbidden_2115_rows integer;
    v_posting_enabled_definitions integer;
    v_postable_true_definitions integer;
    v_direct_posting_true_definitions integer;
    v_effective_access_rows integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL;

    SELECT count(*)::integer INTO v_rows
      FROM accounting.coa_current_account_canonical_fields;

    SELECT count(*)::integer INTO v_missing_fields
      FROM accounting.coa_current_account_definitions d
      CROSS JOIN (VALUES
          ('AccountId'),('AccountCode'),('TitleFa'),('TitleEn'),('ParentAccountId'),('Level'),
          ('AccountClass'),('Nature'),('NormalBalance'),('Postable'),('DirectPostingAllowed'),
          ('Status'),('EffectiveFrom'),('EffectiveTo'),('SubledgerType'),('FinancialEventEligibility'),
          ('RecognitionGate'),('ReconciliationPolicy'),('AgingPolicy'),
          ('StatementMapping'),('SourceReference'),('DecisionReference'),('ChangeRequestReference'),
          ('DefinitionVersion'),('AuditReference'),('TaxModeConstraint'),('RecognitionRule'),('Dimensions')
      ) required(field_name)
     WHERE NOT EXISTS (
         SELECT 1 FROM accounting.coa_current_account_canonical_fields e
          WHERE e.account_code=d.account_code
            AND e.definition_version=d.definition_version
            AND e.field_name=required.field_name
     );

    SELECT count(*)::integer INTO v_complete
      FROM (
          SELECT account_code,definition_version
            FROM accounting.coa_current_account_canonical_fields
           GROUP BY account_code,definition_version
          HAVING count(*)=28
             AND count(DISTINCT field_name)=28
             AND count(*) FILTER (WHERE field_status IN ('UNRESOLVED','BLOCKED'))=0
             AND count(*) FILTER (WHERE field_name IN (
                 'AccountId','AccountCode','TitleFa','Level','AccountClass',
                 'Postable','DirectPostingAllowed','Status','EffectiveFrom',
                 'SubledgerType','FinancialEventEligibility',
                 'RecognitionGate','ReconciliationPolicy','AgingPolicy','StatementMapping',
                 'SourceReference','DecisionReference','DefinitionVersion','AuditReference'
             ) AND field_status='VERIFIED')=19
      ) complete;

    SELECT count(*)::integer INTO v_manual_blocked
      FROM accounting.read_effective_coa_account_access(current_date)
     WHERE manual_status='BLOCKED';

    SELECT count(*)::integer INTO v_verified_required
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name IN (
         'AccountId','AccountCode','TitleFa','Level','AccountClass',
         'Postable','DirectPostingAllowed','Status','EffectiveFrom',
         'SubledgerType','FinancialEventEligibility','TaxMode','TaxTreatment',
         'RecognitionGate','ReconciliationPolicy','AgingPolicy','StatementMapping',
         'SourceReference','DecisionReference','DefinitionVersion','AuditReference'
     )
       AND field_status='VERIFIED';

    SELECT count(*)::integer INTO v_event_verified
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name='FinancialEventEligibility' AND field_status='VERIFIED';

    SELECT count(*)::integer INTO v_bad_event_format
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name='FinancialEventEligibility'
       AND left(canonical_value #>> '{}',length('ALLOW[]|FORBID[')) <> 'ALLOW[]|FORBID[';

    SELECT count(*)::integer INTO v_bad_blocker_rationale
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status IN ('UNRESOLVED','BLOCKED')
       AND (rationale IS NULL OR btrim(rationale)='');

    SELECT count(*)::integer INTO v_bad_verified_evidence
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status='VERIFIED'
       AND (canonical_value='null'::jsonb
            OR source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE'));

    SELECT count(*)::integer INTO v_bad_unbacked_verified
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name IN ('TaxMode','TaxTreatment','RecognitionGate','AgingPolicy',
                          'StatementMapping','DecisionReference','ChangeRequestReference','AuditReference')
       AND field_status='VERIFIED';

    SELECT count(*)::integer INTO v_bad_not_applicable
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status='NOT_APPLICABLE'
       AND (canonical_value<>'null'::jsonb
            OR candidate_value IS NOT NULL
            OR rationale IS NULL OR btrim(rationale)='');

    -- This table is append-only. Earlier committed concurrency proofs retain complete
    -- 30-field snapshots for superseded definition versions; only the current v2 read model
    -- is expected to contain exactly 81 x 28 rows.
    SELECT count(*)::integer INTO v_persisted_evidence_rows
      FROM accounting.coa_account_canonical_field_evidence;

    SELECT count(*)::integer INTO v_bad_evidence_groups
      FROM (
          SELECT account_code,definition_version
            FROM accounting.coa_account_canonical_field_evidence
           GROUP BY account_code,definition_version
          HAVING count(*)<>30 OR count(DISTINCT field_name)<>30
      ) malformed_groups;

    SELECT count(*)::integer INTO v_orphaned_evidence_versions
      FROM accounting.coa_account_canonical_field_evidence e
      LEFT JOIN accounting.coa_account_definitions d
        ON d.account_code=e.account_code
       AND d.definition_version=e.definition_version
     WHERE d.account_code IS NULL;

    SELECT count(*)::integer INTO v_bad_event_like
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name='FinancialEventEligibility'
       AND (canonical_value #>> '{}') NOT LIKE 'ALLOW[]|FORBID[%';

    SELECT count(*)::integer INTO v_prohibited_110809_rows
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code='110809';

    SELECT count(*)::integer INTO v_forbidden_2115_rows
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code='2115';

    SELECT count(*)::integer INTO v_posting_enabled_definitions
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility IS DISTINCT FROM 'BLOCKED';

    SELECT count(*)::integer INTO v_postable_true_definitions
      FROM accounting.coa_current_account_definitions
     WHERE postable IS TRUE;

    SELECT count(*)::integer INTO v_direct_posting_true_definitions
      FROM accounting.coa_current_account_definitions
     WHERE direct_posting_allowed IS TRUE;

    SELECT count(*)::integer INTO v_effective_access_rows
      FROM accounting.read_effective_coa_account_access(current_date);

    IF v_accounts<>81 OR v_rows<>2268 OR v_missing_fields<>0
       OR v_persisted_evidence_rows<v_rows
       OR v_bad_evidence_groups<>0
       OR v_orphaned_evidence_versions<>0
       OR v_complete<>0 OR v_manual_blocked<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_canonical_fields
            WHERE field_name='FinancialEventEligibility' AND field_status='VERIFIED')<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_status IN ('UNRESOLVED','BLOCKED')
              AND (rationale IS NULL OR btrim(rationale)='')
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_status='VERIFIED'
              AND (canonical_value='null'::jsonb
                   OR source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE'))
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_status='NOT_APPLICABLE'
              AND (canonical_value<>'null'::jsonb
                   OR candidate_value IS NOT NULL
                   OR rationale IS NULL OR btrim(rationale)='')
       )
       OR v_bad_unbacked_verified<>0
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_name='FinancialEventEligibility'
              AND ((canonical_value #>> '{}') NOT LIKE 'ALLOW[]|FORBID[%')
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_fields WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_fields WHERE account_code='2115')
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       ) THEN
        RAISE EXCEPTION 'Migration 0060 Domain evidence baseline failed: accounts %, rows %, missing fields %, all-version evidence rows %, malformed version groups %, orphaned evidence versions %, complete accounts %, Manual blocked %, effective access rows %, RequiredVerified field rows %, event verified %, event format errors %, event LIKE failures %, blocker rationale errors %, verified evidence errors %, unsupported verified fields %, not-applicable errors %, prohibited 110809 rows %, forbidden 2115 rows %, non-BLOCKED posting definitions %, Postable=true definitions %, DirectPostingAllowed=true definitions %.',
            v_accounts,v_rows,v_missing_fields,v_persisted_evidence_rows,v_bad_evidence_groups,v_orphaned_evidence_versions,
            v_complete,v_manual_blocked,
            v_effective_access_rows,v_verified_required,v_event_verified,v_bad_event_format,v_bad_event_like,
            v_bad_blocker_rationale,v_bad_verified_evidence,v_bad_unbacked_verified,v_bad_not_applicable,
            v_prohibited_110809_rows,v_forbidden_2115_rows,v_posting_enabled_definitions,
            v_postable_true_definitions,v_direct_posting_true_definitions
            USING ERRCODE='23514';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_chart_of_accounts)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_chart_of_accounts
            WHERE jsonb_array_length(canonical_field_evidence)<>28
       ) THEN
        RAISE EXCEPTION 'Migration 0065 current COA read projection must expose the exact 28-field Canonical v2 payload for all 81 accounts.';
    END IF;

    BEGIN
        PERFORM accounting.manual_journal_assert_domain_canonical_fields(
            '1101',
            (SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
        );
        RAISE EXCEPTION 'Migration 0060 incorrectly accepted Manual ALLOW with an incomplete current production Domain definition.';
    EXCEPTION WHEN check_violation THEN
        IF position('complete Domain Canonical evidence' IN SQLERRM)=0 THEN
            RAISE;
        END IF;
    END;
END;
$baseline$;

DO $append_guard$
DECLARE
    v_next_version integer;
    v_error text;
    v_rejected boolean:=false;
BEGIN
    SELECT definition_version+1 INTO v_next_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='1101';

    BEGIN
        INSERT INTO accounting.coa_account_definitions (
            account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
            canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
            subledger_contract,tax_mode_constraint,effective_from,effective_to,
            canonical_status,release_scope,posting_eligibility,definition_reason,account_status,
            dimensions,recognition_rule
        )
        SELECT account_code,v_next_version,canonical_title_fa,canonical_title_en,parent_account_code,
               canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
               subledger_contract,tax_mode_constraint,effective_from,effective_to,
               canonical_status,release_scope,'BLOCKED',
               'Migration 0060 negative proof: deliberately omit 30 Domain fields',account_status,
               dimensions,recognition_rule
          FROM accounting.coa_current_account_definitions
         WHERE account_code='1101';

        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        VALUES (
            '1101',v_next_version,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
            'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
            'Migration 0060 disposable negative proof; preserve ACTIVE lifecycle',
            '"ACTIVE"'::jsonb,'COA-OWNER-ACTIVATE-ALL-81-20261226',1
        );

        -- Satisfy the independent Stage 3 contract; the missing Domain 30-field
        -- set must be the exact reason the definition append is rejected.
        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
        SELECT d.account_code,d.definition_version,f.feature_name,'BLOCKED',f.canonical_value,
               'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
               'Migration 0060 disposable negative proof',
               'Negative proof fixture; 12 legacy fields are present but 30 Domain fields are intentionally missing.'
          FROM accounting.coa_account_definitions d
         CROSS JOIN LATERAL (VALUES
            ('AccountClass',COALESCE(to_jsonb(d.account_class),'null'::jsonb)),
            ('Nature',COALESCE(to_jsonb(d.nature),'null'::jsonb)),
            ('NormalBalance',COALESCE(to_jsonb(d.normal_balance),'null'::jsonb)),
            ('EffectiveFrom',COALESCE(to_jsonb(d.effective_from),'null'::jsonb)),
            ('EffectiveTo',COALESCE(to_jsonb(d.effective_to),'null'::jsonb)),
            ('LifecycleStatus',COALESCE(to_jsonb(d.account_status),'null'::jsonb)),
            ('Postable',COALESCE(to_jsonb(d.postable),'null'::jsonb)),
            ('DirectPostingAllowed',COALESCE(to_jsonb(d.direct_posting_allowed),'null'::jsonb)),
            ('SubledgerContract',COALESCE(to_jsonb(d.subledger_contract),'null'::jsonb)),
            ('Dimensions',COALESCE(d.dimensions,'null'::jsonb)),
            ('TaxModeConstraint',COALESCE(to_jsonb(d.tax_mode_constraint),'null'::jsonb)),
            ('RecognitionRule',COALESCE(to_jsonb(d.recognition_rule),'null'::jsonb))
         ) f(feature_name,canonical_value)
         WHERE d.account_code='1101' AND d.definition_version=v_next_version;

        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Migration 0065 accepted an AccountDefinition without an exact current Canonical contract binding.';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact current Canonical contract binding' IN v_error)>0;
    END;

    SET CONSTRAINTS ALL DEFERRED;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0060 missing-30-field append was not rejected by the intended deferred completeness constraint: %.',
            COALESCE(v_error,'no constraint error');
    END IF;

    IF (SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
        <>v_next_version-1 THEN
        RAISE EXCEPTION 'Rejected Domain-incomplete AccountDefinition version leaked beyond its savepoint.';
    END IF;
END;
$append_guard$;

DO $unsupported_source_guard$
DECLARE
    v_version integer;
    v_rejected boolean:=false;
    v_error text;
BEGIN
    SELECT definition_version INTO v_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='1101';

    BEGIN
        -- TaxMode has no exact field-specific source row for this account/version.
        -- An existing but unrelated workpaper reference must not promote it to VERIFIED.
        -- Duplicate PK is intentionally secondary: BEFORE INSERT must reject first.
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            ('1101',v_version,'TaxMode','VERIFIED','"3"'::jsonb,NULL,
             'CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','WP06-7B-v0.2',1,
             'Negative proof: unrelated workpaper is not an authoritative TaxMode projection',
             NULL,NULL,NULL);
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('no exact field-specific authoritative source projection' IN v_error)>0;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0060 accepted VERIFIED evidence without an exact field-specific source row: %.',
            COALESCE(v_error,'no trigger rejection');
    END IF;
END;
$unsupported_source_guard$;

DO $immutable$
DECLARE
    v_rejected boolean;
BEGIN
    v_rejected:=false;
    BEGIN
        UPDATE accounting.coa_account_canonical_field_evidence
           SET rationale='tamper'
         WHERE account_code='1101' AND definition_version=(
             SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101'
         ) AND field_name='Nature';
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0060 accepted UPDATE of immutable Domain field evidence.';
    END IF;

    v_rejected:=false;
    BEGIN
        DELETE FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1101' AND definition_version=(
             SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101'
         ) AND field_name='Nature';
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0060 accepted DELETE of immutable Domain field evidence.';
    END IF;

    v_rejected:=false;
    BEGIN
        TRUNCATE accounting.coa_account_canonical_field_evidence;
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0060 accepted TRUNCATE of immutable Domain field evidence.';
    END IF;
END;
$immutable$;

DO $runtime_acl$
BEGIN
    IF has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_current_account_canonical_fields','SELECT')
       OR has_function_privilege('mdgsm_runtime','accounting.manual_journal_assert_domain_canonical_fields(text,integer)','EXECUTE')
       OR NOT has_table_privilege('mdgsm_runtime','accounting.coa_current_chart_of_accounts','SELECT') THEN
        RAISE EXCEPTION 'Migration 0060 Runtime ACL must expose only the existing current COA view, never the canonical evidence source or assertion helper.';
    END IF;
END;
$runtime_acl$;

SET ROLE mdgsm_runtime;
DO $runtime_read$
DECLARE
    v_accounts integer;
    v_bad integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_chart_of_accounts;
    SELECT count(*)::integer INTO v_bad
      FROM accounting.coa_current_chart_of_accounts
     WHERE jsonb_array_length(canonical_field_evidence)<>28;
    IF v_accounts<>81 OR v_bad<>0 THEN
        RAISE EXCEPTION 'Runtime could not read the exact 81x30 COA projection: accounts %, invalid payloads %.',
            v_accounts,v_bad;
    END IF;
END;
$runtime_read$;
RESET ROLE;

ROLLBACK;
