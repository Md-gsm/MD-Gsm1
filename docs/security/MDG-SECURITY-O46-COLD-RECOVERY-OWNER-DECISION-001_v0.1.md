# O-46 — تصمیم مالک برای بازیابی سرد PREPARED_FOR_CLAIM

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-COLD-RECOVERY-OWNER-DECISION-001 |
| نسخه / تاریخ | 0.1 / 2026-12-04 |
| وضعیت | **OWNER-APPROVED — IMPLEMENTATION AND VERIFICATION IN PROGRESS** |
| مخزن / PR | Md-gsm/MD-Gsm1 / PR #92 |
| مبنای تأیید | اجازه صریح مالک در 2026-12-04 |

## 1. تصمیم مالک

مالک، پیاده‌سازی بازیابی سرد عملیات O-46 پس از بسته‌شدن یا ازبین‌رفتن Wizard در وضعیت `PREPARED_FOR_CLAIM` را با استفاده از همان Routine موجود زیر تأیید می‌کند:

`identity_bootstrap.claim_initial_product_owner_v1(...)`

این تصمیم، مسیر قبلی JRN-REC-01 مبتنی بر View و هویت Reader مستقل را فقط برای بازیابی سرد همین عملیات supersede می‌کند. این تصمیم مجوز ساخت View، نقش سوم، هویت جدید، Grant جدید، تابع سوم، جدول، ستون، Migration یا دسترسی مستقیم Executor به داده‌ها نیست.

## 2. قرارداد بازیابی سرد

Routine موجود Claim باید تحت همان قفل تراکنشی اختصاصی InstallationId و در همان تراکنش:

1. شناسه‌های InstallationId، SetupOperationId، ChallengeId، AccountId و SID اپراتور را با Journal احراز‌شده تطبیق دهد.
2. Receipt موجود را با نسخه و Fingerprint کامل Claim تطبیق دهد.
3. Binding مالک را با همان InstallationId، AccountId و SetupOperationId تطبیق دهد.
4. فقط در صورت تطبیق کامل Receipt، Challenge مصرف‌شده و Binding، نتیجه `COMMITTED_MATCH` برگرداند.
5. اگر Receipt و Binding وجود ندارند و Challenge دقیق، مصرف‌نشده و قابل‌ابطال است، Challenge قبلی را در همان تراکنش باطل و نتیجهٔ صریح `NOT_COMMITTED_REVOKED` برگرداند.
6. هر وضعیت جزئی، متعارض، تکراری یا غیرقابل‌اثبات را با خطا متوقف کند؛ از جمله Receipt بدون Binding، Binding بدون Receipt، Challenge مصرف‌شده بدون Receipt، شناسهٔ ناسازگار یا Fingerprint متفاوت.

پس از `NOT_COMMITTED_REVOKED`، همان SetupOperationId و AccountId و PasswordHash/Fingerprint تغییرناپذیر حفظ می‌شوند. سرویس فقط یک Challenge تازه با شناسه‌های درخواست/Challenge تازه صادر می‌کند. Challenge خام قبلی هرگز بازیابی یا بازسازی نمی‌شود.

## 3. مرزهای ثابت

- همان دو نقش موجود باقی می‌مانند: `mdgsm_identity_bootstrap_fn_owner` و `mdgsm_bootstrap_executor`.
- همان دو Routine موجود باقی می‌مانند: Issue و Claim.
- هیچ SELECT مستقیمی برای Executor ایجاد نمی‌شود.
- هیچ دسترسی جدیدی به API runtime داده نمی‌شود.
- هیچ Owner، Account، SetupOperationId یا InstallationId دومی ایجاد نمی‌شود.
- SID، LUID و TerminalServicesSessionId باید با Binding اصلی یکسان باشند.
- در هر ابهام یا اختلاف، مسیر fail-closed است.
- این تصمیم به‌تنهایی فعال‌سازی Pipe/Wizard، G1، Runtime، Executor LOGIN یا ادغام PR را مجاز نمی‌کند.

## 4. آزمون‌های الزامی

- Claim commit شده + بسته‌شدن Wizard + بازیابی سرد → فقط `COMMITTED_MATCH`.
- Claim commit نشده + Challenge باز → ابطال اتمیک Challenge قدیمی و `NOT_COMMITTED_REVOKED`.
- رقابت هم‌زمان Claim و Recovery → دقیقاً یک نتیجهٔ نهایی معتبر، بدون مالک دوم.
- Receipt بدون Binding و Binding بدون Receipt → توقف.
- Fingerprint، AccountId، SetupOperationId، InstallationId، ChallengeId یا SID متفاوت → توقف.
- Retry پس از قطع اتصال و نتیجهٔ COMMIT نامعلوم → همان نتیجهٔ قبلی، بدون ایجاد Account/Binding جدید.
- PostgreSQL 18 واقعی در Linux و Windows و آزمون‌های concurrency.
- آزمون سرتاسری Wizard تا Binding.

## 5. وضعیت سخت‌افزار و فعال‌سازی

این تصمیم هیچ ادعایی دربارهٔ Provisioning واقعی TPM، ایجاد کلید CNG، DACL واقعی کلیدها، تعریف NV Counter، Owner Authorization، آزمون قطع برق یا End-to-End روی TPM واقعی ندارد. این شواهد باید جداگانه روی سخت‌افزار واقعی ثبت شوند. تا آن زمان `EnablePipe=false` و `ShowWizard=false` باقی می‌مانند.

**امضای تصمیم:** Product Owner — مجوز صریح مکالمهٔ 2026-12-04

**END**
