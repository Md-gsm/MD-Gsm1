-- Migration 0061 PostgreSQL 18 disposable proof: header Nature/NormalBalance N/A.
\set ON_ERROR_STOP on

DO $marker$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Migration 0061 proof outside a marked disposable database.';
    END IF;
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0061 proof requires PostgreSQL 18.';
    END IF;
END;
$marker$;

BEGIN;

DO $domain_guard_acl$
DECLARE
    v_function_owner text;
BEGIN
    SELECT pg_get_userbyid(p.proowner)
      INTO v_function_owner
      FROM pg_proc p
     WHERE p.oid='accounting.coa_domain_field_guard_insert()'::regprocedure;

    IF v_function_owner IS DISTINCT FROM 'mdgsm_schema_owner'
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_registry','SELECT')
       OR NOT has_column_privilege('mdgsm_schema_owner','accounting.coa_account_registry','account_code','UPDATE') THEN
        RAISE EXCEPTION 'Migration 0061 requires the fixed Domain guard owner and minimum registry row-lock ACL.'
            USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid='accounting.coa_account_registry'::regclass
           AND tgname='tr_coa_account_registry_immutable'
           AND NOT tgisinternal AND tgenabled<>'D'
    ) THEN
        RAISE EXCEPTION 'Migration 0061 requires the immutable COA registry UPDATE guard.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
        IF has_table_privilege('mdgsm_runtime','accounting.coa_account_registry','UPDATE')
           OR EXISTS (
               SELECT 1
                 FROM pg_attribute a
                WHERE a.attrelid='accounting.coa_account_registry'::regclass
                  AND a.attnum>0 AND NOT a.attisdropped
                  AND has_column_privilege(
                      'mdgsm_runtime','accounting.coa_account_registry',a.attname,'UPDATE')
           ) THEN
            RAISE EXCEPTION 'Migration 0061 must not grant registry row-lock capability to Runtime.'
                USING ERRCODE='42501';
        END IF;
    END IF;
END;
$domain_guard_acl$;

DO $registry_update_immutability$
DECLARE
    v_rejected boolean:=false;
BEGIN
    BEGIN
        UPDATE accounting.coa_account_registry
           SET account_code=account_code
         WHERE account_code='1104';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected:=true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 column-scoped row-lock ACL allowed mutation of the immutable COA registry.';
    END IF;
END;
$registry_update_immutability$;

DO $baseline$
DECLARE
    v_accounts integer;
    v_domain_rows integer;
    v_feature_rows integer;
    v_targets integer;
    v_na_fields integer;
    v_na_features integer;
    v_source_rows integer;
    v_source_decision integer;
    v_current_channels integer;
    v_manual_blocked integer;
    v_auto_blocked integer;
    v_all_posting_blocked integer;
    v_access_rows integer;
    v_manual_access_blocked integer;
    v_auto_access_blocked integer;
    v_bad_rationale integer;
    v_bad_sources integer;
BEGIN
    SELECT count(*) INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r USING(account_code)
     WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809';
    SELECT count(*) INTO v_domain_rows FROM accounting.coa_current_account_canonical_fields;
    SELECT count(*) INTO v_feature_rows
      FROM accounting.coa_current_account_canonical_features;
    -- A later valid append-only version (for example the 0038 concurrency winner)
    -- may have a different explanatory definition_reason. Current classification is
    -- therefore proved from exact-version Domain Gate 017 evidence, not free-text reason.
    SELECT count(*) INTO v_targets
      FROM accounting.coa_current_account_definitions d
     WHERE d.account_code IN ('1104','1106','1107','1108')
       AND d.nature IS NULL AND d.normal_balance IS NULL
       AND d.postable IS FALSE AND d.direct_posting_allowed IS FALSE
       AND d.posting_eligibility='BLOCKED'
       AND d.account_status='ACTIVE'
       AND EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields n
            WHERE n.account_code=d.account_code
              AND n.definition_version=d.definition_version
              AND n.field_name='Nature'
              AND n.field_status='NOT_APPLICABLE'
              AND n.canonical_value='null'::jsonb
              AND n.candidate_value IS NULL
              AND n.source_kind='CONTROLLED_WORKPAPER'
              AND n.source_evidence_status='SOURCE_SNAPSHOT'
              AND n.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
              AND n.source_version=1
              AND n.decision_ref IS NULL
              AND n.decision_version IS NULL
              AND n.source_locator LIKE '%MDG-COA-GATE-017%'
              AND n.rationale IS NOT NULL AND btrim(n.rationale)<>''
       )
       AND EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields b
            WHERE b.account_code=d.account_code
              AND b.definition_version=d.definition_version
              AND b.field_name='NormalBalance'
              AND b.field_status='NOT_APPLICABLE'
              AND b.canonical_value='null'::jsonb
              AND b.candidate_value IS NULL
              AND b.source_kind='CONTROLLED_WORKPAPER'
              AND b.source_evidence_status='SOURCE_SNAPSHOT'
              AND b.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
              AND b.source_version=1
              AND b.decision_ref IS NULL
              AND b.decision_version IS NULL
              AND b.source_locator LIKE '%MDG-COA-GATE-017%'
              AND b.rationale IS NOT NULL AND btrim(b.rationale)<>''
       );

    SELECT count(*) INTO v_na_fields
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code IN ('1104','1106','1107','1108')
       AND field_name IN ('Nature','NormalBalance')
       AND field_status='NOT_APPLICABLE'
       AND canonical_value='null'::jsonb
       AND candidate_value IS NULL
       AND source_kind='CONTROLLED_WORKPAPER'
       AND source_evidence_status='SOURCE_SNAPSHOT'
       AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND source_version=1
       AND decision_ref IS NULL
       AND decision_version IS NULL
       AND source_locator LIKE '%MDG-COA-GATE-017%'
       AND rationale IS NOT NULL AND btrim(rationale)<>'';

    SELECT count(*) INTO v_na_features
      FROM accounting.coa_current_account_canonical_features
     WHERE account_code IN ('1104','1106','1107','1108')
       AND feature_name IN ('Nature','NormalBalance')
       AND feature_status='NOT_APPLICABLE'
       AND canonical_value='null'::jsonb
       AND candidate_value IS NULL
       AND source_kind='CONTROLLED_WORKPAPER'
       AND source_evidence_status='SOURCE_SNAPSHOT'
       AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND source_version=1
       AND source_locator LIKE '%MDG-COA-GATE-017%'
       AND decision_ref IS NULL
       AND decision_version IS NULL
       AND rationale IS NOT NULL AND btrim(rationale)<>'';

    SELECT count(*) INTO v_source_rows
      FROM accounting.coa_account_definition_sources s
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=s.account_code AND d.definition_version=s.definition_version
     WHERE s.account_code IN ('1104','1106','1107','1108')
       AND s.attribute_name IN ('nature','normal_balance')
       AND s.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND s.source_version=1
       AND s.source_value='null'::jsonb
       AND s.source_kind='CONTROLLED_WORKPAPER'
       AND s.evidence_status='SOURCE_SNAPSHOT'
       AND s.decision_ref IS NULL
       AND s.decision_version IS NULL;

    SELECT count(*) INTO v_source_decision
      FROM accounting.coa_decision_evidence
     WHERE decision_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND decision_version=1
       AND evidence_status='SOURCE_REFERENCE'
       AND source_ref='tests/MDGsm.Domain.Tests/Accounting/AccountCanonicalGateTests.cs'
       AND source_sha256='684f9a380d667e25bca6679b0df046b3fad07c85d946938ab39ed95807a3ce5e'
       AND source_blob_sha IS NULL
       AND evidence_locator LIKE '%MDG-COA-GATE-017%';

    SELECT count(*) INTO v_current_channels
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version;
    SELECT count(*) INTO v_manual_blocked
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE c.channel='MANUAL_JOURNAL' AND c.disposition='BLOCKED';
    SELECT count(*) INTO v_auto_blocked
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE c.channel='AUTOMATIC_POSTING' AND c.disposition='BLOCKED';
    SELECT count(*) INTO v_all_posting_blocked
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE;

    SELECT count(*) INTO v_access_rows
      FROM accounting.read_effective_coa_account_access(current_date);
    SELECT count(*) INTO v_manual_access_blocked
      FROM accounting.read_effective_coa_account_access(current_date)
     WHERE manual_status='BLOCKED';
    SELECT count(*) INTO v_auto_access_blocked
      FROM accounting.read_effective_coa_account_access(current_date)
     WHERE automatic_status='BLOCKED';

    SELECT count(*) INTO v_bad_rationale
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status IN ('UNRESOLVED','BLOCKED')
       AND (rationale IS NULL OR btrim(rationale)='');
    SELECT count(*) INTO v_bad_sources
      FROM accounting.coa_current_account_canonical_fields
     WHERE source_ref IS NULL OR btrim(source_ref)=''
        OR source_version IS NULL OR source_locator IS NULL OR btrim(source_locator)='';

    IF v_accounts<>81 OR v_domain_rows<>2430 OR v_feature_rows<>972
       OR v_targets<>4 OR v_na_fields<>8 OR v_na_features<>8 OR v_source_rows<>8
       OR v_source_decision<>1
       OR v_current_channels<>162 OR v_manual_blocked<>81 OR v_auto_blocked<>81
       OR v_all_posting_blocked<>81 OR v_access_rows<>81
       OR v_manual_access_blocked<>81 OR v_auto_access_blocked<>81
       OR v_bad_rationale<>0 OR v_bad_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_name IN ('Nature','NormalBalance')
              AND field_status='NOT_APPLICABLE'
              AND account_code NOT IN ('1104','1106','1107','1108')
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE account_code IN ('1104','1106','1107','1108')
              AND field_name IN ('Postable','DirectPostingAllowed')
              AND (field_status<>'VERIFIED' OR canonical_value IS DISTINCT FROM to_jsonb('false'::text))
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE account_code IN ('1104','1106','1107','1108')
              AND (nature IS NOT NULL OR normal_balance IS NOT NULL
                   OR postable IS DISTINCT FROM FALSE
                   OR direct_posting_allowed IS DISTINCT FROM FALSE
                   OR posting_eligibility<>'BLOCKED')
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0061 proof failed: accounts %, Domain rows %, features %, target headers %, N/A Domain %, N/A features %, source rows %, Domain-rule source references %, current channel rows %, Manual blocked %, Automatic blocked %, global Posting blocked %, access rows %, Manual access blocked %, Automatic access blocked %, blocker rationale gaps %, source gaps %.',
            v_accounts,v_domain_rows,v_feature_rows,v_targets,v_na_fields,v_na_features,v_source_rows,v_source_decision,
            v_current_channels,v_manual_blocked,v_auto_blocked,v_all_posting_blocked,v_access_rows,
            v_manual_access_blocked,v_auto_access_blocked,v_bad_rationale,v_bad_sources
            USING ERRCODE='23514';
    END IF;
END;
$baseline$;

DO $header_na_downgrade$
DECLARE
    v_next_version integer;
    v_rejected boolean:=false;
    v_error_message text;
BEGIN
    SELECT definition_version+1 INTO v_next_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='1104';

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
               canonical_status,release_scope,'BLOCKED','Negative proof: attempted N/A downgrade',account_status,
               dimensions,recognition_rule
          FROM accounting.coa_current_account_definitions
         WHERE account_code='1104';

        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        SELECT '1104',v_next_version,s.attribute_name,s.source_kind,s.evidence_status,
               s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
          FROM accounting.coa_account_definition_sources s
         WHERE s.account_code='1104'
           AND s.definition_version=v_next_version-1;

        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            ('1104',v_next_version,'Nature','BLOCKED','null'::jsonb,NULL,
             'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
             'Negative proof: attempted to downgrade Domain Gate 017 N/A',
             NULL,NULL,'Negative proof must be rejected before commit.');

        RAISE EXCEPTION 'Migration 0061 accepted a header Nature downgrade from NOT_APPLICABLE.';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error_message=MESSAGE_TEXT;
        IF v_error_message<>'Summary-header Nature/NormalBalance must preserve Migration 0061 Domain Gate 017 NOT_APPLICABLE evidence.' THEN
            RAISE;
        END IF;
        v_rejected:=true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 did not reject a header Nature downgrade.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE account_code='1104' AND definition_version=v_next_version
    ) THEN
        RAISE EXCEPTION 'Rejected N/A downgrade left a definition version behind.';
    END IF;
END;
$header_na_downgrade$;

DO $header_na_missing_channel$
DECLARE
    v_next_version integer;
    v_rejected boolean:=false;
    v_error_message text;
BEGIN
    SELECT definition_version+1 INTO v_next_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='1104';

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
               canonical_status,release_scope,'BLOCKED','Negative proof: missing channel carry-forward',account_status,
               dimensions,recognition_rule
          FROM accounting.coa_current_account_definitions
         WHERE account_code='1104';

        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        SELECT '1104',v_next_version,s.attribute_name,s.source_kind,s.evidence_status,
               s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
          FROM accounting.coa_account_definition_sources s
         WHERE s.account_code='1104'
           AND s.definition_version=v_next_version-1;

        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        SELECT e.account_code,v_next_version,e.feature_name,e.feature_status,e.canonical_value,e.candidate_value,
               e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,
               e.decision_ref,e.decision_version,e.rationale
          FROM accounting.coa_account_canonical_feature_evidence e
         WHERE e.account_code='1104'
           AND e.definition_version=v_next_version-1;

        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        SELECT e.account_code,v_next_version,e.field_name,
               CASE WHEN e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE'
                    THEN 'BLOCKED' ELSE e.field_status END,
               CASE WHEN e.field_name='DefinitionVersion'
                    THEN to_jsonb(v_next_version::text) ELSE e.canonical_value END,
               e.candidate_value,e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
               e.source_locator,e.decision_ref,e.decision_version,
               CASE WHEN e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE'
                    THEN 'Migration 0063 projection: unsupported legacy EffectiveTo N/A remains blocked.'
                    ELSE e.rationale END
          FROM accounting.coa_account_canonical_field_evidence e
         WHERE e.account_code='1104'
           AND e.definition_version=v_next_version-1;

        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Migration 0061 accepted a new header definition without current BLOCKED channel dispositions.';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error_message=MESSAGE_TEXT;
        IF v_error_message NOT LIKE 'Post-0061 structural-header version 1104/%' THEN
            RAISE;
        END IF;
        v_rejected:=true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 did not reject a header version missing BLOCKED channel carry-forward.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE account_code='1104' AND definition_version=v_next_version
    ) THEN
        RAISE EXCEPTION 'Rejected missing-channel header version left a definition version behind.';
    END IF;
END;
$header_na_missing_channel$;

DO $immutability$
DECLARE
    v_state text;
    v_rejected boolean;
BEGIN
    v_rejected:=false;
    BEGIN
        UPDATE accounting.coa_account_canonical_field_evidence
           SET rationale='tamper'
         WHERE account_code='1104'
           AND definition_version=(SELECT max(definition_version) FROM accounting.coa_account_definitions WHERE account_code='1104')
           AND field_name='Nature';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state=RETURNED_SQLSTATE;
        IF v_state<>'55000' THEN RAISE; END IF;
        v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 Domain NOT_APPLICABLE evidence accepted an UPDATE.';
    END IF;

    v_rejected:=false;
    BEGIN
        DELETE FROM accounting.coa_account_canonical_feature_evidence
         WHERE account_code='1104'
           AND definition_version=(SELECT max(definition_version) FROM accounting.coa_account_definitions WHERE account_code='1104')
           AND feature_name='Nature';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state=RETURNED_SQLSTATE;
        IF v_state<>'55000' THEN RAISE; END IF;
        v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 Feature NOT_APPLICABLE evidence accepted a DELETE.';
    END IF;

    v_rejected:=false;
    BEGIN
        UPDATE accounting.coa_account_channel_dispositions
           SET disposition='ALLOW'
         WHERE account_code='1104'
           AND definition_version=(SELECT max(definition_version) FROM accounting.coa_account_definitions WHERE account_code='1104')
           AND channel='MANUAL_JOURNAL';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state=RETURNED_SQLSTATE;
        IF v_state<>'55000' THEN RAISE; END IF;
        v_rejected:=true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0061 channel disposition accepted mutation.';
    END IF;
END;
$immutability$;

ROLLBACK;

SELECT 'PASS: Migration 0061 exact Domain Gate 017 source lineage, four summary-header N/A fields, immutable version history, 81-account read-model completeness and all Manual/Automatic/Posting gates remain BLOCKED.' AS migration_0061_result;
