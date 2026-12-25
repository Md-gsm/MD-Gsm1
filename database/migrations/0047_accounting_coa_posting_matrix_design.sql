-- Migration 0047: complete, evidence-linked 7B design dispositions for all 39 financial events.
-- Design completeness does not grant Posting: accepted positive rules remain zero and every line is blocked.
-- This migration adds immutable design metadata only; it creates no Journal, Posting writer, runtime provider or grants.

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_subledger_contracts') IS NULL THEN
        RAISE EXCEPTION 'Migration 0047 requires the COA 0037-0046 and subledger baseline.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events)<>39
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry)<>82
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts)<>82
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_subledger_contracts
            WHERE posting_eligibility<>'BLOCKED'
               OR runtime_reconciliation_enabled IS TRUE
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER')<>1 THEN
        RAISE EXCEPTION 'Migration 0047 requires exact 39-event / 81-account Posting-blocked COA and subledger baseline.'
            USING ERRCODE='23514';
    END IF;

    IF to_regclass('accounting.coa_posting_matrix_event_versions') IS NOT NULL
       OR to_regclass('accounting.coa_posting_matrix_field_dispositions') IS NOT NULL
       OR to_regclass('accounting.coa_posting_matrix_line_dispositions') IS NOT NULL
       OR to_regclass('accounting.coa_posting_matrix_account_candidates') IS NOT NULL
       OR to_regclass('accounting.coa_posting_matrix_event_evidence') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0047 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('OWN-FE-01-02-001',1,'OWNER_DECISION_RECORDED','docs/finance/workpapers/p4h/integration/OWN-FE-01-02-001-v1.0.md',NULL,'e6909cf08dd03a24c3ea9edb3ae5883224204d9a','§3–§7; accepted recognition prerequisites; technical source contract and positive Posting Rules remain unaccepted.'),
    ('OWN-INV-018-v1.1',1,'OWNER_DECISION_RECORDED','docs/modules/inventory/OWN-INV-018_v1.1.md',NULL,'464c8371e1d88f0c5ba262855c26bcf2d32cd9ca','Owner-accepted Inventory business policy; technical event adapter and valuation acceptance remain pending.'),
    ('WP06-7D-v0.2',1,'SOURCE_REFERENCE','docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md',NULL,'2fa0cd41bd673bb03bc36cf91d45d0b3bc2fbcf6','67 registered test IDs; runtime status remains NOT RUN / NOT VERIFIED.'),
    ('SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2',1,'PROPOSAL_ONLY','docs/modules/sales/SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.2.md',NULL,'57d5b354060d13417ed0f373cd5854242dea7b4b','Whole proposal; source-owner technical acceptance not recorded.'),
    ('REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2',1,'PROPOSAL_ONLY','docs/modules/repairoperations/REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.2.md',NULL,'c4db27359869c4b2d64a157d87d954f15efbf4d8','Whole proposal; source-owner technical acceptance not recorded.'),
    ('INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4',1,'PROPOSAL_ONLY','docs/modules/inventory/INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001_v0.4.md',NULL,'abacc895ba5173b8efbc8989cc22a6be35ca44d0','Whole proposal; Inventory business policy is owner-approved but technical proposal is not accepted.')
ON CONFLICT (decision_ref,decision_version) DO NOTHING;

DO $evidence_integrity$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='OWN-FE-01-02-001' AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/finance/workpapers/p4h/integration/OWN-FE-01-02-001-v1.0.md'
           AND source_blob_sha='e6909cf08dd03a24c3ea9edb3ae5883224204d9a'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='OWN-INV-018-v1.1' AND decision_version=1
           AND evidence_status='OWNER_DECISION_RECORDED'
           AND source_ref='docs/modules/inventory/OWN-INV-018_v1.1.md'
           AND source_blob_sha='464c8371e1d88f0c5ba262855c26bcf2d32cd9ca'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='WP06-7D-v0.2' AND decision_version=1
           AND evidence_status='SOURCE_REFERENCE'
           AND source_ref='docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md'
           AND source_blob_sha='2fa0cd41bd673bb03bc36cf91d45d0b3bc2fbcf6'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2' AND decision_version=1
           AND evidence_status='PROPOSAL_ONLY'
           AND source_blob_sha='57d5b354060d13417ed0f373cd5854242dea7b4b'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2' AND decision_version=1
           AND evidence_status='PROPOSAL_ONLY'
           AND source_blob_sha='c4db27359869c4b2d64a157d87d954f15efbf4d8'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref='INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4' AND decision_version=1
           AND evidence_status='PROPOSAL_ONLY'
           AND source_blob_sha='abacc895ba5173b8efbc8989cc22a6be35ca44d0'
    ) THEN
        RAISE EXCEPTION 'Migration 0047 source/owner evidence lineage is missing or conflicts with immutable prior evidence.'
            USING ERRCODE='23514';
    END IF;
END;
$evidence_integrity$;

CREATE TABLE accounting.coa_posting_matrix_event_versions (
    event_code text NOT NULL
        REFERENCES accounting.coa_financial_events(event_code) ON DELETE RESTRICT,
    matrix_version integer NOT NULL CHECK (matrix_version>0),
    event_name text NOT NULL CHECK (btrim(event_name)<>''),
    event_name_fa text NOT NULL CHECK (btrim(event_name_fa)<>''),
    test_id text NOT NULL CHECK (test_id ~ '^MDG-FIN-GATE-[0-9]{3}$'),
    open_issue_id text NOT NULL CHECK (open_issue_id ~ '^7B-OPEN-[0-9]{3}$'),
    scope_classification text NOT NULL CHECK (scope_classification IN ('R1','R2')),
    event_disposition text NOT NULL CHECK (event_disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')),
    design_status text NOT NULL CHECK (design_status IN ('DESIGN_COMPLETE_WITH_BLOCKERS','DESIGN_COMPLETE_R2_DEFERRED')),
    posting_eligibility text NOT NULL DEFAULT 'BLOCKED' CHECK (posting_eligibility='BLOCKED'),
    posting_rule_id text CHECK (posting_rule_id IS NULL),
    accepted_positive_posting_rule boolean NOT NULL DEFAULT false CHECK (accepted_positive_posting_rule IS FALSE),
    trigger_policy text NOT NULL,
    source_refs text[] NOT NULL,
    decision_refs text[] NOT NULL,
    proposal_refs text[] NOT NULL,
    matrix_sha256 char(64) NOT NULL CHECK (matrix_sha256 ~ '^[0-9a-f]{64}$'),
    event_payload jsonb NOT NULL CHECK (jsonb_typeof(event_payload)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (event_code,matrix_version),
    CHECK (array_position(source_refs,NULL) IS NULL),
    CHECK (array_position(decision_refs,NULL) IS NULL),
    CHECK (array_position(proposal_refs,NULL) IS NULL),
    CHECK ((scope_classification='R2' AND event_disposition='SCOPE_BLOCKED_R1'
                            AND design_status='DESIGN_COMPLETE_R2_DEFERRED')
        OR (scope_classification='R1' AND event_disposition='POSTING_BLOCKED'
                            AND design_status='DESIGN_COMPLETE_WITH_BLOCKERS')),
    CHECK (event_payload->>'eventCode'=event_code),
    CHECK (event_payload->>'postingEligibility'='BLOCKED'),
    CHECK (event_payload->>'acceptedPositivePostingRule'='false'),
    CHECK (event_payload->>'postingRuleId' IS NULL),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_posting_matrix_field_dispositions (
    event_code text NOT NULL,
    matrix_version integer NOT NULL,
    field_name text NOT NULL CHECK (field_name IN (
        'FEId','EventName','SourceEvent','Trigger','Preconditions','RecognitionTime','SourceDocument',
        'DebitAccountCode','DebitCondition','CreditAccountCode','CreditCondition','AmountBasis','CostBasis',
        'TaxMode','SubledgerUpdates','Dimensions','InventoryEffect','PartyEffect','PostingIdentity','IdempotencyKey',
        'ReversalRule','PeriodRule','AtomicityBoundary','RetryBehavior','Authorization','AuditEvents','TestCaseIDs',
        'EvidenceRequirements','SourceRefs','DesignStatus','OpenIssueIDs'
    )),
    disposition_status text NOT NULL CHECK (disposition_status IN ('VERIFIED_REFERENCE','POLICY_DEFINED','PARTIAL','BLOCKED')),
    disposition_value text NOT NULL CHECK (btrim(disposition_value)<>''),
    blocking_reasons text[] NOT NULL DEFAULT ARRAY[]::text[],
    source_refs text[] NOT NULL,
    decision_refs text[] NOT NULL,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (event_code,matrix_version,field_name),
    FOREIGN KEY (event_code,matrix_version)
        REFERENCES accounting.coa_posting_matrix_event_versions(event_code,matrix_version) ON DELETE RESTRICT,
    CHECK (array_position(blocking_reasons,NULL) IS NULL),
    CHECK (array_position(source_refs,NULL) IS NULL),
    CHECK (array_position(decision_refs,NULL) IS NULL),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_posting_matrix_line_dispositions (
    event_code text NOT NULL,
    matrix_version integer NOT NULL,
    line_side text NOT NULL CHECK (line_side IN ('DEBIT','CREDIT')),
    line_status text NOT NULL DEFAULT 'BLOCKED' CHECK (line_status='BLOCKED'),
    account_code varchar(6) CHECK (account_code IS NULL),
    condition_id text NOT NULL CHECK (btrim(condition_id)<>''),
    amount_basis text NOT NULL CHECK (btrim(amount_basis)<>''),
    candidate_account_codes varchar(6)[] NOT NULL DEFAULT ARRAY[]::varchar(6)[],
    blocking_reasons text[] NOT NULL,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (event_code,matrix_version,line_side),
    FOREIGN KEY (event_code,matrix_version)
        REFERENCES accounting.coa_posting_matrix_event_versions(event_code,matrix_version) ON DELETE RESTRICT,
    CHECK (cardinality(candidate_account_codes)=0),
    CHECK (cardinality(blocking_reasons)>0),
    CHECK (array_position(blocking_reasons,NULL) IS NULL),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_posting_matrix_account_candidates (
    event_code text NOT NULL,
    matrix_version integer NOT NULL,
    account_code varchar(6) NOT NULL
        REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    candidate_disposition text NOT NULL CHECK (candidate_disposition IN (
        'CANDIDATE_ONLY','CONDITIONAL_ONLY','CONTROL_ONLY','CLASSIFICATION_ONLY','INACTIVE_R1',
        'SEPARATE_SCOPE_ONLY','FORBIDDEN_FOR_ROLE','DRAFT','SEPARATE_FLOW_ONLY','R2_ONLY',
        'UNRESOLVED','TEMPORARY_CONTROL_ONLY'
    )),
    mapping_side text NOT NULL DEFAULT 'UNASSIGNED' CHECK (mapping_side='UNASSIGNED'),
    rationale text NOT NULL CHECK (btrim(rationale)<>''),
    posting_eligible boolean NOT NULL DEFAULT false CHECK (posting_eligible IS FALSE),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (event_code,matrix_version,account_code,candidate_disposition),
    FOREIGN KEY (event_code,matrix_version)
        REFERENCES accounting.coa_posting_matrix_event_versions(event_code,matrix_version) ON DELETE RESTRICT,
    CHECK (account_code<>'110809'),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_posting_matrix_event_evidence (
    event_code text NOT NULL,
    matrix_version integer NOT NULL,
    evidence_ref text NOT NULL,
    evidence_version smallint NOT NULL CHECK (evidence_version>0),
    evidence_role text NOT NULL CHECK (evidence_role IN ('ARCHITECTURE','WORKPAPER','TEST_REGISTRY','OWNER_DECISION','SOURCE_PROPOSAL')),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (event_code,matrix_version,evidence_ref,evidence_version),
    FOREIGN KEY (event_code,matrix_version)
        REFERENCES accounting.coa_posting_matrix_event_versions(event_code,matrix_version) ON DELETE RESTRICT,
    FOREIGN KEY (evidence_ref,evidence_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_coa_posting_matrix_design_status
    ON accounting.coa_posting_matrix_event_versions(design_status,scope_classification,event_code);
CREATE INDEX ix_coa_posting_matrix_candidate_account
    ON accounting.coa_posting_matrix_account_candidates(account_code,event_code);

CREATE FUNCTION accounting.coa_posting_matrix_reject_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION '7B Posting Matrix source/design evidence is append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_posting_matrix_guard_event_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF NEW.posting_eligibility<>'BLOCKED'
       OR NEW.posting_rule_id IS NOT NULL
       OR NEW.accepted_positive_posting_rule IS TRUE THEN
        RAISE EXCEPTION 'Migration 0047 cannot accept or activate a positive Posting Rule.'
            USING ERRCODE='23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'COA Posting eligibility is no longer globally blocked; Migration 0047 refuses to proceed.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER tr_coa_posting_matrix_event_insert_guard
BEFORE INSERT ON accounting.coa_posting_matrix_event_versions
FOR EACH ROW EXECUTE FUNCTION accounting.coa_posting_matrix_guard_event_insert();

DO $immutable$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'coa_posting_matrix_event_versions',
        'coa_posting_matrix_field_dispositions',
        'coa_posting_matrix_line_dispositions',
        'coa_posting_matrix_account_candidates',
        'coa_posting_matrix_event_evidence'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_posting_matrix_reject_mutation()',
            'tr_'||t||'_immutable',t);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_posting_matrix_reject_mutation()',
            'tr_'||t||'_no_truncate',t);
    END LOOP;
END;
$immutable$;

DO $seed$
DECLARE
    v_matrix jsonb := $matrix$
{
  "schemaVersion": 1,
  "matrixId": "MDG-COA-7B-POSTING-MATRIX",
  "version": 1,
  "authority": "MDG-ARCH-MASTER-001 v3.0.4",
  "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
  "postingRelease": "NOT_GRANTED",
  "runtimePostingEnabled": false,
  "acceptedPositivePostingRules": 0,
  "expectedEventCount": 39,
  "requiredFields": [
    "FEId",
    "EventName",
    "SourceEvent",
    "Trigger",
    "Preconditions",
    "RecognitionTime",
    "SourceDocument",
    "DebitAccountCode",
    "DebitCondition",
    "CreditAccountCode",
    "CreditCondition",
    "AmountBasis",
    "CostBasis",
    "TaxMode",
    "SubledgerUpdates",
    "Dimensions",
    "InventoryEffect",
    "PartyEffect",
    "PostingIdentity",
    "IdempotencyKey",
    "ReversalRule",
    "PeriodRule",
    "AtomicityBoundary",
    "RetryBehavior",
    "Authorization",
    "AuditEvents",
    "TestCaseIDs",
    "EvidenceRequirements",
    "SourceRefs",
    "DesignStatus",
    "OpenIssueIDs"
  ],
  "sourceEvidence": [
    {
      "reference": "MDG-ARCH-MASTER-001-V3.0.4",
      "version": 1,
      "kind": "ARCHITECTURE",
      "status": "SOURCE_REFERENCE"
    },
    {
      "reference": "WP06-7B-v0.2",
      "version": 1,
      "kind": "WORKPAPER",
      "status": "SOURCE_REFERENCE"
    },
    {
      "reference": "WP06-7C-v0.4",
      "version": 1,
      "kind": "WORKPAPER",
      "status": "SOURCE_REFERENCE"
    },
    {
      "reference": "WP06-7D-v0.2",
      "version": 1,
      "kind": "TEST_REGISTRY",
      "status": "SOURCE_REFERENCE"
    },
    {
      "reference": "OWN-7C-043",
      "version": 1,
      "kind": "OWNER_DECISION",
      "status": "OWNER_DECISION_RECORDED"
    },
    {
      "reference": "OWN-FE-01-02-001",
      "version": 1,
      "kind": "OWNER_DECISION",
      "status": "OWNER_DECISION_RECORDED"
    },
    {
      "reference": "OWN-INV-018-v1.1",
      "version": 1,
      "kind": "OWNER_POLICY",
      "status": "OWNER_DECISION_RECORDED"
    },
    {
      "reference": "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
      "version": 1,
      "kind": "SOURCE_PROPOSAL",
      "status": "PROPOSAL_ONLY"
    },
    {
      "reference": "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
      "version": 1,
      "kind": "SOURCE_PROPOSAL",
      "status": "PROPOSAL_ONLY"
    },
    {
      "reference": "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
      "version": 1,
      "kind": "SOURCE_PROPOSAL",
      "status": "PROPOSAL_ONLY"
    }
  ],
  "events": [
    {
      "eventCode": "FE-01",
      "eventName": "GoodsSale",
      "eventNameFa": "فروش کالا",
      "testId": "MDG-FIN-GATE-001",
      "openIssueId": "7B-OPEN-001",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "FE-01 requires immutable commercial lines plus Inventory committed fulfillment and transfer-of-control; invoice, receipt or reservation alone is insufficient",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-FE-01-02-001"
      ],
      "proposalRefs": [
        "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-01",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "فروش کالا / GoodsSale",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Trigger": {
          "status": "PARTIAL",
          "value": "Committed Inventory fulfillment and transfer-of-control evidence; delivery trigger not technically mapped",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "FE-01 requires immutable commercial lines plus Inventory committed fulfillment and transfer-of-control; invoice, receipt or reservation alone is insufficient",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition after committed fulfillment and transfer of control; exact authoritative timestamp/field not accepted",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-001",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-001",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "4101",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Revenue candidate only",
          "postingEligible": false
        },
        {
          "accountCode": " no accepted debit/credit pair or Revenue recognition rule",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "FE-01 requires immutable commercial lines plus Inventory committed fulfillment and transfer-of-control; invoice, receipt or reservation alone is insufficient"
    },
    {
      "eventCode": "FE-02",
      "eventName": "RepairService",
      "eventNameFa": "خدمات تعمیر",
      "testId": "MDG-FIN-GATE-002",
      "openIssueId": "7B-OPEN-002",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Standard physical repair requires authorized technical completion, required independent QC/readiness and confirmed customer/authorized-recipient handover. R1 intake remains disabled; no synthetic RepairCase",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-FE-01-02-001"
      ],
      "proposalRefs": [
        "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-02",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "خدمات تعمیر / RepairService",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Trigger": {
          "status": "PARTIAL",
          "value": "Technical completion, required QC/readiness and confirmed handover; source trigger not technically mapped",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Standard physical repair requires authorized technical completion, required independent QC/readiness and confirmed customer/authorized-recipient handover. R1 intake remains disabled; no synthetic RepairCase",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Standard physical repair after technical completion, required QC and confirmed handover; exact timestamp/field not accepted",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-002",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-002",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-FE-01-02-001"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "4102",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Service revenue candidate only",
          "postingEligible": false
        },
        {
          "accountCode": " R1 actual-source and complete source-owner contract not accepted",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Standard physical repair requires authorized technical completion, required independent QC/readiness and confirmed customer/authorized-recipient handover. R1 intake remains disabled; no synthetic RepairCase"
    },
    {
      "eventCode": "FE-03",
      "eventName": "PaymentReceipt",
      "eventNameFa": "دریافت وجه",
      "testId": "MDG-FIN-GATE-003",
      "openIssueId": "7B-OPEN-003",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Receipt is a funds movement, not revenue recognition; cash, bank and PSP holding/settlement are distinct flows",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-03",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "دریافت وجه / PaymentReceipt",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Receipt is a funds movement, not revenue recognition; cash, bank and PSP holding/settlement are distinct flows",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Receipt is a funds movement, not revenue recognition; cash, bank and PSP holding/settlement are distinct flows",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-003",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-003",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "1101",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cash drawer receipt subledger",
          "postingEligible": false
        },
        {
          "accountCode": " shift count and actor evidence required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "1102",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Bank statement/transaction line reconciliation",
          "postingEligible": false
        },
        {
          "accountCode": " value date required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110302",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "PSP funds-held clearing",
          "postingEligible": false
        },
        {
          "accountCode": " three-way System/PSP/Bank evidence",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": " never physical cash-in-transit",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Receipt is a funds movement, not revenue recognition; cash, bank and PSP holding/settlement are distinct flows"
    },
    {
      "eventCode": "FE-04",
      "eventName": "CustomerAdvanceReceipt",
      "eventNameFa": "پیش‌دریافت مشتری",
      "testId": "MDG-FIN-GATE-004",
      "openIssueId": "7B-OPEN-004",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Customer advance remains a liability until the underlying obligation is fulfilled or refunded; receipt alone is not income",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-04",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "پیش‌دریافت مشتری / CustomerAdvanceReceipt",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Customer advance remains a liability until the underlying obligation is fulfilled or refunded; receipt alone is not income",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Customer advance remains a liability until the underlying obligation is fulfilled or refunded; receipt alone is not income",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-004",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-004",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2105",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Customer order advance liability",
          "postingEligible": false
        },
        {
          "accountCode": " lifecycle and allocation rules unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Customer advance remains a liability until the underlying obligation is fulfilled or refunded; receipt alone is not income"
    },
    {
      "eventCode": "FE-05",
      "eventName": "ReceiptAllocation",
      "eventNameFa": "تخصیص دریافت",
      "testId": "MDG-FIN-GATE-005",
      "openIssueId": "7B-OPEN-005",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Allocation is independent from receipt and recognition; partial/multiple allocations must not duplicate cash or revenue",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-05",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "تخصیص دریافت / ReceiptAllocation",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Allocation is independent from receipt and recognition; partial/multiple allocations must not duplicate cash or revenue",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Allocation is independent from receipt and recognition; partial/multiple allocations must not duplicate cash or revenue",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-005",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-005",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2105",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Only where allocation consumes an existing customer advance",
          "postingEligible": false
        },
        {
          "accountCode": " no independent account mapping accepted",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Allocation is independent from receipt and recognition; partial/multiple allocations must not duplicate cash or revenue"
    },
    {
      "eventCode": "FE-06",
      "eventName": "SupplierInvoiceRecognition",
      "eventNameFa": "فاکتور خرید و بدهی تأمین‌کننده",
      "testId": "MDG-FIN-GATE-006",
      "openIssueId": "7B-OPEN-006",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Supplier invoice payable, goods received-not-invoiced and recoverable purchase tax are separate recognition facts; invoice/receipt ordering matters",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-06",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "فاکتور خرید و بدهی تأمین‌کننده / SupplierInvoiceRecognition",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Supplier invoice payable, goods received-not-invoiced and recoverable purchase tax are separate recognition facts; invoice/receipt ordering matters",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Supplier invoice payable, goods received-not-invoiced and recoverable purchase tax are separate recognition facts; invoice/receipt ordering matters",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-006",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-006",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2101",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Supplier invoice AP",
          "postingEligible": false
        },
        {
          "accountCode": " Party × Invoice × Allocation subledger",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "2103",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Goods received-not-invoiced (GRNI)",
          "postingEligible": false
        },
        {
          "accountCode": " receipt/invoice matching required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110701",
          "disposition": "CONDITIONAL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Recoverable purchase tax only with effective Tax Matrix, TaxMode and legal recoverability evidence",
          "postingEligible": false
        }
      ],
      "notes": "Supplier invoice payable, goods received-not-invoiced and recoverable purchase tax are separate recognition facts; invoice/receipt ordering matters"
    },
    {
      "eventCode": "FE-07",
      "eventName": "InventoryReceiptRecognition",
      "eventNameFa": "رسید و شناسایی موجودی",
      "testId": "MDG-FIN-GATE-007",
      "openIssueId": "7B-OPEN-007",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Inventory owns committed receipt, quantity and valuation evidence. 110801 is the sole Inventory GL control; 110802–110806 are classification-only rollups",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-07",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "رسید و شناسایی موجودی / InventoryReceiptRecognition",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "PARTIAL",
          "value": "Inventory owns committed receipt, quantity and valuation evidence. 110801 is the sole Inventory GL control; 110802–110806 are classification-only rollups",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Inventory owns committed receipt, quantity and valuation evidence. 110801 is the sole Inventory GL control; 110802–110806 are classification-only rollups",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-007",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-007",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110801",
          "disposition": "CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Sole Inventory GL control",
          "postingEligible": false
        },
        {
          "accountCode": " aggregate valuation only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110802",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Subledger classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls only to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110803",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Subledger classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls only to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110804",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Subledger classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls only to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110805",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Subledger classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls only to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110806",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Subledger classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls only to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Inventory owns committed receipt, quantity and valuation evidence. 110801 is the sole Inventory GL control; 110802–110806 are classification-only rollups"
    },
    {
      "eventCode": "FE-08",
      "eventName": "CostOfGoodsSold",
      "eventNameFa": "بهای تمام‌شده کالای فروش‌رفته",
      "testId": "MDG-FIN-GATE-008",
      "openIssueId": "7B-OPEN-008",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Cost recognition requires Inventory-owned committed issue/fulfillment evidence and approved costing pool/identity. WAC grain ProductVariant × Warehouse; Specific Identification for serial items",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-08",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "بهای تمام‌شده کالای فروش‌رفته / CostOfGoodsSold",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Cost recognition requires Inventory-owned committed issue/fulfillment evidence and approved costing pool/identity. WAC grain ProductVariant × Warehouse; Specific Identification for serial items",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Cost recognition requires Inventory-owned committed issue/fulfillment evidence and approved costing pool/identity. WAC grain ProductVariant × Warehouse; Specific Identification for serial items",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-008",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-008",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "5101",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "COGS candidate only",
          "postingEligible": false
        },
        {
          "accountCode": " cost-layer/valuation service and issue bridge unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110801",
          "disposition": "CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory valuation control only",
          "postingEligible": false
        },
        {
          "accountCode": " no account-side line inferred",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Cost recognition requires Inventory-owned committed issue/fulfillment evidence and approved costing pool/identity. WAC grain ProductVariant × Warehouse; Specific Identification for serial items"
    },
    {
      "eventCode": "FE-09",
      "eventName": "RepairPartConsumption",
      "eventNameFa": "مصرف قطعه در تعمیر / WIP محدود",
      "testId": "MDG-FIN-GATE-009",
      "openIssueId": "7B-OPEN-009",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "110807 is INACTIVE in R1 and is not generic WIP; repair intake and WIP are disabled. FE-09 must not be conflated with fixed-asset depreciation",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-09",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "مصرف قطعه در تعمیر / WIP محدود / RepairPartConsumption",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "110807 is INACTIVE in R1 and is not generic WIP; repair intake and WIP are disabled. FE-09 must not be conflated with fixed-asset depreciation",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "110807 is INACTIVE in R1 and is not generic WIP; repair intake and WIP are disabled. FE-09 must not be conflated with fixed-asset depreciation",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "R1 inactive 110807; no R1 repair part or WIP posting",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-009",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-009",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110807",
          "disposition": "INACTIVE_R1",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inactive",
          "postingEligible": false
        },
        {
          "accountCode": " no new R1 posting or generic WIP substitution",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "6105",
          "disposition": "SEPARATE_SCOPE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Fixed-asset depreciation expense is a separate R2 subject, not a FE-09 repair part account",
          "postingEligible": false
        },
        {
          "accountCode": "1202",
          "disposition": "SEPARATE_SCOPE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Accumulated depreciation/fixed assets are separate R2 scope",
          "postingEligible": false
        }
      ],
      "notes": "110807 is INACTIVE in R1 and is not generic WIP; repair intake and WIP are disabled. FE-09 must not be conflated with fixed-asset depreciation"
    },
    {
      "eventCode": "FE-10",
      "eventName": "SalesFinancialReturn",
      "eventNameFa": "برگشت مالی فروش",
      "testId": "MDG-FIN-GATE-010",
      "openIssueId": "7B-OPEN-010",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Commercial return entitlement, credit/revenue-tax reversal and refund are distinct from physical receipt/inspection/restock",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [
        "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-10",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "برگشت مالی فروش / SalesFinancialReturn",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Commercial return entitlement, credit/revenue-tax reversal and refund are distinct from physical receipt/inspection/restock",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Commercial return entitlement, credit/revenue-tax reversal and refund are distinct from physical receipt/inspection/restock",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-010",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-010",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Commercial return entitlement, credit/revenue-tax reversal and refund are distinct from physical receipt/inspection/restock"
    },
    {
      "eventCode": "FE-10b",
      "eventName": "PhysicalGoodsReturn",
      "eventNameFa": "برگشت فیزیکی کالا",
      "testId": "MDG-FIN-GATE-011",
      "openIssueId": "7B-OPEN-011",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Physical return is an Inventory-owned movement, independent of refund and revenue/tax reversal. Returned stock stays unavailable until inspection/disposition",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
        "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-10b",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "برگشت فیزیکی کالا / PhysicalGoodsReturn",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "PARTIAL",
          "value": "Physical return is an Inventory-owned movement, independent of refund and revenue/tax reversal. Returned stock stays unavailable until inspection/disposition",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Physical return is an Inventory-owned movement, independent of refund and revenue/tax reversal. Returned stock stays unavailable until inspection/disposition",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-011",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4;SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-011",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110801",
          "disposition": "CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Any eventual valuation effect rolls to sole Inventory GL control",
          "postingEligible": false
        },
        {
          "accountCode": " no direct debit/credit side accepted",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110802",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification only",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110803",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification only",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110804",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification only",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110805",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification only",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110806",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification only",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Physical return is an Inventory-owned movement, independent of refund and revenue/tax reversal. Returned stock stays unavailable until inspection/disposition"
    },
    {
      "eventCode": "FE-11",
      "eventName": "SupplierPurchaseReturn",
      "eventNameFa": "برگشت خرید",
      "testId": "MDG-FIN-GATE-012",
      "openIssueId": "7B-OPEN-012",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Physical return, supplier credit note, AP/GRNI and purchase-tax reversal are separate linked facts",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-11",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "برگشت خرید / SupplierPurchaseReturn",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Physical return, supplier credit note, AP/GRNI and purchase-tax reversal are separate linked facts",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Physical return, supplier credit note, AP/GRNI and purchase-tax reversal are separate linked facts",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-012",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-012",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Physical return, supplier credit note, AP/GRNI and purchase-tax reversal are separate linked facts"
    },
    {
      "eventCode": "FE-12",
      "eventName": "CustomerRefund",
      "eventNameFa": "بازپرداخت مشتری",
      "testId": "MDG-FIN-GATE-013",
      "openIssueId": "7B-OPEN-013",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "2107 is Unallocated Receipts, not Refund Payable. Refund liability account and lifecycle are not canonically defined",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-12",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "بازپرداخت مشتری / CustomerRefund",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "2107 is Unallocated Receipts, not Refund Payable. Refund liability account and lifecycle are not canonically defined",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "2107 is Unallocated Receipts, not Refund Payable. Refund liability account and lifecycle are not canonically defined",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-013",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-013",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2107",
          "disposition": "FORBIDDEN_FOR_ROLE",
          "mappingSide": "UNASSIGNED",
          "rationale": "Must not be used as Refund Payable",
          "postingEligible": false
        },
        {
          "accountCode": " remains incoming unallocated receipt only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "2107 is Unallocated Receipts, not Refund Payable. Refund liability account and lifecycle are not canonically defined"
    },
    {
      "eventCode": "FE-13",
      "eventName": "DiscountContraRevenue",
      "eventNameFa": "تخفیف / کاهنده درآمد",
      "testId": "MDG-FIN-GATE-014",
      "openIssueId": "7B-OPEN-014",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Economic nature is Contra Revenue, but 4201–4203 remain DRAFT/unresolved and no reason-code/account mapping is accepted",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-13",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "تخفیف / کاهنده درآمد / DiscountContraRevenue",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Economic nature is Contra Revenue, but 4201–4203 remain DRAFT/unresolved and no reason-code/account mapping is accepted",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Economic nature is Contra Revenue, but 4201–4203 remain DRAFT/unresolved and no reason-code/account mapping is accepted",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-014",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-014",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "4201",
          "disposition": "DRAFT",
          "mappingSide": "UNASSIGNED",
          "rationale": "Draft only",
          "postingEligible": false
        },
        {
          "accountCode": " no direct posting",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "4202",
          "disposition": "DRAFT",
          "mappingSide": "UNASSIGNED",
          "rationale": "Draft only",
          "postingEligible": false
        },
        {
          "accountCode": " no direct posting",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "4203",
          "disposition": "DRAFT",
          "mappingSide": "UNASSIGNED",
          "rationale": "Draft only",
          "postingEligible": false
        },
        {
          "accountCode": " no direct posting",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Economic nature is Contra Revenue, but 4201–4203 remain DRAFT/unresolved and no reason-code/account mapping is accepted"
    },
    {
      "eventCode": "FE-14",
      "eventName": "ChequeLifecycle",
      "eventNameFa": "چرخه چک",
      "testId": "MDG-FIN-GATE-015",
      "openIssueId": "7B-OPEN-015",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Owner-defined cheque roles 110401–110404 exist but source title/attributes, lifecycle transition crosswalk and event source are not verified",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-7C-004-R1"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-14",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "چرخه چک / ChequeLifecycle",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Owner-defined cheque roles 110401–110404 exist but source title/attributes, lifecycle transition crosswalk and event source are not verified",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Owner-defined cheque roles 110401–110404 exist but source title/attributes, lifecycle transition crosswalk and event source are not verified",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-015",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-015",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-7C-004-R1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110401",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cheque role accepted by OWN-7C-004-R1",
          "postingEligible": false
        },
        {
          "accountCode": " source and state mapping unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110402",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cheque role accepted by OWN-7C-004-R1",
          "postingEligible": false
        },
        {
          "accountCode": " source and state mapping unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110403",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cheque role accepted by OWN-7C-004-R1",
          "postingEligible": false
        },
        {
          "accountCode": " source and state mapping unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110404",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cheque role accepted by OWN-7C-004-R1",
          "postingEligible": false
        },
        {
          "accountCode": " source and state mapping unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Owner-defined cheque roles 110401–110404 exist but source title/attributes, lifecycle transition crosswalk and event source are not verified"
    },
    {
      "eventCode": "FE-15",
      "eventName": "FreightAndLandedCost",
      "eventNameFa": "هزینه‌های حمل و landed cost",
      "testId": "MDG-FIN-GATE-016",
      "openIssueId": "7B-OPEN-016",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "6104 is not a generic Landed Cost account. Economic nature, capitalization/expense and allocation basis are unresolved",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-15",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "هزینه‌های حمل و landed cost / FreightAndLandedCost",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "6104 is not a generic Landed Cost account. Economic nature, capitalization/expense and allocation basis are unresolved",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "6104 is not a generic Landed Cost account. Economic nature, capitalization/expense and allocation basis are unresolved",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-016",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-016",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "6104",
          "disposition": "FORBIDDEN_FOR_ROLE",
          "mappingSide": "UNASSIGNED",
          "rationale": "Not accepted as generic Landed Cost mapping",
          "postingEligible": false
        }
      ],
      "notes": "6104 is not a generic Landed Cost account. Economic nature, capitalization/expense and allocation basis are unresolved"
    },
    {
      "eventCode": "FE-16",
      "eventName": "InventoryCountVariance",
      "eventNameFa": "کسری و مازاد شمارش موجودی",
      "testId": "MDG-FIN-GATE-017",
      "openIssueId": "7B-OPEN-017",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Shortage 110808 and surplus 2113 are separate suspense categories; surplus never auto-recognizes income. Count/recount and independent approval required",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-16",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "کسری و مازاد شمارش موجودی / InventoryCountVariance",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Shortage 110808 and surplus 2113 are separate suspense categories; surplus never auto-recognizes income. Count/recount and independent approval required",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Shortage 110808 and surplus 2113 are separate suspense categories; surplus never auto-recognizes income. Count/recount and independent approval required",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-017",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-017",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110808",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Shortage suspense",
          "postingEligible": false
        },
        {
          "accountCode": " count identity, approval and aging required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "2113",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory surplus suspense",
          "postingEligible": false
        },
        {
          "accountCode": " independent recount and approval required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "620201",
          "disposition": "INACTIVE",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inactive in R1",
          "postingEligible": false
        },
        {
          "accountCode": " no new posting",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Shortage 110808 and surplus 2113 are separate suspense categories; surplus never auto-recognizes income. Count/recount and independent approval required"
    },
    {
      "eventCode": "FE-17",
      "eventName": "CashVariance",
      "eventNameFa": "مغایرت و کسری صندوق",
      "testId": "MDG-FIN-GATE-018",
      "openIssueId": "7B-OPEN-018",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "2112 is cash overage suspense; 610801 only for proven/approved cash shortage. These are not netted",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-17",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "مغایرت و کسری صندوق / CashVariance",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "2112 is cash overage suspense; 610801 only for proven/approved cash shortage. These are not netted",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "2112 is cash overage suspense; 610801 only for proven/approved cash shortage. These are not netted",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-018",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-018",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2112",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Cash overage suspense",
          "postingEligible": false
        },
        {
          "accountCode": " investigation and clearing required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "610801",
          "disposition": "CONDITIONAL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Only a proven and independently approved cash shortage",
          "postingEligible": false
        },
        {
          "accountCode": " canonical side mapping remains blocked",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "2112 is cash overage suspense; 610801 only for proven/approved cash shortage. These are not netted"
    },
    {
      "eventCode": "FE-18",
      "eventName": "CashTransferClearing",
      "eventNameFa": "انتقال وجه نقد / clearing",
      "testId": "MDG-FIN-GATE-019",
      "openIssueId": "7B-OPEN-019",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "1110 is physical cash-in-transit only; 110302 is PSP clearing and must not be substituted",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-18",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "انتقال وجه نقد / clearing / CashTransferClearing",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "1110 is physical cash-in-transit only; 110302 is PSP clearing and must not be substituted",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "1110 is physical cash-in-transit only; 110302 is PSP clearing and must not be substituted",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-019",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-019",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "1110",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Physical cash transfer in transit",
          "postingEligible": false
        },
        {
          "accountCode": " courier/receipt chain required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110302",
          "disposition": "SEPARATE_FLOW_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "PSP clearing",
          "postingEligible": false
        },
        {
          "accountCode": " never physical cash-in-transit",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "1110 is physical cash-in-transit only; 110302 is PSP clearing and must not be substituted"
    },
    {
      "eventCode": "FE-19",
      "eventName": "LossDamageTheft",
      "eventNameFa": "خسارت، ضایعات، سرقت و مسئولیت",
      "testId": "MDG-FIN-GATE-020",
      "openIssueId": "7B-OPEN-020",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Damage, waste, theft, equipment failure and technician responsibility are distinct causes; recoverable claims and expense are not interchangeable",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
        "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-19",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "خسارت، ضایعات، سرقت و مسئولیت / LossDamageTheft",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Damage, waste, theft, equipment failure and technician responsibility are distinct causes; recoverable claims and expense are not interchangeable",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Damage, waste, theft, equipment failure and technician responsibility are distinct causes; recoverable claims and expense are not interchangeable",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-020",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4;REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-020",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Damage, waste, theft, equipment failure and technician responsibility are distinct causes; recoverable claims and expense are not interchangeable"
    },
    {
      "eventCode": "FE-20",
      "eventName": "AcceptedServiceUninvoiced",
      "eventNameFa": "خدمت دریافت‌شده و صورتحساب‌نشده",
      "testId": "MDG-FIN-GATE-021",
      "openIssueId": "7B-OPEN-021",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "2114 is DESIGN_ONLY and only for accepted service with an evidenced obligation; 5103 unresolved and 2102 inactive",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-20",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "خدمت دریافت‌شده و صورتحساب‌نشده / AcceptedServiceUninvoiced",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "2114 is DESIGN_ONLY and only for accepted service with an evidenced obligation; 5103 unresolved and 2102 inactive",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "2114 is DESIGN_ONLY and only for accepted service with an evidenced obligation; 5103 unresolved and 2102 inactive",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-021",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-021",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2114",
          "disposition": "DESIGN_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Accepted service uninvoiced liability design-only",
          "postingEligible": false
        },
        {
          "accountCode": " no posting eligibility",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "5103",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "No expense account mapping",
          "postingEligible": false
        },
        {
          "accountCode": "2102",
          "disposition": "INACTIVE",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inactive",
          "postingEligible": false
        },
        {
          "accountCode": " no new posting",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "2114 is DESIGN_ONLY and only for accepted service with an evidenced obligation; 5103 unresolved and 2102 inactive"
    },
    {
      "eventCode": "FE-21",
      "eventName": "TradeInPurchaseAndSale",
      "eventNameFa": "معامله تعویض / Trade-In",
      "testId": "MDG-FIN-GATE-022",
      "openIssueId": "7B-OPEN-022",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Used-device purchase and new-goods sale are two distinct documents with one TradeInId; no netting. IMEI is a legal/product identifier, not the accounting identity",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
        "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-21",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "معامله تعویض / Trade-In / TradeInPurchaseAndSale",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Used-device purchase and new-goods sale are two distinct documents with one TradeInId; no netting. IMEI is a legal/product identifier, not the accounting identity",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Used-device purchase and new-goods sale are two distinct documents with one TradeInId; no netting. IMEI is a legal/product identifier, not the accounting identity",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Inventory costing policy and event cost layer not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "Inventory-owned movement or valuation may apply; exact effect and source reference open",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-022",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4;SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-022",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2111",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Trade-in vendor payable, separate document",
          "postingEligible": false
        },
        {
          "accountCode": "110803",
          "disposition": "CLASSIFICATION_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Inventory classification",
          "postingEligible": false
        },
        {
          "accountCode": " rolls to 110801 only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Used-device purchase and new-goods sale are two distinct documents with one TradeInId; no netting. IMEI is a legal/product identifier, not the accounting identity"
    },
    {
      "eventCode": "FE-22",
      "eventName": "BankPspFee",
      "eventNameFa": "کارمزد بانکی و PSP",
      "testId": "MDG-FIN-GATE-023",
      "openIssueId": "7B-OPEN-023",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "6106/6107 are expense candidates tied to statement/settlement evidence; fee must not be double-counted in 110302 PSP clearing",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-22",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "کارمزد بانکی و PSP / BankPspFee",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "6106/6107 are expense candidates tied to statement/settlement evidence; fee must not be double-counted in 110302 PSP clearing",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "6106/6107 are expense candidates tied to statement/settlement evidence; fee must not be double-counted in 110302 PSP clearing",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-023",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-023",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "6106",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Treasury statement fee candidate",
          "postingEligible": false
        },
        {
          "accountCode": " source line and settlement bridge required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "6107",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Treasury statement fee candidate",
          "postingEligible": false
        },
        {
          "accountCode": " source line and settlement bridge required",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110302",
          "disposition": "SEPARATE_FLOW_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "PSP clearing includes gross/fee/net bridge",
          "postingEligible": false
        },
        {
          "accountCode": " do not double count fee",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "6106/6107 are expense candidates tied to statement/settlement evidence; fee must not be double-counted in 110302 PSP clearing"
    },
    {
      "eventCode": "FE-23",
      "eventName": "TechnicianCommission",
      "eventNameFa": "کارمزد / کمیسیون تکنسین",
      "testId": "MDG-FIN-GATE-024",
      "openIssueId": "7B-OPEN-024",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Commission entitlement is distinct from payroll and service revenue; only after valid technical completion/approval. Payout is separate",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [
        "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-23",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "کارمزد / کمیسیون تکنسین / TechnicianCommission",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Commission entitlement is distinct from payroll and service revenue; only after valid technical completion/approval. Payout is separate",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Commission entitlement is distinct from payroll and service revenue; only after valid technical completion/approval. Payout is separate",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-024",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-024",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "5104",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Commission expense candidate",
          "postingEligible": false
        },
        {
          "accountCode": " eligibility and basis unresolved",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "2108",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Technician commission payable candidate",
          "postingEligible": false
        },
        {
          "accountCode": " distinct from payroll",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Commission entitlement is distinct from payroll and service revenue; only after valid technical completion/approval. Payout is separate"
    },
    {
      "eventCode": "FE-24",
      "eventName": "FixedAssetLifecycle",
      "eventNameFa": "دارایی ثابت و استهلاک",
      "testId": "MDG-FIN-GATE-025",
      "openIssueId": "7B-OPEN-025",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Fixed asset lifecycle is outside R1; fixed asset subledger and its entire recognition/reversal chain are deferred",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-24",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "دارایی ثابت و استهلاک / FixedAssetLifecycle",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Fixed asset lifecycle is outside R1; fixed asset subledger and its entire recognition/reversal chain are deferred",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Fixed asset lifecycle is outside R1; fixed asset subledger and its entire recognition/reversal chain are deferred",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-025",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-025",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "1201",
          "disposition": "R2_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Fixed asset cost",
          "postingEligible": false
        },
        {
          "accountCode": " R2 only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "1202",
          "disposition": "R2_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Accumulated depreciation",
          "postingEligible": false
        },
        {
          "accountCode": " R2 only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "6105",
          "disposition": "R2_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Depreciation expense",
          "postingEligible": false
        },
        {
          "accountCode": " R2 only",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Fixed asset lifecycle is outside R1; fixed asset subledger and its entire recognition/reversal chain are deferred"
    },
    {
      "eventCode": "FE-25",
      "eventName": "InstallmentAndInterest",
      "eventNameFa": "اقساط و بهره",
      "testId": "MDG-FIN-GATE-026",
      "openIssueId": "7B-OPEN-026",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Installment and interest recognition are outside R1; payment schedule and financial instrument lifecycle are deferred",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-25",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "اقساط و بهره / InstallmentAndInterest",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Installment and interest recognition are outside R1; payment schedule and financial instrument lifecycle are deferred",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Installment and interest recognition are outside R1; payment schedule and financial instrument lifecycle are deferred",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-026",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-026",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Installment and interest recognition are outside R1; payment schedule and financial instrument lifecycle are deferred"
    },
    {
      "eventCode": "FE-26",
      "eventName": "ForeignCurrencyRevaluation",
      "eventNameFa": "ارز و تجدید ارزیابی",
      "testId": "MDG-FIN-GATE-027",
      "openIssueId": "7B-OPEN-027",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "FX source, effective dates, monetary item taxonomy and revaluation are outside R1",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-26",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "ارز و تجدید ارزیابی / ForeignCurrencyRevaluation",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "FX source, effective dates, monetary item taxonomy and revaluation are outside R1",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "FX source, effective dates, monetary item taxonomy and revaluation are outside R1",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-027",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-027",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "FX source, effective dates, monetary item taxonomy and revaluation are outside R1"
    },
    {
      "eventCode": "FE-27",
      "eventName": "TaxRecognition",
      "eventNameFa": "مالیات خرید و فروش",
      "testId": "MDG-FIN-GATE-028",
      "openIssueId": "7B-OPEN-028",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "TaxMode=0 blocks all tax channels; positive tax requires approved Tax Matrix, effective date, exemption and legal recoverability evidence",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-27",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "مالیات خرید و فروش / TaxRecognition",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "TaxMode=0 blocks all tax channels; positive tax requires approved Tax Matrix, effective date, exemption and legal recoverability evidence",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "TaxMode=0 blocks all tax channels; positive tax requires approved Tax Matrix, effective date, exemption and legal recoverability evidence",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-028",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-028",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110701",
          "disposition": "CONDITIONAL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Recoverable purchase tax only when supported by effective approved Tax Matrix and legal recoverability",
          "postingEligible": false
        },
        {
          "accountCode": "1109",
          "disposition": "CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Purchase tax control",
          "postingEligible": false
        },
        {
          "accountCode": " positive tax path requires TaxMode and Tax Matrix",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "2109",
          "disposition": "CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Output tax control",
          "postingEligible": false
        },
        {
          "accountCode": " positive tax path requires TaxMode and Tax Matrix",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "TaxMode=0 blocks all tax channels; positive tax requires approved Tax Matrix, effective date, exemption and legal recoverability evidence"
    },
    {
      "eventCode": "FE-28",
      "eventName": "OpeningBalance",
      "eventNameFa": "مانده افتتاحیه",
      "testId": "MDG-FIN-GATE-029",
      "openIssueId": "7B-OPEN-029",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "3199 is a temporary opening trial balance control, never equity or income; opening entries need owner evidence and approval",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-28",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "مانده افتتاحیه / OpeningBalance",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "3199 is a temporary opening trial balance control, never equity or income; opening entries need owner evidence and approval",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "3199 is a temporary opening trial balance control, never equity or income; opening entries need owner evidence and approval",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-029",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-029",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "3199",
          "disposition": "TEMPORARY_CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Temporary opening trial balance control",
          "postingEligible": false
        },
        {
          "accountCode": " never equity or income",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "3199 is a temporary opening trial balance control, never equity or income; opening entries need owner evidence and approval"
    },
    {
      "eventCode": "FE-29",
      "eventName": "FiscalPeriodClose",
      "eventNameFa": "بستن و بازگشایی دوره",
      "testId": "MDG-FIN-GATE-030",
      "openIssueId": "7B-OPEN-030",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Close requires reconciliation and zero unresolved pending journals; reopen requires separate reason and authorization",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-29",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "بستن و بازگشایی دوره / FiscalPeriodClose",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Close requires reconciliation and zero unresolved pending journals; reopen requires separate reason and authorization",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Close requires reconciliation and zero unresolved pending journals; reopen requires separate reason and authorization",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-030",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-030",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Close requires reconciliation and zero unresolved pending journals; reopen requires separate reason and authorization"
    },
    {
      "eventCode": "FE-30",
      "eventName": "ManualJournal",
      "eventNameFa": "سند دستی",
      "testId": "MDG-FIN-GATE-031",
      "openIssueId": "7B-OPEN-031",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Manual Journal requires server-side permission, SoD/maker-checker, immutable audit and linked reversal",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-30",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "سند دستی / ManualJournal",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Manual Journal requires server-side permission, SoD/maker-checker, immutable audit and linked reversal",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Manual Journal requires server-side permission, SoD/maker-checker, immutable audit and linked reversal",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-031",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-031",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Manual Journal requires server-side permission, SoD/maker-checker, immutable audit and linked reversal"
    },
    {
      "eventCode": "FE-31",
      "eventName": "InterWarehouseTransfer",
      "eventNameFa": "انتقال بین انبارها",
      "testId": "MDG-FIN-GATE-032",
      "openIssueId": "7B-OPEN-032",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Inter-warehouse transfer is outside R1; source/destination warehouse stock movement and accounting are deferred",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-31",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "انتقال بین انبارها / InterWarehouseTransfer",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Inter-warehouse transfer is outside R1; source/destination warehouse stock movement and accounting are deferred",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Inter-warehouse transfer is outside R1; source/destination warehouse stock movement and accounting are deferred",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-032",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-032",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Inter-warehouse transfer is outside R1; source/destination warehouse stock movement and accounting are deferred"
    },
    {
      "eventCode": "FE-32",
      "eventName": "GenericWorkInProgress",
      "eventNameFa": "کار در جریان عمومی",
      "testId": "MDG-FIN-GATE-033",
      "openIssueId": "7B-OPEN-033",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Generic WIP and repair workflow are R2; 110807 is inactive and not a generic WIP account",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043",
        "OWN-INV-018-v1.1"
      ],
      "proposalRefs": [
        "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
      ],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-32",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "کار در جریان عمومی / GenericWorkInProgress",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Generic WIP and repair workflow are R2; 110807 is inactive and not a generic WIP account",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Generic WIP and repair workflow are R2; 110807 is inactive and not a generic WIP account",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "InventoryEffect": {
          "status": "PARTIAL",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-033",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2;REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-033",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2"
          ],
          "decisions": [
            "OWN-7C-043",
            "OWN-INV-018-v1.1"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110807",
          "disposition": "INACTIVE_R1",
          "mappingSide": "UNASSIGNED",
          "rationale": "110807 is inactive and not a generic WIP account",
          "postingEligible": false
        }
      ],
      "notes": "Generic WIP and repair workflow are R2; 110807 is inactive and not a generic WIP account"
    },
    {
      "eventCode": "FE-33",
      "eventName": "UnallocatedReceiptAndPayment",
      "eventNameFa": "دریافت و پرداخت تخصیص‌نیافته",
      "testId": "MDG-FIN-GATE-034",
      "openIssueId": "7B-OPEN-034",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "2107 is incoming unallocated receipt; 110703 is outgoing unallocated payment. Direction and aging remain separate; never net",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-33",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "دریافت و پرداخت تخصیص‌نیافته / UnallocatedReceiptAndPayment",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "2107 is incoming unallocated receipt; 110703 is outgoing unallocated payment. Direction and aging remain separate; never net",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "2107 is incoming unallocated receipt; 110703 is outgoing unallocated payment. Direction and aging remain separate; never net",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-034",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-034",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "2107",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Incoming unallocated receipts only",
          "postingEligible": false
        },
        {
          "accountCode": " explicitly not Refund Payable",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        },
        {
          "accountCode": "110703",
          "disposition": "CANDIDATE_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Outgoing unallocated payment only",
          "postingEligible": false
        },
        {
          "accountCode": " separate direction and aging",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "2107 is incoming unallocated receipt; 110703 is outgoing unallocated payment. Direction and aging remain separate; never net"
    },
    {
      "eventCode": "FE-34",
      "eventName": "FiscalYearClose",
      "eventNameFa": "بستن سال مالی",
      "testId": "MDG-FIN-GATE-035",
      "openIssueId": "7B-OPEN-035",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Year close requires canonical equity mapping, fiscal-period workflow, repeat safety and approval; 3199 is not equity",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-34",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "بستن سال مالی / FiscalYearClose",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Year close requires canonical equity mapping, fiscal-period workflow, repeat safety and approval; 3199 is not equity",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Year close requires canonical equity mapping, fiscal-period workflow, repeat safety and approval; 3199 is not equity",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-035",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-035",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "3101",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3102",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3103",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3104",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3105",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3199",
          "disposition": "TEMPORARY_CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Opening balance suspense is not equity",
          "postingEligible": false
        }
      ],
      "notes": "Year close requires canonical equity mapping, fiscal-period workflow, repeat safety and approval; 3199 is not equity"
    },
    {
      "eventCode": "FE-35",
      "eventName": "GeneralExpense",
      "eventNameFa": "هزینه عمومی",
      "testId": "MDG-FIN-GATE-036",
      "openIssueId": "7B-OPEN-036",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Expense recognition requires economic nature, source evidence, service period and allocation; 110702 only for genuine prepayment",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-35",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "هزینه عمومی / GeneralExpense",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Expense recognition requires economic nature, source evidence, service period and allocation; 110702 only for genuine prepayment",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Expense recognition requires economic nature, source evidence, service period and allocation; 110702 only for genuine prepayment",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-036",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-036",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "110702",
          "disposition": "CONDITIONAL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "Prepaid asset only for evidenced future economic benefit",
          "postingEligible": false
        },
        {
          "accountCode": " payment timing alone is insufficient",
          "mappingSide": "UNASSIGNED",
          "postingEligible": false
        }
      ],
      "notes": "Expense recognition requires economic nature, source evidence, service period and allocation; 110702 only for genuine prepayment"
    },
    {
      "eventCode": "FE-36",
      "eventName": "UnknownFinancialEvent",
      "eventNameFa": "رویداد مالی ناشناخته",
      "testId": "MDG-FIN-GATE-037",
      "openIssueId": "7B-OPEN-037",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Unknown event/account/mapping must never fall back to a generic account or journal",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-36",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "رویداد مالی ناشناخته / UnknownFinancialEvent",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Unknown event/account/mapping must never fall back to a generic account or journal",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Unknown event/account/mapping must never fall back to a generic account or journal",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-037",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-037",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Unknown event/account/mapping must never fall back to a generic account or journal"
    },
    {
      "eventCode": "FE-37",
      "eventName": "Payroll",
      "eventNameFa": "حقوق و دستمزد",
      "testId": "MDG-FIN-GATE-038",
      "openIssueId": "7B-OPEN-038",
      "scopeClassification": "R2",
      "eventDisposition": "SCOPE_BLOCKED_R1",
      "designStatus": "DESIGN_COMPLETE_R2_DEFERRED",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "Payroll is R2; operational technician commission FE-23 is separate",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-37",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "حقوق و دستمزد / Payroll",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "Payroll is R2; operational technician commission FE-23 is separate",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "Payroll is R2; operational technician commission FE-23 is separate",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "R2 scope blocked; no inventory effect",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-038",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_R2_DEFERRED",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-038",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [],
      "notes": "Payroll is R2; operational technician commission FE-23 is separate"
    },
    {
      "eventCode": "FE-38",
      "eventName": "EquityMovement",
      "eventNameFa": "حقوق مالکانه",
      "testId": "MDG-FIN-GATE-039",
      "openIssueId": "7B-OPEN-039",
      "scopeClassification": "R1",
      "eventDisposition": "POSTING_BLOCKED",
      "designStatus": "DESIGN_COMPLETE_WITH_BLOCKERS",
      "postingEligibility": "BLOCKED",
      "postingRuleId": null,
      "acceptedPositivePostingRule": false,
      "triggerPolicy": "3101–3105 remain unresolved equity mappings; 3199 remains a temporary opening control, not equity",
      "sourceRefs": [
        "MDG-ARCH-MASTER-001-V3.0.4",
        "WP06-7B-v0.2",
        "WP06-7C-v0.4",
        "WP06-7D-v0.2"
      ],
      "decisionRefs": [
        "OWN-7C-043"
      ],
      "proposalRefs": [],
      "fields": {
        "FEId": {
          "status": "VERIFIED_REFERENCE",
          "value": "FE-38",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EventName": {
          "status": "POLICY_DEFINED",
          "value": "حقوق مالکانه / EquityMovement",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceEvent": {
          "status": "BLOCKED",
          "value": "SOURCE_OWNER_EVENT_CONTRACT_NOT_ACCEPTED",
          "blockers": [
            "TECHNICAL_SOURCE_EVENT_NAME_AND_SCHEMA_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Trigger": {
          "status": "BLOCKED",
          "value": "3101–3105 remain unresolved equity mappings; 3199 remains a temporary opening control, not equity",
          "blockers": [
            "SOURCE_TRIGGER_CONTRACT_AND_AUTHORITATIVE_EVENT_EVIDENCE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Preconditions": {
          "status": "PARTIAL",
          "value": "3101–3105 remain unresolved equity mappings; 3199 remains a temporary opening control, not equity",
          "blockers": [
            "EVENT_SPECIFIC_PRECONDITION_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RecognitionTime": {
          "status": "BLOCKED",
          "value": "Accounting recognition time not specified by an accepted event source",
          "blockers": [
            "NO_EVENT_SPECIFIC_ACCOUNTING_RECOGNITION_TIMESTAMP_DECISION"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceDocument": {
          "status": "PARTIAL",
          "value": "Immutable source document and version required; event-specific source document contract pending",
          "blockers": [
            "SOURCE_MODULE_SCHEMA_AND_VERSION_REFERENCE_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_DEBIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_DEBIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DebitCondition": {
          "status": "BLOCKED",
          "value": "DEBIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_DEBIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditAccountCode": {
          "status": "BLOCKED",
          "value": "NO_ACCEPTED_CREDIT_ACCOUNT_CODE",
          "blockers": [
            "COA_CANONICAL_ATTRIBUTES_AND_EVENT_CREDIT_MAPPING_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CreditCondition": {
          "status": "BLOCKED",
          "value": "CREDIT_LINE_CONDITION_NOT_SPECIFIED",
          "blockers": [
            "NO_ACCEPTED_CREDIT_CONDITION_OR_SOURCE_EVIDENCE"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AmountBasis": {
          "status": "PARTIAL",
          "value": "Integer IRR base unit; document-total AwayFromZero rounding policy; event formula and allocation basis not accepted",
          "blockers": [
            "EVENT_SPECIFIC_AMOUNT_BASIS_AND_SOURCE_CALCULATION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "CostBasis": {
          "status": "BLOCKED",
          "value": "Event-specific cost basis or explicit non-applicability not accepted",
          "blockers": [
            "COST_BASIS_OR_EXPLICIT_NON_APPLICABILITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TaxMode": {
          "status": "PARTIAL",
          "value": "TaxMode=0 forbids all tax lines; positive tax requires approved versioned effective Tax Matrix",
          "blockers": [
            "EVENT_TAX_TREATMENT_AND_EFFECTIVE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SubledgerUpdates": {
          "status": "BLOCKED",
          "value": "Source-owned subledger and GL effects not implemented or technically accepted",
          "blockers": [
            "SOURCE_PROVIDER_AND_ACCOUNTING_CONSUMER_CONTRACT_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Dimensions": {
          "status": "BLOCKED",
          "value": "Event-specific dimensions not canonically accepted; no prefix or title inference",
          "blockers": [
            "COA_DIMENSIONS_AND_SOURCE_DIMENSION_OWNERSHIP_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "InventoryEffect": {
          "status": "BLOCKED",
          "value": "No event-specific Inventory effect contract accepted",
          "blockers": [
            "INVENTORY_EFFECT_AND_GL_ATOMICITY_NOT_TECHNICALLY_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PartyEffect": {
          "status": "PARTIAL",
          "value": "Canonical PartyId reference where party balance or recipient is relevant; event allocation rule open",
          "blockers": [
            "PARTY_SUBLEDGER_EFFECT_AND_DIMENSION_CARDINALITY_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PostingIdentity": {
          "status": "PARTIAL",
          "value": "SourceModule + SourceDocumentId + SourceEventId + PostingPurpose + SourceVersion; optional SourceSnapshotId + AllocationId",
          "blockers": [
            "EVENT_SPECIFIC_IDENTITY_SCOPE_AND_ALLOCATION_GRANULARITY_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "IdempotencyKey": {
          "status": "PARTIAL",
          "value": "Stable scoped request idempotency key distinct from EventId; canonical payload mismatch fails closed",
          "blockers": [
            "CROSS_MODULE_END_TO_END_DEDUPLICATION_AND_CONSUMER_RECEIPT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "ReversalRule": {
          "status": "PARTIAL",
          "value": "Correction/reversal is a new linked immutable event; finalized Journal reversal swaps debit/credit with distinct REVERSAL identity",
          "blockers": [
            "EVENT_SPECIFIC_REVERSAL_SOURCE_AND_PARTIAL_ALLOCATION_RULE_OPEN"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "PeriodRule": {
          "status": "PARTIAL",
          "value": "Journal date must belong to open FiscalPeriod; reopen requires separate authorization",
          "blockers": [
            "EVENT_EFFECTIVE_DATE_AND_CLOSED_PERIOD_REOPEN_WORKFLOW_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AtomicityBoundary": {
          "status": "PARTIAL",
          "value": "Source document/event + source audit + Outbox atomic in owner database; eventual accounting receipt + Journal + audit + subledger effects require one Accounting transaction",
          "blockers": [
            "ACCOUNTING_WRITER_AND_CROSS_MODULE_RECOVERY_CONTRACT_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "RetryBehavior": {
          "status": "PARTIAL",
          "value": "At-least-once delivery; retry reuses EventId and scoped idempotency key; conflicting canonical payload fails closed",
          "blockers": [
            "CONSUMER_REPLAY_AND_CONCURRENCY_PROOF_NOT_EXECUTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "Authorization": {
          "status": "BLOCKED",
          "value": "Server-derived actor and event-specific permission required; actor is not recipient",
          "blockers": [
            "EVENT_ACTION_PERMISSION_AND_SOD_DECISION_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "AuditEvents": {
          "status": "PARTIAL",
          "value": "Source event and actor audit required; Outbox published after owner transaction commit; Accounting posting audit event codes open",
          "blockers": [
            "AUDIT_EVENT_CATALOG_AND_RUNTIME_ADAPTER_NOT_IMPLEMENTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "TestCaseIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-FIN-GATE-039",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "EvidenceRequirements": {
          "status": "PARTIAL",
          "value": "Immutable source document version + owner-accepted source event + recognition evidence + tax snapshot where applicable + COA mapping + GL snapshot + event-specific test evidence",
          "blockers": [
            "EVENT_SPECIFIC_SOURCE_EVIDENCE_MATRIX_NOT_ACCEPTED"
          ],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "SourceRefs": {
          "status": "VERIFIED_REFERENCE",
          "value": "MDG-ARCH-MASTER-001-V3.0.4;WP06-7B-v0.2;WP06-7C-v0.4;WP06-7D-v0.2",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "DesignStatus": {
          "status": "POLICY_DEFINED",
          "value": "DESIGN_COMPLETE_WITH_BLOCKERS",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        },
        "OpenIssueIDs": {
          "status": "VERIFIED_REFERENCE",
          "value": "7B-OPEN-039",
          "blockers": [],
          "sources": [
            "MDG-ARCH-MASTER-001-V3.0.4",
            "WP06-7B-v0.2",
            "WP06-7C-v0.4",
            "WP06-7D-v0.2"
          ],
          "decisions": [
            "OWN-7C-043"
          ]
        }
      },
      "lines": [
        {
          "side": "DEBIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        },
        {
          "side": "CREDIT",
          "status": "BLOCKED",
          "accountCode": null,
          "conditionId": "NOT_SPECIFIED",
          "amountBasis": "NOT_SPECIFIED",
          "candidateAccountCodes": [],
          "blockers": [
            "POSITIVE_POSTING_RULE_COUNT_REMAINS_ZERO",
            "DEBIT_CREDIT_ACCOUNT_MAPPING_NOT_ACCEPTED",
            "LINE_CONDITION_AND_AMOUNT_BASIS_NOT_ACCEPTED"
          ]
        }
      ],
      "accountCandidates": [
        {
          "accountCode": "3101",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3102",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3103",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3104",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3105",
          "disposition": "UNRESOLVED",
          "mappingSide": "UNASSIGNED",
          "rationale": "Equity mapping unresolved",
          "postingEligible": false
        },
        {
          "accountCode": "3199",
          "disposition": "TEMPORARY_CONTROL_ONLY",
          "mappingSide": "UNASSIGNED",
          "rationale": "3199 is temporary opening balance control, not equity",
          "postingEligible": false
        }
      ],
      "notes": "3101–3105 remain unresolved equity mappings; 3199 remains a temporary opening control, not equity"
    }
  ]
}

$matrix$::jsonb;
BEGIN
    IF v_matrix->>'matrixId'<>'MDG-COA-7B-POSTING-MATRIX'
       OR (v_matrix->>'version')::integer<>1
       OR (v_matrix->>'acceptedPositivePostingRules')::integer<>0
       OR v_matrix->>'postingRelease'<>'NOT_GRANTED'
       OR v_matrix->>'runtimePostingEnabled'<>'false'
       OR jsonb_array_length(v_matrix->'events')<>39
       OR cardinality(ARRAY(SELECT jsonb_array_elements_text(v_matrix->'requiredFields')))<>'31'::integer THEN
        RAISE EXCEPTION 'Migration 0047 embedded matrix identity or design-only boundary is invalid.'
            USING ERRCODE='23514';
    END IF;

    INSERT INTO accounting.coa_posting_matrix_event_versions
        (event_code,matrix_version,event_name,event_name_fa,test_id,open_issue_id,scope_classification,
         event_disposition,design_status,posting_eligibility,posting_rule_id,accepted_positive_posting_rule,
         trigger_policy,source_refs,decision_refs,proposal_refs,matrix_sha256,event_payload)
    SELECT
        e->>'eventCode',1,e->>'eventName',e->>'eventNameFa',e->>'testId',e->>'openIssueId',
        e->>'scopeClassification',e->>'eventDisposition',e->>'designStatus','BLOCKED',NULL,false,
        COALESCE(e->>'triggerPolicy',''),
        ARRAY(SELECT jsonb_array_elements_text(e->'sourceRefs')),
        ARRAY(SELECT jsonb_array_elements_text(e->'decisionRefs')),
        ARRAY(SELECT jsonb_array_elements_text(e->'proposalRefs')),
        'c79dc59ec4cee20ab8ad7227570c7b6abf4e831fe7458ca62a62fbe24f5b6064',e
    FROM jsonb_array_elements(v_matrix->'events') e;

    INSERT INTO accounting.coa_posting_matrix_field_dispositions
        (event_code,matrix_version,field_name,disposition_status,disposition_value,blocking_reasons,source_refs,decision_refs)
    SELECT
        e->>'eventCode',1,f.key,f.value->>'status',f.value->>'value',
        COALESCE(ARRAY(SELECT jsonb_array_elements_text(f.value->'blockers')),ARRAY[]::text[]),
        ARRAY(SELECT jsonb_array_elements_text(f.value->'sources')),
        ARRAY(SELECT jsonb_array_elements_text(f.value->'decisions'))
    FROM jsonb_array_elements(v_matrix->'events') e
    CROSS JOIN LATERAL jsonb_each(e->'fields') f;

    INSERT INTO accounting.coa_posting_matrix_line_dispositions
        (event_code,matrix_version,line_side,line_status,account_code,condition_id,amount_basis,candidate_account_codes,blocking_reasons)
    SELECT
        e->>'eventCode',1,l->>'side','BLOCKED',NULL,l->>'conditionId',l->>'amountBasis',
        ARRAY[]::varchar(6)[],
        ARRAY(SELECT jsonb_array_elements_text(l->'blockers'))
    FROM jsonb_array_elements(v_matrix->'events') e
    CROSS JOIN LATERAL jsonb_array_elements(e->'lines') l;

    INSERT INTO accounting.coa_posting_matrix_account_candidates
        (event_code,matrix_version,account_code,candidate_disposition,mapping_side,rationale,posting_eligible)
    SELECT
        e->>'eventCode',1,c->>'accountCode',c->>'disposition','UNASSIGNED',c->>'rationale',false
    FROM jsonb_array_elements(v_matrix->'events') e
    CROSS JOIN LATERAL jsonb_array_elements(e->'accountCandidates') c;

    INSERT INTO accounting.coa_posting_matrix_event_evidence
        (event_code,matrix_version,evidence_ref,evidence_version,evidence_role)
    SELECT
        e.event_code,1,refs.reference,1,
        CASE
            WHEN refs.reference IN ('OWN-7C-043','OWN-FE-01-02-001','OWN-INV-018-v1.1') THEN 'OWNER_DECISION'
            WHEN refs.reference IN ('SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2',
                                    'REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2',
                                    'INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4') THEN 'SOURCE_PROPOSAL'
            WHEN refs.reference='WP06-7D-v0.2' THEN 'TEST_REGISTRY'
            WHEN refs.reference LIKE 'WP06-%' THEN 'WORKPAPER'
            ELSE 'ARCHITECTURE'
        END
    FROM accounting.coa_posting_matrix_event_versions e
    CROSS JOIN LATERAL (
        SELECT jsonb_array_elements_text(e.event_payload->'sourceRefs') AS reference
        UNION
        SELECT jsonb_array_elements_text(e.event_payload->'decisionRefs') AS reference
        UNION
        SELECT jsonb_array_elements_text(e.event_payload->'proposalRefs') AS reference
    ) refs;
END;
$seed$;

CREATE VIEW accounting.coa_current_posting_matrix_design AS
SELECT DISTINCT ON (event_code) *
  FROM accounting.coa_posting_matrix_event_versions
 ORDER BY event_code,matrix_version DESC;

CREATE VIEW accounting.coa_posting_matrix_readiness AS
SELECT
    count(*)::integer AS event_count,
    count(*) FILTER (WHERE posting_eligibility='BLOCKED')::integer AS posting_blocked_count,
    count(*) FILTER (WHERE accepted_positive_posting_rule IS TRUE)::integer AS positive_posting_rule_count,
    count(*) FILTER (WHERE scope_classification='R2')::integer AS r2_deferred_event_count,
    (SELECT count(*)::integer FROM accounting.coa_posting_matrix_field_dispositions) AS field_disposition_count,
    (SELECT count(*)::integer FROM accounting.coa_posting_matrix_line_dispositions) AS debit_credit_line_count,
    (SELECT count(*)::integer FROM accounting.coa_posting_matrix_event_evidence) AS linked_evidence_count
FROM accounting.coa_current_posting_matrix_design;

DO $verify$
DECLARE
    v_events integer;
    v_fields integer;
    v_lines integer;
    v_candidates integer;
    v_evidence integer;
    v_invalid integer;
BEGIN
    SELECT count(*) INTO v_events FROM accounting.coa_current_posting_matrix_design;
    SELECT count(*) INTO v_fields FROM accounting.coa_posting_matrix_field_dispositions;
    SELECT count(*) INTO v_lines FROM accounting.coa_posting_matrix_line_dispositions;
    SELECT count(*) INTO v_candidates FROM accounting.coa_posting_matrix_account_candidates;
    SELECT count(*) INTO v_evidence FROM accounting.coa_posting_matrix_event_evidence;

    SELECT count(*) INTO v_invalid
      FROM accounting.coa_current_posting_matrix_design e
     WHERE e.posting_eligibility<>'BLOCKED'
        OR e.posting_rule_id IS NOT NULL
        OR e.accepted_positive_posting_rule IS TRUE
        OR (e.scope_classification='R2' AND e.event_disposition<>'SCOPE_BLOCKED_R1')
        OR (e.scope_classification='R1' AND e.event_disposition<>'POSTING_BLOCKED')
        OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_posting_matrix_line_dispositions l
             WHERE l.event_code=e.event_code AND l.matrix_version=e.matrix_version
               AND l.line_side='DEBIT' AND l.line_status='BLOCKED' AND l.account_code IS NULL
               AND cardinality(l.candidate_account_codes)=0
        )
        OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_posting_matrix_line_dispositions l
             WHERE l.event_code=e.event_code AND l.matrix_version=e.matrix_version
               AND l.line_side='CREDIT' AND l.line_status='BLOCKED' AND l.account_code IS NULL
               AND cardinality(l.candidate_account_codes)=0
        )
        OR (SELECT count(*) FROM accounting.coa_posting_matrix_field_dispositions f
             WHERE f.event_code=e.event_code AND f.matrix_version=e.matrix_version)<>31;

    IF v_events<>39 OR v_fields<>1209 OR v_lines<>78 OR v_candidates<>133 OR v_evidence=0 OR v_invalid<>0 THEN
        RAISE EXCEPTION 'COA 0047 Posting Matrix seed invalid: events %, fields %, lines %, candidates %, evidence %, invalid %.',
            v_events,v_fields,v_lines,v_candidates,v_evidence,v_invalid
            USING ERRCODE='23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_posting_matrix_design m
          JOIN accounting.coa_financial_events f ON f.event_code=m.event_code
         WHERE f.test_id IS DISTINCT FROM m.test_id
            OR f.disposition IS DISTINCT FROM m.event_disposition
    ) THEN
        RAISE EXCEPTION 'COA 0047 event IDs, test-case IDs or R1/R2 dispositions differ from immutable COA Stage 1 source registrations.'
            USING ERRCODE='23514';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_posting_matrix_design WHERE scope_classification='R2')<>6
       OR (SELECT count(*) FROM accounting.coa_current_posting_matrix_design WHERE accepted_positive_posting_rule IS TRUE)<>0
       OR EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE mapping_side<>'UNASSIGNED' OR posting_eligible IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE account_code IN ('110809','2115'))
       OR EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_line_dispositions WHERE account_code IS NOT NULL OR cardinality(candidate_account_codes)<>0)
       OR EXISTS (SELECT 1 FROM accounting.coa_current_posting_matrix_design WHERE event_code='FE-12' AND event_payload->'accountCandidates' @> '[{"accountCode":"2107","disposition":"CANDIDATE_ONLY"}]'::jsonb)
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-12' AND account_code='2107' AND candidate_disposition='FORBIDDEN_FOR_ROLE')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-33' AND account_code='2107')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-33' AND account_code='110703')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-07' AND account_code='110801' AND candidate_disposition='CONTROL_ONLY')
       OR (SELECT count(*) FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-07' AND account_code BETWEEN '110802' AND '110806' AND candidate_disposition='CLASSIFICATION_ONLY')<>5
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-34' AND account_code='3199' AND candidate_disposition='TEMPORARY_CONTROL_ONLY')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_posting_matrix_account_candidates WHERE event_code='FE-38' AND account_code='3199' AND candidate_disposition='TEMPORARY_CONTROL_ONLY') THEN
        RAISE EXCEPTION 'COA 0047 R1/R2, 2107/110703, sole Inventory control, prohibited identifiers or suspense/equity constraints are invalid.'
            USING ERRCODE='23514';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_posting_matrix_event_evidence x
        JOIN accounting.coa_decision_evidence d
          ON d.decision_ref=x.evidence_ref AND d.decision_version=x.evidence_version
        WHERE x.evidence_role='SOURCE_PROPOSAL' AND d.evidence_status<>'PROPOSAL_ONLY'
    ) THEN
        RAISE EXCEPTION 'Technical source proposals must remain explicitly PROPOSAL_ONLY.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;
