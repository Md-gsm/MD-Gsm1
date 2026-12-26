-- PostgreSQL 18 disposable proof for COA Migration 0041.
BEGIN;
DO $proof$
DECLARE
    v_update_rejected boolean := false;
    v_delete_rejected boolean := false;
    v_missing_lineage_rejected boolean := false;
BEGIN
    IF (SELECT count(*) FROM accounting.coa_account_title_versions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_titles)<>81
       OR (SELECT count(*) FROM accounting.coa_account_title_sources)<>162
       OR (SELECT count(*) FROM accounting.coa_current_account_catalog)<>81 THEN
        RAISE EXCEPTION 'COA 0041 must persist 81 current bilingual titles and 162 source facts.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM (VALUES
        ('1101','صندوق','Cash'),
        ('1102','بانک','Bank'),
        ('1103','وجوه/مطالبات PSP','PSP Funds / Receivables'),
        ('110302','مغایرت/تطبیق PSP','PSP Reconciliation / Clearing'),
        ('1105','حساب‌های دریافتنی مشتریان','Customer Accounts Receivable'),
        ('110601','طلب از تکنسین','Receivable from Technician'),
        ('110602','سایر دریافتنی‌ها','Other Receivables'),
        ('110701','پیش‌پرداخت تأمین‌کننده','Supplier Advances'),
        ('110702','پیش‌پرداخت هزینه','Prepaid Expenses'),
        ('110703','پرداخت تخصیص‌نیافته','Unallocated Payments'),
        ('110801','موجودی سایر کالاها','Other Goods Inventory'),
        ('110802','موجودی دستگاه نو سریالی','Serialized New Device Inventory'),
        ('110803','موجودی دست‌دوم','Used Device Inventory'),
        ('110804','موجودی قطعات تعمیر','Repair Parts Inventory'),
        ('110805','کالای در راه','Goods in Transit'),
        ('110806','موجودی معیوب/قرنطینه','Defective / Quarantined Inventory'),
        ('110807','دارایی مشروط تعمیر تکمیل‌شده و تحویل‌نشده','Conditional Asset: Completed Repair Not Yet Delivered'),
        ('110808','کسری موجودی در دست بررسی','Inventory Shortage Under Review'),
        ('1109','مالیات خرید','Input Tax'),
        ('1110','وجوه در راه','Funds in Transit'),
        ('1201','دارایی ثابت','Fixed Assets'),
        ('1202','استهلاک انباشته','Accumulated Depreciation'),
        ('2101','تأمین‌کنندگان','Suppliers'),
        ('2102','پیمانکاران','Contractors'),
        ('2103','بدهی GRNI کالایی','Goods Received Not Invoiced (GRNI) Payable'),
        ('2104','تسویه موقت موجودی منفی','Temporary Settlement of Negative Inventory'),
        ('2105','پیش‌دریافت مشتری','Customer Advances'),
        ('2106','سایر بدهی‌های جاری','Other Current Liabilities'),
        ('2108','پورسانت پرداختنی','Commissions Payable'),
        ('2109','مالیات پرداختنی','Tax Payable'),
        ('2110','هزینه پرداختنی','Accrued Expenses Payable'),
        ('2111','بدهی فروشندگان TradeIn','Trade-In Vendor Payables'),
        ('2112','اضافه صندوق در دست بررسی','Cash Overages Under Review'),
        ('2113','مازاد شمارش موجودی در دست بررسی','Inventory Count Surplus Under Review'),
        ('2114','بدهی خدمات دریافت‌شده و تأییدشده ولی فاکتورنشده','Payable for Received and Approved but Uninvoiced Services'),
        ('3101','سرمایه مالک','Owner''s Capital'),
        ('3102','جاری مالک','Owner''s Current Account'),
        ('3103','برداشت مالک','Owner''s Drawings'),
        ('3104','نتیجه سال','Current Year Result'),
        ('3105','تعدیلات سنواتی','Prior-period Adjustments'),
        ('3199','افتتاحیه موقت؛ مانده بی‌مدرک','Temporary Opening Balance; Unsupported Balance'),
        ('4101','فروش کالا','Goods Sales'),
        ('4102','اجرت تعمیر','Repair Labor Revenue'),
        ('4103','سایر خدمات','Other Services Revenue'),
        ('4104','درآمد جانبی عملیاتی','Other Operating Ancillary Income'),
        ('4105','سایر درآمد عملیاتی','Other Operating Income'),
        ('4106','درآمد غیرعملیاتی','Non-operating Income'),
        ('4107','سود ناشی از اختلاف گردکردن','Rounding Difference Gain'),
        ('5101','کالای فروخته‌شده','Cost of Goods Sold'),
        ('5102','قطعات تعمیر','Repair Parts Cost'),
        ('5103','برون‌سپاری','Outsourcing Costs'),
        ('5104','پورسانت مستقیم','Direct Commissions'),
        ('5105','تعمیر مجدد/ضمانت','Rework / Warranty Costs'),
        ('5106','زیان ناشی از اختلاف گردکردن','Rounding Difference Loss'),
        ('6101','اجاره','Rent Expense'),
        ('6102','آب، برق و ارتباطات','Utilities and Communications'),
        ('6103','حقوق','Salaries and Wages'),
        ('6104','هزینه اداری/عمومی و اقلام کم‌اهمیت Landed Cost','Administrative / General Expenses and Low-value Landed Cost Items'),
        ('6105','استهلاک','Depreciation Expense'),
        ('6106','کارمزد بانک','Bank Fees'),
        ('6107','کارمزد PSP','PSP Fees'),
        ('6108','حساب تجمیعی غیرقابل ثبت مستقیم','Aggregated Account — No Direct Posting'),
        ('610801','هزینه کسری قطعی ثبت‌پذیر پس از احراز علت','Confirmed and Attributable Inventory Shortage Expense'),
        ('6201','ضایعات/مفقودی','Scrap / Loss'),
        ('6202','کسری/تعدیل موجودی','Inventory Shortage / Adjustment'),
        ('620201','معین در دست بررسی','Subaccount Under Review'),
        ('6203','کاهش ارزش','Impairment'),
        ('1104','اسناد دریافتنی (چک)','Notes Receivable (Cheques)'),
        ('110401','چک دریافتی نزد صندوق','Cheques Received and Held in Cash Office'),
        ('110402','چک واگذارشده به بانک','Cheques Endorsed to Bank'),
        ('110403','چک در جریان وصول','Cheques Pending Collection'),
        ('110404','چک برگشتی در انتظار تعیین تکلیف','Returned Cheques Pending Resolution'),
        ('1106','دریافتنی‌های غیرتجاری','Non-trade Receivables'),
        ('1107','پیش‌پرداخت‌ها','Prepayments'),
        ('1108','موجودی کالا','Inventory'),
        ('2107','دریافت تخصیص‌نیافته','Unallocated Receipts'),
        ('4201','برگشت از فروش','Sales Returns'),
        ('4202','تعدیلات کاهنده غیر از برگشت/تخفیف','Other Reducing Adjustments Excluding Returns / Discounts'),
        ('4203','تخفیفات فروش','Sales Discounts'),
        ('6204','کد تاریخی ۶۲۰۴ (غیرفعال)','Historical Code 6204 (Inactive)'),
        ('6205','کد تاریخی ۶۲۰۵ (غیرفعال)','Historical Code 6205 (Inactive)')
          ) expected(account_code,title_fa,title_en)
          FULL JOIN accounting.coa_current_account_titles actual USING(account_code)
         WHERE actual.account_code IS NULL
            OR expected.account_code IS NULL
            OR actual.title_fa IS DISTINCT FROM expected.title_fa
            OR actual.title_en IS DISTINCT FROM expected.title_en
    ) THEN
        RAISE EXCEPTION 'COA 0041 title registry differs from the exact owner-approved 81-row list.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_titles
         WHERE account_code='2106' AND title_fa='سایر بدهی‌های جاری'
           AND title_en='Other Current Liabilities')<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_titles
            WHERE account_code='2107' AND title_fa='دریافت تخصیص‌نیافته'
              AND title_en='Unallocated Receipts')<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='2106' AND definition_version=2 AND account_status='INACTIVE')<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE account_code='2107' AND definition_version=2 AND account_status='UNRESOLVED')<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_titles
                   WHERE account_code IN ('2106','2107') GROUP BY title_fa,title_en HAVING count(*)>1) THEN
        RAISE EXCEPTION 'COA 2106 and 2107 must have distinct approved names.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='ACTIVE')<>81
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='INACTIVE')<>7
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='DRAFT')<>3
        OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE posting_eligibility<>'BLOCKED'
                      OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                   WHERE canonical_title_fa IS NOT NULL OR canonical_title_en IS NOT NULL) THEN
        RAISE EXCEPTION 'COA 0041 must preserve the original lifecycle history, keep all current lifecycle statuses ACTIVE, and leave canonical-definition title fields and Posting gates unchanged.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_title_sources
         WHERE source_ref='COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001'
           AND decision_ref=source_ref AND evidence_status='OWNER_DECISION_REFERENCE')<>162
       OR (SELECT count(*) FROM accounting.coa_decision_evidence
            WHERE decision_ref='COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001'
              AND evidence_status='OWNER_DECISION_RECORDED'
              AND source_ref='docs/modules/accounting/MDG-ACC-COA-ACCOUNT-TITLES-OWNER-APPROVAL-001_v1.0.md'
              AND source_sha256='1a72ded344d5c62645b05d4d2d3cdc495b7a4786427606aecca49ecc234ff70e'
              AND source_blob_sha='7e1f84dc7123ec06669c1fa8e8933a498ba29665')<>1 THEN
        RAISE EXCEPTION 'COA 0041 owner decision evidence/lineage is incomplete.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid=c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) a
         WHERE n.nspname='accounting'
           AND c.relname IN ('coa_account_title_versions','coa_account_title_sources',
                             'coa_current_account_titles','coa_current_account_catalog')
           AND a.grantee=0
    ) OR EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid=p.pronamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) a
         WHERE n.nspname='accounting'
           AND p.proname IN ('coa_guard_title_version_insert','coa_reject_title_mutation','coa_require_title_sources')
           AND a.grantee=0 AND a.privilege_type='EXECUTE'
    ) THEN
        RAISE EXCEPTION 'COA 0041 objects/functions must not grant privileges to PUBLIC.';
    END IF;

    BEGIN
        UPDATE accounting.coa_account_title_versions
           SET title_fa='تغییر غیرمجاز'
         WHERE account_code='2106' AND title_version=1;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_update_rejected := true;
    END;
    IF NOT v_update_rejected THEN
        RAISE EXCEPTION 'COA title UPDATE was unexpectedly accepted.';
    END IF;

    BEGIN
        DELETE FROM accounting.coa_account_title_versions
         WHERE account_code='2106' AND title_version=1;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_delete_rejected := true;
    END;
    IF NOT v_delete_rejected THEN
        RAISE EXCEPTION 'COA title DELETE was unexpectedly accepted.';
    END IF;

    BEGIN
        INSERT INTO accounting.coa_account_title_versions
            (account_code,title_version,title_fa,title_en,decision_ref,decision_version)
        VALUES ('1101',2,'عنوان آزمایشی بدون lineage','Test title without lineage',
                'COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001',1);
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN SQLSTATE '23514' THEN
        v_missing_lineage_rejected := true;
    END;
    IF NOT v_missing_lineage_rejected THEN
        RAISE EXCEPTION 'COA title version without bilingual source lineage was unexpectedly accepted.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_title_versions WHERE account_code='1101' AND title_version=2) THEN
        RAISE EXCEPTION 'Failed title-lineage transaction left a partial title version.';
    END IF;
END;
$proof$;
ROLLBACK;
