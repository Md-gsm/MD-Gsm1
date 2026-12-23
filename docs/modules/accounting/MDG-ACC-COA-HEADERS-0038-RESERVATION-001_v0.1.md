# رزرو Migration 0038 — سرفصل‌های غیرقابل ثبت COA

**شناسه:** MDG-ACC-COA-HEADERS-0038-RESERVATION-001  
**تاریخ:** 2026-12-23  
**وضعیت:** RESERVED — SQL NOT INCLUDED  
**مالک داده:** Accounting  
**متولی زنجیره Migration:** WG-0  
**وابستگی:** Migration 0037 (COA Stage 1 v3)

## دامنه دقیق

این رزرو فقط برای ثبت چهار شناسه سرفصل تأییدشده توسط مالک است:

| AccountCode | AccountId (UUIDv5) | Registry ordinal |
|---|---|---:|
| 1104 | 606e74f1-3d2c-5f5a-8cf4-d07ab46317e4 | 79 |
| 1106 | 1253be54-00b4-52d1-8b37-ca3263ed1e6a | 80 |
| 1107 | ea0b68ca-ccfe-5c0f-921d-1198120fb502 | 81 |
| 1108 | cda24116-7827-5ef7-9279-60a50c6f58eb | 82 |

AccountIdها با Namespace URL UUIDv5 و نام mdgsm:coa:<AccountCode> تعیین شده‌اند. هیچ AccountId موجودی تغییر نمی‌کند.

## تعریف اولیه fail-closed

Migration اجرایی آینده باید برای هر چهار سرفصل فقط رکوردهای زیر را بسازد:

- record_kind = ACCOUNT
- owner_disposition = DESIGN_ONLY
- release_scope = UNASSIGNED
- canonical_status = DESIGN_ONLY
- posting_eligibility = BLOCKED
- postable = false
- direct_posting_allowed = false
- definition_version = 1

این مقادیر تا زمان تصمیم مستقل نباید مقداردهی شوند و NULL می‌مانند:

- canonical_title_fa / canonical_title_en
- parent_account_code
- canonical_level
- account_class
- nature / normal_balance
- effective_from / effective_to
- subledger_contract / tax_mode_constraint

عنوان‌ها از روی پیشوند یا کد فرزند حدس زده نمی‌شوند. هیچ parent link یا Level inference ایجاد نمی‌شود. وضعیت Active نیز در Migration 0037 یک وضعیت Canonical نیست؛ این رزرو هیچ وضعیت Active جدیدی به schema اضافه نمی‌کند.

## تغییرات فنی مورد نیاز در SQL آینده

1. افزایش دامنه registry_ordinal از 1..78 به 1..82 با حفظ قید یکتایی.
2. ثبت یک مدرک OWNER_DECISION_RECORDED برای تصمیم مالک و ارجاع دقیق به بخش سرفصل‌ها در سند تصمیم.
3. درج چهار ردیف Registry و چهار Definition version 1 با مشخصات fail-closed بالا.
4. ثبت خودکار چهار snapshot در coa_account_definition_history از طریق trigger موجود.
5. عدم افزودن parent links؛ عدم تغییر 78 شناسه قبلی؛ حفظ 110809 به‌عنوان prohibited identifier.
6. view جاری باید چهار تعریف جدید را نشان دهد، ولی هیچ‌یک eligible برای Posting نباشند.

## آزمون‌های الزامی

- اجرای تمیز و اجرای مجدد Migration روی PostgreSQL 18 Linux و Windows.
- اثبات شمارش 82 شناسه (81 ACCOUNT + 110809 ممنوع).
- اثبات AccountIdهای UUIDv5 و عدم تغییر 77 AccountId قبلی.
- اثبات چهار سرفصل بدون عنوان، والد، سطح، Nature/NormalBalance و EffectiveFrom؛ Postable=false و DirectPostingAllowed=false.
- اثبات هر چهار مورد BLOCKED / DESIGN_ONLY / UNASSIGNED.
- اثبات نبود parent links و نبود Posting Release.
- اثبات history snapshot، immutability، rollback، replay و checksum refusal.
- بررسی اینکه FE dispositions و هیچ مانده مالی/موجودی تغییر نکرده‌اند.

## موارد خارج از رزرو

این Migration مجوز Journal/JournalLine persistence، Posting Rules، Tax Matrix execution، Journal writer، Posting Runtime، اثر Finance/Inventory، افتتاحیه، role/grant/principal، API activation، production database apply یا Go-Live نیست. 2115، 110301 و 620202 نیز در این رزرو ایجاد نمی‌شوند.

**END — Migration 0038 reservation only; no SQL included.**
