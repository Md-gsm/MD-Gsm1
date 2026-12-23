-- Migration 0040: append the owner-approved design attributes for COA 5106 only.
-- Design-only metadata; account lifecycle remains UNRESOLVED and all Posting remains blocked.
-- PostgreSQL normal_balance uses the schema's canonical enum tokens (DEBIT/CREDIT/EITHER).

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0040 requires the complete Accounting COA 0037-0039 schema.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions
         WHERE account_code='5106' AND definition_version=2)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE account_code='5106')<>2 THEN
        RAISE EXCEPTION 'Migration 0040 requires exactly the verified v1/v2 baseline for account 5106.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions
                WHERE account_code='5106' AND definition_version=2
                  AND (account_status<>'UNRESOLVED'
                    OR canonical_status<>'DESIGN_ONLY'
                    OR release_scope<>'UNASSIGNED'
                    OR posting_eligibility<>'BLOCKED'
                    OR postable IS TRUE
                    OR direct_posting_allowed IS TRUE
                    OR effective_from IS NOT NULL OR effective_to IS NOT NULL)) THEN
        -- Registry disposition is stored separately from definition attributes.
        RAISE EXCEPTION 'Migration 0040 found an unexpected lifecycle/canonical baseline for account 5106.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_definition_sources
                WHERE account_code='5106' AND definition_version=3)
       OR EXISTS (SELECT 1 FROM accounting.coa_decision_evidence
                   WHERE decision_ref='COA-5106-NATURE-OWNER-DECISION-002')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_decision_links
                   WHERE account_code='5106' AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002') THEN
        RAISE EXCEPTION 'Migration 0040 evidence or v3 lineage already exists; refusing a partial or ambiguous apply.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-5106-NATURE-OWNER-DECISION-002',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002_v0.1.md',
     '1e71b55daa338e6d60a6f007b59f6294bcdd7baf8fc55302986db20e53ad9bc9',
     '5cff17a049894687faecc6e8a4ea3866840a93bf',
     '§3, first bullet — Nature=Expense and NormalBalance=Debit accepted at design level only');

INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
SELECT d.account_code,3,d.canonical_title_fa,d.canonical_title_en,d.parent_account_code,
       d.canonical_level,d.account_class,'Expense','DEBIT',d.postable,d.direct_posting_allowed,
       d.subledger_contract,d.tax_mode_constraint,d.effective_from,d.effective_to,
       d.canonical_status,d.release_scope,'BLOCKED',
       'Migration 0040: owner-approved design attributes only; account remains unresolved and non-postable.',
       d.account_status
  FROM accounting.coa_current_account_definitions d
 WHERE d.account_code='5106' AND d.definition_version=2;

INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
VALUES
    ('5106',3,'nature','OWNER_DECISION','OWNER_DECISION_REFERENCE',
     'COA-5106-NATURE-OWNER-DECISION-002',1,'Owner decision addendum 002 §3, first bullet',
     '"Expense"'::jsonb,'COA-5106-NATURE-OWNER-DECISION-002',1),
    ('5106',3,'normal_balance','OWNER_DECISION','OWNER_DECISION_REFERENCE',
     'COA-5106-NATURE-OWNER-DECISION-002',1,'Owner decision addendum 002 §3, first bullet',
     '"DEBIT"'::jsonb,'COA-5106-NATURE-OWNER-DECISION-002',1),
    ('5106',3,'account_status','CONTROLLED_WORKPAPER','UNRESOLVED',
     'COA-STATUS-0039-RESERVATION',1,'Migration 0039 lifecycle status preserved unchanged',
     '"UNRESOLVED"'::jsonb,NULL,NULL);

INSERT INTO accounting.coa_account_decision_links
    (account_code,decision_ref,decision_version,link_basis)
VALUES
    ('5106','COA-5106-NATURE-OWNER-DECISION-002',1,
     'Owner-approved Expense/Debit design attributes only; no effective date or Posting authorization.');

CREATE OR REPLACE FUNCTION accounting.coa_require_5106_design_attribute_evidence()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    IF NEW.account_code='5106' AND (NEW.nature IS NOT NULL OR NEW.normal_balance IS NOT NULL) THEN
        IF NEW.nature IS DISTINCT FROM 'Expense'
           OR NEW.normal_balance IS DISTINCT FROM 'DEBIT'
           OR NEW.account_status IS DISTINCT FROM 'UNRESOLVED'
           OR NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='nature'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1
                  AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.nature)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
           )
           OR NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='normal_balance'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1
                  AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.normal_balance)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
           )
           OR NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='account_status'
                  AND s.source_kind='CONTROLLED_WORKPAPER'
                  AND s.evidence_status='UNRESOLVED'
                  AND s.source_ref='COA-STATUS-0039-RESERVATION'
                  AND s.source_version=1
                  AND s.source_value=to_jsonb(NEW.account_status)
                  AND s.evidence_status='UNRESOLVED'
                  AND s.decision_ref IS NULL
           ) THEN
            RAISE EXCEPTION 'COA 5106 design attributes require exact owner evidence for Expense/Debit and preserved UNRESOLVED status.'
                USING ERRCODE='23514';
        END IF;
        IF NEW.canonical_status<>'DESIGN_ONLY'
           OR NEW.release_scope<>'UNASSIGNED'
           OR NEW.posting_eligibility<>'BLOCKED'
           OR NEW.postable IS TRUE
           OR NEW.direct_posting_allowed IS TRUE
           OR NEW.effective_from IS NOT NULL
           OR NEW.effective_to IS NOT NULL THEN
            RAISE EXCEPTION 'COA 5106 design attributes must remain DESIGN_ONLY, unassigned, blocked and without effective dates.'
                USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS tr_coa_5106_design_attribute_evidence
    ON accounting.coa_account_definitions;
CREATE CONSTRAINT TRIGGER tr_coa_5106_design_attribute_evidence
AFTER INSERT ON accounting.coa_account_definitions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION accounting.coa_require_5106_design_attribute_evidence();

DO $verification$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_definitions
         WHERE account_code='5106' AND definition_version=3)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_history
            WHERE account_code='5106' AND definition_version=3)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3)<>3
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3 AND attribute_name='nature'
              AND source_kind='OWNER_DECISION' AND evidence_status='OWNER_DECISION_REFERENCE'
              AND source_ref='COA-5106-NATURE-OWNER-DECISION-002' AND source_version=1
              AND source_value='"Expense"'::jsonb AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002' AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3 AND attribute_name='normal_balance'
              AND source_kind='OWNER_DECISION' AND evidence_status='OWNER_DECISION_REFERENCE'
              AND source_ref='COA-5106-NATURE-OWNER-DECISION-002' AND source_version=1
              AND source_value='"DEBIT"'::jsonb AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002' AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=3 AND attribute_name='account_status'
              AND source_kind='CONTROLLED_WORKPAPER' AND evidence_status='UNRESOLVED'
              AND source_ref='COA-STATUS-0039-RESERVATION' AND source_version=1
              AND source_value='"UNRESOLVED"'::jsonb AND decision_ref IS NULL AND decision_version IS NULL)<>1
       OR (SELECT count(*) FROM accounting.coa_account_decision_links
            WHERE account_code='5106' AND decision_ref='COA-5106-NATURE-OWNER-DECISION-002' AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='5106' AND definition_version=3
              AND nature='Expense' AND normal_balance='DEBIT'
              AND account_status='UNRESOLVED'
              AND canonical_status='DESIGN_ONLY'
              AND release_scope='UNASSIGNED'
              AND posting_eligibility='BLOCKED'
              AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE
              AND effective_from IS NULL AND effective_to IS NULL
              AND canonical_title_fa IS NULL AND canonical_title_en IS NULL
              AND parent_account_code IS NULL AND canonical_level IS NULL
              AND account_class IS NULL AND subledger_contract IS NULL
              AND tax_mode_constraint IS NULL)<>1 THEN
        RAISE EXCEPTION 'Migration 0040 failed the bounded COA 5106 design-only verification.'
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
