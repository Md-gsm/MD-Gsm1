\set ON_ERROR_STOP on
DO $verification$
DECLARE
    v_accounts integer;
    v_definitions integer;
    v_history integer;
    v_feature_rows integer;
    v_feature_sets integer;
    v_migration61_feature_rows integer;
    v_migration61_feature_sets integer;
    v_migration61_feature_accounts integer;
    v_unresolved integer;
    v_blocked integer;
    v_parent_count integer;
    v_5106_version integer;
    v_5106_nature_verified integer;
    v_5106_normal_balance_verified integer;
    v_5106_lifecycle_active integer;
    v_5106_feature_summary text;
    v_current_feature_rows integer;
    v_header_na_features integer;
    v_unexpected_na_features integer;
    v_header_na_domain_rows integer;
    v_header_na_source_rows integer;
    v_header_channel_rows integer;
    v_header_blocked_channel_rows integer;
BEGIN
    SELECT count(*) INTO v_accounts
      FROM accounting.coa_current_account_definitions
     WHERE definition_version>=3;
    SELECT count(*) INTO v_definitions
      FROM accounting.coa_account_definitions
     WHERE definition_version>=3;
    SELECT count(*) INTO v_history
      FROM accounting.coa_account_definition_history;
    SELECT count(*),count(DISTINCT (account_code,definition_version))
      INTO v_feature_rows,v_feature_sets
      FROM accounting.coa_account_canonical_feature_evidence
     WHERE definition_version>=3;
    SELECT count(*)::integer,
           count(DISTINCT (e.account_code,e.definition_version))::integer,
           count(DISTINCT e.account_code)::integer
      INTO v_migration61_feature_rows,v_migration61_feature_sets,v_migration61_feature_accounts
      FROM accounting.coa_account_canonical_feature_evidence e
      JOIN accounting.coa_account_definitions d
        USING(account_code,definition_version)
     WHERE d.definition_reason LIKE 'Migration 0061:%';

    SELECT count(*) FILTER (WHERE feature_status='UNRESOLVED'),
           count(*) FILTER (WHERE feature_status='BLOCKED')
      INTO v_unresolved,v_blocked
      FROM accounting.coa_account_canonical_feature_evidence
     WHERE definition_version>=3;
    SELECT count(*) INTO v_parent_count
      FROM accounting.coa_current_account_definitions
     WHERE account_code IN ('1103','1104','1106','1107','1108','6108','6202')
       AND postable IS FALSE AND direct_posting_allowed IS FALSE;

    -- The pre-0061 feature baseline is 2,952 rows over 246 version groups.
    -- Migration 0061 adds four immutable header versions with exactly twelve
    -- feature records each: 48 rows in four version groups. Definition history
    -- also includes the committed COA 0039 concurrency winner; definition count
    -- and feature-set count are separate persisted cardinalities, not equivalents.
    IF v_accounts<>81 OR v_definitions<>251 OR v_history<>413
       OR v_feature_rows<>3000 OR v_feature_sets<>250
       OR v_migration61_feature_rows<>48
       OR v_migration61_feature_sets<>4
       OR v_migration61_feature_accounts<>4
       OR v_parent_count<>7 OR v_unresolved=0 OR v_blocked=0 THEN
        RAISE EXCEPTION 'COA 0044 post-0061 cardinality/status proof failed: current accounts %, definition rows at v3+ %, immutable history %, all-version feature rows %, all-version feature sets %, Migration 0061 feature rows %, Migration 0061 feature sets %, Migration 0061 accounts %, parent guards %, unresolved %, blocked %.',
            v_accounts,v_definitions,v_history,v_feature_rows,v_feature_sets,
            v_migration61_feature_rows,v_migration61_feature_sets,v_migration61_feature_accounts,
            v_parent_count,v_unresolved,v_blocked;
    END IF;

    IF EXISTS (
        SELECT d.account_code,d.definition_version
          FROM accounting.coa_account_definitions d
          LEFT JOIN accounting.coa_account_canonical_feature_evidence e
            USING(account_code,definition_version)
         WHERE d.definition_reason LIKE 'Migration 0061:%'
         GROUP BY d.account_code,d.definition_version
        HAVING count(e.feature_name)<>12 OR count(DISTINCT e.feature_name)<>12
    ) THEN
        RAISE EXCEPTION 'Each of the four Migration 0061 header versions must have exactly twelve unique feature evidence rows.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions d
          LEFT JOIN accounting.coa_account_canonical_feature_evidence e
            ON e.account_code=d.account_code
           AND e.definition_version=d.definition_version
         GROUP BY d.account_code,d.definition_version
        HAVING count(e.feature_name)<>12 OR count(DISTINCT e.feature_name)<>12
    ) THEN
        RAISE EXCEPTION 'Every current account definition must have exactly twelve Stage 3 feature evidence records.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_canonical_feature_evidence
         WHERE definition_version>=3
           AND feature_status='VERIFIED'
           AND (canonical_value='null'::jsonb OR candidate_value IS NOT NULL OR rationale IS NOT NULL)
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_canonical_feature_evidence
         WHERE definition_version>=3
           AND feature_status='UNRESOLVED'
           AND canonical_value<>'null'::jsonb
    ) THEN
        RAISE EXCEPTION 'Canonical feature evidence dispositions are inconsistent with their values.';
    END IF;

    SELECT definition_version INTO v_5106_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='5106';

    SELECT count(*) FILTER (
               WHERE feature_name='Nature' AND feature_status='VERIFIED'
                 AND canonical_value='"Expense"'::jsonb),
           count(*) FILTER (
               WHERE feature_name='NormalBalance' AND feature_status='VERIFIED'
                 AND canonical_value='"DEBIT"'::jsonb),
           count(*) FILTER (
               WHERE feature_name='LifecycleStatus' AND feature_status='VERIFIED'
                 AND canonical_value='"ACTIVE"'::jsonb),
           string_agg(feature_name || ':' || feature_status || ':' || canonical_value::text,
                      '; ' ORDER BY feature_name)
      INTO v_5106_nature_verified,v_5106_normal_balance_verified,
           v_5106_lifecycle_active,v_5106_feature_summary
      FROM accounting.coa_current_account_canonical_features
     WHERE account_code='5106';

    RAISE NOTICE 'COA 5106 diagnostic: definition_version %, Nature Expense/VERIFIED %, NormalBalance DEBIT/VERIFIED %, LifecycleStatus ACTIVE/VERIFIED %, features [%].',
        v_5106_version,v_5106_nature_verified,v_5106_normal_balance_verified,
        v_5106_lifecycle_active,COALESCE(v_5106_feature_summary,'<none>');

    SELECT count(*)::integer INTO v_current_feature_rows
      FROM accounting.coa_current_account_canonical_features;

    SELECT count(*)::integer INTO v_header_na_features
      FROM accounting.coa_current_account_canonical_features
     WHERE account_code IN ('1104','1106','1107','1108')
       AND feature_name IN ('Nature','NormalBalance')
       AND feature_status='NOT_APPLICABLE'
       AND canonical_value='null'::jsonb
       AND source_kind='CONTROLLED_WORKPAPER'
       AND source_evidence_status='SOURCE_SNAPSHOT'
       AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND source_locator LIKE '%MDG-COA-GATE-017%'
       AND decision_ref IS NULL AND decision_version IS NULL;

    SELECT count(*)::integer INTO v_unexpected_na_features
      FROM accounting.coa_current_account_canonical_features
     WHERE feature_name IN ('Nature','NormalBalance')
       AND feature_status='NOT_APPLICABLE'
       AND account_code NOT IN ('1104','1106','1107','1108');

    SELECT count(*)::integer INTO v_header_na_domain_rows
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code IN ('1104','1106','1107','1108')
       AND field_name IN ('Nature','NormalBalance')
       AND field_status='NOT_APPLICABLE'
       AND canonical_value='null'::jsonb
       AND candidate_value IS NULL
       AND source_kind='CONTROLLED_WORKPAPER'
       AND source_evidence_status='SOURCE_SNAPSHOT'
       AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND source_locator LIKE '%MDG-COA-GATE-017%'
       AND decision_ref IS NULL AND decision_version IS NULL;

    SELECT count(*)::integer INTO v_header_na_source_rows
      FROM accounting.coa_account_definition_sources s
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=s.account_code AND d.definition_version=s.definition_version
     WHERE d.account_code IN ('1104','1106','1107','1108')
       AND s.attribute_name IN ('nature','normal_balance')
       AND s.source_kind='CONTROLLED_WORKPAPER'
       AND s.evidence_status='SOURCE_SNAPSHOT'
       AND s.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND s.source_version=1
       AND s.source_value='null'::jsonb
       AND s.source_locator LIKE '%MDG-COA-GATE-017%'
       AND s.decision_ref IS NULL AND s.decision_version IS NULL;

    SELECT count(*)::integer,
           (count(*) FILTER (WHERE c.disposition='BLOCKED'))::integer
      INTO v_header_channel_rows,v_header_blocked_channel_rows
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE d.account_code IN ('1104','1106','1107','1108')
       AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING');

    RAISE NOTICE 'COA 0044 current-feature diagnostics: rows %, approved header N/A feature rows %, Domain N/A rows %, Domain source rows %, current header channels %/% blocked, unexpected N/A feature rows %, COA 5106 definition v%, Nature %, NormalBalance %, LifecycleStatus %.',
        v_current_feature_rows,v_header_na_features,v_header_na_domain_rows,v_header_na_source_rows,
        v_header_channel_rows,v_header_blocked_channel_rows,v_unexpected_na_features,
        v_5106_version,v_5106_nature_verified,v_5106_normal_balance_verified,v_5106_lifecycle_active;

    IF v_current_feature_rows<>972 OR v_header_na_features<>8
       OR v_header_na_domain_rows<>8 OR v_header_na_source_rows<>8
       OR v_header_channel_rows<>8 OR v_header_blocked_channel_rows<>8
       OR v_unexpected_na_features<>0 OR v_5106_nature_verified<>1
       OR v_5106_normal_balance_verified<>1
       OR v_5106_lifecycle_active<>1 THEN
        RAISE EXCEPTION 'COA 0044 current header invariants failed: features %, feature N/A %, Domain N/A %, Domain sources %, channel rows %/blocked %, unexpected N/A %, 5106 Nature %, NormalBalance %, LifecycleStatus %; evidence [%].',
            v_current_feature_rows,v_header_na_features,v_header_na_domain_rows,v_header_na_source_rows,
            v_header_channel_rows,v_header_blocked_channel_rows,v_unexpected_na_features,
            v_5106_nature_verified,v_5106_normal_balance_verified,v_5106_lifecycle_active,
            COALESCE(v_5106_feature_summary,'<none>');
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE account_status='ACTIVE')<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE definition_version=2 AND account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE definition_version=2 AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_features
            WHERE feature_name IN ('Postable','DirectPostingAllowed')
              AND feature_status='VERIFIED'
              AND canonical_value='true'::jsonb
       ) THEN
        RAISE EXCEPTION 'COA lifecycle or Posting fail-closed boundary changed.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes
            WHERE hierarchy_version=1 AND parent_account_code IS NOT NULL)<>20
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115') THEN
        RAISE EXCEPTION 'COA Stage 2 hierarchy or prohibited/candidate account boundary changed.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_canonical_feature_evidence
         WHERE definition_version>=3
           AND source_ref IS NULL
    ) OR EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions d
          LEFT JOIN accounting.coa_account_canonical_feature_evidence e
            ON e.account_code=d.account_code AND e.definition_version=d.definition_version
         WHERE e.account_code IS NULL
    ) THEN
        RAISE EXCEPTION 'A Stage 3 account feature has no version-bound source lineage.';
    END IF;
END;
$verification$;

DO $immutability$
BEGIN
    BEGIN
        UPDATE accounting.coa_account_canonical_feature_evidence
           SET rationale='tamper'
         WHERE account_code='1101' AND definition_version=3 AND feature_name='Nature';
        RAISE EXCEPTION 'COA 0044 immutable feature evidence accepted UPDATE.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.coa_account_canonical_feature_evidence
         WHERE account_code='1101' AND definition_version=3 AND feature_name='Nature';
        RAISE EXCEPTION 'COA 0044 immutable feature evidence accepted DELETE.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$immutability$;

DO $fail_closed$
DECLARE
    v_next_version integer;
BEGIN
    SELECT definition_version+1 INTO v_next_version
      FROM accounting.coa_current_account_definitions WHERE account_code='1101';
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
               canonical_status,release_scope,'BLOCKED','proof: missing Stage 3 evidence',account_status,
               dimensions,recognition_rule
          FROM accounting.coa_current_account_definitions
         WHERE account_code='1101';

        -- Satisfy the independent lifecycle-status guard so this negative
        -- proof isolates canonical-feature completeness.
        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        SELECT '1101',v_next_version,'account_status','CONTROLLED_WORKPAPER','UNRESOLVED',
               'COA-STATUS-0039-RESERVATION',1,
               'Disposable PostgreSQL 18 canonical-feature negative proof',
               to_jsonb(d.account_status),NULL,NULL
          FROM accounting.coa_current_account_definitions d
         WHERE d.account_code='1101';

        -- Satisfy the independent Stage 3 twelve-feature contract so this proof
        -- isolates the additional Migration 0060 30-field Domain completeness guard.
        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
        SELECT d.account_code,d.definition_version,f.feature_name,'BLOCKED',f.canonical_value,
               'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
               'COA 0044 proof; Migration 0060 incomplete Domain fields',
               'Negative proof fixture; 12 legacy fields do not satisfy the additional 30-field Domain contract.'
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
        RAISE EXCEPTION 'COA 0044 accepted a new definition version without the 30-field Domain evidence contract.';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        NULL;
    END;
    SET CONSTRAINTS ALL DEFERRED;
END;
$fail_closed$;

DO $mismatch$
DECLARE
    v_next_version integer;
BEGIN
    SELECT definition_version+1 INTO v_next_version
      FROM accounting.coa_current_account_definitions WHERE account_code='1101';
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
               canonical_status,release_scope,'BLOCKED','proof: mismatched Stage 3 feature value',account_status,
               dimensions,recognition_rule
          FROM accounting.coa_current_account_definitions
         WHERE account_code='1101';

        INSERT INTO accounting.coa_account_canonical_feature_evidence (
            account_code,definition_version,feature_name,feature_status,canonical_value,
            source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale
        ) VALUES (
            '1101',v_next_version,'RecognitionRule','BLOCKED','"UNSUPPORTED"'::jsonb,
            'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
            'COA 0044 negative proof','Mismatched canonical value must be rejected.'
        );
        RAISE EXCEPTION 'COA 0044 accepted feature evidence which disagrees with the immutable definition.';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        NULL;
    END;
END;
$mismatch$;

DO $cleanup$
BEGIN
    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='1101'
                  AND definition_version=(SELECT definition_version+1 FROM accounting.coa_current_account_definitions WHERE account_code='1101'))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_canonical_feature_evidence WHERE account_code='1101'
                  AND definition_version=(SELECT definition_version+1 FROM accounting.coa_current_account_definitions WHERE account_code='1101')) THEN
        RAISE EXCEPTION 'COA 0044 negative proofs left uncommitted next-version records behind.';
    END IF;
END;
$cleanup$;
