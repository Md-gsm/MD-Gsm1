\set ON_ERROR_STOP on
BEGIN;
DO $proof$
DECLARE v_owner_edges integer;
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_groups)<>6
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_tree)<>87
       OR (SELECT count(*) FROM accounting.coa_current_account_tree WHERE node_kind='GROUP')<>6
       OR (SELECT count(*) FROM accounting.coa_current_account_tree WHERE node_kind='ACCOUNT')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_hierarchy_nodes WHERE canonical_level=2)<>61
       OR (SELECT count(*) FROM accounting.coa_current_account_hierarchy_nodes WHERE canonical_level=3)<>20 THEN
        RAISE EXCEPTION 'COA 0043 expected six groups, 81 accounts, 61 totals, 20 subsidiaries and 87 tree nodes.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM (VALUES
            ('1','دارایی‌ها','C.2',30),('2','بدهی‌ها','C.3',14),('3','حقوق مالکانه','C.4',6),
            ('4','درآمد و کاهنده درآمد','C.5',10),('5','بهای تمام‌شده','C.6',6),('6','هزینه‌ها','C.6',15)
        ) expected(group_code,title_fa,section_code,account_count)
        LEFT JOIN accounting.coa_account_groups g ON g.group_code=expected.group_code
          AND g.title_fa=expected.title_fa AND g.architecture_section=expected.section_code
        LEFT JOIN (
            SELECT account_group_code,count(*)::integer AS cnt FROM accounting.coa_account_hierarchy_nodes
             WHERE hierarchy_version=1 GROUP BY account_group_code
        ) c ON c.account_group_code=expected.group_code
        WHERE g.group_code IS NULL OR c.cnt IS DISTINCT FROM expected.account_count
    ) THEN RAISE EXCEPTION 'COA Stage 2 group title/source/account distribution differs from the accepted six groups.'; END IF;
    IF EXISTS (
        SELECT 1 FROM (VALUES
            ('110302','1103'),
            ('110401','1104'),('110402','1104'),('110403','1104'),('110404','1104'),
            ('110601','1106'),('110602','1106'),
            ('110701','1107'),('110702','1107'),('110703','1107'),
            ('110801','1108'),('110802','1108'),('110803','1108'),('110804','1108'),
            ('110805','1108'),('110806','1108'),('110807','1108'),('110808','1108'),
            ('610801','6108'),('620201','6202')
        ) expected(child,parent)
        LEFT JOIN accounting.coa_account_hierarchy_nodes n ON n.hierarchy_version=1
          AND n.account_code=expected.child AND n.parent_account_code=expected.parent AND n.parent_node_kind='ACCOUNT'
        WHERE n.account_code IS NULL
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_hierarchy_nodes n
         WHERE n.hierarchy_version=1 AND n.parent_node_kind='ACCOUNT'
           AND (n.account_code,n.parent_account_code) NOT IN (
              ('110302','1103'),
              ('110401','1104'),('110402','1104'),('110403','1104'),('110404','1104'),
              ('110601','1106'),('110602','1106'),
              ('110701','1107'),('110702','1107'),('110703','1107'),
              ('110801','1108'),('110802','1108'),('110803','1108'),('110804','1108'),
              ('110805','1108'),('110806','1108'),('110807','1108'),('110808','1108'),
              ('610801','6108'),('620201','6202')
           )
    ) THEN RAISE EXCEPTION 'COA Stage 2 parent map contains an unsupported, missing or mismatched relationship.'; END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_tree WHERE node_kind='ACCOUNT' AND has_children)<>7
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_tree WHERE node_kind='ACCOUNT' AND has_children
                   AND (postable IS DISTINCT FROM FALSE OR direct_posting_allowed IS DISTINCT FROM FALSE))
       OR EXISTS (
            SELECT 1 FROM accounting.coa_current_account_tree child
            JOIN accounting.coa_current_account_tree parent ON parent.node_code=child.parent_node_code
            WHERE child.node_kind='ACCOUNT'
              AND (parent.account_group_code<>child.account_group_code OR parent.node_level<>child.node_level-1)
       ) THEN
        RAISE EXCEPTION 'A parent must be same-group, exactly one level above and explicitly non-postable.';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1
         AND attribute_name='account_group_code' AND source_ref='MDG-ARCH-MASTER-001-V3.0.4'
         AND source_kind='ARCHITECTURE' AND evidence_status='VERIFIED_SOURCE_FACT')<>81
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1
         AND attribute_name='canonical_level' AND source_ref='MDG-ARCH-MASTER-001-V3.0.4'
         AND source_kind='ARCHITECTURE' AND evidence_status='VERIFIED_SOURCE_FACT')<>81
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1
         AND attribute_name='parent_node_code' AND source_ref='WP06-7C-v0.4'
         AND source_kind='CONTROLLED_WORKPAPER' AND evidence_status='VERIFIED_SOURCE_FACT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1
         AND attribute_name='parent_node_code' AND source_ref='MDG-ARCH-MASTER-001-V3.0.4'
         AND source_kind='ARCHITECTURE' AND evidence_status='VERIFIED_SOURCE_FACT')<>61 THEN
        RAISE EXCEPTION 'Stage 2 hierarchy source lineage does not retain architecture and 7C facts.';
    END IF;
    SELECT count(*) INTO v_owner_edges FROM accounting.coa_account_hierarchy_sources
     WHERE hierarchy_version=1 AND attribute_name='parent_node_code'
       AND source_ref='COA-HIERARCHY-OWNER-APPROVAL-0043'
       AND evidence_status='OWNER_DECISION_REFERENCE'
       AND decision_ref='COA-HIERARCHY-OWNER-APPROVAL-0043' AND decision_version=1;
    IF v_owner_edges<>17 THEN RAISE EXCEPTION 'Expected 17 owner-approved parent edges; found %.',v_owner_edges; END IF;
    IF (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes WHERE hierarchy_version=1
         AND account_code IN ('1104','1106','1107','1108') AND canonical_level=2
         AND parent_group_code='1' AND postable IS FALSE AND direct_posting_allowed IS FALSE)<>4 THEN
        RAISE EXCEPTION 'The four approved asset headers must remain non-postable structural parents.';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='ACTIVE')<>81
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='INACTIVE')<>7
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='DRAFT')<>3
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE parent_account_code IS NOT NULL)<>3
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions WHERE posting_eligibility<>'BLOCKED'
                  OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR (SELECT count(*) FROM accounting.coa_account_registry WHERE account_code='110809'
            AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1 THEN
        RAISE EXCEPTION 'COA Stage 2 changed Stage 1 history, current lifecycle activation or Posting gates.';
    END IF;
END;
$proof$;

DO $cycle_rejection$
BEGIN
    INSERT INTO accounting.coa_account_hierarchy_versions
        (hierarchy_version,source_ref,source_version,decision_ref,decision_version,version_reason)
    VALUES (2,'MDG-ARCH-MASTER-001-V3.0.4',1,'COA-HIERARCHY-OWNER-APPROVAL-0043',1,'Negative proof only.');
    BEGIN
        INSERT INTO accounting.coa_account_hierarchy_nodes
            (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
             parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
        SELECT 2,n.account_code,n.account_id,n.account_group_code,3,NULL,n.account_code,n.account_code,'ACCOUNT',FALSE,FALSE
          FROM accounting.coa_current_account_hierarchy_nodes n WHERE n.account_code='110302';
        RAISE EXCEPTION 'COA_STAGE2_CYCLE_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$cycle_rejection$;

DO $cross_group_rejection$
BEGIN
    BEGIN
        INSERT INTO accounting.coa_account_hierarchy_nodes
            (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
             parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
        SELECT 2,'2101',r.account_id,'2',2,'2',NULL,'2','GROUP',FALSE,FALSE
          FROM accounting.coa_account_registry r WHERE r.account_code='2101';
        INSERT INTO accounting.coa_account_hierarchy_nodes
            (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
             parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
        SELECT 2,'110401',r.account_id,'1',3,NULL,'2101','2101','ACCOUNT',FALSE,FALSE
          FROM accounting.coa_account_registry r WHERE r.account_code='110401';
        RAISE EXCEPTION 'COA_STAGE2_CROSS_GROUP_PARENT_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$cross_group_rejection$;

DO $parent_posting_rejection$
BEGIN
    BEGIN
        INSERT INTO accounting.coa_account_hierarchy_nodes
            (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
             parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
        SELECT 2,'1104',r.account_id,'1',2,'1',NULL,'1','GROUP',TRUE,TRUE
          FROM accounting.coa_account_registry r WHERE r.account_code='1104';
        INSERT INTO accounting.coa_account_hierarchy_nodes
            (hierarchy_version,account_code,account_id,account_group_code,canonical_level,
             parent_group_code,parent_account_code,parent_node_code,parent_node_kind,postable,direct_posting_allowed)
        SELECT 2,'110401',r.account_id,'1',3,NULL,'1104','1104','ACCOUNT',FALSE,FALSE
          FROM accounting.coa_account_registry r WHERE r.account_code='110401';
        RAISE EXCEPTION 'COA_STAGE2_PARENT_DIRECT_POSTING_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$parent_posting_rejection$;

DO $immutability$
BEGIN
    BEGIN
        UPDATE accounting.coa_account_hierarchy_nodes SET postable=TRUE WHERE hierarchy_version=1 AND account_code='1104';
        RAISE EXCEPTION 'COA_STAGE2_HIERARCHY_MUTATION_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    BEGIN
        DELETE FROM accounting.coa_account_hierarchy_sources WHERE hierarchy_version=1 AND account_code='1104';
        RAISE EXCEPTION 'COA_STAGE2_SOURCE_DELETE_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    BEGIN
        UPDATE accounting.coa_account_groups SET title_fa='تغییر غیرمجاز' WHERE group_code='1';
        RAISE EXCEPTION 'COA_STAGE2_GROUP_MUTATION_WAS_NOT_REJECTED' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$immutability$;
ROLLBACK;
SELECT 'PASS: COA 0043 six groups, 81 accounts, 61 level-2 totals, 20 level-3 subsidiaries, 20 exact parent edges, 17 owner-approved links, immutable evidence and hierarchy guards.' AS result;
