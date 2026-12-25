DO $posting_matrix_0047$
DECLARE
    v_events integer;
    v_fields integer;
    v_lines integer;
    v_candidates integer;
    v_evidence integer;
    v_r2 text[];
BEGIN
    SELECT count(*) INTO v_events FROM accounting.coa_current_posting_matrix_design;
    SELECT count(*) INTO v_fields FROM accounting.coa_posting_matrix_field_dispositions;
    SELECT count(*) INTO v_lines FROM accounting.coa_posting_matrix_line_dispositions;
    SELECT count(*) INTO v_candidates FROM accounting.coa_posting_matrix_account_candidates;
    SELECT count(*) INTO v_evidence FROM accounting.coa_posting_matrix_event_evidence;
    SELECT array_agg(event_code ORDER BY event_code) INTO v_r2
      FROM accounting.coa_current_posting_matrix_design
     WHERE scope_classification='R2';

    IF v_events<>39 OR v_fields<>1209 OR v_lines<>78 OR v_candidates<>76 OR v_evidence=0 THEN
        RAISE EXCEPTION 'COA 0047 coverage mismatch: events %, fields %, lines %, candidates %, evidence %.',
            v_events,v_fields,v_lines,v_candidates,v_evidence;
    END IF;

    IF v_r2 IS DISTINCT FROM ARRAY['FE-24','FE-25','FE-26','FE-31','FE-32','FE-37']::text[] THEN
        RAISE EXCEPTION 'COA 0047 R2 event scope changed: %.',v_r2;
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_posting_matrix_design
         WHERE posting_eligibility<>'BLOCKED'
            OR posting_rule_id IS NOT NULL
            OR accepted_positive_posting_rule IS TRUE
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_line_dispositions
         WHERE line_status<>'BLOCKED'
            OR account_code IS NOT NULL
            OR cardinality(candidate_account_codes)<>0
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE mapping_side<>'UNASSIGNED'
            OR posting_eligible IS TRUE
            OR account_code IN ('110809','2115')
    ) THEN
        RAISE EXCEPTION 'COA 0047 positive Posting, side assignment or prohibited/candidate account boundary was violated.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_versions e
         WHERE (SELECT count(*) FROM accounting.coa_posting_matrix_field_dispositions f
                 WHERE f.event_code=e.event_code AND f.matrix_version=e.matrix_version)<>31
            OR (SELECT count(*) FROM accounting.coa_posting_matrix_line_dispositions l
                 WHERE l.event_code=e.event_code AND l.matrix_version=e.matrix_version
                   AND l.line_side IN ('DEBIT','CREDIT'))<>2
            OR NOT EXISTS (
                SELECT 1 FROM accounting.coa_posting_matrix_field_dispositions f
                 WHERE f.event_code=e.event_code AND f.field_name='RecognitionTime'
                   AND f.disposition_status='BLOCKED'
            )
            OR NOT EXISTS (
                SELECT 1 FROM accounting.coa_posting_matrix_field_dispositions f
                 WHERE f.event_code=e.event_code AND f.field_name='DebitAccountCode'
                   AND f.disposition_status='BLOCKED'
            )
            OR NOT EXISTS (
                SELECT 1 FROM accounting.coa_posting_matrix_field_dispositions f
                 WHERE f.event_code=e.event_code AND f.field_name='CreditAccountCode'
                   AND f.disposition_status='BLOCKED'
            )
    ) THEN
        RAISE EXCEPTION 'COA 0047 field-level event completeness or blocked RecognitionTime/Debit/Credit contract is incomplete.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_versions
         WHERE event_code='FE-01'
           AND event_payload->'fields'->'RecognitionTime'->>'value'
             LIKE '%committed fulfillment and transfer of control%'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_versions
         WHERE event_code='FE-02'
           AND event_payload->'fields'->'RecognitionTime'->>'value'
             LIKE '%technical completion, required QC and confirmed handover%'
    ) THEN
        RAISE EXCEPTION 'FE-01/FE-02 owner-approved recognition preconditions are not recorded.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE event_code='FE-07' AND account_code='110801'
           AND candidate_disposition='CONTROL_ONLY' AND mapping_side='UNASSIGNED'
    ) OR (SELECT count(*) FROM accounting.coa_posting_matrix_account_candidates
           WHERE event_code='FE-07' AND account_code BETWEEN '110802' AND '110806'
             AND candidate_disposition='CLASSIFICATION_ONLY')<>5 THEN
        RAISE EXCEPTION 'Inventory sole-control and classification-only candidate contract is invalid.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE event_code='FE-12' AND account_code='2107'
           AND candidate_disposition='FORBIDDEN_FOR_ROLE'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE event_code='FE-33' AND account_code='2107'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE event_code='FE-33' AND account_code='110703'
    ) THEN
        RAISE EXCEPTION 'Refund, incoming receipt and outgoing payment account boundaries are conflated.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_account_candidates
         WHERE event_code IN ('FE-34','FE-38') AND account_code='3199'
           AND candidate_disposition<>'TEMPORARY_CONTROL_ONLY'
    ) OR (SELECT count(*) FROM accounting.coa_posting_matrix_account_candidates
           WHERE event_code IN ('FE-34','FE-38') AND account_code='3199')<>2 THEN
        RAISE EXCEPTION 'Opening control 3199 cannot be treated as equity.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_evidence
         WHERE evidence_ref='OWN-7C-004-R1' AND evidence_role='OWNER_DECISION'
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND canonical_decision_ref='OWN-7C-004-R1'
    ) THEN
        RAISE EXCEPTION 'OWN-7C-004-R1 must retain owner-decision provenance in the 7B evidence register.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_evidence
         WHERE evidence_role='SOURCE_PROPOSAL'
           AND (evidence_status<>'PROPOSAL_ONLY' OR canonical_decision_ref IS NOT NULL
                OR source_ref NOT IN (
                    'docs/modules/sales/SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.2.md',
                    'docs/modules/repairoperations/REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.2.md',
                    'docs/modules/inventory/INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.4.md'
                ))
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE evidence_status='PROPOSAL_ONLY'
           AND decision_ref<>'COA-STAGE1-OWNER-DECISIONS-001'
    ) THEN
        RAISE EXCEPTION 'Source-module proposals must remain separately versioned PROPOSAL_ONLY snapshots, not owner-decision ledger rows.';
    END IF;

    BEGIN
        UPDATE accounting.coa_posting_matrix_event_versions
           SET posting_eligibility='ACCEPTED'
         WHERE event_code='FE-01' AND matrix_version=1;
        RAISE EXCEPTION 'COA 0047 accepted mutation of immutable event design.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        DELETE FROM accounting.coa_posting_matrix_field_dispositions
         WHERE event_code='FE-01' AND matrix_version=1 AND field_name='RecognitionTime';
        RAISE EXCEPTION 'COA 0047 accepted deletion of immutable field evidence.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_posting_matrix_line_dispositions';
        RAISE EXCEPTION 'COA 0047 accepted truncation of line dispositions.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    RAISE NOTICE 'PASS: COA 0047 39 events, 1,209 field dispositions, 78 blocked debit/credit line slots, 76 unassigned candidate references, source/owner lineage and append-only guards.';
END;
$posting_matrix_0047$;
