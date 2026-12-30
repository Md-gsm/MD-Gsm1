# الحاقیه Cross-Audit برای اصلاح تناقض‌های COA مرحله اول

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-WP06-7B-7C-7D-RECONCILIATION-ADDENDUM-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-30 |
| مبنای ممیزی | MDG-WP06-7B-7C-7D-CROSS-AUDIT-001 v0.2 (CR-001..CR-023) به‌علاوه این الحاقیهٔ supersession و تصمیم‌های PR #320 |
| ماتریس اجرایی | coa-7b-v2.json |
| وضعیت | تناقض‌های مشخص‌شده در جدول زیر reconciled؛ موضوعات خارج از دامنه همچنان باز |

## 1. هدف و نحوه استفاده

این الحاقیه به Cross-Audit v0.2 (CR-001..CR-023) متصل است و فقط تناقض‌های متنی/وضعیتی ایجادشده پس از تصمیم‌های مالک 2026-12-30 را تعیین تکلیف می‌کند. Cross-Auditهای قبلی، workpaperهای منبع و فایل‌های تاریخی حذف یا بازنویسی نشده‌اند.

این سند «رفع تناقض» را با «تکمیل Canonical»، «پذیرش Posting Rule»، «تأیید حرفه‌ای حسابداری/مالیات» یا «Posting Release» یکی نمی‌داند.

## 2. تعیین تکلیف CRهای مرتبط

| CR قدیمی | موضوع | اصلاح جاری | وضعیت پس از این الحاقیه |
|---|---|---|---|
| CR-002 | 110701 / TaxMode | نقش‌های 1109، 110701 و 2109 در سطح طراحی مشخص‌اند؛ TaxMode=0 همچنان software block است | تعارض نقش حل شد؛ اجرای Tax Matrix باز |
| CR-004 | 2102 | Migration 0051 چرخه‌عمر ACTIVE را مقرر کرده؛ محدودیت Canonical/No Posting باقی است | عبارت lifecycle غیرفعال superseded؛ Posting مسدود |
| CR-005 | 2106 / 2107 | 2106 ACTIVE با محدودیت Canonical/No Posting؛ 2107 دریافت ورودی تخصیص‌نیافته است | بیان lifecycle اصلاح شد؛ تطبیق 2107 باز |
| CR-007 | 2101 / 2102 / 2103 / 2114 / FE-20 | 2102 ACTIVE ولی No Posting؛ 2114 فقط DESIGN_ONLY برای service GRNI؛ 5103 counterpart نامشخص | تناقض lifecycle رفع شد؛ FE-20 همچنان BLOCKED |
| CR-010 | OWN-7C-041/042 و حقوق مالکانه | تصمیم مکمل مالک نقش و NormalBalance طراحی 3101–3105 را تعیین کرده است | ابهام طراحی superseded؛ Canonical و mapping رویداد باز |
| CR-012 | 3101–3104 | نقش‌های 3101–3105 در سطح طراحی پذیرفته‌اند؛ 3199 کنترل موقت افتتاحیه است | عبارت «نقش unresolved» برای طراحی superseded؛ FE-38 mapping باز |
| CR-013 | 6204 / 6205 | Lifecycle هر دو ACTIVE طبق 0051؛ محدودیت تاریخی Canonical/No Posting حفظ است | بیان lifecycle اصلاح شد؛ استفاده مجدد ممنوع |
| CR-014 | 110808 / 620201 | 620201 ACTIVE با محدودیت Canonical/No Posting؛ مسیر موازی کسری نیست | عبارت lifecycle غیرفعال superseded؛ FE-16 clearing باز |
| CR-019 | 4201–4203 / 4107 / 5106 | نقش‌های 4201–4203 و ContraRevenue/DEBIT صرفاً design-level پذیرفته‌اند | نقش طراحی مشخص؛ DRAFT، ReasonCode و posting mapping باز |
| CR-022 | 1109/2109 TaxMode و TradeIn | نقش کنترل ورودی/خروجی مالیات تعیین شد؛ TradeIn با 110803/2111 بدون netting می‌ماند | تعارض نقش مالیات رفع؛ Tax/TradeIn execution باز |

## 3. CRهایی که این الحاقیه نمی‌بندد

موارد زیر عمداً با وضعیت قبلی خود باقی می‌مانند و نباید از تصمیم‌های #320 به‌عنوان بستن آن‌ها برداشت شود:

- CR-001: مرجع/منبع FE-09 و رابطه منبعی دارایی ثابت.
- CR-003: تکمیل قرارداد COA/Subledger موجودی 110801–110806.
- CR-006: Source Crosswalk چرخه چک 110401–110404.
- CR-008 و CR-009: قواعد تسویه، aging و clearing کسری/مازاد.
- CR-011: رویدادهای R2 دارایی ثابت.
- CR-015: هویت نهایی TXT/XLSX و پذیرش source evidence.
- CR-016 و CR-018: اثبات AccountId/Parent/Level و سلسله‌مراتب.
- CR-017: تکمیل همه Nature/NormalBalance/eligibilityها حساب‌به‌حساب؛ Domain evidence فقط وضعیت اثبات هر فیلد را ثبت می‌کند و مقدار نامعلوم را حدس نمی‌زند.
- CR-020: قراردادهای GL/Subledger و reconciliation که هنوز ناقص‌اند.
- CR-021: اصلاح referenceهای OWN-7C-039، به همان حدود منبعی ثبت‌شده.
- CR-023: نگاشت TradeIn 110803/2111 و شواهد عملیاتی مبدأ.

## 4. تطبیق فنی 7B v2

نسخه 2، نسخه جاری Domain برای نمایش تصمیم‌های فوق است. نسخه 1 به علت pin شدن hash در Migration 0047 بدون تغییر نگهداری می‌شود.

تضمین‌های ساختاری v2:
- 39 رویداد دقیقاً؛ 31 disposition field برای هر رویداد.
- صفر Accepted Positive Posting Rule.
- Posting Release = NOT_GRANTED و Runtime Posting = false.
- هر 78 slot بدهکار/بستانکار رویدادها BLOCKED و بدون AccountCode/candidate mapping.
- تمام Candidateها MappingSide=UNASSIGNED و PostingEligible=false.
- lineage تصمیم‌های پایه و مکمل برای FE-06، FE-13، FE-16، FE-20، FE-27 و FE-38.
- هیچ account candidate با disposition چرخه‌عمر INACTIVE/INACTIVE_R1 وجود ندارد؛ محدودیت‌های Canonical/No Posting جداگانه ثبت می‌شوند.

## 5. مرز پذیرش

این الحاقیه فقط با اجرای تست‌های Domain، اعتبارسنجی مستقل v2، حفظ hash تاریخی v1/0047، کنترل SHA256SUMS، اجرای workflowهای دقیق Linux/Windows و بازبینی مستقل head نهایی قابل پذیرش است.

این سند موارد زیر را تأیید نمی‌کند:
- Canonical کامل هیچ‌یک از 81 حساب؛
- فعال بودن Manual Journal یا Automatic Posting؛
- TaxMode مثبت یا اجرای مالیات؛
- مثبت‌شدن هرکدام از 39 رویداد؛
- production apply، Posting Release یا Go-Live.

**خلاصه:** تناقض‌های شناخته‌شدهٔ وضعیت و عبارت در محدودهٔ تصمیم‌های #320 اصلاح شده‌اند؛ blockerهای حقیقی Canonical، منبع، زیرمعین، رویداد و اجرای مالیاتی/Posting همچنان باز و fail-closed هستند.


## 8. مراجع جاری و supersession lifecycle

- 7C جاری: `WP06-P4H-7C-COA-RECONCILIATION-001 v0.5`؛ v0.4 برای سابقه نگهداری می‌شود.
- 7B Closure جاری: `MDG-WP06-7B-POSTING-RULE-CLOSURE-001 v0.3`؛ v0.2 snapshot تاریخی است.
- ماتریس اجرایی Domain: `coa-7b-v2.json`؛ فایل v1 و Migration 0047 برای provenance تاریخی دست‌نخورده‌اند.
- بستهٔ یکپارچهٔ جاری: `MDG-WP06-7B-7C-7D-INTEGRATED-001 v0.7`؛ نسخه v0.6 فقط historical snapshot است.

تصمیم Migration 0051 تمام 81 حساب usable را از نظر `account_status` برابر ACTIVE کرده است؛ این موضوع درباره 110602، 110807، 2102، 2106، 620201، 6204 و 6205 نیز صادق است. 110809 خارج از دامنه و PROHIBITED است. محدودیت‌های منبع/ماهیت یا Canonical/No Posting این حساب‌ها پابرجاست و ACTIVE بودن lifecycle مجوز Posting محسوب نمی‌شود.
