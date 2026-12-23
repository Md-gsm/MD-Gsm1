# MDG-ACC-COA-STAGE1-V3-IMPLEMENTATION-001
## پیاده‌سازی رجیستری حساب‌ها و شواهد COA — Migration 0037

| مشخصه | مقدار |
|---|---|
| نسخه | 0.1 |
| وضعیت | IMPLEMENTED IN PR — PostgreSQL 18 disposable proof pending |
| مالک داده | Accounting |
| متولی Migration | WG-0 |
| رزرو | PR #269؛ ادغام‌شده در `main` با commit `9653a93cb3b57fb2335be23e8b2f447804aaf6a4` |
| Migration | `0037_accounting_chart_of_accounts.sql` |
| Posting Release | NOT GRANTED |

## 1. هدف و مرز

Migration 0037 مرحله اول واقعی COA را به PostgreSQL اضافه می‌کند: رجیستری شناسه‌ها، شناسه پایدار، تعریف نسخه‌دار، lineage منبع و تصمیم، تاریخچه append-only و crosswalk محدود رویدادهای FE. این Migration دفترکل، سند مالی یا Posting ایجاد نمی‌کند.

دامنه رجیستری 78 شناسه است: 76 ردیف رجیستر منبع به‌علاوه 2114 و 5106. از این تعداد 77 مورد AccountId قابل استفاده دارند و 110809 فقط به‌عنوان `PROHIBITED_IDENTIFIER` ثبت می‌شود؛ برای آن AccountId و تعریف حساب ایجاد نمی‌شود.

## 2. مرجع و نگهداری منبع

سلسله‌مراتب جاری: معماری `MDG-ARCH-MASTER-001 v3.0.4`، تصمیمات صریح مالک، COA v1.2 به‌عنوان مرجع مادر، COA v1.5 به‌عنوان بازسازی/رجیستر تکمیلی کنترل‌شده، و 7B/7C/7D جاری. COA v1.5 سند مادر اصلی بازیابی‌شده نیست؛ فایل مستقل اصلی و Part 4H-6 همچنان بازیابی نشده‌اند.

منابع ورودی در مسیر `docs/modules/accounting/sources/` به‌صورت gzip نگهداری می‌شوند. SHA-256 ثبت‌شده در دیتابیس برای بایت‌های فایل اصلیِ قبل از فشرده‌سازی است؛ SHA-256 فایل آرشیو فشرده نیز در `SHA256SUMS.txt` ثبت می‌شود. رجیستری به شماره ردیف/بخش منبع ارجاع می‌دهد و snapshot منبع را با مقدار Canonical اشتباه نمی‌گیرد.

## 3. شناسه پایدار

AccountId برای 77 حساب با UUIDv5 استاندارد ساخته می‌شود:

- Namespace: UUID URL استاندارد `6ba7b811-9dad-11d1-80b4-00c04fd430c8`
- Name: `mdgsm:coa:<AccountCode>`
- UUID حاصل در رجیستری ذخیره و در سطح دیتابیس یکتا و تغییرناپذیر است.

این روش deterministic است، به Extension PostgreSQL نیاز ندارد و بین نصب‌ها یکسان خواهد بود. کد حساب و AccountId در تمام نسخه‌های بعدی ثابت می‌مانند؛ اصلاح فقط با درج نسخه جدید تعریف انجام می‌شود.

## 4. سیاست Canonical و Fail-Closed

در این مرحله فقط سه رابطه والد صریح از 7C v0.4 §4 ثبت می‌شوند:

- `110302 → 1103`
- `610801 → 6108`
- `620201 → 6202`

هیچ Parent یا Level از طول/پیش‌شماره کد حدس زده نمی‌شود. Level، Nature، NormalBalance، عنوان Canonical، Postable، DirectPostingAllowed، Subledger contract، Tax constraint و Effective Date که منبع/تصمیم کامل و قابل انتساب ندارند NULL می‌مانند. عنوان و مقادیر CSV صرفاً source snapshot هستند، نه Canonical approval.

برای جلوگیری از برداشت اشتباه، تمام 77 تعریف اولیه `posting_eligibility='BLOCKED'` دارند. قید دیتابیس فعال‌سازی، Postable یا DirectPostingAllowed را در این برش نمی‌پذیرد. هیچ `Allowed` event disposition یا تابعی که NULL را مجوز Posting تلقی کند وجود ندارد.

`release_scope` پیش‌فرض `UNASSIGNED` است. فقط 1201، 1202، 6103 و 6105 با ارجاع به محدوده R2 به‌صورت `R2` مشخص شده‌اند. هیچ مقدار R1 از روی پیش‌فرض یا نام حساب تولید نشده است.

## 5. تفکیک وضعیت‌ها و تصمیم‌های خاص

- 110807، 110602، 2102، 2106، 620201، 6204 و 6205 برای ثبت جدید غیرفعال می‌مانند.
- 2107 مطابق 7C v0.4 دریافت تخصیص‌نیافته است، نه Refund Payable؛ FE-12 آن را برای Refund Payable ممنوع می‌کند.
- 110801 تنها GL Inventory Control است؛ 110802 تا 110806 دسته‌های Inventory Subledger هستند و GL مستقل محسوب نمی‌شوند.
- 1109، 2109 و 110701 بدون TaxMode/Tax Matrix معتبر مسدودند.
- 2104، 2112، 2113، 110808 و 3199 کنترل/تعلیقی‌اند؛ این Migration هیچ تسویه، انتقال خودکار یا اثر Journal برایشان ایجاد نمی‌کند.
- 2114 و 5106 در وضعیت DESIGN ONLY می‌مانند. یادداشت مالک بارگذاری‌شده صریحاً proposal است؛ هر پیشنهاد NormalBalance یا Nature از آن اعمال نمی‌شود.
- 4107 و 4201 تا 4203 تا تکمیل collision، عنوان/ReasonCode و Posting Matrix مجاز به Posting نیستند.

## 6. مدل داده و تمامیت

- `coa_account_registry`: 78 شناسه، 77 UUIDv5 و یک کد ممنوع.
- `coa_account_definitions`: تعریف append-only و نسخه‌دار؛ درج نسخه باید دقیقاً یک واحد جلو برود.
- `coa_account_definition_sources`: lineage سطح attribute با نوع مدرک، وضعیت مدرک، SHA-256 یا Git blob SHA و locator.
- `coa_decision_evidence` و `coa_account_decision_links`: تفکیک تصمیم ثبت‌شده، ارجاع منبع و proposal؛ ارتباط چندبه‌چند حساب/تصمیم.
- `coa_account_definition_history`: snapshot ماشینی و trigger-written برای هر نسخه؛ replay همان snapshot در restore بدون درج تکراری پذیرفته می‌شود، snapshot متعارض رد می‌شود و update/delete/truncate ممنوع است.
- `coa_financial_events`: 39 ردیف FE-01..FE-38 به‌علاوه FE-10b؛ همه POSTING_BLOCKED یا SCOPE_BLOCKED_R1.
- `coa_event_account_dispositions`: فقط Candidate/Forbidden/DesignOnly/Unresolved/ScopeBlockedهای صریح 7B؛ Candidate هرگز مجوز نیست.

قفل advisory تراکنشی بر اساس AccountCode، نسخه‌گذاری هم‌زمان را سریال می‌کند. قید یکتایی و کنترل `max(version)+1` جلوی ثبت هم‌زمان یک نسخه یا پرش نسخه را می‌گیرد. مسیر Parent نیز در درج نسخه جدید از نظر cycle کنترل می‌شود.

## 7. آزمون و شواهد لازم

آزمون PostgreSQL 18 در دیتابیس disposable علامت‌گذاری‌شده، شامل شمارش 78/77/1، UUIDv5، ممنوعیت 110809، سه Parent صریح، NULL ماندن صفات Canonical حل‌نشده، 39 FE، 234 lineage rows، تاریخچه درج، replay دقیق و idempotent تاریخچه در restore، رد snapshot متعارض، immutability، نسخه‌گذاری، جلوگیری از cycle، rollback و رقابت دو نویسنده است.

Migration runner دو بار اجرا می‌شود: اجرای اول باید Migration 0037 را اعمال کند؛ اجرای دوم باید `newlyApplied=0` باشد و checksum/name history را تطبیق دهد. همین مسیر و SQL proof در Linux و Windows PostgreSQL 18 اجرا می‌شود. هیچ دیتابیس عملیاتی/تولیدی در این آزمون‌ها هدف نیست.

## 8. خارج از دامنه

Journal/JournalLine، Posting Rules، Tax Matrix، افتتاحیه/مانده افتتاحیه، سند مالی، اثر Finance/Inventory، API/Runtime، principal/grant/credential، production apply، Gate/Go-Live و هرگونه Posting Release خارج از این Migration هستند.

وضعیت نهایی پس از PR فقط در صورت موفقیت تست‌های دقیق Linux و Windows PostgreSQL 18 و بازبینی مستقل SHA به `VERIFIED_DISPOSABLE` قابل ارتقاست؛ تا آن زمان وضعیت `IMPLEMENTED_IN_PR — VERIFICATION PENDING` باقی می‌ماند.
