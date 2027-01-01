# MDG-ACC-COA-OWNER-DECISION-FIELD-BINDING-0064-RESERVATION-001

## درخواست رزرو Migration 0064 — اتصال تصمیم مالک به فیلد Canonical و واژگان AccountClass

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-COA-OWNER-DECISION-FIELD-BINDING-0064-RESERVATION-001 |
| Version | 0.1 |
| تاریخ درخواست | 2027-01-01 |
| Custody / Migration registry | WG-0 |
| مالک داده و schema | Accounting |
| وضعیت | WG-0 APPROVED — RESERVED; SQL NOT AUTHORIZED |
| Issue اصلی | #330 |
| Issue وابسته و مستقل | #331 — TaxMode / TaxTreatment ownership |
| Issue مستقل پذیرش | #332 — چهار مانع cross-module در Finance 7D |
| Baseline | `main` پس از PR #333: `3435d19036f375547cd612fff0d17a5dc6d9efe9` |
| Migration پیشنهادی | 0064 |
| مسیر پیشنهادی SQL | `database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql` |

## 1. مبنای رزرو

ممیزی PostgreSQL 18 برای baseline فوق، 81 حساب قابل استفاده و دقیقاً 30 فیلد برای هر حساب (2,430 ردیف) را استخراج کرده است. Migration 0062 تصمیم‌های تعارض را به AccountCode، AccountId، DefinitionVersion و ConflictId متصل می‌کند؛ اما اتصال enforce‌شده به FieldName و ExpectedValue ندارد.

در نتیجه، تصمیم تعارضِ پذیرفته‌شده به‌تنهایی اثبات مقدار یا وضعیت یک فیلد Canonical نیست. همچنین `AccountClass` در Domain فعلی یک `string?` آزاد است؛ واژگان کنترل‌شده، تعریف معنایی و قواعد سازگاری نسخه‌دار ندارد. هر 81 ردیف AccountClass هنوز UNRESOLVED است و candidateهای خام یا فایل‌های بازسازی‌شده نباید خودکار Canonical شوند.

## 2. دامنه پیشنهادی Migration 0064

### 2.1 اتصال دقیق تصمیم به فیلد

لایه‌ای append-only برای اتصال دقیق زیر ایجاد شود:

`AccountCode + AccountId + DefinitionVersion + ConflictId + FieldName + ExpectedValue + DecisionRef/Version + SourceRef/Version/Locator`

دیتابیس باید همه اجزا را به منبع immutable، کاتالوگ نسخه‌دار و snapshot همان نسخه AccountDefinition متصل کند. ExpectedValue باید با مقدار دقیق همان FieldName در همان نسخه تطبیق داشته باشد.

وضعیت اتصال تصمیم باید از وضعیت Canonical و از مجوز Posting جدا باشد. ثبت اتصال یک تصمیم در حالت DESIGN_ONLY یا BLOCKED نباید FieldEvidence را به VERIFIED ارتقا دهد. VERIFIED شدن تنها با شاهد صریح و پذیرفته‌شده برای همان حساب، نسخه، فیلد و مقدار مجاز است.

منبع generic، stale، فاقد pin، PROPOSAL_ONLY، SOURCE_SNAPSHOT-only، locator نامرتبط یا تصمیم مربوط به حساب/فیلد/نسخه دیگر برای VERIFIED کافی نیست.

### 2.2 واژگان کنترل‌شده AccountClass

قرارداد واژگان باید نسخه‌دار و شامل این موارد باشد:
- کد ماشینی پایدار و یکتا؛
- عنوان نمایشی؛
- تعریف معنایی و مرز کاربرد؛
- جایگاه گزارشگری مالی؛
- سازگاری صریح با Nature و دیگر طبقه‌بندی‌ها؛
- منبع و تصمیم صریح Owner/Architecture برای تصویب و تغییر.

AccountClass باید از Nature، lifecycle Status، PostingEligibility، نقش Control/Suspense و وضعیت نگهداری تاریخی مستقل باشد. استفاده ضمنی از پیش‌شماره یا عنوان حساب ممنوع است.

این رزرو هیچ کلاس یا مقدار AccountClass را پیشنهاد یا seed نمی‌کند. ابتدا واژگان و معنا باید با تصمیم صریح Owner و Architecture تصویب شوند؛ تا آن زمان همه 81 مقدار UNRESOLVED می‌مانند.

در طراحی واژگان باید بدون استنتاج از prefix/title، شناسه‌های افزوده 1104، 1106، 1107، 1108، 2114 و 5106 و همچنین 3199 تعیین تکلیف شوند. 3199 کنترل موقت افتتاحیه است، نه سرمایه یا حقوق مالکانه. چهار سرفصل ساختاری نیز Nature و NormalBalance از نوع NOT_APPLICABLE دارند و نباید به کلاس حساب قابل ثبت تبدیل شوند.

### 2.3 تصمیم طراحی، Canonical و Posting

نقش و سمت طراحی پذیرفته‌شده برای 3101–3105، 4201–4203 و 5106 به‌تنهایی Canonical VERIFIED یا مجوز ثبت نیست. سایر فیلدها، از جمله AccountClass، EffectiveFrom، Subledger، Dimensions، Recognition و Tax، مستقل می‌مانند. هیچ Postable، DirectPostingAllowed یا مجوز Manual/Opening/Automatic از این رزرو ایجاد نمی‌شود.

## 3. آزمون‌های الزامی

PostgreSQL 18 disposable proof روی Linux و Windows باید شامل موارد زیر باشد:
1. پذیرش اتصال فقط با تطبیق دقیق AccountCode، AccountId، DefinitionVersion، ConflictId، FieldName، ExpectedValue، DecisionRef/Version و SourceRef/Version/Locator؛
2. رد جداگانه mismatch برای هر جزء، فیلد نامعتبر و ExpectedValue ناسازگار با snapshot؛
3. رد DecisionRef/Version ناموجود، stale، unpinned یا فاقد source hash/blob pin معتبر؛
4. رد source/locator generic، نادرست، متعلق به فیلد/حساب دیگر، PROPOSAL_ONLY یا SOURCE_SNAPSHOT-only؛
5. اثبات عدم ارتقای DESIGN_ONLY/BLOCKED به VERIFIED از طریق binding به‌تنهایی؛
6. رد duplicate، replay با payload یکسان به عنوان درج تازه و replay با payload تغییرکرده؛
7. رد UPDATE، DELETE و TRUNCATE شواهد و واژگان؛
8. رقابت واقعی دو session بین ثبت binding و append نسخه AccountDefinition با همان advisory lock حساب؛
9. rollback اتمیک شکست میانی و حفظ تاریخچه؛
10. رد کد AccountClass تأییدنشده، label/semantic ناقص، جایگاه مالی نامعتبر و سازگاری متناقض با Nature؛
11. حفظ 81 حساب و 2,430 ردیف 81×30؛ عدم حذف/بازنویسی شواهد تاریخی 0060/0062؛ هر نسخه جدید دقیقاً 30 ردیف فیلدی داشته باشد؛
12. حفظ 81 حساب در Posting BLOCKED، 39 رویداد مسدود، صفر Accepted Posting Rule مثبت و صفر Source Validator فعال؛
13. fresh/replay/checksum، رد تغییر checksum، عدم اجرای migration روی DB unmarked و عدم اعمال در Production/installer عادی.

## 4. خارج از دامنه

- هرگونه UPDATE/DELETE یا backfill مستقیم شواهد تاریخی 0060/0062؛
- تبدیل خودکار candidate یا DesignOnly به VERIFIED؛
- seed کردن AccountClass پیش از تصویب مستقل Owner و Architecture؛
- حدس Nature، NormalBalance، AccountClass، Parent، EffectiveFrom/EffectiveTo، Tax، Recognition، Subledger یا Dimensions؛
- تغییر AccountId، عنوان‌ها، Hierarchy، هویت 81 حساب یا ایجاد حساب جدید؛
- تغییر مالکیت TaxMode/TaxTreatment یا قرارداد Tax Matrix؛ موضوع Issue #331 مستقل است؛
- اجرای چهار مانع بین‌ماژولی Finance 7D؛ موضوع Issue #332 مستقل است؛
- Manual/Opening/Automatic ALLOW، Accepted Rule، Source Validator، Runtime grant، Production apply، Posting Release یا Go-Live.

## 5. وضعیت مجوز

رزرو رسمی WG-0 برای شماره 0064 و مسیر فوق در PR #334 انجام شد. ناظر مستقل `mrdeljoe4` روی HEAD دقیق `192d4c89750a67eff846c516157f56e0557efb49` وضعیت GitHub review را `APPROVED` ثبت کرد (review ID `6582137593`، زمان `2027-01-01T08:18:39Z`)؛ سپس PR #334 در `2027-01-01T08:19:21Z` با commit `bf51b0612cda5a3e8f4ec7c570c1edeccff66bff` در `main` ادغام شد. رزرو رسمی فقط شماره و مسیر را تثبیت می‌کند؛ هیچ SQL، DDL، seed، تغییر schema یا تغییر اجرایی Domain را مجاز نمی‌کند. اجرای پیاده‌سازی فقط در PR مستقل و تحت دستور صریح Product Owner برای همین دامنه، با PostgreSQL 18 disposable proof روی exact PR HEAD انجام می‌شود.

رزرو یا پیاده‌سازی آینده به معنی تکمیل Canonical، فعال‌سازی حساب، مجوز ثبت سند یا Posting Release نیست.


## 6. ثبت تصمیم رسمی WG-0

- وضعیت: **APPROVED — RESERVED — SQL NOT AUTHORIZED**.
- تصمیم‌گیر مستقل: `mrdeljoe4`.
- Review: [PR #334 approval 6582137593](https://github.com/Md-gsm/MD-Gsm1/pull/334#pullrequestreview-6582137593).
- HEAD تأییدشده: `192d4c89750a67eff846c516157f56e0557efb49`.
- Merge commit در main: `bf51b0612cda5a3e8f4ec7c570c1edeccff66bff`.
- این تصمیم صرفاً رزرو سراسری شماره و مسیر است؛ مجوز پیاده‌سازی SQL/DDL یا مجوز Posting/Production نیست.
- اصلاح وضعیت رجیستری و checksum در PR #335 انجام می‌شود.
