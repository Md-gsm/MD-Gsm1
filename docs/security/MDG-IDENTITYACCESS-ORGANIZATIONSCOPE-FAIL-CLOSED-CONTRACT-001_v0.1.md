# MDG-IDENTITYACCESS-ORGANIZATIONSCOPE-FAIL-CLOSED-CONTRACT-001
## قرارداد مصرف امن Branch/Warehouse Scope در IdentityAccess تا زمان پذیرش Organization Resolver

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-ORGANIZATIONSCOPE-FAIL-CLOSED-CONTRACT-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مالک این قرارداد | IdentityAccess |
| مالک دامنه Branch/Warehouse/Assignment | Organization |
| مرجع سیاستی | IdentityAccess Permission Matrix v2.0 |
| مرجع ترکیب Scope | Organization Assignment Scope Physical Design v1.5 |
| وضعیت | IDENTITYACCESS-SIDE FAIL-CLOSED CONTRACT — ORGANIZATION OWNER CONCURRENCE / PERSISTENCE / RESOLVER OPEN |
| Runtime | NOT_AUTHORIZED |

## 1. هدف و محدوده

این قرارداد مرز مصرف IdentityAccess برای Branch/Warehouse/AccountAssignment را مشخص می‌کند. هدف آن حفظ جدایی Permission از Scope و جلوگیری از ساخت Allow بر اساس شناسه ارسالی Client، نقش، cache یا داده فاقد منبع canonical است.

این سند فقط قرارداد سمت IdentityAccess برای عدم‌فعال‌سازی امن را تثبیت می‌کند. این سند Organization concurrence، منبع canonical، Resolver عملیاتی، persistence adapter، schema، migration، API consumer یا مجوز production ایجاد نمی‌کند.

## 2. مالکیت داده و مرز ماژول

1. Organization مالک Branch و Warehouse master، رابطه Warehouse-to-Branch، و facts مربوط به AccountBranchAssignment و AccountWarehouseAssignment است.
2. IdentityAccess مالک Account، Credential، Session، Role، Permission و Grant است. Scope ID در IdentityAccess صرفاً یک شناسه opaque در Grant است و اثبات وجود، وضعیت یا assignment نیست.
3. IdentityAccess نباید جدول خصوصی Organization را query کند، aggregate سازمانی را کپی کند، assignment بسازد یا از Employee/Employment/Role نتیجه انتساب بگیرد.
4. شناسه BranchId/WarehouseId از Client فقط selector است؛ هرگز evidence مجوز نیست.
5. Resource context رکورد واقعی باید از ماژول صاحب منبع resolve شود و پیش از materialization در تمام query pathها اعمال گردد.

## 3. ترکیب مجوز جاری و آینده

برای هر قابلیت Organization-scoped، نتیجه نهایی باید حاصل اجتماع مستقل و هم‌زمان این کنترل‌ها باشد:

EffectiveAccess = Permission AND OrganizationScope AND DataClassification

- Permission بدون Scope کافی نیست.
- OrganizationScope بدون Permission کافی نیست.
- DataClassification کنترل مستقل است و هیچ‌یک از دو مورد قبلی آن را دور نمی‌زند.
- Product Owner binding یک واقعیت و شرط مستقل است؛ جای Permission را نمی‌گیرد و به‌تنهایی مجوز نیست.
- Role name، SuperAdmin، System Manager، GitHub identity، Client claim و wildcard نمی‌توانند Scope ایجاد کنند.

هیچ‌یک از هشت candidate capability سازمان در PermissionCatalog جاری پذیرفته یا Grant نشده است. بنابراین این قرارداد به‌تنهایی هیچ قابلیت Organization را فعال نمی‌کند.

## 4. قواعد Scope که در صورت پذیرش آینده الزام‌آورند

### 4.1 Branch scope

یک branch فقط زمانی می‌تواند در Scope مؤثر یک principal باشد که منبع authoritative متعلق به Organization وجود و فعال بودن آن Branch و AccountBranchAssignment فعال و مؤثر برای همان Account را اثبات کند. BranchId ارسالی Client فقط selector است.

### 4.2 Warehouse scope

مطابق Organization physical design v1.5، Warehouse-scoped access در صورت پذیرش آینده نیازمند:
- Warehouse مشخص و فعال؛
- Assignment فعال و دقیق همان Account به همان Warehouse؛
- رابطه فعلی معتبر Warehouse با Branch فعال.

Assignment به Branch به‌تنهایی به همه Warehouseهای آن Branch تعمیم داده نمی‌شود. در عین حال، برای این ترکیب پذیرفته‌شده، Parent Branch assignment جداگانه شرط اضافه نیست؛ شرط، Warehouse assignment دقیق و Branch relationship معتبر است.

### 4.3 Resource/RowScope

برای هر رکورد واقعی، مالک منبع باید BranchId/WarehouseId و state مؤثر را resolve کند. Scope قبل از materialization باید در list/search/detail/count/pagination/aggregate/dashboard/report/print/export و هر مسیر API دیگر اعمال شود. داده تاریخی طبق lifecycle مصوب خوانده می‌شود و archive/reassignment از حدس Runtime پیروی نمی‌کند.

این قواعد در این سند به‌عنوان قواعد طراحی مشروط ثبت شده‌اند؛ تا concurrence Organization و انتشار Resolver معتبر، هیچ‌یک مجوز Allow نمی‌دهد.

## 5. رفتار الزامی Fail-Closed

| وضعیت | نتیجه داخلی | رفتار مجوز |
|---|---|---|
| Organization Resolver یا source canonical هنوز منتشر/ثبت/پذیرفته نشده | Unavailable | هرگز Allow نشود |
| Resolver timeout، DB outage، exception، داده ناقص یا قرارداد ناشناخته | Unavailable | هرگز Allow نشود |
| Branch/Warehouse در منبع معتبر غیرفعال/ناموجود است یا assignment مؤثر وجود ندارد | Denied | هرگز Allow نشود |
| شناسه Client با context منبع مالک ناسازگار است | Denied | هرگز Allow نشود |
| فقط Permission، Role، cache یا شناسه opaque بدون proof سازمانی وجود دارد | Denied یا Unavailable طبق علت | هرگز Allow نشود |

**قاعده جاری:** نبود source/Resolver معتبر = Unavailable و نتیجهٔ fail-closed. هر درخواست Organization-scope که نتواند Permission و OrganizationScope مستقل را اثبات کند، Allow نمی‌شود.

## 6. تراکنش و concurrency

برای هر mutation آینده که به Scope سازمانی وابسته است:
1. guard مجوز IdentityAccess باید روی همان connection و transaction فراخواننده ارزیابی شود و قفل‌های مؤثر آن تا commit/rollback حفظ شوند.
2. Organization assignment و state مؤثر باید در transaction/guard یا با concurrency token معتبر تا نقطه Commit مجدداً بررسی شوند.
3. ترتیب قفل سراسری Platform هنوز normative و پذیرفته‌شده نیست؛ بنابراین این قرارداد هیچ cross-module production writer را مجاز نمی‌کند.
4. Timeout، deadlock، cancellation، rollback، crash-before-commit، unknown-commit و replay باید در آزمایش مستقل PostgreSQL اثبات شوند.
5. تا پذیرش global order و resolver consistency، mutation تولیدی متکی بر Branch/Warehouse scope ممنوع است.

## 7. شروط لازم پیش از تغییر از Fail-Closed به Allow

1. Organization owner concurrence رسمی روی ownership split، lifecycle assignment، Warehouse rule و RowScope composition.
2. انتشار physical schema، migration رزروشده و مجاز، persistence adapter و Resolver authoritative متعلق به Organization.
3. قرارداد نسخه‌دار Resolver با خروجی typed AllowWithAuthoritativeContext، Deny و Unavailable و تعریف freshness/linearization.
4. پذیرش IdentityAccess owner برای هر canonical PermissionKey و command-to-key matrix، role/no-grant matrix، scope type، SuperAdmin impact، SoD، Approval و Audit.
5. پذیرش Platform و مالکان منابع برای global lock order، isolation، transaction limits، lease margin، retry/rollback/replay semantics.
6. آزمون‌های PostgreSQL/HTTP مثبت و منفی، تمام query surfaces، cross-branch/cross-warehouse denial، revoke/archive/reassignment race، stale data، resolver outage و IDOR.
7. بازبینی مستقل و مجوز جداگانه G1/Runtime قبل از production activation.

## 8. عدم‌تغییر و عدم‌مجوز

این قرارداد:
- هیچ organization.* PermissionKey، Role grant، scope، Resource Registry entry یا wildcard ایجاد نمی‌کند؛
- هیچ DDL، Migration، Seed، DB Grant، FK، schema، resolver، adapter، endpoint یا production consumer ایجاد/فعال نمی‌کند؛
- Organization concurrence یا Platform/AuditSecurity sign-off را جعل نمی‌کند؛
- مجوز production mutation، Runtime، G1 یا Go-Live صادر نمی‌کند.

g1Authorized=false، runtimeAuthorization=false و همه runtimeEligible=false باقی می‌مانند.

**نتیجه:** مرز مصرف IdentityAccess برای Branch/Warehouse در وضعیت فعلی fail-closed و قابل‌ممیزی است؛ تا پذیرش Organization/Platform و منبع Resolver معتبر، هیچ Allow صادر نمی‌شود.

**END — MDG-IDENTITYACCESS-ORGANIZATIONSCOPE-FAIL-CLOSED-CONTRACT-001 v0.1**
