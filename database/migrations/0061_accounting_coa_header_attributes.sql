-- Migration 0061: classify the four owner-approved summary headers' Nature/NormalBalance as NOT_APPLICABLE.
-- This is a narrow correction to the Canonical 30-field contract. It does not activate posting,
-- assign AccountClass, infer any leaf-account nature/balance, or change the 81-account scope.

LOCK TABLE accounting.coa_account_registry,
           accounting.coa_decision_evidence,
           accounting.coa_account_definitions,
           accounting.coa_account_definition_sources,
           accounting.coa_account_definition_history,
           accounting.coa_account_decision_links,
           accounting.coa_account_canonical_feature_evidence,
           accounting.coa_account_canonical_field_evidence,
           accounting.coa_account_channel_dispositions
    IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
DECLARE
    v_accounts integer;
    v_targets integer;
    v_decision integer;
    v_current_feature_rows integer;
    v_current_domain_rows integer;
    v_current_channel_rows integer;
    v_header_guards integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_account_canonical_feature_evidence') IS NULL
       OR to_regclass('accounting.coa_account_canonical_field_evidence') IS NULL
       OR to_regclass('accounting.coa_account_channel_dispositions') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL THEN
        RAISE EXCEPTION 'Migration 0061 requires the complete COA/Canonical evidence chain through Migration 0060.'
            USING ERRCODE='55000';
    END IF;

    SELECT count(*) INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r USING(account_code)
     WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809';
    SELECT count(*) INTO v_targets
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r USING(account_code)
     WHERE r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
       AND d.account_code IN ('1104','1106','1107','1108')
       AND d.account_status='ACTIVE'
       AND d.posting_eligibility='BLOCKED'
       AND d.postable IS FALSE
       AND d.direct_posting_allowed IS FALSE
       AND d.nature IS NULL
       AND d.normal_balance IS NULL
       AND EXISTS (
           SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child
            WHERE child.parent_account_code=d.account_code
       );

    SELECT count(*) INTO v_decision
      FROM accounting.coa_decision_evidence
     WHERE decision_ref='COA-HEADERS-OWNER-DECISION-002'
       AND decision_version=1
       AND evidence_status='OWNER_DECISION_RECORDED';

    SELECT count(*) INTO v_header_guards
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_definition_sources s
        ON s.account_code=d.account_code AND s.definition_version=d.definition_version
     WHERE d.account_code IN ('1104','1106','1107','1108')
       AND s.attribute_name IN ('postable','direct_posting_allowed')
       AND s.source_kind='OWNER_DECISION'
       AND s.evidence_status='OWNER_DECISION_REFERENCE'
       AND s.source_ref='COA-HEADERS-OWNER-DECISION-002'
       AND s.source_version=1
       AND s.source_value='false'::jsonb
       AND s.decision_ref='COA-HEADERS-OWNER-DECISION-002'
       AND s.decision_version=1;

    SELECT count(*) INTO v_current_feature_rows
      FROM accounting.coa_current_account_canonical_features
     WHERE account_code IN ('1104','1106','1107','1108');
    SELECT count(*) INTO v_current_domain_rows
      FROM accounting.coa_current_account_canonical_fields
     WHERE account_code IN ('1104','1106','1107','1108');
    SELECT count(*) INTO v_current_channel_rows
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE c.account_code IN ('1104','1106','1107','1108');

    IF v_accounts<>81 OR v_targets<>4 OR v_decision<>1 OR v_header_guards<>8
       OR v_current_feature_rows<>48 OR v_current_domain_rows<>120 OR v_current_channel_rows<>8 THEN
        RAISE EXCEPTION 'Migration 0061 refuses a changed/incomplete baseline: accounts %, approved headers %, owner decision %, exact false guards %, feature rows %, Domain rows %, channel rows %.',
            v_accounts,v_targets,v_decision,v_header_guards,
            v_current_feature_rows,v_current_domain_rows,v_current_channel_rows
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions
         WHERE account_code IN ('1104','1106','1107','1108')
           AND definition_reason LIKE 'Migration 0061:%'
    ) THEN
        RAISE EXCEPTION 'Migration 0061 definition version already exists; refusing ambiguous re-application.'
            USING ERRCODE='23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_channel_dispositions c
          JOIN accounting.coa_current_account_definitions d
            ON d.account_code=c.account_code AND d.definition_version=c.definition_version
         WHERE c.account_code IN ('1104','1106','1107','1108')
           AND (c.disposition<>'BLOCKED'
                OR c.channel NOT IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING'))
    ) THEN
        RAISE EXCEPTION 'Migration 0061 requires the four summary headers to remain blocked in both account-level channels.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.opening_balance_account_eligibility e
          JOIN accounting.coa_current_account_definitions d
            ON d.account_code=e.account_code
           AND d.definition_version=e.account_definition_version
         WHERE e.account_code IN ('1104','1106','1107','1108')
           AND e.disposition='ALLOW'
    ) THEN
        RAISE EXCEPTION 'Migration 0061 refuses an Opening Balance ALLOW on a structural summary header.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-HEADER-NA-DOMAIN-RULE-0061',1,'SOURCE_REFERENCE',
     'tests/MDGsm.Domain.Tests/Accounting/AccountCanonicalGateTests.cs',
     '684f9a380d667e25bca6679b0df046b3fad07c85d946938ab39ed95807a3ce5e',NULL,
     'MDG-COA-GATE-017 — Active_nonpostable_header_can_mark_nature_and_normal_balance_not_applicable; applicable only together with the separate approved structural-header/non-postable facts.');

CREATE TEMP TABLE _coa_header_0061_versions (
    account_code varchar(6) PRIMARY KEY,
    prior_definition_version integer NOT NULL,
    new_definition_version integer NOT NULL
) ON COMMIT DROP;

INSERT INTO _coa_header_0061_versions(account_code,prior_definition_version,new_definition_version)
SELECT account_code,definition_version,definition_version+1
  FROM accounting.coa_current_account_definitions
 WHERE account_code IN ('1104','1106','1107','1108')
 ORDER BY account_code;

-- Append one immutable AccountDefinition version for each of the four approved
-- summary headers. Nature and NormalBalance remain SQL NULL; their interpretation
-- changes to explicit NOT_APPLICABLE evidence below. All other attributes and
-- all fail-closed account-level fields are carried forward byte-for-byte.
INSERT INTO accounting.coa_account_definitions
SELECT (jsonb_populate_record(
    NULL::accounting.coa_account_definitions,
    to_jsonb(d) || jsonb_build_object(
        'definition_version',m.new_definition_version,
        'definition_reason',
            'Migration 0061: COA-HEADERS-OWNER-DECISION-002 establishes these four active structural summary headers as non-postable and not directly postable. Under the separate executable Domain rule MDG-COA-GATE-017, Nature and NormalBalance are NOT_APPLICABLE for an active non-postable header. The Owner Decision is not evidence of debit/credit semantics, and no such side is inferred. No other Canonical attribute, date, lifecycle state, or Posting authority is changed.',
        'created_at_utc',clock_timestamp()
    )
)).*
  FROM accounting.coa_current_account_definitions d
  JOIN _coa_header_0061_versions m
    ON m.account_code=d.account_code
   AND m.prior_definition_version=d.definition_version
 ORDER BY d.account_code;

-- Preserve every existing attribute source at the new exact definition version.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT s.account_code,m.new_definition_version,s.attribute_name,s.source_kind,s.evidence_status,
       s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
  FROM accounting.coa_account_definition_sources s
  JOIN _coa_header_0061_versions m
    ON m.account_code=s.account_code
   AND m.prior_definition_version=s.definition_version
 ORDER BY s.account_code,s.attribute_name,s.source_ref;

-- Record the Domain rule as a source reference, not as a new Owner Decision.
-- The existing Owner Decision proves the four exact structural/non-postable headers;
-- MDG-COA-GATE-017 defines when a non-postable header may use N/A for Nature/NormalBalance.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT m.account_code,m.new_definition_version,a.attribute_name,
       'CONTROLLED_WORKPAPER','SOURCE_SNAPSHOT',
       'COA-HEADER-NA-DOMAIN-RULE-0061',1,
       'MDG-COA-GATE-017 plus COA-HEADERS-OWNER-DECISION-002 structural/non-postable header guard; no Nature or NormalBalance side is inferred.',
       'null'::jsonb,NULL,NULL
  FROM _coa_header_0061_versions m
 CROSS JOIN (VALUES ('nature'::text),('normal_balance'::text)) a(attribute_name)
 ORDER BY m.account_code,a.attribute_name;

-- Copy the 12 canonical features for the new version, replacing only Nature and
-- NormalBalance with explicit NOT_APPLICABLE evidence. No candidate is promoted.
INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT f.account_code,m.new_definition_version,f.feature_name,
       f.feature_status,f.canonical_value,f.candidate_value,
       f.source_kind,f.source_evidence_status,f.source_ref,f.source_version,f.source_locator,
       f.decision_ref,f.decision_version,f.rationale
  FROM accounting.coa_account_canonical_feature_evidence f
  JOIN _coa_header_0061_versions m
    ON m.account_code=f.account_code
   AND m.prior_definition_version=f.definition_version
 WHERE f.feature_name NOT IN ('Nature','NormalBalance')
 ORDER BY f.account_code,f.feature_name;

INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT m.account_code,m.new_definition_version,f.feature_name,
       'NOT_APPLICABLE','null'::jsonb,NULL,
       'CONTROLLED_WORKPAPER','SOURCE_SNAPSHOT',
       'COA-HEADER-NA-DOMAIN-RULE-0061',1,
       'MDG-COA-GATE-017; combined with the exact owner-approved structural/non-postable header designation.',
       NULL,NULL,
       'Domain gate permits Nature/NormalBalance NOT_APPLICABLE for an active non-postable header. The separate Owner Decision establishes this account as such a header; no debit/credit side is inferred. Posting remains BLOCKED.'
  FROM _coa_header_0061_versions m
 CROSS JOIN (VALUES ('Nature'::text),('NormalBalance'::text)) f(feature_name)
 ORDER BY m.account_code,f.feature_name;

-- Carry forward all 30 Domain records. DefinitionVersion is rebound to the new
-- immutable AccountDefinition version; only the two approved header fields change
-- from unresolved/blocked to explicit NOT_APPLICABLE with exact Domain-rule and structural-header source lineage.
INSERT INTO accounting.coa_account_canonical_field_evidence
    (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT e.account_code,m.new_definition_version,e.field_name,
       e.field_status,
       CASE WHEN e.field_name='DefinitionVersion'
            THEN to_jsonb(m.new_definition_version::text)
            ELSE e.canonical_value END,
       e.candidate_value,
       e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,
       e.decision_ref,e.decision_version,e.rationale
  FROM accounting.coa_account_canonical_field_evidence e
  JOIN _coa_header_0061_versions m
    ON m.account_code=e.account_code
   AND m.prior_definition_version=e.definition_version
 WHERE e.field_name NOT IN ('Nature','NormalBalance')
 ORDER BY e.account_code,e.field_name;

INSERT INTO accounting.coa_account_canonical_field_evidence
    (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT m.account_code,m.new_definition_version,f.field_name,
       'NOT_APPLICABLE','null'::jsonb,NULL,
       'CONTROLLED_WORKPAPER','SOURCE_SNAPSHOT',
       'COA-HEADER-NA-DOMAIN-RULE-0061',1,
       'MDG-COA-GATE-017; combined with the exact owner-approved structural/non-postable header designation.',
       NULL,NULL,
       'Domain gate permits Nature/NormalBalance NOT_APPLICABLE for an active non-postable header. The separate Owner Decision establishes this account as such a header; no debit/credit side is inferred. Posting remains BLOCKED.'
  FROM _coa_header_0061_versions m
 CROSS JOIN (VALUES ('Nature'::text),('NormalBalance'::text)) f(field_name)
 ORDER BY m.account_code,f.field_name;

-- Migration 0054 dispositions are definition-version-bound. Reissue the exact
-- prior BLOCKED rows for the new definition so the new version cannot lose either
-- Manual or Automatic channel fail-closed status.
INSERT INTO accounting.coa_account_channel_dispositions
    (account_code,definition_version,channel,disposition,blocker_code,rationale,evidence_ref,evidence_locator)
SELECT c.account_code,m.new_definition_version,c.channel,c.disposition,
       c.blocker_code,c.rationale,c.evidence_ref,c.evidence_locator
  FROM accounting.coa_account_channel_dispositions c
  JOIN _coa_header_0061_versions m
    ON m.account_code=c.account_code
   AND m.prior_definition_version=c.definition_version
 ORDER BY c.account_code,c.channel;

DO $verification$
DECLARE
    v_headers integer;
    v_versions integer;
    v_features integer;
    v_domain integer;
    v_channels integer;
    v_history integer;
    v_definition_source_rows integer;
    v_feature_na_rows integer;
    v_domain_na_rows integer;
    v_all_manual_blocked integer;
    v_all_auto_blocked integer;
    v_all_posting_blocked integer;
BEGIN
    SELECT count(*) INTO v_headers
      FROM accounting.coa_current_account_definitions d
     WHERE d.account_code IN ('1104','1106','1107','1108')
       AND d.definition_reason LIKE 'Migration 0061:%'
       AND d.account_status='ACTIVE'
       AND d.posting_eligibility='BLOCKED'
       AND d.postable IS FALSE
       AND d.direct_posting_allowed IS FALSE
       AND d.nature IS NULL AND d.normal_balance IS NULL
       AND EXISTS (SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child
                    WHERE child.parent_account_code=d.account_code);

    SELECT count(*) INTO v_versions
      FROM _coa_header_0061_versions m
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=m.account_code AND d.definition_version=m.new_definition_version;
    SELECT count(*) INTO v_features
      FROM accounting.coa_account_canonical_feature_evidence f
      JOIN _coa_header_0061_versions m
        ON m.account_code=f.account_code AND m.new_definition_version=f.definition_version;
    SELECT count(*) INTO v_domain
      FROM accounting.coa_current_account_canonical_fields e
      JOIN _coa_header_0061_versions m
        ON m.account_code=e.account_code AND m.new_definition_version=e.definition_version;
    SELECT count(*) INTO v_channels
      FROM accounting.coa_account_channel_dispositions c
      JOIN _coa_header_0061_versions m
        ON m.account_code=c.account_code AND m.new_definition_version=c.definition_version
     WHERE c.disposition='BLOCKED'
       AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING');
    SELECT count(*) INTO v_history
      FROM accounting.coa_account_definition_history h
      JOIN _coa_header_0061_versions m
        ON m.account_code=h.account_code AND m.new_definition_version=h.definition_version
      JOIN accounting.coa_account_definitions d
        ON d.account_code=h.account_code AND d.definition_version=h.definition_version
     WHERE h.definition_snapshot=to_jsonb(d);

    SELECT count(*) INTO v_definition_source_rows
      FROM accounting.coa_account_definition_sources s
      JOIN _coa_header_0061_versions m
        ON m.account_code=s.account_code AND m.new_definition_version=s.definition_version
     WHERE s.attribute_name IN ('nature','normal_balance')
       AND s.source_kind='CONTROLLED_WORKPAPER'
       AND s.evidence_status='SOURCE_SNAPSHOT'
       AND s.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND s.source_version=1
       AND s.source_value='null'::jsonb
       AND s.decision_ref IS NULL AND s.decision_version IS NULL;

    SELECT count(*) INTO v_feature_na_rows
      FROM accounting.coa_account_canonical_feature_evidence f
      JOIN _coa_header_0061_versions m
        ON m.account_code=f.account_code AND m.new_definition_version=f.definition_version
     WHERE f.feature_name IN ('Nature','NormalBalance')
       AND f.feature_status='NOT_APPLICABLE'
       AND f.canonical_value='null'::jsonb
       AND f.candidate_value IS NULL
       AND f.source_kind='CONTROLLED_WORKPAPER'
       AND f.source_evidence_status='SOURCE_SNAPSHOT'
       AND f.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND f.source_version=1
       AND f.decision_ref IS NULL AND f.decision_version IS NULL
       AND f.rationale IS NOT NULL AND btrim(f.rationale)<>'';

    SELECT count(*) INTO v_domain_na_rows
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN _coa_header_0061_versions m
        ON m.account_code=e.account_code AND m.new_definition_version=e.definition_version
     WHERE e.field_name IN ('Nature','NormalBalance')
       AND e.field_status='NOT_APPLICABLE'
       AND e.canonical_value='null'::jsonb
       AND e.candidate_value IS NULL
       AND e.source_kind='CONTROLLED_WORKPAPER'
       AND e.source_evidence_status='SOURCE_SNAPSHOT'
       AND e.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND e.source_version=1
       AND e.decision_ref IS NULL AND e.decision_version IS NULL
       AND e.rationale IS NOT NULL AND btrim(e.rationale)<>'';

    SELECT count(*) INTO v_all_manual_blocked
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE c.channel='MANUAL_JOURNAL' AND c.disposition='BLOCKED';
    SELECT count(*) INTO v_all_auto_blocked
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version
     WHERE c.channel='AUTOMATIC_POSTING' AND c.disposition='BLOCKED';
    SELECT count(*) INTO v_all_posting_blocked
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE;

    IF v_headers<>4 OR v_versions<>4 OR v_features<>48 OR v_domain<>120
       OR v_channels<>8 OR v_history<>4 OR v_definition_source_rows<>8 OR v_feature_na_rows<>8 OR v_domain_na_rows<>8
       OR v_all_manual_blocked<>81 OR v_all_auto_blocked<>81 OR v_all_posting_blocked<>81
       OR EXISTS (
           SELECT 1 FROM _coa_header_0061_versions m
            WHERE (SELECT count(*) FROM accounting.coa_account_canonical_feature_evidence f
                    WHERE f.account_code=m.account_code AND f.definition_version=m.new_definition_version)<>12
               OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
                    WHERE e.account_code=m.account_code AND e.definition_version=m.new_definition_version)<>30
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_canonical_field_evidence e
           JOIN _coa_header_0061_versions m
             ON m.account_code=e.account_code AND m.new_definition_version=e.definition_version
          WHERE e.field_name IN ('Nature','NormalBalance')
            AND e.field_status<>'NOT_APPLICABLE'
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_channel_dispositions c
           JOIN _coa_header_0061_versions m
             ON m.account_code=c.account_code AND m.new_definition_version=c.definition_version
          WHERE c.disposition<>'BLOCKED'
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0061 verification failed: headers %, definitions %, features %, Domain fields %, channel rows %, history %, Domain source rows %, feature N/A rows %, Domain N/A rows %, Manual blocked %, Automatic blocked %, all posting blocked %.',
            v_headers,v_versions,v_features,v_domain,v_channels,v_history,v_definition_source_rows,v_feature_na_rows,v_domain_na_rows,
            v_all_manual_blocked,v_all_auto_blocked,v_all_posting_blocked
            USING ERRCODE='55000';
    END IF;
END;
$verification$;

DROP TABLE _coa_header_0061_versions;

COMMENT ON TABLE accounting.coa_account_canonical_field_evidence IS
    'Append-only version-bound 30-field Domain Canonical evidence. Migration 0061 records Nature/NormalBalance as NOT_APPLICABLE only for the four exact owner-approved non-postable summary headers; all other source gaps remain explicit and fail-closed.';
