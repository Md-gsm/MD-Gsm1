# MDG-ACC-COA-CANONICAL-0054-RESERVATION-001
## رزرو Migration 0054 — تکمیل Canonical برای ۸۱ حساب

| مشخصه | مقدار |
|---|---|
| Version | 0.1 |
| تاریخ | 2026-12-27 |
| Custody | WG-0 |
| Owning domain/schema | Accounting / accounting |
| وضعیت | RESERVATION PROPOSAL — SQL NOT AUTHORIZED |
| Parent baseline | COA migrations 0037–0053; Architecture v3.0.4 |
| Owner request | مرحله یک — تکمیل اطلاعات Canonical حساب‌ها |
| Audit snapshot | MDG-ACC-COA-81-CANONICAL-BASELINE-AUDIT-001 v0.1 |

## 1. درخواست رزرو

رزرو شماره **0054** برای یک تغییر افزایشی و Accounting-owned جهت تکمیل/نسخه‌بندی اطلاعات Canonical تمام ۸۱ حساب قابل استفاده درخواست می‌شود. شناسه ممنوع 110809 در این شمارش نیست و نباید حساب یا AccountId برای آن ساخته شود.

این PR صرفاً WG-0 registry reservation است. فایل SQL، DDL، EF/API implementation، migration application یا runtime changes در آن وجود ندارد. وضعیت تا Merge شدن رزرو و صدور مجوز جداگانه مالک برای SQL برابر **RESERVED — SQL NOT AUTHORIZED** خواهد بود.

## 2. محدوده دقیق 0054

1. ایجاد نسخه بعدی immutable برای هر ۸۱ تعریف جاری؛ هیچ AccountCode، AccountId، عنوان مصوب یا سابقه نسخه قبلی بازنویسی نمی‌شود.
2. تعیین وضعیت evidence برای تمام فیلدهای Canonical موجود در Migration 0044:
   AccountClass, Nature, NormalBalance, EffectiveFrom, EffectiveTo, LifecycleStatus, Postable, DirectPostingAllowed, SubledgerContract, Dimensions, TaxModeConstraint, RecognitionRule.
3. برای هر فیلد یکی از وضعیت‌های صریح ثبت شود: VERIFIED, NOT_APPLICABLE, UNRESOLVED یا BLOCKED. VERIFIED فقط با تطبیق byte/value با Source/Owner Decision پذیرفته‌شده و locator دقیق مجاز است. Source snapshotهای v1.2/v1.5 به‌تنهایی فقط candidate هستند.
4. تعریف ماتریس مجازبودن استفاده در سه کانال مستقل:
   - **Manual Journal:** تصمیم version-bound و evidence-backed در سطح حساب؛ ثبت دستی فقط با اجازه صریح همان حساب، Nature/NormalBalance معتبر، ساختار leaf، و کنترل دسترسی/تفکیک وظایف مربوطه. مقدار پیش‌فرض BLOCKED.
   - **Opening Balance:** منبع حقیقت همان opening_balance_account_eligibility موجود در Migration 0050 می‌ماند؛ Migration 0054 نباید جدول/مسیر موازی برای ALLOW بسازد. نمای Canonical باید نتیجه فعلی آن را برای هر حساب نشان دهد. ALLOW فعلی همچنان نیازمند حساب ACTIVE و leaf، وضعیت CONTROL_ONLY، Nature/NormalBalance حل‌شده و Owner Decision دارای digest معتبر است.
   - **Automatic Posting:** مجوز account-level blanket تعریف نمی‌شود. مجازبودن باید برای FE/line مشخص از ترکیب account eligibility با Rule نسخه‌دار ACCEPTED، validator منبع ACTIVE، effective date، Tax policy در صورت نیاز و تمام guardهای Migration 0053 حاصل شود. نبود هر شرط به BLOCKED می‌انجامد.
5. ارائه read-only projection/versioned evidence که ۸۱ حساب را بدون حذف یا ادغام ردیف‌ها و با دلیل هر BLOCKED قابل ممیزی کند.
6. نگهداری سلسله‌مراتب گروه → کل → معین → تفصیلی شناور. Level/Parent از Migration 0043 خوانده می‌شود؛ تفصیلی شناور Dimension/Subledger است، نه ساخت حساب با prefix.

## 3. مرزهای غیرقابل تغییر

- هیچ مقدار Nature/NormalBalance از روی عنوان، کد، گروه یا «عرف حسابداری» خودکار پر نمی‌شود.
- Lifecycle ACTIVE ثبت‌شده در Migration 0051 به معنی Postable، DirectPostingAllowed یا مجازبودن هیچ کانال استفاده‌ای نیست.
- برای والدهای دارای فرزند Postable=false و DirectPostingAllowed=false باقی می‌ماند.
- هیچ مجوز یک کانال به کانال دیگر سرایت نمی‌کند.
- 0054 هیچ Accepted Posting Rule، source validator فعال، Tax Policy، Journal، Opening Document، موجودی یا مانده مالی تولید نمی‌کند.
- 110701 تا حل تعارض عنوان «پیش‌پرداخت تأمین‌کننده» با OWNER disposition «مالیات خرید قابل بازیافت، نه Supplier Advance» BLOCKED می‌ماند.
- 2102/2106، 110807، 620201، 6204 و 6205 restrictions مالکانه خود را حتی با Lifecycle ACTIVE حفظ می‌کنند.
- 110801 تنها حساب کنترل موجودی در GL باقی می‌ماند؛ 110802–110806 طبقه‌بندی Subledger هستند.
- 2114، 4107 و 5106 در مرز DESIGN_ONLY می‌مانند تا شرایط رویداد/تداخل/تاریخ اثر/شواهد آن‌ها جداگانه تکمیل شود.
- 2115، 110301 و 620202 ایجاد نمی‌شوند؛ این رزرو هیچ کد جدیدی ایجاد نمی‌کند.

## 4. مدل شواهد و نسخه

هر مقدار VERIFIED باید با AccountCode + AccountDefinitionVersion + FeatureName + SourceRef + SourceVersion + SourceLocator پیوند بخورد. Owner Decision باید version و digest ثبت‌شده داشته باشد. تغییر هر مقدار فقط با نسخه بعدی و تاریخ اثر صریح انجام می‌شود؛ اصلاح یا حذف نسخه قبلی ممنوع است.

برای هر BLOCKED/UNRESOLVED اجباری است:
- blocker code و توضیح دقیق؛
- مرجع مالک/دامنه مسئول رفع؛
- اقدام لازم برای رفع؛
- Test ID و negative assertion؛
- شواهدی که پس از رفع باید ثبت شود.

AccountClass با Canonical Status یا Lifecycle Status یکی فرض نمی‌شود. Nature/NormalBalance نیز از Income/Balance Sheet group حدس زده نمی‌شود. ساختار Level/Parent از Migration 0043 می‌آید و نباید با کدگذاری prefix بازسازی شود.

## 5. پیش‌نیازهای پذیرش و تست

- تعداد دقیق: 81 usable accounts؛ صفر رکورد برای 110809 و 2115.
- نسخه بعدی برای هر 81 حساب دقیقاً یک واحد جلو رود؛ نسخه تکراری/جاافتاده/هم‌زمان باید fail closed شود.
- برای هر تعریف نسخه‌دار، 12 Feature Evidence الزامی و کامل باشد؛ source candidate هرگز خودکار VERIFIED نشود.
- عدم تغییر AccountId، title lineage، parent links، hierarchy level و تمام سابقه نسخه‌ها اثبات شود.
- Parent/leaf، cycle، group, Level 2/Level 3 و ممنوعیت posting روی parent آزمون شود.
- Manual: default BLOCKED، ALLOW بدون Owner evidence یا بدون leaf/direct-posting prerequisite رد شود، و permission/SoD مستقل enforce شود.
- Opening: استفاده از تنها جدول 0050، exact-current-definition binding، ControlOnly/leaf/Nature/NormalBalance guard و rejection در absence/replay conflict اثبات شود.
- Automatic: نبود validator، Rule غیر ACCEPTED، Rule منقضی، account/event/line mismatch، tax mode نامعتبر و account BLOCKED همگی رد شوند؛ هیچ Journal تولید نشود.
- تعارض 110701 و وضعیت‌های ACTIVE در برابر usage restriction در تست‌های منفی پوشش داده شوند.
- Exact replay، changed payload/checksum، concurrent version writer، immutability UPDATE/DELETE/TRUNCATE و rollback آزمون شوند.
- PostgreSQL 18 disposable proof روی Linux و Windows در exact PR HEAD، به همراه SQL SHA و independent review الزامی است.

## 6. موارد خارج از رزرو

SQL/DDL implementation، migration runner، Domain/API/Desktop runtime، grant/principal/credential، production database apply، Journal/Posting/Tax release، active source adapter، G1 و Go-Live خارج از این رزرو هستند و به مجوز مجزای مالک نیاز دارند.

## 7. منبع‌های خط مبنا

- Architecture: MDG-ARCH-MASTER-001 v3.0.4.
- Canonical/source authority: COA v1.2 master، v1.5 supplementary register، و تصمیمات پذیرفته‌شده مالک.
- Owner decisions: OWN-7C-043, OWN-7C-004-R1, MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002 v0.1, COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001, و COA-5106-NATURE-OWNER-DECISION-002.
- Hierarchy: Migration 0043 and WP06-P4H-7C v0.4.
- Canonical features: Migration 0044.
- Opening channel: Migration 0050.
- Account lifecycle: Migration 0051.
- COA read projection: Migration 0052.
- Generic event posting gates: Migration 0053 and WP06-P4H-7B v0.2.
- Account-by-account evidence snapshot: MDG-ACC-COA-81-CANONICAL-BASELINE-AUDIT-001 v0.1.

## 8. تصمیم مورد درخواست از WG-0

تأیید رزرو slot 0054 و این محدوده دقیق، بدون مجوز SQL/DDL. پس از Merge رزرو، پیاده‌سازی فقط با مجوز جداگانه مالک و تست disposable PostgreSQL 18 Linux/Windows آغاز می‌شود. هیچ Production apply یا Posting Release از این درخواست نتیجه نمی‌شود.
