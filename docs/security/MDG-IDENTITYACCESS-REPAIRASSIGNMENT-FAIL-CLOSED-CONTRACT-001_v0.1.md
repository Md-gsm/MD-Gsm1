# MDG-IDENTITYACCESS-REPAIRASSIGNMENT-FAIL-CLOSED-CONTRACT-001
## قرارداد مصرف امن Scope تخصیص تعمیرکار در IdentityAccess تا زمان انتشار منبع authoritative

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-REPAIRASSIGNMENT-FAIL-CLOSED-CONTRACT-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مالک این قرارداد | IdentityAccess |
| مالک داده Repair Assignment | RepairOperations |
| مرجع هویت تکنسین | Persons / PartyId |
| وضعیت | IDENTITYACCESS-SIDE FAIL-CLOSED CONTRACT — REPAIROPERATIONS SOURCE CONTRACT NOT PUBLISHED |
| Runtime | NOT_AUTHORIZED |

## 1. هدف و محدوده

این قرارداد فقط مرز مصرف IdentityAccess برای تشخیص Scope تعمیرکار را تثبیت می‌کند تا در نبود منبع authoritative هیچ دسترسی به داده تعمیر از روی نقش، هویت یا ورودی Client ساخته نشود.

این سند **قرارداد منبع RepairOperations نیست** و هیچ تعهد یا پذیرش فنی از طرف RepairOperations جعل نمی‌کند. قرارداد فعلی RepairOperations اعلام می‌کند آن ماژول مالک مهارت، قابلیت، زمان‌بندی، assignment و چرخه تعمیر است؛ اما هنوز runtime source-event contract منتشر نشده و owner-review proposal موجود، قرارداد پذیرفته‌شده یا منبع اجرایی نیست.

## 2. مالکیت داده و مرز ماژول

1. RepairOperations تنها مالک دامنه‌ای Repair Assignment، انتساب تکنسین به پرونده/کار تعمیر، lifecycle، لغو/انتقال و تاریخچه آن است.
2. Persons مالک هویت شخص/Party و PartyId است؛ Persons مالک حقیقت انتساب تکنسین به RepairCase نیست.
3. IdentityAccess مالک Account، Credential، Session، Role، Permission و Grant است؛ این ماژول فقط می‌تواند نتیجه یک منبع scope معتبر را مصرف کند و نباید جدول، aggregate یا assignment تعمیرکار را نگهداری یا بازسازی کند.
4. عضویت Role=technician، داشتن Employment، مهارت، شناسه RepairCase، یا فرستادن TechnicianId/PartyId/AccountId از Client، اثبات assignment فعال نیست.
5. هیچ join مستقیم IdentityAccess به جدول خصوصی RepairOperations مجاز نیست. تبادل فقط از طریق قرارداد عمومی نسخه‌دار و Resolver سمت سرور انجام می‌شود.

## 3. وضعیت منبع authoritative فعلی

در SHA بررسی‌شده، فایل src/Modules/RepairOperations/Contracts/README.md صریحاً می‌گوید runtime repair source-event contract هنوز منتشر نشده است. پیشنهاد FE-02 فایل‌محور، همچنان proposal تحت owner review است و رویدادهای runtime یا RecognitionTime مالی را تصویب نمی‌کند.

تا زمان انتشار قرارداد منبع مورد تأیید مالک RepairOperations، aggregate/repository/query پایدار، و Resolver قابل‌مصرف، IdentityAccess هیچ AllowWithAuthoritativeContext برای RepairAssignment تولید نمی‌کند.

## 4. رفتار الزامی Fail-Closed

| وضعیت | نتیجه داخلی | رفتار مجوز |
|---|---|---|
| منبع/Resolver هنوز منتشر یا ثبت نشده | Unavailable | هرگز Allow نشود |
| adapter یا منبع مالک در دسترس نیست، timeout/exception رخ می‌دهد، داده ناقص یا نسخه قرارداد ناشناخته است | Unavailable | هرگز Allow نشود |
| منبع معتبر assignment فعال را برای همان principal و همان RepairCase اثبات می‌کند | در نسخه فعلی قابل‌دستیابی نیست | تا پذیرش قرارداد آینده، مسیر Allow فعال نیست |
| منبع معتبر assignment ندارد، لغو شده، منقضی یا با پرونده/تکنسین/کاربر جاری ناسازگار است | Denied | Allow نشود |
| فقط نقش Technician، شناسه Client، cache یا داده مبهم وجود دارد | Denied یا Unavailable طبق علت | Allow نشود |

**قاعده جاری:** نبود منبع authoritative = Unavailable و نتیجهٔ fail-closed؛ نبود/عدم‌انطباق assignment در منبع معتبر = Denied. هیچ fallback به Role، cache، آخرین assignment شناخته‌شده یا ورودی Client مجاز نیست.

## 5. رفتار فعلی API

در src/Host/Api/Program.cs مسیر جزئیات Persons پیش از بررسی مجوز عمومی، حساب دارای Role تکنسین را با HTTP 403 رد می‌کند؛ guard فعلی صریحاً می‌گوید مالکیت authoritative repair-assignment هنوز در دسترس نیست.

این 403 یک guard محدودکننده است؛ نه اثبات وجود Resolver، نه ارزیابی assignment، نه اجازهٔ عمومی مشاهده رکوردهای تعمیر و نه مجوز برای حذف guard. تا زمان تأیید قرارداد منبع، این رفتار باید باقی بماند.

برای هر endpoint دیگرِ repair-scoped که پیش از وجود source معتبر اضافه شود، رفتار باید Deny/Unavailable باشد. هیچ مسیر فهرست، جست‌وجو، جزئیات، شمارش، صفحه‌بندی، export، print یا aggregate نباید از قاعده بالا مستثنا شود.

## 6. شروط لازم پیش از هرگونه تغییر از Fail-Closed به Allow

تغییر این قرارداد فقط پس از تحویل و پذیرش همه موارد زیر ممکن است:

1. قرارداد عمومی نسخه‌دار RepairOperations با owner acceptance و schema دقیق؛ شامل AssignmentId، RepairCaseId، Account/Party reference، actor/subject، وضعیت، effective-from/to، revoke/transfer، idempotency و history.
2. منبع authoritative قابل‌اثبات و Resolver سمت سرور با خروجی typed شامل AllowWithAuthoritativeContext، Deny و Unavailable.
3. تعریف linearization و freshness برای assignment در همان transaction/connection یا guard معتبر تا Commit؛ شامل رقابت assignment/revocation با read/write.
4. شناسه‌های Client صرفاً selector باشند؛ منبع مالک، principal احرازشده از سمت سرور را با assignment واقعی تطبیق دهد.
5. تست‌های PostgreSQL/HTTP مثبت و منفی: cross-account، cross-Party، cross-RepairCase، assignment لغوشده/منقضی، replay، stale version، concurrent revoke/assign، resolver outage، timeout، cache poisoning و IDOR.
6. بررسی مستقل امنیتی و پذیرش مالک IdentityAccess برای نسخه جدید قرارداد مصرف.

## 7. عدم‌تغییر و عدم‌مجوز

این قرارداد:
- هیچ permission key، Role grant، scope، Resource Registry entry یا exception جدیدی ایجاد نمی‌کند؛
- technician را به‌عنوان proof یا grant تلقی نمی‌کند؛
- هیچ source event، endpoint، resolver، repository، table، DDL، migration، seed، DB grant یا Runtime ایجاد/فعال نمی‌کند؛
- RepairOperations owner proposal مربوط به FE-02 را تصویب نمی‌کند و RecognitionTime مالی را تعیین نمی‌کند؛
- جایگزین پذیرش فنی RepairOperations، Organization، Platform یا AuditSecurity نیست.

g1Authorized=false، runtimeAuthorization=false و همه runtimeEligible=false باقی می‌مانند.

**نتیجه:** مرز مصرف IdentityAccess برای RepairAssignment در وضعیت فعلی fail-closed و قابل‌ممیزی است؛ منبع authoritative و مسیر Allow تا تصمیم آیندهٔ RepairOperations و پذیرش IdentityAccess غیرفعال می‌مانند.

**END — MDG-IDENTITYACCESS-REPAIRASSIGNMENT-FAIL-CLOSED-CONTRACT-001 v0.1**
