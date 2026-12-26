\set ON_ERROR_STOP on
DO $verification$
DECLARE
    v_contracts integer;
    v_mappings integer;
    v_view_rows integer;
BEGIN
    SELECT count(*) INTO v_contracts
      FROM accounting.coa_sensitive_conflict_contracts;
    SELECT count(*) INTO v_mappings
      FROM accounting.coa_sensitive_conflict_contract_accounts;
    SELECT count(*) INTO v_view_rows
      FROM accounting.coa_current_sensitive_conflict_contracts;

    IF v_contracts<>8 OR v_mappings<>24 OR v_view_rows<>8 THEN
        RAISE EXCEPTION 'COA 0045 contract coverage failed: contracts %, mappings %, view rows %.',
            v_contracts,v_mappings,v_view_rows;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_sensitive_conflict_contracts c
          LEFT JOIN accounting.coa_sensitive_conflict_contract_accounts a
            USING (contract_code,contract_version)
         GROUP BY c.contract_code,c.contract_version,c.contract_payload
        HAVING count(a.account_code)<>jsonb_array_length(c.contract_payload->'account_codes')
    ) THEN
        RAISE EXCEPTION 'Every Stage 4 contract must map its full account scope exactly once.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_sensitive_conflict_contracts
         WHERE posting_eligibility<>'BLOCKED' OR mapped_account_count=0
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'COA 0045 changed the global no-Posting boundary.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='ACTIVE')<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code IN ('4201','4202','4203') AND definition_version=2 AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='620201' AND definition_version=2 AND account_status='INACTIVE')<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='2114' AND definition_version=2 AND account_status='UNRESOLVED')<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='5106' AND definition_version=4
              AND nature='Expense' AND normal_balance='DEBIT'
              AND canonical_status='DESIGN_ONLY' AND account_status='UNRESOLVED')<>1 THEN
        RAISE EXCEPTION 'COA 0045 changed the owner-approved Draft, inactive, service-accrual or 5106 design-only state.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_sensitive_conflict_contract_accounts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')<>4
       OR (SELECT count(*) FROM accounting.coa_sensitive_conflict_contract_accounts
            WHERE contract_code='COA-S4-EQUITY-3101-3105')<>5
       OR (SELECT count(*) FROM accounting.coa_sensitive_conflict_contract_accounts
            WHERE contract_code='COA-S4-CONTRA-REVENUE-4201-4203')<>3 THEN
        RAISE EXCEPTION 'Cheque, equity or contra-revenue scope does not match the approved account ranges.';
    END IF;

    IF (SELECT contract_payload->>'candidate_account_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CUSTOMER-REFUND-2115')<>'2115'
       OR (SELECT contract_payload->>'refund_account_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CUSTOMER-REFUND-2115') IS NOT NULL
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_titles WHERE account_code='2115') THEN
        RAISE EXCEPTION 'COA 0045 must preserve 2115 as an uncreated candidate and must not invent a refund GL account.';
    END IF;

    IF (SELECT contract_payload->>'2107_role'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CUSTOMER-REFUND-2115')<>
       'UNALLOCATED_INCOMING_RECEIPTS_NOT_REFUND_PAYABLE' THEN
        RAISE EXCEPTION '2107 must remain unallocated incoming receipts, never Refund Payable.';
    END IF;

    IF (SELECT contract_payload->'roles'->>'4107'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-ROUNDING-4107-5106')<>'ROUNDING_GAIN'
       OR (SELECT contract_payload->'roles'->>'5106'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-ROUNDING-4107-5106')<>'ROUNDING_LOSS'
       OR (SELECT count(*) FROM accounting.coa_sensitive_conflict_contract_accounts
            WHERE contract_code='COA-S4-ROUNDING-4107-5106')<>2 THEN
        RAISE EXCEPTION 'Rounding gain/loss roles must remain separate and non-nettable.';
    END IF;

    IF (SELECT contract_payload->'roles'->>'110803'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-TRADEIN-110803-2111')<>
       'USED_DEVICE_TRADE_IN_INVENTORY_SUBLEDGER_CLASSIFICATION'
       OR (SELECT contract_payload->'roles'->>'2111'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-TRADEIN-110803-2111')<>'TRADE_IN_VENDOR_PAYABLE'
       OR NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-TRADEIN-110803-2111') ? 'net or offset 110803 inventory against 2111 vendor payable') THEN
        RAISE EXCEPTION 'Trade-In inventory and vendor payable must remain separate with no netting.';
    END IF;

    IF NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-INVENTORY-SHORTAGE-110808-620201')
          ? 'record the same shortage in both 110808 and 620201')
       OR (SELECT contract_payload->'roles'->>'620201'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-INVENTORY-SHORTAGE-110808-620201')<>
       'INACTIVE_HISTORICAL_SUBACCOUNT_UNDER_REVIEW' THEN
        RAISE EXCEPTION '110808 and 620201 must not represent the same shortage twice.';
    END IF;

    IF (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-FE20-2114')<>'FE-20'
       OR (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CUSTOMER-REFUND-2115')<>'FE-12'
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code='2114' AND event_code='FE-20' AND disposition='DESIGN_ONLY')<>1
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code='2107' AND event_code='FE-12' AND disposition='FORBIDDEN_FOR_REFUND_PAYABLE')<>1
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-FE20-2114')<>'FE-20'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CUSTOMER-REFUND-2115')<>'FE-12'
       OR (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CONTRA-REVENUE-4201-4203')<>'FE-13'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CONTRA-REVENUE-4201-4203')<>'FE-13'
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code IN ('4201','4202','4203') AND event_code='FE-13' AND disposition='UNRESOLVED')<>3
       OR NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-FE20-2114')
          ? 'purchase order alone')
       OR NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-FE20-2114')
          ? 'physical goods receipt or goods GRNI') THEN
        RAISE EXCEPTION 'FE-20 must reject PO-only and goods-GRNI crossover into 2114.';
    END IF;
END;
$verification$;

DO $equity_and_contra$
BEGIN
    IF (SELECT contract_payload->'roles'->>'3101'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-EQUITY-3101-3105')<>'OWNER_CAPITAL'
       OR (SELECT contract_payload->'roles'->>'3105'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-EQUITY-3101-3105')<>'TITLE_ONLY_PRIOR_PERIOD_ADJUSTMENTS_UNRESOLVED'
       OR (SELECT account_role FROM accounting.coa_sensitive_conflict_contract_accounts
            WHERE contract_code='COA-S4-EQUITY-3101-3105' AND account_code='3105')<>
          'TITLE_ONLY_PRIOR_PERIOD_ADJUSTMENTS_UNRESOLVED'
       OR NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-EQUITY-3101-3105')
          ? 'apply Stage 1 proposed NormalBalance values as approved values') THEN
        RAISE EXCEPTION 'Equity roles or unresolved NormalBalance guard changed.';
    END IF;

    IF (SELECT contract_payload->'roles'->>'4201'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CONTRA-REVENUE-4201-4203')<>'SALES_RETURNS'
       OR NOT ((SELECT contract_payload->'forbidden_conditions'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CONTRA-REVENUE-4201-4203')
          ? 'invent or infer ReasonCode') THEN
        RAISE EXCEPTION 'Contra-revenue role or Draft ReasonCode guard changed.';
    END IF;

    IF (SELECT contract_status FROM accounting.coa_sensitive_conflict_contracts
          WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')<>'PARTIALLY_RESOLVED_BLOCKED'
       OR (SELECT contract_payload->>'transition_status'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')<>'PROPOSED_NOT_SOURCE_VERIFIED'
       OR jsonb_array_length((SELECT contract_payload->'candidate_lifecycle'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404'))<>3
       OR NOT ((SELECT contract_payload->'reconciliation_requirements'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')
          ? 'returned cheque restores the original receivable at most once') THEN
        RAISE EXCEPTION 'Cheque lifecycle transitions or once-only receivable restoration guard changed.';
    END IF;
END;
$equity_and_contra$;

DO $immutability$
BEGIN
    BEGIN
        UPDATE accounting.coa_sensitive_conflict_contracts
           SET contract_status='POLICY_DEFINED_BLOCKED'
         WHERE contract_code='COA-S4-FE20-2114';
        RAISE EXCEPTION 'COA 0045 accepted mutation of an immutable contract.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.coa_sensitive_conflict_contract_accounts
         WHERE contract_code='COA-S4-FE20-2114' AND account_code='2114';
        RAISE EXCEPTION 'COA 0045 accepted deletion of an immutable contract-account mapping.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$immutability$;

DO $fail_closed$
BEGIN
    BEGIN
        INSERT INTO accounting.coa_sensitive_conflict_contract_accounts
            (contract_code,contract_version,account_code,account_role)
        VALUES ('COA-S4-CUSTOMER-REFUND-2115',1,'2115','UNAPPROVED_REFUND_ACCOUNT');
        RAISE EXCEPTION 'COA 0045 accepted an unregistered candidate account in a sensitive contract.';
    EXCEPTION WHEN check_violation OR foreign_key_violation THEN
        NULL;
    END;
END;
$fail_closed$;

DO $lineage$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM accounting.coa_sensitive_conflict_contracts c
          LEFT JOIN accounting.coa_decision_evidence s
            ON s.decision_ref=c.source_ref AND s.decision_version=c.source_version
          LEFT JOIN accounting.coa_decision_evidence d
            ON d.decision_ref=c.decision_ref AND d.decision_version=c.decision_version
         WHERE s.decision_ref IS NULL OR d.decision_ref IS NULL
    ) THEN
        RAISE EXCEPTION 'Every Stage 4 contract must retain exact source and owner-decision lineage.';
    END IF;
END;
$lineage$;

DO $event_links$
BEGIN
    IF (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')<>'FE-14'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-CHEQUE-CYCLE-110401-110404')<>'FE-14'
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code IN ('110401','110402','110403','110404')
              AND event_code='FE-14' AND disposition='UNRESOLVED')<>4 THEN
        RAISE EXCEPTION 'FE-14 cheque roles must be source-linked while all four account crosswalks remain unresolved.';
    END IF;

    IF (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-EQUITY-3101-3105')<>'FE-38'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-EQUITY-3101-3105')<>'FE-38' THEN
        RAISE EXCEPTION '3101-3105 unresolved equity scope must retain its blocked FE-38 event identity.';
    END IF;

    IF (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-TRADEIN-110803-2111')<>'FE-21'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-TRADEIN-110803-2111')<>'FE-21' THEN
        RAISE EXCEPTION 'Trade-In 110803/2111 contract must retain its blocked FE-21 event identity.';
    END IF;

    IF (SELECT financial_event_code
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-INVENTORY-SHORTAGE-110808-620201')<>'FE-16'
       OR (SELECT contract_payload->>'financial_event_code'
          FROM accounting.coa_sensitive_conflict_contracts
         WHERE contract_code='COA-S4-INVENTORY-SHORTAGE-110808-620201')<>'FE-16' THEN
        RAISE EXCEPTION 'Inventory shortage 110808/620201 contract must retain its blocked FE-16 event identity.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events
         WHERE event_code IN ('FE-14','FE-16','FE-21','FE-38') AND disposition='POSTING_BLOCKED')<>4 THEN
        RAISE EXCEPTION 'FE-14, FE-16, FE-21 and FE-38 must all remain globally posting-blocked.';
    END IF;
END;
$event_links$;

