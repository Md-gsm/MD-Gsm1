# MDG-ACC-TAX-FIELD-OWNERSHIP-0065-RESERVATION-001

## درخواست رسمی رزرو Migration 0065 — اصلاح مالکیت فیلدهای مالیاتی

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-TAX-FIELD-OWNERSHIP-0065-RESERVATION-001 |
| Version | 0.1 |
| تاریخ درخواست | 2027-01-02 |
| Migration custody | WG-0 |
| مالک schema و داده | Accounting |
| وضعیت | WG-0 FORMAL RESERVATION REQUESTED — SQL/DDL NOT AUTHORIZED |
| Issue اصلی | #331 |
| تصمیم مالک | Issue #331 comment 8290885916 |
| تأیید مستقل معماری | Issue #331 comment 8290937134 — `mrdeljoe4` |
| Baseline | `main` at `31576bfe02e5150b8587ca809333ab51bccb019a` |
| Migration پیشنهادی | 0065 |
| مسیر پیشنهادی SQL | `database/migrations/0065_accounting_tax_field_ownership_contract.sql` |

## 1. دلیل رزرو

ممیزی قرارداد موجود نشان می‌دهد `CanonicalAccountAttributes.RequiredFields` و Migration 0060 هنوز `TaxMode` و `TaxTreatment` را به‌عنوان دو فیلد حسابی از 30 فیلد Canonical نگه می‌دارند و `RequiredVerifiedFields` نیز هر دو را الزامی می‌کند. در مقابل، مدل پذیرفته‌شدهٔ 7B، `TaxMode` را در سطح رویداد مالی تعریف می‌کند. این اختلاف باعث می‌شود Canonical حساب‌ها مالکیت نادرست و متناقضی برای دادهٔ مالیاتی داشته باشد.

تصمیم مالک و تأیید مستقل معماری در Issue #331 اکنون مرجع معتبر این اصلاح هستند. Migrationهای 0063 و 0064 در main موجودند؛ شمارهٔ 0065 در baseline فعلی آزاد است.

## 2. قرارداد هدف

1. `FinancialEvent.TaxMode` تنها کلید runtime برای رفتار مالیاتی رویداد است. مقدار صفر یک منع نرم‌افزاری مطلق برای ایجاد TaxLine و TaxPosting از همهٔ کانال‌هاست؛ معافیت یا نرخ صفر نیست.
2. `TaxTreatment` فقط متعلق به Tax Matrix نسخه‌دار و تاریخ‌اثر‌دار است؛ هیچ override مستقل در AccountDefinition یا FinancialEvent ایجاد نمی‌شود.
3. `AccountDefinition.TaxModeConstraint` تنها ویژگی حساب‌محور مالیاتی باقی می‌ماند و فقط مشارکت حساب در ثبت مالیات را محدود می‌کند.
4. Tax Matrix تنها مرجع نرخ، معافیت، روش محاسبه و شواهد منبع قانونی/تاریخ اثر است. ورودی‌های حداقلی آن شامل طبقه‌بندی کالا/خدمت، وضعیت مؤدی، حوزهٔ قضایی، تاریخ اثر و منبع قانونی دقیق است.
5. هویت TaxLine متعلق به زیرسیستم مالیات، یکتا و immutable است؛ یک TaxLine حداکثر یک‌بار در GL اثر می‌گذارد.

## 3. دامنهٔ رزرو پیشنهادی

Migration 0065 برای اصلاح نسخه‌دار قرارداد موجود و پیاده‌سازی persistence لازم در همان زیرسیستم Accounting/Tax رزرو می‌شود، با این قیود:

- حذف `TaxMode` و `TaxTreatment` از مجموعهٔ فیلدهای حساب‌محور Canonical برای نسخه‌های جدید؛ حفظ `TaxModeConstraint`.
- تکامل همان مدل evidence موجود با نسخه‌بندی قرارداد؛ عدم ساخت ledger موازی و عدم حذف/ویرایش/بازنویسی ردیف‌های تاریخی 30 فیلدی Migration 0060.
- حفظ شواهد قدیمی به‌عنوان نسخهٔ تاریخی قرارداد؛ read projection باید نسخهٔ قرارداد را آشکار کند و تعداد/فیلدهای لازم هر نسخه را دقیق کنترل کند.
- نگاشت `TaxMode` رویداد از مدل 7B به Domain/Contracts و همهٔ مصرف‌کنندگان از یک تعریف authoritative؛ حذف هر برداشت account-scoped از این فیلد.
- تعریف/اتصال قرارداد نسخه‌دار و تاریخ‌اثر‌دار Tax Matrix برای `TaxTreatment`، شامل scope و منبع قانونی؛ هیچ نرخ، معافیت، threshold یا treatment واقعی بدون سند قانونی تأییدشده seed نشود.
- حفظ تمام محدودیت‌های 1109/110701/2109 و جلوگیری از دوباره‌شماری TaxLine.
- به‌روزرسانی 81-account audit، 7B، 7D، Domain، database read model، preflight و writer contracts به‌صورت هماهنگ و آزمون‌پذیر.

## 4. الزامات اثبات پیاده‌سازی

PR اجرایی مستقل پس از تصویب رزرو باید حداقل این موارد را ثابت کند:

- PostgreSQL 18 Linux و Windows: fresh apply، exact replay، checksum mismatch، rollback و عدم اجرای migration روی DB نامعتبر/unmarked.
- حفظ byte/logical evidence تاریخی Migration 0060/0062 و اثبات عدم UPDATE/DELETE/backfill.
- پذیرش نسخهٔ جدید Canonical با 28 فیلد حساب‌محور و حفظ خوانایی دقیق نسخه‌های تاریخی 30 فیلدی؛ رد فیلدهای حذف‌شده در نسخهٔ جدید و رد field-count mismatch.
- تطبیق دقیق TaxMode رویداد با 39 رویداد 7B؛ TaxMode=0 از UI/API/Manual/Import/Integration/Retry و مسیرهای writer قابل دور زدن نباشد.
- رد Tax Matrix فاقد منبع قانونی، خارج از scope، stale، فاقد بازهٔ اثر یا نسخهٔ نامعتبر؛ عدم hard-code نرخ/معافیت.
- حفظ `TaxModeConstraint` حساب و عدم تبدیل آن به TaxMode یا TaxTreatment.
- یکتایی و عدم دوباره‌شماری TaxLine، reserved بودن 1109/2109 برای اجرای R1، انتقال 1109→110701 فقط با مدرک recoverability و عملیات atomic/idempotent/reversible.
- duplicate/replay/changed-payload، concurrency، atomic rollback و UnknownCommit recovery.
- حفظ 81 حساب و 39 رویداد در وضعیت fail-closed؛ صفر Accepted Positive Posting Rules و صفر Source Validators فعال.

## 5. مرزهای صریح عدم‌مجوز

این رزرو به‌تنهایی مجوز هیچ‌یک از موارد زیر نیست:

- TaxMode مثبت، TaxLine یا TaxPosting؛
- فعال‌سازی e-invoice یا هر کانال مالیاتی؛
- Manual ALLOW، Accepted Posting Rules یا Source Validators؛
- ثبت روی 1109/2109 یا ایجاد حساب جدید؛
- backfill یا بازنویسی شواهد تاریخی؛
- Runtime grant، production apply، Posting Release یا Go-Live.

این PR صرفاً درخواست رزرو WG-0 است و نباید فایل SQL/DDL ایجاد کند. پیاده‌سازی باید در PR مستقل، پس از ادغام رزرو و با شواهد PostgreSQL 18 روی exact PR HEAD انجام شود.
