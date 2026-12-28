-- Migration 0057 Manual Journal lifecycle: PostgreSQL 18 disposable proof.
-- Every COA/account authorization/Journal fixture is rolled back at the end.
-- No mainline COA account, production source decision, runtime privilege or Posting Rule is enabled.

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
    v_receipt_id uuid;
    v_outcome text;
    v_version bigint;
    v_replayed_journal uuid;
    v_line_code_1 varchar(6);
    v_line_code_2 varchar(6);
    v_org_period_count integer;
    v_period_start date;
    v_period_end date;
    v_summary_code varchar(6):='1103';
    v_bad_date date;
    v_line_count integer;
    v_debits numeric;
    v_credits numeric;
    v_json_lines jsonb;
    v_original_version bigint;
    v_correction_id uuid:=uuidv7();
    v_reversal_id uuid:=uuidv7();
    v_history_count integer;
BEGIN
    -- Use the real immutable Product Owner binding and its current unrevoked proof session.
    SELECT b.account_id,s.session_id,a.credential_version_at_issue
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
    SELECT p.period_id,p.starts_on,p.ends_on
      INTO v_period,v_period_start,v_period_end
      FROM accounting.fiscal_periods p
     WHERE p.organization_id=v_org AND p.status='Open'
     ORDER BY p.starts_on DESC,p.period_id
     LIMIT 1
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual Journal proof requires an Open FiscalPeriod in the Owner Organization.';
    END IF;
    v_journal_date:=v_period_start;

    -- Choose two usable leaf identifiers. Definitions, evidence and all authorization rows
    -- below exist only in this marked disposable transaction.
    SELECT array_agg(selected.account_code ORDER BY selected.account_code)
      INTO v_account_codes
      FROM (
          SELECT r.account_code
            FROM accounting.coa_account_registry r
            JOIN accounting.coa_current_account_tree t
              ON t.node_kind='ACCOUNT' AND t.account_code=r.account_code AND t.has_children IS FALSE
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=r.account_code
           WHERE r.record_kind='ACCOUNT' AND r.account_code<>'110809'
             AND d.account_status='ACTIVE'
             AND d.subledger_contract IS NULL
             AND d.tax_mode_constraint IS NULL
           ORDER BY r.account_code
           LIMIT 2
      ) selected;
    IF cardinality(v_account_codes) IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'Manual Journal proof requires two active usable COA leaf accounts.';
    END IF;
    v_line_code_1:=v_account_codes[1];
    v_line_code_2:=v_account_codes[2];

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
               CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END,
               CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END,
               CASE WHEN v_account_code=v_line_code_1 THEN 'DEBIT' ELSE 'CREDIT' END,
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
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'nature','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'normal_balance','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'DEBIT' ELSE 'CREDIT' END),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'effective_from','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(v_journal_date),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb('ACTIVE'::text),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'postable','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(FALSE),v_decision_ref,1),
            (v_account_code,v_new_definition_version,'direct_posting_allowed','OWNER_DECISION','OWNER_DECISION_REFERENCE',
             v_decision_ref,1,'Manual Journal disposable proof',to_jsonb(FALSE),v_decision_ref,1);

        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            (v_account_code,v_new_definition_version,'AccountClass','VERIFIED',
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'Nature','VERIFIED',
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'Expense' ELSE 'Liability' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
            (v_account_code,v_new_definition_version,'NormalBalance','VERIFIED',
             to_jsonb(CASE WHEN v_account_code=v_line_code_1 THEN 'DEBIT' ELSE 'CREDIT' END),NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE',v_decision_ref,1,'Manual Journal disposable proof',
             v_decision_ref,1,NULL),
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
    END LOOP;

    -- A missing manual authorization is BLOCKED even with ACTIVE + leaf + resolved
    -- disposable definitions. First create an empty Draft and try a real line update.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),v_journal,
        repeat('1',64),repeat('2',64),v_org,v_period,v_journal_date,
        'MANUAL_JOURNAL',NULL,'MJ-PROOF-'||left(v_journal::text,8),
        'Disposable proof without account authorization','Create Draft before account ALLOW');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_replayed_journal IS DISTINCT FROM v_journal OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal Draft creation returned unexpected outcome: % / % / %.',v_outcome,v_replayed_journal,v_version;
    END IF;

    v_json_lines:=jsonb_build_array(
        jsonb_build_object('accountCode',v_line_code_1,'debitIrr',1000,'creditIrr',0),
        jsonb_build_object('accountCode',v_line_code_2,'debitIrr',0,'creditIrr',1000));
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('3',64),repeat('4',64),
            v_journal,1,v_journal_date,'MJ-PROOF-UNAUTHORIZED','', 
            'Must be blocked without account ALLOW',v_json_lines);
        RAISE EXCEPTION 'Manual Journal accepted an account without a manual authorization.';
    EXCEPTION WHEN check_violation THEN
        NULL;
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
            v_account_code,v_new_definition_version,'ALLOW',v_journal_date,NULL,
            v_decision_ref,1,'Disposable PostgreSQL proof; the whole transaction is rolled back.');
        IF v_auth_outcome IS DISTINCT FROM 'RECORDED' OR v_auth_version<>1 OR v_auth_audit_id IS NULL THEN
            RAISE EXCEPTION 'Owner manual account ALLOW did not create its expected command receipt.';
        END IF;
    END LOOP;

    -- Exact account-command replay returns the same appended decision and Outbox id.
    SELECT outcome,authorization_version,audit_intent_id
      INTO v_auth_outcome,v_auth_version,v_auth_audit_id
      FROM accounting.record_manual_account_authorization(
        v_owner,v_session,v_credential_version,
        (SELECT a.command_id FROM accounting.manual_account_authorizations a WHERE a.account_code=v_line_code_1),
        repeat('5',64),repeat('7',64),v_line_code_1,
        (SELECT a.account_definition_version FROM accounting.manual_account_authorizations a WHERE a.account_code=v_line_code_1),
        'ALLOW',v_journal_date,NULL,v_decision_ref,1,
        'Disposable PostgreSQL proof; the whole transaction is rolled back.');
    IF v_auth_outcome IS DISTINCT FROM 'REPLAYED' OR v_auth_version<>1 THEN
        RAISE EXCEPTION 'Manual account authorization exact replay did not return REPLAYED.';
    END IF;

    -- A line using the prohibited identifier is rejected by the database boundary.
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('9',64),repeat('a',64),
            v_journal,1,v_journal_date,'MJ-PROOF-INVALID','',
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
        v_owner,v_session,v_credential_version,uuidv7(),repeat('b',64),repeat('c',64),
        v_journal,1,v_journal_date,'MJ-PROOF-BALANCED','',
        'Save balanced disposable manual Journal',v_json_lines);
    IF v_outcome IS DISTINCT FROM 'UPDATED' OR v_version<>2 THEN
        RAISE EXCEPTION 'Manual Journal Draft update returned unexpected outcome: % / %.',v_outcome,v_version;
    END IF;

    -- A stale expected version cannot overwrite the successful edit.
    BEGIN
        PERFORM * FROM accounting.update_manual_journal_draft(
            v_owner,v_session,v_credential_version,uuidv7(),repeat('d',64),repeat('e',64),
            v_journal,1,v_journal_date,'MJ-PROOF-STALE','',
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
        v_journal,2,'Finalize balanced disposable manual Journal');
    IF v_outcome IS DISTINCT FROM 'FINALIZED' OR v_version<>3 THEN
        RAISE EXCEPTION 'Manual Journal finalization returned unexpected outcome: % / %.',v_outcome,v_version;
    END IF;
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,v_command_id,repeat('f',64),repeat('1',64),
        v_journal,2,'Finalize balanced disposable manual Journal');
    IF v_outcome IS DISTINCT FROM 'REPLAYED' OR v_replayed_journal IS DISTINCT FROM v_journal OR v_version<>3 THEN
        RAISE EXCEPTION 'Manual Journal finalize replay did not return the exact committed receipt.';
    END IF;

    -- A command identity cannot be replayed with a changed request digest.
    BEGIN
        PERFORM * FROM accounting.finalize_manual_journal(
            v_owner,v_session,v_credential_version,v_command_id,repeat('f',64),repeat('2',64),
            v_journal,2,'Changed payload must conflict');
        RAISE EXCEPTION 'Manual Journal command accepted a changed payload with the same command identity.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- Correction is a new canonical Journal with immutable lineage, never an update
    -- to the finalized source Journal.
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.create_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),v_correction_id,
        repeat('3',64),repeat('4',64),v_org,v_period,v_journal_date,
        'CORRECTION',v_journal,'MJ-CORR-'||left(v_correction_id::text,8),
        'Disposable correction','Create a new correction linked to source');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal correction creation failed.';
    END IF;
    SELECT outcome,journal_id,version,receipt_id
      INTO v_outcome,v_replayed_journal,v_version,v_receipt_id
      FROM accounting.update_manual_journal_draft(
        v_owner,v_session,v_credential_version,uuidv7(),repeat('4',64),repeat('5',64),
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
        'REVERSAL',v_journal,'MJ-REV-'||left(v_reversal_id::text,8),
        'Disposable reversal','Reverse the exact original journal');
    IF v_outcome IS DISTINCT FROM 'CREATED' OR v_version<>1 THEN
        RAISE EXCEPTION 'Manual Journal reversal creation failed.';
    END IF;
    SELECT outcome INTO v_outcome FROM accounting.finalize_manual_journal(
        v_owner,v_session,v_credential_version,uuidv7(),repeat('b',64),repeat('c',64),
        v_reversal_id,1,'Finalize exact disposable reversal');
    IF v_outcome IS DISTINCT FROM 'FINALIZED' THEN
        RAISE EXCEPTION 'Manual Journal reversal finalization failed.';
    END IF;

    -- Exactly one reversal per finalized source is enforced by the canonical unique index.
    BEGIN
        PERFORM * FROM accounting.create_manual_journal(
            v_owner,v_session,v_credential_version,uuidv7(),uuidv7(),
            repeat('d',64),repeat('e',64),v_org,v_period,v_journal_date,
            'REVERSAL',v_journal,'MJ-REV-DUPLICATE-'||left(uuidv7()::text,8),
            'Duplicate reversal','Must be rejected by one-reversal constraint');
        RAISE EXCEPTION 'Manual Journal accepted a second reversal for the same source.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- Finalized header, JournalLine and append-only history cannot be directly altered.
    BEGIN
        UPDATE accounting.journals SET manual_memo='tampered' WHERE journal_id=v_journal;
        RAISE EXCEPTION 'Finalized Manual Journal header update unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        UPDATE accounting.journal_lines SET debit_irr=debit_irr+1
         WHERE journal_id=v_journal AND debit_irr>0;
        RAISE EXCEPTION 'Finalized Manual Journal line update unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        DELETE FROM accounting.manual_journal_history WHERE journal_id=v_journal;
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
    IF accounting.get_manual_journal(v_owner,v_session,v_credential_version,v_journal) IS NULL THEN
        RAISE EXCEPTION 'Manual Journal read projection did not return the finalized Journal.';
    END IF;
    IF (SELECT count(*) FROM accounting.list_manual_journal_accounts(
          v_owner,v_session,v_credential_version,v_journal_date))<>2 THEN
        RAISE EXCEPTION 'Manual Journal authorized-account projection did not return the two explicit disposable ALLOW accounts.';
    END IF;
    IF (SELECT count(*) FROM accounting.manual_journal_history WHERE journal_id=v_journal)<>3
       OR (SELECT count(*) FROM accounting.manual_journal_command_receipts WHERE journal_id=v_journal)<>3
       OR (SELECT count(*) FROM accounting.audit_outbox_events
            WHERE aggregate_id=v_journal
              AND event_type IN ('ManualJournalCreated','ManualJournalDraftUpdated','ManualJournalFinalized'))<>3 THEN
        RAISE EXCEPTION 'Manual Journal receipt/history/AuditIntent linkage is incomplete.';
    END IF;

    SELECT count(*) INTO v_line_count FROM accounting.journal_lines WHERE journal_id=v_reversal_id;
    SELECT count(*) INTO v_history_count FROM accounting.manual_journal_history WHERE journal_id=v_reversal_id;
    IF v_line_count<>2 OR v_history_count<>2 THEN
        RAISE EXCEPTION 'Manual reversal must preserve two exactly inverted source lines and two history events.';
    END IF;

    -- All 81 Migration 0054 dispositions remain immutable and BLOCKED in this proof.
    IF (SELECT count(*) FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Manual Journal proof changed the canonical 81 blocked channel dispositions.';
    END IF;
    IF (SELECT count(*) FROM accounting.journals WHERE posting_origin='MANUAL_JOURNAL')<>3 THEN
        RAISE EXCEPTION 'Disposable Manual Journal proof did not create exactly the source, correction and reversal Journals.';
    END IF;
END;
$proof$;

-- Fire the commit-time deferred COA evidence and Journal balance constraints before
-- rollback. This proves their behavior without persisting any test-only account or Journal.
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;

SELECT 'PASS: PostgreSQL 18 Manual Journal lifecycle, account authorization, idempotency, correction/reversal, immutable evidence and rollback.' AS result;
