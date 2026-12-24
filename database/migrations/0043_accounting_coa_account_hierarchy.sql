-- Migration 0043: COA Stage 2 source-backed account groups and hierarchy.
-- Adds six one-digit group nodes and an immutable versioned tree for all 81 registered accounts.
-- Preserves Stage 1 definitions and evidence; no Posting, ledger, tax or runtime write activation.

CREATE TEMP TABLE _coa_stage2_hierarchy (
    account_code varchar(6) PRIMARY KEY,
    account_group_code varchar(1) NOT NULL CHECK (account_group_code IN ('1','2','3','4','5','6')),
    parent_account_code varchar(6),
    parent_group_code varchar(1),
    parent_node_code varchar(6) NOT NULL,
    parent_node_kind text NOT NULL CHECK (parent_node_kind IN ('GROUP','ACCOUNT')),
    canonical_level smallint NOT NULL CHECK (canonical_level IN (2,3)),
    architecture_section text NOT NULL CHECK (architecture_section IN ('C.2','C.3','C.4','C.5','C.6')),
    parent_evidence_kind text NOT NULL CHECK (parent_evidence_kind IN ('ARCHITECTURE','WORKPAPER','OWNER_DECISION')),
    parent_evidence_locator text NOT NULL CHECK (btrim(parent_evidence_locator)<>''),
    CHECK (
        (canonical_level=2 AND parent_node_kind='GROUP'
            AND parent_group_code=account_group_code AND parent_account_code IS NULL
            AND parent_node_code=account_group_code)
        OR
        (canonical_level=3 AND parent_node_kind='ACCOUNT'
            AND parent_group_code IS NULL AND parent_account_code IS NOT NULL
            AND parent_node_code=parent_account_code)
    ),
    CHECK (canonical_level=CASE WHEN char_length(account_code)=4 THEN 2 ELSE 3 END),
    CHECK (account_group_code=left(account_code,1))
) ON COMMIT DROP;

INSERT INTO _coa_stage2_hierarchy
    (account_code,account_group_code,parent_account_code,parent_group_code,parent_node_code,parent_node_kind,
     canonical_level,architecture_section,parent_evidence_kind,parent_evidence_locator)
VALUES
    ('1101','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1101 belongs to group 1'),
    ('1102','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1102 belongs to group 1'),
    ('1103','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1103 belongs to group 1'),
    ('110302','1','1103',NULL,'1103','ACCOUNT',3,'C.2','WORKPAPER','7C v0.4 §4 — 110302 → 1103'),
    ('1104','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1104 belongs to group 1'),
    ('110401','1','1104',NULL,'1104','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110401 → 1104'),
    ('110402','1','1104',NULL,'1104','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110402 → 1104'),
    ('110403','1','1104',NULL,'1104','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110403 → 1104'),
    ('110404','1','1104',NULL,'1104','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110404 → 1104'),
    ('1105','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1105 belongs to group 1'),
    ('1106','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1106 belongs to group 1'),
    ('110601','1','1106',NULL,'1106','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110601 → 1106'),
    ('110602','1','1106',NULL,'1106','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110602 → 1106'),
    ('1107','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1107 belongs to group 1'),
    ('110701','1','1107',NULL,'1107','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110701 → 1107'),
    ('110702','1','1107',NULL,'1107','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110702 → 1107'),
    ('110703','1','1107',NULL,'1107','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110703 → 1107'),
    ('1108','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1108 belongs to group 1'),
    ('110801','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110801 → 1108'),
    ('110802','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110802 → 1108'),
    ('110803','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110803 → 1108'),
    ('110804','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110804 → 1108'),
    ('110805','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110805 → 1108'),
    ('110806','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110806 → 1108'),
    ('110807','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110807 → 1108'),
    ('110808','1','1108',NULL,'1108','ACCOUNT',3,'C.2','OWNER_DECISION','Owner confirmation 2026-12-24 — 110808 → 1108'),
    ('1109','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1109 belongs to group 1'),
    ('1110','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1110 belongs to group 1'),
    ('1201','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1201 belongs to group 1'),
    ('1202','1',NULL,'1','1','GROUP',2,'C.2','ARCHITECTURE','Architecture v3.0.4 C.2 and C.1 — 1202 belongs to group 1'),
    ('2101','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2101 belongs to group 2'),
    ('2102','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2102 belongs to group 2'),
    ('2103','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2103 belongs to group 2'),
    ('2104','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2104 belongs to group 2'),
    ('2105','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2105 belongs to group 2'),
    ('2106','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2106 belongs to group 2'),
    ('2107','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2107 belongs to group 2'),
    ('2108','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2108 belongs to group 2'),
    ('2109','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2109 belongs to group 2'),
    ('2110','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2110 belongs to group 2'),
    ('2111','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2111 belongs to group 2'),
    ('2112','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2112 belongs to group 2'),
    ('2113','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2113 belongs to group 2'),
    ('2114','2',NULL,'2','2','GROUP',2,'C.3','ARCHITECTURE','Architecture v3.0.4 C.3 and C.1 — 2114 belongs to group 2'),
    ('3101','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3101 belongs to group 3'),
    ('3102','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3102 belongs to group 3'),
    ('3103','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3103 belongs to group 3'),
    ('3104','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3104 belongs to group 3'),
    ('3105','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3105 belongs to group 3'),
    ('3199','3',NULL,'3','3','GROUP',2,'C.4','ARCHITECTURE','Architecture v3.0.4 C.4 and C.1 — 3199 belongs to group 3'),
    ('4101','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4101 belongs to group 4'),
    ('4102','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4102 belongs to group 4'),
    ('4103','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4103 belongs to group 4'),
    ('4104','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4104 belongs to group 4'),
    ('4105','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4105 belongs to group 4'),
    ('4106','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4106 belongs to group 4'),
    ('4107','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4107 belongs to group 4'),
    ('4201','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4201 belongs to group 4'),
    ('4202','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4202 belongs to group 4'),
    ('4203','4',NULL,'4','4','GROUP',2,'C.5','ARCHITECTURE','Architecture v3.0.4 C.5 and C.1 — 4203 belongs to group 4'),
    ('5101','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5101 belongs to group 5'),
    ('5102','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5102 belongs to group 5'),
    ('5103','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5103 belongs to group 5'),
    ('5104','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5104 belongs to group 5'),
    ('5105','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5105 belongs to group 5'),
    ('5106','5',NULL,'5','5','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 5106 belongs to group 5'),
    ('6101','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6101 belongs to group 6'),
    ('6102','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6102 belongs to group 6'),
    ('6103','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6103 belongs to group 6'),
    ('6104','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6104 belongs to group 6'),
    ('6105','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6105 belongs to group 6'),
    ('6106','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6106 belongs to group 6'),
    ('6107','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6107 belongs to group 6'),
    ('6108','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6108 belongs to group 6'),
    ('610801','6','6108',NULL,'6108','ACCOUNT',3,'C.6','WORKPAPER','7C v0.4 §4 — 610801 → 6108'),
    ('6201','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6201 belongs to group 6'),
    ('6202','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6202 belongs to group 6'),
    ('620201','6','6202',NULL,'6202','ACCOUNT',3,'C.6','WORKPAPER','7C v0.4 §4 — 620201 → 6202'),
    ('6203','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6203 belongs to group 6'),
    ('6204','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6204 belongs to group 6'),
    ('6205','6',NULL,'6','6','GROUP',2,'C.6','ARCHITECTURE','Architecture v3.0.4 C.6 and C.1 — 6205 belongs to group 6');

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_titles') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL THEN
        RAISE EXCEPTION 'Migration 0043 requires the verified COA 0037-0042 schema.'
            USING ERRCODE='55000';
    END IF;
    IF to_regclass('accounting.coa_account_groups') IS NOT NULL
       OR to_regclass('accounting.coa_account_hierarchy_versions') IS NOT NULL
       OR to_regclass('accounting.coa_account_hierarchy_nodes') IS NOT NULL
       OR to_regclass('accounting.coa_account_hierarchy_sources') IS NOT NULL
       OR to_regclass('accounting.coa_current_account_tree') IS NOT NULL
       OR EXISTS (
           SELECT 1 FROM accounting.coa_decision_evidence
            WHERE decision_ref='COA-HIERARCHY-OWNER-APPROVAL-0043'
       ) THEN
        RAISE EXCEPTION 'Migration 0043 hierarchy objects/evidence already exist; refusing ambiguous partial apply.'
            USING ERRCODE='55000';
    END IF;
    IF NOT EXISTS (
           SELECT 1 FROM accounting.coa_decision_evidence
            WHERE decision_ref='MDG-ARCH-MASTER-001-V3.0.4' AND decision_version=1
              AND evidence_status='SOURCE_REFERENCE'
              AND source_ref='docs/architecture/MDG-ARCH-MASTER-001_v3.0.4.txt'
              AND source_sha256='b55dfd82ab1aaa7af0f6bb7bf79dfba731c22cd12fd4e140f22b0aeaa1c9065a'
              AND source_blob_sha='2ed6e1f98e31f9bce323db1e9faabd6f80ae4f77'
       )
       OR (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_titles)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history)<>163
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='UNRESOLVED')<>71
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE parent_account_code IS NOT NULL)<>3
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE parent_account_code IS NOT NULL
              AND (account_code,parent_account_code) NOT IN
                    (('110302','1103'),('610801','6108'),('620201','6202'))
       )
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1 THEN
        RAISE EXCEPTION 'Migration 0043 requires the unchanged 81-account Stage 1 baseline, exactly three verified parents and globally blocked Posting.'
            USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM _coa_stage2_hierarchy)<>81
       OR (SELECT count(DISTINCT account_code) FROM _coa_stage2_hierarchy)<>81
       OR (SELECT count(*) FROM _coa_stage2_hierarchy WHERE canonical_level=2)<>61
       OR (SELECT count(*) FROM _coa_stage2_hierarchy WHERE canonical_level=3)<>20
       OR (SELECT count(DISTINCT account_group_code) FROM _coa_stage2_hierarchy)<>6
       OR EXISTS (
          SELECT 1 FROM accounting.coa_account_registry r
           LEFT JOIN _coa_stage2_hierarchy h ON h.account_code=r.account_code
          WHERE r.record_kind='ACCOUNT' AND h.account_code IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0043 source seed must cover exactly all 81 registered accounts with six groups and explicit levels.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-HIERARCHY-OWNER-APPROVAL-0043',1,'OWNER_DECISION_RECORDED',
     'OWNER-CHAT-2026-12-24',NULL,NULL,
     'Owner-confirmed 2026-12-24: 110401..110404→1104; 110601..110602→1106; 110701..110703→1107; 110801..110808→1108.');

CREATE TABLE accounting.coa_account_groups (
    group_code varchar(1) PRIMARY KEY CHECK (group_code IN ('1','2','3','4','5','6')),
    group_level smallint NOT NULL DEFAULT 1 CHECK (group_level=1),
    group_ordinal smallint NOT NULL UNIQUE CHECK (group_ordinal BETWEEN 1 AND 6),
    title_fa text NOT NULL CHECK (btrim(title_fa)<>''),
    architecture_section text NOT NULL CHECK (architecture_section IN ('C.2','C.3','C.4','C.5','C.6')),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version)
);

INSERT INTO accounting.coa_account_groups
    (group_code,group_level,group_ordinal,title_fa,architecture_section,source_ref,source_version)
VALUES
    ('1',1,1,'دارایی‌ها','C.2','MDG-ARCH-MASTER-001-V3.0.4',1),
    ('2',1,2,'بدهی‌ها','C.3','MDG-ARCH-MASTER-001-V3.0.4',1),
    ('3',1,3,'حقوق مالکانه','C.4','MDG-ARCH-MASTER-001-V3.0.4',1),
    ('4',1,4,'درآمد و کاهنده درآمد','C.5','MDG-ARCH-MASTER-001-V3.0.4',1),
    ('5',1,5,'بهای تمام‌شده','C.6','MDG-ARCH-MASTER-001-V3.0.4',1),
    ('6',1,6,'هزینه‌ها','C.6','MDG-ARCH-MASTER-001-V3.0.4',1);

CREATE TABLE accounting.coa_account_hierarchy_versions (
    hierarchy_version integer PRIMARY KEY CHECK (hierarchy_version>0),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL,
    version_reason text NOT NULL CHECK (btrim(version_reason)<>''),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    FOREIGN KEY (source_ref,source_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version) REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    CHECK (isfinite(created_at_utc))
);

CREATE TABLE accounting.coa_account_hierarchy_nodes (
    hierarchy_version integer NOT NULL,
    account_code varchar(6) NOT NULL,
    account_id uuid NOT NULL,
    account_group_code varchar(1) NOT NULL,
    canonical_level smallint NOT NULL CHECK (canonical_level IN (2,3)),
    parent_group_code varchar(1),
    parent_account_code varchar(6),
    parent_node_code varchar(6) NOT NULL,
    parent_node_kind text NOT NULL CHECK (parent_node_kind IN ('GROUP','ACCOUNT')),
    postable boolean,
    direct_posting_allowed boolean,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (hierarchy_version,account_code),
    FOREIGN KEY (hierarchy_version) REFERENCES accounting.coa_account_hierarchy_versions(hierarchy_version) ON DELETE RESTRICT,
    FOREIGN KEY (account_code) REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    FOREIGN KEY (account_group_code) REFERENCES accounting.coa_account_groups(group_code) ON DELETE RESTRICT,
    FOREIGN KEY (parent_group_code) REFERENCES accounting.coa_account_groups(group_code) ON DELETE RESTRICT,
    FOREIGN KEY (hierarchy_version,parent_account_code)
        REFERENCES accounting.coa_account_hierarchy_nodes(hierarchy_version,account_code)
        DEFERRABLE INITIALLY DEFERRED,
    CHECK (
        account_group_code=left(account_code,1)
        AND (
            (char_length(account_code)=4 AND canonical_level=2 AND parent_node_kind='GROUP'
                AND parent_group_code=account_group_code AND parent_account_code IS NULL
                AND parent_node_code=account_group_code)
            OR
            (char_length(account_code)=6 AND canonical_level=3 AND parent_node_kind='ACCOUNT'
                AND parent_group_code IS NULL AND parent_account_code IS NOT NULL
                AND parent_node_code=parent_account_code)
        )
    ),
    CHECK (parent_account_code IS NULL OR parent_account_code<>account_code),
    CHECK (isfinite(created_at_utc))
);

CREATE TABLE accounting.coa_account_hierarchy_sources (
    hierarchy_version integer NOT NULL,
    account_code varchar(6) NOT NULL,
    attribute_name text NOT NULL CHECK (attribute_name IN ('account_group_code','canonical_level','parent_node_code')),
    source_kind text NOT NULL CHECK (source_kind IN ('ARCHITECTURE','CONTROLLED_WORKPAPER','OWNER_DECISION')),
    evidence_status text NOT NULL CHECK (evidence_status IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    source_locator text NOT NULL CHECK (btrim(source_locator)<>''),
    source_value jsonb NOT NULL,
    decision_ref text,
    decision_version smallint,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (hierarchy_version,account_code,attribute_name),
    FOREIGN KEY (hierarchy_version,account_code)
        REFERENCES accounting.coa_account_hierarchy_nodes(hierarchy_version,account_code) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    CHECK ((decision_ref IS NULL)=(decision_version IS NULL)),
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_hierarchy_reject_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'COA Stage 2 hierarchy and provenance are append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_guard_hierarchy_version_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_previous integer;
BEGIN
    PERFORM pg_advisory_xact_lock(430043,NEW.hierarchy_version);
    SELECT max(hierarchy_version) INTO v_previous FROM accounting.coa_account_hierarchy_versions;
    IF NEW.hierarchy_version IS DISTINCT FROM COALESCE(v_previous,0)+1 THEN
        RAISE EXCEPTION 'COA hierarchy version must advance exactly once.' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref=NEW.source_ref AND decision_version=NEW.source_version AND evidence_status='SOURCE_REFERENCE'
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref=NEW.decision_ref AND decision_version=NEW.decision_version AND evidence_status='OWNER_DECISION_RECORDED'
    ) THEN
        RAISE EXCEPTION 'A hierarchy version requires exact architecture source and owner decision evidence.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_guard_hierarchy_node_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
    v_registry_id uuid;
    v_parent_group varchar(1);
    v_parent_level smallint;
    v_parent_postable boolean;
    v_parent_direct boolean;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),430043);
    SELECT account_id INTO v_registry_id
      FROM accounting.coa_account_registry
     WHERE account_code=NEW.account_code AND record_kind='ACCOUNT'
     FOR KEY SHARE;
    IF NOT FOUND OR v_registry_id IS DISTINCT FROM NEW.account_id THEN
        RAISE EXCEPTION 'A hierarchy node must match one usable canonical AccountId.' USING ERRCODE='23514';
    END IF;
    IF NEW.account_group_code NOT IN ('1','2','3','4','5','6')
       OR NEW.account_group_code IS DISTINCT FROM left(NEW.account_code,1)
       OR NEW.canonical_level IS DISTINCT FROM CASE WHEN char_length(NEW.account_code)=4 THEN 2 ELSE 3 END THEN
        RAISE EXCEPTION 'COA hierarchy group and level must match the source-defined code shape.' USING ERRCODE='23514';
    END IF;
    IF NEW.parent_node_kind='GROUP' THEN
        IF NEW.canonical_level<>2 OR NEW.parent_group_code IS DISTINCT FROM NEW.account_group_code
           OR NEW.parent_account_code IS NOT NULL
           OR NOT EXISTS (SELECT 1 FROM accounting.coa_account_groups WHERE group_code=NEW.parent_group_code) THEN
            RAISE EXCEPTION 'A level-2 total must have its exact one-digit group as parent.' USING ERRCODE='23514';
        END IF;
    ELSE
        IF NEW.canonical_level<>3 OR NEW.parent_account_code IS NULL THEN
            RAISE EXCEPTION 'A level-3 subsidiary requires an explicit account parent.' USING ERRCODE='23514';
        END IF;
        IF NEW.parent_account_code=NEW.account_code THEN
            RAISE EXCEPTION 'COA hierarchy parent relationship creates a cycle.' USING ERRCODE='23514';
        END IF;
        SELECT account_group_code,canonical_level,postable,direct_posting_allowed
          INTO v_parent_group,v_parent_level,v_parent_postable,v_parent_direct
          FROM accounting.coa_account_hierarchy_nodes
         WHERE hierarchy_version=NEW.hierarchy_version AND account_code=NEW.parent_account_code;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'An explicit hierarchy parent must exist in the same version.' USING ERRCODE='23514';
        END IF;
        IF v_parent_group IS DISTINCT FROM NEW.account_group_code OR v_parent_level IS DISTINCT FROM 2 THEN
            RAISE EXCEPTION 'A subsidiary must reference a same-group level-2 total.' USING ERRCODE='23514';
        END IF;
        IF v_parent_postable IS DISTINCT FROM FALSE OR v_parent_direct IS DISTINCT FROM FALSE THEN
            RAISE EXCEPTION 'An account with children must be explicitly non-postable and non-direct-postable.' USING ERRCODE='23514';
        END IF;
        IF EXISTS (
            WITH RECURSIVE ancestors(account_code,parent_account_code,path) AS (
                SELECT p.account_code,p.parent_account_code,ARRAY[p.account_code]::varchar[]
                  FROM accounting.coa_account_hierarchy_nodes p
                 WHERE p.hierarchy_version=NEW.hierarchy_version AND p.account_code=NEW.parent_account_code
                UNION ALL
                SELECT p.account_code,p.parent_account_code,a.path||p.account_code
                  FROM ancestors a
                  JOIN accounting.coa_account_hierarchy_nodes p
                    ON p.hierarchy_version=NEW.hierarchy_version AND p.account_code=a.parent_account_code
                 WHERE a.parent_account_code IS NOT NULL AND NOT p.account_code=ANY(a.path)
            )
            SELECT 1 FROM ancestors WHERE account_code=NEW.account_code
        ) THEN
            RAISE EXCEPTION 'COA hierarchy parent relationship creates a cycle.' USING ERRCODE='23514';
        END IF;
    END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_hierarchy_nodes child
         WHERE child.hierarchy_version=NEW.hierarchy_version AND child.parent_account_code=NEW.account_code
    ) AND (NEW.postable IS DISTINCT FROM FALSE OR NEW.direct_posting_allowed IS DISTINCT FROM FALSE) THEN
        RAISE EXCEPTION 'An account with children must remain explicitly non-postable and non-direct-postable.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_require_hierarchy_node_sources()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
    v_expected_parent_source text;
    v_expected_parent_kind text;
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_hierarchy_sources
         WHERE hierarchy_version=NEW.hierarchy_version AND account_code=NEW.account_code)<>3
       OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_account_hierarchy_sources
             WHERE hierarchy_version=NEW.hierarchy_version AND account_code=NEW.account_code
               AND attribute_name='account_group_code' AND source_ref='MDG-ARCH-MASTER-001-V3.0.4'
               AND source_kind='ARCHITECTURE' AND evidence_status='VERIFIED_SOURCE_FACT'
               AND source_value=to_jsonb(NEW.account_group_code)
       )
       OR NOT EXISTS (
            SELECT 1 FROM accounting.coa_account_hierarchy_sources
             WHERE hierarchy_version=NEW.hierarchy_version AND account_code=NEW.account_code
               AND attribute_name='canonical_level' AND source_ref='MDG-ARCH-MASTER-001-V3.0.4'
               AND source_kind='ARCHITECTURE' AND evidence_status='VERIFIED_SOURCE_FACT'
               AND source_value=to_jsonb(NEW.canonical_level)
       ) THEN
        RAISE EXCEPTION 'Every hierarchy node requires exact group and level evidence.' USING ERRCODE='23514';
    END IF;

    IF NEW.parent_node_kind='GROUP' THEN
        v_expected_parent_source := 'MDG-ARCH-MASTER-001-V3.0.4';
        v_expected_parent_kind := 'ARCHITECTURE';
    ELSIF NEW.account_code IN ('110302','610801','620201') THEN
        v_expected_parent_source := 'WP06-7C-v0.4';
        v_expected_parent_kind := 'CONTROLLED_WORKPAPER';
    ELSE
        v_expected_parent_source := 'COA-HIERARCHY-OWNER-APPROVAL-0043';
        v_expected_parent_kind := 'OWNER_DECISION';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_hierarchy_sources
         WHERE hierarchy_version=NEW.hierarchy_version AND account_code=NEW.account_code
           AND attribute_name='parent_node_code' AND source_ref=v_expected_parent_source
           AND source_kind=v_expected_parent_kind AND source_value=to_jsonb(NEW.parent_node_code)
           AND (
             (v_expected_parent_kind IN ('ARCHITECTURE','CONTROLLED_WORKPAPER') AND evidence_status='VERIFIED_SOURCE_FACT' AND decision_ref IS NULL)
             OR
             (v_expected_parent_kind='OWNER_DECISION' AND evidence_status='OWNER_DECISION_REFERENCE'
                AND decision_ref='COA-HIERARCHY-OWNER-APPROVAL-0043' AND decision_version=1)
           )
    ) THEN
        RAISE EXCEPTION 'Every hierarchy parent edge requires exact source or owner-decision evidence.' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION accounting.coa_require_complete_hierarchy_version()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE v_nodes integer; v_sources integer; v_owner_edges integer; v_parent_edges integer;
BEGIN
    SELECT count(*) INTO v_nodes FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=NEW.hierarchy_version;
    SELECT count(*) INTO v_sources FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=NEW.hierarchy_version;
    SELECT count(*) INTO v_parent_edges FROM accounting.coa_account_hierarchy_nodes
     WHERE hierarchy_version=NEW.hierarchy_version AND parent_node_kind='ACCOUNT';
    SELECT count(*) INTO v_owner_edges FROM accounting.coa_account_hierarchy_sources
     WHERE hierarchy_version=NEW.hierarchy_version AND attribute_name='parent_node_code'
       AND source_ref='COA-HIERARCHY-OWNER-APPROVAL-0043'
       AND decision_ref='COA-HIERARCHY-OWNER-APPROVAL-0043' AND decision_version=1;
    IF (SELECT count(*) FROM accounting.coa_account_groups)<>6
       OR v_nodes<>81 OR v_sources<>243 OR v_parent_edges<>20 OR v_owner_edges<>17
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=NEW.hierarchy_version AND canonical_level=2)<>61
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=NEW.hierarchy_version AND canonical_level=3)<>20
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=NEW.hierarchy_version
            AND canonical_level=2 AND parent_group_code IS NOT NULL)<>61
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=NEW.hierarchy_version
            AND account_code IN ('1103','1104','1106','1107','1108','6108','6202')
            AND postable IS FALSE AND direct_posting_allowed IS FALSE)<>7
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_hierarchy_nodes n
            WHERE n.hierarchy_version=NEW.hierarchy_version
              AND (n.account_group_code<>left(n.account_code,1) OR n.postable IS TRUE OR n.direct_posting_allowed IS TRUE)
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_registry r
            LEFT JOIN accounting.coa_account_hierarchy_nodes n
              ON n.hierarchy_version=NEW.hierarchy_version AND n.account_code=r.account_code
            WHERE r.record_kind='ACCOUNT' AND n.account_code IS NULL
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_hierarchy_nodes n
            WHERE n.hierarchy_version=NEW.hierarchy_version
              AND (SELECT count(*) FROM accounting.coa_account_hierarchy_sources s
                    WHERE s.hierarchy_version=n.hierarchy_version AND s.account_code=n.account_code)<>3
       ) THEN
        RAISE EXCEPTION 'A COA hierarchy version must contain the complete, evidenced, fail-closed 81-account tree.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_coa_hierarchy_version_insert_guard BEFORE INSERT ON accounting.coa_account_hierarchy_versions
FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_hierarchy_version_insert();
CREATE TRIGGER tr_coa_hierarchy_node_insert_guard BEFORE INSERT ON accounting.coa_account_hierarchy_nodes
FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_hierarchy_node_insert();
CREATE CONSTRAINT TRIGGER tr_coa_hierarchy_node_sources_required
AFTER INSERT ON accounting.coa_account_hierarchy_nodes DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_require_hierarchy_node_sources();
CREATE CONSTRAINT TRIGGER tr_coa_hierarchy_version_complete
AFTER INSERT ON accounting.coa_account_hierarchy_versions DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_require_complete_hierarchy_version();

DO $immutability$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['coa_account_groups','coa_account_hierarchy_versions','coa_account_hierarchy_nodes','coa_account_hierarchy_sources'] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_hierarchy_reject_mutation()','tr_'||t||'_immutable',t);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_hierarchy_reject_mutation()','tr_'||t||'_no_truncate',t);
    END LOOP;
END;
$immutability$;

REVOKE ALL ON TABLE accounting.coa_account_groups,accounting.coa_account_hierarchy_versions,
    accounting.coa_account_hierarchy_nodes,accounting.coa_account_hierarchy_sources FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_hierarchy_reject_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_hierarchy_version_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_hierarchy_node_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_require_hierarchy_node_sources() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_require_complete_hierarchy_version() FROM PUBLIC;

INSERT INTO accounting.coa_account_hierarchy_versions
    (hierarchy_version,source_ref,source_version,decision_ref,decision_version,version_reason)
VALUES (1,'MDG-ARCH-MASTER-001-V3.0.4',1,'COA-HIERARCHY-OWNER-APPROVAL-0043',1,
        'Canonical Stage 2 groups, parent relationships and account levels; Posting remains blocked.');

INSERT INTO accounting.coa_account_hierarchy_nodes
    (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
     parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
SELECT 1,s.account_code,r.account_id,s.account_group_code,s.canonical_level,
       s.parent_group_code,s.parent_account_code,s.parent_node_code,s.parent_node_kind,
       CASE WHEN EXISTS (SELECT 1 FROM _coa_stage2_hierarchy c WHERE c.parent_account_code=s.account_code)
            THEN FALSE ELSE d.postable END,
       CASE WHEN EXISTS (SELECT 1 FROM _coa_stage2_hierarchy c WHERE c.parent_account_code=s.account_code)
            THEN FALSE ELSE d.direct_posting_allowed END
  FROM _coa_stage2_hierarchy s
  JOIN accounting.coa_account_registry r ON r.account_code=s.account_code AND r.record_kind='ACCOUNT'
  JOIN accounting.coa_current_account_definitions d ON d.account_code=s.account_code
 WHERE s.canonical_level=2 ORDER BY s.account_code;

INSERT INTO accounting.coa_account_hierarchy_nodes
    (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
     parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
SELECT 1,s.account_code,r.account_id,s.account_group_code,s.canonical_level,
       s.parent_group_code,s.parent_account_code,s.parent_node_code,s.parent_node_kind,
       d.postable,d.direct_posting_allowed
  FROM _coa_stage2_hierarchy s
  JOIN accounting.coa_account_registry r ON r.account_code=s.account_code AND r.record_kind='ACCOUNT'
  JOIN accounting.coa_current_account_definitions d ON d.account_code=s.account_code
 WHERE s.canonical_level=3 ORDER BY s.account_code;

INSERT INTO accounting.coa_account_hierarchy_sources
    (hierarchy_version,account_code,attribute_name,source_kind,evidence_status,source_ref,source_version,
     source_locator,source_value,decision_ref,decision_version)
SELECT 1,s.account_code,'account_group_code','ARCHITECTURE','VERIFIED_SOURCE_FACT',
       'MDG-ARCH-MASTER-001-V3.0.4',1,s.architecture_section||' — group '||s.account_group_code,
       to_jsonb(s.account_group_code),NULL,NULL FROM _coa_stage2_hierarchy s;
INSERT INTO accounting.coa_account_hierarchy_sources
    (hierarchy_version,account_code,attribute_name,source_kind,evidence_status,source_ref,source_version,
     source_locator,source_value,decision_ref,decision_version)
SELECT 1,s.account_code,'canonical_level','ARCHITECTURE','VERIFIED_SOURCE_FACT',
       'MDG-ARCH-MASTER-001-V3.0.4',1,
       'C.1 — four-digit کل = level 2; six-digit معین = level 3; '||s.architecture_section,
       to_jsonb(s.canonical_level),NULL,NULL FROM _coa_stage2_hierarchy s;
INSERT INTO accounting.coa_account_hierarchy_sources
    (hierarchy_version,account_code,attribute_name,source_kind,evidence_status,source_ref,source_version,
     source_locator,source_value,decision_ref,decision_version)
SELECT 1,s.account_code,'parent_node_code',
       CASE s.parent_evidence_kind
           WHEN 'OWNER_DECISION' THEN 'OWNER_DECISION'
           WHEN 'WORKPAPER' THEN 'CONTROLLED_WORKPAPER'
           ELSE 'ARCHITECTURE' END,
       CASE s.parent_evidence_kind WHEN 'OWNER_DECISION' THEN 'OWNER_DECISION_REFERENCE' ELSE 'VERIFIED_SOURCE_FACT' END,
       CASE s.parent_evidence_kind WHEN 'OWNER_DECISION' THEN 'COA-HIERARCHY-OWNER-APPROVAL-0043'
            WHEN 'WORKPAPER' THEN 'WP06-7C-v0.4' ELSE 'MDG-ARCH-MASTER-001-V3.0.4' END,
       1,s.parent_evidence_locator,to_jsonb(s.parent_node_code),
       CASE WHEN s.parent_evidence_kind='OWNER_DECISION' THEN 'COA-HIERARCHY-OWNER-APPROVAL-0043' ELSE NULL END,
       CASE WHEN s.parent_evidence_kind='OWNER_DECISION' THEN 1 ELSE NULL END
  FROM _coa_stage2_hierarchy s;

INSERT INTO accounting.coa_account_decision_links(account_code,decision_ref,decision_version,link_basis)
SELECT account_code,'COA-HIERARCHY-OWNER-APPROVAL-0043',1,
       'Owner-confirmed Stage 2 parent relationship, 2026-12-24.'
  FROM _coa_stage2_hierarchy WHERE parent_evidence_kind='OWNER_DECISION';

CREATE VIEW accounting.coa_current_account_hierarchy_nodes AS
SELECT DISTINCT ON(account_code) * FROM accounting.coa_account_hierarchy_nodes
 ORDER BY account_code,hierarchy_version DESC;

CREATE VIEW accounting.coa_current_account_tree AS
SELECT g.group_code AS node_code,'GROUP'::text AS node_kind,
       NULL::varchar(6) AS account_code,NULL::uuid AS account_id,
       g.group_code AS account_group_code,1::smallint AS node_level,
       NULL::varchar(6) AS parent_node_code,NULL::varchar(6) AS parent_account_code,
       g.title_fa AS title_fa,NULL::text AS title_en,TRUE AS has_children,
       FALSE AS postable,FALSE AS direct_posting_allowed,
       NULL::text AS account_status,'BLOCKED'::text AS posting_eligibility
  FROM accounting.coa_account_groups g
UNION ALL
SELECT n.account_code,'ACCOUNT'::text,n.account_code,n.account_id,n.account_group_code,
       n.canonical_level,n.parent_node_code,n.parent_account_code,t.title_fa,t.title_en,
       EXISTS (SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child WHERE child.parent_account_code=n.account_code),
       CASE WHEN EXISTS (SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child WHERE child.parent_account_code=n.account_code)
            THEN FALSE ELSE n.postable END,
       CASE WHEN EXISTS (SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child WHERE child.parent_account_code=n.account_code)
            THEN FALSE ELSE n.direct_posting_allowed END,
       d.account_status,d.posting_eligibility
  FROM accounting.coa_current_account_hierarchy_nodes n
  JOIN accounting.coa_current_account_definitions d USING(account_code)
  JOIN accounting.coa_current_account_titles t USING(account_code);

COMMENT ON VIEW accounting.coa_current_account_tree IS
'Canonical versioned COA tree: six level-1 groups, four-digit level-2 totals, six-digit level-3 subsidiaries. Level-4 floating details are independent subledger dimensions and are not account-code nodes. Every account with children is non-postable.';
REVOKE ALL ON TABLE accounting.coa_current_account_hierarchy_nodes,accounting.coa_current_account_tree FROM PUBLIC;

DO $verification$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_groups)<>6
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_versions)<>1
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1)<>243
       OR (SELECT count(*) FROM accounting.coa_current_account_tree)<>87
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1 AND canonical_level=2)<>61
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1 AND canonical_level=3)<>20
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1 AND parent_node_kind='ACCOUNT')<>20
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1 AND attribute_name='parent_node_code'
            AND source_ref='COA-HIERARCHY-OWNER-APPROVAL-0043' AND decision_ref='COA-HIERARCHY-OWNER-APPROVAL-0043')<>17
       OR (SELECT count(*) FROM accounting.coa_current_account_tree WHERE node_kind='ACCOUNT' AND has_children
            AND postable IS FALSE AND direct_posting_allowed IS FALSE)<>7
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_tree
                   WHERE node_kind='ACCOUNT' AND (posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE)) THEN
        RAISE EXCEPTION 'Migration 0043 hierarchy seed, owner lineage, structural parents or fail-closed Posting verification failed.'
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
