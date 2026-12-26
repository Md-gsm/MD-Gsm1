\set ON_ERROR_STOP on
DO $proof$
DECLARE
    marker text;
    migration_count bigint;
    approval_table_count bigint;
    receipt_table_count bigint;
    outbox_fk_count bigint;
    outbox_type_count bigint;
    outbox_metadata_count bigint;
    approval_trigger_count bigint;
    receipt_trigger_count bigint;
    public_acl_count bigint;
BEGIN
    SELECT COALESCE(shobj_description(oid, 'pg_database'), '') INTO marker
      FROM pg_database WHERE datname=current_database();
    IF marker NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Migration 0049 proof requires a marked disposable database';
    END IF;

    SELECT count(*) INTO migration_count FROM mdgsm_migration_history
     WHERE migration_version IN (48,49)
       AND migration_name IN (
          '0048_identityaccess_organization_assignment_permissions',
          '0049_organization_account_assignment_approvals_and_audit_outbox'
       );
    IF migration_count <> 2 THEN
        RAISE EXCEPTION 'Migrations 0048/0049 are not both recorded in the migration ledger';
    END IF;

    SELECT count(*) INTO approval_table_count
      FROM information_schema.tables
     WHERE table_schema='organization'
       AND table_name='account_assignment_approval_requests'
       AND table_type='BASE TABLE';
    SELECT count(*) INTO receipt_table_count
      FROM information_schema.tables
     WHERE table_schema='organization'
       AND table_name='account_assignment_command_receipts'
       AND table_type='BASE TABLE';
    IF approval_table_count<>1 OR receipt_table_count<>1 THEN
        RAISE EXCEPTION 'Migration 0049 approval/command receipt tables are incomplete';
    END IF;

    SELECT count(*) INTO outbox_fk_count
      FROM pg_constraint
     WHERE conrelid='organization.audit_outbox_events'::regclass
       AND conname='fk_organization_audit_outbox_first_run_receipt';
    IF outbox_fk_count<>0 THEN
        RAISE EXCEPTION 'Migration 0049 did not remove the first-run-only correlation FK';
    END IF;

    SELECT count(*) INTO outbox_type_count
      FROM pg_constraint
     WHERE conrelid='organization.audit_outbox_events'::regclass
       AND conname='ck_organization_audit_outbox_event_type';
    IF outbox_type_count<>1 OR pg_get_constraintdef((
        SELECT oid FROM pg_constraint
         WHERE conrelid='organization.audit_outbox_events'::regclass
           AND conname='ck_organization_audit_outbox_event_type'
    )) NOT LIKE '%organization.account.assignment.approval.expired%' THEN
        RAISE EXCEPTION 'Migration 0049 accepted AuditSecurity event type check is incomplete';
    END IF;

    SELECT count(*) INTO outbox_metadata_count
      FROM pg_constraint
     WHERE conrelid='organization.audit_outbox_events'::regclass
       AND conname='ck_organization_audit_outbox_metadata'
       AND pg_get_constraintdef(oid) LIKE '%approver_account_id%'
       AND pg_get_constraintdef(oid) LIKE '%organization.account.branch.assignment.created%';
    IF outbox_metadata_count<>1 THEN
        RAISE EXCEPTION 'Migration 0049 exact approver metadata envelope is missing from the source Outbox';
    END IF;

    SELECT count(*) INTO approval_trigger_count
      FROM pg_trigger t
      JOIN pg_class c ON c.oid=t.tgrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='organization'
       AND c.relname='account_assignment_approval_requests'
       AND NOT t.tgisinternal
       AND t.tgname IN (
          'tr_organization_assignment_approval_request_guard',
          'tr_organization_assignment_approval_request_no_truncate'
       );
    SELECT count(*) INTO receipt_trigger_count
      FROM pg_trigger t
      JOIN pg_class c ON c.oid=t.tgrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='organization'
       AND c.relname='account_assignment_command_receipts'
       AND NOT t.tgisinternal
       AND t.tgname IN (
          'tr_organization_assignment_command_receipts_immutable',
          'tr_organization_assignment_command_receipts_no_truncate'
       );
    IF approval_trigger_count<>2 OR receipt_trigger_count<>2 THEN
        RAISE EXCEPTION 'Migration 0049 append-only/state-transition triggers are incomplete';
    END IF;

    SELECT count(*) INTO public_acl_count
      FROM pg_class c
      JOIN pg_namespace n ON n.oid=c.relnamespace
      CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) acl
     WHERE n.nspname='organization'
       AND c.relname IN ('account_assignment_approval_requests','account_assignment_command_receipts')
       AND acl.grantee=0;
    IF public_acl_count<>0 THEN
        RAISE EXCEPTION 'Migration 0049 grants new approval/receipt tables to PUBLIC';
    END IF;

    IF pg_get_functiondef('organization.guard_first_run_audit_outbox_event()'::regprocedure)
       NOT LIKE '%organization.account.assignment.approval.requested%'
       OR pg_get_functiondef('organization.guard_first_run_audit_outbox_event()'::regprocedure)
          NOT LIKE '%organization.account.assignment.approval.expired%' THEN
        RAISE EXCEPTION 'Migration 0049 did not extend the source Outbox validator to ordinary approval and expiry events';
    END IF;

    IF pg_get_constraintdef((
        SELECT oid FROM pg_constraint
         WHERE conrelid='organization.account_assignment_command_receipts'::regclass
           AND conname='account_assignment_command_receipts_result_status_code_check'
    )) NOT LIKE '%EXPIRED%' THEN
        RAISE EXCEPTION 'Migration 0049 command receipts do not accept terminal EXPIRED results';
    END IF;
END;
$proof$;
SELECT 'PASS: Migration 0049 maker-checker persistence, idempotency receipts, accepted event mapping and source Outbox constraints verified.' AS result;
