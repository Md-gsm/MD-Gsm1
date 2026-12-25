DO $version$
BEGIN
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION '7D requires PostgreSQL 18; current version is %.', current_setting('server_version');
    END IF;
END;
$version$;

DO $catalog$
DECLARE v_events integer; v_fields integer; v_lines integer; v_candidates integer; v_evidence integer; v_r2 text[]; v_orphans integer;
BEGIN
    SELECT count(*) INTO v_events FROM accounting.coa_current_posting_matrix_design;
    SELECT count(*) INTO v_fields FROM accounting.coa_posting_matrix_field_dispositions;
    SELECT count(*) INTO v_lines FROM accounting.coa_posting_matrix_line_dispositions;
    SELECT count(*) INTO v_candidates FROM accounting.coa_posting_matrix_account_candidates;
    SELECT count(*) INTO v_evidence FROM accounting.coa_posting_matrix_event_evidence;
    SELECT array_agg(event_code ORDER BY event_code) INTO v_r2 FROM accounting.coa_current_posting_matrix_design WHERE scope_classification='R2';
    IF v_events<>39 OR v_fields<>1209 OR v_lines<>78 OR v_candidates<>76 OR v_evidence<=0 THEN
        RAISE EXCEPTION '7D matrix cardinality mismatch: events %, fields %, lines %, candidates %, evidence %.',v_events,v_fields,v_lines,v_candidates,v_evidence;
    END IF;
    IF v_r2 IS DISTINCT FROM ARRAY['FE-24','FE-25','FE-26','FE-31','FE-32','FE-37']::text[] THEN RAISE EXCEPTION '7D R2 scope mismatch: %.',v_r2; END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_posting_matrix_design e
         WHERE e.posting_eligibility<>'BLOCKED' OR e.posting_rule_id IS NOT NULL OR e.accepted_positive_posting_rule IS TRUE
            OR (SELECT count(*) FROM accounting.coa_posting_matrix_field_dispositions f WHERE f.event_code=e.event_code AND f.matrix_version=e.matrix_version)<>31
            OR (SELECT count(*) FROM accounting.coa_posting_matrix_line_dispositions l WHERE l.event_code=e.event_code AND l.matrix_version=e.matrix_version)<>2
    ) THEN RAISE EXCEPTION '7D event-level fail-closed or complete-field contract failed.'; END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_line_dispositions WHERE line_status<>'BLOCKED' OR account_code IS NOT NULL OR cardinality(candidate_account_codes)<>0 OR cardinality(blocking_reasons)=0) THEN
        RAISE EXCEPTION '7D contains an assigned or non-blocked debit/credit line.';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE mapping_side<>'UNASSIGNED' OR posting_eligible IS TRUE OR account_code IN ('110809','2115')) THEN
        RAISE EXCEPTION '7D candidate assignment or prohibited-code boundary failed.';
    END IF;
    SELECT
        (SELECT count(*) FROM accounting.coa_posting_matrix_field_dispositions f LEFT JOIN accounting.coa_posting_matrix_event_versions e ON e.event_code=f.event_code AND e.matrix_version=f.matrix_version WHERE e.event_code IS NULL)
      + (SELECT count(*) FROM accounting.coa_posting_matrix_line_dispositions l LEFT JOIN accounting.coa_posting_matrix_event_versions e ON e.event_code=l.event_code AND e.matrix_version=l.matrix_version WHERE e.event_code IS NULL)
      + (SELECT count(*) FROM accounting.coa_posting_matrix_account_candidates c LEFT JOIN accounting.coa_posting_matrix_event_versions e ON e.event_code=c.event_code AND e.matrix_version=c.matrix_version WHERE e.event_code IS NULL)
      + (SELECT count(*) FROM accounting.coa_posting_matrix_event_evidence x LEFT JOIN accounting.coa_posting_matrix_event_versions e ON e.event_code=x.event_code AND e.matrix_version=x.matrix_version WHERE e.event_code IS NULL)
      INTO v_orphans;
    IF v_orphans<>0 THEN RAISE EXCEPTION '7D orphan matrix row count is %.',v_orphans; END IF;
    IF (SELECT count(*) FROM accounting.coa_account_registry)<>82 OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts)<>82
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_current_subledger_contracts WHERE posting_eligibility<>'BLOCKED' OR runtime_reconciliation_enabled IS TRUE) THEN
        RAISE EXCEPTION '7D canonical account/subledger fail-closed invariant changed.';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_event_evidence
        WHERE (evidence_role='SOURCE_PROPOSAL' AND (evidence_status<>'PROPOSAL_ONLY' OR canonical_decision_ref IS NOT NULL))
           OR (evidence_role<>'SOURCE_PROPOSAL' AND evidence_status='PROPOSAL_ONLY')) THEN
        RAISE EXCEPTION '7D proposal provenance status changed.';
    END IF;
    RAISE NOTICE 'PASS: PostgreSQL 18 39/1209/78/76 matrix completeness, R2 scope, zero orphans and global Posting block.';
END;
$catalog$;

DO $immutability$
DECLARE v_table text; v_rejected boolean;
BEGIN
    FOREACH v_table IN ARRAY ARRAY['coa_posting_matrix_event_versions','coa_posting_matrix_field_dispositions','coa_posting_matrix_line_dispositions','coa_posting_matrix_account_candidates','coa_posting_matrix_event_evidence'] LOOP
        v_rejected:=false;
        BEGIN EXECUTE format('UPDATE accounting.%I SET recorded_at_utc=recorded_at_utc',v_table);
        EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true; END;
        IF NOT v_rejected THEN RAISE EXCEPTION 'UPDATE was accepted on %.',v_table; END IF;
        v_rejected:=false;
        BEGIN EXECUTE format('DELETE FROM accounting.%I',v_table);
        EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true; END;
        IF NOT v_rejected THEN RAISE EXCEPTION 'DELETE was accepted on %.',v_table; END IF;
    END LOOP;

    -- The event table is referenced by child-table foreign keys, so PostgreSQL
    -- requires the five related tables to be truncated by one statement.
    v_rejected:=false;
    BEGIN
        TRUNCATE accounting.coa_posting_matrix_event_evidence,
                 accounting.coa_posting_matrix_field_dispositions,
                 accounting.coa_posting_matrix_line_dispositions,
                 accounting.coa_posting_matrix_account_candidates,
                 accounting.coa_posting_matrix_event_versions;
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'TRUNCATE was accepted on the 0047 immutable table set.'; END IF;
    RAISE NOTICE 'PASS: UPDATE and DELETE denied per table; grouped TRUNCATE denied across all five immutable Migration 0047 tables.';
END;
$immutability$;

CREATE TEMP TABLE finance_7d_rollback_probe (probe_id integer PRIMARY KEY) ON COMMIT PRESERVE ROWS;
DO $rollback$
DECLARE v_rows integer;
BEGIN
    BEGIN INSERT INTO pg_temp.finance_7d_rollback_probe VALUES (1); RAISE EXCEPTION 'injected_mid_transaction_failure' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL; END;
    SELECT count(*) INTO v_rows FROM pg_temp.finance_7d_rollback_probe;
    IF v_rows<>0 THEN RAISE EXCEPTION 'PostgreSQL subtransaction rollback primitive failed.'; END IF;
    RAISE NOTICE 'PASS: PostgreSQL subtransaction rollback primitive only; not Accounting GL/Inventory business rollback evidence.';
END;
$rollback$;
DROP TABLE finance_7d_rollback_probe;
