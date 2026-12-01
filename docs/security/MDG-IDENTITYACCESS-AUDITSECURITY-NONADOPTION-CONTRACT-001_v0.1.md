# MDG-IDENTITYACCESS-AUDITSECURITY-NONADOPTION-CONTRACT-001
## تفکیک Audit محلی IdentityAccess از Outbox و Ledger مرکزی AuditSecurity

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-AUDITSECURITY-NONADOPTION-CONTRACT-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مالک رخدادهای محلی | IdentityAccess |
| مالک Ledger مرکزی | AuditSecurity |
| مرجع منبع | MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001 v1.0 |
| وضعیت | IDENTITYACCESS LOCAL AUDIT ONLY — CENTRAL OUTBOX ADOPTION NOT IMPLEMENTED / NOT ACCEPTED |
| Runtime | CENTRAL AUDIT DELIVERY NOT_AUTHORIZED |

## 1. هدف و حکم

این قرارداد مرز دقیق شواهد Audit را برای IdentityAccess مشخص می‌کند. ثبت محلی رخداد در schema هویت، به‌تنهایی تحویل به Ledger مرکزی AuditSecurity یا دریافت ACK پایدار از آن را اثبات نمی‌کند.

**حکم جاری:** IdentityAccess از رخدادهای append-only محلی خود استفاده می‌کند؛ اما در وضعیت فعلی منبع Outbox سازگار با قرارداد AuditSecurity را برای delivery مرکزی Adopt نکرده است. بنابراین هیچ‌کدام از رخدادهای محلی نباید به‌عنوان canonical AuditSecurity event، durable ACK یا اثبات پوشش مرکزی معرفی شود.

این سند یک تصمیم عدم‌ادعا/عدم‌فعال‌سازی در مرز IdentityAccess است؛ پذیرش AuditSecurity، فعال‌سازی Worker/API یا ایجاد source Outbox را جعل نمی‌کند.

## 2. شواهد فعلی IdentityAccess

1. Application port فعلی IdentityAccess، IAuditWriter را برای افزودن رخدادهای محلی فراهم می‌کند.
2. Infrastructure adapter فعلی، رخدادهای محلی را در جدول identity.security_audit_events ذخیره می‌کند.
3. Migration 0003_identityaccess_core.sql جدول identity.security_audit_events را ایجاد می‌کند؛ trigger و ACL آن، UPDATE/DELETE/TRUNCATE را منع می‌کند.
4. این جدول متعلق به IdentityAccess است و audit evidence محلی append-only محسوب می‌شود؛ ولی ساختار آن جایگزین دو جدول source-local Outbox یعنی audit_outbox_events و audit_outbox_delivery در قرارداد AuditSecurity نیست.
5. در درخت فعلی، IdentityAccess-specific IAuditEventOutboxWriter، source delivery store registration، Outbox schema/migration و dispatcher adoption اثبات نشده‌اند.

## 3. مالکیت و تفکیک تراکنش

- IdentityAccess مالک local security audit events و persistence آن در schema هویت است.
- AuditSecurity مالک canonical cross-module ledger، stream order، hash chain، checkpoint و durable ingestion receipt است.
- هر source module مالک Outbox محلی خودش است؛ AuditSecurity نباید business table یا schema منبع را تصاحب کند.
- ثبت رخداد محلی در IdentityAccess، نه به معنی ارسال شبکه‌ای است و نه به معنی ACK مرکزی.
- هیچ درخواست HTTP به AuditSecurity API نباید درون transaction کسب‌وکار یا در حالی که domain locks نگه داشته شده‌اند انجام شود.
- در صورت Adoption آینده، business fact، immutable event intent و initial delivery metadata باید مطابق قرارداد عمومی در همان local transaction commit شوند؛ سپس worker بعد از commit delivery را انجام دهد و فقط پس از receipt منطبق و durable، delivery را ACK کند.

## 4. رفتار و محدودیت ادعا

| وضعیت | ادعای مجاز | ادعای ممنوع |
|---|---|---|
| ثبت در identity.security_audit_events موفق است | local IdentityAccess audit event appended | canonical ledger accepted / durable ACK |
| پاسخ API مرکزی وجود ندارد یا ingestion contract adopted نشده است | central delivery not implemented / not verified | event centrally delivered |
| fixture یا disposable proof از AuditSecurity وجود دارد | bounded behavior در همان fixture/SHA تست شده است | production source adoption یا worker deployment |
| Outbox source-local در schema منبع وجود ندارد یا migration مجاز/رزرو نشده است | adoption blocked at source-schema authorization | جعل source table یا استفاده از Migration 0011 |
| delivery receipt ناموجود، نامنطبق یا مبهم است | not acknowledged; fail closed/retry/quarantine طبق قرارداد آینده | ACK از روی HTTP 2xx یا log message |

هیچ status، گزارش، داشبورد یا Release note نباید identity.security_audit_events را به‌عنوان canonical AuditSecurity ledger معرفی کند.

## 5. پیش‌نیازهای Adoption آینده

تغییر وضعیت از LOCAL ONLY به SOURCE OUTBOX ADOPTED فقط پس از تکمیل موارد زیر مجاز است:

1. پذیرش رسمی قرارداد AuditSecurity v1.0 توسط مالکان AuditSecurity، IdentityAccess، Platform و Security برای adoption منبع IdentityAccess.
2. تعیین event-type allow-list و canonical payload برای رخدادهای IdentityAccess، با actor/subject و correlation/causation references؛ metadata غیرمصوب باید خالی بماند.
3. رزرو رسمی WG-0 برای Migration مخصوص Outbox منبع IdentityAccess و مجوز صریح authoring/apply SQL؛ Migration 0011 متعلق به Ledger مرکزی است و قابل استفاده برای Outbox منبع نیست.
4. schema owner، object ownership، immutability، ACL و worker least-privilege review.
5. source-local writer که connection/transaction فراخواننده را استفاده کند و آن را باز/commit/dispose نکند.
6. worker/API authenticated transport، durable ACK که EventId، stream، contract version و IntentDigest را دقیقاً تطبیق دهد؛ retry/quarantine/replay و crash/unknown-commit handling.
7. retention/Legal Hold hand-off برای local Outbox و canonical ledger، با classification/trigger معتبر و بدون retention period حدسی.
8. PostgreSQL Linux/Windows proof، backup/restore، source+intent atomicity، replay، stale lease، worker permissions، failure injection و exact-head CI.
9. پذیرش مستقل و مجوز جداگانه برای production provisioning/credentials/worker/API و G1/Go-Live.

## 6. عدم‌تغییر و عدم‌مجوز

این قرارداد:
- رخدادهای محلی IdentityAccess را حذف، تغییر یا از اعتبار نمی‌اندازد؛
- Outbox schema، adapter، dispatcher، endpoint، worker، credential، login، grant، migration یا production service ایجاد/فعال نمی‌کند؛
- قرارداد مرکزی AuditSecurity v1.0 را به‌جای آن مالک نمی‌شود؛
- ایجاد Outbox در Migration 0011 یا slot رزرو‌نشده را مجاز نمی‌کند؛
- IdentityAccess G1، AuditSecurity production acceptance، G1 عمومی، Runtime یا Go-Live را صادر نمی‌کند.

g1Authorized=false، runtimeAuthorization=false و همه runtimeEligibleها false باقی می‌مانند.

**نتیجه:** IdentityAccess local audit append-only evidence را حفظ می‌کند؛ central AuditSecurity adoption/ACK هنوز انجام نشده و تا پذیرش قرارداد، رزرو/مجوز SQL و اثبات delivery فعال نمی‌شود.

**END — MDG-IDENTITYACCESS-AUDITSECURITY-NONADOPTION-CONTRACT-001 v0.1**
