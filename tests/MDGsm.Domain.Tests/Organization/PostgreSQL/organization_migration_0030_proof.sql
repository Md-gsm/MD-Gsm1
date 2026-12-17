\set ON_ERROR_STOP on
DO $proof$
DECLARE
    marker text;
    migration_count bigint;
    event_tables bigint;
    delivery_tables bigint;
    triggers bigint;
    public_acl bigint;
BEGIN
    SELECT COALESCE(shobj_description(oid, 'pg_database'), '') INTO marker
      FROM pg_database WHERE datname=current_database();
    IF marker NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Migration 0030 proof requires a marked disposable database';
    END IF;

    SELECT count(*) INTO migration_count FROM mdgsm_migration_history
     WHERE migration_version=30 AND migration_name='0030_organization_audit_outbox';
    SELECT count(*) INTO event_tables FROM information_schema.tables
     WHERE table_schema='organization' AND table_name='audit_outbox_events' AND table_type='BASE TABLE';
    SELECT count(*) INTO delivery_tables FROM information_schema.tables
     WHERE table_schema='organization' AND table_name='audit_outbox_delivery' AND table_type='BASE TABLE';

    IF migration_count<>1 OR event_tables<>1 OR delivery_tables<>1 THEN
        RAISE EXCEPTION 'Migration 0030 ledger/tables are incomplete';
    END IF;

    SELECT count(*) INTO triggers
      FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
      JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='organization' AND NOT t.tgisinternal
       AND t.tgname IN (
         'tr_organization_audit_outbox_events_validate_source',
         'tr_organization_audit_outbox_events_immutable',
         'tr_organization_audit_outbox_events_no_truncate',
         'tr_organization_audit_outbox_delivery_initial_state',
         'tr_organization_audit_outbox_delivery_guard_update',
         'tr_organization_audit_outbox_delivery_no_delete',
         'tr_organization_audit_outbox_delivery_no_truncate');
    IF triggers<>7 THEN
        RAISE EXCEPTION 'Migration 0030 required integrity triggers are incomplete';
    END IF;

    SELECT count(*) INTO public_acl
      FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) acl
     WHERE n.nspname='organization'
       AND c.relname IN ('audit_outbox_events','audit_outbox_delivery')
       AND acl.grantee=0;
    IF public_acl<>0 THEN
        RAISE EXCEPTION 'Migration 0030 grants Outbox privileges to PUBLIC';
    END IF;

    IF to_regprocedure('organization.guard_first_run_audit_outbox_event()') IS NULL
       OR to_regprocedure('organization.guard_audit_outbox_delivery_insert()') IS NULL
       OR to_regprocedure('organization.guard_audit_outbox_delivery_update()') IS NULL THEN
        RAISE EXCEPTION 'Migration 0030 required guard functions are missing';
    END IF;
END;
$proof$;
SELECT 'PASS: Migration 0030 tables, triggers, migration ledger and PUBLIC ACL boundary verified.' AS result;
