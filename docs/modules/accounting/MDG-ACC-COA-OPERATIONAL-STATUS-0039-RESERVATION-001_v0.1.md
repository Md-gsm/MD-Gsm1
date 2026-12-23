# رزرو Migration 0039 — وضعیت چرخه‌عمر مستقل حساب‌های COA

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-COA-OPERATIONAL-STATUS-0039-RESERVATION-001 |
| نسخه | 0.1 |
| Migration | `0039_accounting_coa_operational_status.sql` |
| مالک داده و Schema | Accounting |
| متولی رزرو و زنجیره Migration | WG-0 |
| وابستگی | Migration 0037 + Migration 0038 |
| وضعیت | RESERVED — SQL NOT AUTHORIZED |
| تاریخ رزرو پیشنهادی | 2026-12-23 |

## 1. دلیل نیاز

در Migrationهای 0037 و 0038، فیلد `canonical_status` وضعیت تصمیم/ماهیت تعریف Canonical را نگه می‌دارد؛ این فیلد معادل وضعیت چرخه‌عمر حساب نیست. مدل Domain نیز `AccountStatus` مستقل دارد، اما schema فعلی Accounting این مقدار را پایدار نمی‌کند. در نتیجه «غیرفعال»، «پیش‌نویس»، «نامشخص» و «فعال» نباید از روی `canonical_status` یا `postable` استنتاج شوند.

Migration 0039 فقط همین شکاف را با یک فیلد مستقل، نسخه‌دار و دارای lineage می‌بندد.

## 2. قرارداد محدود schema

افزودن `account_status` به `accounting.coa_account_definitions` با مقادیر مجاز:

- `UNRESOLVED`
- `DRAFT`
- `ACTIVE`
- `INACTIVE`
- `BLOCKED`
- `RETIRED`

قواعد:

1. `account_status` مستقل از `canonical_status`، `postable` و `direct_posting_allowed` است.
2. مقدار پیش‌فرض fail-closed برابر `UNRESOLVED` است؛ هیچ حسابی به‌صورت پیش‌فرض فعال نمی‌شود.
3. وضعیت حساب بخشی از تعریف نسخه‌دار است؛ تغییرات با درج نسخه بعدی انجام می‌شود و هیچ تعریف/تاریخچه قبلی UPDATE یا DELETE نمی‌شود.
4. Migration پس از افزودن فیلد، برای تمام 81 حساب موجود (77 حساب Migration 0037 به‌علاوه چهار Header در Migration 0038) تعریف نسخه 2 می‌سازد. تمام فیلدهای قبلی عیناً حفظ می‌شوند و فقط `account_status` و metadata ناشی از نسخه جدید تغییر می‌کند.
5. نمای `coa_current_account_definitions` نسخه جاری را همراه `account_status` ارائه می‌کند.
6. برای هر 81 حساب یک lineage مستقل برای `account_status` ثبت می‌شود. موارد تعیین‌نشده با evidence وضعیت `UNRESOLVED` حفظ می‌شوند؛ هیچ مقدار پیشنهادی از فایل‌های گروهی Canonical تلقی نمی‌شود.

## 3. مقادیر مجاز مبتنی بر تصمیم‌های موجود

در پیاده‌سازی آینده فقط وضعیت‌هایی ثبت می‌شود که تصمیم یا منبع موجود صریحاً پشتیبانی کند:

| وضعیت | کدها | مبنای evidence |
|---|---|---|
| `INACTIVE` | 110602، 110807، 2102، 2106، 620201، 6204، 6205 | تصمیمات معتبر 7C و الحاقیه تصمیم‌های مالک 002 |
| `DRAFT` | 4201، 4202، 4203 | الحاقیه تصمیم‌های مالک 002 |
| `UNRESOLVED` | سایر 71 حساب از جمله 1104، 1106، 1107، 1108، 2114 و 5106 | نبود تصمیم مستقل و قابل انتساب برای Status چرخه‌عمر |

هیچ حسابی در این برش `ACTIVE`، `BLOCKED` یا `RETIRED` اعلام نمی‌شود؛ «قابل ثبت نبودن» از `posting_eligibility=BLOCKED` و قیود موجود مستقل باقی می‌ماند. برای 2114 و 5106، مقدار Canonical `DESIGN_ONLY` با `account_status=UNRESOLVED` تعارض ندارد؛ این دو فیلد دو مفهوم متفاوت‌اند.

کد 110809 همچنان فقط `PROHIBITED_IDENTIFIER` است و هیچ تعریف یا AccountStatus برای آن ساخته نمی‌شود.

## 4. آزمون‌های الزامی پیش از پذیرش

- اعمال Migration 0039 در PostgreSQL 18 disposable روی زنجیره کامل 0001..0039 در Linux و Windows.
- دقیقاً 81 تعریف نسخه 2 و 81 lineage جدید؛ همه نسخه‌های 1 و snapshotهای قبلی بدون تغییر باقی بمانند.
- تطبیق مقدار Status برای 7 حساب غیرفعال، 3 Draft و 71 Unresolved.
- عدم وجود هیچ `ACTIVE` status یا `postable=true` یا `direct_posting_allowed=true` پس از migration.
- snapshot هر نسخه 2 دقیقاً با `to_jsonb(definition)` برابر باشد؛ replay دقیق و checksum mismatch رد شود.
- آزمون تغییر نسخه، هم‌زمانی نویسندگان، rollback و حفظ تمام AccountIdها، کدها، سه Parent اثبات‌شده، 39 FE و 30 disposition.
- اجرای مجدد Migration باید `newlyApplied=0` باشد.

## 5. مرزهای صریح

این رزرو به‌تنهایی مجوز نگارش SQL، Migration apply، تغییر وضعیت هیچ حسابی در دیتابیس عملیاتی یا فعال‌سازی Posting نیست. SQL فقط در PR پیاده‌سازی جداگانه، پس از ادغام رزرو و مجوز/بازبینی لازم نوشته می‌شود.

خارج از دامنه: تغییر AccountId یا AccountCode؛ تکمیل عنوان‌ها؛ افزودن Parent/Level؛ Nature/NormalBalance؛ Postable/DirectPostingAllowed؛ EffectiveFrom/To؛ Subledger/Tax/FE mapping؛ ایجاد 2115، 110301 یا 620202؛ Journal/JournalLine persistence؛ Posting Rule seed/runtime/writer؛ Tax execution؛ Finance/Inventory effects؛ grants/principals؛ production apply؛ Posting Release و Go-Live.

