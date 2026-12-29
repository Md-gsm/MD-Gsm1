# MDG-ACC-COA-DOMAIN-CANONICAL-0060-IMPLEMENTATION-AND-VERIFICATION-001

## وضعیت

| مشخصه | مقدار |
|---|---|
| Version | 0.1 |
| تاریخ | 2026-12-29 |
| دامنه | Accounting / Canonical Account Definition |
| Migration | 0060 |
| فایل SQL | `database/migrations/0060_accounting_coa_domain_field_evidence.sql` |
| Branch | `accounting/coa-full-domain-evidence-0060-20261229` |
| Base commit | `b0412b87a01068728be2e04b6fa1a7aa029d645a` |
| SQL SHA-256 | `beacaf2579ad57228faa329f9fe2765e1e17a743f64e8a486fca9d55a63cb170` |
| وضعیت اجرا | پیاده‌سازی در شاخهٔ Draft؛ اثبات نهایی و تأیید ناظر در انتظار |
| مالک دامنه | Accounting |
| محدودهٔ فعال‌سازی | فقط Canonical evidence و read model؛ هیچ Posting Releaseای صادر نمی‌شود |

این سند محدودهٔ پیاده‌سازی Migration 0060 را ثبت می‌کند. تا پیش از موفقیت CI روی head نهایی، این سند ادعای قبولی PostgreSQL 18 یا تکمیل Verification ندارد.

## 1. مسئله و وابستگی

Domain در `CanonicalAccountAttributes` قرارداد ۳۰ فیلدی دارد، ولی مسیر قبلی COA عمدتاً ۱۲ ویژگی فنی را با نام‌های Feature Evidence نگه می‌داشت. آن ۱۲ ویژگی برای کنترل‌های سازگاری Migration 0058 و 0059 لازم‌اند، اما به‌تنهایی تمام قرارداد Domain را نشان نمی‌دهند.

Migration 0060 قرارداد Domain را بدون حذف یا بازنویسی آن ۱۲ ویژگی، به مدل شواهد نسخه‌دار حساب متصل می‌کند. کلید هر شاهد، دقیقاً `AccountCode + DefinitionVersion + FieldName` است.

## 2. قرارداد ۳۰ فیلدی

ترتیب فیلدها از `CanonicalAccountAttributes.RequiredFields` خوانده و در SQL، API و تست به همان ترتیب تثبیت شده است:

`AccountId`, `AccountCode`, `TitleFa`, `TitleEn`, `ParentAccountId`, `Level`, `AccountClass`, `Nature`, `NormalBalance`, `Postable`, `DirectPostingAllowed`, `Status`, `EffectiveFrom`, `EffectiveTo`, `SubledgerType`, `FinancialEventEligibility`, `TaxMode`, `TaxTreatment`, `RecognitionGate`, `ReconciliationPolicy`, `AgingPolicy`, `StatementMapping`, `SourceReference`, `DecisionReference`, `ChangeRequestReference`, `DefinitionVersion`, `AuditReference`, `TaxModeConstraint`, `RecognitionRule`, `Dimensions`.

فهرست `RequiredVerifiedFields` در Domain دقیقاً ۲۱ فیلد است:

`AccountId`, `AccountCode`, `TitleFa`, `Level`, `AccountClass`, `Postable`, `DirectPostingAllowed`, `Status`, `EffectiveFrom`, `SubledgerType`, `FinancialEventEligibility`, `TaxMode`, `TaxTreatment`, `RecognitionGate`, `ReconciliationPolicy`, `AgingPolicy`, `StatementMapping`, `SourceReference`, `DecisionReference`, `DefinitionVersion`, `AuditReference`.

## 3. ساختار شواهد و قواعد صحت

جدول `accounting.coa_account_canonical_field_evidence` برای هر فیلد این موارد را نگه می‌دارد: وضعیت، مقدار Canonical، candidate مستقل، نوع منبع، وضعیت اعتبار منبع، شناسه و نسخهٔ منبع، locator، تصمیم و نسخهٔ تصمیم، و rationale.

وضعیت‌های مجاز:

- `VERIFIED`: مقدار با همان نسخهٔ تعریف و منبع پذیرفته‌شده تطبیق دارد؛ مقدار تهی پذیرفته نیست.
- `NOT_APPLICABLE`: مقدار Canonical و candidate تهی هستند و rationale روشن دارد.
- `UNRESOLVED`: حقیقت هنوز تعیین نشده؛ rationale اجباری است.
- `BLOCKED`: مقدار یا مسیر فعلاً اجازهٔ استفاده ندارد؛ rationale اجباری است.

قواعد داده:

1. کلید یکتا و FK به همان نسخهٔ immutable تعریف حساب برقرار است.
2. منبع و تصمیم، در صورت ارجاع، باید به رکورد دقیق `coa_decision_evidence` متصل باشند.
3. مقدارهای definition-backed در Trigger با منبع جاری/نسخهٔ دقیق مقایسه می‌شوند؛ مقدار candidate جای مقدار Canonical نمی‌نشیند.
4. Evidence ویرایش یا حذف نمی‌شود؛ اصلاح فقط با نسخهٔ جدید AccountDefinition و شواهد کامل آن انجام می‌شود.
5. Constraint Trigger به‌صورت deferred اجازهٔ commit هیچ AccountDefinition جدیدی را بدون دقیقاً ۳۰ ردیف متمایز Domain نمی‌دهد.
6. نسخه‌گذاری و درج evidence از advisory lock مشترک COA استفاده می‌کنند تا append هم‌زمان نتواند شاهد را به نسخهٔ اشتباه متصل کند.

## 4. اثر روی ۸۱ حساب

Migration در زمان اعمال، برای ۸۱ حساب قابل استفاده، ۳۰ رکورد نسخه‌وابسته در نسخهٔ جاری تولید می‌کند؛ نمای جاری ۲۴۳۰ ردیف دارد. شواهد نسخه‌های بعدی append-only هستند و نسخه‌های پیشین باید با ۳۰ ردیف کامل خود حفظ شوند؛ بنابراین تعداد کل جدول شواهد پس از تست‌های هم‌زمانی می‌تواند از ۲۴۳۰ بیشتر باشد. ۱۲ feature قدیمی حفظ می‌شوند.

مقادیر نامعلوم یا فاقد منبع پذیرفته‌شده به‌صورت `UNRESOLVED` یا `BLOCKED` با rationale ثبت می‌شوند. Migration هیچ Nature، NormalBalance، تاریخ اثرگذاری، TaxMode، RecognitionGate، StatementMapping یا سیاست سنی را از حدس یا candidate به مقدار تأییدشده ارتقا نمی‌دهد.

شناسهٔ ممنوع `110809` همچنان خارج از مدل Account است؛ `2115` ایجاد نمی‌شود؛ تعارض‌های قبلی مانند `110701` و طراحی محدود `5106` بدون ارتقای ناخواسته حفظ می‌شوند.

## 5. مرز Manual و Automatic

### Manual Journal

تابع `accounting.manual_journal_assert_domain_canonical_fields` برای هر ALLOW، نسخهٔ جاری و دقیق حساب را قفل و اعتبارسنجی می‌کند. شرط ALLOW عبارت است از:

- دقیقاً ۳۰ فیلد متمایز برای همان AccountCode و DefinitionVersion؛
- هیچ فیلد `UNRESOLVED` یا `BLOCKED` نباشد؛
- تمام ۲۱ فیلد همیشگی `RequiredVerifiedFields` وضعیت `VERIFIED` داشته باشند؛
- هرگاه `Postable=true` باشد، چهار فیلد شرطی `Nature`، `NormalBalance`، `TaxModeConstraint` و `RecognitionRule` نیز باید `VERIFIED` باشند؛ این شرط با `CanonicalAccountAttributes.IsCompleteFor` هم‌تراز است؛
- شواهد Owner decision و پیوند تصمیم/حساب همچنان از مسیر موجود 0057/0059 تبعیت کنند.

این گیت به‌تنهایی مجوز کارمند نیست و `DirectPostingAllowed` را تغییر نمی‌دهد. سیاست Manual همچنان `RESTRICTED` است. Migration هیچ ALLOWای seed نمی‌کند؛ ۸۱ حساب Manual باید BLOCKED باقی بمانند تا تصمیم مستقل و نسخه‌وابستهٔ مالک ثبت شود.

### Automatic Posting

Migration 0060 هیچ Rule، Source Validator یا رویداد مجاز جدیدی ایجاد نمی‌کند و Writer را فعال نمی‌کند. همهٔ قواعد Migration 0053 و 7B همچنان لازم‌اند. Automatic همچنان BLOCKED/EVENT_SCOPED و بدون مجوز حساب‌عام باقی می‌ماند.

### Opening Balance

مرجع Opening Balance همان Migration 0050 است. Migration 0060 جدول یا مجوز موازی برای Opening ایجاد نمی‌کند.

## 6. Read Model، API و Desktop

نمای موجود `accounting.coa_current_chart_of_accounts` با ستون افزودهٔ `canonical_field_evidence` توسعه می‌یابد. Runtime فقط از همان View موجود می‌خواند و به جدول شواهد جدید یا تابع assertion دسترسی مستقیم نمی‌گیرد.

قرارداد COA از `ChartOfAccounts/2.0` به `ChartOfAccounts/2.1` ارتقا می‌یابد. Query Store، قرارداد Server، Wire DTO و API Client هر ۳۰ شاهد را منتقل و ساختار آن را اعتبارسنجی می‌کنند. Desktop نیز ۱۲ feature سازگاری را جدا از ۳۰ فیلد Domain نمایش می‌دهد؛ وضعیت unresolved، candidate، منبع، locator، تصمیم و rationale قابل مشاهده است.

## 7. اثبات‌ها و معیار پذیرش

فایل اثبات PostgreSQL:

`tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-domain-field-evidence-0060-proof.sql`

Runner لینوکس:

`scripts/ci/test_accounting_coa_domain_fields_0060.sh`

Validator ایستا:

`scripts/ci/validate_accounting_coa_domain_fields_0060.py`

Runner و checksum Windows نیز در `scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1` و `scripts/ci/Test-AccountingCoa0060Checksum.ps1` قرار گرفته‌اند.

معیارهای قبولی روی head نهایی:

- Migration history دقیقاً `51|60` و replay بدون اعمال مجدد؛
- SHA-256 فایل SQL با migration ledger و manifest برابر؛
- PostgreSQL 18 disposable proof: نمای جاری ۸۱ حساب و ۲۴۳۰ فیلد؛ تمام گروه‌های نسخه‌ای ذخیره‌شده دقیقاً ۳۰ فیلد و بدون نسخهٔ یتیم باشند؛
- رد append جدید بدون ۳۰ شاهد؛
- رد UPDATE/DELETE/TRUNCATE شواهد؛
- رد Manual ALLOW برای حساب جاری دارای Canonical ناقص؛
- حفظ ۸۱ Manual BLOCKED و همهٔ Posting gateها؛
- خواندن ۸۱ ردیف/۳۰ فیلد از Runtime view و عدم دسترسی مستقیم به منبع؛
- قبولی Linux و Windows، تمام تست‌های C# مرتبط و بازبینی مستقل PR head نهایی.

**وضعیت فعلی:** موارد بالا به کد و CI متصل شده‌اند؛ نتایج اجرای نهایی هنوز ثبت نشده و باید از runهای دقیق همین PR head به‌دست آید.

## 8. محدودیت‌های صریح

این Migration مجوز production apply نیست؛ Manual ALLOW seed نمی‌کند؛ منبع یا دادهٔ مالی تولید نمی‌کند؛ قواعد Automatic را فعال نمی‌کند؛ Opening Balance را تغییر نمی‌دهد؛ سطح دسترسی Runtime را گسترش نمی‌دهد و Go-Live را مجاز نمی‌کند.


### مرز تأیید فیلدهای فاقد منبع ساختاریافته

هشت فیلد `TaxMode`، `TaxTreatment`، `RecognitionGate`، `AgingPolicy`، `StatementMapping`، `DecisionReference`، `ChangeRequestReference` و `AuditReference` در projection مستقیم `AccountDefinition` نیستند. وضعیت `VERIFIED` برای آن‌ها فقط وقتی مجاز است که در `coa_account_definition_sources` یک رکورد immutable و مختص همان فیلد وجود داشته باشد؛ حساب و نسخهٔ تعریف، نام attribute، مقدار JSON، نوع/وضعیت منبع، source ref/version، decision ref/version و source locator باید دقیقاً با رکورد Canonical برابر باشند. ارجاع عمومی یا منبع نامرتبط کافی نیست و در نبود این تطبیق، فیلد باید `UNRESOLVED` یا `BLOCKED` بماند. اثبات PostgreSQL تلاش منفی با منبع عمومی نامرتبط را رد می‌کند و اثبات 0057 مسیر مثبت Owner Decision با source rowهای field-specific را پوشش می‌دهد.
