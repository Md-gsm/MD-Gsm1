<!-- Archive metadata: copied verbatim before superseding v0.1. Reason: Windows hosted CI proved NCryptProtectSecret with SDDL failed with NTE_ENCRYPTION_FAILURE; DPAPI-NG SDDL is unsuitable for the standalone local-service deployment model. -->

# O-46 — معماری جایگزین TPM Persistent Objects + DPAPI-NG

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-TPM-PERSISTENT-OBJECT-DPAPING-PROPOSAL-001 |
| نسخه / تاریخ | 0.1 / 2026-12-04 |
| وضعیت | TECHNICAL PROPOSAL — IMPLEMENTATION GATED |
| مخزن / PR | Md-gsm/MD-Gsm1 / PR #92 |
| مجوز بررسی | تأیید مالک در 2026-12-04 |

## 1. هدف و محدوده

این طرح، جایگزین Microsoft Platform Crypto Provider برای دو کلید محافظ Journal است؛ زیرا قرارداد قابل‌اثباتی برای بازخوانی `SE_DACL_PROTECTED` از آن Provider در دسترس نیست.

مرز امنیتی Windows از مرز سخت‌افزاری TPM جدا می‌شود:

- TPM 2.0 کلیدهای خصوصی Signing و Wrapping را به‌صورت Persistent Object نگه می‌دارد.
- خود TPM برای استفاده از هر Object، `authValue` مستقل و تصادفی می‌خواهد.
- مقدارهای Authorization در یک فایل Provisioning محافظت‌شده با DPAPI-NG نگهداری می‌شوند؛ SDDL آن فقط SYSTEM و Service SID محصول را مجاز می‌کند.
- DACL فایل و پوشه نیز با APIهای NTFS تنظیم، بازخوانی و به‌صورت صریح بررسی می‌شوند؛ این بررسی به CNG Key Storage Provider وابسته نیست.
- API تنها مصرف‌کنندهٔ Runtime است. Desktop/Wizard مستقیماً به TPM Authorization یا فایل محرمانه دسترسی نمی‌گیرد.

این طرح فعلاً جایگزین اجرایی تأییدشده نیست؛ شروط بخش 8 باید پیش از Composition و Runtime activation اثبات شوند.

## 2. اجزای رمزنگاری

دو TPM Persistent Object مستقل:

1. **Journal Signing:** ECDSA P-256، SHA-256، فقط Sign؛ بدون Decrypt.
2. **Journal Wrapping:** RSA 2048 یا بالاتر، فقط Decrypt برای RSA-OAEP-SHA256؛ بدون Sign.

هر دو Object باید دست‌کم ویژگی‌های ثابت موردنیاز شامل `fixedTPM`، `fixedParent`، `sensitiveDataOrigin`، `userWithAuth` و `noDA` را داشته باشند؛ هر Public Area نهایی با قرارداد دقیق خود تطبیق داده می‌شود. کلید خصوصی هرگز Export نمی‌شود.

برای هر Object یک `authValue` تصادفی مستقل با entropy کافی ساخته می‌شود. مقدار Auth نه خالی فرض می‌شود و نه در تنظیمات، Journal، PostgreSQL، log یا فایل plaintext ذخیره خواهد شد.

## 3. Persistent Handle و Binding

Provisioner فقط Handleهای تخصیص‌یافته و خالی را انتخاب می‌کند. قبل از استفاده:

- فهرست Handleهای Persistent با `TPM2_GetCapability(TPM_CAP_HANDLES)` خوانده می‌شود.
- هیچ Handle موجودی overwrite یا Evict نمی‌شود.
- پس از ساخت، با `TPM2_ReadPublic`، الگوریتم، Attributes، پارامترها و Full TPM Name خوانده می‌شوند.
- Full Name و Public Area در Binding تغییرناپذیر Installation ثبت می‌شوند.
- در هر شروع سرویس و پیش از هر استفاده، Name و قرارداد کلید دوباره تطبیق داده می‌شوند.
- Handle موجود با Name متفاوت، Object مفقود، TPM تعویض‌شده یا Attributes متفاوت، خطای terminal و fail-closed است.

هیچ پاک‌سازی خودکار Handle، Clear TPM، Evict ناشناس یا تعریف مجدد NV Index مجاز نیست.

## 4. محافظت از Authorization با DPAPI-NG و NTFS

برای فایل metadata محرمانه از Windows CNG DPAPI با Protection Descriptor از نوع `SDDL=` استفاده می‌شود. descriptor پیشنهادی از نظر معنایی باید فقط SYSTEM و SID دقیق سرویس API را مجاز کند. نمونهٔ نهایی descriptor باید با SID واقعی سرویس و آزمون روی Windows تأیید شود؛ صرف Parse موفق SDDL اثبات کنترل دسترسی نیست.

هم‌زمان، DACL پوشه و فایل:

- Protected DACL واقعی داشته باشد.
- فقط SYSTEM و Service SID دقیق را در ACEهای صریح داشته باشد.
- Service SID برای Runtime فقط Read لازم را بگیرد؛ نوشتن و Provisioning فقط در مسیر Installer/Provisioner با SYSTEM انجام شود.
- ACE ناشناس، inherited ACE، Allow اضافی، Deny متناقض یا Reparse Point باعث توقف شود.
- ACL پس از نوشتن اتمیک و پس از Reopen دوباره خوانده و بررسی شود.

از `CryptProtectData(CRYPTPROTECT_LOCAL_MACHINE)` به‌عنوان جایگزین استفاده نمی‌شود؛ Microsoft تصریح می‌کند هر کاربر همان رایانه می‌تواند دادهٔ LocalMachine را Decrypt کند.

فایل metadata شامل InstallationId، Handleها، Full Nameها، Public Area digest، NV index binding و Authorizationهای رمز‌شده است. plaintext Authorization فقط در حافظهٔ Provisioner/سرویس و به‌مدت کوتاه وجود دارد و پس از مصرف Zero می‌شود.

## 5. عملیات TPM

Provisioning به ترتیب زیر انجام می‌شود:

1. بررسی TPM 2.0، دسترس‌پذیری TBS، توانایی الگوریتم‌ها و وضعیت Handleهای مقصد.
2. دریافت Storage Owner Authorization فقط از Windows TBS و فقط در صورت موفقیت واقعی API.
3. ثبت Intent رمز‌شده و اتمیک، شامل Handleهای انتخاب‌شده و Authorizationهای تازه، پیش از هر تغییر TPM.
4. ساخت Object و Persistent کردن آن با `TPM2_EvictControl` زیر مجوز سلسله‌مراتب Storage Owner.
5. خواندن Public Area و Full Name و تطبیق کامل.
6. Commit اتمیک metadata رمز‌شده و DACL نهایی؛ سپس حذف امن Intent.
7. در Restart یا پاسخ مبهم، ابتدا با Handle و Full Name موجود reconciliation انجام می‌شود؛ هیچ Create/Evict تکراری بدون اثبات وضعیت انجام نمی‌شود.

NV Counter فعلی فقط در صورت تطبیق Full Name، Attributes و Installation Binding استفاده می‌شود. تعریف NV جدید، در صورت نیاز، همان شروط Owner Authorization و reconciliation را دارد.

## 6. مسیر Runtime

- سرویس با Service SID واقعی فایل Authorization را باز و DPAPI-NG Unprotect می‌کند.
- TPM از طریق TBS/TSS.MSR باز می‌شود.
- قبل از استفاده، TPM Name و Public Area هر دو کلید و NV Index تطبیق داده می‌شوند.
- Journal با TPM Sign و RSA-OAEP Decrypt محافظت/بازیابی می‌شود.
- TPM commandها فقط یک‌بار ارسال می‌شوند؛ نتیجهٔ مبهم با خواندن وضعیت و Name/Counter reconcile می‌شود، نه با retry کور.
- Authorizationها و bufferهای حساس بلافاصله Zero می‌شوند.
- هیچ Owner-Hierarchy Authorization برای استفادهٔ روزمره نگهداری یا دریافت نمی‌شود.

## 7. Crash consistency و Recovery

Provisioning از یک State Machine جدا و monotonic استفاده می‌کند:

- `PREPARED_INTENT`: Intent رمز‌شده و DACL آن پایدار شده است.
- `OBJECTS_CREATED`: Handleها و Names با TPM تطبیق داده شده‌اند.
- `METADATA_COMMITTED`: metadata رمز‌شده و DACL نهایی Reopen و تأیید شده‌اند.
- `COMPLETE`: Intent حذف یا به‌صورت غیرقابل‌مصرف retire شده است.

پس از قطع برق یا Restart، هر Handle فقط با Name مورد انتظار پذیرفته می‌شود. اگر Handle وجود ندارد، Intent معتبر باید وجود داشته باشد تا ادامه مجاز شود. Handle با Name متعارض، metadata مفقود، DACL نامعتبر یا Authorization غیرقابل‌بازشدن باعث توقف کامل می‌شود.

این State Machine بخشی از Claim/Issue PostgreSQL نیست و Routine یا نقش دیتابیس جدید نمی‌سازد.

## 8. گیت‌های اجباری پیش از پذیرش

### G1 — Storage Owner Authorization

`TPM2_CreatePrimary` زیر Storage Owner و `TPM2_EvictControl` برای persistent کردن Object به مجوز همان Hierarchy نیاز دارند. Provisioner فقط در صورت موفقیت واقعی `Tbsi_Get_OwnerAuth(TBS_OWNERAUTH_TYPE_STORAGE_20)` ادامه می‌دهد. مقدار خالی، حدس، استخراج Registry، یا استفاده از Delegation Blob به‌جای Authorization کامل بدون قرارداد مستند ممنوع است.

Microsoft می‌گوید Windows از API مذکور تنها Authorization محلیِ موجود را ارائه می‌کند و سطح نگهداری را Group Policy کنترل می‌کند. مقدار پیش‌فرض جدید Windows برای TPM 2.0 لزوماً به معنای موجودبودن Storage Owner Authorization کامل نیست. تغییر `OSManagedAuthLevel` به Full، تغییر Group Policy، دریافت دستی رمز از کاربر یا Clear/Reprovision TPM در این پروژه مجاز نیست. نبود Authorization معتبر یعنی این مسیر روی آن سیستم Provision نمی‌شود.

### G2 — DPAPI-NG و Service SID

- SDDL با SID واقعی Service SID روی Windows هدف ایجاد شود.
- همان هویت بتواند Unprotect کند و هویت غیرمجاز نتواند.
- Descriptor پس از Unprotect بازخوانی و با قرارداد مورد انتظار تطبیق داده شود.
- DACL فایل و پوشه با Readback واقعی، ACEهای دقیق و Protected DACL اثبات شود.
- ACL و DPAPI-NG در Restart سرویس و Restart سیستم حفظ شوند.

### G3 — TPM واقعی

روی TPM واقعی Windows باید CreatePrimary، EvictControl، ReadPublic، Sign، RSA-OAEP Decrypt، NV Read/Increment، Restart و قطع برق آزموده شوند. Emulator، Fake، Hosted CI یا Mock به‌تنهایی اثبات سخت‌افزاری نیست.

### G4 — Recovery و عدم تخریب

- Handleهای اشغال‌شده و Name متعارض بدون تغییر باقی بمانند.
- TPM تعویض‌شده یا Clear شده باعث توقف fail-closed شود.
- عملیات مبهم Create/Evict و قطع برق با Intent پایدار reconcile شود.
- هیچ عملیات حذف/تعریف مجدد یا تغییر hierarchy به‌صورت خودکار انجام نشود.

تا تکمیل G1 تا G4، این طرح **PROPOSAL ONLY** است و Composition تولیدی آن ثبت/فعال نمی‌شود.

## 9. مرزهای ثابت پروژه

- فقط دو نقش موجود PostgreSQL و دو Routine موجود Issue/Claim حفظ می‌شوند.
- هیچ Grant، LOGIN، Function، Migration یا SELECT جدیدی اضافه نمی‌شود.
- Installer دادهٔ کاربر یا Fiscal Year را بازنشانی نمی‌کند.
- `EnablePipe=false` و `ShowWizard=false` باقی می‌مانند.
- PR #92 تا تکمیل پیاده‌سازی، آزمون‌ها، بررسی مستقل و پذیرش نهایی ادغام نمی‌شود.

## 10. منابع فنی

- Microsoft Learn — `NCRYPT_SECURITY_DESCR_PROPERTY` و Security Descriptor مربوط به کلیدهای Persisted.
- Microsoft Learn — Protection Descriptors و SDDL.
- Microsoft Learn — `NCryptProtectSecret` / `NCryptUnprotectSecret`.
- Microsoft Learn — `Tbsi_Get_OwnerAuth` و `TBS_E_OWNERAUTH_NOT_FOUND`.
- Microsoft Learn — TPM Group Policy و `OSManagedAuthLevel`.
- Microsoft TSS.MSR — TPM 2.0 samples برای CreatePrimary، EvictControl، NV و key authorization.

**END**
