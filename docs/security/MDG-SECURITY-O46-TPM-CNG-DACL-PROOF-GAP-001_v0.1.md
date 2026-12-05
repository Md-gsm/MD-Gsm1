# O-46 — شکاف اثبات DACL در Microsoft Platform Crypto Provider

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-TPM-CNG-DACL-PROOF-GAP-001 |
| نسخه / تاریخ | 0.1 / 2026-12-04 |
| وضعیت | BLOCKER — NO PROVISIONING / NO DACL RELAXATION |
| مخزن / PR | Md-gsm/MD-Gsm1 / PR #92 |

## 1. یافته

O-46 برای دو کلید TPM-backed CNG به DACL دقیق محدود به SYSTEM و Service SID نیاز دارد. کد فعلی علاوه بر بررسی ACEها، وجود `SE_DACL_PROTECTED` را نیز الزام می‌کند.

مستند رسمی CNG، `NCRYPT_SECURITY_DESCR_PROPERTY` را برای دریافت/تنظیم Security Descriptor معرفی می‌کند و توضیح می‌دهد که پرچم‌های `SECURITY_INFORMATION` بخش‌های قابل دریافت/تنظیم را مشخص می‌کنند. با این حال، مستند عمومی PCP رفتار تضمین‌شده‌ای برای readback و اثبات `SE_DACL_PROTECTED` مشخص نمی‌کند.

در بررسی فنی Microsoft Q&A مورخ 2026-10-19، پاسخ‌دهندهٔ Microsoft External Staff اعلام کرده است که:
- مستند عمومی، الزام readback شدن `SE_DACL_PROTECTED` برای Microsoft Platform Crypto Provider را تعریف نمی‌کند.
- `PROTECTED_DACL_SECURITY_INFORMATION` به‌عنوان flag مربوط به set معرفی شده و query آن مستند نشده است.
- Property یا روش مستند دیگری برای اثبات معادل protection/inheritance معرفی نشده است.
- تفسیر بیت `0x80000000` برای این property در PCP مستند نشده و با `NCRYPT_PERSIST_FLAG` هم‌پوشانی دارد.

## 2. تصمیم اجرایی فعلی

تا رفع این شکاف:

- `ValidateServiceOnlyKeyDacl` تضعیف یا حذف نمی‌شود.
- نبود `SE_DACL_PROTECTED` به‌عنوان موفقیت تفسیر نمی‌شود.
- `CngPropertyOptions.Persist` به‌عنوان اثبات Protected DACL فرض نمی‌شود.
- هیچ‌یک از دو کلید در PCP ایجاد، جایگزین یا Rotate نمی‌شوند.
- از دستکاری مستقیم فایل‌ها/رجیستری داخلی Key Storage Provider برای اعمال ACL استفاده نمی‌شود.
- `EnablePipe=false` و `ShowWizard=false` باقی می‌مانند.

## 3. مسیر رفع

برای بستن این مانع باید یکی از این دو راه با شواهد Windows واقعی اثبات شود:

1. روش مستند و قابل‌خواندن برای تنظیم و اثبات DACL دقیق در Microsoft Platform Crypto Provider، شامل ACEها، inheritance و Service SID؛ یا
2. Provider/معماری جایگزین TPM-backed که DACL آن با API مستند و قابل‌آزمون قابل‌اثبات باشد و به تأیید معماری مالک برسد.

صرف موفقیت `NCryptSetProperty` یا `CngKey.Create` کافی نیست. آزمون باید روی Windows واقعی با PCP و TPM واقعی، readback از کلید persisted، بررسی SID/ACE، Restart سرویس و دسترسی واقعی Service SID انجام شود.

## 4. اثر بر سه مرحله

- PREPARED Cold Recovery: مستقل از این شکاف است و آزمون‌های PostgreSQL/Journal آن اجرا شده‌اند.
- TPM/CNG: Provisioning دو کلید و اثبات DACL همچنان باز است.
- Installer/Wizard: تا اثبات DACL و Provisioning واقعی، Pipe/Wizard فعال نمی‌شوند.

**END**


## 5. مرجع‌های فنی و محدودهٔ استنتاج

- Microsoft Learn — [Key Storage Property Identifiers](https://learn.microsoft.com/en-us/windows/win32/seccng/key-storage-property-identifiers): `NCRYPT_SECURITY_DESCR_PROPERTY` را برای کلیدهای persistent تعریف می‌کند و پشتیبانی Provider را با `NCRYPT_SECURITY_DESCR_SUPPORT_PROPERTY` جداگانه گزارش می‌دهد.
- Microsoft Learn — [NCryptGetProperty](https://learn.microsoft.com/en-us/windows/win32/api/ncrypt/nf-ncrypt-ncryptgetproperty): برای خواندن Security Descriptor فقط selectorهای OWNER، GROUP، DACL و SACL را فهرست می‌کند؛ selector مستقلی برای query کردن Protected DACL ارائه نشده است.
- Microsoft Learn — [NCryptSetProperty](https://learn.microsoft.com/en-us/windows/win32/api/ncrypt/nf-ncrypt-ncryptsetproperty): selectorهای مجاز مستندشده برای Security Descriptor را فهرست می‌کند؛ تضمین provider-specific دربارهٔ حفظ و readback شدن protected-DACL برای PCP نمی‌دهد.
- Microsoft Q&A — پاسخ Microsoft External Staff مورخ 2026-10-19: رفتار مشاهده‌شده و نبود قرارداد مستند PCP برای readback شدن `SE_DACL_PROTECTED` را توضیح می‌دهد. این پاسخ منبع راهنمایی فنی است، نه جایگزین قرارداد رسمی API.

**مرز نتیجه:** نبود selector مستند برای query کردن Protected DACL به‌تنهایی ثابت نمی‌کند که PCP در هیچ پیکربندی‌ای DACL را محافظت نمی‌کند؛ اما یعنی کد فعلی نمی‌تواند این شرط امنیتی را با قرارداد مستند NCrypt اثبات کند. بنابراین رفتار fail-closed حفظ می‌شود و هیچ ادعای موفقیت یا فعال‌سازی از روی صرف `NCryptSetProperty` پذیرفته نیست.

**وضعیت پوشش CI در Head فعلی:** Workflow بازیابی Windows، آزمون‌های Durable Journal، TBS/TPM metadata، Named Pipe و session binding را اجرا می‌کند؛ اما در فهرست آزمون‌های آن، آزمونی برای بازکردن کلید واقعی PCP از طریق `O46WindowsCngJournalProtector` و اثبات DACL آن وجود ندارد. بنابراین سبز شدن این Workflow، اثبات TPM/CNG یا Protected DACL محسوب نمی‌شود.

**آزمون لازم برای هر Provider candidate:** ساخت کلید persisted واقعی، تنظیم ACL فقط با API مستند Provider، بستن و بازگشایی handle، خواندن Owner و DACL، بررسی ACEهای دقیق SYSTEM و Service SID، اثبات عدم inheritance با روش قابل‌اتکا، سپس Restart سرویس و امضای واقعی تحت Service SID. هر نتیجهٔ نامعلوم یا غیرقابل‌اثبات باید شکست محسوب شود.