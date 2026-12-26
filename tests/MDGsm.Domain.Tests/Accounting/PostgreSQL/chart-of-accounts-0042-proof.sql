-- PostgreSQL 18 disposable proof for COA Stage 1 audit register Migration 0042.
BEGIN;

DO $proof$
DECLARE
    v_count integer;
    v_expected_nulls integer;
    v_rejected boolean;
BEGIN
    IF (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.2-BASELINE' AND source_version=1)<>76
       OR (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.5-SUPPLEMENTARY' AND source_version=1)<>78
       OR (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL' AND source_version=1)<>76
       OR (SELECT count(*) FROM accounting.coa_stage1_source_records)<>230 THEN
        RAISE EXCEPTION 'COA 0042 source snapshot counts are not 76 v1.2 + 78 v1.5 + 76 source-register rows.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_source_documents d
         JOIN accounting.coa_decision_evidence e
           ON e.decision_ref=d.source_ref AND e.decision_version=d.source_version
        WHERE d.source_ref IN ('OWN-7C-043','OWN-7C-004-R1')
          AND d.source_kind='OWNER_DECISION'
          AND d.authority_rank=2
          AND d.authority_status='OWNER_APPROVED'
          AND d.source_sha256 IS NOT DISTINCT FROM e.source_sha256
          AND d.source_blob_sha=e.source_blob_sha
          AND d.source_locator=e.evidence_locator
          AND d.payload_format='REFERENCE_ONLY'
          AND d.current_for_reconciliation IS TRUE)<>2
       OR (SELECT count(*) FROM accounting.coa_decision_evidence
            WHERE (decision_ref='OWN-7C-043'
                   AND source_ref='docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.4.md'
                   AND source_blob_sha='a1669c342a1ac45bbfac88f0ca05e56e6499622e'
                   AND evidence_locator='§1, §5, §7')
               OR (decision_ref='OWN-7C-004-R1'
                   AND source_ref='docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.4.md'
                   AND source_blob_sha='a1669c342a1ac45bbfac88f0ca05e56e6499622e'
                   AND evidence_locator='§5.1'))<>2
       OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_stage1_account_audit
             WHERE 'OWN-7C-043'=ANY(owner_decision_refs))
       OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_stage1_account_audit
             WHERE 'OWN-7C-004-R1'=ANY(owner_decision_refs)) THEN
        RAISE EXCEPTION 'COA 0042 must independently register both governing owner decisions with exact source-blob/section lineage and account-level links.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND (SELECT count(*) FROM jsonb_object_keys(source_payload))=39)<>76
       OR EXISTS (
           SELECT 1 FROM accounting.coa_stage1_source_records
            WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
              AND (SELECT count(*) FROM jsonb_object_keys(source_payload))<>39
       ) THEN
        RAISE EXCEPTION 'COA 0042 did not preserve all 39 original source-register columns on every row.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_source_attribute_register)<>3658
       OR (SELECT count(*) FROM accounting.coa_stage1_source_attribute_register
            WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL')<>2964
       OR (SELECT count(*) FROM accounting.coa_stage1_source_attribute_register
            WHERE source_ref='COA-MASTER-V1.2-BASELINE')<>304
       OR (SELECT count(*) FROM accounting.coa_stage1_source_attribute_register
            WHERE source_ref='COA-MASTER-V1.5-SUPPLEMENTARY')<>390
       OR EXISTS (
            SELECT 1
              FROM accounting.coa_stage1_source_records s
              CROSS JOIN LATERAL jsonb_each(s.source_payload) kv
             WHERE NOT EXISTS (
                 SELECT 1
                   FROM accounting.coa_stage1_source_attribute_register a
                  WHERE a.source_ref=s.source_ref
                    AND a.source_version=s.source_version
                    AND a.source_record_id=s.source_record_id
                    AND a.attribute_name=kv.key
                    AND a.source_value=kv.value
             )
       ) THEN
        RAISE EXCEPTION 'COA 0042 attribute register must preserve every source field: 2964 CSV + 304 v1.2 + 390 v1.5 = 3658 exact values.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_source_attribute_register
         WHERE account_code='110809')<>48
       OR EXISTS (SELECT 1 FROM accounting.coa_stage1_source_attribute_register
                   WHERE account_code='110809' AND
                         (record_kind<>'PROHIBITED_IDENTIFIER' OR account_audit_present IS TRUE))
       OR EXISTS (SELECT 1 FROM accounting.coa_stage1_account_audit WHERE account_code='110809') THEN
        RAISE EXCEPTION 'Prohibited 110809 source attributes must remain auditable without a usable account audit or AccountId.';
    END IF;

    IF EXISTS (
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.2-BASELINE'
        EXCEPT
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
    ) OR EXISTS (
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
        EXCEPT
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.2-BASELINE'
    ) THEN
        RAISE EXCEPTION 'COA v1.2 and the 76-row source-register identifier sets differ.';
    END IF;

    IF (SELECT array_agg(account_code ORDER BY account_code) FROM (
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.5-SUPPLEMENTARY'
        EXCEPT
        SELECT account_code FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.2-BASELINE'
    ) x) IS DISTINCT FROM ARRAY['2114','5106']::varchar(6)[] THEN
        RAISE EXCEPTION 'COA v1.5 supplementary identifiers must add only owner-added 2114 and 5106 beyond v1.2.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.2-BASELINE' AND account_code='110809')<>1
       OR (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-MASTER-V1.5-SUPPLEMENTARY' AND account_code='110809')<>1
       OR (SELECT count(*) FROM accounting.coa_stage1_source_records
         WHERE source_ref='COA-76-SOURCE-REGISTER-ORIGINAL' AND account_code='110809')<>1 THEN
        RAISE EXCEPTION 'The prohibited identifier 110809 must remain in all source snapshots as provenance evidence.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042')<>81
       OR (SELECT count(DISTINCT account_code) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042')<>81
       OR EXISTS (SELECT 1 FROM accounting.coa_stage1_account_audit
                   WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_stage1_account_audit
                   WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='2115') THEN
        RAISE EXCEPTION 'COA 0042 usable-account audit must contain exactly 81 accounts and exclude prohibited 110809 and uncreated candidate 2115.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND source_v1_2_snapshot IS NOT NULL)<>75
       OR (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND source_v1_5_snapshot IS NOT NULL)<>77
       OR (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND source_register_snapshot IS NOT NULL)<>75 THEN
        RAISE EXCEPTION 'COA 0042 account-level source presence counts do not match the 75 base + 4 header + 2 supplemental account set.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND account_code IN ('1104','1106','1107','1108')
           AND source_v1_2_snapshot IS NULL
           AND source_v1_5_snapshot IS NULL
           AND source_register_snapshot IS NULL
           AND 'COA-HEADERS-OWNER-DECISION-002'=ANY(owner_decision_refs))<>4 THEN
        RAISE EXCEPTION 'The four approved headers must be identified as owner-added and absent from the source account registers.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND account_code IN ('2114','5106')
           AND source_v1_2_snapshot IS NULL
           AND source_v1_5_snapshot IS NOT NULL
           AND source_register_snapshot IS NULL)<>2 THEN
        RAISE EXCEPTION 'Owner-added 2114 and 5106 must be traced to v1.5 and absent from the original 76-row register.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND 'COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001'=ANY(owner_decision_refs))<>81
       OR (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND approved_display_title_snapshot->>'title_fa' IS NOT NULL
           AND approved_display_title_snapshot->>'title_en' IS NOT NULL
           AND (approved_display_title_snapshot->>'title_version')::integer=1)<>81
       OR EXISTS (SELECT 1 FROM accounting.coa_stage1_account_audit
                   WHERE batch_id='COA-STAGE1-AUDIT-0042'
                     AND (current_definition_snapshot->'canonical_title_fa'<>'null'::jsonb
                       OR current_definition_snapshot->'canonical_title_en'<>'null'::jsonb)) THEN
        RAISE EXCEPTION 'COA 0042 must retain all 81 title versions separately from canonical title NULLs.';
    END IF;

    SELECT COALESCE(sum(cardinality(canonical_null_attributes)),0)
      INTO v_expected_nulls
      FROM accounting.coa_stage1_account_audit
     WHERE batch_id='COA-STAGE1-AUDIT-0042';

    IF v_expected_nulls=0
       OR (SELECT count(*) FROM accounting.coa_stage1_findings
            WHERE batch_id='COA-STAGE1-AUDIT-0042'
              AND finding_code='CANONICAL_ATTRIBUTE_NULL')<>v_expected_nulls
       OR EXISTS (
           SELECT 1
             FROM accounting.coa_stage1_account_audit a
            WHERE a.batch_id='COA-STAGE1-AUDIT-0042'
              AND a.canonical_null_attributes IS DISTINCT FROM COALESCE((
                    SELECT array_agg(e.key ORDER BY e.key)
                      FROM jsonb_each(a.current_definition_snapshot) e
                     WHERE e.key IN (
                         'canonical_title_fa','canonical_title_en','parent_account_code',
                         'canonical_level','account_class','nature','normal_balance',
                         'postable','direct_posting_allowed','subledger_contract',
                         'tax_mode_constraint','effective_from','effective_to'
                     ) AND e.value='null'::jsonb
              ),ARRAY[]::text[])
       ) THEN
        RAISE EXCEPTION 'COA 0042 exact canonical NULL attribute arrays or corresponding per-attribute findings are incomplete.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_null_attribute_register
         WHERE batch_id='COA-STAGE1-AUDIT-0042')<>v_expected_nulls
       OR (SELECT count(*) FROM accounting.coa_stage1_source_differences
         WHERE batch_id='COA-STAGE1-AUDIT-0042')<>729 THEN
        RAISE EXCEPTION 'COA 0042 null-attribute or source-difference view count is incorrect.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_stage1_source_attribute_register s
         WHERE s.source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND s.attribute_name IN (
               'ParentAccountId','CanonicalParentAccountId','CanonicalAccountId',
               'Level / سطح','CanonicalLevel','AccountClass',
               'Nature / ماهیت','CanonicalNature','NormalBalance','CanonicalNormalBalance',
               'Postable','CanonicalPostable','DirectPostingAllowed','CanonicalDirectPostingAllowed',
               'SubledgerRequired','CanonicalSubledgerRequired',
               'EffectiveFrom','CanonicalEffectiveFrom','EffectiveTo','CanonicalEffectiveTo',
               'TaxModeConstraint','CanonicalTaxModeConstraint','CanonicalStatus','CanonicalRowStatus'
           )
           AND s.comparison_status='SOURCE_SNAPSHOT_ONLY_NO_DIRECT_CANONICAL_MAPPING'
    ) THEN
        RAISE EXCEPTION 'COA 0042 left a source attribute with a canonical counterpart unmapped.';
    END IF;

    IF EXISTS (
        WITH mappings(source_attribute,definition_attribute) AS (
            VALUES
                ('Status','account_status'),
                ('ParentAccountCode','parent_account_code'),
                ('PostingStatus','posting_eligibility'),
                ('Level / سطح','canonical_level'),
                ('CanonicalLevel','canonical_level'),
                ('AccountClass','account_class'),
                ('Nature / ماهیت','nature'),
                ('CanonicalNature','nature'),
                ('NormalBalance','normal_balance'),
                ('CanonicalNormalBalance','normal_balance'),
                ('Postable','postable'),
                ('CanonicalPostable','postable'),
                ('DirectPostingAllowed','direct_posting_allowed'),
                ('CanonicalDirectPostingAllowed','direct_posting_allowed'),
                ('SubledgerRequired','subledger_contract'),
                ('CanonicalSubledgerRequired','subledger_contract'),
                ('EffectiveFrom','effective_from'),
                ('CanonicalEffectiveFrom','effective_from'),
                ('EffectiveTo','effective_to'),
                ('CanonicalEffectiveTo','effective_to'),
                ('TaxModeConstraint','tax_mode_constraint'),
                ('CanonicalTaxModeConstraint','tax_mode_constraint'),
                ('CanonicalStatus','canonical_status'),
                ('CanonicalRowStatus','canonical_status')
        )
        SELECT 1
          FROM accounting.coa_stage1_source_attribute_register s
          JOIN accounting.coa_stage1_account_audit a
            ON a.batch_id=s.batch_id AND a.account_code=s.account_code
          JOIN mappings m ON m.source_attribute=s.attribute_name
         WHERE s.source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND s.current_reference_value IS DISTINCT FROM a.current_definition_snapshot->m.definition_attribute
    ) THEN
        RAISE EXCEPTION 'COA 0042 canonical source-field projections do not match the current definition snapshot.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_stage1_source_attribute_register s
          JOIN accounting.coa_stage1_account_audit a
            ON a.batch_id=s.batch_id AND a.account_code=s.account_code
         WHERE s.source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND s.attribute_name IN ('AccountId / شناسه پایدار','CanonicalAccountId')
           AND s.current_reference_value IS DISTINCT FROM to_jsonb(a.account_id::text)
    ) THEN
        RAISE EXCEPTION 'COA 0042 AccountId source columns do not resolve to the stable current registry UUID.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_stage1_source_attribute_register s
          JOIN accounting.coa_stage1_account_audit a
            ON a.batch_id=s.batch_id AND a.account_code=s.account_code
         WHERE s.source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND s.attribute_name IN ('ParentAccountId','CanonicalParentAccountId')
           AND s.current_reference_value IS DISTINCT FROM (
               SELECT to_jsonb(parent_registry.account_id::text)
                 FROM accounting.coa_account_registry parent_registry
                WHERE parent_registry.account_code=a.current_definition_snapshot->>'parent_account_code'
                  AND parent_registry.record_kind='ACCOUNT'
           )
    ) THEN
        RAISE EXCEPTION 'COA 0042 ParentAccountId source columns do not resolve to the accepted canonical ParentAccountCode links.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_stage1_source_attribute_register s
         WHERE s.source_ref='COA-76-SOURCE-REGISTER-ORIGINAL'
           AND s.account_code='110809'
           AND s.attribute_name IN (
               'ParentAccountId','CanonicalParentAccountId','CanonicalAccountId',
               'Level / سطح','CanonicalLevel','AccountClass','Nature / ماهیت','CanonicalNature',
               'NormalBalance','CanonicalNormalBalance','Postable','CanonicalPostable',
               'DirectPostingAllowed','CanonicalDirectPostingAllowed','SubledgerRequired',
               'CanonicalSubledgerRequired','EffectiveFrom','CanonicalEffectiveFrom',
               'EffectiveTo','CanonicalEffectiveTo','TaxModeConstraint',
               'CanonicalTaxModeConstraint','CanonicalStatus','CanonicalRowStatus'
           )
           AND s.comparison_status<>'PROHIBITED_NO_USABLE_ACCOUNT_AUDIT'
    ) THEN
        RAISE EXCEPTION 'Prohibited 110809 source fields must not be joined to a usable canonical definition.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='ACTIVE')<>81
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE posting_eligibility<>'BLOCKED'
                      OR postable IS TRUE OR direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION 'COA 0042 failed to preserve the original 7/3/71 history, current 81 ACTIVE statuses or fail-closed Posting state.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='5106' AND definition_version=4
           AND nature='Expense' AND normal_balance='DEBIT'
           AND account_status='UNRESOLVED' AND canonical_status='DESIGN_ONLY'
           AND posting_eligibility='BLOCKED' AND postable IS FALSE
           AND direct_posting_allowed IS FALSE)<>1
       OR EXISTS (
          SELECT 1 FROM accounting.coa_stage1_account_audit
           WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='5106'
             AND (canonical_null_attributes @> ARRAY['nature']::text[]
               OR canonical_null_attributes @> ARRAY['normal_balance']::text[])
       ) THEN
        RAISE EXCEPTION 'COA 0042 failed to preserve 5106 Expense/Debit design-only state without Posting eligibility.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE parent_account_code IS NOT NULL)<>3
       OR EXISTS (
          SELECT 1 FROM accounting.coa_current_account_definitions
           WHERE parent_account_code IS NOT NULL
             AND (account_code,parent_account_code) NOT IN (
                 ('110302','1103'),('610801','6108'),('620201','6202')
             )
       ) THEN
        RAISE EXCEPTION 'COA 0042 introduced an inferred or unsupported Parent relationship.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='2106'
           AND finding_code='SOURCE_ROLE_CONFLICT_2106'
           AND finding_status='RESOLVED_BY_OWNER_DECISION')<>1
       OR (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='2107'
           AND finding_code='SOURCE_ROLE_CONFLICT_2107_REFUND_PAYABLE_REJECTED'
           AND finding_status='RESOLVED_BY_OWNER_DECISION')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
         WHERE account_code='2106' AND title_fa='سایر بدهی‌های جاری'
           AND title_en='Other Current Liabilities')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
         WHERE account_code='2107' AND title_fa='دریافت تخصیص‌نیافته'
           AND title_en='Unallocated Receipts')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115') THEN
        RAISE EXCEPTION 'COA 0042 failed to record and resolve the exact 2106/2107 source conflicts without creating 2115.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='110701'
           AND finding_code='OWNER_ROLE_TITLE_CONFLICT_110701'
           AND finding_status='OPEN')<>1
       OR (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='6104'
           AND finding_code='OWNER_ROLE_TITLE_CONFLICT_6104'
           AND finding_status='OPEN')<>1 THEN
        RAISE EXCEPTION 'COA 0042 must retain the 110701 tax-vs-supplier-advance and 6104 Landed Cost title conflicts as open findings.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND account_code IN ('4107','5106')
           AND finding_code='ROUNDING_GAIN_LOSS_NAMESPACE_PROOF_OPEN'
           AND finding_status='OPEN')<>2 THEN
        RAISE EXCEPTION 'COA 0042 must retain the 4107/5106 full namespace collision proof as open.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND account_code='2110'
           AND finding_code='2110_NOT_SERVICE_GRNI'
           AND finding_status='OPEN')<>1 THEN
        RAISE EXCEPTION 'COA 0042 must keep account 2110 distinct from service GRNI account 2114.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='110809'
           AND finding_code='PROHIBITED_IDENTIFIER_EXCLUDED_FROM_USABLE_ACCOUNT_AUDIT'
           AND finding_status='PROHIBITED_NOT_CREATED')<>1
       OR (SELECT count(*) FROM accounting.coa_stage1_findings
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='2115'
           AND finding_code='CUSTOMER_REFUND_PAYABLE_CANDIDATE_NOT_CREATED'
           AND finding_status='PROHIBITED_NOT_CREATED')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_title_versions WHERE account_code='110809') THEN
        RAISE EXCEPTION 'COA 0042 prohibited-code and uncreated-candidate controls failed.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_reconciliation_batches
         WHERE batch_id='COA-STAGE1-AUDIT-0042'
           AND reconciliation_status='AUDIT_REGISTER_COMPLETE_WITH_CANONICAL_GAPS_RETAINED'
           AND usable_account_count=81 AND prohibited_identifier_count=1
           AND '7C-OPEN-001'=ANY(closed_work_items)
           AND cardinality(retained_open_work_items)=15
           AND posting_release='NOT_GRANTED'
           AND canonical_null_attribute_count=v_expected_nulls
           AND finding_count=(SELECT count(*) FROM accounting.coa_stage1_findings
                               WHERE batch_id='COA-STAGE1-AUDIT-0042')
           AND open_finding_count=(SELECT count(*) FROM accounting.coa_stage1_findings
                                    WHERE batch_id='COA-STAGE1-AUDIT-0042'
                                      AND finding_status='OPEN'))<>1 THEN
        RAISE EXCEPTION 'COA 0042 reconciliation receipt counts, retained workstreams or Posting boundary failed.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid=c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) acl
         WHERE n.nspname='accounting'
           AND c.relname IN (
             'coa_stage1_source_documents','coa_stage1_source_records',
             'coa_stage1_reconciliation_batches','coa_stage1_account_audit',
             'coa_stage1_findings','coa_stage1_source_differences',
             'coa_stage1_null_attribute_register','coa_stage1_reconciliation_summary'
           )
           AND acl.grantee=0
           AND acl.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE','TRUNCATE')
    ) THEN
        RAISE EXCEPTION 'COA 0042 audit tables/views are unexpectedly accessible to PUBLIC.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE accounting.coa_stage1_account_audit
           SET canonical_status=canonical_status
         WHERE batch_id='COA-STAGE1-AUDIT-0042' AND account_code='1101';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'COA 0042 audit snapshot UPDATE was not rejected.'; END IF;

    v_rejected := false;
    BEGIN
        DELETE FROM accounting.coa_stage1_findings
         WHERE finding_id=(
             SELECT finding_id FROM accounting.coa_stage1_findings
              WHERE batch_id='COA-STAGE1-AUDIT-0042'
                AND finding_code='CANONICAL_ATTRIBUTE_NULL'
              ORDER BY finding_id LIMIT 1
         );
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'COA 0042 finding DELETE was not rejected.'; END IF;

    v_rejected := false;
    BEGIN
        TRUNCATE TABLE accounting.coa_stage1_source_records;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'COA 0042 source-record TRUNCATE was not rejected.'; END IF;
END;
$proof$;

ROLLBACK;

SELECT 'PASS: COA 0042 captured 230 source rows (76×39 original source-register, 76 v1.2, 78 v1.5), 81 account snapshots, exact canonical NULL findings, owner conflicts and append-only/fail-closed controls.' AS result;
