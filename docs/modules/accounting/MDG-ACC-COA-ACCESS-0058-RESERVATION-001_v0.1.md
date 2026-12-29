# MDG-ACC-COA-ACCESS-0058-RESERVATION-001
## رزرو Migration 0058 — نمای مرکزی دسترسی مؤثر ۸۱ حساب COA

| مشخصه | مقدار |
|---|---|
| Version | 0.1 |
| تاریخ | 2026-12-29 |
| Custody | WG-0 |
| Owner | Accounting |
| وضعیت | AUTHORIZED_IN_PR — bounded read-only 0058 implementation |
| Parent baseline | main at e49699f3708c7f0048b0f02192b7b55c33d0d26e |
| Migration | 0058 |
| مصرف‌کننده | Chart of Accounts API / Desktop read-only catalog |
| منابع حقیقت | COA 0052/0054، Opening Balance 0050، Posting 0053، Manual Journal 0057 |

## 1. هدف و شکاف موجود

COA فعلی، ۸۱ حساب را با hierarchy، عناوین، ۱۲ ویژگی Canonical و lineage نمایش می‌دهد؛ اما کارت حساب، وضعیت مؤثر مجوزها را از تمام مراجع نسخه‌دار جاری کنار هم نشان نمی‌دهد. نمای Canonical ایجادشده در 0054 پیش از Manual authorization در 0057 ساخته شده است؛ بنابراین snapshot بلوکهٔ 0054 به‌تنهایی مرجع نهایی اجازهٔ دستی پس از 0057 نیست.

0058 فقط یک read model واحد برای پاسخ‌گویی به این پرسش می‌سازد: «این حساب در تاریخ مؤثر انتخاب‌شده، در هر کانال چه وضعیتی دارد، تصمیم از کجا آمده و چه چیزی مانع استفاده است؟» این migration حق استفاده ایجاد نمی‌کند و مرجع مالکیت/تصمیم هیچ جدول موجود را تغییر نمی‌دهد.

## 2. قرارداد خروجی

خروجی باید دقیقاً یک ردیف برای هر یک از ۸۱ حساب قابل استفادهٔ جاری داشته باشد و حداقل این موارد را برگرداند:

- AccountId، AccountCode، نسخهٔ جاری تعریف COA و تاریخ ارزیابی؛
- Manual Journal: وضعیت مؤثر، نسخهٔ authorization در صورت وجود، بازهٔ اثر، تصمیم، منبع/locator و blocker؛
- Opening Balance: وضعیت، eligibility version، سمت مجاز، تصمیم و منبع/locator؛
- Automatic Posting: وضعیت فعلی gateها و blockerهای قابل تشخیص؛ صریحاً اعلام شود که مجوز این کانال فقط در ترکیب FinancialEvent + source validator + Accepted Rule + تاریخ/مالیات + account/line guards ارزیابی می‌شود و account-level ALLOW وجود ندارد.

وضعیت‌های نمایشی باید معنای قطعی داشته باشند: ALLOW فقط برای مجوز صریح همان کانال و همان نسخه/تاریخ، BLOCKED برای نبود یا رد مجوز/شاهد، و EVENT_SCOPED فقط برای توضیح نیاز به ارزیابی رویداد/خط؛ EVENT_SCOPED هرگز مجوز ثبت نیست.

## 3. منابع حقیقت و قواعد حل تعارض

### Manual Journal — Migration 0057
- فقط آخرین authorization_version برای ترکیب AccountCode + AccountDefinitionVersion ملاک است.
- authorization باید به نسخهٔ جاری و دقیق COA متصل باشد.
- آخرین BLOCK، نسخهٔ کهنه، نبود رکورد، یا خارج‌بودن تاریخ از بازهٔ اثر => BLOCKED؛ نباید به نسخهٔ قدیمی‌تر ALLOW برگشت.
- آخرین ALLOW فقط وضعیت مجوز حساب برای Manual را نشان می‌دهد؛ کنترل live permission، session، role/SoD، leaf، Nature/NormalBalance، FiscalPeriod، balance و finalization همچنان در command/DB guards مستقل باقی می‌ماند.
- هیچ تغییری در coa_account_channel_dispositions نسخهٔ 0054 مجاز نیست.

### Opening Balance — Migration 0050
- فقط opening_balance_account_eligibility و view فعلی/مرجع exact-current آن ملاک‌اند.
- هیچ جدول، seed یا تابع مستقل برای Opening eligibility ایجاد نمی‌شود.
- فقط آخرین eligibility برای همان AccountCode + نسخهٔ جاری تعریف ملاک است؛ نبود یا عدم تطابق نسخه => BLOCKED.
- ALLOW موجود نیز جایگزین کنترل‌های document/line/side، ControlOnly، leaf، Nature/NormalBalance و Owner evidence در writer نمی‌شود.

### Automatic Posting — Migration 0053
- هیچ account-wide ALLOW ساخته نمی‌شود.
- نبود ACCEPTED Rule معتبر و ACTIVE source validator، وضعیت جاری را BLOCKED می‌کند.
- حتی با وجود Rule/validator، نتیجهٔ ردیف فقط EVENT_SCOPED است و به معنای مجوز عمومی حساب نیست؛ Writer باید event، module، validator، effective date، tax policy، account/line، dimension، subledger و سایر guardها را در همان تراکنش بررسی کند.
- این migration هیچ Rule، validator، Tax policy یا source adapter جدیدی فعال نمی‌کند.

## 4. مرز امنیتی و API

- خروجی باید از یک تابع/شیء read-only با سطح دسترسی محدود به Runtime ارائه شود؛ ترجیح با تابع ثابت SECURITY DEFINER با search_path امن و signature ثابت است.
- PUBLIC دسترسی نمی‌گیرد. Runtime فقط EXECUTE روی همان تابع یا SELECT روی projection تأییدشده را دریافت می‌کند؛ هرگز SELECT مستقیم روی جدول‌های authorization، evidence، posting rule، source registry، Journal، JournalLine یا ledger داده نمی‌شود.
- database/operations/accounting-first-run-runtime-role-grants.sql و ACL verifier باید grant و negative privilege را صریحاً اثبات کنند.
- Endpoint موجود Chart of Accounts همچنان finance.read را با live session در همان Repeatable Read transaction بررسی می‌کند؛ خود function جایگزین IdentityAccess نیست.
- قرارداد HTTP باید versioned باشد و Client/Desktop بدون reference مستقیم به ماژول Accounting باقی بماند.
- UI باید سه کانال را مجزا نمایش دهد و در کنار هر BLOCKED علت و مرجع تصمیم/شاهد را نشان دهد.

## 5. آزمون‌های الزامی

1. دقیقاً ۸۱ حساب جاری؛ ۱۱۰۸۰۹ خارج از projection؛ یک ردیف برای هر AccountId/AccountCode.
2. اتصال دقیق هر کانال به نسخهٔ جاری حساب و رد نسخهٔ قدیمی، دادهٔ orphan و اختلاف AccountCode/AccountId.
3. Manual: نبود authorization، آخرین BLOCK، ALLOW منقضی/آینده، نسخهٔ stale، replay و evidence mismatch؛ هیچ fallback به ALLOW قدیمی.
4. Opening: نبود رکورد، BLOCK، ALLOW exact-current و mismatch نسخه؛ هیچ مرجع دوم یا inheritance از Manual.
5. Automatic: صفر Accepted Rule/validator در خط مبنا؛ هرگز account-level ALLOW؛ حضور Rule/validator فقط EVENT_SCOPED و نیازمند بررسی Writer.
6. آزمون منفی عدم سرایت اجازه بین سه کانال و حفظ 0054 immutable dispositions.
7. PostgreSQL 18 disposable exact-head proof روی Linux و Windows، fresh migration chain، replay/checksum، rollback و concurrent reads.
8. Runtime: EXECUTE-only برای access function، بدون SELECT مستقیم روی source tables؛ API denial بدون finance.read و پاسخ صحیح برای permission unavailable.
9. Unit/contract/API/desktop model tests، migration registry/resource/checksum و CI.
10. عدم ایجاد Journal، Posting Receipt، سند افتتاحیه، تغییر موجودی یا اثر مالی از مسیر read-only.

## 6. موارد خارج از رزرو

هیچ SQL/DDL یا schema apply در این رزرو اجرا نمی‌شود. این رزرو شامل موارد زیر نیست: مجازکردن هیچ حسابی، تغییر ۱۲ ویژگی Canonical، بازنویسی 0054، seed مجوز Manual/Opening، ایجاد Accepted Posting Rule یا ACTIVE validator، اتصال ماژول‌های Sales/Inventory/RepairOperations/Purchasing/Treasury، تغییر role/LOGIN/credential، broad table grant، Production apply، Posting Release، Go-Live یا ایجاد سند مالی.

پس از merge رزرو PR #315، مالک اجرای محدود همین محدوده را برای PR پیاده‌سازی 0058 مجاز کرد. SQL، تابع read-only، اتصال API/Desktop، ACL و آزمون‌های PostgreSQL 18.6 در PR پیاده‌سازی ارائه می‌شوند. این مجوز هیچ ALLOW/Rule/Validator جدید، Production apply، Posting Release یا Go-Live را شامل نمی‌شود. اصلاح write-time guardهای Manual 0057 باید در migration append-only بعدی انجام شود.
