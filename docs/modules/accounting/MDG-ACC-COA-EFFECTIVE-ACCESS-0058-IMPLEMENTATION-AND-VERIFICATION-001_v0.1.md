# پیاده‌سازی Migration 0058 — نمای مؤثر دسترسی ۸۱ حساب COA

| مشخصه | مقدار |
|---|---|
| Version | 0.1 |
| Migration | 0058 |
| وضعیت | AUTHORIZED_IN_PR — bounded read-only implementation |
| مبنای رزرو | PR #315، merge commit `ab0aec135e5ebbd01293b5aebe8f1c66c116f77e` |
| مالک schema | Accounting |
| محدوده | read model، API/Desktop، Runtime ACL، PostgreSQL 18 proofs |
| Production apply | خارج از محدوده |

## قرارداد امنیتی

تابع ثابت `accounting.read_effective_coa_account_access(date)` دقیقاً یک ردیف برای هر ۸۱ حساب جاری برمی‌گرداند و بر اساس AccountId + AccountCode + DefinitionVersion، سه کانال را مستقل ارزیابی می‌کند. تابع `STABLE SECURITY DEFINER` با `search_path` ثابت است. Migration به نقش داخلی `mdgsm_schema_owner` فقط `USAGE` روی schema `accounting` می‌دهد و آن را اثبات می‌کند؛ Runtime فقط EXECUTE روی همین تابع دارد و هیچ SELECT مستقیمی بر جدول‌های authorization، evidence، Opening یا Posting اضافه نمی‌شود.

### Manual Journal
منبع حقیقت فقط آخرین authorization همان AccountCode و DefinitionVersion از Migration 0057 است. آخرین BLOCK، نبود authorization، تعریف کهنه، خارج‌بودن تاریخ از بازه، عدم تطبیق Owner decision/hash/locator، نبود account-decision link، نداشتن شواهد Canonical معتبر برای AccountClass/Nature/NormalBalance/Effective dates یا نامشخص‌بودن NOT_APPLICABLE برای Subledger/Tax همگی BLOCKED می‌مانند. ALLOW فقط در صورت عبور از تمام این شروط گزارش می‌شود. هیچ authorization ساخته یا تغییر داده نمی‌شود.

### Opening Balance
تنها مرجع، view جاری `accounting.opening_balance_current_account_eligibility` متعلق به Migration 0050 است. وضعیت قدیمی، غایب، BLOCK یا تاریخ خارج از بازهٔ مؤثر حساب، BLOCKED می‌ماند. هیچ جدول یا permission دوم ایجاد نشده است.

### Automatic Posting
خروجی هرگز ALLOW نیست. در نبود ارتباط candidate رویداد، validator فعال، Rule پذیرفته‌شده یا تطبیق دقیق سه‌گانه، BLOCKED با کد مانع مشخص برمی‌گردد. فقط در صورت وجود Candidate event + Accepted rule + Active source validator منطبق، وضعیت EVENT_SCOPED می‌شود؛ آن وضعیت مجوز ثبت نیست و به کنترل‌های خط، tax، period، dimension، subledger و خود Writer واگذار می‌شود.

## خروجی Read Model
- Effective date، شناسه و نسخهٔ جاری تعریف؛
- Manual: status، blocker، authorization version/definition version، disposition، effective window، decision/source/hash/locator؛
- Opening: status، blocker، eligibility version/definition version، side، decision/source/hash/locator؛
- Automatic: status، blocker، candidate event count، active validator count، Accepted rule count.

## آزمون‌ها
- PostgreSQL 18.6 disposable Linux و Windows: exactly 81، no 110809، exact-current joins، مستقل‌بودن سه کانال، stale/missing/effective-window fail-closed، no account-wide Automatic ALLOW؛
- Runtime EXECUTE-only و negative ACL روی تمام source authorities؛
- C# query/API model، wire contract، Desktop read-only card؛
- replay/checksum و migration history exact head.

## موارد خارج از محدوده
0058 هیچ DML بر COA، Manual authorization، Opening eligibility، Posting Rule یا source validator انجام نمی‌دهد؛ Manual/Opening ALLOW seed نمی‌کند؛ 0054/0057 را بازنویسی نمی‌کند؛ هیچ سند مالی نمی‌سازد و migration را روی دیتابیس واقعی اعمال نمی‌کند. اصلاح write-time guardهای Manual 0057 نیازمند migration append-only بعدی و خارج از این read-only migration است.
