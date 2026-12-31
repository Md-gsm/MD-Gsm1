-- PostgreSQL 18 disposable proof for Accounting Migration 0040.
-- Caller verifies disposable DB marker, manifest/registry checksum and migration replay.
BEGIN;
DO $proof$
DECLARE
    v_rejected boolean := false;
    v_error text;
BEGIN
    RAISE NOTICE 'Migration 0040 proof observed definitions: v1 %, v2 %, v3 %, v4 %, v5 %, v6 %, v7 %, total %, current v5 %, current v6 %, current v7 %',
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=3),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=4),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=5),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=6),
        (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=7),
        (SELECT count(*) FROM accounting.coa_account_definitions),
        (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=5),
        (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=6),
        (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=7);
    IF (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT')<>81 THEN
        RAISE EXCEPTION 'Migration 0040 changed the account registry.';
    END IF;

    -- The proof runs after test_accounting_coa_0039.sh commits its disposable
    -- concurrency winner for 2101. Preserve that intentional extra v6 in this
    -- post-concurrency inventory; the pre-concurrency 0061 baseline was 412.
    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=3)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=4)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=5)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=6)<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=7)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions)<>413
       OR (SELECT count(*) FROM accounting.coa_account_definition_history)<>413
       OR EXISTS (
            SELECT 1 FROM accounting.coa_account_definitions
             WHERE definition_version=6
               AND account_code NOT IN ('1101','1104','1106','1107','1108','2101','5106')
       )
       OR EXISTS (
            SELECT 1 FROM accounting.coa_account_definitions
             WHERE definition_version=7 AND account_code<>'1104'
       ) THEN
        RAISE EXCEPTION 'Expected post-0039-concurrency history v1-v5=81 each, v6=7, v7=1 and 413 snapshots; v6 additionally contains 2101 and v7 is 1104.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions
         WHERE account_code='5106' AND definition_version=4
           AND nature='Expense' AND normal_balance='DEBIT'
           AND account_status='UNRESOLVED'
           AND canonical_status='DESIGN_ONLY'
           AND release_scope='UNASSIGNED'
           AND posting_eligibility='BLOCKED'
           AND postable IS FALSE AND direct_posting_allowed IS FALSE
           AND effective_from IS NULL AND effective_to IS NULL
           AND canonical_title_fa IS NULL AND canonical_title_en IS NULL
           AND parent_account_code IS NULL AND canonical_level IS NULL
           AND account_class IS NULL AND subledger_contract IS NULL
           AND tax_mode_constraint IS NULL
           AND dimensions IS NULL AND recognition_rule IS NULL)<>1 THEN
        RAISE EXCEPTION 'Account 5106 must carry the bounded Expense/DEBIT design values through Stage 3 without lifecycle, date or Posting expansion.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definition_sources
         WHERE account_code='5106' AND definition_version=3)<>3
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3
              AND attribute_name='nature' AND source_kind='OWNER_DECISION' AND evidence_status='OWNER_DECISION_REFERENCE'
              AND source_ref='COA-5106-NATURE-OWNER-DECISION-002' AND source_version=1
              AND source_value='"Expense"'::jsonb AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002' AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3
              AND attribute_name='normal_balance' AND source_kind='OWNER_DECISION' AND evidence_status='OWNER_DECISION_REFERENCE'
              AND source_ref='COA-5106-NATURE-OWNER-DECISION-002' AND source_version=1
              AND source_value='"DEBIT"'::jsonb AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002' AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3
              AND attribute_name='account_status' AND source_kind='CONTROLLED_WORKPAPER' AND evidence_status='UNRESOLVED'
              AND source_ref='COA-STATUS-0039-RESERVATION' AND source_version=1
              AND source_value='"UNRESOLVED"'::jsonb AND decision_ref IS NULL AND decision_version IS NULL)<>1 THEN
        RAISE EXCEPTION 'Account 5106 v3 evidence lineage is incomplete or mismatched.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definition_history h
         JOIN accounting.coa_account_definitions d USING(account_code,definition_version)
         WHERE d.account_code='5106' AND d.definition_version=3
           AND h.definition_snapshot=(to_jsonb(d)-ARRAY['dimensions','recognition_rule']::text[]))<>1 THEN
        RAISE EXCEPTION 'Account 5106 v3 immutable history must retain its pre-Stage-3 schema snapshot unchanged.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions v2
        JOIN accounting.coa_account_definitions v3 USING(account_code)
        WHERE v2.account_code='5106' AND v2.definition_version=2 AND v3.definition_version=3
          AND (to_jsonb(v2)-ARRAY['definition_version','created_at_utc','definition_reason','nature','normal_balance','postable','direct_posting_allowed']::text[])
              IS DISTINCT FROM
              (to_jsonb(v3)-ARRAY['definition_version','created_at_utc','definition_reason','nature','normal_balance','postable','direct_posting_allowed']::text[])
    ) THEN
        RAISE EXCEPTION 'Migration 0040 changed an account 5106 attribute beyond nature and normal_balance.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=5)<>74
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=6)<>6
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=7)<>1
       OR EXISTS (
            SELECT 1 FROM accounting.coa_current_account_definitions
             WHERE (account_code IN ('1101','1106','1107','1108','2101','5106') AND definition_version<>6)
                OR (account_code='1104' AND definition_version<>7)
                OR (account_code NOT IN ('1101','1104','1106','1107','1108','2101','5106') AND definition_version<>5)
                OR account_status IS DISTINCT FROM 'ACTIVE'
       ) THEN
        RAISE EXCEPTION 'Current post-0039-concurrency COA must expose v5=74, v6=6 (1101/1106/1107/1108/2101/5106), v7=1 (1104); all 81 accounts ACTIVE.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
           AND decision_version=1 AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_sha256='1e71b55daa338e6d60a6f007b59f6294bcdd7baf8fc55302986db20e53ad9bc9'
           AND source_blob_sha='5cff17a049894687faecc6e8a4ea3866840a93bf'
           AND evidence_locator='§3, first bullet — Nature=Expense and NormalBalance=Debit accepted at design level only')<>1 THEN
        RAISE EXCEPTION 'Owner decision evidence for COA 5106 is missing or does not match the approved source.';
    END IF;

    -- The database must reject an attributed 5106 version without its exact
    -- owner lineage. The nested block rolls back the attempted v7 on rejection.
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
             canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
             subledger_contract,tax_mode_constraint,effective_from,effective_to,
             canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        SELECT account_code,7,canonical_title_fa,canonical_title_en,parent_account_code,
               canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
               subledger_contract,tax_mode_constraint,effective_from,effective_to,
               canonical_status,release_scope,posting_eligibility,
               'Negative proof: missing 5106 design lineage',account_status
          FROM accounting.coa_current_account_definitions WHERE account_code='5106';
        -- Satisfy the independent 0039 lifecycle guard so this negative proof
        -- isolates the 0040 Expense/Debit owner-evidence guard.
        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        VALUES ('5106',7,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
                 'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
                 '0051 lifecycle status preserved by the 0040 negative proof',
                 '"ACTIVE"'::jsonb,'COA-OWNER-ACTIVATE-ALL-81-20261226',1);
        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
        SELECT d.account_code,7,f.feature_name,'BLOCKED',f.canonical_value,
               'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
               '0040 negative proof fixture','Blocked test evidence; this row does not authorize canonical values.'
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
         WHERE d.account_code='5106' AND d.definition_version=7;
        -- Migration 0060 requires exactly 30 Domain field rows on every appended version.
        -- Carry forward prior immutable provenance and advance the exact version value.
        -- The NULL/NULL negative case downgrades Nature/NormalBalance to explicit BLOCKED.
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        SELECT d.account_code,d.definition_version,e.field_name,
               CASE WHEN (e.field_name='Nature' AND d.nature IS NULL)
                          OR (e.field_name='NormalBalance' AND d.normal_balance IS NULL)
                          OR (e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE')
                    THEN 'BLOCKED' ELSE e.field_status END,
               CASE
                   WHEN e.field_name='DefinitionVersion' THEN to_jsonb(d.definition_version::text)
                   WHEN e.field_name='Nature' THEN COALESCE(to_jsonb(d.nature::text),'null'::jsonb)
                   WHEN e.field_name='NormalBalance' THEN
                       CASE WHEN d.normal_balance IS NULL THEN 'null'::jsonb
                            ELSE to_jsonb(initcap(lower(d.normal_balance::text))) END
                   ELSE e.canonical_value
               END,
               e.candidate_value,e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
               e.source_locator,e.decision_ref,e.decision_version,
               CASE WHEN e.field_name='Nature' AND d.nature IS NULL
                    THEN 'Negative proof: 0040 requires immutable, exact Nature evidence.'
                    WHEN e.field_name='NormalBalance' AND d.normal_balance IS NULL
                    THEN 'Negative proof: 0040 requires immutable, exact NormalBalance evidence.'
                    WHEN e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE'
                    THEN 'Migration 0063 projection: unsupported legacy EffectiveTo N/A remains blocked.'
                    ELSE e.rationale END
          FROM accounting.coa_current_account_definitions d
          JOIN accounting.coa_account_canonical_field_evidence e
            ON e.account_code=d.account_code
           AND e.definition_version=d.definition_version-1
         WHERE d.account_code='5106' AND d.definition_version=7;

        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
        v_rejected := v_error LIKE 'COA 5106 design attributes require exact owner evidence%';
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A new 5106 v7 definition without matching 0040 owner lineage was accepted or rejected by an unrelated constraint: %', COALESCE(v_error,'no constraint error');
    END IF;

    -- A future 5106 version cannot bypass the design guard by nulling both attributes.
    v_rejected := false;
    v_error := NULL;
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
             canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
             subledger_contract,tax_mode_constraint,effective_from,effective_to,
             canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        SELECT account_code,7,canonical_title_fa,canonical_title_en,parent_account_code,
               canonical_level,account_class,NULL,NULL,FALSE,FALSE,
               subledger_contract,tax_mode_constraint,effective_from,effective_to,
               canonical_status,release_scope,posting_eligibility,
               'Negative proof: both 5106 design attributes NULL',account_status
          FROM accounting.coa_current_account_definitions WHERE account_code='5106';
        -- Preserve the independent 0039 lifecycle evidence so this test isolates
        -- the 0040 guard against a NULL/NULL design-attribute bypass.
        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        VALUES ('5106',7,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
                 'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
                 '0051 lifecycle status preserved by the 0040 NULL-attribute negative proof',
                 '"ACTIVE"'::jsonb,'COA-OWNER-ACTIVATE-ALL-81-20261226',1);
        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
        SELECT d.account_code,7,f.feature_name,'BLOCKED',f.canonical_value,
               'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
               '0040 NULL-value negative proof fixture','Blocked test evidence; this row does not authorize canonical values.'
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
         WHERE d.account_code='5106' AND d.definition_version=7;
        -- Migration 0060 requires exactly 30 Domain field rows on every appended version.
        -- Carry forward prior immutable provenance and advance the exact version value.
        -- The NULL/NULL negative case downgrades Nature/NormalBalance to explicit BLOCKED.
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        SELECT d.account_code,d.definition_version,e.field_name,
               CASE
                   WHEN (e.field_name='Nature' AND d.nature IS NULL)
                     OR (e.field_name='NormalBalance' AND d.normal_balance IS NULL)
                     OR (e.field_status='NOT_APPLICABLE'
                         AND NOT accounting.coa_domain_na_evidence_is_authoritative_0063(
                             d.account_code,d.definition_version,e.field_name,e.canonical_value,e.source_kind,
                             e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version))
                   THEN 'BLOCKED'
                   ELSE e.field_status
               END,
               CASE
                   WHEN e.field_name='DefinitionVersion' THEN to_jsonb(d.definition_version::text)
                   WHEN e.field_name='Nature' THEN COALESCE(to_jsonb(d.nature::text),'null'::jsonb)
                   WHEN e.field_name='NormalBalance' THEN
                       CASE WHEN d.normal_balance IS NULL THEN 'null'::jsonb
                            ELSE to_jsonb(initcap(lower(d.normal_balance::text))) END
                   ELSE e.canonical_value
               END,
               e.candidate_value,e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
               e.source_locator,e.decision_ref,e.decision_version,
               CASE WHEN e.field_name='Nature' AND d.nature IS NULL
                    THEN 'Negative proof: 0040 requires immutable, exact Nature evidence.'
                    WHEN e.field_name='NormalBalance' AND d.normal_balance IS NULL
                    THEN 'Negative proof: 0040 requires immutable, exact NormalBalance evidence.'
                    WHEN e.field_status='NOT_APPLICABLE'
                     AND NOT accounting.coa_domain_na_evidence_is_authoritative_0063(
                         d.account_code,d.definition_version,e.field_name,e.canonical_value,e.source_kind,
                         e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version)
                    THEN 'Migration 0063 projection: unsupported legacy EffectiveTo N/A remains BLOCKED.'
                    ELSE e.rationale END
          FROM accounting.coa_current_account_definitions d
          JOIN accounting.coa_account_canonical_field_evidence e
            ON e.account_code=d.account_code
           AND e.definition_version=d.definition_version-1
         WHERE d.account_code='5106' AND d.definition_version=7;

        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
        v_rejected := v_error LIKE 'COA 5106 design attributes require exact owner evidence%';
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A future 5106 v7 definition with both nature and normal_balance NULL bypassed the 0040 guard: %', COALESCE(v_error,'no constraint error');
    END IF;

    -- Both definition and source evidence are append-only.
    v_rejected := false;
    BEGIN
        UPDATE accounting.coa_account_definitions SET nature='Income'
         WHERE account_code='5106' AND definition_version=3;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'An immutable COA definition update was accepted.';
    END IF;
END;
$proof$;
ROLLBACK;
