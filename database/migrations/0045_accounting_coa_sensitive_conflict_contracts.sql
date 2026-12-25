-- Migration 0045: immutable, evidence-linked contracts for sensitive COA conflicts.
-- Stage 4 records decision boundaries and operational conditions; it does not
-- activate accounts, create Journal/Posting rules, or grant Posting eligibility.

DO $preflight$
DECLARE
    v_required_accounts integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.coa_current_account_titles') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.coa_event_account_dispositions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0045 requires the complete COA 0037-0044 evidence and hierarchy schema.'
            USING ERRCODE='55000';
    END IF;

    IF to_regclass('accounting.coa_sensitive_conflict_contracts') IS NOT NULL
       OR to_regclass('accounting.coa_sensitive_conflict_contract_accounts') IS NOT NULL
       OR to_regclass('accounting.coa_current_sensitive_conflict_contracts') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0045 contract objects already exist; refusing ambiguous partial apply.'
            USING ERRCODE='23505';
    END IF;

    SELECT count(*) INTO v_required_accounts
      FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT'
       AND account_code = ANY (ARRAY[
         '2101','2103','2114','4107','5106',
         '3101','3102','3103','3104','3105',
         '4201','4202','4203',
         '110401','110402','110403','110404',
         '110801','110803','2111','110808','620201','2107'
       ]::varchar[]);

    IF v_required_accounts<>23
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code IN ('4201','4202','4203') AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='620201' AND account_status='INACTIVE')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='2114' AND account_status='UNRESOLVED')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='5106' AND definition_version=4
              AND nature='Expense' AND normal_balance='DEBIT'
              AND canonical_status='DESIGN_ONLY' AND account_status='UNRESOLVED'
              AND posting_eligibility='BLOCKED'
              AND postable IS FALSE AND direct_posting_allowed IS FALSE)<>1
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_titles WHERE account_code='2115')
       OR (SELECT count(*) FROM accounting.coa_financial_events
            WHERE event_code IN ('FE-12','FE-14','FE-16','FE-20','FE-21','FE-38') AND disposition='POSTING_BLOCKED')<>6
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code IN ('110401','110402','110403','110404') AND event_code='FE-14' AND disposition='UNRESOLVED')<>4
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code='2114' AND event_code='FE-20' AND disposition='DESIGN_ONLY')<>1
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code='2103' AND event_code='FE-20' AND disposition='FORBIDDEN')<>1
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code='2107' AND event_code='FE-12' AND disposition='FORBIDDEN_FOR_REFUND_PAYABLE')<>1
       OR (SELECT count(*) FROM accounting.coa_financial_events
            WHERE event_code='FE-13' AND disposition='POSTING_BLOCKED')<>1
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions
            WHERE account_code IN ('4201','4202','4203') AND event_code='FE-13' AND disposition='UNRESOLVED')<>3
       OR (SELECT count(*) FROM accounting.coa_decision_evidence
            WHERE (decision_ref,decision_version) IN (
              ('OWN-7C-043',1),
              ('OWN-7C-004-R1',1),
              ('COA-STAGE1-OWNER-DECISIONS-002',1),
              ('COA-5106-NATURE-OWNER-DECISION-002',1),
              ('COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
              ('WP06-7C-v0.4',1)
            ))<>6 THEN
        RAISE EXCEPTION 'Migration 0045 requires the exact 81-account Stage 3 baseline, approved evidence refs, current lifecycle and globally blocked Posting.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE account_code IN ('4107','5106') AND record_kind='ACCOUNT'
           AND account_id IS NOT NULL)<>2
       OR (SELECT count(DISTINCT account_id) FROM accounting.coa_account_registry
            WHERE account_code IN ('4107','5106'))<>2 THEN
        RAISE EXCEPTION 'Rounding gain/loss identifiers must be separately registered with distinct immutable AccountIds.'
            USING ERRCODE='23514';
    END IF;
END;
$preflight$;

CREATE TABLE accounting.coa_sensitive_conflict_contracts (
    contract_code text NOT NULL CHECK (contract_code ~ '^COA-S4-[A-Z0-9-]+$'),
    contract_version integer NOT NULL CHECK (contract_version=1),
    contract_status text NOT NULL CHECK (contract_status IN (
        'DESIGN_ONLY_BLOCKED',
        'POLICY_DEFINED_BLOCKED',
        'PARTIALLY_RESOLVED_BLOCKED',
        'DRAFT_BLOCKED',
        'CANDIDATE_NOT_CREATED_BLOCKED'
    )),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL,
    financial_event_code text REFERENCES accounting.coa_financial_events(event_code) ON DELETE RESTRICT,
    contract_payload jsonb NOT NULL CHECK (jsonb_typeof(contract_payload)='object'),
    posting_eligibility text NOT NULL DEFAULT 'BLOCKED' CHECK (posting_eligibility='BLOCKED'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (contract_code,contract_version),
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK (contract_payload ? 'account_codes'),
    CHECK (jsonb_typeof(contract_payload->'account_codes')='array'),
    CHECK (contract_payload->>'posting_eligibility'='BLOCKED'),
    CHECK ((financial_event_code IS NULL AND NOT (contract_payload ? 'financial_event_code')) OR
           (financial_event_code IS NOT NULL AND contract_payload->>'financial_event_code'=financial_event_code)),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_sensitive_conflict_contract_accounts (
    contract_code text NOT NULL,
    contract_version integer NOT NULL,
    account_code varchar(6) NOT NULL
        REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    account_role text NOT NULL CHECK (btrim(account_role)<>''),
    account_posting_eligibility text NOT NULL DEFAULT 'BLOCKED'
        CHECK (account_posting_eligibility='BLOCKED'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (contract_code,contract_version,account_code),
    UNIQUE (contract_code,contract_version,account_role),
    FOREIGN KEY (contract_code,contract_version)
        REFERENCES accounting.coa_sensitive_conflict_contracts(contract_code,contract_version)
        ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_sensitive_conflict_reject_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Stage 4 sensitive COA contracts are append-only; corrections require a new contract version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_sensitive_conflict_guard_account()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions d
         WHERE d.account_code=NEW.account_code
           AND d.posting_eligibility='BLOCKED'
           AND d.postable IS NOT TRUE
           AND d.direct_posting_allowed IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Sensitive COA contract account % must resolve to a current fail-closed account definition.',NEW.account_code
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_sensitive_conflict_require_complete()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
    v_expected jsonb;
    v_actual jsonb;
    v_code text;
    v_version integer;
BEGIN
    IF TG_TABLE_NAME='coa_sensitive_conflict_contracts' THEN
        v_code:=NEW.contract_code;
        v_version:=NEW.contract_version;
    ELSE
        v_code:=NEW.contract_code;
        v_version:=NEW.contract_version;
    END IF;

    SELECT contract_payload->'account_codes'
      INTO v_expected
      FROM accounting.coa_sensitive_conflict_contracts
     WHERE contract_code=v_code AND contract_version=v_version;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sensitive COA contract %/% is missing.',v_code,v_version
            USING ERRCODE='23514';
    END IF;

    SELECT COALESCE(jsonb_agg(account_code ORDER BY account_code),'[]'::jsonb)
      INTO v_actual
      FROM accounting.coa_sensitive_conflict_contract_accounts
     WHERE contract_code=v_code AND contract_version=v_version;

    IF v_expected IS DISTINCT FROM v_actual OR jsonb_array_length(v_actual)=0 THEN
        RAISE EXCEPTION 'Sensitive COA contract %/% must map every declared account exactly once; expected %, actual %.',
            v_code,v_version,v_expected,v_actual
            USING ERRCODE='23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_sensitive_conflict_contract_accounts a
          LEFT JOIN accounting.coa_current_account_definitions d USING (account_code)
         WHERE a.contract_code=v_code AND a.contract_version=v_version
           AND (d.account_code IS NULL OR d.posting_eligibility<>'BLOCKED'
                OR d.postable IS TRUE OR d.direct_posting_allowed IS TRUE)
    ) THEN
        RAISE EXCEPTION 'Sensitive COA contract %/% contains an account outside the global Posting block.',v_code,v_version
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_coa_sensitive_conflict_contracts_immutable
BEFORE UPDATE OR DELETE ON accounting.coa_sensitive_conflict_contracts
FOR EACH ROW EXECUTE FUNCTION accounting.coa_sensitive_conflict_reject_mutation();
CREATE TRIGGER tr_coa_sensitive_conflict_contracts_no_truncate
BEFORE TRUNCATE ON accounting.coa_sensitive_conflict_contracts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_sensitive_conflict_reject_mutation();
CREATE TRIGGER tr_coa_sensitive_conflict_accounts_immutable
BEFORE UPDATE OR DELETE ON accounting.coa_sensitive_conflict_contract_accounts
FOR EACH ROW EXECUTE FUNCTION accounting.coa_sensitive_conflict_reject_mutation();
CREATE TRIGGER tr_coa_sensitive_conflict_accounts_no_truncate
BEFORE TRUNCATE ON accounting.coa_sensitive_conflict_contract_accounts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_sensitive_conflict_reject_mutation();
CREATE TRIGGER tr_coa_sensitive_conflict_account_guard
BEFORE INSERT ON accounting.coa_sensitive_conflict_contract_accounts
FOR EACH ROW EXECUTE FUNCTION accounting.coa_sensitive_conflict_guard_account();

CREATE CONSTRAINT TRIGGER tr_coa_sensitive_conflict_contract_complete
AFTER INSERT ON accounting.coa_sensitive_conflict_contracts
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_sensitive_conflict_require_complete();
CREATE CONSTRAINT TRIGGER tr_coa_sensitive_conflict_account_contract_complete
AFTER INSERT ON accounting.coa_sensitive_conflict_contract_accounts
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_sensitive_conflict_require_complete();

INSERT INTO accounting.coa_sensitive_conflict_contracts
    (contract_code,contract_version,contract_status,source_ref,source_version,
     decision_ref,decision_version,financial_event_code,contract_payload)
VALUES
('COA-S4-FE20-2114',1,'DESIGN_ONLY_BLOCKED','WP06-7C-v0.4',1,'OWN-7C-043',1,'FE-20',
 jsonb_build_object(
   'account_codes',jsonb_build_array('2101','2103','2114'),
   'posting_eligibility','BLOCKED',
   'financial_event_code','FE-20',
   'roles',jsonb_build_object(
     '2101','INVOICED_SUPPLIER_PAYABLE',
     '2103','ACCEPTED_PHYSICAL_GOODS_RECEIVED_NOT_INVOICED',
     '2114','ACCEPTED_SERVICE_RECEIVED_NOT_INVOICED_DESIGN_ONLY'
   ),
   'recognition_conditions',jsonb_build_array(
     'service actually delivered',
     'service acceptance recorded by authorized actor',
     'demonstrable payment obligation exists',
     'immutable service, purchase-line and acceptance evidence is linked'
   ),
   'forbidden_conditions',jsonb_build_array(
     'purchase order alone',
     'unaccepted service invoice',
     'physical goods receipt or goods GRNI',
     'invoiced supplier AP already recognized as 2101',
     'generic expense accrual without accepted service evidence'
   ),
   'activation_requirements',jsonb_build_array(
     'complete 2114 canonical attributes and effective dating',
     'accepted FE-20 source contract and positive rule',
     'both journal sides and subledger reconciliation evidence',
     'PostgreSQL replay, idempotency, reversal and negative zero-mutation tests',
     'separate Posting Release'
   )
 )),
('COA-S4-ROUNDING-4107-5106',1,'POLICY_DEFINED_BLOCKED','WP06-7C-v0.4',1,'COA-5106-NATURE-OWNER-DECISION-002',1,NULL,
 jsonb_build_object(
   'account_codes',jsonb_build_array('4107','5106'),
   'posting_eligibility','BLOCKED',
   'roles',jsonb_build_object('4107','ROUNDING_GAIN','5106','ROUNDING_LOSS'),
   'rules',jsonb_build_array(
     '4107 and 5106 are separate gain/loss destinations and must never be netted against each other',
     '5106 Nature=Expense and NormalBalance=DEBIT are owner-approved design attributes only',
     'ADR-0017 AwayFromZero and the exact per-document rounding boundary apply',
     'limit is at most one IRR per document only where ADR-0017 applies'
   ),
   'required_posting_identity',jsonb_build_array(
     'source document id and version',
     'rounding event id and idempotency key',
     'signed rounding delta and gain/loss direction',
     'reason and source calculation snapshot',
     'event-specific Posting Matrix and account eligibility',
     'full COA namespace uniqueness and effective-date evidence'
   ),
   'forbidden_conditions',jsonb_build_array(
     'netting 4107 against 5106',
     'using 6205 as rounding loss',
     'automatic posting from account existence alone',
     'using a generic tolerance or line-level rounding shortcut'
   ),
   'activation_requirements',jsonb_build_array(
     'verified 4107 NormalBalance and canonical eligibility',
     'accepted event-to-account mapping and Posting Matrix',
     'exact source, idempotency, replay and reversal tests',
     'separate Posting Release'
   )
 )),
('COA-S4-EQUITY-3101-3105',1,'PARTIALLY_RESOLVED_BLOCKED','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1,'COA-STAGE1-OWNER-DECISIONS-002',1,'FE-38',
 jsonb_build_object(
   'financial_event_code','FE-38',
   'account_codes',jsonb_build_array('3101','3102','3103','3104','3105'),
   'posting_eligibility','BLOCKED',
   'roles',jsonb_build_object(
     '3101','OWNER_CAPITAL',
     '3102','OWNER_CURRENT_ACCOUNT',
     '3103','OWNER_DRAWINGS',
     '3104','CURRENT_YEAR_RESULT',
     '3105','TITLE_ONLY_PRIOR_PERIOD_ADJUSTMENTS_UNRESOLVED'
   ),
   'approved_scope','P-02 equity scope and title roles are accepted for 3101-3104; account-side mapping, NormalBalance and opening balances remain unresolved.',
   'unresolved_scope',jsonb_build_array(
     'account-level equity mapping and source lineage',
     '3105 opening/adjustment policy and source mapping',
     'NormalBalance and opening-balance evidence for every account',
     'period-close and prior-period correction rules'
   ),
   'forbidden_conditions',jsonb_build_array(
     'apply Stage 1 proposed NormalBalance values as approved values',
     'infer 3105 posting side from title',
     'post opening balances without source documents and owner-approved mapping',
     'transfer 3199 balances automatically into equity'
   ),
   'activation_requirements',jsonb_build_array(
     'accepted account-level equity mapping and effective dates',
     'verified opening-balance source and reconciliation',
     'accepted FE mapping and posting tests',
     'separate Posting Release'
   )
 )),
('COA-S4-CONTRA-REVENUE-4201-4203',1,'DRAFT_BLOCKED','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1,'COA-STAGE1-OWNER-DECISIONS-002',1,'FE-13',
 jsonb_build_object(
   'financial_event_code','FE-13',
   'account_codes',jsonb_build_array('4201','4202','4203'),
   'posting_eligibility','BLOCKED',
   'roles',jsonb_build_object(
     '4201','SALES_RETURNS',
     '4202','OTHER_REDUCING_ADJUSTMENTS_EXCLUDING_RETURNS_AND_DISCOUNTS',
     '4203','SALES_DISCOUNTS'
   ),
   'title_state','approved_display_title_only; owner decision keeps the three definitions DRAFT and titles/reason codes temporary',
   'required_event_dimensions',jsonb_build_array(
     'ReasonCode',
     'source sales document and line version',
     'return, discount or adjustment authorization',
     'tax treatment and immutable source allocation',
     'customer credit versus cash refund distinction'
   ),
   'forbidden_conditions',jsonb_build_array(
     'activate DRAFT definitions',
     'invent or infer ReasonCode',
     'treat a sales return as automatic cash refund',
     'assign events from title similarity alone',
     'net contra-revenue accounts with rounding accounts'
   ),
   'activation_requirements',jsonb_build_array(
     'accepted ReasonCode catalog and FE crosswalk for every code',
     'effective-dated tax and recognition rules',
     'approved return/discount/adjustment lifecycle tests',
     'separate Posting Release'
   )
 )),
('COA-S4-CHEQUE-CYCLE-110401-110404',1,'PARTIALLY_RESOLVED_BLOCKED','WP06-7C-v0.4',1,'OWN-7C-004-R1',1,'FE-14',
 jsonb_build_object(
   'financial_event_code','FE-14',
   'account_codes',jsonb_build_array('110401','110402','110403','110404'),
   'posting_eligibility','BLOCKED',
   'instrument_identity','ChequeId',
   'roles',jsonb_build_object(
     '110401','CHEQUE_RECEIVED_AND_HELD_IN_CASH_OFFICE',
     '110402','CHEQUE_ENDORSED_OR_TRANSFERRED_TO_BANK',
     '110403','CHEQUE_PENDING_BANK_COLLECTION',
     '110404','RETURNED_CHEQUE_PENDING_RESOLUTION'
   ),
   'approved_scope','OWN-7C-004-R1 confirms the four cheque account roles; lifecycle transition crosswalk is not yet source-verified.',
   'transition_status','PROPOSED_NOT_SOURCE_VERIFIED',
   'candidate_lifecycle',jsonb_build_array(
     jsonb_build_object('from','110401','to','110402','condition','endorsed and transferred to bank with immutable transfer evidence'),
     jsonb_build_object('from','110402','to','110403','condition','accepted by bank and awaiting collection'),
     jsonb_build_object('from','110403','to','110404','condition','actual bank return/rejection with bank evidence')
   ),
   'reconciliation_requirements',jsonb_build_array(
     'one current instrument state per ChequeId',
     'instrument value and party reconcile to source and bank statement',
     'returned cheque restores the original receivable at most once',
     'duplicate collection, endorsement or return events are rejected'
   ),
   'forbidden_conditions',jsonb_build_array(
     'advance state without an evidenced transition',
     'count the same cheque and replaced receivable twice',
     'restore receivable more than once for the same returned cheque'
   ),
   'activation_requirements',jsonb_build_array(
     'source-verified cheque title/attribute and state-transition crosswalk',
     'accepted Cheque Subledger persistence and source ownership',
     'bank statement, partial collection, return and duplicate-event integration tests',
     'accepted FE mapping and separate Posting Release'
   )
 )),
('COA-S4-TRADEIN-110803-2111',1,'PARTIALLY_RESOLVED_BLOCKED','WP06-7C-v0.4',1,'OWN-7C-043',1,'FE-21',
 jsonb_build_object(
   'financial_event_code','FE-21',
   'account_codes',jsonb_build_array('110801','110803','2111'),
   'posting_eligibility','BLOCKED',
   'roles',jsonb_build_object(
     '110801','SOLE_GL_INVENTORY_CONTROL',
     '110803','USED_DEVICE_TRADE_IN_INVENTORY_SUBLEDGER_CLASSIFICATION',
     '2111','TRADE_IN_VENDOR_PAYABLE'
   ),
   'recognition_conditions',jsonb_build_array(
     'TradeInId and source customer/supplier parties are immutable',
     'legal ownership/control of the device is evidenced and accepted',
     'device identity/IMEI, condition, valuation and inventory receipt are linked',
     'vendor payable is supported by a separate approved acquisition obligation'
   ),
   'document_boundary',jsonb_build_array(
     'Trade-In acquisition/purchase document is separate from customer sale document',
     'Inventory owns accepted receipt and valuation',
     'Purchasing owns vendor payable source document',
     'Sales owns customer sale and delivery'
   ),
   'forbidden_conditions',jsonb_build_array(
     'post 110803 as an independent GL control account',
     'net or offset 110803 inventory against 2111 vendor payable',
     'recognize inventory before ownership transfer and acceptance',
     'infer vendor payable from the customer sale document alone'
   ),
   'activation_requirements',jsonb_build_array(
     'accepted TradeIn source contract and ownership evidence',
     'Inventory Subledger-to-110801 reconciliation and valuation tests',
     '2111 supplier-party/AP mapping and separate document tests',
     'separate Posting Release'
   )
 )),
('COA-S4-INVENTORY-SHORTAGE-110808-620201',1,'POLICY_DEFINED_BLOCKED','WP06-7C-v0.4',1,'COA-STAGE1-OWNER-DECISIONS-002',1,'FE-16',
 jsonb_build_object(
   'financial_event_code','FE-16',
   'account_codes',jsonb_build_array('110801','110808','620201'),
   'posting_eligibility','BLOCKED',
   'roles',jsonb_build_object(
     '110801','SOLE_GL_INVENTORY_CONTROL',
     '110808','INVENTORY_SHORTAGE_CONTROL_SUSPENSE',
     '620201','INACTIVE_HISTORICAL_SUBACCOUNT_UNDER_REVIEW'
   ),
   'shortage_identity','InventoryCountId + discrepancy identity',
   'required_fields',jsonb_build_array(
     'source inventory count/transaction',
     'responsible owner',
     'reason code and supporting evidence',
     'detection and aging timestamps',
     'approved clearing trigger and final disposition'
   ),
   'forbidden_conditions',jsonb_build_array(
     'direct/manual posting to 110808',
     'new posting to inactive 620201',
     'record the same shortage in both 110808 and 620201',
     'treat a shortage or unresolved variance as automatic expense or income',
     'bypass 110801 GL control reconciliation'
   ),
   'activation_requirements',jsonb_build_array(
     'accepted inventory discrepancy and ownership contract',
     'one discrepancy identity and one active control destination',
     'aging, clearing, reversal and GL/Subledger reconciliation tests',
     'separate Posting Release'
   )
 )),
('COA-S4-CUSTOMER-REFUND-2115',1,'CANDIDATE_NOT_CREATED_BLOCKED','WP06-7C-v0.4',1,'COA-STAGE1-OWNER-DECISIONS-002',1,'FE-12',
 jsonb_build_object(
   'account_codes',jsonb_build_array('2107'),
   'posting_eligibility','BLOCKED',
   'financial_event_code','FE-12',
   '2107_role','UNALLOCATED_INCOMING_RECEIPTS_NOT_REFUND_PAYABLE',
   'refund_account_code',NULL,
   'candidate_account_code','2115',
   'candidate_status','NOT_CREATED_NOT_RESERVED_NOT_ACTIVE',
   'refund_lifecycle',jsonb_build_array(
     'refund request',
     'refund authorization',
     'payment execution attempt',
     'successful or failed payment outcome',
     'reversal and settlement'
   ),
   'required_independent_decision',jsonb_build_array(
     'refund liability nature and normal balance',
     'account class, explicit parent and lifecycle',
     'subledger owner and customer/source allocation identity',
     'allowed FE-12 events and full debit/credit mapping',
     'namespace collision and Treasury/Finance ownership review',
     'owner approval before reserving or creating 2115'
   ),
   'forbidden_conditions',jsonb_build_array(
     'use 2107 as Refund Payable',
     'create, reserve or activate 2115 from this contract',
     'settle a refund on request, approval or failed/pending payment',
     'conflate customer credit with cash payment',
     'create cash refund from physical return alone'
   ),
   'activation_requirements',jsonb_build_array(
     'explicit owner decision and canonical account reservation',
     'accepted Treasury refund execution and FE-12 contract',
     'successful-payment, failure, reversal, idempotency and reconciliation tests',
     'separate Posting Release'
   )
 ));

INSERT INTO accounting.coa_sensitive_conflict_contract_accounts
    (contract_code,contract_version,account_code,account_role)
VALUES
 ('COA-S4-FE20-2114',1,'2101','INVOICED_SUPPLIER_PAYABLE'),
 ('COA-S4-FE20-2114',1,'2103','ACCEPTED_PHYSICAL_GOODS_GRNI'),
 ('COA-S4-FE20-2114',1,'2114','ACCEPTED_SERVICE_ACCRUAL_DESIGN_ONLY'),
 ('COA-S4-ROUNDING-4107-5106',1,'4107','ROUNDING_GAIN'),
 ('COA-S4-ROUNDING-4107-5106',1,'5106','ROUNDING_LOSS'),
 ('COA-S4-EQUITY-3101-3105',1,'3101','OWNER_CAPITAL'),
 ('COA-S4-EQUITY-3101-3105',1,'3102','OWNER_CURRENT_ACCOUNT'),
 ('COA-S4-EQUITY-3101-3105',1,'3103','OWNER_DRAWINGS'),
 ('COA-S4-EQUITY-3101-3105',1,'3104','CURRENT_YEAR_RESULT'),
 ('COA-S4-EQUITY-3101-3105',1,'3105','TITLE_ONLY_PRIOR_PERIOD_ADJUSTMENTS_UNRESOLVED'),
 ('COA-S4-CONTRA-REVENUE-4201-4203',1,'4201','SALES_RETURNS'),
 ('COA-S4-CONTRA-REVENUE-4201-4203',1,'4202','OTHER_REDUCING_ADJUSTMENTS'),
 ('COA-S4-CONTRA-REVENUE-4201-4203',1,'4203','SALES_DISCOUNTS'),
 ('COA-S4-CHEQUE-CYCLE-110401-110404',1,'110401','CHEQUE_RECEIVED_HELD'),
 ('COA-S4-CHEQUE-CYCLE-110401-110404',1,'110402','CHEQUE_TRANSFERRED_TO_BANK'),
 ('COA-S4-CHEQUE-CYCLE-110401-110404',1,'110403','CHEQUE_PENDING_COLLECTION'),
 ('COA-S4-CHEQUE-CYCLE-110401-110404',1,'110404','CHEQUE_RETURNED_PENDING_RESOLUTION'),
 ('COA-S4-TRADEIN-110803-2111',1,'110801','SOLE_GL_INVENTORY_CONTROL'),
 ('COA-S4-TRADEIN-110803-2111',1,'110803','TRADE_IN_USED_DEVICE_SUBLEDGER'),
 ('COA-S4-TRADEIN-110803-2111',1,'2111','TRADE_IN_VENDOR_PAYABLE'),
 ('COA-S4-INVENTORY-SHORTAGE-110808-620201',1,'110801','SOLE_GL_INVENTORY_CONTROL'),
 ('COA-S4-INVENTORY-SHORTAGE-110808-620201',1,'110808','INVENTORY_SHORTAGE_SUSPENSE'),
 ('COA-S4-INVENTORY-SHORTAGE-110808-620201',1,'620201','INACTIVE_HISTORICAL_SUBACCOUNT'),
 ('COA-S4-CUSTOMER-REFUND-2115',1,'2107','UNALLOCATED_INCOMING_RECEIPTS');

CREATE VIEW accounting.coa_current_sensitive_conflict_contracts AS
SELECT c.contract_code,c.contract_version,c.contract_status,
       c.source_ref,c.source_version,c.decision_ref,c.decision_version,
       c.financial_event_code,c.contract_payload,c.posting_eligibility,
       count(a.account_code)::integer AS mapped_account_count
  FROM accounting.coa_sensitive_conflict_contracts c
  JOIN accounting.coa_sensitive_conflict_contract_accounts a
    USING (contract_code,contract_version)
 GROUP BY c.contract_code,c.contract_version,c.contract_status,
          c.source_ref,c.source_version,c.decision_ref,c.decision_version,
          c.contract_payload,c.posting_eligibility;

REVOKE ALL ON TABLE accounting.coa_sensitive_conflict_contracts,
    accounting.coa_sensitive_conflict_contract_accounts,
    accounting.coa_current_sensitive_conflict_contracts FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_sensitive_conflict_reject_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_sensitive_conflict_guard_account() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_sensitive_conflict_require_complete() FROM PUBLIC;

COMMENT ON TABLE accounting.coa_sensitive_conflict_contracts IS
    'Stage 4 immutable source-linked decisions and blocked activation contracts for sensitive chart-of-accounts conflicts.';
COMMENT ON TABLE accounting.coa_sensitive_conflict_contract_accounts IS
    'Normalized account membership for Stage 4 sensitive COA contracts; every mapped account must remain globally blocked.';
COMMENT ON VIEW accounting.coa_current_sensitive_conflict_contracts IS
    'Current Stage 4 sensitive COA contracts with source/decision lineage and normalized account coverage; this view never grants Posting.';
