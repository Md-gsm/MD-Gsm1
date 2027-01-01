-- MD-Gsm Accounting Migration 0064
-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY
-- Persist exact Owner-decision-to-Canonical-field bindings without promoting Canonical evidence.
-- AccountClass vocabulary is versioned and empty until explicit Owner + Architecture decisions exist.
-- This migration changes no existing account definition, evidence, channel, Posting rule or Runtime grant.

DO $execution_scope_gate$
DECLARE
    v_database_marker text;
BEGIN
    SELECT COALESCE(pg_catalog.shobj_description(d.oid,'pg_database'),'')
      INTO v_database_marker
      FROM pg_catalog.pg_database d
     WHERE d.datname=pg_catalog.current_database();

    IF v_database_marker NOT LIKE 'MDGSM_DISPOSABLE_TEST_DB;%'
       AND NOT (
           pg_catalog.current_database()='mdgsm'
           AND v_database_marker ~ '^MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;[0-9]+;[0-9]+$'
       ) THEN
        RAISE EXCEPTION 'Migration 0064 is authorized only for explicitly marked run-scoped disposable databases; NO PRODUCTION APPLY.'
            USING ERRCODE='55000';
    END IF;
END;
$execution_scope_gate$;

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_canonical_field_evidence') IS NULL
       OR to_regclass('accounting.coa_conflict_resolution_evidence') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_owner_decision_field_bindings') IS NOT NULL
       OR to_regclass('accounting.coa_account_class_vocabulary') IS NOT NULL
       OR to_regclass('accounting.coa_current_account_class_vocabulary') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0064 requires the exact 0037/0060/0062 foundations and refuses partial or duplicate application.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version)<>2430 THEN
        RAISE EXCEPTION 'Migration 0064 baseline must contain exactly 81 usable accounts and 2430 current-version Canonical field evidence rows.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) OR (SELECT count(*) FROM accounting.coa_financial_events
           WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))<>39
      OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
      OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0064 refuses an activated account, event, Posting rule or source validator.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

LOCK TABLE accounting.coa_account_registry,
           accounting.coa_account_definitions,
           accounting.coa_account_canonical_field_evidence,
           accounting.coa_conflict_resolution_evidence,
           accounting.coa_decision_evidence,
           accounting.coa_financial_events,
           accounting.posting_rule_versions,
           accounting.posting_source_module_registry
    IN SHARE ROW EXCLUSIVE MODE;

CREATE TABLE accounting.coa_owner_decision_field_bindings (
    binding_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    catalog_version smallint NOT NULL CHECK (catalog_version>0),
    source_id text NOT NULL CHECK (btrim(source_id)<>'' AND source_id=btrim(source_id)),
    conflict_id text NOT NULL CHECK (btrim(conflict_id)<>'' AND conflict_id=btrim(conflict_id)),
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    field_name text NOT NULL CHECK (field_name IN (
        'AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level',
        'AccountClass','Nature','NormalBalance','Postable','DirectPostingAllowed',
        'Status','EffectiveFrom','EffectiveTo','SubledgerType','FinancialEventEligibility',
        'TaxMode','TaxTreatment','RecognitionGate','ReconciliationPolicy','AgingPolicy',
        'StatementMapping','SourceReference','DecisionReference','ChangeRequestReference',
        'DefinitionVersion','AuditReference','TaxModeConstraint','RecognitionRule','Dimensions'
    )),
    expected_value jsonb NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    source_ref text NOT NULL,
    source_version smallint NOT NULL CHECK (source_version>0),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>'' AND source_locator=btrim(source_locator)),
    binding_effect text NOT NULL DEFAULT 'REFERENCE_ONLY'
        CHECK (binding_effect='REFERENCE_ONLY'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (
        catalog_version,source_id,conflict_id,account_code,definition_version,
        field_name,decision_ref,decision_version,source_ref,source_version,source_locator
    ),
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (
        catalog_version,source_id,conflict_id,account_code,definition_version,decision_ref,decision_version
    ) REFERENCES accounting.coa_conflict_resolution_evidence (
        catalog_version,source_id,conflict_id,account_code,definition_version,decision_ref,decision_version
    ) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_coa_owner_decision_field_bindings_account
    ON accounting.coa_owner_decision_field_bindings(account_id,account_code,definition_version,field_name);

CREATE FUNCTION accounting.coa_owner_decision_field_binding_guard_0064()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_registry_account_id uuid;
    v_current_definition_version integer;
    v_field_status text;
    v_resolution_status text;
    v_decision_status text;
    v_decision_sha char(64);
    v_decision_blob char(40);
    v_source_status text;
    v_source_sha char(64);
    v_source_blob char(40);
    v_source_locator text;
BEGIN
    IF NEW.account_code IS NULL OR NEW.account_code !~ '^[1-9][0-9]{3,5}$'
       OR NEW.account_code='110809'
       OR NEW.account_id IS NULL OR NEW.account_id='00000000-0000-0000-0000-000000000000'::uuid
       OR NEW.definition_version IS NULL OR NEW.definition_version<=0
       OR NEW.conflict_id IS NULL OR btrim(NEW.conflict_id)=''
       OR NEW.field_name IS NULL OR btrim(NEW.field_name)=''
       OR NEW.decision_ref IS NULL OR btrim(NEW.decision_ref)=''
       OR NEW.source_ref IS NULL OR btrim(NEW.source_ref)=''
       OR NEW.source_locator IS NULL OR btrim(NEW.source_locator)=''
       OR NEW.binding_effect IS DISTINCT FROM 'REFERENCE_ONLY' THEN
        RAISE EXCEPTION 'Migration 0064 requires an exact usable AccountId/AccountCode, definition version, conflict, field and immutable source references.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT r.account_id INTO v_registry_account_id
      FROM accounting.coa_account_registry r
     WHERE r.account_code=NEW.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
     FOR KEY SHARE;
    IF NOT FOUND OR v_registry_account_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Migration 0064 AccountId must match the exact usable AccountCode in the COA registry.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.definition_version INTO v_current_definition_version
      FROM accounting.coa_account_definitions d
     WHERE d.account_code=NEW.account_code
     ORDER BY d.definition_version DESC
     LIMIT 1
     FOR KEY SHARE;
    IF NOT FOUND OR v_current_definition_version IS DISTINCT FROM NEW.definition_version THEN
        RAISE EXCEPTION 'Migration 0064 binding must reference the exact latest immutable AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.field_status INTO v_field_status
      FROM accounting.coa_account_canonical_field_evidence e
     WHERE e.account_code=NEW.account_code
       AND e.definition_version=NEW.definition_version
       AND e.field_name=NEW.field_name
     FOR KEY SHARE;
    IF NOT FOUND OR v_field_status NOT IN ('UNRESOLVED','BLOCKED') THEN
        RAISE EXCEPTION 'Migration 0064 binds only an existing unresolved/blocked field on the exact definition version; it never rewrites or replaces Canonical evidence.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.resolution_status INTO v_resolution_status
      FROM accounting.coa_conflict_resolution_evidence e
     WHERE e.catalog_version=NEW.catalog_version
       AND e.source_id=NEW.source_id
       AND e.conflict_id=NEW.conflict_id
       AND e.account_code=NEW.account_code
       AND e.account_id=NEW.account_id
       AND e.definition_version=NEW.definition_version
       AND e.decision_ref=NEW.decision_ref
       AND e.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0064 conflict evidence row is missing for catalog/source/conflict/account/definition/decision tuple: catalog %, source %, conflict %, account %, AccountId %, definition %, decision %/%',
            NEW.catalog_version,NEW.source_id,NEW.conflict_id,NEW.account_code,NEW.account_id,
            NEW.definition_version,NEW.decision_ref,NEW.decision_version
            USING ERRCODE='23514';
    END IF;
    IF v_resolution_status NOT IN (
        'PolicyResolvedCanonicalBlocked',
        'RoleResolvedLifecycleBlocked',
        'DesignAcceptedBlocked',
        'PartiallyResolvedBlocked'
    ) THEN
        RAISE EXCEPTION 'Migration 0064 conflict evidence status % is not one of the allowed reference-only states for conflict %/%',
            v_resolution_status,NEW.account_code,NEW.conflict_id
            USING ERRCODE='23514';
    END IF;

    SELECT d.evidence_status,d.source_sha256,d.source_blob_sha
      INTO v_decision_status,v_decision_sha,v_decision_blob
      FROM accounting.coa_decision_evidence d
     WHERE d.decision_ref=NEW.decision_ref
       AND d.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND OR v_decision_status<>'OWNER_DECISION_RECORDED'
       OR v_decision_sha IS NULL OR v_decision_blob IS NULL THEN
        RAISE EXCEPTION 'Migration 0064 requires an exact SHA-pinned OWNER_DECISION_RECORDED decision.'
            USING ERRCODE='23514';
    END IF;

    SELECT s.evidence_status,s.source_sha256,s.source_blob_sha,s.evidence_locator
      INTO v_source_status,v_source_sha,v_source_blob,v_source_locator
      FROM accounting.coa_decision_evidence s
     WHERE s.decision_ref=NEW.source_ref
       AND s.decision_version=NEW.source_version
     FOR KEY SHARE;
    IF NOT FOUND OR v_source_status NOT IN ('OWNER_DECISION_RECORDED','SOURCE_REFERENCE')
       OR v_source_sha IS NULL OR v_source_blob IS NULL
       OR v_source_locator IS DISTINCT FROM NEW.source_locator THEN
        RAISE EXCEPTION 'Migration 0064 source reference must resolve to an exact SHA-pinned immutable source and locator.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.expected_value IS NULL THEN
        RAISE EXCEPTION 'Migration 0064 expected_value must be a JSON value (JSON null is permitted for an explicit N/A decision).'
            USING ERRCODE='22023';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $function$
BEGIN
    RAISE EXCEPTION 'Migration 0064 Owner-decision field bindings are append-only; corrections require a new definition and decision version.'
        USING ERRCODE='55000';
END;
$function$;

CREATE TABLE accounting.coa_account_class_vocabulary (
    class_code text NOT NULL CHECK (class_code ~ '^[A-Z][A-Z0-9_]{1,63}$'),
    definition_version smallint NOT NULL CHECK (definition_version>0),
    label_fa text NOT NULL CHECK (btrim(label_fa)<>'' AND label_fa=btrim(label_fa)),
    label_en text NOT NULL CHECK (btrim(label_en)<>'' AND label_en=btrim(label_en)),
    semantic_definition text NOT NULL CHECK (btrim(semantic_definition)<>'' AND semantic_definition=btrim(semantic_definition)),
    statement_placement text NOT NULL CHECK (btrim(statement_placement)<>'' AND statement_placement=btrim(statement_placement)),
    compatibility_contract jsonb NOT NULL CHECK (jsonb_typeof(compatibility_contract)='object'),
    vocabulary_status text NOT NULL CHECK (vocabulary_status IN ('PROPOSED','APPROVED','RETIRED')),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    architecture_decision_ref text NOT NULL,
    architecture_decision_version smallint NOT NULL CHECK (architecture_decision_version>0),
    source_ref text NOT NULL,
    source_version smallint NOT NULL CHECK (source_version>0),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>'' AND source_locator=btrim(source_locator)),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(class_code,definition_version),
    UNIQUE(class_code,decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (architecture_decision_ref,architecture_decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_account_class_vocabulary_guard_0064()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_decision_status text;
    v_decision_sha char(64);
    v_decision_blob char(40);
    v_architecture_status text;
    v_architecture_sha char(64);
    v_architecture_blob char(40);
    v_source_status text;
    v_source_sha char(64);
    v_source_blob char(40);
    v_locator text;
    v_latest_version smallint;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('ACCOUNT_CLASS:'||NEW.class_code),370038);

    SELECT COALESCE(max(v.definition_version),0)::smallint
      INTO v_latest_version
      FROM accounting.coa_account_class_vocabulary v
     WHERE v.class_code=NEW.class_code;
    IF NEW.definition_version<>v_latest_version+1 THEN
        RAISE EXCEPTION 'Migration 0064 AccountClass definition versions must advance exactly once.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.evidence_status,d.source_sha256,d.source_blob_sha
      INTO v_decision_status,v_decision_sha,v_decision_blob
      FROM accounting.coa_decision_evidence d
     WHERE d.decision_ref=NEW.decision_ref AND d.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND
       OR (NEW.vocabulary_status='APPROVED' AND v_decision_status<>'OWNER_DECISION_RECORDED')
       OR (NEW.vocabulary_status='APPROVED' AND (v_decision_sha IS NULL OR v_decision_blob IS NULL)) THEN
        RAISE EXCEPTION 'An APPROVED AccountClass requires exact SHA-pinned OWNER_DECISION_RECORDED evidence; proposal-only rows remain non-assignable.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.architecture_decision_ref=NEW.decision_ref
       AND NEW.architecture_decision_version=NEW.decision_version THEN
        RAISE EXCEPTION 'An APPROVED AccountClass requires distinct Owner and Architecture decision evidence.'
            USING ERRCODE='23514';
    END IF;

    SELECT a.evidence_status,a.source_sha256,a.source_blob_sha
      INTO v_architecture_status,v_architecture_sha,v_architecture_blob
      FROM accounting.coa_decision_evidence a
     WHERE a.decision_ref=NEW.architecture_decision_ref
       AND a.decision_version=NEW.architecture_decision_version
     FOR KEY SHARE;
    IF NEW.vocabulary_status='APPROVED'
       AND (NOT FOUND OR v_architecture_status<>'OWNER_DECISION_RECORDED'
            OR v_architecture_sha IS NULL OR v_architecture_blob IS NULL) THEN
        RAISE EXCEPTION 'An APPROVED AccountClass requires a separate SHA-pinned Architecture decision.'
            USING ERRCODE='23514';
    END IF;

    SELECT s.evidence_status,s.source_sha256,s.source_blob_sha,s.evidence_locator
      INTO v_source_status,v_source_sha,v_source_blob,v_locator
      FROM accounting.coa_decision_evidence s
     WHERE s.decision_ref=NEW.source_ref AND s.decision_version=NEW.source_version
     FOR KEY SHARE;
    IF NOT FOUND OR v_source_status NOT IN ('OWNER_DECISION_RECORDED','SOURCE_REFERENCE')
       OR v_source_sha IS NULL OR v_source_blob IS NULL
       OR v_locator IS DISTINCT FROM NEW.source_locator THEN
        RAISE EXCEPTION 'AccountClass source must be an exact SHA-pinned immutable source locator.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE VIEW accounting.coa_current_account_class_vocabulary AS
SELECT class_code,definition_version,label_fa,label_en,semantic_definition,
       statement_placement,compatibility_contract,vocabulary_status,
       decision_ref,decision_version,architecture_decision_ref,architecture_decision_version,
       source_ref,source_version,source_locator
  FROM (
      SELECT DISTINCT ON (class_code)
             class_code,definition_version,label_fa,label_en,semantic_definition,
             statement_placement,compatibility_contract,vocabulary_status,
             decision_ref,decision_version,architecture_decision_ref,architecture_decision_version,
             source_ref,source_version,source_locator
        FROM accounting.coa_account_class_vocabulary
       ORDER BY class_code,definition_version DESC
  ) latest
 WHERE vocabulary_status='APPROVED';

CREATE TRIGGER tr_coa_owner_decision_field_binding_guard_0064
BEFORE INSERT ON accounting.coa_owner_decision_field_bindings
FOR EACH ROW EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_guard_0064();
CREATE TRIGGER tr_coa_owner_decision_field_binding_immutable_0064
BEFORE UPDATE OR DELETE ON accounting.coa_owner_decision_field_bindings
FOR EACH ROW EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064();
CREATE TRIGGER tr_coa_owner_decision_field_binding_no_truncate_0064
BEFORE TRUNCATE ON accounting.coa_owner_decision_field_bindings
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064();

CREATE TRIGGER tr_coa_account_class_vocabulary_guard_0064
BEFORE INSERT ON accounting.coa_account_class_vocabulary
FOR EACH ROW EXECUTE FUNCTION accounting.coa_account_class_vocabulary_guard_0064();
CREATE TRIGGER tr_coa_account_class_vocabulary_immutable_0064
BEFORE UPDATE OR DELETE ON accounting.coa_account_class_vocabulary
FOR EACH ROW EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064();
CREATE TRIGGER tr_coa_account_class_vocabulary_no_truncate_0064
BEFORE TRUNCATE ON accounting.coa_account_class_vocabulary
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064();

REVOKE ALL ON TABLE
    accounting.coa_owner_decision_field_bindings,
    accounting.coa_account_class_vocabulary
FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_owner_decision_field_binding_guard_0064() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_account_class_vocabulary_guard_0064() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064() FROM PUBLIC;

DO $postconditions$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_owner_decision_field_bindings)<>0
       OR (SELECT count(*) FROM accounting.coa_account_class_vocabulary)<>0
       OR (SELECT count(*) FROM accounting.coa_current_account_class_vocabulary)<>0 THEN
        RAISE EXCEPTION 'Migration 0064 must create empty reference-only evidence and taxonomy structures; it must not seed Owner bindings or AccountClass values.'
            USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_financial_events
            WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))<>39
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0064 changed the 81-account/39-event fail-closed Posting boundary.'
            USING ERRCODE='55000';
    END IF;
END;
$postconditions$;
