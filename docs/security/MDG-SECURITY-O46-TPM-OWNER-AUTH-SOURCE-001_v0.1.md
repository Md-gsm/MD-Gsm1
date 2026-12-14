# O-46 — منبع مجاز TPM 2.0 Storage Owner Authorization

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-TPM-OWNER-AUTH-SOURCE-001 |
| نسخه / تاریخ | 0.1 / 2026-12-04 |
| وضعیت | IMPLEMENTED SOURCE — HARDWARE PROVISIONING NOT YET PROVEN |
| مخزن / PR | Md-gsm/MD-Gsm1 / PR #92 |

## 1. منبع مجاز

برای مرحلهٔ Provisioning محلی Windows، منبع مجاز تنها API رسمی Windows TPM Base Services است:

- ساخت Context فقط برای TPM 2.0 با `Tbsi_Context_Create`، نسخهٔ Context برابر TPM_VERSION_20 و بیت `includeTpm20=1`.
- دریافت فقط نوع `TBS_OWNERAUTH_TYPE_STORAGE_20` با مقدار 13 از `Tbsi_Get_OwnerAuth`.
- بستن Context با `Tbsip_Context_Close`.

این API مقدار را فقط در صورتی برمی‌گرداند که Windows آن را در مخزن محلی OS-managed در دسترس داشته باشد. مقدار 13 در مستند رسمی Windows برای TPM 2.0 به‌عنوان Storage Owner / Administrator شناخته می‌شود. نمونهٔ رسمی TSS.MSR از همین مقدار برای تنظیم `tpm.OwnerAuth` و اجرای `NvDefineSpace` استفاده می‌کند.

## 2. سیاست Fail-Closed

پیاده‌سازی O-46 عمداً از رفتار fallback نمونهٔ عمومی TSS.MSR پیروی نمی‌کند:

- در `TBS_E_OWNERAUTH_NOT_FOUND` عملیات متوقف می‌شود.
- در `TBS_E_BAD_PARAMETER`، خطای TBS، TPM ناموجود یا طول نامعتبر، عملیات متوقف می‌شود.
- مقدار خالی، مقدار فرضی، مقدار صفر، مقدار ذخیره‌شده در فایل/رجیستری به‌صورت مستقیم، و fallback به TPM 1.2 پذیرفته نیست.
- اگر Storage Owner authorization در سیاست Windows موجود نباشد یا TPM آن را برای فرمان دقیق Provisioning نپذیرد، عملیات متوقف می‌شود؛ تغییر Group Policy یا استخراج از منبع دیگر خودکار انجام نمی‌شود.

مستندات Windows بین Owner authorization کامل و delegation blobs تفاوت می‌گذارند و سطح نگهداری محلی را به Group Policy وابسته می‌دانند. بنابراین دریافت مقدار از TBS به‌تنهایی اثبات مجوز اجرای فرمان نیست؛ خود فرمان TPM و نتیجهٔ آن باید روی TPM واقعی بررسی شود.

## 3. جداسازی Provisioning از Runtime

- `O46WindowsTbsOwnerHierarchyAuthorizationSource` فقط برای Provisioning محلی است.
- این منبع در Composition یا DI مربوط به API Runtime ثبت نمی‌شود.
- مقدار برگشتی فقط برای همان فرمان Provisioning مصرف و بلافاصله Zero می‌شود.
- مقدار Owner/Storage authorization در Journal، فایل NV authorization، تنظیمات، لاگ، گزارش CI یا دیتابیس ذخیره نمی‌شود.
- Runtime همچنان از NV Index AuthValue محافظت‌شده با کلید TPM CNG استفاده می‌کند؛ سرویس برای Read/Increment روزمره Owner authorization دریافت نمی‌کند.

## 4. وضعیت اثبات

آزمون‌های واحد برای مسیر TBS، نبود Authorization، مقدار خالی، نبود TPM و خطای بستن Context اضافه شده‌اند. این آزمون‌ها اثبات سخت‌افزاری نیستند.

برای بستن Provisioning باید روی TPM واقعی Windows ثابت شود:
1. TBS مقدار Storage Owner را طبق سیاست سیستم برمی‌گرداند.
2. همان مقدار برای تعریف NV Counter با Attributes مصوب پذیرفته می‌شود.
3. Full Name و Attributes واقعی دقیقاً با Binding ثبت‌شده مطابقت دارند.
4. فایل NV Auth به‌صورت اتمیک و با DACL نهایی نوشته می‌شود.
5. Restart و قطع برق، مسیر بازیابی Provisioning را بدون حذف یا تعریف مجدد NV index حفظ می‌کند.

تا ثبت این شواهد، Provisioning واقعی و فعال‌سازی Pipe/Wizard تأییدشده محسوب نمی‌شوند.

## 5. منابع فنی

- Microsoft Learn — `Tbsi_Get_OwnerAuth`: API رسمی و کد `TBS_E_OWNERAUTH_NOT_FOUND`.
- Microsoft Learn — `TBS_CONTEXT_PARAMS2`: نسخهٔ TPM 2.0 و بیت `includeTpm20`.
- Microsoft Learn — TPM Group Policy settings: سطوح Full / Delegated / None و نگهداری OS-managed authorization.
- Microsoft TSS.MSR — NV (Windows) sample: استفاده از `TBS_OWNERAUTH_TYPE_STORAGE_20` برای `NvDefineSpace`; fallback آن به empty auth در O-46 ممنوع است.

**END**
