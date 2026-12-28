-- Migration 0055/0056 FiscalPeriod lifecycle: PostgreSQL 18 disposable proof.
-- Executed only by the run-scoped CI database. All inserted fixtures are disposable.
DO $guard$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing FiscalPeriod lifecycle proof outside a marked disposable database.';
    END IF;
END;
$guard$;

CREATE TEMP TABLE fiscal_period_proof_ids (
    key text PRIMARY KEY,
    value uuid NOT NULL
) ON COMMIT PRESERVE ROWS;

DO $proof$
DECLARE
    v_org uuid:=uuidv7();
    v_install uuid:=uuidv7();
    v_setup uuid:=uuidv7();
    v_existing_org uuid;
    v_existing_install uuid;
    v_bound_owner uuid;
    v_bound_setup uuid;
    v_branch uuid;
    v_other_org uuid:=uuidv7();
    v_foreign_period uuid:=uuidv7();
    v_initial_period uuid:=uuidv7();
    v_accountant uuid:=uuidv7();
    v_owner uuid:=uuidv7();
    v_viewer uuid:=uuidv7();
    v_accountant_session uuid:=uuidv7();
    v_owner_session uuid:=uuidv7();
    v_viewer_session uuid:=uuidv7();
    v_period_1430 uuid:=uuidv7();
    v_period_1431 uuid:=uuidv7();
    v_period_1432 uuid:=uuidv7();
    v_period_1433 uuid:=uuidv7();
    v_period_1434 uuid:=uuidv7();
    v_request uuid:=uuidv7();
    v_request_reject uuid:=uuidv7();
    v_doc uuid;
    v_audit uuid;
    v_journal uuid;
    v_finalization_audit uuid;
    v_journal_finalization_rejected boolean:=false;
    v_document_finalization_rejected boolean:=false;
    v_document_range_finalization_rejected boolean:=false;
    v_out_of_range_document_insert_error text;
    v_document_range_finalization_error text;
    v_journal_finalization_error text;
    v_document_finalization_error text;
    v_outcome text;
    v_version bigint;
    v_status text;
    v_control integer;
    v_digest text:=repeat('a',64);
BEGIN
    INSERT INTO fiscal_period_proof_ids VALUES
        ('organization',v_org),('accountant',v_accountant),('owner',v_owner),
        ('accountant_session',v_accountant_session),('owner_session',v_owner_session),
        ('period_race_insert',v_period_1433),('period_race_close',v_period_1434);

    INSERT INTO identity.accounts
        (account_id,login_name,login_name_normalized,password_hash,password_hash_version,
         must_change_password,is_enabled,is_bootstrap_account,credential_version,
         failed_attempt_count,created_at_utc,updated_at_utc)
    VALUES
        (v_accountant,'fp_proof_accountant','FP_PROOF_ACCOUNTANT','proof-hash',1,
         FALSE,TRUE,FALSE,1,0,clock_timestamp(),clock_timestamp()),
        (v_owner,'fp_proof_owner','FP_PROOF_OWNER','proof-hash',1,
         FALSE,TRUE,FALSE,1,0,clock_timestamp(),clock_timestamp()),
        (v_viewer,'fp_proof_viewer','FP_PROOF_VIEWER','proof-hash',1,
         FALSE,TRUE,FALSE,1,0,clock_timestamp(),clock_timestamp());

    -- Resolve the actual disposable Organization root (the schema is a singleton,
    -- but the Accounting period ledger also contains isolated synthetic OrgIds in
    -- unrelated integration proofs). Never derive product scope from ledger row counts.
    SELECT organization_id,installation_id INTO v_existing_org,v_existing_install
      FROM organization.organizations
     WHERE status_code='ACTIVE'
     ORDER BY created_at_utc,organization_id
     LIMIT 1;
    IF FOUND THEN
        v_org:=v_existing_org;
        v_install:=v_existing_install;
    ELSE
        IF EXISTS (SELECT 1 FROM organization.organizations) THEN
            RAISE EXCEPTION 'FiscalPeriod proof found an existing but inactive Organization singleton.';
        END IF;
        INSERT INTO organization.organizations
            (organization_id,installation_id,status_code,row_version,created_at_utc,
             created_by_account_id,updated_at_utc,updated_by_account_id)
        VALUES(v_org,v_install,'ACTIVE',1,clock_timestamp(),v_owner,clock_timestamp(),v_owner);
    END IF;

    -- Reuse the Installation's real immutable Owner binding when the shared
    -- disposable DB already contains one; otherwise seed the proof Owner binding.
    SELECT account_id,setup_operation_id INTO v_bound_owner,v_bound_setup
      FROM identity.product_owner_bindings
     WHERE installation_id=v_install;
    IF FOUND THEN
        v_owner:=v_bound_owner;
        v_setup:=v_bound_setup;
    ELSE
        INSERT INTO identity.product_owner_bindings(installation_id,account_id,setup_operation_id,bound_at_utc)
        VALUES(v_install,v_owner,v_setup,clock_timestamp());
    END IF;

    SELECT branch_id INTO v_branch
      FROM organization.branches
     WHERE organization_id=v_org AND lifecycle_state='ACTIVE'
     ORDER BY created_at_utc,branch_id
     LIMIT 1;
    IF NOT FOUND THEN
        v_branch:=uuidv7();
        INSERT INTO organization.branches
            (branch_id,organization_id,branch_code,branch_name,lifecycle_state,row_version,
             created_at_utc,created_by_account_id,updated_at_utc,updated_by_account_id)
        VALUES(v_branch,v_org,'FP-PROOF-'||left(v_branch::text,8),'FiscalPeriod proof branch',
               'ACTIVE',1,clock_timestamp(),v_owner,clock_timestamp(),v_owner);
    END IF;

    INSERT INTO organization.account_branch_assignments
        (assignment_id,account_id,branch_id,lifecycle_state,row_version,assigned_at_utc,
         assigned_by_account_id,assignment_reason,correlation_id,revoked_at_utc,
         revoked_by_account_id,revocation_reason)
    VALUES(uuidv7(),v_accountant,v_branch,'ACTIVE',1,clock_timestamp(),v_owner,
           'FiscalPeriod lifecycle disposable proof',uuidv7(),NULL,NULL,NULL);

    IF accounting.resolve_actor_organization_id(v_accountant) IS DISTINCT FROM v_org
       OR accounting.resolve_actor_organization_id(v_owner) IS DISTINCT FROM v_org THEN
        RAISE EXCEPTION 'FiscalPeriod Organization resolver did not bind Accountant and Owner to the active shop.';
    END IF;
    BEGIN
        PERFORM accounting.resolve_actor_organization_id(v_viewer);
        RAISE EXCEPTION 'An unassigned Viewer resolved an Accounting Organization.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    INSERT INTO identity.account_roles(account_id,role_id,assigned_at_utc,assigned_by_account_id,assignment_reason)
    SELECT v_accountant,r.role_id,clock_timestamp(),v_owner,'FiscalPeriod disposable acceptance'
      FROM identity.roles r WHERE r.role_key='accountant';
    INSERT INTO identity.account_roles(account_id,role_id,assigned_at_utc,assigned_by_account_id,assignment_reason)
    SELECT v_viewer,r.role_id,clock_timestamp(),v_owner,'FiscalPeriod disposable acceptance'
      FROM identity.roles r WHERE r.role_key='viewer';

    INSERT INTO identity.sessions
        (session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,
         lease_expires_at_utc,credential_version_at_issue,client_instance_id)
    VALUES
        (v_accountant_session,v_accountant,decode(repeat('41',32),'hex'),
         clock_timestamp(),clock_timestamp(),clock_timestamp()+interval '10 minutes',1,uuidv7()),
        (v_owner_session,v_owner,decode(repeat('42',32),'hex'),
         clock_timestamp(),clock_timestamp(),clock_timestamp()+interval '10 minutes',1,uuidv7()),
        (v_viewer_session,v_viewer,decode(repeat('43',32),'hex'),
         clock_timestamp(),clock_timestamp(),clock_timestamp()+interval '10 minutes',1,uuidv7());

    -- The Accountant can request with finance.period.close; only the immutable
    -- Product Owner binding can approve or reject with finance.period.reopen.
    -- Adversarial proof: a live Viewer session with explicit account-level Allow
    -- grants still cannot cross the Accountant/Owner Role boundary.
    INSERT INTO identity.account_permission_grants
        (account_permission_grant_id,account_id,permission_id,effect,scope_kind,scope_id,
         granted_by_account_id,grant_reason)
    SELECT uuidv7(),v_viewer,p.permission_id,'allow','global',NULL,v_owner,
           'Negative proof: User Grant cannot override FiscalPeriod Role boundaries'
      FROM identity.permissions p
     WHERE p.permission_key IN ('finance.period.create','finance.period.close','finance.period.reopen');

    IF NOT identity.has_live_account_permission(v_viewer,v_viewer_session,1,'finance.period.create')
       OR NOT identity.has_live_account_permission(v_viewer,v_viewer_session,1,'finance.period.close')
       OR NOT identity.has_live_account_permission(v_viewer,v_viewer_session,1,'finance.period.reopen') THEN
        RAISE EXCEPTION 'The adversarial Viewer fixture did not receive its explicit User Grants.';
    END IF;
    -- A synthetic Accounting period from another OrgId must not influence the
    -- active shop's fiscal-year sequence and cannot be mutated by this Accountant.
    INSERT INTO accounting.fiscal_periods
        (period_id,organization_id,starts_on,ends_on,status,version)
    VALUES(v_foreign_period,v_other_org,DATE '2090-03-21',DATE '2091-03-20','Open',1);

    -- Simulate the immutable first-run wizard pair. The receipt trigger must create
    -- the initial CREATED history and AuditIntent exactly once.
    INSERT INTO accounting.fiscal_periods
        (period_id,organization_id,starts_on,ends_on,status,version)
    VALUES(v_initial_period,v_org,DATE '2050-03-21',DATE '2051-03-20','Open',1);
    INSERT INTO accounting.initial_fiscal_period_receipts
        (setup_operation_id,installation_id,organization_id,period_id,
         payload_fingerprint_version,payload_fingerprint)
    VALUES(v_setup,v_install,v_org,v_initial_period,1,decode(repeat('51',32),'hex'));

    IF NOT EXISTS (
        SELECT 1 FROM accounting.period_transition_events
         WHERE period_id=v_initial_period AND event_type='CREATED' AND aggregate_version=1
           AND requested_by_actor_reference='system:first-run'
    ) THEN
        RAISE EXCEPTION 'Initial Wizard period was not included in append-only lifecycle history.';
    END IF;

    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),v_foreign_period,1,
            repeat('2',64),'Cross-Organization period scope must be rejected',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'Accountant closed a FiscalPeriod outside their active Organization assignment.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Create the next non-overlapping Jalali year through the authenticated SQL command.
    SELECT outcome INTO v_outcome
      FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1430,1430,
        DATE '2051-03-21',DATE '2052-03-19',v_digest,
        'Create next fiscal year from the Persian calendar');
    IF v_outcome IS DISTINCT FROM 'CREATED' THEN
        RAISE EXCEPTION 'Expected CREATED, received %.',v_outcome;
    END IF;

    -- SQL callers cannot bypass Jalali-year validation with NULL (PL/pgSQL IF
    -- conditions that evaluate NULL are not entered).
    BEGIN
        PERFORM outcome FROM accounting.create_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),uuidv7(),NULL::integer,
            DATE '2052-03-20',DATE '2053-03-19',repeat('c',64),'NULL Jalali year must be rejected');
        RAISE EXCEPTION 'FiscalPeriod create accepted a NULL Jalali year.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    -- Command replay must return the same period without a second history row.
    SELECT command_id INTO STRICT v_setup
      FROM accounting.period_command_receipts
     WHERE period_id=v_period_1430 AND operation='CREATE';
    SELECT request_sha256 INTO STRICT v_digest
      FROM accounting.period_command_receipts WHERE command_id=v_setup;
    SELECT outcome INTO v_outcome
      FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,v_setup,v_period_1430,1430,
        DATE '2051-03-21',DATE '2052-03-19',v_digest,
        'Create next fiscal year from the Persian calendar');
    IF v_outcome IS DISTINCT FROM 'REPLAYED' THEN
        RAISE EXCEPTION 'Create replay did not return REPLAYED.';
    END IF;

    -- The Viewer has a live explicit Allow, but cannot create without the Accountant Role.
    BEGIN
        PERFORM outcome FROM accounting.create_fiscal_period(
            v_viewer,v_viewer_session,1,uuidv7(),uuidv7(),1431,
            DATE '2052-03-20',DATE '2053-03-19',repeat('b',64),'Role boundary create proof');
        RAISE EXCEPTION 'Viewer User Grant bypassed the Accountant create boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- A valid, non-overlapping range with a one-day gap is not a valid next fiscal year.
    BEGIN
        PERFORM outcome FROM accounting.create_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),uuidv7(),1431,
            DATE '2052-03-21',DATE '2053-03-20',repeat('c',64),'A gap between fiscal years must fail');
        RAISE EXCEPTION 'FiscalPeriod create unexpectedly accepted a gap after the preceding fiscal year.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- An overlapping range is rejected by the date-ordering / exclusion boundary.
    BEGIN
        PERFORM outcome FROM accounting.create_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),uuidv7(),1430,
            DATE '2052-03-19',DATE '2053-03-18',repeat('c',64),'Overlapping range must fail');
        RAISE EXCEPTION 'Overlapping FiscalPeriod range unexpectedly committed.';
    EXCEPTION WHEN check_violation OR exclusion_violation THEN
        NULL;
    END;

    -- Create the additional periods used by independent close and concurrency proofs.
    PERFORM outcome FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1431,1431,
        DATE '2052-03-20',DATE '2053-03-19',repeat('d',64),'Pending-document gate proof');
    PERFORM outcome FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1432,1432,
        DATE '2053-03-20',DATE '2054-03-20',repeat('e',64),'Eight-control gate proof');
    PERFORM outcome FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1433,1433,
        DATE '2054-03-21',DATE '2055-03-20',repeat('f',64),'Concurrent draft insertion race proof');
    PERFORM outcome FROM accounting.create_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1434,1434,
        DATE '2055-03-21',DATE '2056-03-20',repeat('0',64),'Concurrent close first race proof');

    -- A Viewer with an explicit close User Grant cannot close outside the approved Role set.
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_viewer,v_viewer_session,1,uuidv7(),v_period_1432,1,
            repeat('0',64),'Role boundary close proof',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'Viewer User Grant bypassed the Accountant close boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- NULL is not a positive close attestation; reject it at the command boundary.
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),v_period_1432,1,
            repeat('1',64),'NULL close control must be rejected',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,NULL::boolean);
        RAISE EXCEPTION 'FiscalPeriod close accepted a NULL eighth control.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- A NULL expected version must never disable optimistic concurrency.
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),v_period_1432,NULL::bigint,
            repeat('1',64),'NULL close version must be rejected',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'FiscalPeriod close accepted a NULL ExpectedVersion.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Each of the eight attestations is independently mandatory.
    FOR v_control IN 1..8 LOOP
        BEGIN
            PERFORM outcome FROM accounting.close_fiscal_period(
                v_accountant,v_accountant_session,1,uuidv7(),v_period_1432,1,
                repeat('1',64),'One required close control is false',
                v_control<>1,v_control<>2,v_control<>3,v_control<>4,
                v_control<>5,v_control<>6,v_control<>7,v_control<>8);
            RAISE EXCEPTION 'FiscalPeriod closed while close control % was false.',v_control;
        EXCEPTION WHEN check_violation THEN
            NULL;
        END;
    END LOOP;

    -- A Draft opening-balance document is an authoritative pending-document blocker.
    v_doc:=uuidv7(); v_audit:=uuidv7();
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
    VALUES(v_audit,'OpeningBalanceDocumentCreated',v_doc,1,v_accountant::text,uuidv7()::text,
           jsonb_build_object('proof','draft close block'));
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_audit);
    INSERT INTO accounting.opening_balance_documents
        (document_id,organization_id,fiscal_period_id,document_kind,document_date,
         source_document_reference,status,created_by,created_audit_intent_id)
    VALUES(v_doc,v_org,v_period_1431,'OPENING',DATE '2052-04-01',
           'FP-PROOF-DRAFT-1407','DRAFT',v_accountant::text,v_audit);
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),v_period_1431,1,
            repeat('2',64),'Draft Journal/document blocks close',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'FiscalPeriod closed despite a Draft opening-balance document.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Close is a versioned transition with a receipt and same-transaction AuditIntent.
    SELECT outcome INTO v_outcome
      FROM accounting.close_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1430,1,
        repeat('3',64),'Month/year close acceptance',
        TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
    IF v_outcome IS DISTINCT FROM 'CLOSED' THEN RAISE EXCEPTION 'Expected CLOSED, received %.',v_outcome; END IF;
    SELECT status,version INTO v_status,v_version
      FROM accounting.fiscal_periods WHERE period_id=v_period_1430;
    IF v_status<>'Closed' OR v_version<>2 THEN
        RAISE EXCEPTION 'Close did not persist Closed/version 2: %/%.',v_status,v_version;
    END IF;

    -- Stale expected versions are rejected.
    BEGIN
        PERFORM outcome FROM accounting.close_fiscal_period(
            v_accountant,v_accountant_session,1,uuidv7(),v_period_1430,1,
            repeat('4',64),'Stale version must fail',
            TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
        RAISE EXCEPTION 'Stale FiscalPeriod version unexpectedly succeeded.';
    EXCEPTION WHEN serialization_failure THEN
        NULL;
    END;

    -- A NULL expected version must be rejected at the request command boundary.
    BEGIN
        PERFORM outcome FROM accounting.request_fiscal_period_reopen(
            v_accountant,v_accountant_session,1,uuidv7(),uuidv7(),v_period_1430,NULL::bigint,
            repeat('d',64),'NULL reopen version must be rejected');
        RAISE EXCEPTION 'FiscalPeriod reopen request accepted a NULL ExpectedVersion.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    -- The immutable Owner is the sole approver and may not create a request that
    -- would require that same identity to approve itself.
    BEGIN
        PERFORM outcome FROM accounting.request_fiscal_period_reopen(
            v_owner,v_owner_session,1,uuidv7(),uuidv7(),v_period_1430,2,
            repeat('d',64),'Owner cannot maker-check its own reopen');
        RAISE EXCEPTION 'Product Owner unexpectedly created a self-approvable reopen request.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- A Viewer with a live explicit close Allow still cannot become a maker.
    BEGIN
        PERFORM outcome FROM accounting.request_fiscal_period_reopen(
            v_viewer,v_viewer_session,1,uuidv7(),uuidv7(),v_period_1430,2,
            repeat('4',64),'Viewer User Grant cannot request reopen');
        RAISE EXCEPTION 'Viewer User Grant bypassed the Accountant reopen-request boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Reopen request maker is distinct from the Owner-only approver.
    SELECT outcome INTO v_outcome
      FROM accounting.request_fiscal_period_reopen(
        v_accountant,v_accountant_session,1,uuidv7(),v_request,v_period_1430,2,
        repeat('5',64),'Reopen requires an independent Owner approval');
    IF v_outcome IS DISTINCT FROM 'REQUESTED' THEN RAISE EXCEPTION 'Expected REQUESTED, received %.',v_outcome; END IF;

    -- A live Viewer User Grant still cannot impersonate the immutable Owner approver.
    BEGIN
        PERFORM outcome FROM accounting.approve_fiscal_period_reopen(
            v_viewer,v_viewer_session,1,uuidv7(),v_request,
            repeat('6',64),'Viewer attempts Owner-only approval');
        RAISE EXCEPTION 'Viewer User Grant bypassed the immutable Owner approval boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    SELECT outcome INTO v_outcome
      FROM accounting.approve_fiscal_period_reopen(
        v_owner,v_owner_session,1,uuidv7(),v_request,
        repeat('7',64),'Independent Owner approval');
    IF v_outcome IS DISTINCT FROM 'REOPENED' THEN RAISE EXCEPTION 'Expected REOPENED, received %.',v_outcome; END IF;
    SELECT status,version INTO v_status,v_version
      FROM accounting.fiscal_periods WHERE period_id=v_period_1430;
    IF v_status<>'Open' OR v_version<>3 THEN
        RAISE EXCEPTION 'Independent reopen did not persist Open/version 3: %/%.',v_status,v_version;
    END IF;

    -- Re-close and record a subsequent rejection without changing the period state.
    PERFORM outcome FROM accounting.close_fiscal_period(
        v_accountant,v_accountant_session,1,uuidv7(),v_period_1430,3,
        repeat('8',64),'Re-close for rejection proof',
        TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
    SELECT outcome INTO v_outcome
      FROM accounting.request_fiscal_period_reopen(
        v_accountant,v_accountant_session,1,uuidv7(),v_request_reject,v_period_1430,4,
        repeat('9',64),'Request to reopen for rejection proof');
    IF v_outcome IS DISTINCT FROM 'REQUESTED' THEN RAISE EXCEPTION 'Expected second REQUESTED, received %.',v_outcome; END IF;
    -- The same Viewer User Grant cannot reject an Owner-only reopen request.
    BEGIN
        PERFORM outcome FROM accounting.reject_fiscal_period_reopen(
            v_viewer,v_viewer_session,1,uuidv7(),v_request_reject,
            repeat('b',64),'Viewer attempts Owner-only rejection');
        RAISE EXCEPTION 'Viewer User Grant bypassed the immutable Owner rejection boundary.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    SELECT outcome INTO v_outcome
      FROM accounting.reject_fiscal_period_reopen(
        v_owner,v_owner_session,1,uuidv7(),v_request_reject,
        repeat('a',64),'Independent Owner rejection');
    IF v_outcome IS DISTINCT FROM 'REJECTED' THEN RAISE EXCEPTION 'Expected REJECTED, received %.',v_outcome; END IF;

    -- Direct status UPDATE and history mutation are blocked outside the command boundary.
    BEGIN
        UPDATE accounting.fiscal_periods SET status='Open' WHERE period_id=v_period_1430;
        RAISE EXCEPTION 'Direct FiscalPeriod UPDATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        UPDATE accounting.period_transition_events SET reason='tampered'
         WHERE period_id=v_period_1430 AND aggregate_version=2;
        RAISE EXCEPTION 'Append-only FiscalPeriod history UPDATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        DELETE FROM accounting.period_transition_events
         WHERE period_id=v_period_1430 AND aggregate_version=2;
        RAISE EXCEPTION 'Append-only FiscalPeriod history DELETE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        TRUNCATE accounting.period_transition_events;
        RAISE EXCEPTION 'Append-only FiscalPeriod history TRUNCATE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
    BEGIN
        DELETE FROM accounting.period_command_receipts
         WHERE command_id IN (SELECT command_id FROM accounting.period_transition_events
                               WHERE period_id=v_period_1430);
        RAISE EXCEPTION 'FiscalPeriod command receipts DELETE unexpectedly succeeded.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    IF (SELECT count(*) FROM accounting.period_transition_events WHERE period_id=v_period_1430)<>4 THEN
        RAISE EXCEPTION 'FiscalPeriod transition history must contain exactly four versioned events.';
    END IF;
    IF (SELECT count(*) FROM accounting.period_reopen_request_events
         WHERE request_id=v_request AND event_type IN ('REQUESTED','APPROVED'))<>2
       OR (SELECT count(*) FROM accounting.period_reopen_request_events
            WHERE request_id=v_request_reject AND event_type IN ('REQUESTED','REJECTED'))<>2 THEN
        RAISE EXCEPTION 'Append-only reopen request/decision history is incomplete.';
    END IF;

    -- A Closed period rejects every new opening-balance document at the database boundary.
    v_doc:=uuidv7(); v_audit:=uuidv7();
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
    VALUES(v_audit,'OpeningBalanceDocumentCreated',v_doc,1,v_accountant::text,uuidv7()::text,
           jsonb_build_object('proof','closed period write rejection'));
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_audit);
    BEGIN
        INSERT INTO accounting.opening_balance_documents
            (document_id,organization_id,fiscal_period_id,document_kind,document_date,
             source_document_reference,status,created_by,created_audit_intent_id)
        VALUES(v_doc,v_org,v_period_1430,'OPENING',DATE '2051-04-01',
               'FP-PROOF-CLOSED-1406','DRAFT',v_accountant::text,v_audit);
        RAISE EXCEPTION 'Draft document unexpectedly inserted into a Closed FiscalPeriod.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Open status alone is not sufficient: the day after the inclusive end is
    -- rejected by the database when a new Opening Balance document is registered.
    BEGIN
        v_doc:=uuidv7(); v_audit:=uuidv7();
        INSERT INTO accounting.audit_outbox_events
            (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
        VALUES(v_audit,'OpeningBalanceDocumentCreated',v_doc,1,v_accountant::text,uuidv7()::text,
               jsonb_build_object('proof','OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_INSERT'));
        INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_audit);
        INSERT INTO accounting.opening_balance_documents
            (document_id,organization_id,fiscal_period_id,document_kind,document_date,
             source_document_reference,status,created_by,created_audit_intent_id)
        VALUES(v_doc,v_org,v_period_1432,'OPENING',DATE '2054-03-21',
               'FP-PROOF-OPEN-OUT-OF-RANGE-'||v_doc::text,'DRAFT',v_accountant::text,v_audit);
        RAISE EXCEPTION 'OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_INSERT unexpectedly succeeded.';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_out_of_range_document_insert_error = MESSAGE_TEXT;
    END;
    IF v_out_of_range_document_insert_error NOT LIKE '%Opening-balance document date is outside its FiscalPeriod%' THEN
        RAISE EXCEPTION 'An Open FiscalPeriod accepted a document with an out-of-range date: %.',
            v_out_of_range_document_insert_error;
    END IF;

    -- Both legacy draft-insert entry points must now retain a strong row lock.
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
         WHERE p.oid='accounting.opening_balance_guard_document_insert()'::regprocedure
           AND position('FOR UPDATE' IN upper(pg_catalog.pg_get_functiondef(p.oid)))>0
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
         WHERE p.oid='accounting.opening_balance_guard_journal_insert()'::regprocedure
           AND position('FOR UPDATE' IN upper(pg_catalog.pg_get_functiondef(p.oid)))>0
    ) THEN
        RAISE EXCEPTION 'Both opening-balance and journal draft inserts must use the strong FiscalPeriod row lock.';
    END IF;

    -- Finalization is an independent Draft -> Finalized command. Both the
    -- Journal and its source Opening Balance document remain guarded by Open-period
    -- validation; the Journal takes the same strong period row lock as Close.
    IF position('FOR UPDATE' IN upper(pg_catalog.pg_get_functiondef(
           'accounting.opening_balance_guard_journal_update()'::regprocedure)))=0
       OR position('v_period_status IS DISTINCT FROM ''Open''' IN
           pg_catalog.pg_get_functiondef('accounting.opening_balance_guard_journal_update()'::regprocedure))=0
       OR position('v_journal_status IS DISTINCT FROM ''FINALIZED''' IN
           pg_catalog.pg_get_functiondef('accounting.opening_balance_guard_document_update()'::regprocedure))=0
       OR position('OLD.status <> ''DRAFT'' OR NEW.status <> ''FINALIZED''' IN
           pg_catalog.pg_get_functiondef('accounting.opening_balance_guard_document_update()'::regprocedure))=0 THEN
        RAISE EXCEPTION 'Opening Balance Journal/document finalization must remain one-way and locked to an Open FiscalPeriod.';
    END IF;

    BEGIN
    -- Closed-period journal finalization proof. A superuser seeds an otherwise
    -- unreachable legacy Draft fixture in this marked disposable database only;
    -- both production insert guards are immediately restored before finalization.
    v_doc:=uuidv7(); v_journal:=uuidv7(); v_audit:=uuidv7(); v_finalization_audit:=uuidv7();
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
    VALUES(v_audit,'OpeningBalanceDocumentCreated',v_doc,1,v_accountant::text,uuidv7()::text,
           jsonb_build_object('proof','closed period finalization negative fixture'));
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_audit);

    EXECUTE 'ALTER TABLE accounting.opening_balance_documents DISABLE TRIGGER tr_opening_balance_document_insert';
    INSERT INTO accounting.opening_balance_documents
        (document_id,organization_id,fiscal_period_id,document_kind,document_date,
         source_document_reference,status,created_by,created_audit_intent_id)
    VALUES(v_doc,v_org,v_period_1430,'OPENING',DATE '2051-04-02',
           'FP-PROOF-CLOSED-FINALIZE-'||v_doc::text,'DRAFT',v_accountant::text,v_audit);
    EXECUTE 'ALTER TABLE accounting.opening_balance_documents ENABLE TRIGGER tr_opening_balance_document_insert';

    EXECUTE 'ALTER TABLE accounting.journals DISABLE TRIGGER tr_accounting_journal_insert';
    INSERT INTO accounting.journals
        (journal_id,source_document_id,organization_id,fiscal_period_id,journal_date,
         journal_kind,idempotency_key,payload_sha256,status,created_by,created_audit_intent_id)
    VALUES(v_journal,v_doc,v_org,v_period_1430,DATE '2051-04-02',
           'OPENING',repeat('d',64),repeat('e',64),'DRAFT',v_accountant::text,v_audit);
    EXECUTE 'ALTER TABLE accounting.journals ENABLE TRIGGER tr_accounting_journal_insert';

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
    VALUES(v_finalization_audit,'OpeningBalanceDocumentFinalized',v_doc,2,v_accountant::text,uuidv7()::text,
           jsonb_build_object('proof','closed period finalization must be rejected'));
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_finalization_audit);

    BEGIN
        UPDATE accounting.journals
           SET status='FINALIZED',finalized_by=v_accountant::text,
               finalized_at_utc=clock_timestamp(),finalized_audit_intent_id=v_finalization_audit,
               version=2
         WHERE journal_id=v_journal;
        RAISE EXCEPTION 'A Draft Journal was finalized inside a Closed FiscalPeriod.';
    EXCEPTION WHEN check_violation THEN
        v_journal_finalization_rejected:=true;
        GET STACKED DIAGNOSTICS v_journal_finalization_error = MESSAGE_TEXT;
    END;
    IF NOT v_journal_finalization_rejected
       OR v_journal_finalization_error NOT LIKE '%Journal cannot finalize outside an Open FiscalPeriod%'
       OR (SELECT status FROM accounting.journals WHERE journal_id=v_journal)<>'DRAFT' THEN
        RAISE EXCEPTION 'Closed-period Journal finalization was not rejected by its PostgreSQL period guard: %.',v_journal_finalization_error;
    END IF;

    -- Isolate the document's own period guard: simulate an invalid legacy
    -- FINALIZED Journal in this disposable database, bypassing only its update
    -- trigger. The document trigger must reject it directly because the period is
    -- Closed, not merely because the Journal is Draft.
    EXECUTE 'ALTER TABLE accounting.journals DISABLE TRIGGER tr_accounting_journal_update';
    UPDATE accounting.journals
       SET status='FINALIZED',finalized_by=v_accountant::text,
           finalized_at_utc=clock_timestamp(),finalized_audit_intent_id=v_finalization_audit,
           version=2
     WHERE journal_id=v_journal;
    EXECUTE 'ALTER TABLE accounting.journals ENABLE TRIGGER tr_accounting_journal_update';
    IF (SELECT status FROM accounting.journals WHERE journal_id=v_journal)<>'FINALIZED' THEN
        RAISE EXCEPTION 'Disposable closed-period fixture could not establish a legacy finalized Journal.';
    END IF;

    BEGIN
        UPDATE accounting.opening_balance_documents
           SET status='FINALIZED',finalized_by=v_accountant::text,
               finalized_at_utc=clock_timestamp(),finalized_audit_intent_id=v_finalization_audit,
               version=2
         WHERE document_id=v_doc;
        RAISE EXCEPTION 'An Opening Balance document finalized inside a Closed FiscalPeriod.';
    EXCEPTION WHEN check_violation THEN
        v_document_finalization_rejected:=true;
        GET STACKED DIAGNOSTICS v_document_finalization_error = MESSAGE_TEXT;
    END;
    IF NOT v_document_finalization_rejected
       OR v_document_finalization_error NOT LIKE '%Opening-balance document cannot finalize outside an Open FiscalPeriod%'
       OR (SELECT status FROM accounting.opening_balance_documents WHERE document_id=v_doc)<>'DRAFT'
       OR (SELECT status FROM accounting.journals WHERE journal_id=v_journal)<>'FINALIZED' THEN
        RAISE EXCEPTION 'Closed-period Opening Balance document finalization was not rejected by its own PostgreSQL period guard: %.',v_document_finalization_error;
    END IF;

     -- Prove the document finalization guard checks the inclusive date range
     -- even if the FiscalPeriod status is still Open. Bypass only the insert/update
     -- guards to seed a legacy-invalid Draft+Finalized-Journal fixture in this
     -- disposable database, then restore every trigger before attempting finalization.
     v_doc:=uuidv7(); v_journal:=uuidv7(); v_audit:=uuidv7(); v_finalization_audit:=uuidv7();
     INSERT INTO accounting.audit_outbox_events
         (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
     VALUES(v_audit,'OpeningBalanceDocumentCreated',v_doc,1,v_accountant::text,uuidv7()::text,
            jsonb_build_object('proof','out-of-range open-period finalization negative fixture'));
     INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_audit);

     EXECUTE 'ALTER TABLE accounting.opening_balance_documents DISABLE TRIGGER tr_opening_balance_document_insert';
     INSERT INTO accounting.opening_balance_documents
         (document_id,organization_id,fiscal_period_id,document_kind,document_date,
          source_document_reference,status,created_by,created_audit_intent_id)
     VALUES(v_doc,v_org,v_period_1432,'OPENING',DATE '2054-03-21',
            'FP-PROOF-OPEN-OUT-OF-RANGE-FINALIZE-'||v_doc::text,'DRAFT',v_accountant::text,v_audit);
     EXECUTE 'ALTER TABLE accounting.opening_balance_documents ENABLE TRIGGER tr_opening_balance_document_insert';

     EXECUTE 'ALTER TABLE accounting.journals DISABLE TRIGGER tr_accounting_journal_insert';
     INSERT INTO accounting.journals
         (journal_id,source_document_id,organization_id,fiscal_period_id,journal_date,
          journal_kind,idempotency_key,payload_sha256,status,created_by,created_audit_intent_id)
     VALUES(v_journal,v_doc,v_org,v_period_1432,DATE '2054-03-21',
            'OPENING',repeat('f',64),repeat('a',64),'DRAFT',v_accountant::text,v_audit);
     EXECUTE 'ALTER TABLE accounting.journals ENABLE TRIGGER tr_accounting_journal_insert';

     INSERT INTO accounting.audit_outbox_events
         (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
     VALUES(v_finalization_audit,'OpeningBalanceDocumentFinalized',v_doc,2,v_accountant::text,uuidv7()::text,
            jsonb_build_object('proof','OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_FINALIZATION'));
     INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_finalization_audit);

     EXECUTE 'ALTER TABLE accounting.journals DISABLE TRIGGER tr_accounting_journal_update';
     UPDATE accounting.journals
        SET status='FINALIZED',finalized_by=v_accountant::text,
            finalized_at_utc=clock_timestamp(),finalized_audit_intent_id=v_finalization_audit,
            version=2
      WHERE journal_id=v_journal;
     EXECUTE 'ALTER TABLE accounting.journals ENABLE TRIGGER tr_accounting_journal_update';
     IF (SELECT status FROM accounting.journals WHERE journal_id=v_journal)<>'FINALIZED' THEN
         RAISE EXCEPTION 'Disposable out-of-range fixture could not establish a legacy finalized Journal.';
     END IF;

     BEGIN
         UPDATE accounting.opening_balance_documents
            SET status='FINALIZED',finalized_by=v_accountant::text,
                finalized_at_utc=clock_timestamp(),finalized_audit_intent_id=v_finalization_audit,
                version=2
          WHERE document_id=v_doc;
         RAISE EXCEPTION 'OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_FINALIZATION unexpectedly succeeded.';
     EXCEPTION WHEN check_violation THEN
         v_document_range_finalization_rejected:=true;
         GET STACKED DIAGNOSTICS v_document_range_finalization_error = MESSAGE_TEXT;
     END;
     IF NOT v_document_range_finalization_rejected
        OR v_document_range_finalization_error NOT LIKE '%Opening-balance document cannot finalize outside an Open FiscalPeriod%'
        OR (SELECT status FROM accounting.opening_balance_documents WHERE document_id=v_doc)<>'DRAFT'
        OR (SELECT status FROM accounting.journals WHERE journal_id=v_journal)<>'FINALIZED' THEN
         RAISE EXCEPTION 'Out-of-range document finalization in an Open period was not independently rejected: %.',
             v_document_range_finalization_error;
     END IF;

        -- Roll back all fixture rows and temporary trigger-state changes after the
        -- negative assertions pass. This prevents pollution of following integration
        -- tests that assert exact ledger row counts.
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='MDGSM_FP_FINALIZATION_FIXTURE_ROLLBACK';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM IS DISTINCT FROM 'MDGSM_FP_FINALIZATION_FIXTURE_ROLLBACK' THEN
            RAISE;
        END IF;
    END;
    IF NOT v_journal_finalization_rejected OR NOT v_document_finalization_rejected
       OR NOT v_document_range_finalization_rejected THEN
        RAISE EXCEPTION 'Closed-period and Open-period date-boundary finalization negative proofs did not complete.';
    END IF;

    -- Append-only receipts, transition rows and reopen-request decisions reject
    -- all row mutation verbs and table truncation.
    IF (SELECT count(*) FROM pg_catalog.pg_trigger
         WHERE tgrelid IN (
             'accounting.period_command_receipts'::regclass,
             'accounting.period_transition_events'::regclass,
             'accounting.period_reopen_requests'::regclass,
             'accounting.period_reopen_request_events'::regclass)
           AND NOT tgisinternal
           AND (tgtype & 16)=16
           AND (tgtype & 8)=8)<4
       OR (SELECT count(*) FROM pg_catalog.pg_trigger
         WHERE tgrelid IN (
             'accounting.period_command_receipts'::regclass,
             'accounting.period_transition_events'::regclass,
             'accounting.period_reopen_requests'::regclass,
             'accounting.period_reopen_request_events'::regclass)
           AND NOT tgisinternal
           AND (tgtype & 32)=32)<4 THEN
        RAISE EXCEPTION 'FiscalPeriod receipts/history need both UPDATE/DELETE and TRUNCATE guards.';
    END IF;

    -- Persist test principal/race period identifiers for the two-session shell proof.
    INSERT INTO fiscal_period_proof_ids VALUES
        ('accountant_session',v_accountant_session),
        ('period_race_insert',v_period_1433),
        ('period_race_close',v_period_1434)
    ON CONFLICT(key) DO UPDATE SET value=EXCLUDED.value;

    IF NOT EXISTS (SELECT 1 FROM accounting.audit_outbox_events
                    WHERE aggregate_id=v_period_1430 AND event_type='FiscalPeriodClosed')
       OR NOT EXISTS (SELECT 1 FROM accounting.audit_outbox_events
                       WHERE aggregate_id=v_period_1430 AND event_type='FiscalPeriodReopened') THEN
        RAISE EXCEPTION 'FiscalPeriod lifecycle AuditIntent records are missing.';
    END IF;
END;
$proof$;

SET ROLE mdgsm_runtime;
DO $runtime_new_org_first_period$
DECLARE
    v_new_org uuid := uuidv7();
    v_installation uuid := uuidv7();
    v_setup_operation uuid := uuidv7();
    v_period uuid := uuidv7();
    v_second_period uuid := uuidv7();
    v_second_rejected boolean := false;
BEGIN
    INSERT INTO accounting.fiscal_periods
        (period_id,organization_id,starts_on,ends_on,status,version)
    VALUES(v_period,v_new_org,DATE '2040-03-21',DATE '2041-03-19','Open',1);
    INSERT INTO accounting.initial_fiscal_period_receipts
        (setup_operation_id,installation_id,organization_id,period_id,
         payload_fingerprint_version,payload_fingerprint)
    VALUES(v_setup_operation,v_installation,v_new_org,v_period,1,decode(repeat('5e',32),'hex'));

    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id,organization_id,starts_on,ends_on,status,version)
        VALUES(v_second_period,v_new_org,DATE '2041-03-20',DATE '2042-03-19','Open',1);
    EXCEPTION WHEN insufficient_privilege THEN
        v_second_rejected := true;
    END;
    IF NOT v_second_rejected THEN
        RAISE EXCEPTION 'Runtime inserted a second FiscalPeriod for the same Organization outside the lifecycle command.';
    END IF;
END;
$runtime_new_org_first_period$;
RESET ROLE;

SELECT 'PASS: FiscalPeriod create/replay, overlap, eight controls, pending-document block, close/version, independent reopen approval/rejection, append-only history and Closed-period write rejection.' AS result;
SELECT key,value FROM fiscal_period_proof_ids ORDER BY key;
