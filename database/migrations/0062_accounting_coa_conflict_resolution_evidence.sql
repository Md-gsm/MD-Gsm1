-- MD-Gsm Accounting Migration 0062
-- Append-only, version-bound evidence for the 33 Domain COA conflict decisions.
-- WG-0 reserved slot 0062 in merged PR #323; this bounded implementation is Accounting-owned.
-- Evidence is not Posting authority: it does not change Canonical fields, channel dispositions,
-- Opening eligibility, Manual ALLOW, Accepted Posting Rules, source validators or Runtime grants.
-- All writes are atomic under DatabaseMigrationRunner's single migration transaction.

-- Migration 0062 is authorized in this PR only. Until a separate production
-- authorization is recorded, it may execute only in run-scoped disposable databases.
DO $execution_scope_gate$
DECLARE
    v_database_oid oid;
    v_database_marker text;
BEGIN
    SELECT d.oid, COALESCE(pg_catalog.shobj_description(d.oid,'pg_database'),'')
      INTO v_database_oid, v_database_marker
      FROM pg_catalog.pg_database d
     WHERE d.datname=pg_catalog.current_database();

    IF v_database_oid IS NULL
       OR pg_catalog.current_database() !~ '^(mdgsm_ci_disposable_[0-9]+_[0-9]+|mdgsm_identityaccess_disposable_[0-9]+_[0-9]+|mdgsm_stage7_disposable_[0-9]{8}_[0-9]{6})
BEGIN
    IF to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.posting_rule_versions') IS NULL
       OR to_regclass('accounting.posting_source_module_registry') IS NULL
       OR to_regclass('accounting.coa_account_channel_dispositions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0062 requires the immutable COA, definition, event and Posting fail-closed foundations.'
            USING ERRCODE='55000';
    END IF;
    IF to_regclass('accounting.coa_conflict_catalog_sources') IS NOT NULL
       OR to_regclass('accounting.coa_conflict_catalog_account_links') IS NOT NULL
       OR to_regclass('accounting.coa_conflict_resolution_evidence') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0062 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;
END;
$prerequisite_check$;

-- Serialize the source snapshot and its initial AccountDefinition bindings against
-- concurrent registry/definition/decision appends. The per-account advisory lock
-- below is still required by each insert and is deliberately identical to 0037/0059.
LOCK TABLE accounting.coa_account_registry,
           accounting.coa_account_definitions,
           accounting.coa_decision_evidence,
           accounting.coa_financial_events,
           accounting.coa_account_decision_links,
           accounting.coa_account_channel_dispositions,
           accounting.posting_rule_versions,
           accounting.posting_source_module_registry
    IN SHARE ROW EXCLUSIVE MODE;

DO $baseline_preflight$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81 THEN
        RAISE EXCEPTION 'Migration 0062 requires exactly 81 existing usable accounts with 81 current immutable definitions.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code='110809'
           AND record_kind='PROHIBITED_IDENTIFIER'
           AND account_id IS NULL
           AND owner_disposition='PROHIBITED'
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 requires the 110809 prohibited sentinel with no AccountId or definition.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code IN ('110301','2115','620202','7101')
    ) THEN
        RAISE EXCEPTION 'Migration 0062 candidate identifiers must remain uncreated and receive no AccountId-bound evidence.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'Migration 0062 refuses any pre-existing account-level Posting activation.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR EXISTS (
           SELECT 1 FROM accounting.coa_financial_events
            WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')
       ) THEN
        RAISE EXCEPTION 'Migration 0062 requires all 39 Financial Events to remain Posting-blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0062 requires zero Accepted Posting Rules and zero Active source validators.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_channel_dispositions
         WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
           AND disposition<>'BLOCKED'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 requires Manual Journal and Automatic Posting channel dispositions to remain BLOCKED.'
            USING ERRCODE='55000';
    END IF;
END;
$baseline_preflight$;

-- The two Product Owner decision sources are appended to the existing authoritative
-- decision ledger. Existing rows are never updated or overwritten; a collision with
-- different metadata stops this transaction.
INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md',
     'afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a',
     '74aa3daf999691eb73c9782cd7d74383f8cfdebb',
     'Whole owner decision v0.2; conflict-resolution decisions and explicit non-Posting boundary'),
    ('COA-STAGE1-REMAINING-ACTIVATION-OWNER-001',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md',
     '18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e',
     'ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab',
     'Whole owner decision v0.1; remaining activation decisions and explicit non-Posting boundary')
ON CONFLICT (decision_ref,decision_version) DO NOTHING;

DO $owner_decision_pin$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md'
           AND source_sha256='afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a'
           AND source_blob_sha='74aa3daf999691eb73c9782cd7d74383f8cfdebb'
           AND evidence_locator='Whole owner decision v0.2; conflict-resolution decisions and explicit non-Posting boundary'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md'
           AND source_sha256='18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e'
           AND source_blob_sha='ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab'
           AND evidence_locator='Whole owner decision v0.1; remaining activation decisions and explicit non-Posting boundary'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 Owner DecisionRef/Version evidence does not match the two pinned Product Owner sources.'
            USING ERRCODE='55000';
    END IF;
END;
$owner_decision_pin$;

CREATE TABLE accounting.coa_conflict_catalog_sources (
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL CHECK (btrim(source_id)<>'' AND source_id=btrim(source_id)),
    source_path text NOT NULL CHECK (btrim(source_path)<>'' AND source_path=btrim(source_path)),
    source_sha256 char(64) NOT NULL CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
    source_blob_sha char(40) NOT NULL CHECK (source_blob_sha ~ '^[0-9a-f]{40}$'),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    catalog_snapshot jsonb NOT NULL CHECK (jsonb_typeof(catalog_snapshot)='array'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (catalog_version,source_id),
    UNIQUE (catalog_version,source_id,decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (jsonb_array_length(catalog_snapshot)>0),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_conflict_catalog_account_links (
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL,
    conflict_id text NOT NULL CHECK (btrim(conflict_id)<>'' AND conflict_id=btrim(conflict_id)),
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    resolution_status text NOT NULL CHECK (resolution_status IN (
        'PolicyResolvedCanonicalBlocked','RoleResolvedLifecycleBlocked','DesignAcceptedBlocked',
        'PartiallyResolvedBlocked','CandidateNotCreated','ProhibitedIdentifier','Superseded','ExplicitlyRejected'
    )),
    entry_snapshot jsonb NOT NULL CHECK (jsonb_typeof(entry_snapshot)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (catalog_version,conflict_id,account_code),
    UNIQUE (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version),
    FOREIGN KEY (catalog_version,source_id,decision_ref,decision_version)
        REFERENCES accounting.coa_conflict_catalog_sources
            (catalog_version,source_id,decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_code)
        REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    FOREIGN KEY (account_id)
        REFERENCES accounting.coa_account_registry(account_id) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (entry_snapshot->>'conflictId'=conflict_id),
    CHECK (entry_snapshot->>'status'=resolution_status),
    CHECK ((entry_snapshot->'accountCodes') ? account_code),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_conflict_resolution_evidence (
    evidence_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL,
    conflict_id text NOT NULL,
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    resolution_status text NOT NULL CHECK (resolution_status IN (
        'PolicyResolvedCanonicalBlocked','RoleResolvedLifecycleBlocked','DesignAcceptedBlocked',
        'PartiallyResolvedBlocked','CandidateNotCreated','ProhibitedIdentifier','Superseded','ExplicitlyRejected'
    )),
    resolution_snapshot jsonb NOT NULL CHECK (jsonb_typeof(resolution_snapshot)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (catalog_version,source_id,conflict_id,account_code,definition_version,decision_ref,decision_version),
    FOREIGN KEY (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version)
        REFERENCES accounting.coa_conflict_catalog_account_links
            (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_id)
        REFERENCES accounting.coa_account_registry(account_id) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (resolution_snapshot->>'conflictId'=conflict_id),
    CHECK (resolution_snapshot->>'status'=resolution_status),
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_coa_conflict_resolution_evidence_account
    ON accounting.coa_conflict_resolution_evidence(account_id,account_code,definition_version);
CREATE INDEX ix_coa_conflict_resolution_evidence_conflict
    ON accounting.coa_conflict_resolution_evidence(catalog_version,conflict_id,account_code);

-- Every source snapshot must have a pinned Owner Decision ledger row and unique
-- ConflictId entries. The table is private to the schema/migration owner.
CREATE FUNCTION accounting.coa_conflict_catalog_source_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_status text;
    v_sha char(64);
    v_blob char(40);
BEGIN
    -- This migration accepts only the two exact Domain source files authorized
    -- by the WG-0 reservation. A later source revision requires a new migration
    -- that explicitly pins its new SHA-256, Git blob SHA and Owner Decision.
    IF NEW.catalog_version<>1 THEN
        RAISE EXCEPTION 'Migration 0062 accepts only the explicitly pinned Domain catalog version 1.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.source_id='DOMAIN_PRIMARY' THEN
        IF NEW.source_path IS DISTINCT FROM 'src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs'
           OR NEW.source_sha256 IS DISTINCT FROM '8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c'
           OR NEW.source_blob_sha IS DISTINCT FROM '682a3796edd3421041255913c8a517994173b387'
           OR NEW.decision_ref IS DISTINCT FROM 'COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           OR NEW.decision_version IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION 'Migration 0062 DOMAIN_PRIMARY path, SHA-256, Git blob or Owner Decision pin does not match the authorized source.'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.source_id='DOMAIN_SUPPLEMENTAL' THEN
        IF NEW.source_path IS DISTINCT FROM 'src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs'
           OR NEW.source_sha256 IS DISTINCT FROM 'fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b'
           OR NEW.source_blob_sha IS DISTINCT FROM '68ab87e0ebf8dac1475268b20188aa2517197751'
           OR NEW.decision_ref IS DISTINCT FROM 'COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           OR NEW.decision_version IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION 'Migration 0062 DOMAIN_SUPPLEMENTAL path, SHA-256, Git blob or Owner Decision pin does not match the authorized source.'
                USING ERRCODE='23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Migration 0062 source_id is not an authorized Domain catalog identity.'
            USING ERRCODE='23514';
    END IF;

    IF jsonb_typeof(NEW.catalog_snapshot)<>'array'
       OR jsonb_array_length(NEW.catalog_snapshot)=0
       OR EXISTS (
           SELECT 1
             FROM jsonb_array_elements(NEW.catalog_snapshot) AS catalog_entry(entry)
            WHERE jsonb_typeof(catalog_entry.entry)<>'object'
               OR NULLIF(catalog_entry.entry->>'conflictId','') IS NULL
               OR NULLIF(catalog_entry.entry->>'subject','') IS NULL
               OR NULLIF(catalog_entry.entry->>'acceptedResolution','') IS NULL
               OR jsonb_typeof(catalog_entry.entry->'accountCodes')<>'array'
               OR jsonb_array_length(catalog_entry.entry->'accountCodes')=0
               OR jsonb_typeof(catalog_entry.entry->'remainingBlockers')<>'array'
               OR jsonb_typeof(catalog_entry.entry->'sourceReferences')<>'array'
               OR NULLIF(catalog_entry.entry->>'status','') IS NULL
       )
       OR EXISTS (
           SELECT 1
             FROM jsonb_array_elements(NEW.catalog_snapshot) AS catalog_entry(entry)
            GROUP BY catalog_entry.entry->>'conflictId'
           HAVING count(*)<>1
       ) THEN
        RAISE EXCEPTION 'Migration 0062 source catalog must be a non-empty, unique and complete versioned Domain snapshot.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha
      INTO v_status,v_sha,v_blob
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_status<>'OWNER_DECISION_RECORDED'
       OR v_sha IS NULL OR v_blob IS NULL THEN
        RAISE EXCEPTION 'Migration 0062 catalog source requires exact OWNER_DECISION_RECORDED evidence with pinned SHA-256 and Git blob SHA.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

-- The allowlist itself is not a free-form decision source. Its account pair must
-- be present in the exact source snapshot, map to the Registry's real AccountId,
-- and retain the same owner-decision provenance.
CREATE FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_entry jsonb;
    v_source_decision_ref text;
    v_source_decision_version smallint;
    v_decision_status text;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT account_id INTO v_account_id
      FROM accounting.coa_account_registry
     WHERE account_code=NEW.account_code
       AND record_kind='ACCOUNT'
       AND account_id IS NOT NULL
     FOR KEY SHARE;
    IF NOT FOUND OR v_account_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Migration 0062 allowlist AccountId must match the exact usable Registry AccountCode.'
            USING ERRCODE='23514';
    END IF;

    SELECT s.decision_ref,s.decision_version,
           (SELECT catalog_entry.entry
              FROM jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
             WHERE catalog_entry.entry->>'conflictId'=NEW.conflict_id
               AND (catalog_entry.entry->'accountCodes') ? NEW.account_code)
      INTO v_source_decision_ref,v_source_decision_version,v_entry
      FROM accounting.coa_conflict_catalog_sources s
     WHERE s.catalog_version=NEW.catalog_version
       AND s.source_id=NEW.source_id
     FOR KEY SHARE;

    IF NOT FOUND OR v_entry IS NULL
       OR v_source_decision_ref IS DISTINCT FROM NEW.decision_ref
       OR v_source_decision_version IS DISTINCT FROM NEW.decision_version
       OR v_entry IS DISTINCT FROM NEW.entry_snapshot
       OR v_entry->>'status' IS DISTINCT FROM NEW.resolution_status THEN
        RAISE EXCEPTION 'Migration 0062 allowlist requires an exact ConflictId × AccountCode member of its immutable Domain source version.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status INTO v_decision_status
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_decision_status<>'OWNER_DECISION_RECORDED' THEN
        RAISE EXCEPTION 'Migration 0062 allowlist requires OWNER_DECISION_RECORDED DecisionRef/Version.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

-- This is the authoritative AccountId/AccountCode/DefinitionVersion guard.
-- It takes the exact same per-account advisory lock as Migration 0037's
-- coa_guard_definition_insert() and Migration 0059's Manual Journal guard.
CREATE FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_current_definition_version integer;
    v_allowed accounting.coa_conflict_catalog_account_links%ROWTYPE;
    v_decision_status text;
    v_decision_sha char(64);
    v_decision_blob char(40);
    v_decision_locator text;
BEGIN
    IF NEW.account_code IS NULL OR NEW.account_code !~ '^[1-9][0-9]{3,5}$'
       OR NEW.account_code='110809'
       OR NEW.account_id IS NULL
       OR NEW.definition_version IS NULL OR NEW.definition_version<=0
       OR NEW.conflict_id IS NULL OR btrim(NEW.conflict_id)=''
       OR NEW.decision_ref IS NULL OR btrim(NEW.decision_ref)=''
       OR NEW.decision_version IS NULL OR NEW.decision_version<=0 THEN
        RAISE EXCEPTION 'Migration 0062 evidence requires an exact usable AccountId/AccountCode, DefinitionVersion, ConflictId and Owner Decision identity.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT r.account_id INTO v_account_id
      FROM accounting.coa_account_registry r
     WHERE r.account_code=NEW.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
     FOR KEY SHARE;
    IF NOT FOUND OR v_account_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Migration 0062 AccountId/AccountCode pair does not match an existing usable Registry account.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.definition_version INTO v_current_definition_version
      FROM accounting.coa_current_account_definitions d
     WHERE d.account_code=NEW.account_code;
    IF NOT FOUND OR v_current_definition_version IS DISTINCT FROM NEW.definition_version THEN
        RAISE EXCEPTION 'Migration 0062 evidence DefinitionVersion must equal the exact latest immutable AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_allowed
      FROM accounting.coa_conflict_catalog_account_links l
     WHERE l.catalog_version=NEW.catalog_version
       AND l.source_id=NEW.source_id
       AND l.conflict_id=NEW.conflict_id
       AND l.account_code=NEW.account_code
       AND l.decision_ref=NEW.decision_ref
       AND l.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND
       OR v_allowed.account_id IS DISTINCT FROM NEW.account_id
       OR v_allowed.resolution_status IS DISTINCT FROM NEW.resolution_status
       OR v_allowed.entry_snapshot IS DISTINCT FROM NEW.resolution_snapshot THEN
        RAISE EXCEPTION 'Migration 0062 evidence is not an exact allowlisted ConflictId × AccountCode × Owner Decision snapshot.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha,evidence_locator
      INTO v_decision_status,v_decision_sha,v_decision_blob,v_decision_locator
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_decision_status<>'OWNER_DECISION_RECORDED'
       OR v_decision_sha IS NULL OR v_decision_blob IS NULL
       OR v_decision_locator IS NULL OR btrim(v_decision_locator)='' THEN
        RAISE EXCEPTION 'Migration 0062 evidence requires the exact pinned OWNER_DECISION_RECORDED source.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $function$
BEGIN
    RAISE EXCEPTION 'Migration 0062 conflict catalogs, allowlists and decision evidence are append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$function$;

CREATE TRIGGER tr_coa_conflict_catalog_source_guard_0062
BEFORE INSERT ON accounting.coa_conflict_catalog_sources
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_catalog_source_guard_0062();

CREATE TRIGGER tr_coa_conflict_catalog_account_link_guard_0062
BEFORE INSERT ON accounting.coa_conflict_catalog_account_links
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062();

CREATE TRIGGER tr_coa_conflict_resolution_evidence_guard_0062
BEFORE INSERT ON accounting.coa_conflict_resolution_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062();

DO $immutability_triggers$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'coa_conflict_catalog_sources',
        'coa_conflict_catalog_account_links',
        'coa_conflict_resolution_evidence'
    ] LOOP
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()',
            'tr_'||v_table||'_immutable_0062',v_table);
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()',
            'tr_'||v_table||'_no_truncate_0062',v_table);
    END LOOP;
END;
$immutability_triggers$;

REVOKE ALL ON TABLE
    accounting.coa_conflict_catalog_sources,
    accounting.coa_conflict_catalog_account_links,
    accounting.coa_conflict_resolution_evidence
FROM PUBLIC;

REVOKE ALL ON FUNCTION accounting.coa_conflict_catalog_source_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062() FROM PUBLIC;

DO $runtime_acl$
DECLARE
    v_sequence regclass;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
        EXECUTE 'REVOKE ALL ON TABLE accounting.coa_conflict_catalog_sources, accounting.coa_conflict_catalog_account_links, accounting.coa_conflict_resolution_evidence FROM mdgsm_runtime';
    END IF;

    v_sequence := pg_get_serial_sequence(
        'accounting.coa_conflict_resolution_evidence','evidence_id')::regclass;
    IF v_sequence IS NOT NULL THEN
        EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM PUBLIC',v_sequence);
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
            EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM mdgsm_runtime',v_sequence);
        END IF;
    END IF;
END;
$runtime_acl$;

COMMENT ON TABLE accounting.coa_conflict_catalog_sources IS
    'Migration 0062: immutable, source-hash-pinned versions of all Accounting Domain COA conflict catalogs; includes candidates and prohibited identifiers only as source decisions, never as accounts.';
COMMENT ON TABLE accounting.coa_conflict_catalog_account_links IS
    'Migration 0062: immutable allowlist of source-versioned ConflictId × existing usable AccountCode × exact AccountId pairs; candidates and prohibited identifiers are excluded.';
COMMENT ON TABLE accounting.coa_conflict_resolution_evidence IS
    'Migration 0062: append-only conflict-resolution decisions bound to an exact existing AccountId, AccountCode, current AccountDefinition version, ConflictId and OWNER_DECISION_RECORDED decision source; grants no Posting permission.';
COMMENT ON FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062() IS
    'Migration 0062 guard uses pg_advisory_xact_lock(hashtext(account_code),370037), shared with Migration 0037 definition append and Migration 0059 Manual Journal authorization, before verifying the current immutable AccountDefinition version.';

INSERT INTO accounting.coa_conflict_catalog_sources
    (catalog_version,source_id,source_path,source_sha256,source_blob_sha,
     decision_ref,decision_version,catalog_snapshot)
VALUES
    (1,'DOMAIN_PRIMARY',
     'src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs',
     '8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c',
     '682a3796edd3421041255913c8a517994173b387',
     'COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001',1,
     '[{"conflictId":"COA-110701-TAX-ROLE","subject":"110701 — تعارض عنوان پیش‌پرداخت تأمین‌کننده با نقش مالیات خرید قابل استرداد","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"نقش مورد قبول مالک برای 110701 مالیات خرید قابل استرداد (Recoverable Purchase Tax) است، نه پیش‌پرداخت تأمین‌کننده. تعارض عنوان قدیمی باید با نسخه عنوان دو‌زبانه جدید و پیوند شواهد رفع شود؛ عنوان و نسخه تاریخی قبلی حذف یا بازنویسی نمی‌شود.","accountCodes":["110701"],"remainingBlockers":["ثبت نسخه جدید عنوان فارسی/انگلیسی با زنجیره شواهد و حفظ تاریخچه عنوان قبلی.","تعیین TaxMode، TaxTreatment، TaxModeConstraint و تاریخ اثر فقط با Tax Matrix معتبر و تاریخ‌دار.","تکمیل crosswalk دوطرفه FE-06/FE-27 و آزمون‌های مالیات ورودی؛ تا آن زمان Posting مسدود است."],"sourceReferences":["OWN-7C-043","WP06-7C-v0.4","WP06-7B-v0.2","COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001"]},{"conflictId":"COA-6104-LANDED-COST","subject":"6104 — مرزبندی هزینه اداری/عمومی با هزینه تکمیلی خرید","status":"DesignAcceptedBlocked","acceptedResolution":"6104 برای هزینه‌های اداری/عمومی است و حساب عمومی Landed Cost نیست. هزینه تکمیلی فقط وقتی مستقیماً به تحصیل و آماده‌سازی کالای مشخص مربوط و طبق مبنای تخصیص مصوب قابل ردیابی باشد به Cost Layer همان کالا سرمایه‌ای می‌شود؛ هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی خود هزینه می‌شود، نه با انتقال صوری به 6104.","accountCodes":["6104","110801"],"remainingBlockers":["تکمیل سیاست مصوب تفکیک حمل، بیمه، گمرک و سایر هزینه‌ها بر اساس ماهیت اقتصادی.","تعیین مبنای تخصیص، شناسه Cost Layer، گردکردن و جلوگیری از سرمایه‌ای‌سازی تکراری.","تکمیل FE-15، پیوند خرید/رسید/فاکتور و آزمون‌های سرمایه‌ای‌سازی در برابر شناسایی هزینه."],"sourceReferences":["WP06-7B-v0.2","WP06-7B-7C-7D-INTEGRATED-v0.6","OWN-7C-043"]},{"conflictId":"COA-CHEQUE-LIFECYCLE","subject":"110401–110404 — نقش‌های چرخه چک","status":"RoleResolvedLifecycleBlocked","acceptedResolution":"نقش‌ها تثبیت می‌شوند: 110401 چک دریافتی نزد صندوق؛ 110402 چک واگذارشده به بانک؛ 110403 چک در جریان وصول؛ 110404 چک برگشتی در انتظار تعیین تکلیف. برگشت واقعی و تأییدشده فقط یک‌بار طلب اصلی را بازسازی می‌کند؛ انتقال یا برگشت نباید مانده را دوباره‌شماری کند.","accountCodes":["110401","110402","110403","110404"],"remainingBlockers":["تطبیق نسخه عنوان/صفات منبع با نقش‌های مصوب و تعریف Subledger و تاریخچه وضعیت.","تعریف transitionهای مجاز، مدارک بانک/وصول/برگشت و کنترل انتقال یکتا.","تکمیل FE-14 و آزمون عدم دوباره‌شماری و بازسازی یک‌باره دریافتنی؛ Posting فعلاً مسدود است."],"sourceReferences":["OWN-7C-004-R1","WP06-7C-v0.4","WP06-7B-v0.2","Migration-0045-FE-14"]},{"conflictId":"COA-TAX-CONTROL-110701-1109-2109","subject":"110701 / 1109 / 2109 — قرارداد کنترل مالیات ورودی و خروجی","status":"PartiallyResolvedBlocked","acceptedResolution":"تقسیم نقش به‌صورت طراحی تثبیت می‌شود: 1109 حساب کنترل/تجمیع مالیات خرید در مرحله دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت است و فقط پس از اثبات قابلیت بازیافت قانونی و انطباق TaxMode/Tax Matrix به آن منتقل می‌شود؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در مانده GL شناسایی می‌شود: مبلغ ابتدا در 1109 قابل ردیابی است و در صورت احراز شرایط با سند reclassification نسخه‌دار از 1109 به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت بر اساس ماهیت اقتصادی به Cost Layer موجودی یا هزینه مربوط تخصیص می‌یابد. این تفکیک، TaxMode مثبت یا اجرای مالیات را فعال نمی‌کند.","accountCodes":["110701","1109","2109"],"remainingBlockers":["تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار، TaxMode و TaxTreatment هر حساب و هر رویداد با منبع قانونی و تاریخ اثر معتبر.","پیاده‌سازی TaxLine identity و reclassification نسخه‌دار 1109→110701 فقط پس از اثبات قابلیت بازیافت؛ همراه برگشت و idempotency.","اثبات عدم دوباره‌شماری در Tax Subledger، خرید، فروش، اظهارنامه و برگشت؛ TaxMode=0 باید همه Tax Lineها و TaxPostingها را ببندد."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0042"]},{"conflictId":"COA-INVENTORY-TRADEIN-BOUNDARY","subject":"110801–110806 / 110803 / 2111 — کنترل GL موجودی و Trade-In","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110801 تنها کنترل GL موجودی است؛ 110802 تا 110806 طبقه‌بندی‌های زیرمعین موجودی‌اند و GL مستقل موازی نیستند. 110803 موجودی دستگاه کارکرده/Trade-In را فقط پس از احراز مالکیت و پذیرش مستقل نگه می‌دارد. 2111 بدهی مستقل Trade-In به فروشنده است و با موجودی 110803 تهاتر یا خالص نمی‌شود.","accountCodes":["110801","110802","110803","110804","110805","110806","2111"],"remainingBlockers":["تکمیل قرارداد Inventory Subledger، مالک داده و ابعاد لازم برای هر دسته.","تکمیل TradeInId و پیوند دو سند مستقل موجودی و بدهی، با رسید/پذیرش و مدرک مالکیت.","آزمون اتمیک بودن موجودی و دفترکل، ارزش‌گذاری، برگشت، شکست جزئی و جلوگیری از تهاتر 110803/2111."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","WP06-7D-v0.2","Migration-0046"]},{"conflictId":"COA-INVENTORY-SHORTAGE-SUSPENSE","subject":"110808 / 620201 / 2113 / 610801 — کسری و مازاد شمارش","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110808 محل تعلیق کسری موجودی است؛ 620201 با account_status=ACTIVE مصوب Migration 0051 همچنان شناسه تاریخی با محدودیت Canonical/No Posting است و مسیر موازی کسری نیست؛ 2113 محل تعلیق مازاد شمارش است و درآمد خودکار ایجاد نمی‌کند. انتقال به 610801 فقط پس از شمارش/بررسی مستقل، اثبات علت و انتساب قطعی و تأیید لازم مجاز خواهد بود.","accountCodes":["110808","620201","2113","610801"],"remainingBlockers":["تکمیل مالکیت مانده، مدارک شمارش و بازشماری، تأیید مستقل و قاعده رفع تعلیق.","تفکیک زیان قطعی از اختلاف تعلیقی و جلوگیری از شناسایی هم‌زمان در 110808 و 610801.","تکمیل FE-16 و آزمون‌های مثبت/منفی، aging و clearing."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0045-FE-16"]},{"conflictId":"COA-UNALLOCATED-IN-OUT-SEPARATION","subject":"110703 در برابر 2107 — پرداخت خروجی و دریافت ورودی تخصیص‌نیافته","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110703 فقط برای پرداخت خروجی تخصیص‌نیافته است؛ 2107 فقط برای دریافت ورودی تخصیص‌نیافته است. دو جهت جریان مستقل‌اند و نباید با هم تهاتر، خالص‌سازی یا به‌جای Refund Payable استفاده شوند.","accountCodes":["110703","2107"],"remainingBlockers":["تکمیل source document، مالک جریان، ابعاد تخصیص، aging و trigger تخصیص/برگشت هر دو سمت.","تکمیل FE-03/04/05 و FE-12 و آزمون عدم netting و تخصیص/برگشت تکراری."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2"]},{"conflictId":"COA-CASH-IN-TRANSIT-VS-PSP","subject":"1110 در برابر 110302 — وجه نقد فیزیکی در راه و clearing PSP","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"1110 فقط برای وجه نقد فیزیکی در راه است؛ 110302 کنترل clearing مربوط به PSP است. جانشینی یا خالص‌سازی این دو ممنوع است. تطبیق PSP باید مسیر سه‌طرفه دفتر تراکنش سامانه، گزارش تسویه PSP و ردیف صورتحساب بانک را حفظ کند.","accountCodes":["1110","110302"],"remainingBlockers":["تکمیل persistence منابع PSP و بانک، شناسه‌های Provider/Settlement/Transfer و سمت تسویه.","تکمیل تطبیق سه‌طرفه، کارمزد ناخالص/خالص و آزمون عدم تهاتر با وجه نقد فیزیکی."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","Migration-0046"]},{"conflictId":"COA-SUPPLIER-PAYABLE-GRNI","subject":"2101 / 2103 / 2110 / 2114 — تفکیک بدهی فاکتورشده و GRNI","status":"PartiallyResolvedBlocked","acceptedResolution":"2101 بدهی خرید فاکتورشده است؛ 2103 بدهی کالای دریافت‌شده/GRNI کالا است؛ 2114 فقط نامزد بدهی خدمت دریافت‌شده و تأییدشده اما فاکتورنشده، با تعهد پرداخت قابل اثبات است و در وضعیت طراحی باقی می‌ماند؛ 2110 جایگزین 2114 یا 2103 نیست و تا اثبات نقش مستقل، مسدود می‌ماند.","accountCodes":["2101","2103","2110","2114"],"remainingBlockers":["تکمیل FE-20 برای 2114: دریافت و تأیید خدمت، طرف قرارداد، تعهد پرداخت و زمان شناسایی.","تعیین والد، Nature، NormalBalance، Subledger و تاریخ اثر برای 2114 فقط با منبع صریح.","اثبات تفکیک فاکتور، رسید کالا، خدمت و برگشت/اصلاح؛ همه حساب‌ها تا تکمیل شواهد Posting-blocked می‌مانند."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0045-FE-20"]},{"conflictId":"COA-CUSTOMER-REFUND-2115","subject":"2115 و 2107 — بدهی استرداد مشتری","status":"CandidateNotCreated","acceptedResolution":"2115 فقط نامزد مستقل Refund Payable است و هنوز حساب/شناسه/تعریف آن ایجاد نمی‌شود. 2107 دریافت ورودی تخصیص‌نیافته است، نه بدهی بازپرداخت مشتری. این دو نقش باید در چرخه استرداد، شکست پرداخت و تسویه کاملاً جدا بمانند.","accountCodes":["2115","2107"],"remainingBlockers":["اثبات مستقل Nature، نقش، والد، Subledger، رویدادهای مجاز و عدم تداخل با Treasury/Finance.","تصویب چرخه کامل Refund، شکست/برگشت پرداخت، مجوز، idempotency و آزمون‌های مرتبط پیش از ایجاد هر حساب."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7B-v0.2","WP06-7C-v0.4"]},{"conflictId":"COA-EQUITY-3101-3105-OPENING-3199","subject":"3101–3105 و 3199 — حقوق مالکانه و کنترل افتتاحیه","status":"DesignAcceptedBlocked","acceptedResolution":"پیشنهاد طراحی مالک پذیرفته شد: 3101 سرمایه مالک با Nature=Equity و NormalBalance=Credit؛ 3102 حساب جاری مالک با تفکیک Party و NormalBalance=Either؛ 3103 برداشت مالک/ContraEquity با NormalBalance=Debit؛ 3104 نتیجه سال جاری با NormalBalance=Either و بستن سیستمی؛ 3105 تعدیلات سنواتی با NormalBalance=Either و رویداد اصلاحی مستند. 3199 فقط کنترل موقت افتتاحیه است و سرمایه، درآمد یا حساب دائمی حقوق مالکانه نیست. این صفات فعلاً در سطح DESIGN_ONLY هستند و به‌تنهایی Nature/NormalBalance نهایی، تاریخ اثر، مانده افتتاحیه یا مجوز ثبت Canonical را VERIFIED نمی‌کنند.","accountCodes":["3101","3102","3103","3104","3105","3199"],"remainingBlockers":["تکمیل نگاشت مصوب سرمایه/جاری مالک/برداشت/نتیجه سال/تعدیلات سنواتی و مستندات مانده افتتاحیه.","تعیین Subledger/Party، ابعاد، NormalBalance نهایی، رویدادهای بستن و بازگشایی و idempotency.","تکمیل FE-34 و آزمون انتقال کنترل‌شده از 3199؛ تا آن زمان هر پنج حساب حقوق مالکانه مسدود هستند."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2","FE-34"]},{"conflictId":"COA-CONTRA-REVENUE-4201-4203","subject":"4201–4203 — تفکیک برگشت فروش، سایر کاهنده‌ها و تخفیف","status":"DesignAcceptedBlocked","acceptedResolution":"ترتیب طراحی پذیرفته‌شده: 4201 برگشت فروش؛ 4202 سایر کاهنده‌های درآمد به‌جز برگشت و تخفیف؛ 4203 تخفیف. ماهیت طراحی هر سه Contra Revenue با سمت عادی بدهکار است؛ canonical_status=DRAFT آنها حفظ می‌شود و account_status=ACTIVE مصوب Migration 0051 به معنی مجوز ثبت نیست. این تصمیم جای ReasonCode یا crosswalk اجرایی رویداد را نمی‌گیرد.","accountCodes":["4201","4202","4203"],"remainingBlockers":["تکمیل ReasonCodeهای متمایز و نگاشت هر علت به FE و سند مبنا.","تکمیل اثر مالیاتی، مجوز/سقف تخفیف، برگشت جزئی/کامل و آزمون عدم ثبت دوگانه.","حفظ Draft و BLOCKED تا تکمیل Canonical، تاریخ اثر و آزمون‌های FE-10/10b/13."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","FE-13","COA-STAGE1-OWNER-DECISIONS-002"]},{"conflictId":"COA-110807-R1-NO-WIP","subject":"110807 — منع استفاده در R1","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110807 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting مصوب R1 حفظ می‌شود؛ از آن به‌عنوان WIP، دارایی تعمیر یا حساب واسط عملیات تعمیر استفاده نمی‌شود. تاریخچه حفظ می‌شود و هر دامنه آتی نیازمند قرارداد مستقل و تصمیم صریح است.","accountCodes":["110807"],"remainingBlockers":["هر پیشنهاد آینده برای WIP نیازمند تعیین مالکیت/کنترل، لحظه شناسایی، قرارداد RepairOperations و مرز موجودی/هزینه مستقل است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","FE-09","FE-32"]},{"conflictId":"COA-ROUNDING-4107-5106-6205","subject":"4107 / 5106 / 6205 — حساب‌های سود و زیان گردکردن","status":"DesignAcceptedBlocked","acceptedResolution":"4107 برای سود گردکردن و 5106 برای زیان گردکردن از هم جدا می‌مانند؛ 5106 با Nature=Expense و NormalBalance=Debit فقط در سطح طراحی پذیرفته شده است. 6205 با account_status=ACTIVE مصوب Migration 0051 همچنان نقش تاریخی و محدودیت Canonical/No Posting خود را حفظ می‌کند و جایگزین زیان گردکردن نیست. گردکردن در سطح کل سند، یک‌بار با AwayFromZero و حداکثر اختلاف مطلق 1 ریال برای هر سند انجام می‌شود؛ نه در هر ردیف.","accountCodes":["4107","5106","6205"],"remainingBlockers":["اثبات عدم برخورد شناسه/نقش در کل Namespace کدینگ و تطبیق با تعریف نسخه‌دار هر دو حساب.","تعیین تاریخ اثر، رویدادهای مجاز، محل محاسبه و آزمون مبلغ صحیح/مرزی و برگشت؛ 5106 همچنان DESIGN_ONLY و Posting-blocked است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2","O-09"]},{"conflictId":"COA-6204-HISTORICAL","subject":"6204 — شناسه تاریخی با محدودیت Canonical/No Posting","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"6204 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting و عدم بازاستفاده از شناسه حفظ می‌شود. کد جایگزین ساخته نمی‌شود مگر آنکه یک سناریوی مستقل، نقش جدید و تصمیم جداگانه مالک مستند شود.","accountCodes":["6204"],"remainingBlockers":["هیچ حساب/کد جایگزین بدون پرونده نقش مستقل و اثبات عدم هم‌پوشانی ایجاد نمی‌شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","O-05"]},{"conflictId":"COA-CANDIDATE-110301-620202","subject":"110301 و 620202 — معین‌های پیشنهادی ایجادنشده","status":"CandidateNotCreated","acceptedResolution":"110301 و 620202 فقط نامزد بررسی‌اند؛ تا اثبات نقش عملیاتی مستقل، مالک مانده، والد، زیرمعین و عدم دوباره‌شماری با 110302/110801/110808/620201 ایجاد نمی‌شوند.","accountCodes":["110301","620202","110302","110801","110808","620201"],"remainingBlockers":["برای هر نامزد، نقش مستقل و مسیرهای منبع/تطبیق/پاکسازی باید با شواهد و تست مستقل اثبات شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-110809-PROHIBITED","subject":"110809 — شناسه ممنوع","status":"ProhibitedIdentifier","acceptedResolution":"110809 شناسه ممنوع است: AccountId، تعریف، عنوان عملیاتی، سرفصل، معین یا Posting Rule برای آن ایجاد نمی‌شود و هیچ جریان مالی حق استفاده از آن را ندارد.","accountCodes":["110809"],"remainingBlockers":["کنترل ممنوعیت باید در Registry، migration، Domain، API و تمام مسیرهای Posting حفظ و با آزمون منفی پوشش داده شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-CANONICAL-RESTRICTIONS-2102-2106","subject":"2102 و 2106 — محدودیت Canonical/No Posting و منع استفاده از 2106 برای دریافت تخصیص‌نیافته","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"2102 و 2106 طبق Migration 0051 دارای account_status=ACTIVE هستند؛ این وضعیت فنی هیچ مجوز Posting نمی‌دهد و محدودیت Canonical/No Posting مالکانه آنها حفظ می‌شود. تاریخچه حفظ می‌شود. نقش/عنوان 2106 «سایر بدهی‌های جاری» است، نه دریافت تخصیص‌نیافته و نه مقصد چنین دریافت‌هایی. دریافت ورودی تخصیص‌نیافته فقط 2107 است.","accountCodes":["2102","2106","2107"],"remainingBlockers":["حفظ account_status=ACTIVE فنی مصوب Migration 0051، همراه محدودیت Canonical/No Posting؛ هر تغییر نقش یا رفع محدودیت نیازمند شواهد و تصمیم مستقل مالک است.","تکمیل تطبیق سند مبنا، زیرمعین و aging برای 2107؛ هیچ مانده یا رویدادی بین 2106 و 2107 تهاتر نمی‌شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-STRUCTURAL-HEADERS-1104-1108","subject":"1104 / 1106 / 1107 / 1108 — سرفصل‌های ساختاری","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"این چهار حساب سرفصل ساختاری فعال و دارای فرزندند؛ Postable=false و DirectPostingAllowed=false باقی می‌مانند. Nature و NormalBalance فقط به‌صورت صریح NOT_APPLICABLE و با قاعده اجرایی Domain Gate 017 ثبت می‌شوند؛ هیچ سمت بدهکار/بستانکار استنباط نمی‌شود.","accountCodes":["1104","1106","1107","1108"],"remainingBlockers":["AccountClass، تاریخ اثر و سایر صفات نامعلوم Canonical همچنان باید منبع‌دار تکمیل شوند.","دو کانال Manual Journal و Automatic Posting برای سرفصل‌ها و همه حساب‌ها همچنان BLOCKED هستند."],"sourceReferences":["COA-HEADERS-OWNER-DECISION-002","COA-HEADER-NA-DOMAIN-RULE-0061","Migration-0060","Migration-0061"]},{"conflictId":"COA-LEGACY-HEADER-TITLE-FINDINGS","subject":"یافته‌های قدیمی عنوان Canonical سرفصل‌ها در Migration 0042","status":"Superseded","acceptedResolution":"یافته‌های قدیمی که فقط NULL بودن ستون‌های legacy canonical_title_fa/en را برای 1104/1106/1107/1108 گزارش می‌کردند، برای مدل جاری Domain با TitleFa/TitleEn نسخه‌دار در Migration 0060 superseded هستند. این تصمیم مجوز پرکردن ساختگی ستون‌های legacy یا حذف سابقه ممیزی 0042 نیست.","accountCodes":["1104","1106","1107","1108"],"remainingBlockers":["در رجیستر findings باید رابطه superseded-by-0060 ثبت شود؛ رکورد ممیزی 0042 append-only و دست‌نخورده می‌ماند."],"sourceReferences":["Migration-0042","Migration-0060","COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001"]},{"conflictId":"COA-ROUNDING-THRESHOLD-O09","subject":"O-09 — حد آستانه 100,000 ریال","status":"ExplicitlyRejected","acceptedResolution":"آستانه 100,000 ریال صریحاً رد و از سیاست گردکردن حذف شده است؛ هیچ threshold حداقل مبلغی برای گردکردن اعمال نمی‌شود. قاعده پذیرفته‌شده فقط یک‌بار در سطح سند و حداکثر ±1 ریال برای کل سند است.","accountCodes":["4107","5106"],"remainingBlockers":["آزمون‌های integer-IRR باید نبود threshold و حد ±1 ریال در سطح سند را اثبات کنند؛ این سیاست به معنی اجازه Posting برای حساب‌ها نیست."],"sourceReferences":["O-09","WP06-7B-v0.2"]}]'::jsonb),
    (1,'DOMAIN_SUPPLEMENTAL',
     'src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs',
     'fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b',
     '68ab87e0ebf8dac1475268b20188aa2517197751',
     'COA-STAGE1-REMAINING-ACTIVATION-OWNER-001',1,
     '[{"conflictId":"COA-REMAINING-TAX-INPUT-TRIAD","subject":"1109 / 110701 / 2109 — مرزبندی کنترل مالیات ورودی و دارایی بازیافت‌پذیر","status":"PartiallyResolvedBlocked","acceptedResolution":"1109 کنترل/تجمیع مالیات خرید هنگام دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت فقط پس از اثبات شرایط قانونی بازیافت است؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در GL شناسایی می‌شود: ابتدا در 1109 قابل ردیابی است و مبلغ بازیافت‌پذیر با reclassification نسخه‌دار به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت به Cost Layer موجودی یا هزینه واقعی تخصیص می‌یابد.","accountCodes":["1109","110701","2109"],"remainingBlockers":["تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار و طبقه‌بندی recoverable/non-recoverable برای هر کالا/خدمت/مؤدی.","پیاده‌سازی TaxLine identity، reclassification 1109→110701 و تست عدم دوباره‌شماری و برگشت.","TaxMode=0 فعلی باید تمام TaxLine/TaxPostingها را متوقف نگه دارد."],"sourceReferences":["Migration-0046","WP06-7C-v0.4","WP06-7B-v0.2-FE-06","WP06-7B-v0.2-FE-27"]},{"conflictId":"COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE","subject":"TaxMode=0 — دروازه قانونی و عملیاتی مالیات","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"در R1، TaxMode=0 رفتار نرم‌افزار است: هیچ TaxLine/TaxPosting از UI/API/Manual/Import/Integration/Retry و هیچ e-invoice/TaxIntegration تولید نمی‌شود. این مقدار نرخ قانونی صفر، معافیت یا اعلام عدم شمول نیست. هر TaxMode مثبت نیازمند Legal Gate و Tax Matrix نسخه‌دار/تاریخ‌دار با منبع قانونی جاری و آزمون همه کانال‌هاست.","accountCodes":["110701","1109","2109"],"remainingBlockers":["تعیین وضعیت و طبقه مالیاتی کسب‌وکار و شناسه کالا/خدمت قبل از هر TaxMode مثبت.","ایجاد Tax Matrix version/effective-date و منبع قانونی برای هر قلم؛ نرخ یا استثنا hard-code نشود.","تا عبور از Legal Gate، TaxMode=0 و e-invoice/TaxIntegration خاموش می‌مانند."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P29","WP06-7B-v0.2-FE-27","Migration-0046"]},{"conflictId":"COA-REMAINING-EFFECTIVE-DATE-POLICY","subject":"EffectiveFrom/EffectiveTo — تاریخ اثر نسخه‌دار حساب‌ها","status":"PartiallyResolvedBlocked","acceptedResolution":"EffectiveFrom/EffectiveTo برای هر AccountDefinition باید از منبع معتبر یا تصمیم صریح مالک با تاریخ دقیق بیاید؛ زمان migration، ایجاد رکورد یا تصویب این تصمیم به‌تنهایی تاریخ اثر حساب نیست. هر سند نهایی نسخه دقیق AccountDefinition را نگه می‌دارد؛ تغییر آینده نسخه append-only جدید می‌سازد و اسناد گذشته را بازتفسیر نمی‌کند. برای هیچ حساب باز، تاریخ واحد یا پیش‌فرض سراسری ساخته نمی‌شود.","accountCodes":["110701","1109","2109","2114","3101","3102","3103","3104","3105","4107","5106","4201","4202","4203","6104"],"remainingBlockers":["بازیابی تاریخ اثر از منبع حساب/قرارداد/قانون یا ثبت تاریخ صریح آینده‌نگر با تصمیم جداگانه مالک.","تکمیل temporal validation، عدم retroactive mutation و FK نسخه تعریف در JournalLine.","تا ثبت تاریخ مستند، EffectiveFrom unresolved می‌ماند و Posting مرتبط BLOCKED است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0060","Migration-0059"]},{"conflictId":"COA-REMAINING-EQUITY-3101-3105","subject":"3101–3105 — نقش و سمت عادی طراحی حقوق مالکانه","status":"DesignAcceptedBlocked","acceptedResolution":"Nature هر پنج حساب در سطح طراحی Equity است: 3101 سرمایه مالک/Credit؛ 3102 جاری مالک با تفکیک Owner/Party و Either؛ 3103 برداشت مالک با نقش ContraEquity، اما Nature=Equity و Debit؛ 3104 نتیجه سال جاری با Either و فقط بستن سیستمی؛ 3105 تعدیلات سنواتی با Either و فقط اصلاح دوره قبل با سند اصلاحی و مرجع دوره. تصمیم جدید، ابهام پیشین 3105 را فقط در سطح نقش و جهت طراحی supersede می‌کند؛ هیچ صفتی به همین علت VERIFIED یا قابل Posting نمی‌شود. 3199 کنترل موقت افتتاحیه باقی می‌ماند و هیچ انتقال خودکار به حقوق مالکانه ندارد.","accountCodes":["3101","3102","3103","3104","3105","3199"],"remainingBlockers":["تکمیل source lineage، AccountClass، EffectiveFrom/To و اسناد مانده افتتاحیه هر حساب.","تکمیل Owner/Party Subledger برای 3102، کنترل دستی و رویدادهای سیستمی برای 3104/3105 و قاعده دوره/اصلاح سنواتی.","تکمیل FE-28/FE-34/FE-38، آزمون بستن تکرارپذیر و انتقال کنترل‌شده از 3199؛ هر پنج حساب No Posting می‌مانند."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P02","Migration-0045-COA-S4-EQUITY-3101-3105","WP06-7B-v0.2-FE-34","WP06-7B-v0.2-FE-38"]},{"conflictId":"COA-REMAINING-REASONCODE-4201-4203","subject":"4201–4203 — مالکیت کاتالوگ ReasonCode و تفکیک چرخه‌ها","status":"PartiallyResolvedBlocked","acceptedResolution":"4201=Sales Return، 4202=تعدیل صورتحساب/قرارداد غیر از برگشت و تخفیف، 4203=Sales Discount؛ Nature=ContraRevenue و NormalBalance=Debit برای هر سه در سطح طراحی. کاتالوگ ReasonCode باید در مالک Sales/Pricing، بسته، نسخه‌دار و تاریخ‌دار باشد؛ Accounting فقط شناسه/نسخه reason و سند مبدأ را مصرف می‌کند. تا زمان وجود کاتالوگ، هیچ reason value یا OTHER ساختگی پذیرفته نمی‌شود و سه حساب canonical_status=DRAFT می‌مانند. برگشت فیزیکی FE-10b و Refund FE-12 مستقل‌اند.","accountCodes":["4201","4202","4203"],"remainingBlockers":["ایجاد کاتالوگ بسته و نسخه‌دار ReasonCode در مالک Sales/Pricing؛ هیچ مقدار generic OTHER مجاز نیست.","تکمیل نگاشت دوجهته ReasonCode→FE→420x، سند مبدأ/ردیف، مجوز تخفیف/اصلاح، Tax treatment و برگشت جزئی/کامل.","تکمیل FE-10/FE-10b/FE-12/FE-13 و تست برگشت فیزیکی، credit note و cash refund به‌صورت مجزا."],"sourceReferences":["Migration-0045-COA-S4-CONTRA-REVENUE","WP06-7B-v0.2-FE-13","WP06-7D-v0.2-GATE-014"]},{"conflictId":"COA-REMAINING-SERVICE-GRNI-2114","subject":"2114 — بدهی خدمت تأییدشده؛ منع Posting بدون counterpart مجاز در R1","status":"DesignAcceptedBlocked","acceptedResolution":"2114 فقط بدهی خدمت دریافت‌شده/تأییدشده با تعهد پرداخت اثبات‌پذیر است؛ 2101 برای خرید فاکتورشده و 2103 فقط برای GRNI کالای فیزیکی است؛ 2110 جایگزین هیچ‌یک نیست. با توجه به P-22، منع WIP در 110807 در R1 و BLOCKED بودن 5103، تا تعیین counterpart بدهکار مجاز و لحظه شناخت هزینه/دارایی، 2114 در R1 DESIGN_ONLY و No Posting می‌ماند و هیچ Journal یک‌طرفه‌ای مجاز نیست.","accountCodes":["2114","2101","2103","2110","5103","110807"],"remainingBlockers":["ثبت خدمت واقعی، پذیرش، SupplierParty و تعهد پرداخت قابل اثبات؛ PO به‌تنهایی کافی نیست.","تعیین رویداد و counterpart با رعایت P-22 و بدون استفاده از 110807/5103 به‌عنوان fallback.","تکمیل FE-20، invoice settlement/credit note/reversal، Subledger و آزمون اتمیک قبل از هر Posting Release."],"sourceReferences":["Migration-0045-COA-S4-FE20-2114","WP06-7C-v0.4","WP06-7B-v0.2-FE-20","MDG-ARCH-MASTER-001-v3.0.4-P22"]},{"conflictId":"COA-REMAINING-REFUND-2115","subject":"2115 — پیشنهاد نقش Refund Payable بدون ایجاد/رزرو حساب","status":"CandidateNotCreated","acceptedResolution":"پیشنهاد طراحی آینده 2115 یک بدهی مستقل استرداد وجه مشتری است، نه 2107 (دریافت ناشناس/تخصیص‌نیافته)، نه 2105 (پیش‌دریافت مشتری) و نه برگشت فیزیکی کالا. در صورت تصویب مستقل، Nature=Liability و NormalBalance=Credit و Subledger دارای RefundId، CustomerPartyId، OriginalSalesDocument/Line، RefundAuthorizationId و PaymentAttempt/PaymentId خواهد بود. تعهد بازپرداخت با مجوز و مبلغ قابل اثبات شناسایی می‌شود؛ پرداخت موفق بدهی را تسویه می‌کند و تلاش ناموفق بدهی را باز نگه می‌دارد. این تصمیم اجازه ایجاد، رزرو یا استفاده از 2115 نیست.","accountCodes":["2115","2107","2105"],"remainingBlockers":["تصمیم مستقل مالک برای ایجاد/رزرو 2115 و تعیین Parent/Level/EffectiveFrom با منبع صریح.","تأیید قرارداد Treasury/Sales برای refund authorization، cash-vs-credit, success/failure, reversal و idempotency.","آزمون اتصال به فروش اصلی، سقف cumulative refund، عدم ایجاد وجه صرفاً از برگشت فیزیکی و تطبیق Subledger/GL."],"sourceReferences":["Migration-0045-COA-S4-CUSTOMER-REFUND-2115","WP06-7B-v0.2-FE-12","MDG-ARCH-MASTER-001-v3.0.4-FE-12"]},{"conflictId":"COA-REMAINING-LANDED-COST-O39","subject":"6104 / P-12 / O-39 — عدم تعیین حد اهمیت ریالی بدون منبع","status":"PartiallyResolvedBlocked","acceptedResolution":"6104 حساب هزینه اداری/عمومی است و مقصد عمومی Landed Cost نیست. هزینه تکمیلی فقط اگر جدا از فاکتور، مستقیم، مستند و قابل انتساب به کالای مشخص باشد، با Allocation Basis متناسب با نوع هزینه به Cost Layer همان کالا تخصیص می‌یابد؛ مبلغی که قبلاً در فاکتور خرید منظور شده دوباره سرمایه‌ای نمی‌شود. هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی به هزینه مربوط می‌رود، نه خودکار به 6104. O-39/P-12 هنوز هیچ حد اهمیت ریالی پذیرفته‌شده‌ای ندارد؛ تا تصویب منبع یا تصمیم مستقل، هیچ آستانه عددی حدسی اعمال نمی‌شود.","accountCodes":["6104","110801"],"remainingBlockers":["تکمیل ماتریس نوع هزینه (حمل، بیمه، گمرک، کارمزد و سایر) با direct attribution و عدم تکرار هزینه داخل فاکتور.","تعیین Allocation Basis و CostLayer identity برای هر نوع هزینه و آزمون جمع/تخصیص/برگشت.","تعیین تکلیف حد اهمیت O-39 فقط از منبع معتبر یا تصمیم مستقل؛ تا آن زمان threshold ریالی تعریف نمی‌شود."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P12","O-39","WP06-7B-v0.2-FE-15","WP06-7C-v0.4"]},{"conflictId":"COA-REMAINING-PSP-110302","subject":"110302 — جداسازی مانده‌های بدهکار/بستانکار PSP و عدم خالص‌سازی","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"سیاست دوطرفه 110302 پذیرفته است: مانده بدهکار (receivable from PSP) و مانده بستانکار (funds/settlement payable to PSP) باید در دو سطر مستقل گزارش شوند؛ خالص‌کردن آن‌ها یا تهاتر با 1110 وجه نقد فیزیکی در راه ممنوع است. تطبیق هر سمت باید به تراکنش PSP، settlement batch و ردیف بانک لینک شود.","accountCodes":["110302","1110"],"remainingBlockers":["تکمیل گزارش دوطرفه و reconciliation مستقل هر سمت به PSP Subledger و GL.","آزمون gross/net fee، settlement، chargeback، reversal و عدم دوباره‌شماری."],"sourceReferences":["WP06-7C-v0.4","O-62","Migration-0046"]},{"conflictId":"COA-REMAINING-P18-7101","subject":"7101 / P-18 — منع ایجاد حساب و اثر مالی تا احراز منبع تضمین چک","status":"CandidateNotCreated","acceptedResolution":"تا دریافت منبع معتبر P-18/COA و تعیین ماهیت، NormalBalance و Statement Mapping، حساب 7101 یا هر حساب تضمین جایگزین ایجاد/رزرو نمی‌شود و ابزار چک تضمین هیچ اثر بر وجه نقد، دریافتنی، بدهی یا Credit Exposure ندارد. چک تضمین وجه وصول‌شده یا تسویه‌شده نیست.","accountCodes":["7101"],"remainingBlockers":["بازیابی و پذیرش منبع معتبر P-18/COA و تعیین lifecycle، owner، Nature/NormalBalance و statement mapping.","آزمون مثبت/منفی جداسازی Cheque Instrument از Cash/AR/Exposure؛ تا آن زمان هیچ journal یا limit reduction."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P18","O-58"]},{"conflictId":"COA-REMAINING-2110","subject":"2110 — نقش مستقل تأییدنشده؛ عدم جایگزینی 2114/2103","status":"PartiallyResolvedBlocked","acceptedResolution":"2110 فقط عنوان Accrued Expenses Payable دارد و نقش مستقل آن در مدل/منبع فعلی اثبات نشده است؛ جایگزین بدهی کالای GRNI در 2103 یا بدهی خدمت GRNI طراحی‌شده در 2114 نیست. تا اثبات counterparty، recognition trigger، Subledger و عدم هم‌پوشانی، 2110 برای رویدادهای FE-06/FE-20 استفاده نمی‌شود.","accountCodes":["2110","2103","2114"],"remainingBlockers":["تعیین نمونه اقتصادی مستقل، منبع سند، زمان شناخت، طرف حساب و aging policy.","اثبات عدم هم‌پوشانی با AP invoice، goods GRNI و service GRNI و اخذ تصمیم مستقل مالک."],"sourceReferences":["WP06-7C-v0.4","Migration-0046","WP06-7B-v0.2-FE-20"]},{"conflictId":"COA-REMAINING-POSTING-RELEASE-BOUNDARY","subject":"81 حساب / Manual / Automatic — تفکیک تکمیل سیاست از مجوز Posting","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"هیچ حسابی صرفاً با account_status=ACTIVE یا تأیید طراحی قابل ثبت نمی‌شود. Manual Journal فقط با Canonical evidence کامل، تاریخ اثر معتبر، exact definition version، Owner decision، مجوز/SoD و guard دیتابیس؛ Automatic Posting فقط با FE Rule مثبت و نسخه‌دار، Source Validator، Subledger/Atomicity proof، replay/reversal tests و Posting Release مستقل قابل فعال‌سازی است. تا آن زمان هر دو کانال BLOCKED هستند.","accountCodes":["110701","1109","2109","2114","3101","3102","3103","3104","3105","4107","5106","4201","4202","4203","6104"],"remainingBlockers":["تکمیل 30 فیلد Canonical هر AccountDefinition و تمام شواهد required verified.","تکمیل FE↔COA↔Test traceability و zero orphan scan.","تأیید مستقل ناظر و Posting Release جداگانه برای هر کانال/دامنه."],"sourceReferences":["Migration-0058","Migration-0059","Migration-0060","Migration-0061","WP06-7B-v0.2","WP06-7D-v0.2"]}]'::jsonb);

-- Derive the allowlist directly from the pinned Domain snapshots and live Registry.
-- Six candidate/prohibited source references are intentionally filtered out:
-- 110301, 2115, 620202, 7101 and prohibited 110809. No synthetic NO_CONFLICT rows.
INSERT INTO accounting.coa_conflict_catalog_account_links
    (catalog_version,source_id,conflict_id,account_code,account_id,
     decision_ref,decision_version,resolution_status,entry_snapshot)
SELECT s.catalog_version,s.source_id,catalog_entry.entry->>'conflictId',account_ref.account_code,r.account_id,
       s.decision_ref,s.decision_version,catalog_entry.entry->>'status',catalog_entry.entry
  FROM accounting.coa_conflict_catalog_sources s
 CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
 CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
  JOIN accounting.coa_account_registry r
    ON r.account_code=account_ref.account_code
   AND r.record_kind='ACCOUNT'
   AND r.account_id IS NOT NULL
   AND r.account_code<>'110809'
 WHERE s.catalog_version=1
 ORDER BY s.source_id,catalog_entry.entry->>'conflictId',account_ref.account_code;

-- Seed one first-class evidence record for each applicable pair, using the exact
-- current immutable AccountDefinition version observed under the shared account lock.
INSERT INTO accounting.coa_conflict_resolution_evidence
    (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
     decision_ref,decision_version,resolution_status,resolution_snapshot)
SELECT l.catalog_version,l.source_id,l.conflict_id,l.account_code,l.account_id,
       d.definition_version,l.decision_ref,l.decision_version,l.resolution_status,l.entry_snapshot
  FROM accounting.coa_conflict_catalog_account_links l
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=l.account_code
 WHERE l.catalog_version=1
 ORDER BY l.account_code,l.conflict_id;

DO $postconditions$
DECLARE
    v_entries integer;
    v_conflicts integer;
    v_raw_pairs integer;
    v_distinct_codes integer;
    v_registered_codes integer;
    v_allowlist integer;
    v_evidence integer;
    v_exact_bindings integer;
    v_excluded_catalog_pairs integer;
BEGIN
    SELECT COALESCE(sum(jsonb_array_length(catalog_snapshot)),0)::integer
      INTO v_entries
      FROM accounting.coa_conflict_catalog_sources
     WHERE catalog_version=1;

    SELECT count(DISTINCT catalog_entry.entry->>'conflictId')::integer,
           count(*)::integer,
           count(DISTINCT account_ref.account_code)::integer
      INTO v_conflicts,v_raw_pairs,v_distinct_codes
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
     WHERE s.catalog_version=1;

    SELECT count(DISTINCT l.account_code)::integer
      INTO v_registered_codes
      FROM accounting.coa_conflict_catalog_account_links l
     WHERE l.catalog_version=1;

    SELECT count(*)::integer INTO v_allowlist
      FROM accounting.coa_conflict_catalog_account_links
     WHERE catalog_version=1;

    SELECT count(*)::integer INTO v_evidence
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1;

    SELECT count(*)::integer INTO v_exact_bindings
      FROM accounting.coa_conflict_resolution_evidence e
      JOIN accounting.coa_account_registry r
        ON r.account_code=e.account_code AND r.account_id=e.account_id
       AND r.record_kind='ACCOUNT'
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.catalog_version=1;

    SELECT count(*)::integer INTO v_excluded_catalog_pairs
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') account_ref(account_code)
     WHERE s.catalog_version=1
       AND account_ref.account_code IN ('110301','2115','620202','7101','110809');

    IF (SELECT count(*) FROM accounting.coa_conflict_catalog_sources WHERE catalog_version=1)<>2
       OR v_entries<>33 OR v_conflicts<>33 OR v_raw_pairs<>127
       OR v_distinct_codes<>54 OR v_registered_codes<>49
       OR v_excluded_catalog_pairs<>6
       OR v_allowlist<>121 OR v_evidence<>121 OR v_exact_bindings<>121 THEN
        RAISE EXCEPTION 'Migration 0062 reconciliation mismatch: entries %, ConflictIds %, raw pairs %, Domain codes %, registered codes %, allowlist %, evidence %.',
            v_entries,v_conflicts,v_raw_pairs,v_distinct_codes,v_registered_codes,v_allowlist,v_evidence
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_conflict_catalog_account_links
         WHERE account_code IN ('110301','2115','620202','7101','110809')
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_conflict_resolution_evidence
         WHERE account_code IN ('110301','2115','620202','7101','110809')
            OR account_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration 0062 must not create AccountId-bound allowlist/evidence for uncreated candidates or prohibited 110809.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_conflict_resolution_evidence e
          LEFT JOIN accounting.coa_account_registry r
            ON r.account_code=e.account_code
           AND r.account_id=e.account_id
           AND r.record_kind='ACCOUNT'
          LEFT JOIN accounting.coa_current_account_definitions d
            ON d.account_code=e.account_code
         WHERE e.catalog_version=1
           AND (r.account_code IS NULL OR d.definition_version IS DISTINCT FROM e.definition_version)
    ) THEN
        RAISE EXCEPTION 'Migration 0062 contains an evidence row with a stale DefinitionVersion or mismatched AccountId.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR EXISTS (
           SELECT 1 FROM accounting.coa_financial_events
            WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')
       )
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_channel_dispositions
            WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
              AND disposition<>'BLOCKED'
       ) THEN
        RAISE EXCEPTION 'Migration 0062 changed or observed a non-blocked 81-account/39-event Posting invariant.'
            USING ERRCODE='55000';
    END IF;
END;
$postconditions$;

SELECT 'PASS: Migration 0062 pinned both Domain catalog versions and Owner Decision sources; 33 ConflictIds, 54 catalog codes, 49 existing account codes, 121 exact allowlist pairs and 121 current-definition evidence rows; candidates/prohibited 110809 excluded; all 81 accounts and 39 Posting events remain fail-closed.' AS result;

       OR v_database_marker NOT LIKE 'MDGSM_DISPOSABLE_TEST_DB;%' THEN
        RAISE EXCEPTION 'Migration 0062 is authorized only for explicitly marked run-scoped disposable databases; NO PRODUCTION APPLY until separate authorization.'
            USING ERRCODE='55000';
    END IF;
END;
$execution_scope_gate$;

DO $prerequisite_check$
BEGIN
    IF to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.posting_rule_versions') IS NULL
       OR to_regclass('accounting.posting_source_module_registry') IS NULL
       OR to_regclass('accounting.coa_account_channel_dispositions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0062 requires the immutable COA, definition, event and Posting fail-closed foundations.'
            USING ERRCODE='55000';
    END IF;
    IF to_regclass('accounting.coa_conflict_catalog_sources') IS NOT NULL
       OR to_regclass('accounting.coa_conflict_catalog_account_links') IS NOT NULL
       OR to_regclass('accounting.coa_conflict_resolution_evidence') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0062 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;
END;
$prerequisite_check$;

-- Serialize the source snapshot and its initial AccountDefinition bindings against
-- concurrent registry/definition/decision appends. The per-account advisory lock
-- below is still required by each insert and is deliberately identical to 0037/0059.
LOCK TABLE accounting.coa_account_registry,
           accounting.coa_account_definitions,
           accounting.coa_decision_evidence,
           accounting.coa_financial_events,
           accounting.coa_account_decision_links,
           accounting.coa_account_channel_dispositions,
           accounting.posting_rule_versions,
           accounting.posting_source_module_registry
    IN SHARE ROW EXCLUSIVE MODE;

DO $baseline_preflight$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81 THEN
        RAISE EXCEPTION 'Migration 0062 requires exactly 81 existing usable accounts with 81 current immutable definitions.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code='110809'
           AND record_kind='PROHIBITED_IDENTIFIER'
           AND account_id IS NULL
           AND owner_disposition='PROHIBITED'
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 requires the 110809 prohibited sentinel with no AccountId or definition.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code IN ('110301','2115','620202','7101')
    ) THEN
        RAISE EXCEPTION 'Migration 0062 candidate identifiers must remain uncreated and receive no AccountId-bound evidence.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'Migration 0062 refuses any pre-existing account-level Posting activation.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR EXISTS (
           SELECT 1 FROM accounting.coa_financial_events
            WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')
       ) THEN
        RAISE EXCEPTION 'Migration 0062 requires all 39 Financial Events to remain Posting-blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0062 requires zero Accepted Posting Rules and zero Active source validators.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_channel_dispositions
         WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
           AND disposition<>'BLOCKED'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 requires Manual Journal and Automatic Posting channel dispositions to remain BLOCKED.'
            USING ERRCODE='55000';
    END IF;
END;
$baseline_preflight$;

-- The two Product Owner decision sources are appended to the existing authoritative
-- decision ledger. Existing rows are never updated or overwritten; a collision with
-- different metadata stops this transaction.
INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md',
     'afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a',
     '74aa3daf999691eb73c9782cd7d74383f8cfdebb',
     'Whole owner decision v0.2; conflict-resolution decisions and explicit non-Posting boundary'),
    ('COA-STAGE1-REMAINING-ACTIVATION-OWNER-001',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md',
     '18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e',
     'ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab',
     'Whole owner decision v0.1; remaining activation decisions and explicit non-Posting boundary')
ON CONFLICT (decision_ref,decision_version) DO NOTHING;

DO $owner_decision_pin$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md'
           AND source_sha256='afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a'
           AND source_blob_sha='74aa3daf999691eb73c9782cd7d74383f8cfdebb'
           AND evidence_locator='Whole owner decision v0.2; conflict-resolution decisions and explicit non-Posting boundary'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md'
           AND source_sha256='18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e'
           AND source_blob_sha='ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab'
           AND evidence_locator='Whole owner decision v0.1; remaining activation decisions and explicit non-Posting boundary'
    ) THEN
        RAISE EXCEPTION 'Migration 0062 Owner DecisionRef/Version evidence does not match the two pinned Product Owner sources.'
            USING ERRCODE='55000';
    END IF;
END;
$owner_decision_pin$;

CREATE TABLE accounting.coa_conflict_catalog_sources (
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL CHECK (btrim(source_id)<>'' AND source_id=btrim(source_id)),
    source_path text NOT NULL CHECK (btrim(source_path)<>'' AND source_path=btrim(source_path)),
    source_sha256 char(64) NOT NULL CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
    source_blob_sha char(40) NOT NULL CHECK (source_blob_sha ~ '^[0-9a-f]{40}$'),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    catalog_snapshot jsonb NOT NULL CHECK (jsonb_typeof(catalog_snapshot)='array'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (catalog_version,source_id),
    UNIQUE (catalog_version,source_id,decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (jsonb_array_length(catalog_snapshot)>0),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_conflict_catalog_account_links (
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL,
    conflict_id text NOT NULL CHECK (btrim(conflict_id)<>'' AND conflict_id=btrim(conflict_id)),
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    resolution_status text NOT NULL CHECK (resolution_status IN (
        'PolicyResolvedCanonicalBlocked','RoleResolvedLifecycleBlocked','DesignAcceptedBlocked',
        'PartiallyResolvedBlocked','CandidateNotCreated','ProhibitedIdentifier','Superseded','ExplicitlyRejected'
    )),
    entry_snapshot jsonb NOT NULL CHECK (jsonb_typeof(entry_snapshot)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (catalog_version,conflict_id,account_code),
    UNIQUE (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version),
    FOREIGN KEY (catalog_version,source_id,decision_ref,decision_version)
        REFERENCES accounting.coa_conflict_catalog_sources
            (catalog_version,source_id,decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_code)
        REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    FOREIGN KEY (account_id)
        REFERENCES accounting.coa_account_registry(account_id) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (entry_snapshot->>'conflictId'=conflict_id),
    CHECK (entry_snapshot->>'status'=resolution_status),
    CHECK ((entry_snapshot->'accountCodes') ? account_code),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_conflict_resolution_evidence (
    evidence_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL,
    conflict_id text NOT NULL,
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    resolution_status text NOT NULL CHECK (resolution_status IN (
        'PolicyResolvedCanonicalBlocked','RoleResolvedLifecycleBlocked','DesignAcceptedBlocked',
        'PartiallyResolvedBlocked','CandidateNotCreated','ProhibitedIdentifier','Superseded','ExplicitlyRejected'
    )),
    resolution_snapshot jsonb NOT NULL CHECK (jsonb_typeof(resolution_snapshot)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (catalog_version,source_id,conflict_id,account_code,definition_version,decision_ref,decision_version),
    FOREIGN KEY (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version)
        REFERENCES accounting.coa_conflict_catalog_account_links
            (catalog_version,source_id,conflict_id,account_code,decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_id)
        REFERENCES accounting.coa_account_registry(account_id) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (resolution_snapshot->>'conflictId'=conflict_id),
    CHECK (resolution_snapshot->>'status'=resolution_status),
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_coa_conflict_resolution_evidence_account
    ON accounting.coa_conflict_resolution_evidence(account_id,account_code,definition_version);
CREATE INDEX ix_coa_conflict_resolution_evidence_conflict
    ON accounting.coa_conflict_resolution_evidence(catalog_version,conflict_id,account_code);

-- Every source snapshot must have a pinned Owner Decision ledger row and unique
-- ConflictId entries. The table is private to the schema/migration owner.
CREATE FUNCTION accounting.coa_conflict_catalog_source_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_status text;
    v_sha char(64);
    v_blob char(40);
BEGIN
    -- This migration accepts only the two exact Domain source files authorized
    -- by the WG-0 reservation. A later source revision requires a new migration
    -- that explicitly pins its new SHA-256, Git blob SHA and Owner Decision.
    IF NEW.catalog_version<>1 THEN
        RAISE EXCEPTION 'Migration 0062 accepts only the explicitly pinned Domain catalog version 1.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.source_id='DOMAIN_PRIMARY' THEN
        IF NEW.source_path IS DISTINCT FROM 'src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs'
           OR NEW.source_sha256 IS DISTINCT FROM '8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c'
           OR NEW.source_blob_sha IS DISTINCT FROM '682a3796edd3421041255913c8a517994173b387'
           OR NEW.decision_ref IS DISTINCT FROM 'COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001'
           OR NEW.decision_version IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION 'Migration 0062 DOMAIN_PRIMARY path, SHA-256, Git blob or Owner Decision pin does not match the authorized source.'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.source_id='DOMAIN_SUPPLEMENTAL' THEN
        IF NEW.source_path IS DISTINCT FROM 'src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs'
           OR NEW.source_sha256 IS DISTINCT FROM 'fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b'
           OR NEW.source_blob_sha IS DISTINCT FROM '68ab87e0ebf8dac1475268b20188aa2517197751'
           OR NEW.decision_ref IS DISTINCT FROM 'COA-STAGE1-REMAINING-ACTIVATION-OWNER-001'
           OR NEW.decision_version IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION 'Migration 0062 DOMAIN_SUPPLEMENTAL path, SHA-256, Git blob or Owner Decision pin does not match the authorized source.'
                USING ERRCODE='23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Migration 0062 source_id is not an authorized Domain catalog identity.'
            USING ERRCODE='23514';
    END IF;

    IF jsonb_typeof(NEW.catalog_snapshot)<>'array'
       OR jsonb_array_length(NEW.catalog_snapshot)=0
       OR EXISTS (
           SELECT 1
             FROM jsonb_array_elements(NEW.catalog_snapshot) AS catalog_entry(entry)
            WHERE jsonb_typeof(catalog_entry.entry)<>'object'
               OR NULLIF(catalog_entry.entry->>'conflictId','') IS NULL
               OR NULLIF(catalog_entry.entry->>'subject','') IS NULL
               OR NULLIF(catalog_entry.entry->>'acceptedResolution','') IS NULL
               OR jsonb_typeof(catalog_entry.entry->'accountCodes')<>'array'
               OR jsonb_array_length(catalog_entry.entry->'accountCodes')=0
               OR jsonb_typeof(catalog_entry.entry->'remainingBlockers')<>'array'
               OR jsonb_typeof(catalog_entry.entry->'sourceReferences')<>'array'
               OR NULLIF(catalog_entry.entry->>'status','') IS NULL
       )
       OR EXISTS (
           SELECT 1
             FROM jsonb_array_elements(NEW.catalog_snapshot) AS catalog_entry(entry)
            GROUP BY catalog_entry.entry->>'conflictId'
           HAVING count(*)<>1
       ) THEN
        RAISE EXCEPTION 'Migration 0062 source catalog must be a non-empty, unique and complete versioned Domain snapshot.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha
      INTO v_status,v_sha,v_blob
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_status<>'OWNER_DECISION_RECORDED'
       OR v_sha IS NULL OR v_blob IS NULL THEN
        RAISE EXCEPTION 'Migration 0062 catalog source requires exact OWNER_DECISION_RECORDED evidence with pinned SHA-256 and Git blob SHA.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

-- The allowlist itself is not a free-form decision source. Its account pair must
-- be present in the exact source snapshot, map to the Registry's real AccountId,
-- and retain the same owner-decision provenance.
CREATE FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_entry jsonb;
    v_source_decision_ref text;
    v_source_decision_version smallint;
    v_decision_status text;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT account_id INTO v_account_id
      FROM accounting.coa_account_registry
     WHERE account_code=NEW.account_code
       AND record_kind='ACCOUNT'
       AND account_id IS NOT NULL
     FOR KEY SHARE;
    IF NOT FOUND OR v_account_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Migration 0062 allowlist AccountId must match the exact usable Registry AccountCode.'
            USING ERRCODE='23514';
    END IF;

    SELECT s.decision_ref,s.decision_version,
           (SELECT catalog_entry.entry
              FROM jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
             WHERE catalog_entry.entry->>'conflictId'=NEW.conflict_id
               AND (catalog_entry.entry->'accountCodes') ? NEW.account_code)
      INTO v_source_decision_ref,v_source_decision_version,v_entry
      FROM accounting.coa_conflict_catalog_sources s
     WHERE s.catalog_version=NEW.catalog_version
       AND s.source_id=NEW.source_id
     FOR KEY SHARE;

    IF NOT FOUND OR v_entry IS NULL
       OR v_source_decision_ref IS DISTINCT FROM NEW.decision_ref
       OR v_source_decision_version IS DISTINCT FROM NEW.decision_version
       OR v_entry IS DISTINCT FROM NEW.entry_snapshot
       OR v_entry->>'status' IS DISTINCT FROM NEW.resolution_status THEN
        RAISE EXCEPTION 'Migration 0062 allowlist requires an exact ConflictId × AccountCode member of its immutable Domain source version.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status INTO v_decision_status
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_decision_status<>'OWNER_DECISION_RECORDED' THEN
        RAISE EXCEPTION 'Migration 0062 allowlist requires OWNER_DECISION_RECORDED DecisionRef/Version.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

-- This is the authoritative AccountId/AccountCode/DefinitionVersion guard.
-- It takes the exact same per-account advisory lock as Migration 0037's
-- coa_guard_definition_insert() and Migration 0059's Manual Journal guard.
CREATE FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_current_definition_version integer;
    v_allowed accounting.coa_conflict_catalog_account_links%ROWTYPE;
    v_decision_status text;
    v_decision_sha char(64);
    v_decision_blob char(40);
    v_decision_locator text;
BEGIN
    IF NEW.account_code IS NULL OR NEW.account_code !~ '^[1-9][0-9]{3,5}$'
       OR NEW.account_code='110809'
       OR NEW.account_id IS NULL
       OR NEW.definition_version IS NULL OR NEW.definition_version<=0
       OR NEW.conflict_id IS NULL OR btrim(NEW.conflict_id)=''
       OR NEW.decision_ref IS NULL OR btrim(NEW.decision_ref)=''
       OR NEW.decision_version IS NULL OR NEW.decision_version<=0 THEN
        RAISE EXCEPTION 'Migration 0062 evidence requires an exact usable AccountId/AccountCode, DefinitionVersion, ConflictId and Owner Decision identity.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT r.account_id INTO v_account_id
      FROM accounting.coa_account_registry r
     WHERE r.account_code=NEW.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
     FOR KEY SHARE;
    IF NOT FOUND OR v_account_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Migration 0062 AccountId/AccountCode pair does not match an existing usable Registry account.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.definition_version INTO v_current_definition_version
      FROM accounting.coa_current_account_definitions d
     WHERE d.account_code=NEW.account_code;
    IF NOT FOUND OR v_current_definition_version IS DISTINCT FROM NEW.definition_version THEN
        RAISE EXCEPTION 'Migration 0062 evidence DefinitionVersion must equal the exact latest immutable AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_allowed
      FROM accounting.coa_conflict_catalog_account_links l
     WHERE l.catalog_version=NEW.catalog_version
       AND l.source_id=NEW.source_id
       AND l.conflict_id=NEW.conflict_id
       AND l.account_code=NEW.account_code
       AND l.decision_ref=NEW.decision_ref
       AND l.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND
       OR v_allowed.account_id IS DISTINCT FROM NEW.account_id
       OR v_allowed.resolution_status IS DISTINCT FROM NEW.resolution_status
       OR v_allowed.entry_snapshot IS DISTINCT FROM NEW.resolution_snapshot THEN
        RAISE EXCEPTION 'Migration 0062 evidence is not an exact allowlisted ConflictId × AccountCode × Owner Decision snapshot.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha,evidence_locator
      INTO v_decision_status,v_decision_sha,v_decision_blob,v_decision_locator
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version;
    IF NOT FOUND OR v_decision_status<>'OWNER_DECISION_RECORDED'
       OR v_decision_sha IS NULL OR v_decision_blob IS NULL
       OR v_decision_locator IS NULL OR btrim(v_decision_locator)='' THEN
        RAISE EXCEPTION 'Migration 0062 evidence requires the exact pinned OWNER_DECISION_RECORDED source.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $function$
BEGIN
    RAISE EXCEPTION 'Migration 0062 conflict catalogs, allowlists and decision evidence are append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$function$;

CREATE TRIGGER tr_coa_conflict_catalog_source_guard_0062
BEFORE INSERT ON accounting.coa_conflict_catalog_sources
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_catalog_source_guard_0062();

CREATE TRIGGER tr_coa_conflict_catalog_account_link_guard_0062
BEFORE INSERT ON accounting.coa_conflict_catalog_account_links
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062();

CREATE TRIGGER tr_coa_conflict_resolution_evidence_guard_0062
BEFORE INSERT ON accounting.coa_conflict_resolution_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062();

DO $immutability_triggers$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'coa_conflict_catalog_sources',
        'coa_conflict_catalog_account_links',
        'coa_conflict_resolution_evidence'
    ] LOOP
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()',
            'tr_'||v_table||'_immutable_0062',v_table);
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062()',
            'tr_'||v_table||'_no_truncate_0062',v_table);
    END LOOP;
END;
$immutability_triggers$;

REVOKE ALL ON TABLE
    accounting.coa_conflict_catalog_sources,
    accounting.coa_conflict_catalog_account_links,
    accounting.coa_conflict_resolution_evidence
FROM PUBLIC;

REVOKE ALL ON FUNCTION accounting.coa_conflict_catalog_source_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_catalog_account_link_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_conflict_evidence_reject_mutation_0062() FROM PUBLIC;

DO $runtime_acl$
DECLARE
    v_sequence regclass;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
        EXECUTE 'REVOKE ALL ON TABLE accounting.coa_conflict_catalog_sources, accounting.coa_conflict_catalog_account_links, accounting.coa_conflict_resolution_evidence FROM mdgsm_runtime';
    END IF;

    v_sequence := pg_get_serial_sequence(
        'accounting.coa_conflict_resolution_evidence','evidence_id')::regclass;
    IF v_sequence IS NOT NULL THEN
        EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM PUBLIC',v_sequence);
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
            EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM mdgsm_runtime',v_sequence);
        END IF;
    END IF;
END;
$runtime_acl$;

COMMENT ON TABLE accounting.coa_conflict_catalog_sources IS
    'Migration 0062: immutable, source-hash-pinned versions of all Accounting Domain COA conflict catalogs; includes candidates and prohibited identifiers only as source decisions, never as accounts.';
COMMENT ON TABLE accounting.coa_conflict_catalog_account_links IS
    'Migration 0062: immutable allowlist of source-versioned ConflictId × existing usable AccountCode × exact AccountId pairs; candidates and prohibited identifiers are excluded.';
COMMENT ON TABLE accounting.coa_conflict_resolution_evidence IS
    'Migration 0062: append-only conflict-resolution decisions bound to an exact existing AccountId, AccountCode, current AccountDefinition version, ConflictId and OWNER_DECISION_RECORDED decision source; grants no Posting permission.';
COMMENT ON FUNCTION accounting.coa_conflict_resolution_evidence_guard_0062() IS
    'Migration 0062 guard uses pg_advisory_xact_lock(hashtext(account_code),370037), shared with Migration 0037 definition append and Migration 0059 Manual Journal authorization, before verifying the current immutable AccountDefinition version.';

INSERT INTO accounting.coa_conflict_catalog_sources
    (catalog_version,source_id,source_path,source_sha256,source_blob_sha,
     decision_ref,decision_version,catalog_snapshot)
VALUES
    (1,'DOMAIN_PRIMARY',
     'src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs',
     '8dc4eafbba9c890649a282c90389bf742c71ee745a4ad204212a1e8f34d44a7c',
     '682a3796edd3421041255913c8a517994173b387',
     'COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001',1,
     '[{"conflictId":"COA-110701-TAX-ROLE","subject":"110701 — تعارض عنوان پیش‌پرداخت تأمین‌کننده با نقش مالیات خرید قابل استرداد","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"نقش مورد قبول مالک برای 110701 مالیات خرید قابل استرداد (Recoverable Purchase Tax) است، نه پیش‌پرداخت تأمین‌کننده. تعارض عنوان قدیمی باید با نسخه عنوان دو‌زبانه جدید و پیوند شواهد رفع شود؛ عنوان و نسخه تاریخی قبلی حذف یا بازنویسی نمی‌شود.","accountCodes":["110701"],"remainingBlockers":["ثبت نسخه جدید عنوان فارسی/انگلیسی با زنجیره شواهد و حفظ تاریخچه عنوان قبلی.","تعیین TaxMode، TaxTreatment، TaxModeConstraint و تاریخ اثر فقط با Tax Matrix معتبر و تاریخ‌دار.","تکمیل crosswalk دوطرفه FE-06/FE-27 و آزمون‌های مالیات ورودی؛ تا آن زمان Posting مسدود است."],"sourceReferences":["OWN-7C-043","WP06-7C-v0.4","WP06-7B-v0.2","COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001"]},{"conflictId":"COA-6104-LANDED-COST","subject":"6104 — مرزبندی هزینه اداری/عمومی با هزینه تکمیلی خرید","status":"DesignAcceptedBlocked","acceptedResolution":"6104 برای هزینه‌های اداری/عمومی است و حساب عمومی Landed Cost نیست. هزینه تکمیلی فقط وقتی مستقیماً به تحصیل و آماده‌سازی کالای مشخص مربوط و طبق مبنای تخصیص مصوب قابل ردیابی باشد به Cost Layer همان کالا سرمایه‌ای می‌شود؛ هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی خود هزینه می‌شود، نه با انتقال صوری به 6104.","accountCodes":["6104","110801"],"remainingBlockers":["تکمیل سیاست مصوب تفکیک حمل، بیمه، گمرک و سایر هزینه‌ها بر اساس ماهیت اقتصادی.","تعیین مبنای تخصیص، شناسه Cost Layer، گردکردن و جلوگیری از سرمایه‌ای‌سازی تکراری.","تکمیل FE-15، پیوند خرید/رسید/فاکتور و آزمون‌های سرمایه‌ای‌سازی در برابر شناسایی هزینه."],"sourceReferences":["WP06-7B-v0.2","WP06-7B-7C-7D-INTEGRATED-v0.6","OWN-7C-043"]},{"conflictId":"COA-CHEQUE-LIFECYCLE","subject":"110401–110404 — نقش‌های چرخه چک","status":"RoleResolvedLifecycleBlocked","acceptedResolution":"نقش‌ها تثبیت می‌شوند: 110401 چک دریافتی نزد صندوق؛ 110402 چک واگذارشده به بانک؛ 110403 چک در جریان وصول؛ 110404 چک برگشتی در انتظار تعیین تکلیف. برگشت واقعی و تأییدشده فقط یک‌بار طلب اصلی را بازسازی می‌کند؛ انتقال یا برگشت نباید مانده را دوباره‌شماری کند.","accountCodes":["110401","110402","110403","110404"],"remainingBlockers":["تطبیق نسخه عنوان/صفات منبع با نقش‌های مصوب و تعریف Subledger و تاریخچه وضعیت.","تعریف transitionهای مجاز، مدارک بانک/وصول/برگشت و کنترل انتقال یکتا.","تکمیل FE-14 و آزمون عدم دوباره‌شماری و بازسازی یک‌باره دریافتنی؛ Posting فعلاً مسدود است."],"sourceReferences":["OWN-7C-004-R1","WP06-7C-v0.4","WP06-7B-v0.2","Migration-0045-FE-14"]},{"conflictId":"COA-TAX-CONTROL-110701-1109-2109","subject":"110701 / 1109 / 2109 — قرارداد کنترل مالیات ورودی و خروجی","status":"PartiallyResolvedBlocked","acceptedResolution":"تقسیم نقش به‌صورت طراحی تثبیت می‌شود: 1109 حساب کنترل/تجمیع مالیات خرید در مرحله دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت است و فقط پس از اثبات قابلیت بازیافت قانونی و انطباق TaxMode/Tax Matrix به آن منتقل می‌شود؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در مانده GL شناسایی می‌شود: مبلغ ابتدا در 1109 قابل ردیابی است و در صورت احراز شرایط با سند reclassification نسخه‌دار از 1109 به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت بر اساس ماهیت اقتصادی به Cost Layer موجودی یا هزینه مربوط تخصیص می‌یابد. این تفکیک، TaxMode مثبت یا اجرای مالیات را فعال نمی‌کند.","accountCodes":["110701","1109","2109"],"remainingBlockers":["تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار، TaxMode و TaxTreatment هر حساب و هر رویداد با منبع قانونی و تاریخ اثر معتبر.","پیاده‌سازی TaxLine identity و reclassification نسخه‌دار 1109→110701 فقط پس از اثبات قابلیت بازیافت؛ همراه برگشت و idempotency.","اثبات عدم دوباره‌شماری در Tax Subledger، خرید، فروش، اظهارنامه و برگشت؛ TaxMode=0 باید همه Tax Lineها و TaxPostingها را ببندد."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0042"]},{"conflictId":"COA-INVENTORY-TRADEIN-BOUNDARY","subject":"110801–110806 / 110803 / 2111 — کنترل GL موجودی و Trade-In","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110801 تنها کنترل GL موجودی است؛ 110802 تا 110806 طبقه‌بندی‌های زیرمعین موجودی‌اند و GL مستقل موازی نیستند. 110803 موجودی دستگاه کارکرده/Trade-In را فقط پس از احراز مالکیت و پذیرش مستقل نگه می‌دارد. 2111 بدهی مستقل Trade-In به فروشنده است و با موجودی 110803 تهاتر یا خالص نمی‌شود.","accountCodes":["110801","110802","110803","110804","110805","110806","2111"],"remainingBlockers":["تکمیل قرارداد Inventory Subledger، مالک داده و ابعاد لازم برای هر دسته.","تکمیل TradeInId و پیوند دو سند مستقل موجودی و بدهی، با رسید/پذیرش و مدرک مالکیت.","آزمون اتمیک بودن موجودی و دفترکل، ارزش‌گذاری، برگشت، شکست جزئی و جلوگیری از تهاتر 110803/2111."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","WP06-7D-v0.2","Migration-0046"]},{"conflictId":"COA-INVENTORY-SHORTAGE-SUSPENSE","subject":"110808 / 620201 / 2113 / 610801 — کسری و مازاد شمارش","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110808 محل تعلیق کسری موجودی است؛ 620201 با account_status=ACTIVE مصوب Migration 0051 همچنان شناسه تاریخی با محدودیت Canonical/No Posting است و مسیر موازی کسری نیست؛ 2113 محل تعلیق مازاد شمارش است و درآمد خودکار ایجاد نمی‌کند. انتقال به 610801 فقط پس از شمارش/بررسی مستقل، اثبات علت و انتساب قطعی و تأیید لازم مجاز خواهد بود.","accountCodes":["110808","620201","2113","610801"],"remainingBlockers":["تکمیل مالکیت مانده، مدارک شمارش و بازشماری، تأیید مستقل و قاعده رفع تعلیق.","تفکیک زیان قطعی از اختلاف تعلیقی و جلوگیری از شناسایی هم‌زمان در 110808 و 610801.","تکمیل FE-16 و آزمون‌های مثبت/منفی، aging و clearing."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0045-FE-16"]},{"conflictId":"COA-UNALLOCATED-IN-OUT-SEPARATION","subject":"110703 در برابر 2107 — پرداخت خروجی و دریافت ورودی تخصیص‌نیافته","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110703 فقط برای پرداخت خروجی تخصیص‌نیافته است؛ 2107 فقط برای دریافت ورودی تخصیص‌نیافته است. دو جهت جریان مستقل‌اند و نباید با هم تهاتر، خالص‌سازی یا به‌جای Refund Payable استفاده شوند.","accountCodes":["110703","2107"],"remainingBlockers":["تکمیل source document، مالک جریان، ابعاد تخصیص، aging و trigger تخصیص/برگشت هر دو سمت.","تکمیل FE-03/04/05 و FE-12 و آزمون عدم netting و تخصیص/برگشت تکراری."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2"]},{"conflictId":"COA-CASH-IN-TRANSIT-VS-PSP","subject":"1110 در برابر 110302 — وجه نقد فیزیکی در راه و clearing PSP","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"1110 فقط برای وجه نقد فیزیکی در راه است؛ 110302 کنترل clearing مربوط به PSP است. جانشینی یا خالص‌سازی این دو ممنوع است. تطبیق PSP باید مسیر سه‌طرفه دفتر تراکنش سامانه، گزارش تسویه PSP و ردیف صورتحساب بانک را حفظ کند.","accountCodes":["1110","110302"],"remainingBlockers":["تکمیل persistence منابع PSP و بانک، شناسه‌های Provider/Settlement/Transfer و سمت تسویه.","تکمیل تطبیق سه‌طرفه، کارمزد ناخالص/خالص و آزمون عدم تهاتر با وجه نقد فیزیکی."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","Migration-0046"]},{"conflictId":"COA-SUPPLIER-PAYABLE-GRNI","subject":"2101 / 2103 / 2110 / 2114 — تفکیک بدهی فاکتورشده و GRNI","status":"PartiallyResolvedBlocked","acceptedResolution":"2101 بدهی خرید فاکتورشده است؛ 2103 بدهی کالای دریافت‌شده/GRNI کالا است؛ 2114 فقط نامزد بدهی خدمت دریافت‌شده و تأییدشده اما فاکتورنشده، با تعهد پرداخت قابل اثبات است و در وضعیت طراحی باقی می‌ماند؛ 2110 جایگزین 2114 یا 2103 نیست و تا اثبات نقش مستقل، مسدود می‌ماند.","accountCodes":["2101","2103","2110","2114"],"remainingBlockers":["تکمیل FE-20 برای 2114: دریافت و تأیید خدمت، طرف قرارداد، تعهد پرداخت و زمان شناسایی.","تعیین والد، Nature، NormalBalance، Subledger و تاریخ اثر برای 2114 فقط با منبع صریح.","اثبات تفکیک فاکتور، رسید کالا، خدمت و برگشت/اصلاح؛ همه حساب‌ها تا تکمیل شواهد Posting-blocked می‌مانند."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","OWN-7C-043","Migration-0045-FE-20"]},{"conflictId":"COA-CUSTOMER-REFUND-2115","subject":"2115 و 2107 — بدهی استرداد مشتری","status":"CandidateNotCreated","acceptedResolution":"2115 فقط نامزد مستقل Refund Payable است و هنوز حساب/شناسه/تعریف آن ایجاد نمی‌شود. 2107 دریافت ورودی تخصیص‌نیافته است، نه بدهی بازپرداخت مشتری. این دو نقش باید در چرخه استرداد، شکست پرداخت و تسویه کاملاً جدا بمانند.","accountCodes":["2115","2107"],"remainingBlockers":["اثبات مستقل Nature، نقش، والد، Subledger، رویدادهای مجاز و عدم تداخل با Treasury/Finance.","تصویب چرخه کامل Refund، شکست/برگشت پرداخت، مجوز، idempotency و آزمون‌های مرتبط پیش از ایجاد هر حساب."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7B-v0.2","WP06-7C-v0.4"]},{"conflictId":"COA-EQUITY-3101-3105-OPENING-3199","subject":"3101–3105 و 3199 — حقوق مالکانه و کنترل افتتاحیه","status":"DesignAcceptedBlocked","acceptedResolution":"پیشنهاد طراحی مالک پذیرفته شد: 3101 سرمایه مالک با Nature=Equity و NormalBalance=Credit؛ 3102 حساب جاری مالک با تفکیک Party و NormalBalance=Either؛ 3103 برداشت مالک/ContraEquity با NormalBalance=Debit؛ 3104 نتیجه سال جاری با NormalBalance=Either و بستن سیستمی؛ 3105 تعدیلات سنواتی با NormalBalance=Either و رویداد اصلاحی مستند. 3199 فقط کنترل موقت افتتاحیه است و سرمایه، درآمد یا حساب دائمی حقوق مالکانه نیست. این صفات فعلاً در سطح DESIGN_ONLY هستند و به‌تنهایی Nature/NormalBalance نهایی، تاریخ اثر، مانده افتتاحیه یا مجوز ثبت Canonical را VERIFIED نمی‌کنند.","accountCodes":["3101","3102","3103","3104","3105","3199"],"remainingBlockers":["تکمیل نگاشت مصوب سرمایه/جاری مالک/برداشت/نتیجه سال/تعدیلات سنواتی و مستندات مانده افتتاحیه.","تعیین Subledger/Party، ابعاد، NormalBalance نهایی، رویدادهای بستن و بازگشایی و idempotency.","تکمیل FE-34 و آزمون انتقال کنترل‌شده از 3199؛ تا آن زمان هر پنج حساب حقوق مالکانه مسدود هستند."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2","FE-34"]},{"conflictId":"COA-CONTRA-REVENUE-4201-4203","subject":"4201–4203 — تفکیک برگشت فروش، سایر کاهنده‌ها و تخفیف","status":"DesignAcceptedBlocked","acceptedResolution":"ترتیب طراحی پذیرفته‌شده: 4201 برگشت فروش؛ 4202 سایر کاهنده‌های درآمد به‌جز برگشت و تخفیف؛ 4203 تخفیف. ماهیت طراحی هر سه Contra Revenue با سمت عادی بدهکار است؛ canonical_status=DRAFT آنها حفظ می‌شود و account_status=ACTIVE مصوب Migration 0051 به معنی مجوز ثبت نیست. این تصمیم جای ReasonCode یا crosswalk اجرایی رویداد را نمی‌گیرد.","accountCodes":["4201","4202","4203"],"remainingBlockers":["تکمیل ReasonCodeهای متمایز و نگاشت هر علت به FE و سند مبنا.","تکمیل اثر مالیاتی، مجوز/سقف تخفیف، برگشت جزئی/کامل و آزمون عدم ثبت دوگانه.","حفظ Draft و BLOCKED تا تکمیل Canonical، تاریخ اثر و آزمون‌های FE-10/10b/13."],"sourceReferences":["WP06-7C-v0.4","WP06-7B-v0.2","FE-13","COA-STAGE1-OWNER-DECISIONS-002"]},{"conflictId":"COA-110807-R1-NO-WIP","subject":"110807 — منع استفاده در R1","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"110807 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting مصوب R1 حفظ می‌شود؛ از آن به‌عنوان WIP، دارایی تعمیر یا حساب واسط عملیات تعمیر استفاده نمی‌شود. تاریخچه حفظ می‌شود و هر دامنه آتی نیازمند قرارداد مستقل و تصمیم صریح است.","accountCodes":["110807"],"remainingBlockers":["هر پیشنهاد آینده برای WIP نیازمند تعیین مالکیت/کنترل، لحظه شناسایی، قرارداد RepairOperations و مرز موجودی/هزینه مستقل است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","FE-09","FE-32"]},{"conflictId":"COA-ROUNDING-4107-5106-6205","subject":"4107 / 5106 / 6205 — حساب‌های سود و زیان گردکردن","status":"DesignAcceptedBlocked","acceptedResolution":"4107 برای سود گردکردن و 5106 برای زیان گردکردن از هم جدا می‌مانند؛ 5106 با Nature=Expense و NormalBalance=Debit فقط در سطح طراحی پذیرفته شده است. 6205 با account_status=ACTIVE مصوب Migration 0051 همچنان نقش تاریخی و محدودیت Canonical/No Posting خود را حفظ می‌کند و جایگزین زیان گردکردن نیست. گردکردن در سطح کل سند، یک‌بار با AwayFromZero و حداکثر اختلاف مطلق 1 ریال برای هر سند انجام می‌شود؛ نه در هر ردیف.","accountCodes":["4107","5106","6205"],"remainingBlockers":["اثبات عدم برخورد شناسه/نقش در کل Namespace کدینگ و تطبیق با تعریف نسخه‌دار هر دو حساب.","تعیین تاریخ اثر، رویدادهای مجاز، محل محاسبه و آزمون مبلغ صحیح/مرزی و برگشت؛ 5106 همچنان DESIGN_ONLY و Posting-blocked است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","WP06-7B-v0.2","O-09"]},{"conflictId":"COA-6204-HISTORICAL","subject":"6204 — شناسه تاریخی با محدودیت Canonical/No Posting","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"6204 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting و عدم بازاستفاده از شناسه حفظ می‌شود. کد جایگزین ساخته نمی‌شود مگر آنکه یک سناریوی مستقل، نقش جدید و تصمیم جداگانه مالک مستند شود.","accountCodes":["6204"],"remainingBlockers":["هیچ حساب/کد جایگزین بدون پرونده نقش مستقل و اثبات عدم هم‌پوشانی ایجاد نمی‌شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","O-05"]},{"conflictId":"COA-CANDIDATE-110301-620202","subject":"110301 و 620202 — معین‌های پیشنهادی ایجادنشده","status":"CandidateNotCreated","acceptedResolution":"110301 و 620202 فقط نامزد بررسی‌اند؛ تا اثبات نقش عملیاتی مستقل، مالک مانده، والد، زیرمعین و عدم دوباره‌شماری با 110302/110801/110808/620201 ایجاد نمی‌شوند.","accountCodes":["110301","620202","110302","110801","110808","620201"],"remainingBlockers":["برای هر نامزد، نقش مستقل و مسیرهای منبع/تطبیق/پاکسازی باید با شواهد و تست مستقل اثبات شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-110809-PROHIBITED","subject":"110809 — شناسه ممنوع","status":"ProhibitedIdentifier","acceptedResolution":"110809 شناسه ممنوع است: AccountId، تعریف، عنوان عملیاتی، سرفصل، معین یا Posting Rule برای آن ایجاد نمی‌شود و هیچ جریان مالی حق استفاده از آن را ندارد.","accountCodes":["110809"],"remainingBlockers":["کنترل ممنوعیت باید در Registry، migration، Domain، API و تمام مسیرهای Posting حفظ و با آزمون منفی پوشش داده شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-CANONICAL-RESTRICTIONS-2102-2106","subject":"2102 و 2106 — محدودیت Canonical/No Posting و منع استفاده از 2106 برای دریافت تخصیص‌نیافته","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"2102 و 2106 طبق Migration 0051 دارای account_status=ACTIVE هستند؛ این وضعیت فنی هیچ مجوز Posting نمی‌دهد و محدودیت Canonical/No Posting مالکانه آنها حفظ می‌شود. تاریخچه حفظ می‌شود. نقش/عنوان 2106 «سایر بدهی‌های جاری» است، نه دریافت تخصیص‌نیافته و نه مقصد چنین دریافت‌هایی. دریافت ورودی تخصیص‌نیافته فقط 2107 است.","accountCodes":["2102","2106","2107"],"remainingBlockers":["حفظ account_status=ACTIVE فنی مصوب Migration 0051، همراه محدودیت Canonical/No Posting؛ هر تغییر نقش یا رفع محدودیت نیازمند شواهد و تصمیم مستقل مالک است.","تکمیل تطبیق سند مبنا، زیرمعین و aging برای 2107؛ هیچ مانده یا رویدادی بین 2106 و 2107 تهاتر نمی‌شود."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0042"]},{"conflictId":"COA-STRUCTURAL-HEADERS-1104-1108","subject":"1104 / 1106 / 1107 / 1108 — سرفصل‌های ساختاری","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"این چهار حساب سرفصل ساختاری فعال و دارای فرزندند؛ Postable=false و DirectPostingAllowed=false باقی می‌مانند. Nature و NormalBalance فقط به‌صورت صریح NOT_APPLICABLE و با قاعده اجرایی Domain Gate 017 ثبت می‌شوند؛ هیچ سمت بدهکار/بستانکار استنباط نمی‌شود.","accountCodes":["1104","1106","1107","1108"],"remainingBlockers":["AccountClass، تاریخ اثر و سایر صفات نامعلوم Canonical همچنان باید منبع‌دار تکمیل شوند.","دو کانال Manual Journal و Automatic Posting برای سرفصل‌ها و همه حساب‌ها همچنان BLOCKED هستند."],"sourceReferences":["COA-HEADERS-OWNER-DECISION-002","COA-HEADER-NA-DOMAIN-RULE-0061","Migration-0060","Migration-0061"]},{"conflictId":"COA-LEGACY-HEADER-TITLE-FINDINGS","subject":"یافته‌های قدیمی عنوان Canonical سرفصل‌ها در Migration 0042","status":"Superseded","acceptedResolution":"یافته‌های قدیمی که فقط NULL بودن ستون‌های legacy canonical_title_fa/en را برای 1104/1106/1107/1108 گزارش می‌کردند، برای مدل جاری Domain با TitleFa/TitleEn نسخه‌دار در Migration 0060 superseded هستند. این تصمیم مجوز پرکردن ساختگی ستون‌های legacy یا حذف سابقه ممیزی 0042 نیست.","accountCodes":["1104","1106","1107","1108"],"remainingBlockers":["در رجیستر findings باید رابطه superseded-by-0060 ثبت شود؛ رکورد ممیزی 0042 append-only و دست‌نخورده می‌ماند."],"sourceReferences":["Migration-0042","Migration-0060","COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001"]},{"conflictId":"COA-ROUNDING-THRESHOLD-O09","subject":"O-09 — حد آستانه 100,000 ریال","status":"ExplicitlyRejected","acceptedResolution":"آستانه 100,000 ریال صریحاً رد و از سیاست گردکردن حذف شده است؛ هیچ threshold حداقل مبلغی برای گردکردن اعمال نمی‌شود. قاعده پذیرفته‌شده فقط یک‌بار در سطح سند و حداکثر ±1 ریال برای کل سند است.","accountCodes":["4107","5106"],"remainingBlockers":["آزمون‌های integer-IRR باید نبود threshold و حد ±1 ریال در سطح سند را اثبات کنند؛ این سیاست به معنی اجازه Posting برای حساب‌ها نیست."],"sourceReferences":["O-09","WP06-7B-v0.2"]}]'::jsonb),
    (1,'DOMAIN_SUPPLEMENTAL',
     'src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs',
     'fc41d3a140e7688baebd6eb4cfcda7b61dcc8db21edab83f4e9ecba4eed4e34b',
     '68ab87e0ebf8dac1475268b20188aa2517197751',
     'COA-STAGE1-REMAINING-ACTIVATION-OWNER-001',1,
     '[{"conflictId":"COA-REMAINING-TAX-INPUT-TRIAD","subject":"1109 / 110701 / 2109 — مرزبندی کنترل مالیات ورودی و دارایی بازیافت‌پذیر","status":"PartiallyResolvedBlocked","acceptedResolution":"1109 کنترل/تجمیع مالیات خرید هنگام دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت فقط پس از اثبات شرایط قانونی بازیافت است؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در GL شناسایی می‌شود: ابتدا در 1109 قابل ردیابی است و مبلغ بازیافت‌پذیر با reclassification نسخه‌دار به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت به Cost Layer موجودی یا هزینه واقعی تخصیص می‌یابد.","accountCodes":["1109","110701","2109"],"remainingBlockers":["تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار و طبقه‌بندی recoverable/non-recoverable برای هر کالا/خدمت/مؤدی.","پیاده‌سازی TaxLine identity، reclassification 1109→110701 و تست عدم دوباره‌شماری و برگشت.","TaxMode=0 فعلی باید تمام TaxLine/TaxPostingها را متوقف نگه دارد."],"sourceReferences":["Migration-0046","WP06-7C-v0.4","WP06-7B-v0.2-FE-06","WP06-7B-v0.2-FE-27"]},{"conflictId":"COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE","subject":"TaxMode=0 — دروازه قانونی و عملیاتی مالیات","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"در R1، TaxMode=0 رفتار نرم‌افزار است: هیچ TaxLine/TaxPosting از UI/API/Manual/Import/Integration/Retry و هیچ e-invoice/TaxIntegration تولید نمی‌شود. این مقدار نرخ قانونی صفر، معافیت یا اعلام عدم شمول نیست. هر TaxMode مثبت نیازمند Legal Gate و Tax Matrix نسخه‌دار/تاریخ‌دار با منبع قانونی جاری و آزمون همه کانال‌هاست.","accountCodes":["110701","1109","2109"],"remainingBlockers":["تعیین وضعیت و طبقه مالیاتی کسب‌وکار و شناسه کالا/خدمت قبل از هر TaxMode مثبت.","ایجاد Tax Matrix version/effective-date و منبع قانونی برای هر قلم؛ نرخ یا استثنا hard-code نشود.","تا عبور از Legal Gate، TaxMode=0 و e-invoice/TaxIntegration خاموش می‌مانند."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P29","WP06-7B-v0.2-FE-27","Migration-0046"]},{"conflictId":"COA-REMAINING-EFFECTIVE-DATE-POLICY","subject":"EffectiveFrom/EffectiveTo — تاریخ اثر نسخه‌دار حساب‌ها","status":"PartiallyResolvedBlocked","acceptedResolution":"EffectiveFrom/EffectiveTo برای هر AccountDefinition باید از منبع معتبر یا تصمیم صریح مالک با تاریخ دقیق بیاید؛ زمان migration، ایجاد رکورد یا تصویب این تصمیم به‌تنهایی تاریخ اثر حساب نیست. هر سند نهایی نسخه دقیق AccountDefinition را نگه می‌دارد؛ تغییر آینده نسخه append-only جدید می‌سازد و اسناد گذشته را بازتفسیر نمی‌کند. برای هیچ حساب باز، تاریخ واحد یا پیش‌فرض سراسری ساخته نمی‌شود.","accountCodes":["110701","1109","2109","2114","3101","3102","3103","3104","3105","4107","5106","4201","4202","4203","6104"],"remainingBlockers":["بازیابی تاریخ اثر از منبع حساب/قرارداد/قانون یا ثبت تاریخ صریح آینده‌نگر با تصمیم جداگانه مالک.","تکمیل temporal validation، عدم retroactive mutation و FK نسخه تعریف در JournalLine.","تا ثبت تاریخ مستند، EffectiveFrom unresolved می‌ماند و Posting مرتبط BLOCKED است."],"sourceReferences":["COA-STAGE1-OWNER-DECISIONS-002","WP06-7C-v0.4","Migration-0060","Migration-0059"]},{"conflictId":"COA-REMAINING-EQUITY-3101-3105","subject":"3101–3105 — نقش و سمت عادی طراحی حقوق مالکانه","status":"DesignAcceptedBlocked","acceptedResolution":"Nature هر پنج حساب در سطح طراحی Equity است: 3101 سرمایه مالک/Credit؛ 3102 جاری مالک با تفکیک Owner/Party و Either؛ 3103 برداشت مالک با نقش ContraEquity، اما Nature=Equity و Debit؛ 3104 نتیجه سال جاری با Either و فقط بستن سیستمی؛ 3105 تعدیلات سنواتی با Either و فقط اصلاح دوره قبل با سند اصلاحی و مرجع دوره. تصمیم جدید، ابهام پیشین 3105 را فقط در سطح نقش و جهت طراحی supersede می‌کند؛ هیچ صفتی به همین علت VERIFIED یا قابل Posting نمی‌شود. 3199 کنترل موقت افتتاحیه باقی می‌ماند و هیچ انتقال خودکار به حقوق مالکانه ندارد.","accountCodes":["3101","3102","3103","3104","3105","3199"],"remainingBlockers":["تکمیل source lineage، AccountClass، EffectiveFrom/To و اسناد مانده افتتاحیه هر حساب.","تکمیل Owner/Party Subledger برای 3102، کنترل دستی و رویدادهای سیستمی برای 3104/3105 و قاعده دوره/اصلاح سنواتی.","تکمیل FE-28/FE-34/FE-38، آزمون بستن تکرارپذیر و انتقال کنترل‌شده از 3199؛ هر پنج حساب No Posting می‌مانند."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P02","Migration-0045-COA-S4-EQUITY-3101-3105","WP06-7B-v0.2-FE-34","WP06-7B-v0.2-FE-38"]},{"conflictId":"COA-REMAINING-REASONCODE-4201-4203","subject":"4201–4203 — مالکیت کاتالوگ ReasonCode و تفکیک چرخه‌ها","status":"PartiallyResolvedBlocked","acceptedResolution":"4201=Sales Return، 4202=تعدیل صورتحساب/قرارداد غیر از برگشت و تخفیف، 4203=Sales Discount؛ Nature=ContraRevenue و NormalBalance=Debit برای هر سه در سطح طراحی. کاتالوگ ReasonCode باید در مالک Sales/Pricing، بسته، نسخه‌دار و تاریخ‌دار باشد؛ Accounting فقط شناسه/نسخه reason و سند مبدأ را مصرف می‌کند. تا زمان وجود کاتالوگ، هیچ reason value یا OTHER ساختگی پذیرفته نمی‌شود و سه حساب canonical_status=DRAFT می‌مانند. برگشت فیزیکی FE-10b و Refund FE-12 مستقل‌اند.","accountCodes":["4201","4202","4203"],"remainingBlockers":["ایجاد کاتالوگ بسته و نسخه‌دار ReasonCode در مالک Sales/Pricing؛ هیچ مقدار generic OTHER مجاز نیست.","تکمیل نگاشت دوجهته ReasonCode→FE→420x، سند مبدأ/ردیف، مجوز تخفیف/اصلاح، Tax treatment و برگشت جزئی/کامل.","تکمیل FE-10/FE-10b/FE-12/FE-13 و تست برگشت فیزیکی، credit note و cash refund به‌صورت مجزا."],"sourceReferences":["Migration-0045-COA-S4-CONTRA-REVENUE","WP06-7B-v0.2-FE-13","WP06-7D-v0.2-GATE-014"]},{"conflictId":"COA-REMAINING-SERVICE-GRNI-2114","subject":"2114 — بدهی خدمت تأییدشده؛ منع Posting بدون counterpart مجاز در R1","status":"DesignAcceptedBlocked","acceptedResolution":"2114 فقط بدهی خدمت دریافت‌شده/تأییدشده با تعهد پرداخت اثبات‌پذیر است؛ 2101 برای خرید فاکتورشده و 2103 فقط برای GRNI کالای فیزیکی است؛ 2110 جایگزین هیچ‌یک نیست. با توجه به P-22، منع WIP در 110807 در R1 و BLOCKED بودن 5103، تا تعیین counterpart بدهکار مجاز و لحظه شناخت هزینه/دارایی، 2114 در R1 DESIGN_ONLY و No Posting می‌ماند و هیچ Journal یک‌طرفه‌ای مجاز نیست.","accountCodes":["2114","2101","2103","2110","5103","110807"],"remainingBlockers":["ثبت خدمت واقعی، پذیرش، SupplierParty و تعهد پرداخت قابل اثبات؛ PO به‌تنهایی کافی نیست.","تعیین رویداد و counterpart با رعایت P-22 و بدون استفاده از 110807/5103 به‌عنوان fallback.","تکمیل FE-20، invoice settlement/credit note/reversal، Subledger و آزمون اتمیک قبل از هر Posting Release."],"sourceReferences":["Migration-0045-COA-S4-FE20-2114","WP06-7C-v0.4","WP06-7B-v0.2-FE-20","MDG-ARCH-MASTER-001-v3.0.4-P22"]},{"conflictId":"COA-REMAINING-REFUND-2115","subject":"2115 — پیشنهاد نقش Refund Payable بدون ایجاد/رزرو حساب","status":"CandidateNotCreated","acceptedResolution":"پیشنهاد طراحی آینده 2115 یک بدهی مستقل استرداد وجه مشتری است، نه 2107 (دریافت ناشناس/تخصیص‌نیافته)، نه 2105 (پیش‌دریافت مشتری) و نه برگشت فیزیکی کالا. در صورت تصویب مستقل، Nature=Liability و NormalBalance=Credit و Subledger دارای RefundId، CustomerPartyId، OriginalSalesDocument/Line، RefundAuthorizationId و PaymentAttempt/PaymentId خواهد بود. تعهد بازپرداخت با مجوز و مبلغ قابل اثبات شناسایی می‌شود؛ پرداخت موفق بدهی را تسویه می‌کند و تلاش ناموفق بدهی را باز نگه می‌دارد. این تصمیم اجازه ایجاد، رزرو یا استفاده از 2115 نیست.","accountCodes":["2115","2107","2105"],"remainingBlockers":["تصمیم مستقل مالک برای ایجاد/رزرو 2115 و تعیین Parent/Level/EffectiveFrom با منبع صریح.","تأیید قرارداد Treasury/Sales برای refund authorization، cash-vs-credit, success/failure, reversal و idempotency.","آزمون اتصال به فروش اصلی، سقف cumulative refund، عدم ایجاد وجه صرفاً از برگشت فیزیکی و تطبیق Subledger/GL."],"sourceReferences":["Migration-0045-COA-S4-CUSTOMER-REFUND-2115","WP06-7B-v0.2-FE-12","MDG-ARCH-MASTER-001-v3.0.4-FE-12"]},{"conflictId":"COA-REMAINING-LANDED-COST-O39","subject":"6104 / P-12 / O-39 — عدم تعیین حد اهمیت ریالی بدون منبع","status":"PartiallyResolvedBlocked","acceptedResolution":"6104 حساب هزینه اداری/عمومی است و مقصد عمومی Landed Cost نیست. هزینه تکمیلی فقط اگر جدا از فاکتور، مستقیم، مستند و قابل انتساب به کالای مشخص باشد، با Allocation Basis متناسب با نوع هزینه به Cost Layer همان کالا تخصیص می‌یابد؛ مبلغی که قبلاً در فاکتور خرید منظور شده دوباره سرمایه‌ای نمی‌شود. هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی به هزینه مربوط می‌رود، نه خودکار به 6104. O-39/P-12 هنوز هیچ حد اهمیت ریالی پذیرفته‌شده‌ای ندارد؛ تا تصویب منبع یا تصمیم مستقل، هیچ آستانه عددی حدسی اعمال نمی‌شود.","accountCodes":["6104","110801"],"remainingBlockers":["تکمیل ماتریس نوع هزینه (حمل، بیمه، گمرک، کارمزد و سایر) با direct attribution و عدم تکرار هزینه داخل فاکتور.","تعیین Allocation Basis و CostLayer identity برای هر نوع هزینه و آزمون جمع/تخصیص/برگشت.","تعیین تکلیف حد اهمیت O-39 فقط از منبع معتبر یا تصمیم مستقل؛ تا آن زمان threshold ریالی تعریف نمی‌شود."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P12","O-39","WP06-7B-v0.2-FE-15","WP06-7C-v0.4"]},{"conflictId":"COA-REMAINING-PSP-110302","subject":"110302 — جداسازی مانده‌های بدهکار/بستانکار PSP و عدم خالص‌سازی","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"سیاست دوطرفه 110302 پذیرفته است: مانده بدهکار (receivable from PSP) و مانده بستانکار (funds/settlement payable to PSP) باید در دو سطر مستقل گزارش شوند؛ خالص‌کردن آن‌ها یا تهاتر با 1110 وجه نقد فیزیکی در راه ممنوع است. تطبیق هر سمت باید به تراکنش PSP، settlement batch و ردیف بانک لینک شود.","accountCodes":["110302","1110"],"remainingBlockers":["تکمیل گزارش دوطرفه و reconciliation مستقل هر سمت به PSP Subledger و GL.","آزمون gross/net fee، settlement، chargeback، reversal و عدم دوباره‌شماری."],"sourceReferences":["WP06-7C-v0.4","O-62","Migration-0046"]},{"conflictId":"COA-REMAINING-P18-7101","subject":"7101 / P-18 — منع ایجاد حساب و اثر مالی تا احراز منبع تضمین چک","status":"CandidateNotCreated","acceptedResolution":"تا دریافت منبع معتبر P-18/COA و تعیین ماهیت، NormalBalance و Statement Mapping، حساب 7101 یا هر حساب تضمین جایگزین ایجاد/رزرو نمی‌شود و ابزار چک تضمین هیچ اثر بر وجه نقد، دریافتنی، بدهی یا Credit Exposure ندارد. چک تضمین وجه وصول‌شده یا تسویه‌شده نیست.","accountCodes":["7101"],"remainingBlockers":["بازیابی و پذیرش منبع معتبر P-18/COA و تعیین lifecycle، owner، Nature/NormalBalance و statement mapping.","آزمون مثبت/منفی جداسازی Cheque Instrument از Cash/AR/Exposure؛ تا آن زمان هیچ journal یا limit reduction."],"sourceReferences":["MDG-ARCH-MASTER-001-v3.0.4-P18","O-58"]},{"conflictId":"COA-REMAINING-2110","subject":"2110 — نقش مستقل تأییدنشده؛ عدم جایگزینی 2114/2103","status":"PartiallyResolvedBlocked","acceptedResolution":"2110 فقط عنوان Accrued Expenses Payable دارد و نقش مستقل آن در مدل/منبع فعلی اثبات نشده است؛ جایگزین بدهی کالای GRNI در 2103 یا بدهی خدمت GRNI طراحی‌شده در 2114 نیست. تا اثبات counterparty، recognition trigger، Subledger و عدم هم‌پوشانی، 2110 برای رویدادهای FE-06/FE-20 استفاده نمی‌شود.","accountCodes":["2110","2103","2114"],"remainingBlockers":["تعیین نمونه اقتصادی مستقل، منبع سند، زمان شناخت، طرف حساب و aging policy.","اثبات عدم هم‌پوشانی با AP invoice، goods GRNI و service GRNI و اخذ تصمیم مستقل مالک."],"sourceReferences":["WP06-7C-v0.4","Migration-0046","WP06-7B-v0.2-FE-20"]},{"conflictId":"COA-REMAINING-POSTING-RELEASE-BOUNDARY","subject":"81 حساب / Manual / Automatic — تفکیک تکمیل سیاست از مجوز Posting","status":"PolicyResolvedCanonicalBlocked","acceptedResolution":"هیچ حسابی صرفاً با account_status=ACTIVE یا تأیید طراحی قابل ثبت نمی‌شود. Manual Journal فقط با Canonical evidence کامل، تاریخ اثر معتبر، exact definition version، Owner decision، مجوز/SoD و guard دیتابیس؛ Automatic Posting فقط با FE Rule مثبت و نسخه‌دار، Source Validator، Subledger/Atomicity proof، replay/reversal tests و Posting Release مستقل قابل فعال‌سازی است. تا آن زمان هر دو کانال BLOCKED هستند.","accountCodes":["110701","1109","2109","2114","3101","3102","3103","3104","3105","4107","5106","4201","4202","4203","6104"],"remainingBlockers":["تکمیل 30 فیلد Canonical هر AccountDefinition و تمام شواهد required verified.","تکمیل FE↔COA↔Test traceability و zero orphan scan.","تأیید مستقل ناظر و Posting Release جداگانه برای هر کانال/دامنه."],"sourceReferences":["Migration-0058","Migration-0059","Migration-0060","Migration-0061","WP06-7B-v0.2","WP06-7D-v0.2"]}]'::jsonb);

-- Derive the allowlist directly from the pinned Domain snapshots and live Registry.
-- Six candidate/prohibited source references are intentionally filtered out:
-- 110301, 2115, 620202, 7101 and prohibited 110809. No synthetic NO_CONFLICT rows.
INSERT INTO accounting.coa_conflict_catalog_account_links
    (catalog_version,source_id,conflict_id,account_code,account_id,
     decision_ref,decision_version,resolution_status,entry_snapshot)
SELECT s.catalog_version,s.source_id,catalog_entry.entry->>'conflictId',account_ref.account_code,r.account_id,
       s.decision_ref,s.decision_version,catalog_entry.entry->>'status',catalog_entry.entry
  FROM accounting.coa_conflict_catalog_sources s
 CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
 CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
  JOIN accounting.coa_account_registry r
    ON r.account_code=account_ref.account_code
   AND r.record_kind='ACCOUNT'
   AND r.account_id IS NOT NULL
   AND r.account_code<>'110809'
 WHERE s.catalog_version=1
 ORDER BY s.source_id,catalog_entry.entry->>'conflictId',account_ref.account_code;

-- Seed one first-class evidence record for each applicable pair, using the exact
-- current immutable AccountDefinition version observed under the shared account lock.
INSERT INTO accounting.coa_conflict_resolution_evidence
    (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
     decision_ref,decision_version,resolution_status,resolution_snapshot)
SELECT l.catalog_version,l.source_id,l.conflict_id,l.account_code,l.account_id,
       d.definition_version,l.decision_ref,l.decision_version,l.resolution_status,l.entry_snapshot
  FROM accounting.coa_conflict_catalog_account_links l
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=l.account_code
 WHERE l.catalog_version=1
 ORDER BY l.account_code,l.conflict_id;

DO $postconditions$
DECLARE
    v_entries integer;
    v_conflicts integer;
    v_raw_pairs integer;
    v_distinct_codes integer;
    v_registered_codes integer;
    v_allowlist integer;
    v_evidence integer;
    v_exact_bindings integer;
    v_excluded_catalog_pairs integer;
BEGIN
    SELECT COALESCE(sum(jsonb_array_length(catalog_snapshot)),0)::integer
      INTO v_entries
      FROM accounting.coa_conflict_catalog_sources
     WHERE catalog_version=1;

    SELECT count(DISTINCT catalog_entry.entry->>'conflictId')::integer,
           count(*)::integer,
           count(DISTINCT account_ref.account_code)::integer
      INTO v_conflicts,v_raw_pairs,v_distinct_codes
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) AS catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') AS account_ref(account_code)
     WHERE s.catalog_version=1;

    SELECT count(DISTINCT l.account_code)::integer
      INTO v_registered_codes
      FROM accounting.coa_conflict_catalog_account_links l
     WHERE l.catalog_version=1;

    SELECT count(*)::integer INTO v_allowlist
      FROM accounting.coa_conflict_catalog_account_links
     WHERE catalog_version=1;

    SELECT count(*)::integer INTO v_evidence
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1;

    SELECT count(*)::integer INTO v_exact_bindings
      FROM accounting.coa_conflict_resolution_evidence e
      JOIN accounting.coa_account_registry r
        ON r.account_code=e.account_code AND r.account_id=e.account_id
       AND r.record_kind='ACCOUNT'
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.catalog_version=1;

    SELECT count(*)::integer INTO v_excluded_catalog_pairs
      FROM accounting.coa_conflict_catalog_sources s
      CROSS JOIN LATERAL jsonb_array_elements(s.catalog_snapshot) catalog_entry(entry)
      CROSS JOIN LATERAL jsonb_array_elements_text(catalog_entry.entry->'accountCodes') account_ref(account_code)
     WHERE s.catalog_version=1
       AND account_ref.account_code IN ('110301','2115','620202','7101','110809');

    IF (SELECT count(*) FROM accounting.coa_conflict_catalog_sources WHERE catalog_version=1)<>2
       OR v_entries<>33 OR v_conflicts<>33 OR v_raw_pairs<>127
       OR v_distinct_codes<>54 OR v_registered_codes<>49
       OR v_excluded_catalog_pairs<>6
       OR v_allowlist<>121 OR v_evidence<>121 OR v_exact_bindings<>121 THEN
        RAISE EXCEPTION 'Migration 0062 reconciliation mismatch: entries %, ConflictIds %, raw pairs %, Domain codes %, registered codes %, allowlist %, evidence %.',
            v_entries,v_conflicts,v_raw_pairs,v_distinct_codes,v_registered_codes,v_allowlist,v_evidence
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_conflict_catalog_account_links
         WHERE account_code IN ('110301','2115','620202','7101','110809')
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_conflict_resolution_evidence
         WHERE account_code IN ('110301','2115','620202','7101','110809')
            OR account_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration 0062 must not create AccountId-bound allowlist/evidence for uncreated candidates or prohibited 110809.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_conflict_resolution_evidence e
          LEFT JOIN accounting.coa_account_registry r
            ON r.account_code=e.account_code
           AND r.account_id=e.account_id
           AND r.record_kind='ACCOUNT'
          LEFT JOIN accounting.coa_current_account_definitions d
            ON d.account_code=e.account_code
         WHERE e.catalog_version=1
           AND (r.account_code IS NULL OR d.definition_version IS DISTINCT FROM e.definition_version)
    ) THEN
        RAISE EXCEPTION 'Migration 0062 contains an evidence row with a stale DefinitionVersion or mismatched AccountId.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR EXISTS (
           SELECT 1 FROM accounting.coa_financial_events
            WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')
       )
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_channel_dispositions
            WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
              AND disposition<>'BLOCKED'
       ) THEN
        RAISE EXCEPTION 'Migration 0062 changed or observed a non-blocked 81-account/39-event Posting invariant.'
            USING ERRCODE='55000';
    END IF;
END;
$postconditions$;

SELECT 'PASS: Migration 0062 pinned both Domain catalog versions and Owner Decision sources; 33 ConflictIds, 54 catalog codes, 49 existing account codes, 121 exact allowlist pairs and 121 current-definition evidence rows; candidates/prohibited 110809 excluded; all 81 accounts and 39 Posting events remain fail-closed.' AS result;
