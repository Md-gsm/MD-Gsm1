-- Migration 0062: exact-source, AccountId/AccountCode/DefinitionVersion,
-- immutable-evidence, concurrency-boundary and fail-closed PostgreSQL 18 proof.
-- Run only against the CI-marked disposable database after application migrations.

DO $proof$
DECLARE
    v_entries integer;
    v_conflicts integer;
    v_raw_pairs integer;
    v_distinct_codes integer;
    v_excluded_pairs integer;
    v_registered_codes integer;
    v_allowlist integer;
    v_evidence integer;
    v_exact_bindings integer;
    v_sources integer;
    v_current_accounts integer;
    v_events integer;
    v_channels integer;
    v_triggers integer;
    v_guard_0037 text;
    v_guard_0059 text;
    v_guard_0062 text;
BEGIN
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0062 proof requires PostgreSQL 18.';
    END IF;

    SELECT count(*)::integer,
           COALESCE(sum(jsonb_array_length(catalog_snapshot)),0)::integer
      INTO v_sources,v_entries
      FROM accounting.coa_conflict_catalog_sources
     WHERE catalog_version=1;

    SELECT count(DISTINCT catalog_entry.entry->>'conflictId')::integer,
           COALESCE(sum(jsonb_array_length(catalog_entry.entry->'accountCodes')),0)::integer,
           count(DISTINCT account_ref.account_code)::integer
      INTO v_conflicts,v_raw_pairs,v_distinct_codes
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
     WHERE s.catalog_version=1;

    SELECT count(*)::integer
      INTO v_excluded_pairs
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
     WHERE s.catalog_version=1
       AND account_ref.account_code IN ('110301','2115','620202','7101','110809');

    SELECT count(*)::integer,count(DISTINCT account_code)::integer
      INTO v_allowlist,v_registered_codes
      FROM accounting.coa_conflict_catalog_account_links
     WHERE catalog_version=1;

    SELECT count(*)::integer
      INTO v_evidence
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1;

    SELECT count(*)::integer
      INTO v_exact_bindings
      FROM accounting.coa_conflict_resolution_evidence e
      JOIN accounting.coa_account_registry r
        ON r.account_code=e.account_code
       AND r.account_id=e.account_id
       AND r.record_kind='ACCOUNT'
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code
       AND d.definition_version=e.definition_version
     WHERE e.catalog_version=1;

    IF v_sources<>2 OR v_entries<>33 OR v_conflicts<>33 OR v_raw_pairs<>127
       OR v_distinct_codes<>54 OR v_excluded_pairs<>6
       OR v_registered_codes<>49 OR v_allowlist<>121
       OR v_evidence<>121 OR v_exact_bindings<>121 THEN
        RAISE EXCEPTION 'Migration 0062 count proof failed: sources %, entries %, conflicts %, raw pairs %, codes %, excluded pairs %, registered codes %, allowlist %, evidence %, exact bindings %.',
            v_sources,v_entries,v_conflicts,v_raw_pairs,v_distinct_codes,v_excluded_pairs,
            v_registered_codes,v_allowlist,v_evidence,v_exact_bindings;
    END IF;

    IF (SELECT jsonb_array_length(catalog_snapshot)
          FROM accounting.coa_conflict_catalog_sources
         WHERE catalog_version=1 AND source_id='DOMAIN_PRIMARY')<>21
       OR (SELECT jsonb_array_length(catalog_snapshot)
             FROM accounting.coa_conflict_catalog_sources
            WHERE catalog_version=1 AND source_id='DOMAIN_SUPPLEMENTAL')<>12 THEN
        RAISE EXCEPTION 'Migration 0062 must preserve the complete 21-entry and 12-entry Domain snapshots.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_conflict_catalog_sources
         WHERE catalog_version=1
           AND source_id='DOMAIN_PRIMARY'
           AND source_path='src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs'
           AND source_sha256='8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c'
           AND source_blob_sha='682a3796edd3421041255913c8a517994173b387'
           AND decision_ref='COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           AND decision_version=1
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_conflict_catalog_sources
         WHERE catalog_version=1
           AND source_id='DOMAIN_SUPPLEMENTAL'
           AND source_path='src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs'
           AND source_sha256='fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b'
           AND source_blob_sha='68ab87e0ebf8dac1475268b20188aa2517197751'
           AND decision_ref='COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           AND decision_version=1
    ) THEN
        RAISE EXCEPTION 'Migration 0062 Domain source paths, SHA-256, Git blob or Owner Decision identities are not exact.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           AND decision_version=1 AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_sha256='afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a'
           AND source_blob_sha='74aa3daf999691eb73c9782cd7d74383f8cfdebb'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           AND decision_version=1 AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_sha256='18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e'
           AND source_blob_sha='ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 did not persist both exact Owner Decision source digests in the existing evidence ledger.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_conflict_catalog_account_links
         WHERE account_code IN ('110301','2115','620202','7101','110809')
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_conflict_resolution_evidence
         WHERE account_code IN ('110301','2115','620202','7101','110809')
            OR account_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration 0062 incorrectly created AccountId-bound records for a candidate or prohibited identifier.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_conflict_resolution_evidence e
          JOIN accounting.coa_conflict_catalog_account_links l
            ON l.catalog_version=e.catalog_version
           AND l.source_id=e.source_id
           AND l.conflict_id=e.conflict_id
           AND l.account_code=e.account_code
           AND l.decision_ref=e.decision_ref
           AND l.decision_version=e.decision_version
         WHERE e.catalog_version=1
           AND (e.resolution_status IS DISTINCT FROM l.resolution_status
             OR e.resolution_snapshot IS DISTINCT FROM l.entry_snapshot)
    ) THEN
        RAISE EXCEPTION 'Migration 0062 evidence snapshot differs from its immutable source-version allowlist row.';
    END IF;

    SELECT count(*)::integer
      INTO v_current_accounts
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility='BLOCKED'
       AND postable IS NOT TRUE
       AND direct_posting_allowed IS NOT TRUE;

    SELECT count(*)::integer
      INTO v_events
      FROM accounting.coa_financial_events
     WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1');

    SELECT count(*)::integer
      INTO v_channels
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code
       AND d.definition_version=c.definition_version
     WHERE c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
       AND c.disposition='BLOCKED';

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR v_current_accounts<>81
       OR (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR v_events<>39
       OR v_channels<>162
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0062 Posting boundary failed: current blocked accounts %, blocked events %, current Manual/Automatic blocks %; expected 81/39/162 with no Accepted rule or Active validator.',
            v_current_accounts,v_events,v_channels;
    END IF;

    SELECT count(*)::integer
      INTO v_triggers
      FROM pg_trigger t
     WHERE NOT t.tgisinternal
       AND t.tgrelid IN (
           'accounting.coa_conflict_catalog_sources'::regclass,
           'accounting.coa_conflict_catalog_account_links'::regclass,
           'accounting.coa_conflict_resolution_evidence'::regclass
       )
       AND t.tgname IN (
           'tr_coa_conflict_catalog_source_guard_0062',
           'tr_coa_conflict_catalog_account_link_guard_0062',
           'tr_coa_conflict_resolution_evidence_guard_0062',
           'tr_coa_conflict_catalog_sources_immutable_0062',
           'tr_coa_conflict_catalog_sources_no_truncate_0062',
           'tr_coa_conflict_catalog_account_links_immutable_0062',
           'tr_coa_conflict_catalog_account_links_no_truncate_0062',
           'tr_coa_conflict_resolution_evidence_immutable_0062',
           'tr_coa_conflict_resolution_evidence_no_truncate_0062'
       );
    IF v_triggers<>9 THEN
        RAISE EXCEPTION 'Migration 0062 trigger set is incomplete: expected 9 guards, found %.',v_triggers;
    END IF;

    SELECT pg_get_functiondef('accounting.coa_guard_definition_insert()'::regprocedure)
      INTO v_guard_0037;
    SELECT pg_get_functiondef('accounting.manual_journal_assert_canonical_account_evidence(text,integer,date,text,smallint)'::regprocedure)
      INTO v_guard_0059;
    SELECT pg_get_functiondef('accounting.coa_conflict_resolution_evidence_guard_0062()'::regprocedure)
      INTO v_guard_0062;

    IF position('pg_advisory_xact_lock(hashtext(NEW.account_code),370037)' IN v_guard_0037)=0
       OR position('pg_advisory_xact_lock(hashtext(p_account_code),370037)' IN v_guard_0059)=0
       OR position('pg_advisory_xact_lock(hashtext(NEW.account_code),370037)' IN v_guard_0062)=0
       OR position('coa_account_decision_links' IN v_guard_0059)=0 THEN
        RAISE EXCEPTION 'Migration 0062 does not share the exact 0037/0059 account lock or the 0059 decision-link gate.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid=c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) a
         WHERE n.nspname='accounting'
           AND c.relname IN (
             'coa_conflict_catalog_sources',
             'coa_conflict_catalog_account_links',
             'coa_conflict_resolution_evidence'
           )
           AND a.grantee=0
           AND a.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER')
    ) THEN
        RAISE EXCEPTION 'Migration 0062 leaked a direct table privilege to PUBLIC.';
    END IF;

    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime')
       AND (
           has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_sources','SELECT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_sources','INSERT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_sources','UPDATE')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_sources','DELETE')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_account_links','SELECT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_account_links','INSERT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_account_links','UPDATE')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_catalog_account_links','DELETE')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_resolution_evidence','SELECT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_resolution_evidence','INSERT')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_resolution_evidence','UPDATE')
        OR has_table_privilege('mdgsm_runtime','accounting.coa_conflict_resolution_evidence','DELETE')
       ) THEN
        RAISE EXCEPTION 'Migration 0062 must not grant Runtime access to conflict sources, allowlists or evidence.';
    END IF;
END;
$proof$;

-- Each rejected write is isolated in a PL/pgSQL subtransaction. The sentinel
-- exception deliberately uses P0001, so only the expected 23514 guard may pass.
DO $negative_evidence$
DECLARE
    v_seed accounting.coa_conflict_resolution_evidence%ROWTYPE;
    v_other_id uuid;
    v_other_version integer;
BEGIN
    SELECT * INTO v_seed
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1
       AND conflict_id='COA-110701-TAX-ROLE'
       AND account_code='110701'
     ORDER BY definition_version DESC
     LIMIT 1;
    IF NOT FOUND OR v_seed.definition_version<=1 THEN
        RAISE EXCEPTION 'Migration 0062 negative proof fixture requires an existing multi-version conflict account 110701.';
    END IF;

    -- Correct code + wrong AccountId.
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             '00000000-0000-0000-0000-000000000000'::uuid,v_seed.definition_version,
             v_seed.decision_ref,v_seed.decision_version,v_seed.resolution_status,v_seed.resolution_snapshot);
        RAISE EXCEPTION 'Migration 0062 unexpectedly accepted a mismatched AccountId.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('AccountId/AccountCode' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    -- Exact allowlisted pair, but stale AccountDefinition version.
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             v_seed.account_id,v_seed.definition_version-1,
             v_seed.decision_ref,v_seed.decision_version,v_seed.resolution_status,v_seed.resolution_snapshot);
        RAISE EXCEPTION 'Migration 0062 unexpectedly accepted an old AccountDefinition version.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('exact latest immutable AccountDefinition version' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    -- Valid account, but the ConflictId × AccountCode pair is not allowlisted.
    SELECT r.account_id,d.definition_version
      INTO v_other_id,v_other_version
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
     WHERE r.account_code='110702' AND r.record_kind='ACCOUNT';
    IF NOT FOUND THEN RAISE EXCEPTION 'Migration 0062 cross-pair negative fixture 110702 is absent.'; END IF;
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,'110702',v_other_id,v_other_version,
             v_seed.decision_ref,v_seed.decision_version,v_seed.resolution_status,v_seed.resolution_snapshot);
        RAISE EXCEPTION 'Migration 0062 unexpectedly accepted a non-allowlisted ConflictId × AccountCode pair.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('allowlisted ConflictId' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    -- Correct pair, but a different DecisionRef/Version.
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             v_seed.account_id,v_seed.definition_version,
             v_seed.decision_ref,v_seed.decision_version+1,v_seed.resolution_status,v_seed.resolution_snapshot);
        RAISE EXCEPTION 'Migration 0062 unexpectedly accepted a non-allowlisted DecisionRef/Version.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('allowlisted ConflictId' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    -- Correct pair and identity, but a tampered decision snapshot.
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             v_seed.account_id,v_seed.definition_version,
             v_seed.decision_ref,v_seed.decision_version,v_seed.resolution_status,
             jsonb_set(v_seed.resolution_snapshot,'{subject}','"Tampered"'::jsonb)
        );
        RAISE EXCEPTION 'Migration 0062 unexpectedly accepted a tampered resolution snapshot.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('allowlisted ConflictId' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
END;
$negative_evidence$;

-- UPDATE, DELETE and TRUNCATE are rejected for all three durable layers.
DO $immutability$
BEGIN
    BEGIN
        UPDATE accounting.coa_conflict_catalog_sources
           SET recorded_at_utc=recorded_at_utc
         WHERE catalog_version=1 AND source_id='DOMAIN_PRIMARY';
        RAISE EXCEPTION 'Migration 0062 source UPDATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        DELETE FROM accounting.coa_conflict_catalog_sources
         WHERE catalog_version=1 AND source_id='DOMAIN_PRIMARY';
        RAISE EXCEPTION 'Migration 0062 source DELETE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_conflict_catalog_sources';
        RAISE EXCEPTION 'Migration 0062 source TRUNCATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    BEGIN
        UPDATE accounting.coa_conflict_catalog_account_links
           SET recorded_at_utc=recorded_at_utc
         WHERE catalog_version=1 AND conflict_id='COA-110701-TAX-ROLE' AND account_code='110701';
        RAISE EXCEPTION 'Migration 0062 allowlist UPDATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        DELETE FROM accounting.coa_conflict_catalog_account_links
         WHERE catalog_version=1 AND conflict_id='COA-110701-TAX-ROLE' AND account_code='110701';
        RAISE EXCEPTION 'Migration 0062 allowlist DELETE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_conflict_catalog_account_links';
        RAISE EXCEPTION 'Migration 0062 allowlist TRUNCATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    BEGIN
        UPDATE accounting.coa_conflict_resolution_evidence
           SET recorded_at_utc=recorded_at_utc
         WHERE catalog_version=1 AND conflict_id='COA-110701-TAX-ROLE' AND account_code='110701';
        RAISE EXCEPTION 'Migration 0062 evidence UPDATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        DELETE FROM accounting.coa_conflict_resolution_evidence
         WHERE catalog_version=1 AND conflict_id='COA-110701-TAX-ROLE' AND account_code='110701';
        RAISE EXCEPTION 'Migration 0062 evidence DELETE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_conflict_resolution_evidence';
        RAISE EXCEPTION 'Migration 0062 evidence TRUNCATE unexpectedly succeeded.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        IF position('append-only' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
END;
$immutability$;

-- A deliberately failed v2 source -> allowlist -> stale-evidence sequence must
-- roll back all earlier inserts in the same transaction/subtransaction.
DO $atomic_rollback$
DECLARE
    v_seed accounting.coa_conflict_resolution_evidence%ROWTYPE;
BEGIN
    SELECT * INTO v_seed
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1
       AND conflict_id='COA-110701-TAX-ROLE'
       AND account_code='110701'
     ORDER BY definition_version DESC LIMIT 1;

    BEGIN
        INSERT INTO accounting.coa_conflict_catalog_sources
            (catalog_version,source_id,source_path,source_sha256,source_blob_sha,
             decision_ref,decision_version,catalog_snapshot)
        SELECT 2,source_id,source_path,source_sha256,source_blob_sha,
               decision_ref,decision_version,catalog_snapshot
          FROM accounting.coa_conflict_catalog_sources
         WHERE catalog_version=1 AND source_id=v_seed.source_id;

        INSERT INTO accounting.coa_conflict_catalog_account_links
            (catalog_version,source_id,conflict_id,account_code,account_id,
             decision_ref,decision_version,resolution_status,entry_snapshot)
        SELECT 2,source_id,conflict_id,account_code,account_id,
               decision_ref,decision_version,resolution_status,entry_snapshot
          FROM accounting.coa_conflict_catalog_account_links
         WHERE catalog_version=1
           AND source_id=v_seed.source_id
           AND conflict_id=v_seed.conflict_id
           AND account_code=v_seed.account_code;

        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (2,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,v_seed.account_id,
             v_seed.definition_version-1,v_seed.decision_ref,v_seed.decision_version,
             v_seed.resolution_status,v_seed.resolution_snapshot);

        RAISE EXCEPTION 'Migration 0062 atomic rollback fixture unexpectedly accepted stale evidence.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('exact latest immutable AccountDefinition version' IN SQLERRM)=0 THEN RAISE; END IF;
    END;

    IF EXISTS (SELECT 1 FROM accounting.coa_conflict_catalog_sources WHERE catalog_version=2)
       OR EXISTS (SELECT 1 FROM accounting.coa_conflict_catalog_account_links WHERE catalog_version=2)
       OR EXISTS (SELECT 1 FROM accounting.coa_conflict_resolution_evidence WHERE catalog_version=2) THEN
        RAISE EXCEPTION 'Migration 0062 failed atomic rollback: partial catalog/allowlist/evidence v2 rows remain.';
    END IF;
END;
$atomic_rollback$;

SELECT 'PASS: Migration 0062 PostgreSQL 18 source hashes, 33/54/49/121 catalog reconciliation, exact AccountId/Code/DefinitionVersion and Owner Decision binding, candidate/prohibited exclusion, negative guards, append-only UPDATE/DELETE/TRUNCATE, Runtime ACL denial and atomic rollback.' AS result;
