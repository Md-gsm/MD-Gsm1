# MDG-ACC-COA-CANONICAL-0054-IMPLEMENTATION-AND-VERIFICATION-002

## وضعیت نهایی

| مشخصه | مقدار |
|---|---|
| Version | 0.2 |
| تاریخ ثبت نتیجه | 2026-12-27 |
| Migration | 0054 |
| وضعیت | IMPLEMENTED — VERIFIED_DISPOSABLE |
| مالک دامنه | Accounting |
| مخزن | `Md-gsm/MD-Gsm1` |
| Implementation PR | #308 |
| Implementation PR head | `81a33b6851f480301af97b8542be9ebe794bd51e` |
| Merge commit در main | `5490e109a886aac7f0ce380cb18b29e0a0f2b192` |
| SQL SHA-256 | `442d7d8f16785c70ce53dab0cfecbb90f19e683972239dd3f00e24a0bdc11901` |
| بررسی ناظر | `mrdeljoe4` — APPROVED در 2026-12-27T19:19:36Z |
| ادغام | 2026-12-27T19:29:31Z — squash merge |

این سند نسخهٔ اجرایی/شواهدی رزرو v0.1 است. متن رزرو اولیه در فایل `MDG-ACC-COA-CANONICAL-0054-RESERVATION-001_v0.1.md` بدون بازنویسی حفظ شده است. این نسخه فقط وضعیت پیاده‌سازی و نتایج اثبات‌شده را ثبت می‌کند.

## 1. محدودهٔ اجراشده

Migration 0054 برای هر یک از ۸۱ حساب قابل استفاده، دقیقاً یک نسخهٔ immutable بعدی ثبت می‌کند. نسخه‌های قبلی، شناسه‌ها و مقادیر Canonical حساب‌ها بازنویسی نمی‌شوند. تمام ۱۲ ردیف Feature Evidence هر حساب با وضعیت، مقدار، candidate، منبع، locator، تصمیم و rationale قبلی به نسخهٔ جدید منتقل می‌شوند؛ این عملیات هیچ candidateای را به VERIFIED ارتقا نمی‌دهد.

مجموعهٔ داده و guardهای اجراشده:

| کنترل | نتیجهٔ اثبات‌شده |
|---|---:|
| حساب‌های قابل استفاده | 81 |
| تعریف جدید 0054 | 81 |
| حساب متمایز در 0054 | 81 |
| تعریف جاری در لحظهٔ اجرای 0054 | 81 |
| Feature Evidence نسخهٔ جاری | 972 (12 × 81) |
| disposition کانال Manual Journal | 81 — BLOCKED |
| disposition کانال Automatic Posting | 81 — BLOCKED |
| projection حساب Canonical | 81 |

جدول disposition به نسخهٔ دقیق تعریف حساب وابسته است و append-only است؛ UPDATE، DELETE و TRUNCATE با SQLSTATE کنترل‌شده رد می‌شوند. view فقط‌خواندنی وضعیت Canonical، شواهد ۱۲ ویژگی و وضعیت هر سه کانال را نمایش می‌دهد.

## 2. تعیین تکلیف کانال‌های استفاده

### Manual Journal
برای هر ۸۱ حساب disposition مستقل و نسخه‌وابسته ثبت شده است. همهٔ موارد در این baseline با blocker code زیر BLOCKED هستند:

`NO_ACCOUNT_SPECIFIC_MANUAL_POSTING_AUTHORIZATION`

ACTIVE بودن حساب، کامل بودن اطلاعات Canonical یا وجود در کدینگ به‌تنهایی مجوز ثبت دستی نیست. مجوز احتمالی آینده به تصمیم Owner نسخه‌وابسته و اثبات جداگانهٔ leaf، Nature/NormalBalance، permission و SoD نیاز دارد.

### Opening Balance
Migration 0054 مرجع موازی برای Opening Balance ایجاد نکرده و هیچ ALLOWای seed یا کپی نمی‌کند. مرجع یگانه همان `accounting.opening_balance_account_eligibility` متعلق به Migration 0050 است. projection فقط رکوردی را نشان می‌دهد که به همان AccountCode و نسخهٔ جاری تعریف bind شده باشد؛ نبودن رکورد دقیق به BLOCK نمایش داده می‌شود.

### Automatic Posting
برای هیچ حسابی مجوز blanket ایجاد نشده است. در baseline هیچ Accepted Posting Rule و هیچ source validator فعال وجود ندارد؛ بنابراین disposition هر ۸۱ حساب BLOCKED است. پذیرش یک رویداد/خط در آینده همچنان مستلزم تمام gateهای event، source validator، Rule نسخه‌دار، تاریخ، مالیات، COA و کنترل‌های Migration 0053 است.

## 3. موارد Canonical و استثناهای حفظ‌شده

- تمام ۱۲ ویژگی هر حساب همراه با شواهد قبلی به نسخهٔ جدید منتقل شده‌اند؛ وضعیت‌های VERIFIED، NOT_APPLICABLE، UNRESOLVED و candidate به‌صورت خودکار تغییر نکرده‌اند.
- تعارض `110701` حل‌نشده باقی مانده است؛ Nature و NormalBalance برای آن به‌صورت VERIFIED جعل یا استنتاج نشده‌اند.
- حساب `5106` با Nature = Expense و NormalBalance = DEBIT در مرز DESIGN_ONLY و UNASSIGNED حفظ شده است؛ تاریخ اثر ندارد و غیرقابل Posting می‌ماند.
- شناسهٔ ممنوع `110809` وارد مجموعهٔ ۸۱ حساب یا projection نشده است.
- کد تأییدنشدهٔ `2115` ایجاد نشده است.
- PostingEligibility همچنان BLOCKED و postable/direct_posting_allowed در مرزهای قبلی باقی مانده‌اند.
- Opening Balance از مرجع 0050 پیروی می‌کند؛ 0054 هیچ eligibility موازی ندارد.
- سلسله‌مراتب، عناوین و قراردادهای subledger از مراجع پیشین حفظ شده‌اند؛ 0054 prefix را جایگزین hierarchy یا dimension نمی‌کند.

## 4. شواهد PostgreSQL 18 و CI

تمام شواهد زیر مربوط به همان PR HEAD یعنی `81a33b6851f480301af97b8542be9ebe794bd51e` هستند؛ نه اجرای محلی یا HEAD قدیمی.

| مسیر اثبات | GitHub Actions run | نتیجه |
|---|---:|---|
| Finance 7D / PostgreSQL 18 Linux — Migration 0054، replay و proof | `52155018948` | PASS |
| Persons Module Gates — PostgreSQL 18 Windows migrations و proof | `52155018092` | PASS |
| O-20 Database Security Gates | `52155018134` | PASS |
| O-46 Windows Installer + API Service integration | `52155019006` | PASS |
| O-46 PostgreSQL 18 Windows executor proof | `52155018958` | PASS |
| O-46 PostgreSQL 18.6 integration proof | `52155018131` | PASS |
| O-46 Windows durable PREPARED Journal recovery | `52155018932` | PASS |
| O-46 Signed Maintenance Package proof | `52155018950` | PASS |
| CodeQL | `52155018851` | PASS |
| Project Charter Owner Gate | `52155019023` | PASS |

### PostgreSQL ledger و شمارش

در Linux Finance 7D و O-20، همچنین در مسیر PostgreSQL ویندوز، شواهد ثبت‌شده عبارت‌اند از:

- Migration history: `45|54`.
- SHA-256 فایل SQL و SHA-256 ثبت‌شده در `mdgsm_migration_history` دقیقاً برابرند: `442d7d8f16785c70ce53dab0cfecbb90f19e683972239dd3f00e24a0bdc11901`.
- خروجی شمارش منبع 0054: `81|81|81` (ردیف، حساب متمایز، تعریف جاری بلافاصله پس از اعمال migration).
- PostgreSQL proof صریحاً ۸۱ تعریف، ۹۷۲ Feature Evidence، ۱۶۲ disposition کانال، projection دقیق ۸۱ حساب، حفظ 5106 و append-only guards را PASS کرده است.
- اجرای مجدد migration idempotent است و تغییر checksum رد می‌شود.

### تعامل با writerهای تاریخی 0037 تا 0040

Proofهای 0037 تا 0040 ممکن است پس از اعمال 0054 برای چند حساب نسخهٔ جدیدتری append کنند. بنابراین proof 0054 نسخه‌های تاریخی را با `definition_reason = Migration 0054` می‌شمرد و به‌اشتباه انتظار ندارد تمام نسخه‌های 0054 برای همیشه current بمانند. Trace اجرای O-20 نشان داد writerهای تاریخی ترتیب نسخه‌ها را جلو می‌برند و ردیف‌های 0054 حذف یا بازنویسی نمی‌شوند. این اصلاح در proof انجام شد؛ دادهٔ تاریخی یا assertionهای writerهای قبلی با عددسازی تغییر نکردند.

## 5. اثبات First-Run و عدم ایجاد سند مالی

در اجرای واقعی Installer روی Windows، مسیر WPF Wizard تا ثبت receiptهای پایدار اجرا شد:

- Receipt و fingerprint مربوط به OrganizationCreated با رکورد immutable PostgreSQL و resource IDها تطبیق داده شد.
- Receipt حسابداری، PeriodId و OrganizationId با FiscalPeriod ثبت‌شده تطبیق داده شد.
- نام فروشگاه دقیقاً از ورودی WPF ثبت شد؛ سال مالی ۱۴۰۵ به بازهٔ 2026-03-21 تا 2027-03-20 تبدیل و ذخیره شد.
- بررسی منفی PostgreSQL هیچ سند/ثبت عملیاتی Finance، Inventory یا Stock را بعد از Wizard پیدا نکرد.
- Outbox شش رویداد Organization را از مسیر mTLS به ledger تغییرناپذیر AuditSecurity رساند و acknowledgementهای پایدار را ثبت کرد.
- پس از تکمیل، Login به Dashboard انجام شد؛ Wizard بازگشت نداشت.
- نصب مجدد، Repair، حذف سرویس/Program Files و نصب مجدد بعدی وضعیت Completed، کلید DPAPI و داده‌های پایدار را حفظ کردند.

در proof منفی First-Run، `coa_account_channel_dispositions` به‌عنوان metadata سیاستی immutable مجاز است؛ اما این استثنا فقط به همین metadata محدود است و اسناد عملیاتی مالی/موجودی همچنان ممنوع‌اند.

## 6. تصمیم نهایی و مرزهای باقی‌مانده

مرحلهٔ «تکمیل اطلاعات Canonical حساب‌ها» در محدودهٔ Migration 0054 با وضعیت **VERIFIED_DISPOSABLE** تکمیل و PR #308 در main ادغام شده است.

این نتیجه به معنی اجازهٔ Production apply یا فعال‌سازی Posting نیست. موارد زیر همچنان خارج از این تحویل و مسدود هستند:

- اعمال migration روی دیتابیس عملیاتی/Production؛
- اعطای runtime grant یا ایجاد principal/credential جدید؛
- مجازکردن Manual Journal برای هر حساب؛
- فعال‌کردن Automatic Posting یا Accepted Posting Rule؛
- تغییر eligibility مرجع Opening Balance در Migration 0050؛
- رفع تعارض‌های حل‌نشده مثل 110701 یا ارتقای 5106 از DESIGN_ONLY؛
- Posting Release، Go-Live یا ایجاد اسناد مالی جدید.

هر تغییر بعدی در Canonical یا وضعیت کانال‌ها باید با تصمیم مالک، نسخهٔ جدید immutable، evidence و proof جداگانه انجام شود.

## 7. سوابق و منابع

- رزرو اولیه و محدودهٔ مصوب: `MDG-ACC-COA-CANONICAL-0054-RESERVATION-001_v0.1.md`.
- اجرای SQL: `database/migrations/0054_accounting_coa_canonical_completion.sql`.
- PostgreSQL proof: `tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-canonical-0054-proof.sql`.
- Registry جاری: `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`.
- آرشیو رجیستری پیش از ثبت verification: `docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20261227T201600Z_PRE-0054-VERIFIED-DISPOSABLE.txt`.
- PR پیاده‌سازی: #308؛ merge commit: `5490e109a886aac7f0ce380cb18b29e0a0f2b192`.
