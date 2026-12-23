# MDG-ACC-COA-HEADERS-0038-IMPLEMENTATION-001
## پیاده‌سازی واقعی چهار سرفصل غیرقابل ثبت COA

| مشخصه | مقدار |
|---|---|
| نسخه | 0.1 |
| Migration | `0038_accounting_coa_headers.sql` |
| مالک داده | Accounting |
| متولی Migration | WG-0 |
| وابستگی | Migration 0037 |
| وضعیت | MERGED TO MAIN — PostgreSQL 18.6 disposable proof passed on Linux and Windows |
| Posting Release | NOT GRANTED |

## دامنه اجرایی

Migration 0038 فقط چهار شناسه تأییدشده 1104، 1106، 1107 و 1108 را به رجیستری جاری اضافه می‌کند. Ordinalهای رسمی 79 تا 82 و AccountIdهای UUIDv5 دقیقاً مطابق سند رزرو هستند. هیچ‌یک از 78 ردیف قبلی، شناسه‌ها، تعاریف، تصمیم‌ها، FEها، crosswalkها یا parent linkهای 0037 بازنویسی نمی‌شوند.

## قرارداد تعریف نسخه 1

هر چهار تعریف با این وضعیت ثبت می‌شوند:

- `owner_disposition=DESIGN_ONLY`
- `release_scope=UNASSIGNED`
- `canonical_status=DESIGN_ONLY`
- `posting_eligibility=BLOCKED`
- `postable=false`
- `direct_posting_allowed=false`
- `definition_version=1`

عنوان فارسی/انگلیسی، Parent، Level، AccountClass، Nature، NormalBalance، EffectiveFrom/To، Subledger contract و Tax constraint عمداً NULL می‌مانند. این Migration هیچ عنوان یا سلسله‌مراتبی را از روی کد حساب حدس نمی‌زند.

## تمامیت و lineage

- تنها قید ordinal رجیستری از 1..78 به 1..82 توسعه می‌یابد؛ قید UNIQUE و شناسه‌های قبلی دست‌نخورده‌اند.
- قبل از DDL، preflight تعداد و شکل baseline 0037، سه Parent link مستند، 234 سطر attribute lineage، 39 FE، 30 event-account disposition و قید ordinal دقیق 0037 را بررسی می‌کند. هر اختلاف غیرمنتظره، عملیات را fail-closed متوقف می‌کند.
- دو evidence مستقل برای تصمیم مالک و سند reservation ثبت می‌شوند.
- برای هر Header دو source snapshot درخصوص AccountId/ordinal و شش attribute disposition مالک ثبت می‌شود؛ چهار decision link ایجاد می‌شود.
- history هر Definition به‌وسیله trigger موجود 0037 ایجاد می‌شود؛ triggerهای immutability و version guard تغییر نمی‌کنند.
- 110809 همچنان PROHIBITED_IDENTIFIER بدون AccountId و بدون Definition باقی می‌ماند.

## آزمون‌های PostgreSQL 18

تست‌های جدید با migration runner برنامه روی دیتابیس disposable علامت‌گذاری‌شده اجرا می‌شوند. تست‌ها شامل اجرای تمیز و اجرای دوم migrator، حفظ baseline و IDهای قدیمی، 82/81/1 registry counts، چهار UUID/ordinal، NULL attributes، history و lineage، uniqueness، append-only، replay همسان snapshot، رد snapshot متعارض، رقابت دو نویسنده روی version 2، rollback و رد checksum دستکاری‌شده هستند. همین اثبات در Linux و Windows PostgreSQL 18 اجرا می‌شود.

## نتیجه اثبات اجرا

- PR #282 ادغام شد؛ commit ادغام: `6b14e021fecc8ebd70615535db309ab59d425de3`.
- CI run `51353237425` روی head نهایی PR (`df50e9be462c2f01eb50e49c8721643bbe7d2f15`) دو دیتابیس disposable با PostgreSQL 18.6 را روی Linux و Windows اجرا کرد.
- Linux job `158654408034`: مهاجرت برنامه‌محور 29 migration از جمله 0038 را اعمال کرد؛ اجرای مجدد `newlyApplied=0` داد؛ proof اختصاصی COA 0038 شامل lineage، history، uniqueness، rollback، concurrency، replay و checksum tamper موفق شد.
- Windows job `158654408246`: همین مسیر apply/replay را با `newlyApplied=29` و سپس `newlyApplied=0` گذراند؛ تست هم‌زمانی نویسندگان و رد checksum دستکاری‌شده نیز موفق شد.
- SHA-256 فایل SQL برابر `8a695d2a05396310780a54f409708cad62782ca2379bb65946d129199fa33764` است و با `SHA256SUMS.txt` تطبیق دارد.

## مرزهای غیرمجاز

این پیاده‌سازی هیچ Journal/JournalLine، Posting Rules، Tax Matrix، opening balance/document، اثر Finance/Inventory، API/Runtime activation، role/grant/principal، production database apply، Posting Release یا Go-Live ایجاد یا فعال نمی‌کند. Migration فقط در CI روی PostgreSQL disposable آزمایش می‌شود.
