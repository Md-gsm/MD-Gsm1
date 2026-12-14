# MDG-IDENTITYACCESS-IMPLEMENTATION-BASELINE-001
## سند مبنای اجرایی IdentityAccess

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-IMPLEMENTATION-BASELINE-001 |
| نسخه | 1.0 |
| تاریخ | 2026-12-01 |
| مرجع سیاستی | MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 |
| وضعیت سیاست | OWNER_APPROVED |
| وضعیت پیاده‌سازی | IMPLEMENTATION_PENDING |
| Runtime | NOT_AUTHORIZED |

## 1. جایگاه و ترتیب اعتبار

این سند روش اجرایی پیاده‌سازی سیاست v2.0 است؛ سند v2.0 مرجع یگانه تصمیمات محصولی IdentityAccess است. این سند به‌تنهایی مجوز Runtime، DDL، Migration، Seed، اعطای DB Grant یا انتشار عملیاتی صادر نمی‌کند.

ترتیب اعتبار: (۱) سند سیاستی v2.0، (۲) `identityaccess-permissions.json` به‌عنوان projection ماشین‌خوان، (۳) Resource Registry و Schema، (۴) C# و تست‌ها به‌عنوان projection و شواهد، (۵) اسناد قبلی به‌عنوان سابقه؛ تعارض‌های محدود فقط طبق Activation Record superseded می‌شوند.

نسخه سیاست v2.0 با نسخه اسمبلی/قرارداد `MDGsm.IdentityAccess.Contracts` برابر نیست؛ `ModuleContractVersion.Current = "1.2"` تا Change Request فنی مستقل تغییر نمی‌کند.

## 2. اصول الزام‌آور

- Default Deny، Fail Closed و enforcement سمت سرور؛ Client مرجع Account، Role، Owner، Scope یا Assignment نیست.
- یک حساب Product Owner با کلید `super_admin`؛ این هویت Role کارمندی نیست و حساب System Manager دوم وجود ندارد.
- ۹ Role کارمندی: `manager`، `receptionist`، `technician`، `warehouse`، `salesperson`، `purchaser`، `cashier`، `accountant` و `viewer`.
- سقف V1 حداکثر پنج حساب کارمندی عملیاتی است؛ حساب مالک جداست. این محدودیت تعداد حساب‌ها با سقف نشست per-account یکی نیست.
- تقدم ارزیابی: `HARD_DENY > USER_DENY > USER_GRANT > ROLE_GRANT > DEFAULT_DENY`.
- ده OperationClass مستقل: READ، CREATE، EDIT، FINALIZE، APPROVE، REVERSE، EXPORT، PRINT، CONFIGURE و DELETE؛ هیچ مجوز ضمنی وجود ندارد.
- Permission، Scope و Record Access سه کنترل مستقل‌اند. مالکیت داده و Assignment را فقط ماژول صاحب داده تأمین می‌کند.
- برای عملیات مشمول Approval، درخواست‌کننده و تأییدکننده کارمندی مستقل‌اند؛ تأیید به همان Payload متصل و در Commit دوباره بررسی می‌شود.
- Audit حساس باید پایدار و append-only باشد؛ شکست Audit مانع Commit عملیات حساس است. Secret و Token وارد Audit نمی‌شود.
- اسناد نهایی مالی/تجاری مستقیماً بازنویسی نمی‌شوند؛ اصلاح از مسیر Correction/Reversal معتبر انجام می‌شود.
- Scope چندشعبه‌ای/چندانباره خارج از دامنه V1 است مگر با تصمیم و قرارداد مستقل.

## 3. سیاست نشست، رمز و قفل ورود

بندهای ۱۷ و ۱۸ سند v2.0 مبنای قطعی‌اند:

| کنترل | مقدار مصوب |
|---|---|
| نشست فعال پیش‌فرض هر کارمند | یک نشست |
| افزایش سقف per-account | فقط به‌وسیله مالک و به‌صورت مستقل برای هر کارمند |
| مهلت عدم فعالیت | ۱۵ دقیقه |
| حداکثر عمر مطلق Session | ۱۲ ساعت |
| تلاش ناموفق متوالی ورود | ۵ |
| مدت قفل ورود | ۱۵ دقیقه |

پس از هرکدام از مهلت عدم فعالیت یا عمر مطلق، احراز هویت مجدد الزامی است. تغییر سقف نشست یا تنظیم امنیتی باید با مجوز اختصاصی مالک، دلیل و Audit انجام شود. Reset رمز یا غیرفعال‌سازی حساب، نشست‌های آن حساب را باطل می‌کند.

در شاخه PR #92، Workflow فعلی مقادیر `max_active_users=5`، `heartbeat_interval_seconds=30` و `session_lease_seconds=180` را در یک تست PostgreSQL بررسی می‌کند. Heartbeat/Lease فنی به‌تنهایی اجرای سیاست ۱۵ دقیقه idle و ۱۲ ساعت absolute TTL را ثابت نمی‌کند. نقش این مقادیر و تست‌های انقضای بیکاری، انقضای مطلق و سقف نشست per-account باید پیش از بسته‌شدن IA-G6 تطبیق داده شوند.

## 4. کاتالوگ Permission و Resource Registry

کاتالوگ شامل ۶۲ Permission پایه و یک Extension مصوب `audit.read`، در مجموع ۶۳ کلید است. `audit.read` Grant پایه هیچ Role کارمندی را ندارد و با `audit.security.read` متفاوت است.

هر ردیف باید کلید یکتا و metadata قابل‌ردیابی برای Resource، OperationClass، BusinessAction، Grant، Scope، Owner، Resolver، RecordAccessPolicy، Approval، Threshold، SoD، استثنای Owner، محدودیت Session، Sensitive Data، Fail Policy، Audit، Source و Test داشته باشد. هر فیلد نامعلوم `UNRESOLVED` می‌ماند؛ حدس‌زدن مجاز نیست. همه ردیف‌ها تا مجوز رسمی `runtimeEligible=false` هستند.

برای هر Resource قابل‌فعال‌سازی باید Owner ماژول، مالک رابطه دسترسی، ScopeResolver، PermissionKey، Scope type، RecordAccessPolicy، Failure/Audit policy، قرارداد منبع و تست‌های پذیرفته‌شده داشته باشد. Registry فعلاً خالی است؛ هیچ Owner یا Resolver از روی حدس ساخته نمی‌شود و از Template هیچ DDL/Migration تولید نمی‌شود.

## 5. Gateهای پذیرش

| Gate | شرط خروج |
|---|---|
| IA-G0 — تثبیت مبنا | سند v2.0، شناسه، نسخه، SHA، کاتالوگ و Activation Record قابل‌ردیابی باشند |
| IA-G1 — تقدم و تعارض | اسناد متعارض تعیین تقدم شوند؛ قراردادهای فنی و مالکین داده تعیین تکلیف شوند |
| IA-G2 — کاتالوگ و projection | ۶۳ کلید یکتا؛ ۶۲ پایه + audit.read؛ بدون اختلاف JSON/C#/تست/Role Grant |
| IA-G3 — Resource Registry | تمام Resourceهای R1 Owner، Relationship Owner، Resolver، Scope و Record Access پذیرفته‌شده داشته باشند |
| IA-G4 — metadata | هیچ UNRESOLVED برای Permission قابل‌فعال‌سازی باقی نماند |
| IA-G5 — تولید و Seed Plan | خروجی تکرارپذیر با Hash/Diff؛ Seed Plan فقط غیر اجرایی و بازبینی‌شده |
| IA-G6 — شواهد | تست‌های مثبت/منفی، Scope/RecordAccess، SoD/Approval، Threshold، Audit، Session، Replay، concurrency، fail-closed و CI روی SHA دقیق سبز باشند |
| IA-G7 — مجوز Release/Runtime | Review مستقل Security و Architecture، پذیرش مالکان فنی و مجوز صریح Owner ثبت شود |

عبور از هر Gate فقط همان Gate را می‌بندد؛ هیچ ارتقای ضمنی به Gate بعدی وجود ندارد.

## 6. مسئولیت پذیرش

- Product Owner: سیاست، استثناها، Grant/Override، Change Control و مجوز Runtime.
- IdentityAccess: Principal، Account، Session، Role، Permission Evaluation، Credential Lifecycle و Fail Closed.
- Organization/Data Ownership: روابط و Assignment و منبع authoritative Scope.
- Persons: Resource اشخاص و Record Access.
- Inventory: کالا، انبار، گردش، شمارش و اصلاح موجودی.
- Finance: Voucher، دوره، Posting/Reversal، Threshold و immutability.
- Audit/Security: طبقه‌بندی، رخداد، append-only، محرمانگی و Integrity.
- هر ماژول منبع: قرارداد Resource، BusinessAction و Integration Tests.

## 7. وضعیت فعلی

Policy Baseline برابر OWNER_APPROVED است. IA-G0 در شاخه PR #92 ثبت شده؛ IA-G1 جزئی است؛ IA-G2 منتظر exact-head CI؛ IA-G3 به‌علت Registry خالی مسدود/محدود به Template؛ IA-G4 به‌علت metadataهای UNRESOLVED باز؛ IA-G5 تولید تکرارپذیر و Seed Plan را لازم دارد؛ IA-G6 شواهد کامل و تطبیق Session را لازم دارد؛ IA-G7 مجوز ندارد.

این سند مبنای اجرایی مصوب برای تکمیل است، نه اعلام تکمیل G1 تا G7. تا پذیرش همه Gateها هیچ DDL، Migration، Seed، DB Grant یا Permission عملیاتی فعال نمی‌شود.
