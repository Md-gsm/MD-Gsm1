# MDG-ACC-COA-NOT-APPLICABLE-EVIDENCE-GUARD-0063-RESERVATION-001

## رزرو Migration 0063 — اعتبارسنجی شواهد NOT_APPLICABLE در Canonical

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-COA-NOT-APPLICABLE-EVIDENCE-GUARD-0063-RESERVATION-001 |
| Version | 0.1 |
| تاریخ درخواست | 2026-12-31 |
| Custody / Migration registry | WG-0 |
| مالک schema و داده | Accounting |
| وضعیت | WG-0 FORMAL RESERVATION REQUESTED — SQL NOT AUTHORIZED |
| Issue | #328 |
| Baseline | `main` after PR #326 merge: `2cf58cf26635c49a6272a56352c4b23f4e521995` |
| Migration | 0063 |
| مسیر دقیق | `database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql` |

## 1. هدف و مبنای ممیزی

ممیزی اجرایی 81×30 در PR #326، روی PostgreSQL 18 disposable و زنجیره Migration تا 0062، دقیقاً 2,430 ردیف جاری را استخراج کرد. 157 ردیف NOT_APPLICABLE شناسایی شد. تمام 81 ردیف EffectiveTo با source_evidence_status=UNRESOLVED و rationale فاقد تاریخ پایان ثبت شده‌اند؛ چهار ردیف Nature/NormalBalance مربوط به سرفصل‌های ساختاری نیز SOURCE_SNAPSHOT دارند. این‌ها اثبات معتبر عدم کاربرد نیستند.

0063 برای اصلاح قرارداد پذیرش شواهد در Write Path طراحی می‌شود؛ نه برای بازنویسی داده‌های تاریخی.

## 2. قرارداد پیشنهادی محدود

برای هر ردیف جدید Domain Canonical با field_status=NOT_APPLICABLE، دیتابیس باید:
1. مقدار canonical را NULL و candidate را NULL الزام کند؛
2. source_evidence_status را فقط VERIFIED_SOURCE_FACT یا OWNER_DECISION_REFERENCE بپذیرد؛ UNRESOLVED، PROPOSAL_ONLY و SOURCE_SNAPSHOT به‌تنهایی کافی نیستند؛
3. source_ref/version/locator را به منبع evidence موجود و معتبر متصل کند؛
4. اگر مبنا OWNER_DECISION_REFERENCE است، DecisionRef/Version دقیق و وضعیت OWNER_DECISION_RECORDED را الزام کند؛
5. AccountCode + DefinitionVersion + FieldName را در تمام کنترل‌ها مقید نگه دارد؛
6. مقدار مورد انتظار را با projection معتبر همان نسخه تطبیق دهد؛
7. شواهد append-only و نسخه‌دار باقی بمانند؛ اصلاح فقط با AccountDefinition version جدید.

برای source-backed N/A، آزمون باید اثبات کند که منبع دقیق همان فیلد، همان حساب و همان نسخه را پوشش می‌دهد. generic reference، rationale متنی، نبود مقدار یا صرفاً migration timestamp دلیل معتبر نیست.

## 3. موارد آزمون الزامی

- رد EffectiveTo=N/A با source_evidence_status=UNRESOLVED.
- رد هر N/A مبتنی بر PROPOSAL_ONLY یا SOURCE_SNAPSHOT بدون منبع معتبر.
- رد source ref/version/locator اشتباه یا منبع متعلق به حساب/فیلد/نسخه دیگر.
- رد Owner Decision ناموجود، نسخه اشتباه یا evidence_status غیر از OWNER_DECISION_RECORDED.
- پذیرش ParentAccountId=N/A برای root/header فقط با hierarchy source معتبر همان نسخه.
- پذیرش Nature/NormalBalance=N/A برای structural header فقط با تصمیم مالک یا منبع معتبر دقیق.
- حفظ EffectiveTo نامشخص به‌صورت UNRESOLVED/BLOCKED تا زمان وجود مدرک؛ عدم تولید تاریخ ساختگی.
- اثبات append-only، rollback اتمیک، replay/checksum، و رقابت هم‌زمان درج evidence با AccountDefinition append.
- حفظ 81 حساب، 30 فیلد، 12 ویژگی سازگاری و وضعیت fail-closed تمام کانال‌ها.

## 4. مرزهای صریح

این رزرو مجوز اجرای SQL نیست. فایل Migration، DDL، seed یا تغییر schema در PR رزرو قرار نمی‌گیرد.

مستثنی:
- هیچ UPDATE/DELETE یا بازنویسی شواهد 0060/0062؛
- هیچ bulk promotion برای 157 ردیف N/A؛
- هیچ حدس تاریخ EffectiveFrom/EffectiveTo؛
- هیچ تعیین TaxMode/TaxTreatment حساب‌محور برخلاف مدل event-scoped؛
- هیچ تغییر COA، AccountId، عناوین، Hierarchy، 12 legacy features یا conflict decisions؛
- هیچ Manual ALLOW، Opening eligibility، Accepted Posting Rule، Source Validator، Automatic Posting، Runtime grant یا Posting Release؛
- هیچ production database apply یا Go-Live.

## 5. شرایط اجرای بعدی

پس از ادغام رزرو WG-0، پیاده‌سازی جداگانه فقط پس از دستور صریح Product Owner مجاز است. پیاده‌سازی باید PostgreSQL 18 Linux و Windows disposable proofs، fresh/replay/checksum/rollback/concurrency، و عدم تغییر کانال‌ها را روی exact PR head اثبات کند.
