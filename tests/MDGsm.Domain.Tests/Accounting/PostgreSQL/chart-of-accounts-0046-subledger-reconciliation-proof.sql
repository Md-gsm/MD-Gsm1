\set ON_ERROR_STOP on
DO $verification$
DECLARE
    v_contracts integer;
    v_current integer;
    v_missing integer;
BEGIN
    SELECT count(*) INTO v_contracts FROM accounting.coa_subledger_contract_versions;
    SELECT count(*) INTO v_current FROM accounting.coa_current_subledger_contracts;
    SELECT count(*) INTO v_missing
      FROM accounting.coa_account_registry r
      LEFT JOIN accounting.coa_current_subledger_contracts c USING (account_code)
     WHERE c.account_code IS NULL;

    IF v_contracts<>82 OR v_current<>82 OR v_missing<>0
       OR (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT')<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='PROHIBITED_IDENTIFIER' AND account_code='110809')<>1 THEN
        RAISE EXCEPTION 'COA 0046 must contain exactly one immutable ownership/reconciliation contract for each of the 82 registered identifiers.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_subledger_contracts
         WHERE posting_eligibility<>'BLOCKED'
            OR runtime_reconciliation_enabled IS TRUE
            OR gl_owner_module<>'ACCOUNTING'
    ) THEN
        RAISE EXCEPTION 'COA 0046 must never enable Posting or live reconciliation.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110809' AND contract_status='PROHIBITED'
           AND subledger_type='PROHIBITED_IDENTIFIER')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.coa_current_subledger_contracts WHERE account_code='2115') THEN
        RAISE EXCEPTION 'COA 0046 must preserve 110809 prohibition and never create 2115.';
    END IF;
END;
$verification$;

DO $cash_bank_psp$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code IN ('1101','1102')
           AND data_owner_module='TREASURY'
           AND contract_status='DEFINED_BLOCKED'
           AND gl_control_account_code=account_code
           AND cardinality(required_dimensions)>=3)<>2 THEN
        RAISE EXCEPTION 'Cash and Bank must have distinct Treasury-owned, dimensioned control contracts.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110302'
           AND data_owner_module='TREASURY'
           AND reconciliation_method='PSP_SYSTEM_PSP_BANK_THREE_WAY_NO_NETTING'
           AND contract_payload->'blocking_reasons' ? 'BANK_SIDE_MATCH_NOT_IMPLEMENTED'
           AND contract_payload->'required_source_evidence' ? 'PSP_SETTLEMENT_REPORT')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='1110' AND subledger_type='PHYSICAL_CASH_IN_TRANSIT')<>1 THEN
        RAISE EXCEPTION 'PSP must retain a separate three-way system/PSP/bank contract and never substitute physical cash in transit.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code IN ('110703','2107')
           AND data_owner_module='TREASURY'
           AND gl_control_account_code=account_code
           AND reconciliation_method IN ('OUTGOING_PAYMENT_AGING_AND_ALLOCATION','INCOMING_RECEIPT_AGING_AND_ALLOCATION'))<>2 THEN
        RAISE EXCEPTION 'Unallocated outgoing payment and incoming receipt must remain separately owned and reconciled.';
    END IF;
END;
$cash_bank_psp$;

DO $party_and_technician$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='1105'
           AND reconciliation_method='PARTY_INVOICE_ALLOCATION_TO_GL'
           AND data_owner_module='FINANCE_ARAP'
           AND gl_control_account_code='1105'
           AND required_dimensions @> ARRAY['PartyId','InvoiceId','AllocationId']::text[])<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='2101'
              AND reconciliation_method='SUPPLIER_PARTY_INVOICE_ALLOCATION_TO_GL'
              AND data_owner_module='FINANCE_ARAP'
              AND gl_control_account_code='2101'
              AND required_dimensions @> ARRAY['SupplierPartyId','InvoiceId','AllocationId']::text[])<>1 THEN
        RAISE EXCEPTION 'Customer AR and Supplier AP require Finance AR/AP Party × Invoice × Allocation subledger contracts.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110601'
           AND data_owner_module='FINANCE_ARAP'
           AND source_owner_module='REPAIR_OPERATIONS'
           AND reconciliation_method='TECHNICIAN_RECOVERY_CASE_TO_GL'
           AND contract_payload->'blocking_reasons' ? 'WAGE_DEDUCTION_IS_NOT_AN_AUTHORIZED_SUBSTITUTE')<>1 THEN
        RAISE EXCEPTION 'Technician receivable must tie to approved recovery cases and must not imply wage deduction.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='2108'
           AND data_owner_module='FINANCE_ARAP'
           AND source_owner_module='REPAIR_OPERATIONS'
           AND contract_payload->'blocking_reasons' ? 'PAYROLL_IS_A_SEPARATE_SUBLEDGER')<>1 THEN
        RAISE EXCEPTION 'Technician commission payable must remain distinct from payroll.';
    END IF;
END;
$party_and_technician$;

DO $inventory$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110801'
           AND data_owner_module='INVENTORY'
           AND reconciliation_method='INVENTORY_VALUATION_TO_110801_GL_CONTROL'
           AND gl_control_account_code='110801')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code IN ('110802','110803','110804','110805','110806')
              AND contract_status='CLASSIFICATION_ONLY'
              AND gl_control_account_code='110801'
              AND reconciliation_method='CLASSIFICATION_ROLLUP_TO_110801_ONLY')<>5 THEN
        RAISE EXCEPTION '110801 must be the sole Inventory GL control; 110802-110806 are classification-only rollups.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110808'
           AND reconciliation_method='SHORTAGE_COUNT_APPROVAL_AGE_AND_CLEARING'
           AND contract_payload->'blocking_reasons' ? 'NO_DOUBLE_COUNT_WITH_620201')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='2113'
              AND reconciliation_method='SURPLUS_COUNT_RECOUNT_AND_CLEARING'
              AND contract_payload->'blocking_reasons' ? 'SEPARATE_FROM_110808_2104_AND_620201')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code='620201' AND contract_status='INACTIVE')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code='2104' AND subledger_type='NEGATIVE_INVENTORY_PROVISIONAL_CLEARING')<>1 THEN
        RAISE EXCEPTION 'Shortage, surplus and negative-stock provisional clearing must remain distinct and aged.';
    END IF;
END;
$inventory$;

DO $tax_prepaid_opening$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='110701'
           AND contract_payload->'blocking_reasons' ? 'TAX_MODE_ZERO_BLOCKS_ALL_TAX_LINES')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code IN ('1109','2109')
              AND contract_payload->'blocking_reasons' ? 'TAX_MODE_ZERO_BLOCKS_TAX_LINES')<>2
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code='110701' AND reconciliation_method='PURCHASE_TAX_LINE_TO_TAX_MATRIX_AND_GL')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code='1109' AND reconciliation_method='PURCHASE_TAX_MATRIX_TO_GL')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code='2109' AND reconciliation_method='OUTPUT_TAX_MATRIX_TO_GL')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='110702'
              AND reconciliation_method='PREPAID_BENEFIT_SCHEDULE_TO_GL'
              AND contract_payload->'blocking_reasons' ? 'PAYMENT_TIMING_ALONE_DOES_NOT_CREATE_PREPAID_ASSET')<>1 THEN
        RAISE EXCEPTION 'TaxMode=0 must block tax lines; prepayments require evidence of a future economic benefit.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='3199'
           AND reconciliation_method='OPENING_TRIAL_BALANCE_TO_GL_APPROVAL_AND_CLEARING'
           AND contract_payload->'blocking_reasons' ? 'TEMPORARY_CONTROL_NOT_EQUITY_OR_INCOME')<>1 THEN
        RAISE EXCEPTION '3199 must remain a temporary evidence-backed opening control, never equity or income.';
    END IF;
END;
$tax_prepaid_opening$;

DO $special_conflicts$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code IN ('110401','110402','110403','110404')
           AND contract_status='PARTIALLY_RESOLVED_BLOCKED'
           AND decision_ref='OWN-7C-004-R1'
           AND runtime_reconciliation_enabled IS FALSE)<>4 THEN
        RAISE EXCEPTION 'Cheque account roles may not close their unresolved lifecycle transition crosswalk.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code='2111'
           AND reconciliation_method='TRADE_IN_TWO_DOCUMENT_TIEOUT_NO_NETTING'
           AND contract_payload->'blocking_reasons' ? 'NO_NETTING_WITH_110803_INVENTORY')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='110803' AND contract_status='CLASSIFICATION_ONLY'
              AND gl_control_account_code='110801')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code IN ('2102','2106','110602','110807','620201','6204','6205')
           AND contract_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code='2114' AND contract_status='DESIGN_ONLY'
              AND posting_eligibility='BLOCKED')<>1
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code IN ('4107','5106') AND contract_status='DESIGN_ONLY')<>2
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts
            WHERE account_code IN ('4201','4202','4203') AND contract_status='DRAFT')<>3 THEN
        RAISE EXCEPTION 'Step 4 lifecycle/design-only/Draft boundaries must remain intact.';
    END IF;
END;
$special_conflicts$;

DO $lineage_and_immutability$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_current_subledger_contracts
         WHERE account_code IN ('1104','1106','1107','1108')
           AND source_ref='COA-HEADERS-OWNER-DECISION-002'
           AND decision_ref='COA-HEADERS-OWNER-DECISION-002')<>4 THEN
        RAISE EXCEPTION 'Four additional COA header contracts must retain their exact header-owner decision source.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_subledger_contracts c
          LEFT JOIN accounting.coa_decision_evidence s
            ON s.decision_ref=c.source_ref AND s.decision_version=c.source_version
          LEFT JOIN accounting.coa_decision_evidence d
            ON d.decision_ref=c.decision_ref AND d.decision_version=c.decision_version
         WHERE s.decision_ref IS NULL
            OR (c.decision_ref IS NOT NULL AND d.decision_ref IS NULL)
    ) THEN
        RAISE EXCEPTION 'Every contract must retain its source and optional owner-decision foreign-key lineage.';
    END IF;

    BEGIN
        UPDATE accounting.coa_subledger_contract_versions
           SET runtime_reconciliation_enabled=true
         WHERE account_code='1101' AND contract_version=1;
        RAISE EXCEPTION 'COA 0046 accepted UPDATE to immutable contract.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        DELETE FROM accounting.coa_subledger_contract_versions
         WHERE account_code='1101' AND contract_version=1;
        RAISE EXCEPTION 'COA 0046 accepted DELETE from immutable contract.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$lineage_and_immutability$;

DO $truncate_guard$
BEGIN
    BEGIN
        EXECUTE 'TRUNCATE accounting.coa_subledger_contract_versions';
        RAISE EXCEPTION 'COA 0046 accepted TRUNCATE of immutable contracts.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$truncate_guard$;
