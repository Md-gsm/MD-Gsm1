# MDG-IDENTITYACCESS-BASELINE-ACTIVATION-001
## ثبت فعال‌سازی سیاستی و تقدم اسناد IdentityAccess v2.0

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-BASELINE-ACTIVATION-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مرجع سیاستی | MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 |
| PR حامل تغییر | #92 |
| وضعیت | OWNER-APPROVED POLICY BASELINE; IMPLEMENTATION PENDING |
| Runtime | NOT AUTHORIZED |

## 1. حکم فعال‌سازی

سند `MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0` به‌عنوان مرجع یکپارچه سیاست محصول IdentityAccess پذیرفته می‌شود. این حکم تقدم و اعتبار سیاستی سند را تعیین می‌کند؛ تکمیل پیاده‌سازی، پذیرش G1، اجازه Migration/Seed، اعطای DB Grant، فعال‌سازی Endpoint یا مجوز Runtime نیست.

این ثبت در شاخه PR #92 نگهداری می‌شود. تا زمان Merge تأییدشده، تغییرات روی `main` فعال نشده‌اند. PR باید Draft بماند تا CI، بازبینی مستقل و Gateهای لازم تکمیل شوند.

## 2. تقدم اسناد و حفظ سابقه

1. ماتریس قبلی `identityaccess-permission-matrix-approval-fa.md` در محدوده Permission/Role/Grant/Scope با v2.0 جایگزین می‌شود؛ فایل قدیمی حذف یا بازنویسی نمی‌شود.
2. `identityaccess-owner-decisions-fa.md` و ADR-0013 برای تصمیم‌های غیرمتعارض تاریخی باقی می‌مانند؛ احکام متعارض فقط در دامنه‌ای که v2.0 تعیین کرده superseded هستند.
3. `identityaccess-implementation-plan.md` سند مرحله‌ای تاریخی است؛ انتظارهای متعارض ازجمله آزمون سقف دو کاربر هم‌زمان باید پیش از IA-G6 بازنگری شوند.
4. نسخه سیاست v2.0 با نسخه قرارداد فنی اسمبلی یکی نیست؛ `ModuleContractVersion.Current = "1.2"` با این ثبت تغییر نمی‌کند.
5. هر تغییر فنی در قرارداد Organization، قفل یا تراکنش نیازمند پذیرش مالک فنی و Change Request مستقل است.

## 3. supersession تصمیم نشست

بند ۱۷ سند v2.0، به‌عنوان تصمیم جدید و مؤخر مالک، احکام متعارض خلاصه بازنگری 2026-11-23 فایل `identityaccess-owner-decisions-fa.md` و بندهای Session در ADR-0013 را برای همین موضوع جایگزین می‌کند:

| موضوع | سیاست پیشین تاریخی | سیاست جاری v2.0 |
|---|---|---|
| نشست فعال پیش‌فرض هر کارمند | سقف per-account تصویب نشده بود | یک نشست فعال |
| افزایش سقف per-account | محدودیت مستقل مصوب نبود | فقط مالک، برای همان کارمند |
| مهلت عدم فعالیت | heartbeat/lease؛ TTL مطلق رد شده بود | ۱۵ دقیقه |
| عمر مطلق Session | TTL مطلق تعیین نشده بود | ۱۲ ساعت |

حداکثر پنج حساب کارمندی عملیاتی V1، محدودیت تعداد حساب‌هاست و حساب Owner جداست؛ این عدد جایگزین سقف نشست per-account نیست.

Heartbeat=30s و Lease=180s در کد/Migration/CI جزئیات فنی اتصال‌اند و به‌تنهایی اجرای inactivity=15m و absolute TTL=12h را اثبات نمی‌کنند. پیش از IA-G6 باید پیاده‌سازی و تست، انقضای بیکاری، انقضای مطلق و سقف per-account را با v2.0 تطبیق دهند. انتظار قدیمی سقف دو کاربر هم‌زمان در برنامه پیاده‌سازی مرجع سیاست جاری نیست.

## 4. تطبیق Grant در projection

بند ۷.۸ سند v2.0 برای `dashboard.assign` Grant نقش‌های `SA, MG` را مقرر کرده است. projection قبلی JSON، C# و تست فقط `SA` را منعکس می‌کرد. این تغییر Grant نقش Manager را در `identityaccess-permissions.json`، `PermissionCatalog.cs` و هر دو تست ماتریس/داشبورد همسان می‌کند. اعتبارسنج CI نیز از این پس تطابق Grant سطح Permission و projection سطح Role و قاعده SA/MG در منبع v2.0 را کنترل می‌کند.

این اصلاح فقط projection سیاست مصوب را همسان می‌کند؛ `runtimeEligible` و `runtimeAuthorization` همچنان false هستند.

## 5. وضعیت Gateها

| Gate | وضعیت |
|---|---|
| IA-G0 | COMPLETE IN PR BRANCH — سند، شناسه، نسخه، SHA و ثبت تقدم موجودند |
| IA-G1 | PARTIAL — تعارض سند/نشست ثبت شد؛ همه قراردادهای فنی و مالکین داده نهایی نشده‌اند |
| IA-G2 | PENDING EXACT-HEAD CI — اعتبارسنجی و تست‌ها باید روی Head دقیق سبز شوند |
| IA-G3 | BLOCKED / TEMPLATE ONLY — Registry خالی است تا Owner/Resolverها پذیرفته شوند |
| IA-G4 | PENDING — metadataهای اجرایی هنوز UNRESOLVED دارند |
| IA-G5 | PENDING — تولید تکرارپذیر و Seed Plan پذیرفته نشده‌اند |
| IA-G6 | PENDING — تست‌های Scope/RecordAccess/SoD/Audit/Session و شواهد CI لازم‌اند |
| IA-G7 | NOT AUTHORIZED — Review مستقل و مجوز صریح Runtime صادر نشده است |

## 6. محدودیت‌ها

- هیچ DDL، Migration، Seed یا DB Grant اجرا نمی‌شود.
- هیچ Permission برای Runtime فعال نمی‌شود؛ همه `runtimeEligible=false` می‌مانند.
- Candidateها و کلیدهای Code-only غیرفعال می‌مانند.
- `audit.read` افزونه مصوب مالک است؛ Grant پایه کارمندی ندارد و Runtime آن مجاز نیست.
- Scope چندشعبه‌ای/چندانباره V1 فعال نیست.
- PR #92 تا تکمیل Review و Gateهای مستقل Draft می‌ماند و ادغام نمی‌شود.

نتیجه: `POLICY_BASELINE_APPROVED` — `IMPLEMENTATION_PENDING` — `RUNTIME_NOT_AUTHORIZED`.
هر تغییر سیاستی نیازمند Change Request، نسخه جدید مرجع ماشین‌خوان و به‌روزرسانی SHA256 است.
