-- Migration 0037: Accounting COA Stage 1 v3. Reservation PR #269 is merged.
-- Accounting owns the data; WG-0 owns migration custody. 78 identifiers = 77 accounts + prohibited 110809.
-- Registry/evidence only: no Journal, Posting Rules, Tax Matrix, opening balances, runtime grants or Posting Release.

CREATE TABLE accounting.coa_decision_evidence (
 decision_ref text NOT NULL, decision_version smallint NOT NULL CHECK (decision_version>0),
 evidence_status text NOT NULL CHECK (evidence_status IN ('OWNER_DECISION_RECORDED','SOURCE_REFERENCE','PROPOSAL_ONLY')),
 source_ref text NOT NULL CHECK (btrim(source_ref)<>''), source_sha256 char(64), source_blob_sha char(40),
 evidence_locator text NOT NULL CHECK (btrim(evidence_locator)<>''), recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(decision_ref,decision_version),
 CHECK (source_sha256 IS NULL OR source_sha256 ~ '^[0-9a-f]{64}$'),
 CHECK (source_blob_sha IS NULL OR source_blob_sha ~ '^[0-9a-f]{40}$'), CHECK(isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_account_registry (
 account_code varchar(6) PRIMARY KEY CHECK(account_code ~ '^[1-9][0-9]{3,5}$'), account_id uuid UNIQUE,
 record_kind text NOT NULL CHECK(record_kind IN ('ACCOUNT','PROHIBITED_IDENTIFIER')),
 registry_ordinal smallint NOT NULL UNIQUE CHECK(registry_ordinal BETWEEN 1 AND 78),
 owner_disposition text NOT NULL CHECK(owner_disposition IN ('UNRESOLVED','INACTIVE','BLOCKED','DESIGN_ONLY','CONTROL_ONLY','SUBLEDGER_CLASSIFICATION','PROHIBITED')),
 release_scope text NOT NULL CHECK(release_scope IN ('UNASSIGNED','R1','R2')),
 source_ref text NOT NULL, source_version smallint NOT NULL, source_locator text NOT NULL,
 registered_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(source_ref,source_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
 CHECK((record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809' AND owner_disposition<>'PROHIBITED') OR
       (record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL AND account_code='110809' AND owner_disposition='PROHIBITED')),
 CHECK(isfinite(registered_at_utc))
);

CREATE TABLE accounting.coa_account_definitions (
 account_code varchar(6) NOT NULL REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
 definition_version integer NOT NULL CHECK(definition_version>0), canonical_title_fa text, canonical_title_en text,
 parent_account_code varchar(6) REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
 canonical_level smallint CHECK(canonical_level BETWEEN 1 AND 3), account_class text, nature text,
 normal_balance text CHECK(normal_balance IN ('DEBIT','CREDIT','EITHER')), postable boolean, direct_posting_allowed boolean,
 subledger_contract text, tax_mode_constraint text, effective_from date, effective_to date,
 canonical_status text NOT NULL CHECK(canonical_status IN ('UNRESOLVED','INACTIVE','BLOCKED','DESIGN_ONLY','CONTROL_ONLY','SUBLEDGER_CLASSIFICATION')),
 release_scope text NOT NULL CHECK(release_scope IN ('UNASSIGNED','R1','R2')),
 posting_eligibility text NOT NULL DEFAULT 'BLOCKED' CHECK(posting_eligibility='BLOCKED'),
 definition_reason text NOT NULL, created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(account_code,definition_version), CHECK(parent_account_code IS NULL OR parent_account_code<>account_code),
 CHECK(effective_to IS NULL OR (effective_from IS NOT NULL AND effective_to>=effective_from)),
 CHECK(postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE),
 CHECK(canonical_status<>'UNRESOLVED' OR (canonical_title_fa IS NULL AND nature IS NULL AND normal_balance IS NULL)),
 CHECK(isfinite(created_at_utc))
);
CREATE INDEX ix_coa_def_parent ON accounting.coa_account_definitions(parent_account_code) WHERE parent_account_code IS NOT NULL;
CREATE INDEX ix_coa_def_status_scope ON accounting.coa_account_definitions(canonical_status,release_scope);

CREATE TABLE accounting.coa_account_definition_sources (
 account_code varchar(6) NOT NULL, definition_version integer NOT NULL,
 attribute_name text NOT NULL CHECK(btrim(attribute_name)<>''),
 source_kind text NOT NULL CHECK(source_kind IN ('SOURCE_REGISTER','OWNER_DECISION','CONTROLLED_WORKPAPER','PROPOSAL')),
 evidence_status text NOT NULL CHECK(evidence_status IN ('SOURCE_SNAPSHOT','VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE','UNRESOLVED','PROPOSAL_ONLY')),
 source_ref text NOT NULL, source_version smallint NOT NULL, source_locator text NOT NULL,
 source_value jsonb, decision_ref text, decision_version smallint, recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(account_code,definition_version,attribute_name,source_ref),
 FOREIGN KEY(account_code,definition_version) REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
 FOREIGN KEY(source_ref,source_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
 FOREIGN KEY(decision_ref,decision_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
 CHECK((decision_ref IS NULL)=(decision_version IS NULL)), CHECK(isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_account_decision_links (
 account_code varchar(6) NOT NULL REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
 decision_ref text NOT NULL, decision_version smallint NOT NULL, link_basis text NOT NULL CHECK(btrim(link_basis)<>''),
 linked_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(account_code,decision_ref,decision_version),
 FOREIGN KEY(decision_ref,decision_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version), CHECK(isfinite(linked_at_utc))
);

CREATE TABLE accounting.coa_account_definition_history (
 account_code varchar(6) NOT NULL, definition_version integer NOT NULL, definition_snapshot jsonb NOT NULL,
 recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(account_code,definition_version),
 FOREIGN KEY(account_code,definition_version) REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
 CHECK(jsonb_typeof(definition_snapshot)='object'), CHECK(isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_financial_events (
 event_code varchar(6) PRIMARY KEY CHECK(event_code ~ '^FE-(0[1-9]|[1-9]|[12][0-9]|3[0-8]|10b)$'),
 disposition text NOT NULL CHECK(disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')),
 test_id text NOT NULL UNIQUE, source_ref text NOT NULL, source_version smallint NOT NULL, source_locator text NOT NULL,
 registered_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(source_ref,source_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version), CHECK(isfinite(registered_at_utc))
);
CREATE TABLE accounting.coa_event_account_dispositions (
 account_code varchar(6) NOT NULL REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
 event_code varchar(6) NOT NULL REFERENCES accounting.coa_financial_events(event_code) ON DELETE RESTRICT,
 disposition text NOT NULL CHECK(disposition IN ('CANDIDATE_ONLY','FORBIDDEN','FORBIDDEN_FOR_GENERIC_LANDED_COST','FORBIDDEN_FOR_REFUND_PAYABLE','DESIGN_ONLY','UNRESOLVED','SCOPE_BLOCKED')),
 rationale text NOT NULL CHECK(btrim(rationale)<>''), source_ref text NOT NULL, source_version smallint NOT NULL, source_locator text NOT NULL,
 recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(account_code,event_code,disposition),
 FOREIGN KEY(source_ref,source_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version), CHECK(isfinite(recorded_at_utc))
);
