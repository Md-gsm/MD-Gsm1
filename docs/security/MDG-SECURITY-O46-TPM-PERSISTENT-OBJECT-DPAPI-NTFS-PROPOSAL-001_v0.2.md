# O-46 — TPM 2.0 Persistent Objects + DPAPI LocalMachine + NTFS Service-SID ACL

| فیلد | مقدار |
|---|---|
| شناسه | MDG-SECURITY-O46-TPM-PERSISTENT-OBJECT-DPAPI-NTFS-PROPOSAL-001 |
| نسخه / تاریخ | 0.2 / 2026-12-04 |
| وضعیت | TECHNICAL PROPOSAL — IMPLEMENTATION AND HARDWARE GATES OPEN |
| مخزن / PR | Md-gsm/MD-Gsm1 / PR #92 |
| مجوز بررسی | تأیید مالک برای بررسی معماری جایگزین در 2026-12-04 |
| سابقه | v0.1 با timestamp در `docs/security/backups/` بایگانی شد؛ DPAPI-NG SDDL پس از شکست Windows CI با `NTE_ENCRYPTION_FAILURE` رد شد. |

## 1. تصمیم طراحی پیشنهادی

جایگزین PCP/CNG برای کلیدهای محافظ O-46، TPM 2.0 Persistent Objects از طریق Microsoft TSS.Net/TBS است. مرز دسترسی به metadata محرمانه با **DPAPI LocalMachine + DACL دقیق NTFS** پیاده می‌شود؛ از DPAPI-NG SDDL استفاده نمی‌شود.

این طرح عمداً به همان trust boundary نصب Windows موجود در قرارداد Persons تکیه می‌کند:

- Windows API service: `MDGsmApi`.
- Service logon: `NT AUTHORITY\LocalService`.
- Service SID: `NT SERVICE\MDGsmApi` با SID type برابر `unrestricted`.
- پوشهٔ secret: DACL محافظت‌شده، فقط SYSTEM با FullControl و Service SID با ReadAndExecute.
- فایل secret: DACL محافظت‌شده، فقط SYSTEM با FullControl و Service SID با Read.
- Owner فایل و پوشه: LocalSystem.
- Setup identity، Administrators، LocalService group، Authenticated Users، Users و Everyone در ACL مجاز نیستند.

**محدودیت امنیتی شفاف:** DPAPI با `DataProtectionScope.LocalMachine` داده را به همان ماشین متصل می‌کند، نه به SID سرویس. هر principal محلی که بتواند blob محافظت‌شده را به دست آورد، بالقوه قادر به Unprotect آن است. بنابراین DACL NTFS مرز اصلی دسترسی به blob است. LocalSystem، مدیر محلیِ دارای امکان TakeOwnership/RestorePrivilege و compromise در خود API Service در مدل تهدید مورد اعتماد هستند؛ این طرح ادعای مقاومت در برابر Administrator/SYSTEM ندارد. این دقیقاً همان محدودیت مستندشده در قرارداد DPAPI فعلی Persons است و در O-46 نیز باید صریح باقی بماند.

این طرح هنوز جایگزین تولیدی تأییدشده نیست. فقط پس از تکمیل گیت‌های بخش 9 و ثبت شواهد Windows/TPM واقعی می‌تواند وارد Composition شود.

## 2. TPM Objectها

دو TPM 2.0 Persistent Object مستقل با دو Authorization مستقل و تصادفی:

1. **Journal Signing:** ECDSA NIST P-256، SHA-256، فقط `Sign`؛ بدون `Decrypt`.
2. **Journal Wrapping:** RSA 3072 ترجیحی (حداقل 2048)، OAEP-SHA256، فقط `Decrypt`؛ بدون `Sign`.

Attributes اجباری حداقل شامل `fixedTPM`، `fixedParent`، `sensitiveDataOrigin`، `userWithAuth` و `noDA` همراه Usage دقیق هر کلید است. Public Area کامل، الگوریتم، scheme، اندازه و attributes قبل از استفاده با قرارداد pinned تطبیق داده می‌شود. هیچ private key از TPM خارج نمی‌شود.

برای هر کلید یک AuthValue مستقل با CSPRNG تولید می‌شود. AuthValue کلید با Owner-Hierarchy Authorization متفاوت است و در هیچ‌کدام از تنظیمات، Journal plaintext، PostgreSQL، log یا فایل plaintext ذخیره نمی‌شود.

### Persistent Handle

- Provisioner ابتدا `TPM2_GetCapability(TPM_CAP_HANDLES)` را می‌خواند.
- فقط Handle خالی از محدودهٔ رزروشدهٔ O-46 انتخاب می‌شود؛ محدوده و Handle انتخاب‌شده در metadata نصب ثبت می‌شود.
- Handle موجود هرگز حذف، overwrite یا Evict نمی‌شود.
- پس از `TPM2_EvictControl`، `TPM2_ReadPublic` برای Name و Public Area کامل اجرا می‌شود.
- در Restart، Handle، Name کامل، Public Area digest و Attributes دوباره تطبیق داده می‌شوند.
- Handle اشغال‌شده با Name متفاوت، Object مفقود بدون Intent قابل‌بازیابی، TPM تعویض‌شده یا TPM Clear شده، خطای terminal و fail-closed است.

## 3. TPM command stack

پروژه از قبل `Microsoft.TSS` نسخهٔ `2.1.1` را در `MDGsm.Infrastructure` دارد. این کتابخانهٔ Microsoft TSS.Net، TPM 2.0 command surface و transport ویندوز TBS را فراهم می‌کند. مسیر جدید باید از همین وابستگی موجود استفاده کند؛ هیچ ابزار unmanaged جدید یا package با منبع ناشناخته اضافه نمی‌شود.

Commandهای provisioning در یک Provisioner محلی مجزا محصور می‌شوند:
- `TBS/TSS.Net` اتصال به TPM 2.0.
- `TPM2_CreatePrimary` برای ساخت Object با template ثابت و AuthValue مستقل.
- `TPM2_EvictControl` فقط برای Persistent کردن Handle خالی تحت Storage Owner.
- `TPM2_ReadPublic` برای ثبت/اعتبارسنجی TPM Name و Public Area.
- Runtime فقط Handleهای موجود را باز می‌کند و از `TPM2_Sign`، `TPM2_RSA_Decrypt` و NV Read/Increment استفاده می‌کند.
- Runtime هیچ `CreatePrimary`، `EvictControl`، `NV_DefineSpace`، `NV_UndefineSpace`، hierarchy change یا Clear اجرا نمی‌کند.

Storage Owner Authorization فقط برای Provisioning و فقط از Windows TBS منبع مصوب خوانده می‌شود. این مقدار در فایل metadata یا DPAPI ذخیره نمی‌شود، در Runtime استفاده نمی‌شود، و پس از فرمان Provisioning Zero می‌شود. نبود/عدم پذیرش Owner Authorization یعنی Provisioning متوقف می‌شود؛ هیچ مقدار خالی/فرضی یا Registry fallback مجاز نیست.

## 4. محافظت metadata با DPAPI LocalMachine و NTFS

یک فایل versioned و installation-bound در مسیر زیر نگهداری می‌شود:

`%ProgramData%\MD-Gsm\IdentityAccess\O46\Secrets\<InstallationId>\tpm-auth.o46`

فایل فقط شامل یک header غیرمحرمانه و blob خروجی DPAPI است. محتوای plaintext قبل از Protect شامل این اطلاعات است:
- InstallationId و version قرارداد metadata.
- Handleها و TPM Name کامل Signing و Wrapping Object.
- digest از Public Area canonical و attributes مورد انتظار.
- NV Index binding و Name/Attributes موجود در قرارداد آن.
- AuthValueهای مستقل TPM Signing، Wrapping و NV Index.

Entropy از رشتهٔ purpose-specific ثابت O-46 و InstallationId مشتق می‌شود؛ entropy محرمانه نیست و تنها domain separation/binding است. از `ProtectedData.Protect(..., DataProtectionScope.LocalMachine)` و Unprotect همان ماشین استفاده می‌شود.

### NTFS DACL

- پوشه DACL محافظت‌شده و دقیقاً دو ACE صریح Allow دارد: LocalSystem FullControl و Service SID فقط ReadAndExecute.
- فایل DACL محافظت‌شده و دقیقاً دو ACE صریح Allow دارد: LocalSystem FullControl و Service SID فقط Read.
- Owner هر دو LocalSystem است.
- ACE اضافی، inherited ACE، Deny، Reparse Point، owner متفاوت یا inheritance/rights متفاوت باعث توقف می‌شود.
- Service SID فقط پس از ایجاد سرویس و فعال‌سازی `SERVICE_SID_TYPE_UNRESTRICTED` resolve می‌شود.
- پس از ایجاد فایل، ACL نهایی اعمال می‌شود، سپس فایل و پوشه از روی دیسک reopen و از نظر Owner/ACE/Protected DACL بررسی می‌شوند.
- Repair هرگز فایل موجود را Provision/Replace/Rotate نمی‌کند؛ ACL یا blob نامعتبر یعنی fail-closed.
- Provisioning از ابتدا با دایرکتوری محدودشده انجام می‌شود؛ فایل موقت/نهایی با CreateNew و write-through ایجاد و Rename/Publish اتمیک انجام می‌شود.

**هیچ secret plaintext در فایل، installer asset، configuration، Journal، PostgreSQL یا log نوشته نمی‌شود.** Bufferهای plaintext، entropy کپی‌شده و ProtectedData bufferها در تمام مسیرهای success/failure پاک می‌شوند.

### محدودیت backup / recovery

DPAPI LocalMachine فقط روی همان نصب Windows قابل اتکاست. انتقال فایل به رایانه یا Windows installation دیگری تضمین نمی‌شود. TPM Persistent Objects نیز به TPM همان دستگاه وابسته‌اند. TPM replacement، firmware clear یا از دست رفتن DPAPI machine master key به معنی توقف fail-closed و نیاز به فرایند بازیابی مجزا با تصمیم مالک است؛ هیچ reprovision یا حذف خودکار مجاز نیست.

## 5. Runtime contract

- سرویس واقعی با LocalService و Service SID فعال اجرا می‌شود.
- پیش از Unprotect، process token باید LocalService باشد و Service SID دقیق در token حاضر و enabled باشد.
- DACL و Owner فایل/پوشه در هر startup بررسی می‌شود.
- blob فقط با InstallationId و entropy همان نسخه Unprotect می‌شود.
- metadata پس از Unprotect از نظر schema, installation, handle, Name, Public Area digest و attributes اعتبارسنجی می‌شود.
- TPM Name/Public Area در هر بازشدن TPM دوباره خوانده و تطبیق داده می‌شود.
- AuthValue فقط به‌صورت کوتاه‌عمر در حافظه و برای فرمان TPM موردنیاز استفاده و Zero می‌شود.
- API host تنها Composition مصرف‌کننده است؛ Desktop/Wizard، Named Pipe client و کاربر تعاملی metadata یا TPM AuthValue را نمی‌خوانند.
- Journal همچنان AES-256-GCM با DEK تصادفی را به‌کار می‌برد؛ DEK با TPM RSA-OAEP-SHA256 wrap و Envelope کامل با TPM ECDSA-SHA256 امضا می‌شود. قالب envelope باید version جدید داشته باشد و CNG key names به TPM Handle/Name binding تغییر یابد.

## 6. NV Counter و Owner Authorization

NV Counter فقط در مسیر یک‌بارهٔ Provisioning تعریف می‌شود؛ Runtime هیچ‌گاه `NV_DefineSpace` یا `NV_UndefineSpace` اجرا نمی‌کند. اگر Counter روی TPM موجود باشد، فقط Name/Attributes/Installation Binding دقیق پذیرفته می‌شود. اگر تعریف نشده باشد، Provisioner فقط پس از گیت مالک و دریافت معتبر Storage Owner Authorization آن را تعریف می‌کند؛ هیچ fallback به index دیگر، Name غیرمنتظره یا baseline حدسی مجاز نیست.

### مقداردهی و baseline غیرقابل‌تغییر Counter

- Counter تازه‌تعریف‌شده قبل از اولین `NV_Increment` دارای `TPMA_NV_WRITTEN=0` است و خواندن آن ممکن است `TPM_RC_NV_UNINITIALIZED` برگرداند.
- اولین `NV_Increment` مقدار Counter را مقداردهی می‌کند؛ مقدار raw آن **الزاماً 1 نیست** و TPM تضمین می‌کند از مقدار قبلی Counter با همان Name در طول عمر TPM بزرگ‌تر باشد. بنابراین مقدار خام هرگز hard-code یا حدس زده نمی‌شود.
- پس از `NV_DefineSpace` یا در بازیابی مرحلهٔ `WrappingObjectPersisted`، Provisioner یک `NV_Increment` اجرا و سپس مقدار raw را می‌خواند. اگر پاسخ Increment نامعلوم باشد و مرحلهٔ `NvCounterBound` هنوز به‌صورت durable ثبت نشده باشد، بازیابی یک Increment دیگر انجام می‌دهد و مقدار raw جدید را baseline می‌گیرد. این Incrementهای پیش از آغاز Journal فقط در epoch مقداردهی مصرف می‌شوند؛ هیچ owner bootstrap یا Journal Genesis تا ثبت baseline شروع نمی‌شود.
- baseline raw غیرصفر در Intent و metadata DPAPI ثبت می‌شود و بعد از `NvCounterBound` تغییرناپذیر است. Runtime مقدار منطقی Journal را فقط از رابطهٔ `logical = raw TPM counter - immutable baseline` محاسبه می‌کند. اگر raw از baseline کمتر باشد، تعویض/پاک‌سازی TPM یا rollback محتمل است و Runtime fail-closed می‌شود.
- به این ترتیب، مقدار منطقی در Genesis برابر صفر است بدون اینکه فرض شود مقدار خام TPM از 1 آغاز شده است. پس از Commit شدن `NvCounterBound` هیچ Provisioning retry مجاز به Increment مجدد نیست.

Owner-Hierarchy Authorization:
- فقط از Windows TBS API مصوب خوانده می‌شود.
- در فایل DPAPI، Journal یا PostgreSQL ذخیره نمی‌شود.
- از TBS response به‌عنوان OwnerAuth کامل فقط پس از اثبات نوع دقیق response و پذیرش واقعی command استفاده می‌شود.
- خطای `TBS_E_OWNERAUTH_NOT_FOUND`، Delegation Blob ناسازگار، مقدار خالی یا شکست TPM موجب توقف Provisioning می‌شود.
- هیچ Registry read مستقیم یا تغییر `OSManagedAuthLevel`/Group Policy مجاز نیست.

## 7. Crash consistency و Provisioning Recovery

Provisioning metadata و TPM یک State Machine جدا از PostgreSQL Issue/Claim دارد:

- `PREPARED_INTENT`: Handleهای خالی انتخاب و AuthValueها فقط به‌صورت DPAPI blob write-through در Intent محافظت‌شده ثبت شده‌اند.
- `OBJECTS_PERSISTED`: هر دو Handle با TPM Name/Public Area مورد انتظار موجودند.
- `NV_BOUND`: NV binding موجود/تعریف‌شده و دقیقاً تطبیق داده شده است.
- `METADATA_COMMITTED`: metadata نهایی publish شده، ACL readback شده و blob دوباره Unprotect/validate شده است.
- `COMPLETE`: Intent retire شده است.

پس از قطع برق یا پاسخ نامعلوم:
- ابتدا فایل Intent معتبر و TPM Handle/Name واقعی بررسی می‌شود.
- اگر Handle موجود و دقیقاً مطابق باشد، ادامه بدون Create/Evict انجام می‌شود.
- اگر Handle خالی و Intent معتبر باشد، ایجاد با همان template/AuthValue و همان Handle انتخاب‌شده قابل ادامه است.
- اگر Handle اشغال و Name متفاوت، Intent ناسازگار یا DPAPI blob غیرقابل‌خواندن باشد، عملیات متوقف می‌شود.
- Recovery هرگز Handle ناشناس را پاک، TPM را Clear، NV را undefine یا کلید جدید جایگزین نمی‌کند.

## 8. مرزهای ثابت PR #92

- فقط دو نقش موجود PostgreSQL و دو Routine موجود Issue/Claim حفظ می‌شوند.
- هیچ Grant، LOGIN، Function، Migration یا SELECT جدیدی اضافه نمی‌شود.
- این Provisioning state machine در سطح Windows/TPM می‌ماند و به Database Routine جدید نیاز ندارد.
- `EnablePipe=false` و `ShowWizard=false` باقی می‌مانند تا Hardware + DACL + Installer + End-to-End tests همگی موفق شوند.
- PR #92 تا تکمیل همهٔ پیاده‌سازی‌ها، آزمون‌ها، بررسی مستقل و پذیرش مالک ادغام نمی‌شود.

## 9. گیت‌های اجباری

### G1 — DPAPI/NTFS روی Windows واقعی
- Provision و Unprotect با یک InstallationId موفق.
- InstallationId/entropy اشتباه، blob دستکاری‌شده، file missing، directory/file ACL دستکاری‌شده و reparse path fail-closed.
- Effective access: Service SID فقط Read؛ SYSTEM FullControl؛ کاربر معمولی و Service SID دیگر denied.
- Repair بدون overwrite؛ Restart سرویس و Restart ویندوز حفظ metadata را ثابت کنند.
- تهدید LocalSystem/Administrator در Runbook و threat model صریح بماند.

### G2 — TSS/TPM Objectها
- روی TPM واقعی TPM 2.0، CreatePrimary/EvictControl فقط با Owner Authorization معتبر اجرا شود.
- دو Object دقیق و non-exportable از نظر attributes, parameters, public area و Name ایجاد شوند.
- Runtime فقط با دو AuthValue و Handle/Name pinned بتواند Sign و RSA-OAEP Decrypt انجام دهد.
- Usage مخالف (sign با wrapping key، decrypt با signing key) باید رد شود.
- Handle occupied, name mismatch, object missing, TPM clear/replace و restart fail closed بمانند.

### G3 — TPM NV و Recovery
- NV Name/attributes exact، تعریف یک‌باره، `TPMA_NV_WRITTEN` و `NV_Read/NV_Increment` روی TPM واقعی.
- مقدار raw baseline غیرصفر با پاسخ واقعی TPM ثبت، در Intent/DPAPI حفظ و در Runtime به شمارندهٔ منطقی Genesis=0 تبدیل شود.
- قطع برق/Restart در هر مرز Intent/Create/Evict/Define/Increment/Read/Metadata باعث ادامهٔ دقیق یا توقف بدون تخریب شود.
- پاسخ نامعلوم Increment فقط با Increment جدید پیش از `NvCounterBound` و سپس ثبت baseline جدید reconcile شود؛ پس از ثبت baseline هیچ Increment پروویژنینگی تکرار نشود.

### G4 — Installer/Composition
- InstallationId پایدار و SID اپراتور مجاز از Installer دریافت و ثبت شوند.
- سرویس MDGsmApi پیش از ساخت DACL ایجاد و Service SID آن فعال شود.
- Provisioning فقط در مسیر یک‌باره و با LocalSystem/Setup privilege کنترل‌شده اجرا شود.
- سرویس در startup DACL/DPAPI/TPM/Journal را validate کند.
- Wizard/Pipe فقط پس از همهٔ prereqها فعال شوند و بعد از Owner Binding terminal بمانند.

## 10. منابع

- Microsoft Learn — [ProtectedData](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.protecteddata) و [DataProtectionScope](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.dataprotectionscope): DPAPI Windows و machine scope.
- Microsoft Learn — [LocalService account](https://learn.microsoft.com/en-us/windows/win32/services/localservice-account).
- Microsoft Learn — [SERVICE_SID_INFO](https://learn.microsoft.com/en-us/windows/win32/api/winsvc/ns-winsvc-service_sid_info): کنترل دسترسی مبتنی بر service SID.
- Microsoft Research — [TSS.MSR](https://github.com/microsoft/TSS.MSR): TSS.Net و TBS TPM 2.0 abstraction.
- Microsoft Learn / Windows TPM Base Services — `Tbsi_Get_OwnerAuth` و `TBS_E_OWNERAUTH_NOT_FOUND`.
- Trusted Computing Group — TPM 2.0 Library Specification, Part 1 (NV counter initialization and monotonically increasing counter); [TPM Library Specification](https://trustedcomputinggroup.org/resource/tpm-library-specification/).
- Microsoft Research — [TSS.MSR NV counter sample](https://github.com/microsoft/TSS.MSR/blob/master/TSS.NET/Samples/NV/Program.cs): initialize a fresh NV counter with `NV_Increment` before reading.

**END**
