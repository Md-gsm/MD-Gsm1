-- PostgreSQL 18 disposable proof for Migration 0018.
-- The caller MUST verify the MDGSM_DISPOSABLE_TEST_DB database marker.
-- Every inserted sample is rolled back; this script never provisions live data.

BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $proof$
DECLARE
    v_table_count integer;
    v_public_acl_count integer;
    v_cross_schema_fk_count integer;
    v_outbox_count integer;
BEGIN
    SELECT count(*) INTO v_table_count
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'organization'
       AND c.relkind = 'r'
       AND c.relname IN (
           'relationship_history',
           'relationship_history_changes',
           'legal_hold_cases',
           'legal_hold_decisions',
           'legal_hold_idempotency',
           'legal_hold_coverage_evidence',
           'retention_schedules',
           'retention_schedule_rules',
           'retention_classification_evidence',
           'retention_classification_classes',
           'retention_trigger_evidence'
       );
    IF v_table_count <> 11 THEN
        RAISE EXCEPTION 'Expected all 11 Migration 0018-owned tables to exist, found %', v_table_count;
    END IF;

    SELECT count(*) INTO v_public_acl_count
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN LATERAL aclexplode(
          COALESCE(c.relacl, acldefault('r', c.relowner))
      ) acl ON true
     WHERE n.nspname = 'organization'
       AND acl.grantee = 0;
    IF v_public_acl_count <> 0 THEN
        RAISE EXCEPTION 'Migration 0018 unexpectedly grants PUBLIC table privileges (% entries)', v_public_acl_count;
    END IF;

    SELECT count(*) INTO v_public_acl_count
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      LEFT JOIN LATERAL aclexplode(
          COALESCE(p.proacl, acldefault('f', p.proowner))
      ) acl ON true
     WHERE n.nspname = 'organization'
       AND acl.grantee = 0;
    IF v_public_acl_count <> 0 THEN
        RAISE EXCEPTION 'Migration 0018 unexpectedly grants PUBLIC function execution (% entries)', v_public_acl_count;
    END IF;

    SELECT count(*) INTO v_public_acl_count
      FROM pg_namespace n
      LEFT JOIN LATERAL aclexplode(
          COALESCE(n.nspacl, acldefault('n', n.nspowner))
      ) acl ON true
     WHERE n.nspname = 'organization'
       AND acl.grantee = 0;
    IF v_public_acl_count <> 0 THEN
        RAISE EXCEPTION 'Migration 0018 unexpectedly grants PUBLIC schema privileges (% entries)', v_public_acl_count;
    END IF;

    SELECT count(*) INTO v_cross_schema_fk_count
      FROM pg_constraint c
      JOIN pg_class src ON src.oid = c.conrelid
      JOIN pg_namespace sn ON sn.oid = src.relnamespace
      JOIN pg_class dst ON dst.oid = c.confrelid
      JOIN pg_namespace dn ON dn.oid = dst.relnamespace
     WHERE sn.nspname = 'organization'
       AND c.contype = 'f'
       AND dn.nspname <> 'organization';
    IF v_cross_schema_fk_count <> 0 THEN
        RAISE EXCEPTION 'Migration 0018 created % cross-schema foreign keys', v_cross_schema_fk_count;
    END IF;

    -- Migration 0018 remains Outbox-free; source Outbox is owned by the
    -- independently recorded Migration 0030. This proof runs after the full
    -- migration sequence, so table presence is expected and must not be
    -- mistaken for scope expansion of 0018.
    SELECT count(*) INTO v_outbox_count
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'organization'
       AND c.relkind = 'r'
       AND c.relname IN ('audit_outbox_events', 'audit_outbox_delivery');

    IF v_outbox_count <> 2
       OR (SELECT count(*) FROM mdgsm_migration_history
            WHERE migration_version = 30
              AND migration_name = '0030_organization_audit_outbox') <> 1 THEN
        RAISE EXCEPTION 'Organization source Outbox must be created by separately recorded Migration 0030';
    END IF;
END;
$proof$;

-- Owner-direct Branch/Warehouse assignment history supports own or other account.
INSERT INTO organization.relationship_history (
    event_id, resource_kind, resource_id, actor_account_id, subject_account_id,
    approver_account_id, approval_mode, operation_code, reason, occurred_at_utc,
    effective_at_utc, aggregate_version, idempotency_key, correlation_id
) VALUES (
    '01800000-0000-7000-8000-000000000001',
    8,
    '01800000-0000-7000-8000-000000000010',
    '01800000-0000-7000-8000-000000000020',
    '01800000-0000-7000-8000-000000000021',
    NULL,
    3,
    'organization.assignment.granted',
    'Owner-authorized assignment to another account',
    '2026-12-02T11:00:00Z',
    '2026-12-02T11:00:00Z',
    1,
    'history-proof-001',
    '01800000-0000-7000-8000-000000000030'
);

INSERT INTO organization.relationship_history_changes (
    event_id, field_code, before_value, after_value
) VALUES
(
    '01800000-0000-7000-8000-000000000001',
    15,
    NULL,
    '01800000-0000-7000-8000-000000000021'
),
(
    '01800000-0000-7000-8000-000000000001',
    16,
    NULL,
    'ACTIVE'
);

DO $proof$
BEGIN
    BEGIN
        UPDATE organization.relationship_history
           SET reason = 'attempted rewrite'
         WHERE event_id = '01800000-0000-7000-8000-000000000001';
        RAISE EXCEPTION 'Relationship history UPDATE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM organization.relationship_history
         WHERE event_id = '01800000-0000-7000-8000-000000000001';
        RAISE EXCEPTION 'Relationship history DELETE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        TRUNCATE organization.relationship_history_changes;
        RAISE EXCEPTION 'Relationship history TRUNCATE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$proof$;

-- A Legal Hold has an immediately protective Pending request, then versioned,
-- separately verified decision evidence. Participants are distinct.
INSERT INTO organization.legal_hold_cases (
    hold_id, resource_kind, resource_id, requested_by_account_id,
    reason, request_evidence_reference, idempotency_key, requested_at_utc,
    state, case_version
) VALUES (
    '01800000-0000-7000-8000-000000000100',
    8,
    '01800000-0000-7000-8000-000000000010',
    '01800000-0000-7000-8000-000000000101',
    'Litigation preservation request',
    'evidence/legal-hold/request-100',
    'legal-hold-proof-001',
    '2026-12-02T11:01:00Z',
    1,
    1
);

INSERT INTO organization.legal_hold_decisions (
    decision_id, hold_id, from_state, to_state, actor_account_id,
    approver_account_id, reason, evidence_reference, occurred_at_utc, case_version
) VALUES (
    '01800000-0000-7000-8000-000000000110',
    '01800000-0000-7000-8000-000000000100',
    1, 1,
    '01800000-0000-7000-8000-000000000101',
    NULL,
    'Request registered; protected immediately',
    'evidence/legal-hold/request-100',
    '2026-12-02T11:01:00Z',
    1
);

UPDATE organization.legal_hold_cases
   SET state = 2,
       case_version = 2
 WHERE hold_id = '01800000-0000-7000-8000-000000000100';

INSERT INTO organization.legal_hold_decisions (
    decision_id, hold_id, from_state, to_state, actor_account_id,
    approver_account_id, reason, evidence_reference, occurred_at_utc, case_version,
    authority_code, authority_decision_reference, authority_evidence_sha256,
    authority_verified_by_account_id, authority_verified_at_utc
) VALUES (
    '01800000-0000-7000-8000-000000000111',
    '01800000-0000-7000-8000-000000000100',
    1, 2,
    '01800000-0000-7000-8000-000000000102',
    '01800000-0000-7000-8000-000000000103',
    'Authority evidence verified; independent approval recorded',
    'AUTHORITY-DECISION-100',
    '2026-12-02T11:02:00Z',
    2,
    'records-authority',
    'AUTHORITY-DECISION-100',
    repeat('a', 64),
    '01800000-0000-7000-8000-000000000103',
    '2026-12-02T11:01:30Z'
);

-- Version increment without a matching decision must be rejected at commit.
DO $proof$
BEGIN
    BEGIN
        UPDATE organization.legal_hold_cases
           SET state = 5,
               case_version = 3
         WHERE hold_id = '01800000-0000-7000-8000-000000000100';
        RAISE EXCEPTION 'Illegal Legal Hold transition unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END;
$proof$;

DO $proof$
BEGIN
    BEGIN
        UPDATE organization.legal_hold_cases
           SET state = 3, case_version = 3
         WHERE hold_id = '01800000-0000-7000-8000-000000000100';
        EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
        RAISE EXCEPTION 'Legal Hold snapshot without a matching decision unexpectedly committed'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    EXECUTE 'SET CONSTRAINTS ALL DEFERRED';

    BEGIN
        UPDATE organization.legal_hold_decisions
           SET reason = 'attempted rewrite'
         WHERE decision_id = '01800000-0000-7000-8000-000000000111';
        RAISE EXCEPTION 'Legal Hold decision UPDATE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$proof$;

-- A release request is a separate transition and may have its own requester.
-- That release requester must then be distinct from all final decision participants.
UPDATE organization.legal_hold_cases
   SET state = 3,
       case_version = 3
 WHERE hold_id = '01800000-0000-7000-8000-000000000100';

INSERT INTO organization.legal_hold_decisions (
    decision_id, hold_id, from_state, to_state, actor_account_id,
    approver_account_id, reason, evidence_reference, occurred_at_utc, case_version
) VALUES (
    '01800000-0000-7000-8000-000000000112',
    '01800000-0000-7000-8000-000000000100',
    2, 3,
    '01800000-0000-7000-8000-000000000105',
    NULL,
    'Independent release request registered',
    'evidence/legal-hold/release-request-100',
    '2026-12-02T11:03:00Z',
    3
);

-- The release requester cannot also act as the final decision maker.
DO $proof$
BEGIN
    BEGIN
        UPDATE organization.legal_hold_cases
           SET state = 5, case_version = 4
         WHERE hold_id = '01800000-0000-7000-8000-000000000100';
        INSERT INTO organization.legal_hold_decisions (
            decision_id, hold_id, from_state, to_state, actor_account_id,
            approver_account_id, reason, evidence_reference, occurred_at_utc, case_version,
            authority_code, authority_decision_reference, authority_evidence_sha256,
            authority_verified_by_account_id, authority_verified_at_utc
        ) VALUES (
            '01800000-0000-7000-8000-000000000199',
            '01800000-0000-7000-8000-000000000100',
            3, 5,
            '01800000-0000-7000-8000-000000000105',
            '01800000-0000-7000-8000-000000000108',
            'Invalid release decision participant reuse',
            'AUTHORITY-RELEASE-INVALID',
            '2026-12-02T11:04:00Z',
            4,
            'records-authority',
            'AUTHORITY-RELEASE-INVALID',
            repeat('f', 64),
            '01800000-0000-7000-8000-000000000108',
            '2026-12-02T11:03:30Z'
        );
        RAISE EXCEPTION 'Release requester reuse as final decision maker unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END;
$proof$;

UPDATE organization.legal_hold_cases
   SET state = 5,
       case_version = 4
 WHERE hold_id = '01800000-0000-7000-8000-000000000100';

INSERT INTO organization.legal_hold_decisions (
    decision_id, hold_id, from_state, to_state, actor_account_id,
    approver_account_id, reason, evidence_reference, occurred_at_utc, case_version,
    authority_code, authority_decision_reference, authority_evidence_sha256,
    authority_verified_by_account_id, authority_verified_at_utc
) VALUES (
    '01800000-0000-7000-8000-000000000113',
    '01800000-0000-7000-8000-000000000100',
    3, 5,
    '01800000-0000-7000-8000-000000000106',
    '01800000-0000-7000-8000-000000000108',
    'Authority-approved release with three separate participants',
    'AUTHORITY-RELEASE-100',
    '2026-12-02T11:04:00Z',
    4,
    'records-authority',
    'AUTHORITY-RELEASE-100',
    repeat('e', 64),
    '01800000-0000-7000-8000-000000000108',
    '2026-12-02T11:03:30Z'
);

INSERT INTO organization.legal_hold_idempotency (
    resource_kind, resource_id, idempotency_key,
    command_fingerprint_sha256, result_id, recorded_at_utc
) VALUES (
    8,
    '01800000-0000-7000-8000-000000000010',
    'legal-hold-proof-001',
    repeat('b', 64),
    '01800000-0000-7000-8000-000000000100',
    '2026-12-02T11:02:00Z'
);

DO $proof$
BEGIN
    BEGIN
        INSERT INTO organization.legal_hold_idempotency (
            resource_kind, resource_id, idempotency_key,
            command_fingerprint_sha256, result_id, recorded_at_utc
        ) VALUES (
            8,
            '01800000-0000-7000-8000-000000000010',
            'legal-hold-proof-001',
            repeat('c', 64),
            '01800000-0000-7000-8000-000000000199',
            '2026-12-02T11:02:01Z'
        );
        RAISE EXCEPTION 'Duplicate resource-scoped Legal Hold idempotency key unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
END;
$proof$;

INSERT INTO organization.legal_hold_coverage_evidence (
    resource_kind, resource_id, coverage_version, verified_surfaces,
    policy_version, verified_at_utc
) VALUES (
    8,
    '01800000-0000-7000-8000-000000000010',
    1,
    127,
    'coverage-proof-v1',
    '2026-12-02T11:02:00Z'
);

DO $proof$
BEGIN
    BEGIN
        UPDATE organization.legal_hold_coverage_evidence
           SET verified_surfaces = 0
         WHERE resource_kind = 8
           AND resource_id = '01800000-0000-7000-8000-000000000010';
        RAISE EXCEPTION 'Legal Hold coverage UPDATE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$proof$;

-- Schedules are data-driven and unseeded. This INTERNAL_BASELINE is test data only,
-- not statutory advice or a legal retention duration.
INSERT INTO organization.retention_schedules (
    schedule_id, schedule_code, schedule_version, authority_status,
    approval_reference, approved_by_reference, approved_at_utc,
    legal_classification_confirmed
) VALUES (
    '01800000-0000-7000-8000-000000000200',
    'ci-internal-example',
    'ci-internal-v1',
    'INTERNAL_BASELINE',
    'ci-owner-internal-approval',
    'ci-product-owner-reference',
    '2026-12-02T11:03:00Z',
    false
);

INSERT INTO organization.retention_schedule_rules (
    schedule_id, record_class, trigger_kind, retention_period_years
) VALUES
(
    '01800000-0000-7000-8000-000000000200',
    1,
    'FINANCIAL_YEAR_END',
    10
),
(
    '01800000-0000-7000-8000-000000000200',
    4,
    'AUTHORITY_RELEASE',
    NULL
);

INSERT INTO organization.retention_classification_evidence (
    classification_evidence_id, resource_kind, resource_id,
    classification_version, schedule_id, schedule_version,
    approval_reference, approved_by_reference, approved_at_utc,
    legal_classification_confirmed
) VALUES (
    '01800000-0000-7000-8000-000000000210',
    8,
    '01800000-0000-7000-8000-000000000010',
    1,
    '01800000-0000-7000-8000-000000000200',
    'ci-internal-v1',
    'ci-classification-evidence',
    'ci-records-owner',
    '2026-12-02T11:03:00Z',
    false
);

INSERT INTO organization.retention_classification_classes (
    classification_evidence_id, resource_kind, resource_id, schedule_id, record_class
) VALUES (
    '01800000-0000-7000-8000-000000000210',
    8,
    '01800000-0000-7000-8000-000000000010',
    '01800000-0000-7000-8000-000000000200',
    1
);

INSERT INTO organization.retention_trigger_evidence (
    trigger_evidence_id, resource_kind, resource_id, trigger_version,
    classification_evidence_id, financial_year_end_utc,
    is_linked_to_commercial_financial_evidence,
    source_module_code, source_record_reference, source_evidence_sha256,
    verified_by_account_id, verified_at_utc
) VALUES (
    '01800000-0000-7000-8000-000000000220',
    8,
    '01800000-0000-7000-8000-000000000010',
    1,
    '01800000-0000-7000-8000-000000000210',
    '2025-03-20T20:30:00Z',
    true,
    'organization.history',
    'history-event:01800000-0000-7000-8000-000000000001',
    repeat('d', 64),
    '01800000-0000-7000-8000-000000000104',
    '2026-12-02T11:03:00Z'
);

DO $proof$
BEGIN
    BEGIN
        UPDATE organization.retention_trigger_evidence
           SET financial_year_end_utc = NULL
         WHERE trigger_evidence_id = '01800000-0000-7000-8000-000000000220';
        RAISE EXCEPTION 'Retention trigger evidence UPDATE unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        INSERT INTO organization.retention_trigger_evidence (
            trigger_evidence_id, resource_kind, resource_id, trigger_version,
            classification_evidence_id, financial_year_end_utc,
            source_module_code, source_record_reference, source_evidence_sha256,
            verified_by_account_id, verified_at_utc
        ) VALUES (
            '01800000-0000-7000-8000-000000000221',
            8,
            '01800000-0000-7000-8000-000000000099',
            1,
            '01800000-0000-7000-8000-000000000210',
            '2025-03-20T20:30:00Z',
            'organization.history',
            'mismatched-resource-proof',
            repeat('e', 64),
            '01800000-0000-7000-8000-000000000104',
            '2026-12-02T11:03:00Z'
        );
        RAISE EXCEPTION 'Resource-mismatched retention trigger evidence unexpectedly succeeded'
            USING ERRCODE = 'P0001';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    IF (SELECT count(*) FROM organization.relationship_history
         WHERE event_id = '01800000-0000-7000-8000-000000000001') <> 1 THEN
        RAISE EXCEPTION 'Relationship history fixture missing';
    END IF;
    IF (SELECT count(*) FROM organization.legal_hold_decisions
         WHERE hold_id = '01800000-0000-7000-8000-000000000100') <> 4 THEN
        RAISE EXCEPTION 'Legal Hold decisions are incomplete';
    END IF;
    IF (SELECT count(*) FROM organization.retention_classification_classes
         WHERE classification_evidence_id = '01800000-0000-7000-8000-000000000210') <> 1 THEN
        RAISE EXCEPTION 'Retention class evidence missing';
    END IF;
END;
$proof$;

-- Force deferred completeness checks while the complete sample graph is present.
SET CONSTRAINTS ALL IMMEDIATE;

DO $proof$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM organization.legal_hold_cases
         WHERE hold_id = '01800000-0000-7000-8000-000000000100'
           AND state = 5 AND case_version = 4
    ) THEN
        RAISE EXCEPTION 'Legal Hold snapshot does not match the final immutable decision';
    END IF;
END;
$proof$;

ROLLBACK;
