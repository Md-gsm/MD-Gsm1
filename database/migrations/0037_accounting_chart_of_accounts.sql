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

CREATE FUNCTION accounting.coa_reject_mutation() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN RAISE EXCEPTION 'COA Stage 1 v3 evidence and definitions are append-only; corrections require a new version.' USING ERRCODE='55000'; END; $$;
CREATE FUNCTION accounting.coa_record_definition_history() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN INSERT INTO accounting.coa_account_definition_history(account_code,definition_version,definition_snapshot) VALUES(NEW.account_code,NEW.definition_version,to_jsonb(NEW)); RETURN NULL; END; $$;
CREATE FUNCTION accounting.coa_guard_history_insert() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE existing_snapshot jsonb; definition_snapshot jsonb;
BEGIN
 SELECT h.definition_snapshot INTO existing_snapshot FROM accounting.coa_account_definition_history h
  WHERE h.account_code=NEW.account_code AND h.definition_version=NEW.definition_version;
 IF FOUND THEN
  IF existing_snapshot IS DISTINCT FROM NEW.definition_snapshot THEN RAISE EXCEPTION 'COA history snapshot conflicts with the immutable existing version.' USING ERRCODE='55000'; END IF;
  RETURN NULL;
 END IF;
 SELECT to_jsonb(d) INTO definition_snapshot FROM accounting.coa_account_definitions d
  WHERE d.account_code=NEW.account_code AND d.definition_version=NEW.definition_version;
 IF FOUND AND definition_snapshot IS DISTINCT FROM NEW.definition_snapshot THEN RAISE EXCEPTION 'COA history snapshot must match its source definition.' USING ERRCODE='55000'; END IF;
 RETURN NEW;
END; $$;
CREATE FUNCTION accounting.coa_guard_definition_insert() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE previous_version integer; registry_kind text;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);
 SELECT record_kind INTO registry_kind FROM accounting.coa_account_registry WHERE account_code=NEW.account_code FOR KEY SHARE;
 IF registry_kind IS DISTINCT FROM 'ACCOUNT' THEN RAISE EXCEPTION 'Only ACCOUNT identifiers can receive definitions.' USING ERRCODE='23514'; END IF;
 SELECT max(definition_version) INTO previous_version FROM accounting.coa_account_definitions WHERE account_code=NEW.account_code;
 IF previous_version IS NULL AND NEW.definition_version<>1 THEN RAISE EXCEPTION 'First COA definition version must be 1.' USING ERRCODE='23514';
 ELSIF previous_version IS NOT NULL AND NEW.definition_version<>previous_version+1 THEN RAISE EXCEPTION 'COA definition version must advance exactly once; expected %, received %.',previous_version+1,NEW.definition_version USING ERRCODE='23514'; END IF;
 IF NEW.parent_account_code IS NOT NULL THEN
  IF NOT EXISTS(SELECT 1 FROM accounting.coa_account_registry WHERE account_code=NEW.parent_account_code AND record_kind='ACCOUNT') THEN RAISE EXCEPTION 'Parent must be a usable ACCOUNT identifier.' USING ERRCODE='23514'; END IF;
  IF NOT EXISTS(SELECT 1 FROM accounting.coa_account_definitions WHERE account_code=NEW.parent_account_code) THEN RAISE EXCEPTION 'Parent must have a definition before it can be referenced.' USING ERRCODE='23514'; END IF;
  IF EXISTS(WITH RECURSIVE a(code,parent,path) AS (
    SELECT d.account_code,d.parent_account_code,ARRAY[d.account_code]::varchar[] FROM (SELECT x.account_code,x.parent_account_code FROM accounting.coa_account_definitions x WHERE x.account_code=NEW.parent_account_code ORDER BY x.definition_version DESC LIMIT 1) d
    UNION ALL SELECT p.account_code,p.parent_account_code,a.path||p.account_code FROM a JOIN LATERAL(SELECT x.account_code,x.parent_account_code FROM accounting.coa_account_definitions x WHERE x.account_code=a.parent ORDER BY x.definition_version DESC LIMIT 1) p ON true WHERE a.parent IS NOT NULL
  ) SELECT 1 FROM a WHERE code=NEW.account_code) THEN RAISE EXCEPTION 'COA parent relationship creates a cycle.' USING ERRCODE='23514'; END IF;
 END IF;
 IF NEW.posting_eligibility<>'BLOCKED' OR NEW.postable IS TRUE OR NEW.direct_posting_allowed IS TRUE THEN RAISE EXCEPTION 'Migration 0037 cannot activate posting.' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END; $$;

CREATE VIEW accounting.coa_current_account_definitions AS SELECT DISTINCT ON(account_code) * FROM accounting.coa_account_definitions ORDER BY account_code,definition_version DESC;
CREATE TRIGGER tr_coa_definition_insert_guard BEFORE INSERT ON accounting.coa_account_definitions FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_definition_insert();
CREATE TRIGGER tr_coa_definition_history AFTER INSERT ON accounting.coa_account_definitions FOR EACH ROW EXECUTE FUNCTION accounting.coa_record_definition_history();
CREATE TRIGGER tr_coa_history_insert_guard BEFORE INSERT ON accounting.coa_account_definition_history FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_history_insert();
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['coa_decision_evidence','coa_account_registry','coa_account_definitions','coa_account_definition_sources','coa_account_decision_links','coa_account_definition_history','coa_financial_events','coa_event_account_dispositions'] LOOP
  EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_reject_mutation()','tr_'||t||'_immutable',t);
  EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_reject_mutation()','tr_'||t||'_no_truncate',t);
 END LOOP;
END $$;

INSERT INTO accounting.coa_decision_evidence(decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator) VALUES
 ('OWN-7C-043',1,'OWNER_DECISION_RECORDED','docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.4.md',NULL,'a1669c342a1ac45bbfac88f0ca05e56e6499622e','§1, §5, §7'),
 ('OWN-7C-004-R1',1,'OWNER_DECISION_RECORDED','docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.4.md',NULL,'a1669c342a1ac45bbfac88f0ca05e56e6499622e','§5.1'),
 ('COA-STAGE1-OWNER-DECISIONS-001',1,'PROPOSAL_ONLY','docs/modules/accounting/MDG-ACC-COA-STAGE1-OWNER-DECISIONS-001_v0.1.md','7f90703e9d7738749f0483ceee07de05c696a0bedd257a89b9491064ba43b305',NULL,'whole proposal; no canonical attributes accepted'),
 ('COA-76-SOURCE-REGISTER',1,'SOURCE_REFERENCE','docs/modules/accounting/sources/MDG-WP06-COA-76-ROW-SOURCE-REGISTER_v0.2-derived.csv.gz','daf1a9c997506e223e863f232eab9c95512ac4b3ee894e97b7cf0cb24182f684',NULL,'rows 1-76; SHA applies to uncompressed source bytes'),
 ('WP06-7C-v0.4',1,'SOURCE_REFERENCE','docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.4.md',NULL,'a1669c342a1ac45bbfac88f0ca05e56e6499622e','§2, §4, §5'),
 ('WP06-7B-v0.2',1,'SOURCE_REFERENCE','docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md',NULL,'1704b4c662ca2b16ba958b3ff5445f9c0103cb28','§3-§4');

INSERT INTO accounting.coa_account_registry(account_code,account_id,record_kind,registry_ordinal,owner_disposition,release_scope,source_ref,source_version,source_locator) VALUES
    ('1101', '0f4545be-d9f1-5541-9104-ba8cde58eefc', 'ACCOUNT', '1', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 1'),
    ('1102', '71160eb2-79ef-5d13-b58f-584b18ba88bc', 'ACCOUNT', '2', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 2'),
    ('1103', '74fffb6e-dc41-511b-b251-f9816ea144d3', 'ACCOUNT', '3', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 3'),
    ('110302', '95b9a8a2-d5d5-5526-929c-aa00107d563f', 'ACCOUNT', '4', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 4'),
    ('110401', '0b52c80e-ee61-5ea8-9641-8835897b69e1', 'ACCOUNT', '5', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 5'),
    ('110402', '85582b9b-0d28-54aa-a51e-1931043ff096', 'ACCOUNT', '6', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 6'),
    ('110403', '01f6da39-980b-5259-8783-5937ed0f5cd4', 'ACCOUNT', '7', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 7'),
    ('110404', 'acf87ca7-264e-53cf-a5e0-1792cee1b849', 'ACCOUNT', '8', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 8'),
    ('1105', '6029dc9f-92ff-5bef-ac3e-d29ea5dbb081', 'ACCOUNT', '9', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 9'),
    ('110601', '53b3b342-b60f-5e6f-9b82-22ead6d97861', 'ACCOUNT', '10', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 10'),
    ('110602', '31cab5f1-4771-568f-93b3-dcc3bcf4dfc0', 'ACCOUNT', '11', 'INACTIVE', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 11'),
    ('110701', '5d476769-1a67-590a-a1fc-7dc27a086f03', 'ACCOUNT', '12', 'BLOCKED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 12'),
    ('110702', '2ba08f7e-0a3c-53f0-b9b9-cb89999886f4', 'ACCOUNT', '13', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 13'),
    ('110703', 'c0e79cfb-c485-5706-9b30-8f037d977bb9', 'ACCOUNT', '14', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 14'),
    ('110801', '952d32f8-03b1-5a85-adf7-29de19d73a2b', 'ACCOUNT', '15', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 15'),
    ('110802', '40e58967-d284-584f-ba0a-126852548985', 'ACCOUNT', '16', 'SUBLEDGER_CLASSIFICATION', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 16'),
    ('110803', '1f6a9eee-d32d-5efb-8b47-df3a09fb6e5b', 'ACCOUNT', '17', 'SUBLEDGER_CLASSIFICATION', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 17'),
    ('110804', '9e37ba6b-e46a-5a09-a3f4-39ef0eff20a4', 'ACCOUNT', '18', 'SUBLEDGER_CLASSIFICATION', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 18'),
    ('110805', '6c500cda-7ae3-5fcc-83bb-8de757019515', 'ACCOUNT', '19', 'SUBLEDGER_CLASSIFICATION', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 19'),
    ('110806', '9cdacf30-afdb-5e8e-979d-eed156ef0609', 'ACCOUNT', '20', 'SUBLEDGER_CLASSIFICATION', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 20'),
    ('110807', 'afbd4b50-cf69-56b7-8683-821c222b74f4', 'ACCOUNT', '21', 'INACTIVE', 'R1', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 21'),
    ('110808', '0d449257-59b8-58ff-ac0d-3aafb3521061', 'ACCOUNT', '22', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 22'),
    ('1109', '1c36b0a6-eb71-5f22-b010-c10c7a6d8c1f', 'ACCOUNT', '23', 'BLOCKED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 23'),
    ('1110', 'c7d76df0-15ef-5148-8510-63c18e473907', 'ACCOUNT', '24', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 24'),
    ('1201', '92c184ed-2899-50c4-b9d8-d406f9bfb0ea', 'ACCOUNT', '25', 'DESIGN_ONLY', 'R2', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 25'),
    ('1202', '6d39c00c-1a8a-585b-9480-a496302e45b8', 'ACCOUNT', '26', 'DESIGN_ONLY', 'R2', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 26'),
    ('2101', '7c4434dd-6e73-513d-92cc-b14993db7126', 'ACCOUNT', '27', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 27'),
    ('2102', 'ff139b5f-f703-558f-9958-e9adb3eab4d3', 'ACCOUNT', '28', 'INACTIVE', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 28'),
    ('2103', 'dac75cf8-2b2e-5027-a473-f65140a67fab', 'ACCOUNT', '29', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 29'),
    ('2104', '85964330-6674-5691-b2f4-2327d242c42d', 'ACCOUNT', '30', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 30'),
    ('2105', '9b7632c4-3fca-5e31-b9d1-06210102e7aa', 'ACCOUNT', '31', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 31'),
    ('2106', '7533ecd8-c6b8-5444-914b-2a70164f049f', 'ACCOUNT', '32', 'INACTIVE', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 32'),
    ('2107', '63b683a3-89db-5735-bc62-4c7d85e5442e', 'ACCOUNT', '33', 'BLOCKED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 33'),
    ('2108', 'a12a7573-1d87-559c-8a4c-301000cdc04b', 'ACCOUNT', '34', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 34'),
    ('2109', 'b53674a8-f869-525d-a83c-84bc0eacaf68', 'ACCOUNT', '35', 'BLOCKED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 35'),
    ('2110', '0a140118-e6f9-5fa0-826b-ab0e4d2b8c4f', 'ACCOUNT', '36', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 36'),
    ('2111', '5643b1ac-1987-5175-bd6b-472ce220d65d', 'ACCOUNT', '37', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 37'),
    ('2112', '51d989b0-3b50-5f2c-af2f-53f07aa1104c', 'ACCOUNT', '38', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 38'),
    ('2113', '12840563-60c2-5c0e-9e62-8214d7e732a1', 'ACCOUNT', '39', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 39'),
    ('3101', 'e7786b99-5235-50cf-b9cf-8040e9c71dec', 'ACCOUNT', '40', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 40'),
    ('3102', '0a66f622-1237-516f-9099-03a7d3a0516e', 'ACCOUNT', '41', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 41'),
    ('3103', '808a55c2-6312-51fb-af8e-a3e036316b67', 'ACCOUNT', '42', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 42'),
    ('3104', '7c31fc12-83e9-543c-b6ad-e62558e7480e', 'ACCOUNT', '43', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 43'),
    ('3105', 'da6f4861-154a-5fec-9348-2a71c4730956', 'ACCOUNT', '44', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 44'),
    ('3199', 'ae830602-076d-566f-872b-06abf0c46ce7', 'ACCOUNT', '45', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 45'),
    ('4101', '943594c9-be3a-5b80-aa4b-d80831e48e61', 'ACCOUNT', '46', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 46'),
    ('4102', '56872754-2c02-579b-baaa-49293b7d4848', 'ACCOUNT', '47', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 47'),
    ('4103', '4af39a00-63b8-5af3-af38-bd1dd4023f1a', 'ACCOUNT', '48', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 48'),
    ('4104', '7d07b1b4-b6c2-5c83-bb88-d15490eefdb5', 'ACCOUNT', '49', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 49'),
    ('4105', '1c2b5d63-c898-5df6-a9af-08ea73a7183c', 'ACCOUNT', '50', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 50'),
    ('4106', 'c780b8a0-49bc-5434-b7c2-40c92ad1827c', 'ACCOUNT', '51', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 51'),
    ('4107', '7f83c9e5-0c1b-548f-92f0-280aa48aecd3', 'ACCOUNT', '52', 'DESIGN_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 52'),
    ('4201', 'bbcd986e-6b7f-53b5-8f2e-b57c42762b6d', 'ACCOUNT', '53', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 53'),
    ('4202', '2b54ea2f-fdb1-59b0-b37d-49bcde97f7a5', 'ACCOUNT', '54', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 54'),
    ('4203', '715808bc-0cd5-5acc-983b-ce39c63ff9e1', 'ACCOUNT', '55', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 55'),
    ('5101', 'a4464a36-a55f-5602-bc9d-af31a9c28cd9', 'ACCOUNT', '56', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 56'),
    ('5102', '2983eea2-2fe0-549f-bb87-6c466489408e', 'ACCOUNT', '57', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 57'),
    ('5103', 'baf9212c-2b66-5047-a3ec-2245bbb9e2a3', 'ACCOUNT', '58', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 58'),
    ('5104', '1ed98abc-83eb-5c9c-bb20-39e4c0c3724f', 'ACCOUNT', '59', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 59'),
    ('5105', 'd256af53-6480-5b74-a791-86d3743e77d4', 'ACCOUNT', '60', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 60'),
    ('6101', '83d4f8be-8fd0-5946-99fb-cc607085e0f8', 'ACCOUNT', '61', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 61'),
    ('6102', 'dcc62211-5821-5e18-a39f-a4feec5b4338', 'ACCOUNT', '62', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 62'),
    ('6103', '531895df-2971-51c6-97d8-3da3c45c8ec7', 'ACCOUNT', '63', 'DESIGN_ONLY', 'R2', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 63'),
    ('6104', '76d8bed9-8553-5527-9328-b8c7864d348b', 'ACCOUNT', '64', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 64'),
    ('6105', '63d45d34-a330-5922-9e7c-f78ac0d3e624', 'ACCOUNT', '65', 'DESIGN_ONLY', 'R2', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 65'),
    ('6106', '41e52320-cbec-5412-8e55-a5346bfeff71', 'ACCOUNT', '66', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 66'),
    ('6107', 'b0eef478-4a96-596d-b261-f80e1bb91c23', 'ACCOUNT', '67', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 67'),
    ('6108', 'ff14f71f-6955-549a-ac94-3423300a9e67', 'ACCOUNT', '68', 'CONTROL_ONLY', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 68'),
    ('610801', '8d183758-1651-59b6-b2ca-1553f3b3f410', 'ACCOUNT', '69', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 69'),
    ('6201', 'e7c761a4-46f9-5f9f-b7c7-18b83261bb41', 'ACCOUNT', '70', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 70'),
    ('6202', 'bb52662d-a452-5185-b35d-e53aec991f34', 'ACCOUNT', '71', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 71'),
    ('620201', 'fd2c916f-6fe0-5742-8fee-e59307136609', 'ACCOUNT', '72', 'INACTIVE', 'R1', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 72'),
    ('6203', '27699815-c53c-5b5f-bb5c-12b478f0e08d', 'ACCOUNT', '73', 'UNRESOLVED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 73'),
    ('6204', '126ab77c-75e0-587b-8edb-3ba2bc74bfba', 'ACCOUNT', '74', 'INACTIVE', 'R1', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 74'),
    ('6205', '651cc1c6-60eb-5d3e-8da0-e01f64d1ce07', 'ACCOUNT', '75', 'INACTIVE', 'R1', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 75'),
    ('110809', NULL, 'PROHIBITED_IDENTIFIER', '76', 'PROHIBITED', 'UNASSIGNED', 'COA-76-SOURCE-REGISTER', '1', 'CSV row 76'),
    ('2114', 'f48549ec-36f0-517d-a618-75b345920270', 'ACCOUNT', '77', 'DESIGN_ONLY', 'UNASSIGNED', 'WP06-7C-v0.4', '1', '§2, §5.2'),
    ('5106', '674a427c-2481-5771-99c2-d5d6577b8d22', 'ACCOUNT', '78', 'DESIGN_ONLY', 'UNASSIGNED', 'WP06-7C-v0.4', '1', '§2, §5.2');

INSERT INTO accounting.coa_account_definitions(account_code,definition_version,parent_account_code,canonical_status,release_scope,posting_eligibility,definition_reason)
SELECT r.account_code,1,CASE r.account_code WHEN '110302' THEN '1103' WHEN '610801' THEN '6108' WHEN '620201' THEN '6202' END,
 CASE r.owner_disposition WHEN 'INACTIVE' THEN 'INACTIVE' WHEN 'BLOCKED' THEN 'BLOCKED' WHEN 'DESIGN_ONLY' THEN 'DESIGN_ONLY' WHEN 'CONTROL_ONLY' THEN 'CONTROL_ONLY' WHEN 'SUBLEDGER_CLASSIFICATION' THEN 'SUBLEDGER_CLASSIFICATION' ELSE 'UNRESOLVED' END,
 r.release_scope,'BLOCKED','Stage 1 v3; unresolved canonical attributes remain NULL; see source lineage.'
FROM accounting.coa_account_registry r WHERE r.record_kind='ACCOUNT' ORDER BY r.account_code;

INSERT INTO accounting.coa_account_definition_sources(account_code,definition_version,attribute_name,source_kind,evidence_status,source_ref,source_version,source_locator)
SELECT r.account_code,1,v.attribute_name,CASE r.source_ref WHEN 'COA-76-SOURCE-REGISTER' THEN 'SOURCE_REGISTER' ELSE 'CONTROLLED_WORKPAPER' END,'SOURCE_SNAPSHOT',r.source_ref,r.source_version,r.source_locator
FROM accounting.coa_account_registry r CROSS JOIN LATERAL(VALUES('source_snapshot'),('owner_disposition'),('release_scope')) v(attribute_name)
WHERE r.record_kind='ACCOUNT';
INSERT INTO accounting.coa_account_definition_sources(account_code,definition_version,attribute_name,source_kind,evidence_status,source_ref,source_version,source_locator,source_value)
VALUES ('110302',1,'parent_account_code','CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','WP06-7C-v0.4',1,'§4',to_jsonb('1103'::text)),
       ('610801',1,'parent_account_code','CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','WP06-7C-v0.4',1,'§4',to_jsonb('6108'::text)),
       ('620201',1,'parent_account_code','CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','WP06-7C-v0.4',1,'§4',to_jsonb('6202'::text));

INSERT INTO accounting.coa_account_decision_links(account_code,decision_ref,decision_version,link_basis) VALUES
    ('110401', 'OWN-7C-004-R1', 1, 'Cheque lifecycle role from 7C §5.1; canonical attribute crosswalk remains open.'),
    ('110402', 'OWN-7C-004-R1', 1, 'Cheque lifecycle role from 7C §5.1; canonical attribute crosswalk remains open.'),
    ('110403', 'OWN-7C-004-R1', 1, 'Cheque lifecycle role from 7C §5.1; canonical attribute crosswalk remains open.'),
    ('110404', 'OWN-7C-004-R1', 1, 'Cheque lifecycle role from 7C §5.1; canonical attribute crosswalk remains open.'),
    ('110602', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110701', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110801', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110802', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110803', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110804', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110805', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110806', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110807', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110808', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('1201', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('1202', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2102', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2104', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2106', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2107', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2112', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2113', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('3199', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('4107', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('6103', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('6105', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('620201', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('6204', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('6205', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('110809', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2114', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('5106', 'OWN-7C-043', 1, 'Owner disposition recorded in 7C v0.4; no posting authorization.'),
    ('2114', 'COA-STAGE1-OWNER-DECISIONS-001', 1, 'Proposal-only; canonical attributes remain unapplied.'),
    ('5106', 'COA-STAGE1-OWNER-DECISIONS-001', 1, 'Proposal-only; canonical attributes remain unapplied.'),
    ('1201', 'WP06-7B-v0.2', 1, 'R2 scope boundary in FE-24/FE-37; not a Posting Release.'),
    ('1202', 'WP06-7B-v0.2', 1, 'R2 scope boundary in FE-24/FE-37; not a Posting Release.'),
    ('6105', 'WP06-7B-v0.2', 1, 'R2 scope boundary in FE-24/FE-37; not a Posting Release.'),
    ('6103', 'WP06-7B-v0.2', 1, 'R2 scope boundary in FE-24/FE-37; not a Posting Release.');
INSERT INTO accounting.coa_financial_events(event_code,disposition,test_id,source_ref,source_version,source_locator) VALUES
    ('FE-01', 'POSTING_BLOCKED', 'MDG-FIN-GATE-001', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-02', 'POSTING_BLOCKED', 'MDG-FIN-GATE-002', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-03', 'POSTING_BLOCKED', 'MDG-FIN-GATE-003', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-04', 'POSTING_BLOCKED', 'MDG-FIN-GATE-004', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-05', 'POSTING_BLOCKED', 'MDG-FIN-GATE-005', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-06', 'POSTING_BLOCKED', 'MDG-FIN-GATE-006', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-07', 'POSTING_BLOCKED', 'MDG-FIN-GATE-007', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-08', 'POSTING_BLOCKED', 'MDG-FIN-GATE-008', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-09', 'POSTING_BLOCKED', 'MDG-FIN-GATE-009', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-10', 'POSTING_BLOCKED', 'MDG-FIN-GATE-010', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-10b', 'POSTING_BLOCKED', 'MDG-FIN-GATE-011', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-11', 'POSTING_BLOCKED', 'MDG-FIN-GATE-012', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-12', 'POSTING_BLOCKED', 'MDG-FIN-GATE-013', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-13', 'POSTING_BLOCKED', 'MDG-FIN-GATE-014', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-14', 'POSTING_BLOCKED', 'MDG-FIN-GATE-015', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-15', 'POSTING_BLOCKED', 'MDG-FIN-GATE-016', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-16', 'POSTING_BLOCKED', 'MDG-FIN-GATE-017', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-17', 'POSTING_BLOCKED', 'MDG-FIN-GATE-018', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-18', 'POSTING_BLOCKED', 'MDG-FIN-GATE-019', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-19', 'POSTING_BLOCKED', 'MDG-FIN-GATE-020', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-20', 'POSTING_BLOCKED', 'MDG-FIN-GATE-021', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-21', 'POSTING_BLOCKED', 'MDG-FIN-GATE-022', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-22', 'POSTING_BLOCKED', 'MDG-FIN-GATE-023', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-23', 'POSTING_BLOCKED', 'MDG-FIN-GATE-024', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-24', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-025', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-25', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-026', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-26', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-027', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-27', 'POSTING_BLOCKED', 'MDG-FIN-GATE-028', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-28', 'POSTING_BLOCKED', 'MDG-FIN-GATE-029', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-29', 'POSTING_BLOCKED', 'MDG-FIN-GATE-030', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-30', 'POSTING_BLOCKED', 'MDG-FIN-GATE-031', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-31', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-032', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-32', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-033', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-33', 'POSTING_BLOCKED', 'MDG-FIN-GATE-034', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-34', 'POSTING_BLOCKED', 'MDG-FIN-GATE-035', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-35', 'POSTING_BLOCKED', 'MDG-FIN-GATE-036', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-36', 'POSTING_BLOCKED', 'MDG-FIN-GATE-037', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-37', 'SCOPE_BLOCKED_R1', 'MDG-FIN-GATE-038', 'WP06-7B-v0.2', 1, '§3'),
    ('FE-38', 'POSTING_BLOCKED', 'MDG-FIN-GATE-039', 'WP06-7B-v0.2', 1, '§3');
INSERT INTO accounting.coa_event_account_dispositions(account_code,event_code,disposition,rationale,source_ref,source_version,source_locator) VALUES
    ('4101', 'FE-01', 'CANDIDATE_ONLY', 'candidate only; FE-01 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('4102', 'FE-02', 'CANDIDATE_ONLY', 'candidate only; FE-02 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('2105', 'FE-04', 'CANDIDATE_ONLY', 'candidate only; FE-04 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('5101', 'FE-08', 'CANDIDATE_ONLY', 'candidate only; FE-08 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('110801', 'FE-08', 'CANDIDATE_ONLY', 'sole GL inventory control candidate; blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('5104', 'FE-23', 'CANDIDATE_ONLY', 'candidate only; FE-23 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('2108', 'FE-23', 'CANDIDATE_ONLY', 'candidate only; FE-23 blocked', 'WP06-7B-v0.2', 1, '§3'),
    ('3199', 'FE-28', 'CANDIDATE_ONLY', 'temporary opening control candidate only', 'WP06-7B-v0.2', 1, '§3'),
    ('110807', 'FE-09', 'FORBIDDEN', 'inactive R1; posting prohibited', 'WP06-7B-v0.2', 1, '§3'),
    ('110807', 'FE-32', 'FORBIDDEN', 'not a WIP substitute', 'WP06-7B-v0.2', 1, '§3'),
    ('6104', 'FE-15', 'FORBIDDEN_FOR_GENERIC_LANDED_COST', 'not a generic landed-cost account', 'WP06-7B-v0.2', 1, '§3'),
    ('2102', 'FE-20', 'FORBIDDEN', 'inactive; not service GRNI', 'WP06-7B-v0.2', 1, '§3'),
    ('2103', 'FE-20', 'FORBIDDEN', 'goods GRNI; not service GRNI', 'WP06-7B-v0.2', 1, '§3'),
    ('2114', 'FE-20', 'DESIGN_ONLY', 'design only; FE-20 rule open', 'WP06-7B-v0.2', 1, '§3'),
    ('2107', 'FE-12', 'FORBIDDEN_FOR_REFUND_PAYABLE', 'unallocated receipt, not refund payable', 'WP06-7B-v0.2', 1, '§3'),
    ('4201', 'FE-13', 'UNRESOLVED', 'account mapping and ReasonCode unresolved', 'WP06-7B-v0.2', 1, '§3'),
    ('4202', 'FE-13', 'UNRESOLVED', 'account mapping and ReasonCode unresolved', 'WP06-7B-v0.2', 1, '§3'),
    ('4203', 'FE-13', 'UNRESOLVED', 'account mapping and ReasonCode unresolved', 'WP06-7B-v0.2', 1, '§3'),
    ('1201', 'FE-24', 'SCOPE_BLOCKED', 'R2 only; no R1 posting', 'WP06-7B-v0.2', 1, '§3'),
    ('1202', 'FE-24', 'SCOPE_BLOCKED', 'R2 only; no R1 posting', 'WP06-7B-v0.2', 1, '§3'),
    ('6105', 'FE-24', 'SCOPE_BLOCKED', 'R2 only; no R1 posting', 'WP06-7B-v0.2', 1, '§3'),
    ('6103', 'FE-37', 'SCOPE_BLOCKED', 'R2 only; no R1 posting', 'WP06-7B-v0.2', 1, '§3'),
    ('110703', 'FE-33', 'CANDIDATE_ONLY', 'unallocated outgoing payment candidate only', 'WP06-7B-v0.2', 1, '§3'),
    ('2107', 'FE-33', 'CANDIDATE_ONLY', 'unallocated incoming receipt role only', 'WP06-7B-v0.2', 1, '§3'),
    ('110401', 'FE-14', 'UNRESOLVED', 'cheque role; canonical crosswalk open', 'WP06-7B-v0.2', 1, '§3'),
    ('110402', 'FE-14', 'UNRESOLVED', 'cheque role; canonical crosswalk open', 'WP06-7B-v0.2', 1, '§3'),
    ('110403', 'FE-14', 'UNRESOLVED', 'cheque role; canonical crosswalk open', 'WP06-7B-v0.2', 1, '§3'),
    ('110404', 'FE-14', 'UNRESOLVED', 'cheque role; canonical crosswalk open', 'WP06-7B-v0.2', 1, '§3'),
    ('1110', 'FE-18', 'CANDIDATE_ONLY', 'physical cash in transit only', 'WP06-7B-v0.2', 1, '§3'),
    ('110302', 'FE-18', 'CANDIDATE_ONLY', 'PSP reconciliation control only', 'WP06-7B-v0.2', 1, '§3');

REVOKE ALL ON TABLE accounting.coa_decision_evidence,accounting.coa_account_registry,accounting.coa_account_definitions,accounting.coa_account_definition_sources,accounting.coa_account_decision_links,accounting.coa_account_definition_history,accounting.coa_financial_events,accounting.coa_event_account_dispositions FROM PUBLIC;
REVOKE ALL ON TABLE accounting.coa_current_account_definitions FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_reject_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_record_definition_history() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_history_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_definition_insert() FROM PUBLIC;
COMMENT ON TABLE accounting.coa_account_registry IS '78 identifiers: 77 UUIDv5 accounts and prohibited 110809; source values remain snapshots.';
COMMENT ON TABLE accounting.coa_account_definitions IS 'Append-only canonical definitions; unresolved fields stay NULL and posting is blocked.';
COMMENT ON TABLE accounting.coa_account_definition_sources IS 'Attribute-level immutable source lineage with source hashes held in coa_decision_evidence.';
COMMENT ON TABLE accounting.coa_account_decision_links IS 'Many-to-many source/decision lineage; proposals never authorize posting.';
COMMENT ON TABLE accounting.coa_account_definition_history IS 'Trigger-written immutable snapshots for every definition version.';
COMMENT ON VIEW accounting.coa_current_account_definitions IS 'Latest append-only definition per account; all posting remains blocked.';
COMMENT ON TABLE accounting.coa_financial_events IS '39 FE event dispositions; every event remains blocked.';
COMMENT ON TABLE accounting.coa_event_account_dispositions IS 'Source-backed candidate/forbidden/unresolved/scope dispositions; no Allowed state exists.';
