# MDG-IDENTITYACCESS-MODULE-BASELINE-SESSION-SUPERSESSION-001
## الحاقیه تقدم سیاست نشست بر مبنای IdentityAccess v2.0

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-MODULE-BASELINE-SESSION-SUPERSESSION-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| سند پایه | MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 |
| مرجع سیاستی مؤخر | MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 |
| ثبت تقدم | MDG-IDENTITYACCESS-BASELINE-ACTIVATION-001 v0.1 |
| وضعیت | OWNER-APPROVED POLICY CLARIFICATION; IMPLEMENTATION AND TESTS OPEN |
| Runtime | NOT_AUTHORIZED |

## 1. دامنه تقدم

این الحاقیه فقط بند 5.3 با عنوان Sessions and concurrent accounts در سند MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 را از حیث سیاست محصولی نشست جایگزین می‌کند. تمام پذیرش‌های دیگر v1.2، از جمله مرز مالکیت IdentityAccess و نسخه قرارداد عمومی API برابر 1.2، بدون تغییر باقی می‌مانند.

سند سیاستی MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 مرجع مؤخر و جاری است. هر گزاره مخالف در §5.3 نسخه v1.2 فقط در محدوده سیاست نشست تاریخی محسوب می‌شود؛ سند v1.2 حذف یا بازنویسی نشده است.

## 2. سیاست جاری نشست

| کنترل | مقدار جاری |
|---|---|
| نشست فعال پیش‌فرض برای هر کارمند | یک نشست |
| افزایش سقف per-account | فقط به‌وسیله Product Owner، مستقل برای همان کارمند و با مجوز/Audit اختصاصی |
| حداکثر عدم فعالیت | ۱۵ دقیقه |
| حداکثر عمر مطلق Session | ۱۲ ساعت |
| تلاش ناموفق متوالی ورود | ۵ |
| قفل پس از حد تلاش | ۱۵ دقیقه |

پس از رسیدن به هرکدام از مهلت عدم فعالیت یا عمر مطلق، احراز هویت مجدد الزامی است. سقف حساب‌های کارمندی V1 و سقف نشست هم‌زمان هر حساب دو محدودیت مستقل‌اند؛ عدد حداکثر پنج حساب کارمندی، جایگزین سقف یک نشست per-account نیست.

## 3. تفکیک جزئیات اتصال از سیاست امنیتی

مقادیر heartbeat برابر ۳۰ ثانیه و lease برابر ۱۸۰ ثانیه، در صورت استفاده در پیاده‌سازی، فقط پارامترهای فنی تشخیص اتصال/تمدید lease هستند. این مقادیر:
- مهلت عدم فعالیت ۱۵ دقیقه را جایگزین نمی‌کنند؛
- عمر مطلق ۱۲ ساعت را تأمین یا اثبات نمی‌کنند؛
- سقف نشست per-account را اثبات نمی‌کنند؛
- تصمیم اعتبار Session تا لحظه Commit در تراکنش چندماژولی را تعیین نمی‌کنند.

کد و تست موجود که فقط heartbeat/lease یا سقف ظرفیت سیستمی قدیمی را بررسی می‌کند، شاهد اجرای سیاست v2.0 محسوب نمی‌شود. تطبیق Domain، PostgreSQL adapter، middleware، revocation، expiry و تست‌های مرزی/concurrency باید در Gate شواهد IA-G6 انجام شود.

## 4. عدم تغییر و محدودیت اجرایی

این الحاقیه:
- نسخه ModuleContractVersion.Current = 1.2 را تغییر نمی‌دهد؛
- مجوز تغییر عمومی API، migration، DDL، seed، DB grant یا role ایجاد نمی‌کند؛
- هیچ Session یا Permission را در Runtime فعال نمی‌کند؛
- پذیرش global lock order یا lease validity through commit را صادر نمی‌کند؛
- هیچ‌یک از Gateهای IA-G0 تا IA-G7 را به‌تنهایی نمی‌بندد.

runtimeAuthorization=false و همه runtimeEligible=false باقی می‌مانند. PR #92 باید Draft، open و unmerged بماند.

**نتیجه:** سیاست نشست v2.0 از نظر تقدم سندی جاری و الزام‌آور است؛ انطباق پیاده‌سازی و آزمون‌ها هنوز باید در IA-G6 اثبات شود.

**END — MDG-IDENTITYACCESS-MODULE-BASELINE-SESSION-SUPERSESSION-001 v0.1**
