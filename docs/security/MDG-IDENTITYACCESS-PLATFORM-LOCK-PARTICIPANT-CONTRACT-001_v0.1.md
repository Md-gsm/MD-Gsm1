# MDG-IDENTITYACCESS-PLATFORM-LOCK-PARTICIPANT-CONTRACT-001
## تعریف بستهٔ قفل مجوزدهی IdentityAccess به‌عنوان participant تراکنش Platform

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-PLATFORM-LOCK-PARTICIPANT-CONTRACT-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مالک participant | IdentityAccess |
| Public Contracts API | 1.2 |
| مرجع Platform proposal | MDG-PLATFORM-LOCK-ORDER-REGISTRY-001 v0.7 |
| وضعیت | IDENTITYACCESS LOCAL PARTICIPANT BOUNDARY — GLOBAL PLATFORM ORDER NOT ACCEPTED |
| Runtime | CROSS-MODULE PRODUCTION WRITES NOT_AUTHORIZED |

## 1. هدف و محدوده

این قرارداد تنها footprint و رفتار محلی participant مجوزدهی IdentityAccess را برای استفاده در طراحی تراکنش‌های چندماژولی مشخص می‌کند. این سند هیچ total order یا rank سراسری تصویب نمی‌کند و هیچ Organization/Inventory/Finance/AuditSecurity write consumer یا production UnitOfWork را مجاز نمی‌کند.

IdentityAccess فقط از Public Contracts assembly و API نسخه‌دار خود استفاده می‌دهد. مصرف‌کننده نباید به جدول‌های خصوصی IdentityAccess query بزند یا entityهای Domain/Infrastructure این ماژول را مستقیماً reference کند.

## 2. مجموعه ردیف‌های مؤثر بر Allow

در مسیر transaction-scoped authorization، IdentityAccess با همان DbConnection و DbTransaction فراخواننده، این facts را در یک decision query ارزیابی و قفل می‌کند:

| داده | جدول مفهومی | شرط مؤثر بر Allow |
|---|---|---|
| Account | identity.accounts | AccountId از principal معتبر سمت سرور؛ فعال؛ credential_version جاری |
| Session | identity.sessions | همان AccountId و SessionId؛ revoke نشده؛ lease معتبر طبق DB clock؛ credential_version_at_issue منطبق |
| AccountRole membership | identity.account_roles | membership فعال برای همان Account |
| Role | identity.roles | Role فعال و متصل به همان Account |
| RolePermission grant | identity.role_permissions | grant موجود برای Role/Permission مؤثر |
| Permission | identity.permissions | کلید دقیق، شناخته‌شده و فعال در PermissionCatalog |

SQL participant فعلی روی این مجموعه از ردیف‌ها با FOR SHARE قفل می‌گیرد و result set را به‌طور کامل drain می‌کند. نتیجهٔ Allow فقط پس از مصرف همه ردیف‌های مؤثر بر union چندنقشی صادر می‌شود؛ خواندن اولین ردیف یا متوقف‌شدن زودهنگام می‌تواند membership/grantهای دیگر را بدون قفل باقی بگذارد و مجاز نیست.

ترتیب خروجی فعلی برای union چندنقشی با RoleId و PermissionId مرتب می‌شود. این ترتیب خروجی **تعریف lock rank بین ماژول‌ها یا ادعای ترتیب فیزیکی قفل جدول‌ها نیست**؛ footprint فقط یک participant واحد محسوب می‌شود.

## 3. قرارداد transaction-scoped guard

1. فراخواننده یک DbConnection باز و transaction فعال متعلق به همان connection می‌دهد.
2. IdentityAccess principal را از validated server request context می‌گیرد؛ caller نمی‌تواند AccountId، SessionId، Role، Owner flag یا token را به‌عنوان منبع هویت تحمیل کند.
3. transaction/connection mismatch، context فاقد اعتبار یا dependency failure هرگز Allow تولید نمی‌کند.
4. Unknown PermissionKey فوراً Denied است؛ session/account/credential/grant نامعتبر Denied است؛ unavailable/failed dependency typed Unavailable می‌دهد.
5. قفل‌های Account/Session/AccountRole/Role/RolePermission/Permission مؤثر بر Allow تا commit یا rollback همان transaction caller حفظ می‌شوند.
6. همهٔ عملیات protected باید از همان connection و transaction استفاده کنند؛ guard point-in-time بدون transaction guard برای mutation کافی نیست.
7. IdentityAccess در این boundary transaction caller را open/commit/dispose نمی‌کند و نباید network call یا delivery بیرونی را زیر قفل‌های این participant انجام دهد.

## 4. شواهد و حدود اثبات

تست PostgreSQL موجود، adapter واقعی IdentityAccess را روی schema واقعی identity.* فراخوانی می‌کند و mutationهای رقیب روی Session revoke، Account disable/credential change، AccountRole membership، Role و RolePermission را تا پایان transaction نگه‌داشته‌شده مسدود می‌بیند. proof چندنقشی result set کامل را drain می‌کند. این نتیجه فقط رفتار participant محلی IdentityAccess را اثبات می‌کند.

این proof:
- total order سراسری بین participantها را اثبات نمی‌کند؛
- placement رتبه 10 در Platform proposal v0.7 را normative نمی‌کند؛
- integration واقعی Organization UnitOfWork یا source Outbox را ایجاد نمی‌کند؛
- رقابت تمام participantهای واقعی Inventory، Finance/Accounting، Approval، History و AuditSecurity را در یک مسیر production ثابت نمی‌کند.

## 5. مرز پذیرش Platform

Platform proposal v0.7، IdentityAccess را در یک ترتیب candidate با rank 10 پس از receipt/idempotency و پیش از approval/aggregate نشان می‌دهد. این فقط proposal است. IdentityAccess در این سند فقط footprint محلی بند 2 و semantics بند 3 را مشخص می‌کند؛ پذیرش یا رد rank نسبی باید توسط Platform و مالکان تمام participantهای متأثر صادر شود.

برای normativity سراسری، Platform و هر data owner باید موارد زیر را تعیین و بپذیرند:
- total resource taxonomy/rank، tie-breaker و هر edge بین دو participant؛
- isolation/linearization و حداکثر مدت transaction محافظت‌شده؛
- commit reserve و lease-expiry margin؛
- timeout، deadlock classification، cancellation، bounded retry، rollback؛
- crash/unknown-commit، idempotent replay و outbox reconciliation؛
- دو یا چند writer واقعی PostgreSQL با barrier قطعی، SQLSTATE و اثبات حالت پایانی.

تا ثبت این پذیرش‌ها، تمام cross-module production mutations که نیازمند ترکیب participantهای فوق‌اند ممنوع می‌مانند.

## 6. عدم‌تغییر و عدم‌مجوز

این قرارداد:
- Public Contracts API 1.2، PermissionCatalog v2.0 یا Session policy را تغییر نمی‌دهد؛
- global lock order را تعیین یا تصویب نمی‌کند؛
- PermissionKey/Role grant/Scope/Resource Registry جدید نمی‌سازد؛
- DDL، Migration، Seed، DB Grant، schema، worker یا production service ایجاد/فعال نمی‌کند؛
- Organization/Inventory/Finance/AuditSecurity acceptance، G1 یا Runtime را صادر نمی‌کند.

g1Authorized=false، runtimeAuthorization=false و همه runtimeEligibleها false باقی می‌مانند.

**نتیجه:** بستهٔ قفل محلی IdentityAccess و semantic guard تا transaction end مشخص است؛ placement سراسری و production cross-module mutation همچنان منوط به پذیرش Platform و تمام data ownerهای متأثر است.

**END — MDG-IDENTITYACCESS-PLATFORM-LOCK-PARTICIPANT-CONTRACT-001 v0.1**
