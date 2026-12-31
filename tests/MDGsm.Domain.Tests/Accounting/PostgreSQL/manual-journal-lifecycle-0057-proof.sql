-- Migration 0057 Manual Journal lifecycle: PostgreSQL 18 disposable proof.
-- Default mode rolls every COA/account authorization/Journal fixture back.
-- An explicit psql variable commits one additional concurrency fixture only for the
-- marked disposable CI database. No mainline COA account or production decision changes.

DO $marker$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Manual Journal proof outside a marked disposable database.';
    END IF;
END;
$marker$;

BEGIN;
SET CONSTRAINTS ALL DEFERRED;

DO $proof$
DECLARE
    v_owner uuid;
    v_session uuid;
    v_credential_version bigint;
    v_org uuid;
    v_period uuid;
    v_journal_date date;
    v_period_version bigint;
    v_account_codes varchar(6)[];
    v_account_code varchar(6);
    v_account_id uuid;
    v_old_definition_version integer;
    v_new_definition_version integer;
    v_decision_ref text:='MDGSM-MANUAL-JOURNAL-PG18-PROOF-'||uuidv7()::text;
    v_source_ref text:='tests/disposable/manual-journal-0057-proof.sql';
    v_source_sha char(64):=repeat('a',64);
    v_auth_version integer;
    v_auth_outcome text;
    v_auth_audit_id uuid;
    v_command_id uuid;
    v_journal_id uuid:=uuidv7();
    v_bad_journal_id uuid:=uuidv7();
    v_concurrency_journal_id uuid:=uuidv7();
    v_concurrency_command_id uuid:=uuidv7();
    v_concurrency_idempotency_key char(64):=repeat('e',64);
    v_concurrency_request_sha char(64):=repeat('f',64);
    v_create_command_id uuid:=uuidv7();
    v_update_command_id uuid:=uuidv7();
    v_receipt_id uuid;
    v_outcome text;
    v_version bigint;
    v_replayed_journal uuid;
    v_line_code_1 varchar(6);
    v_line_code_2 varchar(6);
    v_canonical_blocked_code varchar(6);
    v_org_period_count integer;
    v_period_start date;
    v_period_end date;
    v_summary_code varchar(6):='1103';
    v_bad_date date;
    v_line_count integer;
    v_debits numeric;
    v_credits numeric;
    v_json_lines jsonb;
    v_unbalanced_lines jsonb;
    v_original_version bigint;
    v_draft_status text;
    v_draft_version bigint;
    v_draft_finalize_receipts integer;
    v_correction_id uuid:=uuidv7();
    v_reversal_id uuid:=uuidv7();
    v_history_count integer;
BEGIN
    -- Use the real immutable Product Owner binding and its current unrevoked proof session.
    SELECT b.account_id,s.session_id,s.credential_version_at_issue
      INTO v_owner,v_session,v_credential_version
      FROM identity.product_owner_bindings b
      JOIN identity.accounts a ON a.account_id=b.account_id
      JOIN LATERAL (
          SELECT ss.session_id,ss.credential_version_at_issue
            FROM identity.sessions ss
           WHERE ss.account_id=b.account_id
             AND ss.revoked_at_utc IS NULL
             AND ss.lease_expires_at_utc>clock_timestamp()
             AND ss.last_seen_at_utc>clock_timestamp()-interval '15 minutes'
             AND ss.created_at_utc>clock_timestamp()-interval '12 hours'
           ORDER BY ss.created_at_utc DESC
           LIMIT 1
      ) s ON true
     ORDER BY s.session_id
     LIMIT 1;

    IF v_owner IS NULL OR v_session IS NULL OR v_credential_version IS NULL
       OR NOT identity.is_product_owner_account(v_owner) THEN
        RAISE EXCEPTION 'Manual Journal proof requires the real immutable Product Owner and a live session.';
    END IF;

    IF NOT identity.has_live_account_permission(v_owner,v_session,v_credential_version,'finance.read')
       OR NOT identity.has_live_account_permission(v_owner,v_session,v_credential_version,'finance.voucher.create')
       OR NOT identity.has_live_account_permission(v_owner,v_session,v_credential_version,'finance.voucher.post')
       OR NOT identity.has_live_account_permission(v_owner,v_session,v_credential_version,'finance.voucher.reverse') THEN
        RAISE EXCEPTION 'Product Owner proof session does not have the four existing Manual Journal permissions.';
    END IF;

    v_org:=accounting.resolve_actor_organization_id(v_owner);
    SELECT p.period_id,p.starts_on,p.ends_on,p.version
      INTO v_period,v_period_start,v_period_end,v_period_version
      FROM accounting.fiscal_periods p
     WHERE p.organization_id=v_org AND p.status='Open'
     ORDER BY p.starts_on DESC,p.period_id
     LIMIT 1
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual Journal proof requires an Open FiscalPeriod in the Owner Organization.';
    END IF;
    v_journal_date:=v_period_start;

    -- Choose two Journal line accounts and a third disposable account whose
    -- NormalBalance evidence is intentionally BLOCKED for the Migration 0059 negative proof.
    -- All definitions/evidence/authorizations remain inside this marked disposable transaction.
    SELECT ARRAY[
        (SELECT r.account_code
           FROM accounting.coa_account_registry r
           JOIN accounting.coa_current_account_tree t
             ON t.node_kind='ACCOUNT' AND t.account_code=r.account_code AND t.has_children IS FALSE
           JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
          WHERE r.record_kind='ACCOUNT' AND r.account_code LIKE '1%' AND r.account_code<>'110809'
            AND d.account_status='ACTIVE' AND d.subledger_contract IS NULL AND d.tax_mode_constraint IS NULL
          ORDER BY r.account_code LIMIT 1),
        (SELECT r.account_code
           FROM accounting.coa_account_registry r
           JOIN accounting.coa_current_account_tree t
             ON t.node_kind='ACCOUNT' AND t.account_code=r.account_code AND t.has_children IS FALSE
           JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
          WHERE r.record_kind='ACCOUNT' AND r.account_code LIKE '2%' AND r.account_code<>'110809'
            AND d.account_status='ACTIVE' AND d.subledger_contract IS NULL AND d.tax_mode_constraint IS NULL
          ORDER BY r.account_code LIMIT 1),
        (SELECT r.account_code
           FROM accounting.coa_account_registry r
           JOIN accounting.coa_current_account_tree t
             ON t.node_kind='ACCOUNT' AND t.account_code=r.account_code AND t.has_children IS FALSE
           JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
          WHERE r.record_kind='ACCOUNT' AND r.account_code LIKE '1%' AND r.account_code<>'110809'
            AND d.account_status='ACTIVE' AND d.subledger_contract IS NULL AND d.tax_mode_constraint IS NULL
          ORDER BY r.account_code OFFSET 1 LIMIT 1)
    ] INTO v_account_codes;
    IF cardinality(v_account_codes) IS DISTINCT FROM 3
       OR v_account_codes[1] IS NULL OR v_account_codes[2] IS NULL
       OR v_account_codes[3] IS NULL
       OR v_account_codes[1]=v_account_codes[3] THEN
        RAISE EXCEPTION 'Manual Journal proof requires two Journal leaf accounts and one distinct active disposable Canonical-negative leaf account.';
    END IF;
    v_line_code_1:=v_account_codes[1];
    v_line_code_2:=v_account_codes[2];
    v_canonical_blocked_code:=v_account_codes[3];

    INSERT INTO accounting.coa_decision_evidence
        (decision_ref,decision_version,evidence_status,source_ref,source_sha256,
         source_blob_sha,evidence_locator)
    VALUES(v_decision_ref,1,'OWNER_DECISION_RECORDED',v_source_ref,v_source_sha,
           NULL,'Disposable proof only; transaction is rolled back.');

    -- Create a disposable exact-current CONTROL_ONLY version and all 12 Stage 3 feature
    -- evidence rows for each test account. Posting eligibility remains BLOCKED.
    FOREACH v_account_code IN ARRAY v_account_codes LOOP
        SELECT max(definition_version) INTO v_old_definition_version
          FROM accounting.coa_account_definitions WHERE account_code=v_account_code;
        v_new_definition_version:=v_old_definition_version+1;

        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
             canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
             subledger_contract,tax_mode_constraint,effective_from,effective_to,
             canonical_status,release_scope,posting_eligibility,definition_reason,account_status,
             dimensions,recognition_rule)
        SELECT d.account_code,v_new_definition_version,
               'حساب آزمایشی سند دستی','Manual Journal disposable test account',
               d.parent_account_code,d.canonical_level,
               CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END,
               CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END,
               CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'DEBIT' ELSE 'CREDIT' END,
               FALSE,FALSE,NULL,NULL,v_journal_date,NULL,
               'CONTROL_ONLY','R1','BLOCKED',
               'Disposable PostgreSQL 18 proof only; rolled back.',
               'ACTIVE',NULL,NULL
          FROM accounting.coa_current_account_definitions d
         WHERE d.account_code=v_account_code;

        -- The source rows must precede VERIFIED canonical feature evidence.
        INSERT INTO accounting.coa_account_definition_sources
            (account_code,definition_version,attribute_name,source_kind,evidence_status,
             source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
        VALUES
            (v_account_code,v_new_definition_version,'account_class','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'nature','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'normal_balance','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'DEBIT' ELSE 'CREDIT' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'effective_from','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(v_journal_date),v_decision_ref,1),
             (v_account_code,v_new_definition_version,'effective_to','OWNER_DECISION','OWNER_DECISION_REFERENCE',
              v_decision_ref,1,'Manual Journal disposable proof / field=EffectiveTo','null'::jsonb,v_decision_ref,1),
             (v_account_code,v_new_definition_version,'change_request_reference','OWNER_DECISION','OWNER_DECISION_REFERENCE',
              v_decision_ref,1,'Manual Journal disposable proof / field=ChangeRequestReference','null'::jsonb,v_decision_ref,1),
             (v_account_code,v_new_definition_version,'tax_mode_constraint','OWNER_DECISION','OWNER_DECISION_REFERENCE',
              v_decision_ref,1,'Manual Journal disposable proof / field=TaxModeConstraint','null'::jsonb,v_decision_ref,1),
             (v_account_code,v_new_definition_version,'recognition_rule','OWNER_DECISION','OWNER_DECISION_REFERENCE',
              v_decision_ref,1,'Manual Journal disposable proof / field=RecognitionRule','null'::jsonb,v_decision_ref,1),
            (v_account_code,v_new_definition_version,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb('ACTIVE'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'postable','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(FALSE),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'direct_posting_allowed','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(FALSE),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'tax_mode','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=TaxMode',to_jsonb('0'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'tax_treatment','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=TaxTreatment',to_jsonb('TAX_MODE_0_NO_TAX_LINE'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'recognition_gate','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=RecognitionGate',to_jsonb('MANUAL_JOURNAL_OWNER_AUTHORIZED'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'aging_policy','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=AgingPolicy',to_jsonb('DISPOSABLE_TEST_ONLY_NO_AGING'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'statement_mapping','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=StatementMapping',to_jsonb('LOCAL_MANUAL_JOURNAL_NO_EXTERNAL_STATEMENT'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'decision_reference','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=DecisionReference',to_jsonb(v_decision_ref::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'audit_reference','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof / field=AuditReference',to_jsonb(v_decision_ref::text),v_decision_ref,1);

        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            (v_account_code,v_new_definition_version,'AccountClass','VERIFIED',
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'Nature','VERIFIED',
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'Asset' ELSE 'Liability' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'NormalBalance',
             CASE WHEN v_account_code=v_canonical_blocked_code THEN 'BLOCKED' ELSE 'VERIFIED' END,
             to_jsonb(CASE WHEN v_account_code IN (v_line_code_1,v_canonical_blocked_code) THEN 'DEBIT' ELSE 'CREDIT' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,
             CASE WHEN v_account_code=v_canonical_blocked_code
                  THEN 'Deliberately BLOCKED NormalBalance evidence for the Migration 0059 negative test.'
                  ELSE NULL END),
            (v_account_code,v_new_definition_version,'EffectiveFrom','VERIFIED',to_jsonb(v_journal_date),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'EffectiveTo','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,'No effective end date in this disposable fixture.'),
            (v_account_code,v_new_definition_version,'LifecycleStatus','VERIFIED',to_jsonb('ACTIVE'::text),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'Postable','VERIFIED',to_jsonb(FALSE),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'DirectPostingAllowed','VERIFIED',to_jsonb(FALSE),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'SubledgerContract','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,'No subledger contract in this disposable fixture.'),
            (v_account_code,v_new_definition_version,'Dimensions','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,'No required dimensions in this disposable fixture.'),
            (v_account_code,v_new_definition_version,'TaxModeConstraint','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,'No tax mode in this disposable fixture.'),
            (v_account_code,v_new_definition_version,'RecognitionRule','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,'No recognition rule in this disposable fixture.');
         -- Canonical Manual authorization is intentionally independent from the
         -- immutable channel disposition. Carry both channel BLOCKED records to
         -- the new exact definition version; the Owner ALLOW is stored separately.
         INSERT INTO accounting.coa_account_channel_dispositions
             (account_code,definition_version,channel,disposition,blocker_code,
              rationale,evidence_ref,evidence_locator)
         SELECT v_account_code,v_new_definition_version,c.channel,c.disposition,c.blocker_code,
                c.rationale,c.evidence_ref,c.evidence_locator
           FROM accounting.coa_account_channel_dispositions c
          WHERE c.account_code=v_account_code
            AND c.definition_version=v_old_definition_version
            AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
          ORDER BY c.channel;

         IF (SELECT count(*) FROM accounting.coa_account_channel_dispositions
              WHERE account_code=v_account_code
                AND definition_version=v_new_definition_version
                AND channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
                AND disposition='BLOCKED')<>2 THEN
             RAISE EXCEPTION 'Manual Journal disposable version must retain both immutable BLOCKED COA channel dispositions for account %.',v_account_code;
         END IF;
    END LOOP;

    -- Migration 0060: production accounts still fail the complete Domain gate when
    -- any required canonical field remains unresolved or blocked.
    BEGIN
        PERFORM accounting.manual_journal_assert_domain_canonical_fields(
            '1101',
            (SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
        );
        RAISE EXCEPTION 'Migration 0060 accepted an incomplete current production Domain Canonical field set.';
    EXCEPTION WHEN check_violation THEN
        IF position('complete Domain Canonical evidence' IN SQLERRM)=0 THEN
            RAISE;
        END IF;
    END;

    -- Disposable Owner-approved synthetic definition: persist the complete 30-field
    -- Domain contract for all three fixtures. The third account remains deliberately
    -- blocked only in the legacy 12-feature projection to prove 0059 is independent.
    WITH base AS (
        SELECT r.account_code,r.account_id,r.source_ref AS registry_source_ref,
               d.definition_version,d.account_class,d.nature,
               d.normal_balance,d.postable,d.direct_posting_allowed,d.account_status,
               d.effective_from,d.effective_to,d.tax_mode_constraint,d.recognition_rule,
               t.title_fa,t.title_en,h.hierarchy_version,h.canonical_level,
               h.parent_node_kind,h.parent_node_code,h.parent_group_code,h.parent_account_code,
               p.account_id AS parent_account_id,
               hs.source_ref AS hierarchy_source_ref,hs.source_version AS hierarchy_source_version,
               hs.source_locator AS hierarchy_source_locator,
               sl.contract_status,sl.contract_version,sl.subledger_type,sl.reconciliation_method,sl.required_dimensions,
               sl.source_ref AS subledger_source_ref,sl.source_version AS subledger_source_version,
               sl.decision_ref AS subledger_decision_ref,sl.decision_version AS subledger_decision_version
          FROM accounting.coa_account_registry r
          JOIN accounting.coa_current_account_definitions d USING(account_code)
          JOIN accounting.coa_current_account_titles t USING(account_code)
          JOIN accounting.coa_current_account_hierarchy_nodes h USING(account_code)
          JOIN accounting.coa_account_hierarchy_sources hs
            ON hs.hierarchy_version=h.hierarchy_version
           AND hs.account_code=h.account_code
           AND hs.attribute_name='parent_node_code'
          LEFT JOIN accounting.coa_account_registry p
            ON p.account_code=h.parent_account_code AND p.record_kind='ACCOUNT'
          JOIN accounting.coa_current_subledger_contracts sl ON sl.account_code=r.account_code
         WHERE r.record_kind='ACCOUNT' AND r.account_code=ANY(v_account_codes)
    ),
    field_rows AS (
        SELECT b.*,
               f.field_name,f.field_status,f.canonical_value,f.rationale
          FROM base b
          CROSS JOIN LATERAL (
              SELECT *
              FROM (VALUES
                 ('AccountId'::text,'VERIFIED'::text,to_jsonb(b.account_id::text),NULL::text),
                 ('AccountCode','VERIFIED',to_jsonb(b.account_code::text),NULL),
                 ('TitleFa','VERIFIED',to_jsonb(b.title_fa::text),NULL),
                 ('TitleEn','VERIFIED',to_jsonb(b.title_en::text),NULL),
                 ('ParentAccountId',
                    CASE WHEN b.parent_account_id IS NULL THEN 'NOT_APPLICABLE' ELSE 'VERIFIED' END,
                    COALESCE(to_jsonb(b.parent_account_id::text),'null'::jsonb),
                    CASE WHEN b.parent_account_id IS NULL THEN 'The disposable level-2 test account is a child of a Group node, not an AccountId.' ELSE NULL END),
                 ('Level','VERIFIED',to_jsonb(b.canonical_level::text),NULL),
                 ('AccountClass','VERIFIED',to_jsonb(b.account_class::text),NULL),
                 ('Nature','VERIFIED',to_jsonb(b.nature::text),NULL),
                 ('NormalBalance','VERIFIED',to_jsonb(initcap(lower(b.normal_balance::text))),NULL),
                 ('Postable','VERIFIED',to_jsonb(b.postable::text),NULL),
                 ('DirectPostingAllowed','VERIFIED',to_jsonb(b.direct_posting_allowed::text),NULL),
                 ('Status','VERIFIED',to_jsonb(initcap(lower(b.account_status::text))),NULL),
                 ('EffectiveFrom','VERIFIED',to_jsonb(b.effective_from::text),NULL),
                 ('EffectiveTo','NOT_APPLICABLE','null'::jsonb,'No expiry date in the disposable Manual Journal proof.'),
                 ('SubledgerType','VERIFIED',to_jsonb(b.subledger_type::text),NULL),
                 ('FinancialEventEligibility','VERIFIED',
                    to_jsonb('ALLOW[]|FORBID[' || COALESCE((
                        SELECT string_agg(x.event_code,chr(31) ORDER BY x.event_code)
                          FROM accounting.coa_event_account_dispositions x
                         WHERE x.account_code=b.account_code AND x.disposition='FORBIDDEN'
                    ),'') || ']'),NULL),
                 ('TaxMode','VERIFIED',to_jsonb('0'::text),NULL),
                 ('TaxTreatment','VERIFIED',to_jsonb('TAX_MODE_0_NO_TAX_LINE'::text),NULL),
                 ('RecognitionGate','VERIFIED',to_jsonb('MANUAL_JOURNAL_OWNER_AUTHORIZED'::text),NULL),
                 ('ReconciliationPolicy','VERIFIED',to_jsonb(b.reconciliation_method::text),NULL),
                 ('AgingPolicy','VERIFIED',to_jsonb('DISPOSABLE_TEST_ONLY_NO_AGING'::text),NULL),
                 ('StatementMapping','VERIFIED',to_jsonb('LOCAL_MANUAL_JOURNAL_NO_EXTERNAL_STATEMENT'::text),NULL),
                 ('SourceReference','VERIFIED',to_jsonb(b.registry_source_ref::text),NULL),
                 ('DecisionReference','VERIFIED',to_jsonb(v_decision_ref::text),NULL),
                 ('ChangeRequestReference','NOT_APPLICABLE','null'::jsonb,'No change request is required for a rolled-back disposable fixture.'),
                 ('DefinitionVersion','VERIFIED',to_jsonb(b.definition_version::text),NULL),
                 ('AuditReference','VERIFIED',to_jsonb(v_decision_ref::text),NULL),
                 ('TaxModeConstraint','NOT_APPLICABLE','null'::jsonb,'No account-level tax-mode override in this disposable definition.'),
                 ('RecognitionRule','NOT_APPLICABLE','null'::jsonb,'No automated recognition rule is used by this Manual Journal fixture.'),
                 ('Dimensions',
                    CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0 THEN 'NOT_APPLICABLE' ELSE 'VERIFIED' END,
                    CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0 THEN 'null'::jsonb
                         ELSE to_jsonb((SELECT string_agg(x.dimension,chr(31) ORDER BY x.dimension)
                                          FROM unnest(b.required_dimensions) x(dimension))) END,
                    CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0
                         THEN 'No required subledger dimensions are defined by the exact contract.'
                         ELSE NULL END)
              ) v(field_name,field_status,canonical_value,rationale)
          ) f
    )
    INSERT INTO accounting.coa_account_canonical_field_evidence
        (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
         source_kind,source_evidence_status,source_ref,source_version,source_locator,
         decision_ref,decision_version,rationale)
    SELECT account_code,definition_version,field_name,field_status,canonical_value,NULL,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN 'ARCHITECTURE'
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN 'SUBLEDGER_CONTRACT'
             ELSE 'OWNER_DECISION'
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN 'VERIFIED_SOURCE_FACT'
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN 'VERIFIED_SOURCE_FACT'
             ELSE 'OWNER_DECISION_REFERENCE'
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN hierarchy_source_ref
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN subledger_source_ref
             ELSE v_decision_ref
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN hierarchy_source_version
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN subledger_source_version
             ELSE 1::smallint
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN hierarchy_source_locator
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE'
               THEN 'Migration 0046 immutable subledger contract ' || account_code || '/v' || contract_version::text
             ELSE 'Manual Journal disposable proof / field=' || field_name
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN NULL
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN subledger_decision_ref
             ELSE v_decision_ref
           END,
           CASE
             WHEN field_name='ParentAccountId' AND parent_account_id IS NULL THEN NULL::smallint
             WHEN field_name='Dimensions' AND field_status='NOT_APPLICABLE' THEN subledger_decision_version
             ELSE 1::smallint
           END,
           rationale
      FROM field_rows
     ORDER BY account_code,field_name;

    -- A missing manual authorization is BLOCKED even with ACTIVE + leaf + resolved
    -- disposable definitions. First create an empty Draft and try a real line update.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,v_create_command_id,v_journal_id,
        repeat('1',64),repeat('2',64),v_org,v_period,v_journal_date,
        'MANUAL_JOURNAL',NULL,'MJ-PROOF-'||left(v_journal_id::text,8),
        'Disposable proof without account authorization','Create Draft before account ALLOW');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_replayed_journal IS DISTINCT FROM v_journal_id OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal Draft creation returned unexpected outcome: % / % / %.',v_outcome,v_replayed_journal,v_version;
    END IF;

    -- Exact create replay must return the same canonical Journal/receipt.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,v_create_command_id,v_journal_id,
        repeat('1',64),repeat('2',64),v_org,v_period,v_journal_date,
        'MANUAL_JOURNAL',NULL,'MJ-PROOF-'||left(v_journal_id::text,8),
        'Disposable proof without account authorization','Create Draft before account ALLOW');
    IF v_outcome IS DISTINCT FROM 'REPLAYED' OR v_replayed_journal IS DISTINCT FROM v_journal_id OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal create replay did not return the exact committed receipt.';
    END IF;

    -- The exact Open FiscalPeriod must not close while a Manual Journal Draft exists.
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_owner,v_session,v_credential_version,uuidv7(),v_period,v_period_version,
            repeat('a',64),'An open Manual Journal Draft must block FiscalPeriod close',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'FiscalPeriod closed while a Manual Journal Draft remained open.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    v_json_lines:=jsonb_build_array(
        jsonb_build_object('accountCode',v_line_code_1,'debitIrr',1000,'creditIrr',0),
        jsonb_build_object('accountCode',v_line_code_2,'debitIrr',0,'creditIrr',1000));
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('3',64),repeat('4',64),
            v_journal_id,1,v_journal_date,'MJ-PROOF-UNAUTHORIZED','', 
            'Must be blocked without account ALLOW',v_json_lines);
        RAISE EXCEPTION 'Manual Journal accepted an account without a manual authorization.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Migration 0059 negative proof 1: a recorded Owner decision without the exact
    -- account-decision link must not create Manual ALLOW (nor retain its AuditIntent/Outbox).
    BEGIN
        PERFORM * FROM accounting.record_manual_account_authorization(
            v_owner,v_session,v_credential_version,uuidv7(),
            repeat('9',64),repeat('0',64),
            v_line_code_1::text,
            (SELECT d.definition_version FROM accounting.coa_current_account_definitions d
              WHERE d.account_code=v_line_code_1),
            'ALLOW'::text,v_journal_date,NULL::date,
            v_decision_ref::text,1::smallint,
            'Migration 0059 missing account-decision link negative proof.');
        RAISE EXCEPTION 'Migration 0059 accepted Manual ALLOW without an exact account-decision link.';
    EXCEPTION WHEN check_violation THEN
        IF position('account-decision link' IN lower(SQLERRM))=0 THEN
            RAISE;
        END IF;
    END;

    -- Link all three disposable identities to the exact synthetic Owner decision.
    INSERT INTO accounting.coa_account_decision_links
        (account_code,decision_ref,decision_version,link_basis)
    VALUES
        (v_line_code_1,v_decision_ref,1,'Disposable Migration 0059 exact account-decision link proof; rolled back.'),
        (v_line_code_2,v_decision_ref,1,'Disposable Migration 0059 exact account-decision link proof; rolled back.'),
        (v_canonical_blocked_code,v_decision_ref,1,'Disposable Migration 0059 exact account-decision link proof; rolled back.');

    -- Migration 0059 negative proof 2: the exact link exists, but NormalBalance
    -- Canonical evidence is BLOCKED; the Owner ALLOW command must still fail closed.
    BEGIN
        PERFORM * FROM accounting.record_manual_account_authorization(
            v_owner,v_session,v_credential_version,uuidv7(),
            repeat('d',64),repeat('e',64),
            v_canonical_blocked_code::text,
            (SELECT d.definition_version FROM accounting.coa_current_account_definitions d
              WHERE d.account_code=v_canonical_blocked_code),
            'ALLOW'::text,v_journal_date,NULL::date,
            v_decision_ref::text,1::smallint,
            'Migration 0059 incomplete Canonical evidence negative proof.');
        RAISE EXCEPTION 'Migration 0059 accepted Manual ALLOW with BLOCKED NormalBalance Canonical evidence.';
    EXCEPTION WHEN check_violation THEN
        IF position('Canonical feature evidence' IN SQLERRM)=0 THEN
            RAISE;
        END IF;
    END;

    -- Owner-only, evidence-backed, exact-definition ALLOW, through the command boundary.
    FOR v_org_period_count IN 1..2 LOOP
        v_account_code:=v_account_codes[v_org_period_count];
        SELECT r.account_id,d.definition_version INTO v_account_id,v_new_definition_version
          FROM accounting.coa_account_registry r
          JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
         WHERE r.account_code=v_account_code;

        SELECT outcome,authorization_version,audit_intent_id
          INTO v_auth_outcome,v_auth_version,v_auth_audit_id
          FROM accounting.record_manual_account_authorization(
            v_owner,v_session,v_credential_version,uuidv7(),
            CASE WHEN v_org_period_count=1 THEN repeat('5',64) ELSE repeat('6',64) END,
            CASE WHEN v_org_period_count=1 THEN repeat('7',64) ELSE repeat('8',64) END,
            v_account_code::text,v_new_definition_version,'ALLOW'::text,v_journal_date,NULL::date,
            v_decision_ref::text,1::smallint,'Disposable PostgreSQL proof; the whole transaction is rolled back.'::text);
        IF v_auth_outcome IS DISTINCT FROM 'RECORDED' OR v_auth_version<>1 OR v_auth_audit_id IS NULL THEN
            RAISE EXCEPTION 'Owner manual account ALLOW did not create its expected command receipt.';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM pg_locks
             WHERE locktype='advisory'
               AND pid=pg_backend_pid()
               AND granted
               AND classid::bigint=(hashtext(v_account_code)::bigint & 4294967295)
               AND objid::bigint=370037
               AND objsubid=2
        ) THEN
            RAISE EXCEPTION 'Migration 0059 Manual ALLOW did not hold the exact Migration 0037 COA definition-append lock.';
        END IF;
    END LOOP;

    -- Exact account-command replay returns the same appended decision and Outbox id.
    SELECT outcome,authorization_version,audit_intent_id
      INTO v_auth_outcome,v_auth_version,v_auth_audit_id
      FROM accounting.record_manual_account_authorization(
        v_owner,v_session,v_credential_version,
        (SELECT a.command_id FROM accounting.manual_account_authorizations a WHERE a.account_code=v_line_code_1),
        repeat('5',64),repeat('7',64),v_line_code_1::text,
        (SELECT a.account_definition_version FROM accounting.manual_account_authorizations a WHERE a.account_code=v_line_code_1),
        'ALLOW'::text,v_journal_date,NULL::date,v_decision_ref::text,1::smallint,
        'Disposable PostgreSQL proof; the whole transaction is rolled back.'::text);
    IF v_auth_outcome IS DISTINCT FROM 'REPLAYED' OR v_auth_version<>1 THEN
        RAISE EXCEPTION 'Manual account authorization exact replay did not return REPLAYED.';
    END IF;

    -- A line using the prohibited identifier is rejected by the database boundary.
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('9',64),repeat('a',64),
            v_journal_id,1,v_journal_date,'MJ-PROOF-INVALID','',
            'Prohibited 110809 must fail',
            jsonb_build_array(jsonb_build_object('accountCode','110809','debitIrr',1,'creditIrr',0),
                              jsonb_build_object('accountCode',v_line_code_2,'debitIrr',0,'creditIrr',1)));
        RAISE EXCEPTION 'Manual Journal accepted prohibited account 110809.';
    EXCEPTION WHEN check_violation OR invalid_parameter_value THEN
        NULL;
    END;

    -- Save the valid balanced Draft (version 1 -> 2) through the command boundary.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.update_manual_journal_draft(
        v_owner,v_session,v_credential_version,v_update_command_id,repeat('b',64),repeat('c',64),
        v_journal_id,1,v_journal_date,'MJ-PROOF-BALANCED','',
        'Save balanced disposable manual Journal',v_json_lines);
    IF v_outcome IS DISTINCT FROM 'UPDATED' OR v_version<>2 THEN
        RAISE EXCEPTION 'Manual Journal Draft update returned unexpected outcome: % / %.',v_outcome,v_version;
    END IF;

    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.update_manual_journal_draft(
        v_owner,v_session,v_credential_version,v_update_command_id,repeat('b',64),repeat('c',64),
        v_journal_id,1,v_journal_date,'MJ-PROOF-BALANCED','',
        'Save balanced disposable manual Journal',v_json_lines);
    IF v_outcome IS DISTINCT FROM 'REPLAYED' OR v_replayed_journal IS DISTINCT FROM v_journal_id OR v_version<>2 THEN
        RAISE EXCEPTION 'Manual Journal Draft update replay did not return the exact committed receipt.';
    END IF;

    -- A stale expected version cannot overwrite the successful edit.
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('d',64),repeat('e',64),
            v_journal_id,1,v_journal_date,'MJ-PROOF-STALE','',
            'Stale version must be rejected',v_json_lines);
        RAISE EXCEPTION 'Manual Journal accepted stale expected version 1 after version 2.';
    EXCEPTION WHEN serialization_failure THEN
        NULL;
    END;

    -- Finalize is atomic, balanced, idempotent and bound to the exact open period.
    v_command_id:=uuidv7();
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,v_command_id,repeat('f',64),repeat('1',64),
        v_journal_id,2,'Finalize balanced disposable manual Journal');
    IF v_outcome IS DISTINCT FROM 'FINALIZED' OR v_version<>3 THEN
        RAISE EXCEPTION 'Manual Journal finalization returned unexpected outcome: % / %.',v_outcome,v_version;
    END IF;
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,v_command_id,repeat('f',64),repeat('1',64),
        v_journal_id,2,'Finalize balanced disposable manual Journal');
    IF v_outcome IS DISTINCT FROM 'REPLAYED' OR v_replayed_journal IS DISTINCT FROM v_journal_id OR v_version<>3 THEN
        RAISE EXCEPTION 'Manual Journal finalize replay did not return the exact committed receipt.';
    END IF;

    -- A command identity cannot be replayed with a changed request digest.
    BEGIN
        PERFORM * FROM accounting.finalize_manual_journal(
            v_owner,v_session,v_credential_version,v_command_id,repeat('f',64),repeat('2',64),
            v_journal_id,2,'Changed payload must conflict');
        RAISE EXCEPTION 'Manual Journal command accepted a changed payload with the same command identity.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- A Draft may be temporarily unbalanced, but its finalization is rejected atomically.
    v_unbalanced_lines:=jsonb_build_array(
        jsonb_build_object('accountCode',v_line_code_1,'debitIrr',1000,'creditIrr',0),
        jsonb_build_object('accountCode',v_line_code_2,'debitIrr',0,'creditIrr',900));
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),v_bad_journal_id,
        repeat('2',64),repeat('3',64),v_org,v_period,v_journal_date,
        'MANUAL_JOURNAL',NULL,'MJ-UNBALANCED-'||left(v_bad_journal_id::text,8),
        'Disposable unbalanced test','Unbalanced draft must never finalize');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_version<>1 THEN
        RAISE EXCEPTION 'Unbalanced test Draft creation failed.';
    END IF;
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.update_manual_journal_draft(
        v_owner,v_session,v_credential_version,uuidv7(),repeat('4',64),repeat('5',64),
        v_bad_journal_id,1,v_journal_date,'MJ-UNBALANCED-'||left(v_bad_journal_id::text,8),
        'Debits exceed credits','Save intentionally unbalanced Draft',v_unbalanced_lines);
    IF v_outcome IS DISTINCT FROM 'UPDATED' OR v_version<>2 THEN
        RAISE EXCEPTION 'Unbalanced test Draft update should be allowed before finalization.';
    END IF;
    BEGIN
        PERFORM outcome FROM accounting.finalize_manual_journal(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('6',64),repeat('7',64),
            v_bad_journal_id,2,'Unbalanced Journal must fail finalization');
        RAISE EXCEPTION 'Manual Journal finalized an unbalanced Debit/Credit total.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    SELECT status,version INTO v_draft_status,v_draft_version
      FROM accounting.journals WHERE journal_id=v_bad_journal_id;
    SELECT count(*) INTO v_draft_finalize_receipts
      FROM accounting.manual_journal_command_receipts
     WHERE journal_id=v_bad_journal_id AND operation='FINALIZE';
    IF v_draft_status<>'DRAFT' OR v_draft_version<>2 OR v_draft_finalize_receipts<>0 THEN
        RAISE EXCEPTION 'Rejected unbalanced finalization left a partial status/version/receipt mutation.';
    END IF;

    -- Correction is a new canonical Journal with immutable lineage, never an update
    -- to the finalized source Journal.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),v_correction_id,
        repeat('3',64),repeat('4',64),v_org,v_period,v_journal_date,
        'CORRECTION',v_journal_id,'MJ-CORR-'||left(v_correction_id::text,8),
        'Disposable correction','Create a new correction linked to source');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal correction creation failed.';
    END IF;
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.update_manual_journal_draft(
        v_owner,v_session,v_credential_version,uuidv7(),
        replace(v_journal_id::text,'-','')||replace(v_correction_id::text,'-',''),
        replace(v_correction_id::text,'-','')||replace(v_journal_id::text,'-',''),
        v_correction_id,1,v_journal_date,'MJ-CORR-'||left(v_correction_id::text,8),
        'Corrected mapping','Save corrected balanced disposable lines',v_json_lines);
    IF v_outcome IS DISTINCT FROM 'UPDATED' OR v_version<>2 THEN
        RAISE EXCEPTION 'Manual Journal correction Draft update failed.';
    END IF;
    SELECT outcome INTO v_outcome FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),repeat('6',64),repeat('7',64),
        v_correction_id,2,'Finalize disposable correction');
    IF v_outcome IS DISTINCT FROM 'FINALIZED' THEN
        RAISE EXCEPTION 'Manual Journal correction finalization failed.';
    END IF;

    -- Reversal is generated from the finalized source lines, exactly inverted, and
    -- can be finalized without a new account ALLOW decision.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),v_reversal_id,
        repeat('8',64),repeat('9',64),v_org,v_period,v_journal_date,
        'REVERSAL',v_journal_id,'MJ-REV-'||left(v_reversal_id::text,8),
        'Disposable reversal','Reverse the exact original journal');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal reversal creation failed.';
    END IF;
    SELECT outcome INTO v_outcome FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),repeat('0',64),repeat('a',64),
        v_reversal_id,1,'Finalize exact disposable reversal');
    IF v_outcome IS DISTINCT FROM 'FINALIZED' THEN
        RAISE EXCEPTION 'Manual Journal reversal finalization failed.';
    END IF;

    -- Exactly one reversal per finalized source is enforced by the canonical unique index.
    BEGIN
        PERFORM * FROM accounting.create_manual_journal(
            v_owner,v_session,v_credential_version,uuidv7(),uuidv7(),
            repeat('d',64),repeat('e',64),v_org,v_period,v_journal_date,
            'REVERSAL',v_journal_id,'MJ-REV-DUPLICATE-'||left(uuidv7()::text,8),
            'Duplicate reversal','Must be rejected by one-reversal constraint');
        RAISE EXCEPTION 'Manual Journal accepted a second reversal for the same source.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- Finalized header, JournalLine and append-only history cannot be directly altered.
    BEGIN
        UPDATE accounting.journals SET manual_memo='tampered' WHERE journal_id=v_journal_id;
        RAISE EXCEPTION 'Finalized Manual Journal header update unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        UPDATE accounting.journal_lines SET debit_irr=debit_irr+1
         WHERE journal_id=v_journal_id AND debit_irr>0;
        RAISE EXCEPTION 'Finalized Manual Journal line update unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        DELETE FROM accounting.manual_journal_history WHERE journal_id=v_journal_id;
        RAISE EXCEPTION 'Manual Journal history DELETE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        TRUNCATE accounting.manual_journal_command_receipts;
        RAISE EXCEPTION 'Manual Journal receipts TRUNCATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    -- The API-facing read projections return the canonical Journal, receipts and
    -- current exact-version ALLOW account list without exposing table DML.
    IF accounting.get_manual_journal(v_owner,v_session,v_credential_version,v_journal_id) IS NULL THEN
        RAISE EXCEPTION 'Manual Journal read projection did not return the finalized Journal.';
    END IF;
    IF (SELECT count(*) FROM accounting.list_manual_journal_accounts(
          v_owner,v_session,v_credential_version,v_journal_date))<>2 THEN
        RAISE EXCEPTION 'Manual Journal authorized-account projection did not return the two explicit disposable ALLOW accounts.';
    END IF;
    IF (SELECT count(*) FROM accounting.manual_journal_history WHERE journal_id=v_journal_id)<>3
       OR (SELECT count(*) FROM accounting.manual_journal_command_receipts WHERE journal_id=v_journal_id)<>3
       OR (SELECT count(*) FROM accounting.audit_outbox_events
            WHERE aggregate_id=v_journal_id
              AND event_type IN ('ManualJournalCreated','ManualJournalDraftUpdated','ManualJournalFinalized'))<>3 THEN
        RAISE EXCEPTION 'Manual Journal receipt/history/AuditIntent linkage is incomplete.';
    END IF;

    SELECT count(*) INTO v_line_count FROM accounting.journal_lines WHERE journal_id=v_reversal_id;
    SELECT count(*) INTO v_history_count FROM accounting.manual_journal_history WHERE journal_id=v_reversal_id;
    IF v_line_count<>2 OR v_history_count<>2 THEN
        RAISE EXCEPTION 'Manual reversal must preserve two exactly inverted source lines and two history events.';
    END IF;

    -- Every historical Manual disposition remains BLOCKED, including superseded
    -- immutable versions. Separately require exactly one current-version BLOCKED row
    -- for each of the 81 usable accounts; historic rows are never collapsed.
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition<>'BLOCKED'
    ) OR (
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
    )<>81 OR EXISTS (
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
        RAISE EXCEPTION 'Manual Journal proof changed historical BLOCKED dispositions or the exact 81 current-version Manual Journal BLOCKED rows.';
    END IF;
    IF (SELECT count(*) FROM accounting.journals WHERE posting_origin='MANUAL_JOURNAL')<>4
       OR (SELECT count(*) FROM accounting.journals WHERE journal_id=v_bad_journal_id AND status='DRAFT')<>1 THEN
        RAISE EXCEPTION 'Disposable proof did not preserve the source, correction, reversal and rejected-unbalanced Draft Journals.';
    END IF;

    IF (SELECT count(*) FROM accounting.journals c
         WHERE c.journal_id=v_correction_id AND c.manual_parent_journal_id=v_journal_id
           AND c.journal_kind='CORRECTION' AND c.status='FINALIZED')<>1
       OR (SELECT count(*) FROM accounting.journals r
            WHERE r.journal_id=v_reversal_id AND r.manual_parent_journal_id=v_journal_id
              AND r.journal_kind='REVERSAL' AND r.status='FINALIZED')<>1 THEN
        RAISE EXCEPTION 'Correction or reversal did not retain exact finalized source lineage.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.journal_lines reversal
        LEFT JOIN accounting.journal_lines source
          ON source.journal_id=v_journal_id
         AND source.line_number=reversal.line_number
         AND source.account_code=reversal.account_code
         AND source.account_id=reversal.account_id
         AND source.account_definition_version=reversal.account_definition_version
         AND source.account_definition_snapshot=reversal.account_definition_snapshot
         AND source.debit_irr=reversal.credit_irr
         AND source.credit_irr=reversal.debit_irr
         AND source.dimensions IS NOT DISTINCT FROM reversal.dimensions
         WHERE reversal.journal_id=v_reversal_id AND source.journal_line_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Reversal lines are not the exact debit/credit inverse of the source Journal.';
    END IF;

    -- Optional committed branch used only by the disposable CI shell runner:
    -- persist one balanced Draft so two independent sessions can race the real Finalize function.
    IF current_setting('mdgsm.manual_journal_concurrency_setup',true)='on' THEN
        v_concurrency_journal_id:=uuidv7();
        PERFORM * FROM accounting.create_manual_journal(
            v_owner,v_session,v_credential_version,uuidv7(),v_concurrency_journal_id,
            repeat(md5('manual-journal-0057-concurrency-create-idempotency'),2),
            repeat(md5('manual-journal-0057-concurrency-create-request'),2),v_org,v_period,v_journal_date,
            'MANUAL_JOURNAL',NULL,'MJ-CONCURRENT-'||left(v_concurrency_journal_id::text,8),
            'Concurrency proof Draft','Create the isolated concurrent-finalize Draft');
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),
            repeat(md5('manual-journal-0057-concurrency-update-idempotency'),2),
            repeat(md5('manual-journal-0057-concurrency-update-request'),2),
            v_concurrency_journal_id,1,v_journal_date,'MJ-CONCURRENT-'||left(v_concurrency_journal_id::text,8),
            'Concurrency proof','Prepare balanced lines for two concurrent Finalize requests',v_json_lines);
        CREATE TABLE IF NOT EXISTS public.mdgsm_ci_manual_journal_0057_concurrency_fixture(
            fixture_key text PRIMARY KEY,
            actor_account_id uuid NOT NULL,
            session_id uuid NOT NULL,
            credential_version bigint NOT NULL,
            journal_id uuid NOT NULL,
            command_id uuid NOT NULL,
            idempotency_key char(64) NOT NULL,
            request_sha256 char(64) NOT NULL,
            reason text NOT NULL
        );
        DELETE FROM public.mdgsm_ci_manual_journal_0057_concurrency_fixture
         WHERE fixture_key='single-finalize-race';
        INSERT INTO public.mdgsm_ci_manual_journal_0057_concurrency_fixture
            (fixture_key,actor_account_id,session_id,credential_version,journal_id,
             command_id,idempotency_key,request_sha256,reason)
        VALUES('single-finalize-race',v_owner,v_session,v_credential_version,
               v_concurrency_journal_id,v_concurrency_command_id,
               v_concurrency_idempotency_key,v_concurrency_request_sha,
               'Finalize once under a two-session retry race');
    END IF;
END;
$proof$;

-- Fire the commit-time deferred COA evidence and Journal balance constraints before
-- rollback. This proves their behavior without persisting any test-only account or Journal.
SET CONSTRAINTS ALL IMMEDIATE;

\if :{?manual_journal_commit_fixture}
    COMMIT;
    SELECT 'PASS: PostgreSQL 18 Manual Journal lifecycle proof committed only to the marked disposable database for the concurrent Finalize race.' AS result;
\else
    ROLLBACK;
    SELECT 'PASS: PostgreSQL 18 Manual Journal lifecycle, account authorization, idempotency, correction/reversal, immutable evidence and rollback.' AS result;
\endif
