-- Migration 0041: append-only owner-approved bilingual COA account titles.
-- Depends on Migrations 0037-0040. Titles are deliberately separate from
-- canonical accounting attributes and do not alter lifecycle or Posting gates.

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL THEN
        RAISE EXCEPTION 'Migration 0041 requires the COA 0037-0040 schema.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='UNRESOLVED')<>71
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='2106' AND account_status='INACTIVE')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='2107' AND account_status='UNRESOLVED')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE posting_eligibility<>'BLOCKED'
                      OR postable IS TRUE OR direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION 'Migration 0041 requires the exact 81-account lifecycle and fail-closed baseline.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE account_code='5106' AND definition_version=3
           AND nature='Expense' AND normal_balance='DEBIT'
           AND account_status='UNRESOLVED'
           AND canonical_status='DESIGN_ONLY'
           AND posting_eligibility='BLOCKED'
           AND postable IS FALSE AND direct_posting_allowed IS FALSE)<>1 THEN
        RAISE EXCEPTION 'Migration 0041 requires the verified Migration 0040 5106 design-only version.'
            USING ERRCODE='55000';
    END IF;

    IF to_regclass('accounting.coa_account_title_versions') IS NOT NULL
       OR EXISTS (SELECT 1 FROM accounting.coa_decision_evidence
                   WHERE decision_ref='COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001') THEN
        RAISE EXCEPTION 'Migration 0041 title objects/evidence already exist; refusing partial or ambiguous replay.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-ACCOUNT-TITLES-OWNER-APPROVAL-001_v1.0.md',
     '1a72ded344d5c62645b05d4d2d3cdc495b7a4786427606aecca49ecc234ff70e',
     '7e1f84dc7123ec06669c1fa8e8933a498ba29665',
     '§2 — exact 81-row bilingual account title register; §3 — title-only scope and preserved lifecycle/Posting gates');

CREATE TABLE accounting.coa_account_title_versions (
    account_code varchar(6) NOT NULL
        REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    title_version integer NOT NULL CHECK (title_version>0),
    title_fa text NOT NULL CHECK (btrim(title_fa)<>''),
    title_en text NOT NULL CHECK (btrim(title_en)<>''),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,title_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    CHECK (isfinite(recorded_at_utc))
);

CREATE TABLE accounting.coa_account_title_sources (
    account_code varchar(6) NOT NULL,
    title_version integer NOT NULL,
    attribute_name text NOT NULL CHECK (attribute_name IN ('title_fa','title_en')),
    source_kind text NOT NULL CHECK (source_kind='OWNER_DECISION'),
    evidence_status text NOT NULL CHECK (evidence_status='OWNER_DECISION_REFERENCE'),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    source_locator text NOT NULL CHECK (btrim(source_locator)<>''),
    source_value jsonb NOT NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,title_version,attribute_name),
    FOREIGN KEY (account_code,title_version)
        REFERENCES accounting.coa_account_title_versions(account_code,title_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version),
    CHECK (source_ref=decision_ref AND source_version=decision_version),
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_guard_title_version_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
DECLARE
    v_previous integer;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),410041);
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code=NEW.account_code AND record_kind='ACCOUNT'
    ) THEN
        RAISE EXCEPTION 'Only registered ACCOUNT codes can receive approved titles.'
            USING ERRCODE='23514';
    END IF;
    SELECT max(title_version) INTO v_previous
      FROM accounting.coa_account_title_versions
     WHERE account_code=NEW.account_code;
    IF NEW.title_version IS DISTINCT FROM COALESCE(v_previous,0)+1 THEN
        RAISE EXCEPTION 'COA title version must advance exactly once for account %.',NEW.account_code
            USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_decision_evidence
         WHERE decision_ref=NEW.decision_ref
           AND decision_version=NEW.decision_version
           AND evidence_status='OWNER_DECISION_RECORDED'
    ) THEN
        RAISE EXCEPTION 'Approved COA title requires recorded owner-decision evidence.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_reject_title_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Approved COA titles and their evidence are append-only; corrections require a new version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_require_title_sources()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_title_sources s
         WHERE s.account_code=NEW.account_code AND s.title_version=NEW.title_version
           AND s.attribute_name='title_fa'
           AND s.source_kind='OWNER_DECISION'
           AND s.evidence_status='OWNER_DECISION_REFERENCE'
           AND s.source_ref=NEW.decision_ref AND s.source_version=NEW.decision_version
           AND s.decision_ref=NEW.decision_ref AND s.decision_version=NEW.decision_version
           AND s.source_value=to_jsonb(NEW.title_fa)
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.coa_account_title_sources s
         WHERE s.account_code=NEW.account_code AND s.title_version=NEW.title_version
           AND s.attribute_name='title_en'
           AND s.source_kind='OWNER_DECISION'
           AND s.evidence_status='OWNER_DECISION_REFERENCE'
           AND s.source_ref=NEW.decision_ref AND s.source_version=NEW.decision_version
           AND s.decision_ref=NEW.decision_ref AND s.decision_version=NEW.decision_version
           AND s.source_value=to_jsonb(NEW.title_en)
    ) THEN
        RAISE EXCEPTION 'Each approved COA title version requires exact Persian and English owner-decision lineage.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_coa_title_version_insert_guard
BEFORE INSERT ON accounting.coa_account_title_versions
FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_title_version_insert();

CREATE CONSTRAINT TRIGGER tr_coa_title_sources_required
AFTER INSERT ON accounting.coa_account_title_versions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_require_title_sources();

DO $immutability$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['coa_account_title_versions','coa_account_title_sources'] LOOP
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.coa_reject_title_mutation()',
            'tr_'||t||'_immutable',t
        );
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_reject_title_mutation()',
            'tr_'||t||'_no_truncate',t
        );
    END LOOP;
END;
$immutability$;

INSERT INTO accounting.coa_account_title_versions
    (account_code,title_version,title_fa,title_en,decision_ref,decision_version)
VALUES
    ('1101',1,'صندوق','Cash','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1102',1,'بانک','Bank','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1103',1,'وجوه/مطالبات PSP','PSP Funds / Receivables','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110302',1,'مغایرت/تطبیق PSP','PSP Reconciliation / Clearing','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1105',1,'حساب‌های دریافتنی مشتریان','Customer Accounts Receivable','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110601',1,'طلب از تکنسین','Receivable from Technician','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110602',1,'سایر دریافتنی‌ها','Other Receivables','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110701',1,'پیش‌پرداخت تأمین‌کننده','Supplier Advances','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110702',1,'پیش‌پرداخت هزینه','Prepaid Expenses','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110703',1,'پرداخت تخصیص‌نیافته','Unallocated Payments','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110801',1,'موجودی سایر کالاها','Other Goods Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110802',1,'موجودی دستگاه نو سریالی','Serialized New Device Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110803',1,'موجودی دست‌دوم','Used Device Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110804',1,'موجودی قطعات تعمیر','Repair Parts Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110805',1,'کالای در راه','Goods in Transit','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110806',1,'موجودی معیوب/قرنطینه','Defective / Quarantined Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110807',1,'دارایی مشروط تعمیر تکمیل‌شده و تحویل‌نشده','Conditional Asset: Completed Repair Not Yet Delivered','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110808',1,'کسری موجودی در دست بررسی','Inventory Shortage Under Review','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1109',1,'مالیات خرید','Input Tax','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1110',1,'وجوه در راه','Funds in Transit','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1201',1,'دارایی ثابت','Fixed Assets','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1202',1,'استهلاک انباشته','Accumulated Depreciation','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2101',1,'تأمین‌کنندگان','Suppliers','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2102',1,'پیمانکاران','Contractors','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2103',1,'بدهی GRNI کالایی','Goods Received Not Invoiced (GRNI) Payable','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2104',1,'تسویه موقت موجودی منفی','Temporary Settlement of Negative Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2105',1,'پیش‌دریافت مشتری','Customer Advances','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2106',1,'سایر بدهی‌های جاری','Other Current Liabilities','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2108',1,'پورسانت پرداختنی','Commissions Payable','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2109',1,'مالیات پرداختنی','Tax Payable','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2110',1,'هزینه پرداختنی','Accrued Expenses Payable','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2111',1,'بدهی فروشندگان TradeIn','Trade-In Vendor Payables','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2112',1,'اضافه صندوق در دست بررسی','Cash Overages Under Review','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2113',1,'مازاد شمارش موجودی در دست بررسی','Inventory Count Surplus Under Review','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2114',1,'بدهی خدمات دریافت‌شده و تأییدشده ولی فاکتورنشده','Payable for Received and Approved but Uninvoiced Services','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3101',1,'سرمایه مالک','Owner''s Capital','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3102',1,'جاری مالک','Owner''s Current Account','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3103',1,'برداشت مالک','Owner''s Drawings','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3104',1,'نتیجه سال','Current Year Result','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3105',1,'تعدیلات سنواتی','Prior-period Adjustments','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('3199',1,'افتتاحیه موقت؛ مانده بی‌مدرک','Temporary Opening Balance; Unsupported Balance','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4101',1,'فروش کالا','Goods Sales','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4102',1,'اجرت تعمیر','Repair Labor Revenue','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4103',1,'سایر خدمات','Other Services Revenue','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4104',1,'درآمد جانبی عملیاتی','Other Operating Ancillary Income','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4105',1,'سایر درآمد عملیاتی','Other Operating Income','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4106',1,'درآمد غیرعملیاتی','Non-operating Income','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4107',1,'سود ناشی از اختلاف گردکردن','Rounding Difference Gain','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5101',1,'کالای فروخته‌شده','Cost of Goods Sold','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5102',1,'قطعات تعمیر','Repair Parts Cost','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5103',1,'برون‌سپاری','Outsourcing Costs','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5104',1,'پورسانت مستقیم','Direct Commissions','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5105',1,'تعمیر مجدد/ضمانت','Rework / Warranty Costs','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('5106',1,'زیان ناشی از اختلاف گردکردن','Rounding Difference Loss','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6101',1,'اجاره','Rent Expense','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6102',1,'آب، برق و ارتباطات','Utilities and Communications','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6103',1,'حقوق','Salaries and Wages','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6104',1,'هزینه اداری/عمومی و اقلام کم‌اهمیت Landed Cost','Administrative / General Expenses and Low-value Landed Cost Items','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6105',1,'استهلاک','Depreciation Expense','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6106',1,'کارمزد بانک','Bank Fees','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6107',1,'کارمزد PSP','PSP Fees','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6108',1,'حساب تجمیعی غیرقابل ثبت مستقیم','Aggregated Account — No Direct Posting','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('610801',1,'هزینه کسری قطعی ثبت‌پذیر پس از احراز علت','Confirmed and Attributable Inventory Shortage Expense','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6201',1,'ضایعات/مفقودی','Scrap / Loss','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6202',1,'کسری/تعدیل موجودی','Inventory Shortage / Adjustment','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('620201',1,'معین در دست بررسی','Subaccount Under Review','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6203',1,'کاهش ارزش','Impairment','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1104',1,'اسناد دریافتنی (چک)','Notes Receivable (Cheques)','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110401',1,'چک دریافتی نزد صندوق','Cheques Received and Held in Cash Office','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110402',1,'چک واگذارشده به بانک','Cheques Endorsed to Bank','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110403',1,'چک در جریان وصول','Cheques Pending Collection','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('110404',1,'چک برگشتی در انتظار تعیین تکلیف','Returned Cheques Pending Resolution','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1106',1,'دریافتنی‌های غیرتجاری','Non-trade Receivables','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1107',1,'پیش‌پرداخت‌ها','Prepayments','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('1108',1,'موجودی کالا','Inventory','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('2107',1,'دریافت تخصیص‌نیافته','Unallocated Receipts','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4201',1,'برگشت از فروش','Sales Returns','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4202',1,'تعدیلات کاهنده غیر از برگشت/تخفیف','Other Reducing Adjustments Excluding Returns / Discounts','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('4203',1,'تخفیفات فروش','Sales Discounts','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6204',1,'کد تاریخی ۶۲۰۴ (غیرفعال)','Historical Code 6204 (Inactive)','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1),
    ('6205',1,'کد تاریخی ۶۲۰۵ (غیرفعال)','Historical Code 6205 (Inactive)','COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1);

INSERT INTO accounting.coa_account_title_sources
    (account_code,title_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT t.account_code,1,v.attribute_name,'OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1,
       '§2 — account '||t.account_code||' — '||v.attribute_name,
       v.source_value,'COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1
  FROM accounting.coa_account_title_versions t
 CROSS JOIN LATERAL (
       VALUES ('title_fa',to_jsonb(t.title_fa)),
              ('title_en',to_jsonb(t.title_en))
 ) v(attribute_name,source_value)
 WHERE t.title_version=1
   AND t.decision_ref='COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001'
   AND t.decision_version=1;

CREATE VIEW accounting.coa_current_account_titles AS
    SELECT DISTINCT ON (account_code)
           account_code,title_version,title_fa,title_en,decision_ref,decision_version,recorded_at_utc
      FROM accounting.coa_account_title_versions
     ORDER BY account_code,title_version DESC;

CREATE VIEW accounting.coa_current_account_catalog AS
    SELECT d.*,t.title_version,t.title_fa AS approved_title_fa,
           t.title_en AS approved_title_en,t.decision_ref AS title_decision_ref
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_current_account_titles t USING (account_code);

REVOKE ALL ON TABLE accounting.coa_account_title_versions,accounting.coa_account_title_sources FROM PUBLIC;
REVOKE ALL ON TABLE accounting.coa_current_account_titles,accounting.coa_current_account_catalog FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_title_version_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_reject_title_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_require_title_sources() FROM PUBLIC;
COMMENT ON TABLE accounting.coa_account_title_versions IS 'Owner-approved bilingual account display titles; append-only version history, separate from canonical accounting definitions.';
COMMENT ON TABLE accounting.coa_account_title_sources IS 'Attribute-level immutable evidence lineage for each Persian and English title value.';
COMMENT ON VIEW accounting.coa_current_account_titles IS 'Latest owner-approved bilingual title version for each registered COA account.';
COMMENT ON VIEW accounting.coa_current_account_catalog IS 'Current COA definition joined with owner-approved titles; no lifecycle or Posting authority is implied.';

DO $verification$
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_title_versions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_titles)<>81
       OR (SELECT count(*) FROM accounting.coa_account_title_sources)<>162
       OR (SELECT count(*) FROM accounting.coa_current_account_catalog)<>81
       OR (SELECT count(*) FROM accounting.coa_account_title_versions
            WHERE title_version=1
              AND decision_ref='COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001'
              AND decision_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
            WHERE btrim(title_fa)='' OR btrim(title_en)='')<>0
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
            WHERE account_code='2106' AND title_fa='سایر بدهی‌های جاری'
              AND title_en='Other Current Liabilities')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
            WHERE account_code='2107' AND title_fa='دریافت تخصیص‌نیافته'
              AND title_en='Unallocated Receipts')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_titles
                   WHERE account_code IN ('2106','2107') GROUP BY title_fa,title_en HAVING count(*)>1)
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_status='UNRESOLVED')<>71
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE posting_eligibility<>'BLOCKED'
                      OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE canonical_title_fa IS NOT NULL OR canonical_title_en IS NOT NULL) THEN
        RAISE EXCEPTION 'Migration 0041 failed owner-approved title count, bilingual evidence, 2106/2107 distinction, lifecycle preservation or Posting fail-closed verification.'
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
