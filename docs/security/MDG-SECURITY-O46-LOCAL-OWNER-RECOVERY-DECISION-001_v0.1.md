# O-46 — تصمیم مالک برای اقدام محلی صریح در بازیابی سرد

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-LOCAL-OWNER-RECOVERY-DECISION-001 |
| نسخه / تاریخ | 0.1 / 2026-12-11 |
| وضعیت | **OWNER-APPROVED — SOURCE IMPLEMENTATION AUTHORIZED; REVIEW OPEN** |
| دامنه | فقط بازیابی سرد عملیات موجود در وضعیت `PREPARED_FOR_CLAIM` |
| مبنا | تأیید صریح مالک در مکالمهٔ 2026-12-11 |

## 1. تصمیم

بازیابی سرد ثبت مالک اولیه فقط پس از اقدام صریح و محلی مالک از داخل Desktop Wizard انجام می‌شود. اجرای خودکار در شروع سرویس، بازشدن ویزارد، اتصال Pipe یا درخواست عادی `issue` مجاز نیست.

## 2. اقدام محلی

1. مالک همان سرور را با همان نشست ورود Windows که عملیات اولیه را آغاز کرده است باز می‌کند.
2. ویزارد فقط وضعیت غیرحساس «بازیابی ثبت مالک نیازمند اقدام است» را نمایش می‌دهد؛ نمایش وضعیت هیچ تغییری در Journal، NV Counter، PostgreSQL یا Setup Receipt ایجاد نمی‌کند.
3. مالک گزینهٔ «تکمیل بازیابی ثبت مالک» را صریحاً انتخاب می‌کند.
4. سرویس SID، AuthenticationId/LUID، TerminalServicesSessionId و ServiceInstanceId جاری را خودش از توکن Pipe استخراج و با شواهد عملیات قبلی تطبیق می‌دهد.
5. فقط عملیات دقیق موجود با همان InstallationId، SetupOperationId، AccountId، ChallengeId، مشخصات مالک و Fingerprint قابل ادامه است.

## 3. نتیجه‌های مجاز
- `COMMITTED_MATCH`: فقط پس از اقدام مالک، رسید و Binding دقیق موجود تطبیق داده می‌شوند؛ سپس همان رکورد Journal نهایی و Setup OwnerBound Receipt به‌شکل idempotent ثبت می‌شوند. Claim یا Owner جدید ساخته نمی‌شود.
- `NOT_COMMITTED_REVOKED`: مطابق قرارداد مصوب قبلی و با حفظ همان عملیات، چالش قبلی اتمیک باطل و چالش جدید با شناسه‌های تازه صادر می‌شود.
- `UNKNOWN`، `CONFLICT`، Journal مفقود/بازگشت‌داده‌شده، اختلاف NV Counter، اختلاف نشست Windows یا هر شاهد ناقص: توقف کامل و fail-closed. تأیید مالک این وضعیت‌ها را قابل‌چشم‌پوشی نمی‌کند.

## 4. محدودیت‌ها
- هیچ نقش، LOGIN، عضویت، Grant، View، جدول، ستون، Sequence، Routine سوم، Migration یا دسترسی جدید PostgreSQL با این تصمیم مجاز نمی‌شود.
- مسیر فعلی Claim با Challenge خالی، read-only نیست؛ نتیجهٔ `NOT_COMMITTED_REVOKED` تغییر وضعیت می‌دهد. تا اثبات مسیر Reader مجاز از روی Catalog واقعی، این محدودیت باید آشکار و رعایت شود.
- ترجیح معماری همچنان View خواندنی جداگانه است، اما تا اثبات هویت/ACL مجاز هیچ View یا نقش جدیدی ساخته نمی‌شود.
- این تصمیم به معنی تأیید پیاده‌سازی، CI، بازبینی مستقل، ادغام PR یا مجوز Production/Go-Live نیست.

## 5. کارهای اجرایی الزامی
- افزودن عملیات مستقل Pipe برای Recovery صریح و جلوگیری از شروع Recovery از مسیر عادی Issue.
- بی‌اثر بودن startup classifier بر Journal/NV/DB/Setup Receipt.
- نمایش وضعیت بازیابی و دکمهٔ صریح در همان Wizard.
- ثبت idempotent Journal و OwnerBound Receipt فقط بعد از نتیجهٔ دقیق و مجاز.
- آزمون‌های قطع فرایند در پنجره‌های COMMIT/Journal، نوشتن ناقص، دو درخواست هم‌زمان، حذف/rollback ژورنال و Counter، نشست متفاوت، UNKNOWN و CONFLICT.
- آزمون PostgreSQL 18 روی Linux و Windows با Routineهای واقعی و شواهد Catalog مجاز.

**امضای تصمیم:** Product Owner — تأیید صریح 2026-12-11

**END**