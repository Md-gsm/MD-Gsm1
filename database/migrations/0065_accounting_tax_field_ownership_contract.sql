-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY
-- MD-Gsm Accounting Migration 0065
-- Tax-field ownership correction: Canonical v2 (28 account fields), event TaxMode,
-- and an empty versioned Tax Matrix contract. Disposable verification only.
-- Historical 0060 evidence remains byte-for-byte unchanged and append-only.
-- NO positive TaxMode, TaxLine, TaxPosting, Manual ALLOW, Accepted Rule,
-- Source Validator, Runtime grant, production apply, Posting Release or Go-Live.

DO $execution_scope_gate$
DECLARE v_marker text;
BEGIN
    SELECT COALESCE(pg_catalog.shobj_description(oid,'pg_database'),'')
      INTO v_marker FROM pg_catalog.pg_database WHERE datname=pg_catalog.current_database();
    IF v_marker NOT LIKE 'MDGSM_DISPOSABLE_TEST_DB;%'
       AND NOT (pg_catalog.current_database()='mdgsm'
                AND v_marker ~ '^MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;[0-9]+;[0-9]+$') THEN
        RAISE EXCEPTION 'Migration 0065 is restricted to explicitly marked run-scoped disposable databases; NO PRODUCTION APPLY.'
            USING ERRCODE='55000';
    END IF;
END;
$execution_scope_gate$;

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_canonical_field_evidence') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.coa_owner_decision_field_bindings') IS NULL
       OR to_regclass('accounting.posting_tax_policy_snapshots') IS NULL
       OR to_regclass('accounting.coa_canonical_contract_versions') IS NOT NULL
       OR to_regclass('accounting.coa_account_canonical_contract_bindings') IS NOT NULL
       OR to_regclass('accounting.tax_matrix_versions') IS NOT NULL
       OR to_regclass('accounting.tax_matrix_entries') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0065 requires exact 0064 foundations and refuses partial/duplicate application.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence)<>2550
       OR (SELECT count(*) FROM (
            SELECT d.account_code,d.definition_version
              FROM accounting.coa_current_account_definitions d
              JOIN accounting.coa_account_canonical_field_evidence e
                ON e.account_code=d.account_code
               AND e.definition_version=d.definition_version
             GROUP BY d.account_code,d.definition_version
            HAVING count(*)=30 AND count(DISTINCT e.field_name)=30
       ) current_definition_evidence)<>81
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence
            WHERE field_name IN ('TaxMode','TaxTreatment'))<>170
       OR (SELECT count(*) FROM accounting.coa_financial_events
            WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))<>39
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (SELECT 1 FROM accounting.manual_account_authorizations WHERE disposition='ALLOW')
       OR EXISTS (SELECT 1 FROM accounting.posting_tax_policy_snapshots) THEN
        RAISE EXCEPTION 'Migration 0065 requires exact 81x30 historical evidence, 39 blocked events, no accepted Posting/Manual/Tax activation and an empty legacy policy snapshot table.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

LOCK TABLE accounting.coa_account_registry,
           accounting.coa_account_definitions,
           accounting.coa_account_canonical_field_evidence,
           accounting.coa_financial_events,
           accounting.coa_decision_evidence
    IN SHARE ROW EXCLUSIVE MODE;

-- 0053's legacy account/event-scoped Tax Policy snapshot table is empty by preflight.
-- Remove that misleading alternate owner; the Tax Matrix below is the only future authority.
DROP TABLE accounting.posting_tax_policy_snapshots;

ALTER TABLE accounting.journals RENAME COLUMN tax_policy_snapshot TO tax_matrix_snapshot;

-- Version the contract instead of rewriting or relabelling the historical 0060 rows.
CREATE TABLE accounting.coa_canonical_contract_versions (
    contract_version smallint PRIMARY KEY CHECK (contract_version>0),
    contract_name text NOT NULL CHECK (btrim(contract_name)<>'' AND contract_name=btrim(contract_name)),
    field_names text[] NOT NULL,
    required_verified_fields text[] NOT NULL,
    contract_status text NOT NULL CHECK (contract_status IN ('HISTORICAL','CURRENT')),
    owner_decision_ref text,
    owner_decision_version smallint,
    architecture_decision_ref text,
    architecture_decision_version smallint,
    source_ref text NOT NULL,
    source_version smallint NOT NULL CHECK (source_version>0),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>'' AND source_locator=btrim(source_locator)),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CHECK (cardinality(field_names)>0),
    CHECK (cardinality(required_verified_fields)>0),
    CHECK (required_verified_fields <@ field_names),
    CHECK ((owner_decision_ref IS NULL)=(owner_decision_version IS NULL)),
    CHECK ((architecture_decision_ref IS NULL)=(architecture_decision_version IS NULL)),
    CHECK ((contract_status='HISTORICAL' AND owner_decision_ref IS NULL AND architecture_decision_ref IS NULL)
        OR (contract_status='CURRENT' AND owner_decision_ref IS NOT NULL AND architecture_decision_ref IS NOT NULL)),
    FOREIGN KEY (owner_decision_ref,owner_decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (architecture_decision_ref,architecture_decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE UNIQUE INDEX uq_coa_canonical_one_current_contract_0065
    ON accounting.coa_canonical_contract_versions(contract_status)
    WHERE contract_status='CURRENT';

CREATE FUNCTION accounting.coa_canonical_contract_version_reject_mutation_0065()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Canonical contract versions are immutable; a correction requires a new contract version.'
        USING ERRCODE='55000';
END;
$$;

CREATE TABLE accounting.coa_account_canonical_contract_bindings (
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    contract_version smallint NOT NULL REFERENCES accounting.coa_canonical_contract_versions(contract_version) ON DELETE RESTRICT,
    owner_decision_ref text NOT NULL,
    owner_decision_version smallint NOT NULL,
    architecture_decision_ref text NOT NULL,
    architecture_decision_version smallint NOT NULL,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,definition_version),
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (owner_decision_ref,owner_decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (architecture_decision_ref,architecture_decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (owner_decision_ref<>architecture_decision_ref),
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_account_canonical_contract_binding_guard_0065()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_registry_id uuid;
    v_latest_version integer;
    v_owner_status text;
    v_owner_sha char(64);
    v_owner_blob char(40);
    v_arch_status text;
    v_arch_sha char(64);
    v_arch_blob char(40);
    v_fields text[];
    v_count integer;
BEGIN
    IF NEW.contract_version<>2 OR NEW.account_code='110809' THEN
        RAISE EXCEPTION 'Migration 0065 binds usable accounts only to Canonical contract version 2.'
            USING ERRCODE='23514';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);
    SELECT account_id INTO v_registry_id
      FROM accounting.coa_account_registry
     WHERE account_code=NEW.account_code AND record_kind='ACCOUNT'
     FOR KEY SHARE;
    IF NOT FOUND OR v_registry_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'Canonical contract binding must match the exact stable AccountId.'
            USING ERRCODE='23514';
    END IF;

    SELECT max(definition_version) INTO v_latest_version
      FROM accounting.coa_account_definitions WHERE account_code=NEW.account_code;
    IF v_latest_version IS DISTINCT FROM NEW.definition_version THEN
        RAISE EXCEPTION 'Canonical contract binding must target the latest immutable AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT field_names INTO v_fields
      FROM accounting.coa_canonical_contract_versions
     WHERE contract_version=NEW.contract_version;
    SELECT count(*)::integer INTO v_count
      FROM accounting.coa_account_canonical_field_evidence e
     WHERE e.account_code=NEW.account_code AND e.definition_version=NEW.definition_version
       AND e.field_name=ANY(v_fields);
    IF v_count<>cardinality(v_fields) THEN
        RAISE EXCEPTION 'Canonical contract binding requires every exact v2 field evidence row; account %, found %, expected %.',
            NEW.account_code,v_count,cardinality(v_fields)
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha
      INTO v_owner_status,v_owner_sha,v_owner_blob
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.owner_decision_ref AND decision_version=NEW.owner_decision_version
     FOR KEY SHARE;
    IF NOT FOUND OR v_owner_status<>'OWNER_DECISION_RECORDED'
       OR v_owner_sha IS NULL OR v_owner_blob IS NULL THEN
        RAISE EXCEPTION 'Canonical v2 binding requires exact SHA-pinned Owner decision evidence.'
            USING ERRCODE='23514';
    END IF;

    SELECT evidence_status,source_sha256,source_blob_sha
      INTO v_arch_status,v_arch_sha,v_arch_blob
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.architecture_decision_ref AND decision_version=NEW.architecture_decision_version
     FOR KEY SHARE;
    IF NOT FOUND OR v_arch_status<>'ARCHITECTURE_DECISION_RECORDED'
       OR v_arch_sha IS NULL OR v_arch_blob IS NULL THEN
        RAISE EXCEPTION 'Canonical v2 binding requires distinct exact SHA-pinned Architecture decision evidence.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_account_canonical_contract_binding_reject_mutation_0065()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Canonical contract bindings are append-only; corrections require a new AccountDefinition and contract binding version.'
        USING ERRCODE='55000';
END;
$$;

-- Extend the evidence vocabulary without changing any existing decision row.
DO $decision_status$
DECLARE c record;
BEGIN
    FOR c IN
        SELECT conname FROM pg_catalog.pg_constraint
         WHERE conrelid='accounting.coa_decision_evidence'::regclass
           AND contype='c'
           AND pg_catalog.pg_get_constraintdef(oid) LIKE '%evidence_status%'
    LOOP
        EXECUTE format('ALTER TABLE accounting.coa_decision_evidence DROP CONSTRAINT %I',c.conname);
    END LOOP;
END;
$decision_status$;
ALTER TABLE accounting.coa_decision_evidence
    ADD CONSTRAINT ck_coa_decision_evidence_status_0065
    CHECK (evidence_status IN ('OWNER_DECISION_RECORDED','ARCHITECTURE_DECISION_RECORDED','SOURCE_REFERENCE','PROPOSAL_ONLY'));

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-TAX-FIELD-OWNERSHIP-0065-OWNER',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/sources/MDG-ACC-TAX-FIELD-OWNERSHIP-DECISIONS-001_v1.0.md',
     '01dd6d29ca7b6d67c0f07892e65c9eb7a5aeee2effb395cd3c4abed0a022a8be',
     'ea67bff4e4bab7f27c0f971f8a7f191b0281495c','Issue #331 comment 8290885916; exact Owner decision text in source archive.'),
    ('COA-TAX-FIELD-OWNERSHIP-0065-ARCH',1,'ARCHITECTURE_DECISION_RECORDED',
     'docs/modules/accounting/sources/MDG-ACC-TAX-FIELD-OWNERSHIP-DECISIONS-001_v1.0.md',
     '01dd6d29ca7b6d67c0f07892e65c9eb7a5aeee2effb395cd3c4abed0a022a8be',
     'ea67bff4e4bab7f27c0f971f8a7f191b0281495c','Issue #331 comment 8290937134 by mrdeljoe4; exact Architecture approval text in source archive.');

INSERT INTO accounting.coa_canonical_contract_versions
    (contract_version,contract_name,field_names,required_verified_fields,contract_status,
     owner_decision_ref,owner_decision_version,architecture_decision_ref,architecture_decision_version,
     source_ref,source_version,source_locator)
VALUES
    (1,'ACCOUNT_CANONICAL_30_FIELD_HISTORICAL',
     ARRAY['AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level',
       'AccountClass','Nature','NormalBalance','Postable','DirectPostingAllowed',
       'Status','EffectiveFrom','EffectiveTo','SubledgerType','FinancialEventEligibility',
       'TaxMode','TaxTreatment','RecognitionGate','ReconciliationPolicy','AgingPolicy',
       'StatementMapping','SourceReference','DecisionReference','ChangeRequestReference',
       'DefinitionVersion','AuditReference','TaxModeConstraint','RecognitionRule','Dimensions'],
     ARRAY['AccountId','AccountCode','TitleFa','Level','AccountClass','Postable',
       'DirectPostingAllowed','Status','EffectiveFrom','SubledgerType','FinancialEventEligibility',
       'TaxMode','TaxTreatment','RecognitionGate','ReconciliationPolicy','AgingPolicy',
       'StatementMapping','SourceReference','DecisionReference','DefinitionVersion','AuditReference'],
     'HISTORICAL',NULL,NULL,NULL,NULL,
     'COA-DOMAIN-FIELD-EVIDENCE-0060',1,'Migration 0060 historical 30-field contract; retained without mutation.'),
    (2,'ACCOUNT_CANONICAL_28_FIELD_TAX_OWNERSHIP_V2',
     ARRAY['AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level',
       'AccountClass','Nature','NormalBalance','Postable','DirectPostingAllowed',
       'Status','EffectiveFrom','EffectiveTo','SubledgerType','FinancialEventEligibility',
       'RecognitionGate','ReconciliationPolicy','AgingPolicy','StatementMapping',
       'SourceReference','DecisionReference','ChangeRequestReference','DefinitionVersion',
       'AuditReference','TaxModeConstraint','RecognitionRule','Dimensions'],
     ARRAY['AccountId','AccountCode','TitleFa','Level','AccountClass','Postable',
       'DirectPostingAllowed','Status','EffectiveFrom','SubledgerType','FinancialEventEligibility',
       'RecognitionGate','ReconciliationPolicy','AgingPolicy','StatementMapping','SourceReference',
       'DecisionReference','DefinitionVersion','AuditReference'],
     'CURRENT','COA-TAX-FIELD-OWNERSHIP-0065-OWNER',1,
     'COA-TAX-FIELD-OWNERSHIP-0065-ARCH',1,
     'COA-TAX-FIELD-OWNERSHIP-0065-OWNER',1,'Issue #331 approved tax-field ownership contract.');

INSERT INTO accounting.coa_account_canonical_contract_bindings
    (account_code,account_id,definition_version,contract_version,
     owner_decision_ref,owner_decision_version,architecture_decision_ref,architecture_decision_version)
SELECT r.account_code,r.account_id,d.definition_version,2,
       'COA-TAX-FIELD-OWNERSHIP-0065-OWNER',1,
       'COA-TAX-FIELD-OWNERSHIP-0065-ARCH',1
  FROM accounting.coa_account_registry r
  JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
 WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809'
 ORDER BY r.account_code;

CREATE TRIGGER tr_coa_canonical_contract_versions_immutable_0065
BEFORE UPDATE OR DELETE ON accounting.coa_canonical_contract_versions
FOR EACH ROW EXECUTE FUNCTION accounting.coa_canonical_contract_version_reject_mutation_0065();
CREATE TRIGGER tr_coa_canonical_contract_versions_no_truncate_0065
BEFORE TRUNCATE ON accounting.coa_canonical_contract_versions
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_canonical_contract_version_reject_mutation_0065();
CREATE TRIGGER tr_coa_canonical_contract_binding_guard_0065
BEFORE INSERT ON accounting.coa_account_canonical_contract_bindings
FOR EACH ROW EXECUTE FUNCTION accounting.coa_account_canonical_contract_binding_guard_0065();
CREATE TRIGGER tr_coa_canonical_contract_bindings_immutable_0065
BEFORE UPDATE OR DELETE ON accounting.coa_account_canonical_contract_bindings
FOR EACH ROW EXECUTE FUNCTION accounting.coa_account_canonical_contract_binding_reject_mutation_0065();
CREATE TRIGGER tr_coa_canonical_contract_bindings_no_truncate_0065
BEFORE TRUNCATE ON accounting.coa_account_canonical_contract_bindings
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_account_canonical_contract_binding_reject_mutation_0065();

DO $contract_shape$
DECLARE v1 text[]; v2 text[]; v1_required text[]; v2_required text[];
BEGIN
    SELECT field_names,required_verified_fields INTO v1,v1_required
      FROM accounting.coa_canonical_contract_versions WHERE contract_version=1 AND contract_status='HISTORICAL';
    SELECT field_names,required_verified_fields INTO v2,v2_required
      FROM accounting.coa_canonical_contract_versions WHERE contract_version=2 AND contract_status='CURRENT';
    IF cardinality(v1)<>30 OR cardinality(v1_required)<>21
       OR NOT ('TaxMode'=ANY(v1)) OR NOT ('TaxTreatment'=ANY(v1))
       OR cardinality(v2)<>28 OR cardinality(v2_required)<>19
       OR ('TaxMode'=ANY(v2)) OR ('TaxTreatment'=ANY(v2))
       OR NOT ('TaxModeConstraint'=ANY(v2))
       OR (SELECT count(*) FROM accounting.coa_account_canonical_contract_bindings WHERE contract_version=2)<>81 THEN
        RAISE EXCEPTION 'Canonical contract v1/v2 shape or 81-account decision-bound binding baseline is invalid.'
            USING ERRCODE='55000';
    END IF;
END;
$contract_shape$;

-- Prevent any new 30-field-era TaxMode/TaxTreatment evidence from being appended to a
-- definition version already bound to Canonical v2. Historical rows remain untouched.
CREATE FUNCTION accounting.coa_domain_field_guard_current_contract_0065()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE v_fields text[];
BEGIN
    SELECT v.field_names INTO v_fields
      FROM accounting.coa_account_canonical_contract_bindings b
      JOIN accounting.coa_canonical_contract_versions v ON v.contract_version=b.contract_version
     WHERE b.account_code=NEW.account_code
       AND b.definition_version=NEW.definition_version
       AND v.contract_status='CURRENT';
    IF FOUND AND NOT (NEW.field_name=ANY(v_fields)) THEN
        RAISE EXCEPTION 'Field % is outside the exact bound Canonical contract version % for AccountDefinition %, and cannot be appended.',
            NEW.field_name,2,NEW.account_code
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER tr_coa_domain_field_current_contract_guard_0065
BEFORE INSERT ON accounting.coa_account_canonical_field_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_domain_field_guard_current_contract_0065();

-- Prevent 0064 reference-only bindings from treating the moved fields as account fields.
CREATE FUNCTION accounting.coa_owner_decision_field_binding_tax_contract_guard_0065()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
BEGIN
    IF NEW.field_name IN ('TaxMode','TaxTreatment')
       AND EXISTS (
           SELECT 1 FROM accounting.coa_account_canonical_contract_bindings b
            WHERE b.account_code=NEW.account_code
              AND b.definition_version=NEW.definition_version
              AND b.contract_version=2
       ) THEN
        RAISE EXCEPTION 'TaxMode is FinancialEvent-owned and TaxTreatment is Tax-Matrix-owned; neither is an Account Canonical v2 field.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER tr_coa_owner_decision_field_binding_tax_contract_0065
BEFORE INSERT ON accounting.coa_owner_decision_field_bindings
FOR EACH ROW EXECUTE FUNCTION accounting.coa_owner_decision_field_binding_tax_contract_guard_0065();

-- New event definitions carry the sole runtime TaxMode. R1 is hard-locked to zero.
ALTER TABLE accounting.coa_financial_events
    ADD COLUMN tax_mode smallint NOT NULL DEFAULT 0
    CONSTRAINT ck_coa_financial_events_tax_mode_zero_0065 CHECK (tax_mode=0);

COMMENT ON COLUMN accounting.coa_financial_events.tax_mode IS
    'FinancialEvent-owned TaxMode. Migration 0065 enforces TaxMode=0 for all 39 R1 events; no TaxLine/TaxPosting is permitted. Positive modes require a separately approved future migration and legal Tax Matrix evidence.';

-- The Tax Matrix is a separate, versioned/effective-dated authority. No rows or legal rates are seeded.
CREATE TABLE accounting.tax_matrix_versions (
    organization_id uuid NOT NULL,
    matrix_version text NOT NULL CHECK (btrim(matrix_version)<>'' AND matrix_version=btrim(matrix_version)),
    version integer NOT NULL CHECK (version>0),
    status text NOT NULL CHECK (status IN ('DRAFT','APPROVED','BLOCKED','RETIRED')),
    effective_from date NOT NULL,
    effective_to date,
    legal_source_reference text NOT NULL CHECK (btrim(legal_source_reference)<>'' AND legal_source_reference=btrim(legal_source_reference)),
    legal_source_sha256 char(64) NOT NULL CHECK (legal_source_sha256 ~ '^[0-9a-f]{64}$'),
    legal_source_blob_sha char(40) NOT NULL CHECK (legal_source_blob_sha ~ '^[0-9a-f]{40}$'),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>'' AND source_locator=btrim(source_locator)),
    approved_by text,
    approved_at_utc timestamptz,
    recorded_by text NOT NULL CHECK (btrim(recorded_by)<>'' AND recorded_by=btrim(recorded_by)),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (organization_id,matrix_version,version),
    CHECK (effective_to IS NULL OR effective_to>=effective_from),
    CHECK ((status='APPROVED' AND approved_by IS NOT NULL AND btrim(approved_by)<>'' AND approved_at_utc IS NOT NULL)
        OR (status<>'APPROVED' AND approved_by IS NULL AND approved_at_utc IS NULL)),
    CHECK (isfinite(effective_from)),
    CHECK (effective_to IS NULL OR isfinite(effective_to)),
    CHECK (approved_at_utc IS NULL OR isfinite(approved_at_utc)),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.tax_matrix_entries (
    organization_id uuid NOT NULL,
    matrix_version text NOT NULL,
    matrix_version_number integer NOT NULL CHECK (matrix_version_number>0),
    entry_version integer NOT NULL CHECK (entry_version>0),
    item_service_classification text NOT NULL CHECK (btrim(item_service_classification)<>'' AND item_service_classification=btrim(item_service_classification)),
    taxpayer_status text NOT NULL CHECK (btrim(taxpayer_status)<>'' AND taxpayer_status=btrim(taxpayer_status)),
    jurisdiction_code text NOT NULL CHECK (btrim(jurisdiction_code)<>'' AND jurisdiction_code=btrim(jurisdiction_code)),
    tax_treatment text NOT NULL CHECK (btrim(tax_treatment)<>'' AND tax_treatment=btrim(tax_treatment)),
    rate_numerator numeric(20,0),
    rate_denominator numeric(20,0),
    exemption_code text,
    tax_line_required boolean NOT NULL,
    calculation_base text,
    rounding_mode text,
    effective_from date NOT NULL,
    effective_to date,
    legal_source_reference text NOT NULL CHECK (btrim(legal_source_reference)<>'' AND legal_source_reference=btrim(legal_source_reference)),
    legal_source_sha256 char(64) NOT NULL CHECK (legal_source_sha256 ~ '^[0-9a-f]{64}$'),
    legal_source_blob_sha char(40) NOT NULL CHECK (legal_source_blob_sha ~ '^[0-9a-f]{40}$'),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>'' AND source_locator=btrim(source_locator)),
    entry_status text NOT NULL CHECK (entry_status IN ('DRAFT','APPROVED','BLOCKED','RETIRED')),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (organization_id,matrix_version,matrix_version_number,entry_version),
    FOREIGN KEY (organization_id,matrix_version,matrix_version_number)
        REFERENCES accounting.tax_matrix_versions(organization_id,matrix_version,version) ON DELETE RESTRICT,
    CHECK ((rate_numerator IS NULL)=(rate_denominator IS NULL)),
    CHECK (
        (tax_line_required IS TRUE
            AND rate_numerator IS NOT NULL AND rate_numerator>0 AND rate_denominator>0
            AND exemption_code IS NULL
            AND calculation_base IN ('SOURCE_AMOUNT','NET_AMOUNT','GROSS_AMOUNT')
            AND rounding_mode IN ('FLOOR','CEILING','HALF_UP'))
        OR
        (tax_line_required IS FALSE
            AND rate_numerator IS NULL AND rate_denominator IS NULL
            AND exemption_code IS NOT NULL AND btrim(exemption_code)<>''
            AND calculation_base IS NULL AND rounding_mode IS NULL)
    ),
    CHECK (effective_to IS NULL OR effective_to>=effective_from),
    CHECK (isfinite(effective_from)),
    CHECK (effective_to IS NULL OR isfinite(effective_to)),
    CHECK (isfinite(recorded_at_utc))
);

CREATE UNIQUE INDEX uq_tax_matrix_entry_scope_effective_0065
    ON accounting.tax_matrix_entries
       (organization_id,matrix_version,matrix_version_number,item_service_classification,
        taxpayer_status,jurisdiction_code,effective_from)
    WHERE entry_status IN ('DRAFT','APPROVED');

CREATE FUNCTION accounting.tax_matrix_entry_guard_insert_0065()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_header_status text;
    v_header_from date;
    v_header_to date;
    v_header_source text;
    v_header_sha char(64);
    v_header_blob char(40);
    v_scope_key text;
BEGIN
    v_scope_key := NEW.organization_id::text || chr(31) || NEW.matrix_version || chr(31) ||
        NEW.matrix_version_number::text || chr(31) || NEW.item_service_classification || chr(31) ||
        NEW.taxpayer_status || chr(31) || NEW.jurisdiction_code;
    PERFORM pg_advisory_xact_lock(hashtext(v_scope_key),65065);

    SELECT status,effective_from,effective_to,legal_source_reference,legal_source_sha256,legal_source_blob_sha
      INTO v_header_status,v_header_from,v_header_to,v_header_source,v_header_sha,v_header_blob
      FROM accounting.tax_matrix_versions
     WHERE organization_id=NEW.organization_id
       AND matrix_version=NEW.matrix_version
       AND version=NEW.matrix_version_number
     FOR KEY SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tax Matrix entry must bind to an exact existing header version.'
            USING ERRCODE='23503';
    END IF;
    IF NEW.effective_from<v_header_from
       OR (v_header_to IS NOT NULL AND (NEW.effective_to IS NULL OR NEW.effective_to>v_header_to))
       OR NEW.legal_source_reference IS DISTINCT FROM v_header_source
       OR NEW.legal_source_sha256 IS DISTINCT FROM v_header_sha
       OR NEW.legal_source_blob_sha IS DISTINCT FROM v_header_blob THEN
        RAISE EXCEPTION 'Tax Matrix entry scope/date/legal-source must be contained in and identical to its exact header evidence.'
            USING ERRCODE='23514';
    END IF;
    IF NEW.entry_status='APPROVED' AND v_header_status<>'APPROVED' THEN
        RAISE EXCEPTION 'An APPROVED Tax Matrix entry requires its exact header to be APPROVED.'
            USING ERRCODE='23514';
    END IF;
    IF NEW.entry_status IN ('DRAFT','APPROVED') AND EXISTS (
        SELECT 1 FROM accounting.tax_matrix_entries e
         WHERE e.organization_id=NEW.organization_id
           AND e.matrix_version=NEW.matrix_version
           AND e.matrix_version_number=NEW.matrix_version_number
           AND e.item_service_classification=NEW.item_service_classification
           AND e.taxpayer_status=NEW.taxpayer_status
           AND e.jurisdiction_code=NEW.jurisdiction_code
           AND e.entry_status IN ('DRAFT','APPROVED')
           AND daterange(e.effective_from,COALESCE(e.effective_to,'infinity'::date),'[]')
               && daterange(NEW.effective_from,COALESCE(NEW.effective_to,'infinity'::date),'[]')
    ) THEN
        RAISE EXCEPTION 'Overlapping Tax Matrix entries for the same organization/classification/taxpayer/jurisdiction/date scope are ambiguous.'
            USING ERRCODE='23505';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER tr_tax_matrix_entry_scope_guard_0065
BEFORE INSERT ON accounting.tax_matrix_entries
FOR EACH ROW EXECUTE FUNCTION accounting.tax_matrix_entry_guard_insert_0065();

CREATE FUNCTION accounting.tax_matrix_reject_mutation_0065()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Tax Matrix versions and entries are append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$$;
CREATE TRIGGER tr_tax_matrix_versions_immutable_0065
BEFORE UPDATE OR DELETE ON accounting.tax_matrix_versions
FOR EACH ROW EXECUTE FUNCTION accounting.tax_matrix_reject_mutation_0065();
CREATE TRIGGER tr_tax_matrix_versions_no_truncate_0065
BEFORE TRUNCATE ON accounting.tax_matrix_versions
FOR EACH STATEMENT EXECUTE FUNCTION accounting.tax_matrix_reject_mutation_0065();
CREATE TRIGGER tr_tax_matrix_entries_immutable_0065
BEFORE UPDATE OR DELETE ON accounting.tax_matrix_entries
FOR EACH ROW EXECUTE FUNCTION accounting.tax_matrix_reject_mutation_0065();
CREATE TRIGGER tr_tax_matrix_entries_no_truncate_0065
BEFORE TRUNCATE ON accounting.tax_matrix_entries
FOR EACH STATEMENT EXECUTE FUNCTION accounting.tax_matrix_reject_mutation_0065();

-- Current read model projects only the 28 fields in the exact bound contract.
CREATE OR REPLACE VIEW accounting.coa_current_account_canonical_fields
WITH (security_barrier=true)
AS
SELECT d.account_code,r.account_id,d.definition_version,
       e.field_name,e.field_status,e.canonical_value,e.candidate_value,
       e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
       e.source_locator,e.decision_ref,e.decision_version,e.rationale,e.recorded_at_utc
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_registry r
    ON r.account_code=d.account_code AND r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL
  JOIN accounting.coa_account_canonical_contract_bindings b
    ON b.account_code=d.account_code AND b.definition_version=d.definition_version
  JOIN accounting.coa_canonical_contract_versions v
    ON v.contract_version=b.contract_version AND v.contract_status='CURRENT'
  JOIN accounting.coa_account_canonical_field_evidence e
    ON e.account_code=d.account_code AND e.definition_version=d.definition_version
   AND e.field_name=ANY(v.field_names)
 WHERE d.account_code<>'110809';

-- New AccountDefinition versions must be bound to the current contract and contain
-- exactly the fields named by that contract. Historical v1 rows remain untouched.
CREATE OR REPLACE FUNCTION accounting.coa_domain_field_require_complete_definition()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_fields text[];
    v_count integer;
    v_distinct integer;
BEGIN
    SELECT v.field_names INTO v_fields
      FROM accounting.coa_account_canonical_contract_bindings b
      JOIN accounting.coa_canonical_contract_versions v
        ON v.contract_version=b.contract_version
     WHERE b.account_code=NEW.account_code
       AND b.definition_version=NEW.definition_version
       AND v.contract_status='CURRENT';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Every new AccountDefinition version requires an exact current Canonical contract binding.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*)::integer,count(DISTINCT field_name)::integer
      INTO v_count,v_distinct
      FROM accounting.coa_account_canonical_field_evidence
     WHERE account_code=NEW.account_code AND definition_version=NEW.definition_version
       AND field_name=ANY(v_fields);
    IF v_count<>cardinality(v_fields) OR v_distinct<>cardinality(v_fields) THEN
        RAISE EXCEPTION 'Every AccountDefinition version requires exactly % current Canonical fields; account %, version %, rows %, distinct fields %.',
            cardinality(v_fields),NEW.account_code,NEW.definition_version,v_count,v_distinct
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Manual ALLOW remains impossible in R1, but its canonical-field contract is v2/28.
CREATE OR REPLACE FUNCTION accounting.manual_journal_assert_domain_canonical_fields(
    p_account_code text,p_definition_version integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_current_version integer;
    v_postable boolean;
    v_rows integer;
    v_distinct integer;
BEGIN
    IF p_account_code IS NULL OR btrim(p_account_code)='' OR p_definition_version IS NULL OR p_definition_version<=0 THEN
        RAISE EXCEPTION 'Manual ALLOW requires an exact Domain Canonical AccountCode and DefinitionVersion.'
            USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext(p_account_code),370037);

    SELECT d.definition_version,d.postable INTO v_current_version,v_postable
      FROM accounting.coa_account_definitions d
      JOIN accounting.coa_account_registry r ON r.account_code=d.account_code AND r.record_kind='ACCOUNT'
     WHERE d.account_code=p_account_code ORDER BY d.definition_version DESC LIMIT 1;
    IF v_current_version IS DISTINCT FROM p_definition_version THEN
        RAISE EXCEPTION 'Domain Canonical field evidence is not bound to the latest exact AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*)::integer,count(DISTINCT field_name)::integer INTO v_rows,v_distinct
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code=p_account_code AND definition_version=p_definition_version;

    IF v_rows<>28 OR v_distinct<>28
       OR EXISTS (
           SELECT 1 FROM (VALUES
             ('AccountId'),('AccountCode'),('TitleFa'),('TitleEn'),('ParentAccountId'),('Level'),
             ('AccountClass'),('Nature'),('NormalBalance'),('Postable'),('DirectPostingAllowed'),
             ('Status'),('EffectiveFrom'),('EffectiveTo'),('SubledgerType'),('FinancialEventEligibility'),
             ('RecognitionGate'),('ReconciliationPolicy'),('AgingPolicy'),('StatementMapping'),
             ('SourceReference'),('DecisionReference'),('ChangeRequestReference'),('DefinitionVersion'),
             ('AuditReference'),('TaxModeConstraint'),('RecognitionRule'),('Dimensions')
           ) required(field_name)
           WHERE NOT EXISTS (
             SELECT 1 FROM accounting.coa_current_account_canonical_fields e
              WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version
                AND e.field_name=required.field_name
           )
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields e
            WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version
              AND e.field_status NOT IN ('VERIFIED','NOT_APPLICABLE')
       )
       OR EXISTS (
           SELECT 1 FROM (VALUES
             ('AccountId'),('AccountCode'),('TitleFa'),('Level'),('AccountClass'),
             ('Postable'),('DirectPostingAllowed'),('Status'),('EffectiveFrom'),('SubledgerType'),
             ('FinancialEventEligibility'),('RecognitionGate'),('ReconciliationPolicy'),('AgingPolicy'),
             ('StatementMapping'),('SourceReference'),('DecisionReference'),('DefinitionVersion'),('AuditReference')
           ) required(field_name)
           WHERE NOT EXISTS (
             SELECT 1 FROM accounting.coa_current_account_canonical_fields e
              WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version
                AND e.field_name=required.field_name AND e.field_status='VERIFIED'
           )
       )
       OR (v_postable IS TRUE AND
           (SELECT count(*)::integer FROM accounting.coa_current_account_canonical_fields e
             WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version
               AND e.field_name IN ('Nature','NormalBalance','TaxModeConstraint','RecognitionRule')
               AND e.field_status='VERIFIED')<>4) THEN
        RAISE EXCEPTION 'Manual ALLOW requires complete Domain Canonical evidence: exactly 28 Canonical v2 fields, all 19 always-required fields VERIFIED, and Nature/NormalBalance/TaxModeConstraint/RecognitionRule VERIFIED when Postable=true.'
            USING ERRCODE='23514';
    END IF;
END;
$$;

DO $verification$
DECLARE
    v_accounts integer;
    v_current_rows integer;
    v_history_rows integer;
    v_bindings integer;
    v_tax_history integer;
    v_events integer;
    v_manual_blocked integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts FROM accounting.coa_current_account_definitions;
    SELECT count(*)::integer INTO v_current_rows FROM accounting.coa_current_account_canonical_fields;
    SELECT count(*)::integer INTO v_history_rows FROM accounting.coa_account_canonical_field_evidence;
    SELECT count(*)::integer INTO v_bindings FROM accounting.coa_account_canonical_contract_bindings;
    SELECT count(*)::integer INTO v_tax_history FROM accounting.coa_account_canonical_field_evidence
     WHERE field_name IN ('TaxMode','TaxTreatment');
    SELECT count(*)::integer INTO v_events FROM accounting.coa_financial_events WHERE tax_mode=0;
    SELECT count(*)::integer INTO v_manual_blocked FROM accounting.read_effective_coa_account_access(current_date)
     WHERE manual_status='BLOCKED';

    IF v_accounts<>81 OR v_current_rows<>2268 OR v_history_rows<>2550 OR v_bindings<>81
       OR v_tax_history<>170 OR v_events<>39 OR v_manual_blocked<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            GROUP BY account_code,definition_version HAVING count(*)<>28 OR count(DISTINCT field_name)<>28
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_fields WHERE field_name IN ('TaxMode','TaxTreatment'))
       OR EXISTS (SELECT 1 FROM accounting.coa_financial_events WHERE tax_mode<>0)
       OR EXISTS (SELECT 1 FROM accounting.tax_matrix_versions)
       OR EXISTS (SELECT 1 FROM accounting.tax_matrix_entries)
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (SELECT 1 FROM accounting.manual_account_authorizations WHERE disposition='ALLOW') THEN
        RAISE EXCEPTION 'Migration 0065 failed ownership/fail-closed verification: accounts %, current rows %, historical rows %, bindings %, historical tax rows %, zero-mode events %, manual blocked %.',
            v_accounts,v_current_rows,v_history_rows,v_bindings,v_tax_history,v_events,v_manual_blocked
            USING ERRCODE='55000';
    END IF;
END;
$verification$;

COMMENT ON TABLE accounting.coa_canonical_contract_versions IS
    'Versioned account Canonical field contracts. v1 preserves historical 30-field evidence; v2 is the current 28-field account contract and excludes FinancialEvent.TaxMode and TaxMatrix.TaxTreatment.';
COMMENT ON TABLE accounting.coa_account_canonical_contract_bindings IS
    'Append-only exact AccountCode/AccountId/DefinitionVersion to Canonical contract-version bindings, independently pinned to Owner and Architecture decisions.';
COMMENT ON TABLE accounting.tax_matrix_versions IS
    'Tax-owned effective-dated matrix headers. No legal matrix or approved rates are seeded; missing/unverified scope fails closed.';
COMMENT ON TABLE accounting.tax_matrix_entries IS
    'TaxTreatment and legal calculation evidence belong here, scoped by item/service classification, taxpayer status, jurisdiction and effective dates. No entries are seeded.';
