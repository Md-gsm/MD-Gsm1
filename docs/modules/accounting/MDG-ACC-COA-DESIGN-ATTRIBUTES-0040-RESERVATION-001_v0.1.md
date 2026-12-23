# رزرو Migration 0040 — صفات طراحی حساب 5106

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-COA-DESIGN-ATTRIBUTES-0040-RESERVATION-001 |
| نسخه | 0.1 |
| Migration | `0040_accounting_coa_5106_design_attributes.sql` |
| مالک schema و داده | Accounting |
| متولی رزرو و زنجیره Migration | WG-0 |
| وابستگی | Migrationهای 0037، 0038 و 0039 |
| وضعیت | RESERVED — SQL NOT AUTHORIZED |
| تصمیم مبنا | `MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002_v0.1.md` §3 |

## 1. هدف و مرز

این رزرو فقط برای ثبت دو صفت طراحیِ صریح و مصوب مالک برای حساب `5106` است:

- `nature = Expense`
- `normal_balance = Debit`

مرجع دقیق، الحاقیه تصمیم‌های مالک 002، بخش 3، بند نخست است. این تصمیم، صفت دوگانه فوق را در سطح طراحی می‌پذیرد؛ حساب همچنان `DESIGN_ONLY` و غیرقابل ثبت باقی می‌ماند. این رزرو مجوز Posting، ساخت Journal، فعال‌سازی حساب یا اعمال روی دیتابیس عملیاتی نیست.

## 2. تغییر داده مجاز در Migration 0040

پس از ادغام این رزرو و صدور مجوز مستقل اجرای SQL در PR پیاده‌سازی، Migration 0040 فقط باید یک تعریف جدید و append-only برای `account_code='5106'` ایجاد کند:

1. نسخه جدید دقیقاً یک واحد از آخرین `definition_version` حساب 5106 بیشتر باشد؛ در وضعیت مبنا پس از Migration 0039، انتظار نسخه 3 وجود دارد.
2. همه صفات تعریف قبلی، شناسه حساب، کد حساب، وضعیت چرخه‌عمر، فیلدهای ساختاری و تمام محدودیت‌ها بدون تغییر کپی شوند.
3. فقط `nature` به `Expense` و `normal_balance` به `Debit` تغییر کنند؛ هیچ صفت دیگری از این رزرو قابل استنتاج نیست.
4. برای هر دو صفت، lineage جداگانه با مقدار دقیق و ارجاع به تصمیم مالک 002 §3 ثبت شود.
5. برای نسخه جدید، `account_status='UNRESOLVED'` با lineage معتبر حفظ شود؛ این وضعیت مستقل از Canonical `DESIGN_ONLY` است.
6. تعریف قبلی و snapshot تاریخی آن تغییر یا حذف نشوند. History برای نسخه جدید باید از تعریف دقیق همان تراکنش ساخته شود.
7. Replay، تغییر payload، هم‌زمانی نویسندگان و rollback باید به‌صورت اتمیک و قابل اثبات کنترل شوند.

## 3. مقادیر و محدودیت‌هایی که صریحاً ثابت می‌مانند

| فیلد | مقدار/رفتار لازم پس از Migration 0040 |
|---|---|
| AccountCode | `5106` — ثابت |
| AccountId | UUIDv5 موجود — ثابت؛ هرگز دوباره تولید یا تغییر نشود |
| Nature | `Expense` |
| NormalBalance | `Debit` |
| canonical_status | `DESIGN_ONLY` |
| owner_disposition | `DESIGN_ONLY` |
| release_scope | `UNASSIGNED` |
| account_status | `UNRESOLVED` |
| posting_eligibility | `BLOCKED` |
| postable | `false` |
| direct_posting_allowed | `false` |
| effective_from / effective_to | `NULL`؛ تاریخ اثر از تاریخ تصمیم یا Migration استنتاج نشود |
| canonical_title_fa / canonical_title_en | بدون تغییر؛ `NULL` باقی بماند |
| parent_account_code / canonical_level / account_class | بدون تغییر؛ `NULL` باقی بماند |
| subledger_contract / tax_mode_constraint | بدون تغییر؛ `NULL` باقی بماند |
| سایر حساب‌ها | هیچ تعریف، وضعیت یا صفتی تغییر نکند |

تاریخ اثر برای 5106 در تصمیم 002 تعیین نشده است. بنابراین Migration 0040 حق ندارد تاریخ 2026-12-23، زمان رزرو، زمان ادغام یا زمان اجرای Migration را به‌عنوان `effective_from` بنویسد.

## 4. زنجیره مدرک و تمامیت

منبع مالک:

- مسیر: `docs/modules/accounting/MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002_v0.1.md`
- Git blob SHA: `5cff17a049894687faecc6e8a4ea3866840a93bf`
- SHA-256 محتوا: `1e71b55daa338e6d60a6f007b59f6294bcdd7baf8fc55302986db20e53ad9bc9`
- Locator: بخش 3، بند اول — Nature=Expense و NormalBalance=Debit؛ همچنان DESIGN_ONLY و قفل.

Migration باید یک evidence reference نسخه‌دار برای این تصمیم ایجاد کند و برای `nature` و `normal_balance` دو ردیف lineage مستقل و غیرقابل‌تغییر ثبت نماید. برای نسخه جدید همچنین lineage وضعیت چرخه‌عمر `UNRESOLVED` باید مطابق guard مهاجرت 0039 حفظ شود. Source value هر lineage باید دقیقاً با مقدار ستون متناظر یکسان باشد. درج تعریف بدون lineage متناظر باید در PostgreSQL رد شود.

## 5. آزمون‌های الزامی پیش از پذیرش

- اعمال کامل زنجیره Migration تا 0040 در PostgreSQL 18 disposable در Linux و Windows.
- اجرای مجدد runner و اثبات `newlyApplied=0`.
- اثبات اینکه فقط آخرین تعریف حساب 5106 یک نسخه جدید گرفته است و Nature/NormalBalance آن دقیقاً `Expense|Debit` است.
- اثبات حفظ byte-for-byte/JSONB تمام canonical attributes قبلی به‌جز همین دو فیلد، و حفظ AccountId و AccountCode.
- اثبات باقی‌ماندن `account_status=UNRESOLVED`، `canonical_status=DESIGN_ONLY`، `postable=false`، `direct_posting_allowed=false` و `posting_eligibility=BLOCKED`.
- اثبات `effective_from` و `effective_to` همچنان NULL هستند.
- اثبات وجود و تطبیق دقیق دو lineage برای Nature و NormalBalance، و lineage چرخه‌عمر.
- اثبات رد مقدار بدون مدرک، مقدار ناسازگار با مدرک و تغییر/حذف history یا evidence.
- آزمون Replay، Changed Payload، concurrency، rollback، checksum mismatch و عدم تغییر 80 حساب دیگر.
- اجرای تست‌های Domain مربوط به fail-closed بودن حساب DESIGN_ONLY و منع Posting خودکار/دستی.

## 6. خارج از دامنه

این Migration مجاز به تغییر حساب دیگری نیست؛ عنوان فارسی/انگلیسی، والد، سطح، طبقه حساب، تاریخ اثر، زیرمعین، TaxTreatment، FE eligibility، Posting Rule یا حساب 4107 را تکمیل نمی‌کند؛ 2115، 110301 یا 620202 را ایجاد نمی‌کند؛ هیچ Journal/JournalLine، Posting Runtime، Tax execution، Finance/Inventory effect، role/grant/principal، production apply یا Go-Live را فعال نمی‌کند.

**حکم نهایی:** این سند فقط شماره 0040 را برای دو صفت طراحیِ حساب 5106 رزرو می‌کند. تا ادغام رزرو و مجوز مستقل مالک برای SQL پیاده‌سازی، فایل Migration 0040 نباید ایجاد شود.
