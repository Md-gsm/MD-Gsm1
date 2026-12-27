# MDG-ACC-COA-81-CANONICAL-BASELINE-AUDIT-001
## ممیزی خط مبنای Canonical برای ۸۱ حساب قابل استفاده

| مشخصه | مقدار |
|---|---|
| Version | 0.1 |
| تاریخ ممیزی | 2026-12-27 |
| وضعیت | BASELINE AUDIT — NOT AN OWNER DECISION / NOT POSTING AUTHORITY |
| دامنه | 81 حساب قابل استفاده؛ شناسه ممنوع 110809 خارج از تعداد حساب‌ها |
| Architecture | MDG-ARCH-MASTER-001 v3.0.4 |
| Migration baseline | 0037–0053 |
| هدف | ثبت آنچه اکنون با منبع اثبات می‌شود و آنچه باید BLOCKED بماند |

## 1. نتیجه اجرایی

ممیزی main در commit 68a00bd3acb2abaa8647c8fb3a07c14d2f404300 نشان می‌دهد که «فعال‌بودن» ۸۱ حساب، تکمیل Canonical یا مجوز استفاده نیست. Migration 0051 فقط account_status=ACTIVE را برای ۸۱ حساب ثبت کرده و Migrationهای 0044، 0050 و 0053 همچنان دروازه‌های مستقل Canonical، افتتاحیه و Posting را حفظ می‌کنند.

| محور | وضعیت اثبات‌شده در main | نتیجه |
|---|---|---|
| AccountCode / AccountId | 81 حساب قابل استفاده با شناسه پایدار؛ 110809 ممنوع و بدون AccountId | VERIFIED |
| عنوان فارسی/انگلیسی | 81/81 عنوان مصوب و دارای lineage در Migration 0041 | VERIFIED |
| گروه/سطح/والد | 81/81 node؛ 61 حساب کل Level 2 و 20 حساب معین Level 3؛ شش گروه | VERIFIED در مدل سلسله‌مراتب |
| تفصیلی | Floating detail یک Dimension/Subledger است، نه AccountCode جدید | قرارداد معماری VERIFIED؛ ابعاد هر حساب هنوز نیازمند تکمیل |
| AccountClass | برای ویژگی Canonical حساب‌به‌حساب مقدار پذیرفته‌شده کامل اثبات نشده | UNRESOLVED / BLOCKED |
| Nature / NormalBalance | تنها جفت صریح یافت‌شده 5106 = Expense / DEBIT و آن هم DESIGN_ONLY است؛ 80 حساب دیگر مقدار پذیرفته‌شده ندارند | 80 BLOCKED؛ یک DESIGN_ONLY |
| Manual Journal | direct_posting_allowed=false در خط مبنای جاری؛ هیچ حسابی مجوز ثبت دستی مثبت ندارد | 81 BLOCKED |
| Opening Balance | Migration 0050 مسیر مستقل و version-bound ساخته؛ هیچ ALLOW عمومی از آن نتیجه نمی‌شود و ALLOW فقط برای ControlOnly leaf با Nature/NormalBalance حل‌شده قابل قبول است | 81 BLOCKED تا تصمیم/رکورد صریح |
| Automatic Posting | Migration 0053 زیرساخت Generic Posting را ایجاد کرده، اما 0 Accepted Rule و 0 active source validator در خط مبنا؛ 39 FE همچنان BLOCKED | 81 BLOCKED |
| Effective dating | تاریخ اثر برای حسابی از روی زمان درج/تصویب ساخته نمی‌شود؛ تاریخ‌های فاقد سند unresolved می‌مانند | BLOCKED هرجا منبع صریح وجود ندارد |

این سند فقط snapshot ممیزی است؛ نه تصمیم جدید مالک صادر می‌کند و نه حسابی را برای ثبت باز می‌کند.

## 2. شواهد خط مبنا

| موضوع | مرجع | SHA / Blob |
|---|---|---|
| سلسله‌مراتب منبع Canonical | WP06-P4H-7C-COA-RECONCILIATION-001 v0.4 | Git blob a1669c342a1ac45bbfac88f0ca05e56e6499622e |
| تصمیم‌های تکمیلی مالک | MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002 v0.1 | Git blob 5cff17a049894687faecc6e8a4ea3866840a93bf |
| عناوین دوزبانه مصوب | Migration 0041 | SHA-256 b8ea3d64e5220add4c408f884f4e4eada609a10430da86f319995f55c8de6288 |
| گروه/والد/سطح | Migration 0043 | SHA-256 d3dc10f3139e22f786d026947c8a4508d7b798c5f5f66c8546bb75d16ad89cc9 |
| Feature evidence دوازده‌گانه | Migration 0044 | SHA-256 b15626c27133231832faa2a7bc619946853fb44493e0e1d1bb466a86d0cc736e |
| فعال‌سازی Lifecycle برای ۸۱ حساب | Migration 0051 | SHA-256 06d808d1619d5e1f02e5df7155c174ca49588cf1845ccab481f9c9b1988abafc |
| Opening Balance eligibility | Migration 0050 | SHA-256 49a8ae3cb6b5a221d4a51efea290b9cabc6aa8bdeb292ed11972ba2a9e1d6dc1 |
| COA read model | Migration 0052 | SHA-256 7a42462527fd980516906a731c3304e39b51821bb89cf4997197d94d61bf998f |
| Generic GL / Posting core | Migration 0053 | SHA-256 ebfd28714b68176ed6228925bea7f8d48daf07b27758704b00752d15137c84fc |

## 3. ماتریس حساب‌به‌حساب

راهنمای ستون‌ها:
- AccountClass، Nature و NormalBalance فقط وقتی Canonical هستند که Feature Evidence با Source/Decision پذیرفته‌شده داشته باشند؛ عنوان و پیش‌شماره، مدرک ماهیت نیست.
- Manual، Opening و Automatic در این جدول وضعیت مجوز فعلی‌اند، نه وضعیت Active حساب.
- BLOCKED برای هر کانال به معنی مجاز نبودن ثبت در خط مبناست؛ با تصویب یک کانال، دو کانال دیگر خودکار باز نمی‌شوند.
- Level 2 = کل، Level 3 = معین. تفصیلی شناور از Dimension/Subledger تأمین می‌شود و AccountCode جداگانه نیست.
- ACTIVE* یعنی فقط Lifecycle از Migration 0051 فعال است؛ هیچ Posting right ایجاد نمی‌کند.

| کد | عنوان فارسی مصوب | Approved English title | گروه | سطح | والد | AccountClass | Nature | NormalBalance | Lifecycle | سند دستی | افتتاحیه | خودکار | یادداشت / محدودیت قطعی |
|---|---|---|---:|---|---|---|---|---|---|---|---|---|---|
| 1101 | صندوق | Cash | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 1102 | بانک | Bank | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 1103 | وجوه/مطالبات PSP | PSP Funds / Receivables | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Parent aggregate for 110302; summary node, no direct posting. |
| 110302 | مغایرت/تطبیق PSP | PSP Reconciliation / Clearing | 1 | معین (۳) | 1103 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | PSP control/clearing; three-way system–PSP–bank reconciliation; no netting or cash-in-transit substitution. |
| 1105 | حساب‌های دریافتنی مشتریان | Customer Accounts Receivable | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 110601 | طلب از تکنسین | Receivable from Technician | 1 | معین (۳) | 1106 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 110602 | سایر دریافتنی‌ها | Other Receivables | 1 | معین (۳) | 1106 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner disposition requires source and nature resolution; new usage remains blocked. |
| 110701 | پیش‌پرداخت تأمین‌کننده | Supplier Advances | 1 | معین (۳) | 1107 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | CONFLICT: approved title says Supplier Advances, while OWN-7C-043 says recoverable purchase tax and explicitly not supplier advance. Must remain blocked until title/meaning is reconciled. |
| 110702 | پیش‌پرداخت هزینه | Prepaid Expenses | 1 | معین (۳) | 1107 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Prepayment only with evidenced future economic benefit and recognition criteria. |
| 110703 | پرداخت تخصیص‌نیافته | Unallocated Payments | 1 | معین (۳) | 1107 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Unallocated outgoing payment; separate from 2107 unallocated incoming receipt. |
| 110801 | موجودی سایر کالاها | Other Goods Inventory | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Sole Inventory GL control; detailed inventory categories remain subledger-owned. |
| 110802 | موجودی دستگاه نو سریالی | Serialized New Device Inventory | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Inventory subledger classification only; not an independent GL control account. |
| 110803 | موجودی دست‌دوم | Used Device Inventory | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Used-device inventory classification; Trade-In ownership/recognition must be proven; separate from 2111. |
| 110804 | موجودی قطعات تعمیر | Repair Parts Inventory | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Repair-parts inventory subledger classification only. |
| 110805 | کالای در راه | Goods in Transit | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Goods-in-transit classification; evidence and control ownership required. |
| 110806 | موجودی معیوب/قرنطینه | Defective / Quarantined Inventory | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Defective/quarantined inventory classification; separate physical disposition required. |
| 110807 | دارایی مشروط تعمیر تکمیل‌شده و تحویل‌نشده | Conditional Asset: Completed Repair Not Yet Delivered | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Inactive in R1 by owner disposition; preserve history, no new posting. |
| 110808 | کسری موجودی در دست بررسی | Inventory Shortage Under Review | 1 | معین (۳) | 1108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Inventory shortage under investigation; suspense/control only, not direct/manual posting. |
| 1109 | مالیات خرید | Input Tax | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Input tax account; tax usage requires effective TaxMode and approved Tax Matrix; TaxMode=0 blocks all tax channels. |
| 1110 | وجوه در راه | Funds in Transit | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Physical cash-in-transit only; not bank or PSP transit. |
| 1201 | دارایی ثابت | Fixed Assets | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Fixed asset scope deferred to R2. |
| 1202 | استهلاک انباشته | Accumulated Depreciation | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Accumulated depreciation; fixed asset scope deferred to R2. |
| 2101 | تأمین‌کنندگان | Suppliers | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 2102 | پیمانکاران | Contractors | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner disposition is inactive/no new usage; Migration 0051 ACTIVE lifecycle does not grant use eligibility. |
| 2103 | بدهی GRNI کالایی | Goods Received Not Invoiced (GRNI) Payable | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Goods GRNI only; do not reuse for uninvoiced services. |
| 2104 | تسویه موقت موجودی منفی | Temporary Settlement of Negative Inventory | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Temporary negative-inventory settlement only with source, aging, accountable owner, clearing trigger and evidence. |
| 2105 | پیش‌دریافت مشتری | Customer Advances | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 2106 | سایر بدهی‌های جاری | Other Current Liabilities | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner disposition is inactive/no new usage; Migration 0051 ACTIVE lifecycle does not grant use eligibility. |
| 2108 | پورسانت پرداختنی | Commissions Payable | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 2109 | مالیات پرداختنی | Tax Payable | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Tax payable only under valid TaxMode and approved Tax Matrix; TaxMode=0 blocks tax posting. |
| 2110 | هزینه پرداختنی | Accrued Expenses Payable | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 2111 | بدهی فروشندگان TradeIn | Trade-In Vendor Payables | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Trade-In vendor payable; retain a separate linked purchase leg; no netting against 110803. |
| 2112 | اضافه صندوق در دست بررسی | Cash Overages Under Review | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Cash overage suspense pending investigation; no automatic income. |
| 2113 | مازاد شمارش موجودی در دست بررسی | Inventory Count Surplus Under Review | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Inventory count surplus suspense; not automatic income. |
| 2114 | بدهی خدمات دریافت‌شده و تأییدشده ولی فاکتورنشده | Payable for Received and Approved but Uninvoiced Services | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Accepted services liability only for received/approved services with provable obligation; design-only and FE-20 blocked. |
| 3101 | سرمایه مالک | Owner's Capital | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner's capital; equity mapping and opening treatment unresolved. |
| 3102 | جاری مالک | Owner's Current Account | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner current account; equity mapping and opening treatment unresolved. |
| 3103 | برداشت مالک | Owner's Drawings | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner drawings; equity mapping and opening treatment unresolved. |
| 3104 | نتیجه سال | Current Year Result | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Current-year result; closing/equity mapping unresolved. |
| 3105 | تعدیلات سنواتی | Prior-period Adjustments | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Prior-period adjustments; equity mapping and opening treatment unresolved. |
| 3199 | افتتاحیه موقت؛ مانده بی‌مدرک | Temporary Opening Balance; Unsupported Balance | 3 | کل (۲) | گروه 3 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Temporary opening-balance control only; not equity or income. Opening eligibility still separately blocked. |
| 4101 | فروش کالا | Goods Sales | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4102 | اجرت تعمیر | Repair Labor Revenue | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4103 | سایر خدمات | Other Services Revenue | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4104 | درآمد جانبی عملیاتی | Other Operating Ancillary Income | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4105 | سایر درآمد عملیاتی | Other Operating Income | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4106 | درآمد غیرعملیاتی | Non-operating Income | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 4107 | سود ناشی از اختلاف گردکردن | Rounding Difference Gain | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Rounding gain design-only; requires namespace/collision, event mapping and tests. |
| 5101 | کالای فروخته‌شده | Cost of Goods Sold | 5 | کل (۲) | گروه 5 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 5102 | قطعات تعمیر | Repair Parts Cost | 5 | کل (۲) | گروه 5 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 5103 | برون‌سپاری | Outsourcing Costs | 5 | کل (۲) | گروه 5 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 5104 | پورسانت مستقیم | Direct Commissions | 5 | کل (۲) | گروه 5 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 5105 | تعمیر مجدد/ضمانت | Rework / Warranty Costs | 5 | کل (۲) | گروه 5 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 5106 | زیان ناشی از اختلاف گردکردن | Rounding Difference Loss | 5 | کل (۲) | گروه 5 | UNRESOLVED | Expense (DESIGN_ONLY) | DEBIT (DESIGN_ONLY) | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Only explicit Nature/NormalBalance pair found: Expense / DEBIT, under exact owner decision; still DESIGN_ONLY, no effective date and no posting. |
| 6101 | اجاره | Rent Expense | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 6102 | آب، برق و ارتباطات | Utilities and Communications | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 6103 | حقوق | Salaries and Wages | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Payroll scope is deferred; operational commission is separate from payroll. |
| 6104 | هزینه اداری/عمومی و اقلام کم‌اهمیت Landed Cost | Administrative / General Expenses and Low-value Landed Cost Items | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Mixed administrative/general expense and low-value landed-cost items; recognition/capitalisation split remains unresolved. |
| 6105 | استهلاک | Depreciation Expense | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Depreciation expense; fixed asset scope deferred to R2. |
| 6106 | کارمزد بانک | Bank Fees | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 6107 | کارمزد PSP | PSP Fees | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 6108 | حساب تجمیعی غیرقابل ثبت مستقیم | Aggregated Account — No Direct Posting | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Aggregate parent for 610801; structural summary node, not directly postable. |
| 610801 | هزینه کسری قطعی ثبت‌پذیر پس از احراز علت | Confirmed and Attributable Inventory Shortage Expense | 6 | معین (۳) | 6108 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Confirmed and attributable inventory shortage expense only after cause, ownership and independent approval are evidenced. |
| 6201 | ضایعات/مفقودی | Scrap / Loss | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Scrap/loss requires cause classification and evidence; do not infer recovery vs expense. |
| 6202 | کسری/تعدیل موجودی | Inventory Shortage / Adjustment | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Parent for 620201; structural summary node, not directly postable. |
| 620201 | معین در دست بررسی | Subaccount Under Review | 6 | معین (۳) | 6202 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Inactive in R1 by owner disposition; preserve history, no new posting. |
| 6203 | کاهش ارزش | Impairment | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | No account-specific accepted evidence completes Nature, NormalBalance, AccountClass and channel eligibility; keep fail-closed pending exact owner/source evidence. |
| 1104 | اسناد دریافتنی (چک) | Notes Receivable (Cheques) | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved cheque header; parent with children, non-postable. |
| 110401 | چک دریافتی نزد صندوق | Cheques Received and Held in Cash Office | 1 | معین (۳) | 1104 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved cheque lifecycle role: received and held; canonical nature/balance and event crosswalk still blocked. |
| 110402 | چک واگذارشده به بانک | Cheques Endorsed to Bank | 1 | معین (۳) | 1104 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved cheque lifecycle role: endorsed/transferred to bank; canonical nature/balance and event crosswalk still blocked. |
| 110403 | چک در جریان وصول | Cheques Pending Collection | 1 | معین (۳) | 1104 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved cheque lifecycle role: pending collection; canonical nature/balance and event crosswalk still blocked. |
| 110404 | چک برگشتی در انتظار تعیین تکلیف | Returned Cheques Pending Resolution | 1 | معین (۳) | 1104 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved cheque lifecycle role: returned cheque pending resolution; restore receivable only once, after verified return. |
| 1106 | دریافتنی‌های غیرتجاری | Non-trade Receivables | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved non-trade receivables header; parent with children, non-postable. |
| 1107 | پیش‌پرداخت‌ها | Prepayments | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved prepayments header; parent with children, non-postable. |
| 1108 | موجودی کالا | Inventory | 1 | کل (۲) | گروه 1 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Owner-approved Inventory header; parent with children, non-postable. |
| 2107 | دریافت تخصیص‌نیافته | Unallocated Receipts | 2 | کل (۲) | گروه 2 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Unallocated incoming receipt; explicitly not Refund Payable. |
| 4201 | برگشت از فروش | Sales Returns | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Draft contra-revenue account; no posting until title/reason and rules are accepted. |
| 4202 | تعدیلات کاهنده غیر از برگشت/تخفیف | Other Reducing Adjustments Excluding Returns / Discounts | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Draft contra-revenue account; no posting until title/reason and rules are accepted. |
| 4203 | تخفیفات فروش | Sales Discounts | 4 | کل (۲) | گروه 4 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Draft contra-revenue account; no posting until title/reason and rules are accepted. |
| 6204 | کد تاریخی ۶۲۰۴ (غیرفعال) | Historical Code 6204 (Inactive) | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Historical inactive code; no new use. |
| 6205 | کد تاریخی ۶۲۰۵ (غیرفعال) | Historical Code 6205 (Inactive) | 6 | کل (۲) | گروه 6 | UNRESOLVED | UNRESOLVED / BLOCKED | UNRESOLVED / BLOCKED | ACTIVE* | BLOCKED | BLOCKED | BLOCKED | Historical inactive code; no new use. |

## 4. مغایرت‌ها و Blockerهای صریح

1. **110701 — تعارض عنوان/ماهیت تجاری:** Migration 0041 عنوان مصوب «پیش‌پرداخت تأمین‌کننده» دارد، اما OWN-7C-043 در 7C v0.4 آن را مالیات خرید قابل بازیافت می‌داند و صریحاً Supplier Advance بودن را رد می‌کند. تا تعیین تکلیف مالک، نه Nature و نه NormalBalance و نه مصرف عملیاتی آن نباید از عنوان فعلی نتیجه شود.
2. **2102 و 2106 — Lifecycle در برابر استفاده:** Migration 0051 هر دو را ACTIVE کرده است؛ این تصمیم فقط وضعیت Lifecycle است. تصمیم مالک قبلی مبنی بر عدم استفاده جدید/غیرفعال‌بودن عملیاتی باید به‌صورت usage restriction جدا بماند و هیچ سندی نباید صرفاً به دلیل ACTIVE بودن، آن‌ها را مصرف کند.
3. **1104/1106/1107/1108 و والدهای 1103/6108/6202:** عنوان و روابط ساختاری موجود است، اما مقدار AccountClass/Nature/NormalBalance را نباید از والدبودن یا عنوان استنتاج کرد. والد دارای فرزند مستقیم‌ثبت‌پذیر نیست.
4. **3101–3105:** ماهیت دقیق حقوق مالکانه، NormalBalance و نگاشت افتتاحیه/بستن سال نیازمند تصمیم مستقل است؛ همه همچنان BLOCKED.
5. **2114، 4107 و 5106:** تصمیم/طراحی محدود، مجوز ثبت نیست. 2114 به FE-20، 4107/5106 به collision و rule/test نیاز دارند؛ 5106 فقط Expense/DEBIT را در سطح طراحی دارد.
6. **4201–4203:** عنوان‌ها وجود دارند اما وضعیت Draft و مجوز ثبت ندارند.
7. **110802–110806:** طبقه‌بندی‌های زیرمعین موجودی‌اند و نباید به‌عنوان حساب‌های کنترل مستقل GL استفاده شوند؛ تنها 110801 کنترل موجودی GL است.
8. **EffectiveFrom/EffectiveTo:** از تاریخ ثبت Migration، تاریخ تأیید مالک یا تاریخ اجرای تست ساخته نمی‌شود؛ هر حساب فاقد منبع تاریخ اثر باید BLOCKED باقی بماند.

## 5. معیار تکمیل برای 0054

برای هر یک از ۸۱ حساب:
- AccountCode/AccountId، عنوان دوزبانه، گروه، Level و Parent باید با شواهد فعلی پیوند داده شوند.
- AccountClass، Nature و NormalBalance باید یا VERIFIED با SourceRef/DecisionRef و locator باشند، یا UNRESOLVED/BLOCKED با دلیل و شرط رفع.
- Postable و DirectPostingAllowed مستقل نگهداری شوند؛ Header/Parent با وجود ACTIVE بودن نباید مستقیم ثبت‌پذیر شود.
- Manual Journal، Opening Balance و Automatic Posting سه کانال مستقل‌اند؛ ALLOW در یک کانال، مجوز دو کانال دیگر نیست.
- Opening Balance باید از جدول موجود opening_balance_account_eligibility در Migration 0050 استفاده کند؛ نباید authority دوم یا bypass ایجاد شود.
- Automatic Posting به‌صورت رویداد/خط و با شرط Accepted Rule + Active source validator تصمیم‌گیری می‌شود، نه با یک مجوز blanket برای همه رویدادها.
- همه رکوردها باید به تعریف نسخه‌دار حساب، منبع/تصمیم، تاریخ اثر و Test ID دقیق متصل باشند.
- هر مقدار نامعلوم باید explicit BLOCKED بماند و علت، مسئول رفع، شرط رفع، تست منفی و شواهد لازم داشته باشد.

## 6. وضعیت

- 81/81 account identity, title and hierarchy: VERIFIED.
- AccountClass: OPEN / BLOCKED.
- Nature and NormalBalance: 80 OPEN / BLOCKED; 5106 DESIGN_ONLY (Expense / DEBIT).
- Manual Journal: 81 BLOCKED.
- Opening Balance: 81 BLOCKED pending explicit version-bound eligibility.
- Automatic Posting: 81 BLOCKED; zero accepted Posting Rules and zero active source validators.
- Posting Release: NOT GRANTED.
- This audit does not authorize SQL/DDL or production database apply.
