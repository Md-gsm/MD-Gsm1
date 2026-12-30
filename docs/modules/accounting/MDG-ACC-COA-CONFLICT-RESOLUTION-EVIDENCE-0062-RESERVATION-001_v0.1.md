# MDG-ACC-COA-CONFLICT-RESOLUTION-EVIDENCE-0062-RESERVATION-001
## رزرو Migration 0062 — شواهد پایدار و نسخه‌دار تصمیم‌های رفع تعارض COA

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-ACC-COA-CONFLICT-RESOLUTION-EVIDENCE-0062-RESERVATION-001 |
| Version | 0.1 |
| تاریخ درخواست | 2026-12-31 |
| Custody / Migration registry | WG-0 |
| مالک schema و داده | Accounting |
| وضعیت | WG-0 FORMAL RESERVATION REQUESTED — SQL NOT AUTHORIZED |
| Issue | #322 |
| Baseline | `main` at `16b1fe6ba8fdd915cbf4ee4eecc214e37f4bf48a` |
| Migration | 0062 |
| مسیر دقیق | `database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql` |
| تصمیم‌های مالک | `COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001` v1؛ `COA-STAGE1-REMAINING-ACTIVATION-OWNER-001` v1 |

## 1. هدف و مرز رزرو

این رزرو برای ثبت پایدار و غیرقابل‌دستکاری شواهد تصمیم‌های رفع تعارض COA در دیتابیس Accounting است. هر شاهد حساب‌محور باید هم‌زمان به **AccountId واقعی، AccountCode، نسخه دقیق AccountDefinition، ConflictId پایدار و DecisionRef/DecisionVersion پذیرفته‌شده** متصل باشد. دیتابیس باید جلوی پیوند اشتباه بین AccountId و AccountCode، ثبت برای حساب ممنوع/ایجادنشده، استفاده از نسخه قدیمی تعریف، و ارجاع به تصمیمی که در مرجع evidence وجود ندارد را بگیرد.

رزرو فقط custody شماره و مسیر Migration است. فایل SQL، DDL، seed یا schema apply در این PR وجود ندارد. شماره 0062 فقط پس از ادغام PR رزرو WG-0 در `main` برای implementation قابل استفاده می‌شود؛ پیش از آن وضعیت رسمی main همان `PROPOSED` است و هیچ حق استفاده‌ای ایجاد نشده است.

## 2. مالکیت و مراجع canonical موجود

- Accounting مالک COA، Account Registry، AccountDefinition و شواهد Canonical است.
- WG-0 مالک فرایند شماره‌گذاری، جلوگیری از برخورد نام/شماره و ثبت رسمی رزرو Migrationهاست.
- `accounting.coa_account_registry` مرجع AccountId/AccountCode و وضعیت ACCOUNT در برابر PROHIBITED_IDENTIFIER است.
- `accounting.coa_account_definitions` مرجع نسخه‌های immutable تعریف حساب با کلید `(account_code, definition_version)` است.
- `accounting.coa_decision_evidence` مرجع شواهد تصمیم با کلید `(decision_ref, decision_version)` و digest/locator منبع است.
- `accounting.coa_account_decision_links` lineage موجود AccountCode→Decision را نگه می‌دارد اما نسخه AccountDefinition را در خود کلید/پیوند ثبت نمی‌کند؛ 0062 باید این شکاف را با رکورد شواهد جدید و نسخه‌دار پوشش دهد، بدون بازنویسی جدول 0037 یا جایگزینی مرجع آن.

این Migration مالکیت منبع جدیدی ایجاد نمی‌کند و هیچ جدول/مدل موازی برای COA، AccountDefinition یا Owner Decision نمی‌سازد.

## 2.1. Source binding for the two Owner decisions

Implementation must register the following immutable source evidence in the existing `accounting.coa_decision_evidence` ledger before inserting account-bound conflict evidence. The decision version below is the stable Domain/Database DecisionVersion; it is distinct from the Markdown document revision in the source filename.

| DecisionRef | DecisionVersion | Exact source path | Source SHA-256 | Git blob SHA | Locator |
|---|---:|---|---|---|---|
| `COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001` | 1 | `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` | `afef700fff5cd34571f3712256244aaad58e94544da1f212e8f2f81c7b74f78a` | `74aa3daf999691eb73c9782cd7d74383f8cfdebb` | §1–§4; complete owner-approved Stage 1 conflict policy |
| `COA-STAGE1-REMAINING-ACTIVATION-OWNER-001` | 1 | `docs/modules/accounting/MDG-ACC-COA-REMAINING-ACTIVATION-OWNER-DECISIONS-001_v0.1.md` | `18930dccc73dd0d85387f4527fb3a6ee52039fcf872a452c6b8668e8b2f0826e` | `ea8a7fa5b8ac2c6fbeb9f11f720ab1351b407fab` | §1–§10; supplemental owner-approved remaining activation decisions |

These rows must use `evidence_status='OWNER_DECISION_RECORDED'`; their exact source digest and locator are required. If a matching DecisionRef/Version already exists, Migration 0062 must verify byte-for-byte metadata equality and fail on mismatch rather than overwrite or silently accept divergent evidence.

## 3. دامنه Accountها و Conflict Catalog

خط مبنای فعلی دقیقاً 81 حساب usable دارد و 110809 یک شناسه PROHIBITED بدون AccountId است. دو Catalog اجرایی Stage 1 در Domain، 54 کد متمایز را در مجموع ارجاع می‌دهند:
- 49 کد در Registry فعلی، Account واقعی و قابل اتصال به AccountId/Definition دارند؛
- 110301، 2115، 620202 و 7101 نامزدهای ایجادنشده/ثبت‌نشده‌اند؛
- 110809 شناسه ممنوع است و هیچ‌گاه AccountId-bound evidence دریافت نمی‌کند.

0062 فقط برای زوج‌های واقعی `ConflictId × AccountCode` که `record_kind='ACCOUNT'` و AccountDefinition موجود دارند شاهد حساب‌محور ثبت می‌کند. نامزدهای بالا و 110809 نه ایجاد، نه رزرو، نه AccountId، نه AccountDefinition و نه رکورد شواهد حساب‌محور دریافت می‌کنند. برای 32 حساب usable که در Conflict Catalog فعلی entry ندارند نیز رکورد مصنوعی `NO_CONFLICT` یا «بدون تعارض» ساخته نمی‌شود؛ نبود entry با تصمیم منفی مالک یکی نیست.

شمارش‌ها باید در migration preflight و PostgreSQL proofs از خود Registry و Catalog استخراج شوند و hard-code شدن AccountIdها یا DefinitionVersionهای جاری در SQL مجاز نیست.

## 4. قرارداد فیزیکی مورد انتظار برای Implementation

Implementation PR باید یک جدول Accounting-owned append-only، با نام پیشنهادی `accounting.coa_conflict_resolution_evidence`، ایجاد کند. حداقل داده هر ردیف:

| فیلد | الزام |
|---|---|
| EvidenceId | شناسه یکتای دیتابیس، بدون نیاز به extension جدید |
| AccountCode | FK به `coa_account_registry.account_code` |
| AccountId | FK به AccountId واقعی Registry؛ guard باید تطبیق هم‌زمان Code و Id را اثبات کند |
| DefinitionVersion | FK مرکب به `coa_account_definitions(account_code, definition_version)` |
| ConflictId | شناسه پایدار و معتبر از یکی از دو Domain Catalog |
| DecisionRef / DecisionVersion | FK مرکب به `coa_decision_evidence`؛ فقط تصمیم مالک با `OWNER_DECISION_RECORDED` و source digest/locator معتبر |
| ResolutionStatus | مقدار دقیق از وضعیت‌های Domain catalog؛ بدون تبدیل Design/Policy به Canonical یا Posting approval |
| ResolutionSnapshot | snapshot JSONB از Subject، AcceptedResolution، RemainingBlockers و SourceReferences تا تغییرات آینده Domain تفسیر سابقه را عوض نکنند |
| CatalogVersion | نسخه مشخص قرارداد/کاتالوگ مورد ثبت |
| RecordedAtUtc | زمان ثبت UTC تولیدشده توسط دیتابیس |

کلید یکتای طبیعی باید حداقل `AccountCode + DefinitionVersion + ConflictId + DecisionRef + DecisionVersion` را پوشش دهد؛ تکرار همان شاهد نباید ردیف موازی بسازد. اگر یک Conflict به چند حساب واقعی مربوط باشد، برای هر حساب فقط ردیفی با AccountId و DefinitionVersion همان حساب ثبت می‌شود. هیچ FK یا مقدار حدسی به نامزدهای ایجادنشده اضافه نمی‌شود.

### Gate اجباری INSERT

پیش از درج هر ردیف، دیتابیس باید:
1. با همان advisory transaction lock هر Account که در Migration 0037 برای append تعریف حساب به‌کار رفته (`hashtext(AccountCode), 370037`) عملیات هم‌زمان را serialize کند؛
2. `AccountCode` را در Registry با `record_kind='ACCOUNT'` و AccountId غیرNULL بیابد و تطبیق دقیق `AccountId + AccountCode` را کنترل کند؛
3. `DefinitionVersion` را در `coa_account_definitions` بیابد و الزام کند همان نسخه در لحظه ثبت، آخرین نسخه جاری همان حساب باشد؛
4. FK دقیق `(AccountCode, DefinitionVersion)` را برقرار کند؛ نسخه صفر، ناموجود، stale یا متعلق به حساب دیگر رد شود؛
5. `ConflictId` را با Catalog source/version مجاز تطبیق دهد؛ شناسه ناشناخته یا snapshot متناقض پذیرفته نشود؛
6. `DecisionRef + DecisionVersion` را در `coa_decision_evidence` پیدا کند و فقط `OWNER_DECISION_RECORDED` با source SHA-256، locator و پیوند تصمیم معتبر را بپذیرد؛ `PROPOSAL_ONLY` و `SOURCE_REFERENCE` مجوز تصمیم مالک نیستند؛
7. هیچ‌گاه از این ردیف، `canonical_status`، Canonical features، `postable`، `direct_posting_allowed` یا PostingEligibility را تغییر ندهد.

تعریف جدید آینده باید با نسخه جدید AccountDefinition و شاهد جدید append شود. شاهد قدیمی حذف یا به نسخه جدید منتقل/بازنویسی نمی‌شود و مصرف‌کننده فقط شاهد منطبق با نسخه دقیق سند/حساب را می‌پذیرد.

## 4.1. Database-enforced ConflictId × AccountCode allowlist

اعتبارسنجی صرفاً در C# یا با یک CHECK روی `ConflictId` کافی نیست؛ باید دیتابیس نیز پیوند زوج را کنترل کند. بنابراین Implementation PR باید علاوه بر evidence table، دو جدول مرجع snapshot/allowlist با شناسه نسخه‌دار بسازد:

1. `accounting.coa_conflict_catalog_sources`: یک ردیف برای هر source catalog و `CatalogVersion`، شامل source path، SHA-256 دقیق، Git blob SHA و `DecisionRef/DecisionVersion`.
2. `accounting.coa_conflict_catalog_account_links`: allowlist immutable از `CatalogVersion + ConflictId + AccountCode + DecisionRef/DecisionVersion` به‌همراه `ResolutionStatus` و snapshot کامل entry (Subject, AcceptedResolution, RemainingBlockers, SourceReferences). جدول pair باید FK به source catalog، Owner Decision evidence و Account Registry داشته باشد؛ AccountCode فقط وقتی seed می‌شود که `record_kind='ACCOUNT'` باشد و AccountId موجود داشته باشد.

Catalog baseline version `1` دقیقاً از این دو فایل Domain ساخته می‌شود:

| Source ID | Path | Git blob SHA | SHA-256 | DecisionRef / Version |
|---|---|---|---|---|
| `COA-STAGE1-CONFLICTS-PRIMARY` | `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` | `682a3796edd3421041255913c8a517994173b387` | `2298c13bb9c7994c631106fce51779e43b8f83120037942c9907bad24856db95` | `COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001` / 1 |
| `COA-STAGE1-CONFLICTS-SUPPLEMENTAL` | `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` | `68ab87e0ebf8dac1475268b20188aa2517197751` | `ac4e9041d10f64cda0ea39c2fbd3f8ac0d4cd7638442564cfe74f2e34ee1cdc9` | `COA-STAGE1-REMAINING-ACTIVATION-OWNER-001` / 1 |

خط مبنای pair mapping از Domain Catalog فعلی: 33 ConflictId، 121 زوج یکتای قابل اتصال به AccountCode موجود، 49 AccountCode موجود متمایز. چهار candidate ایجادنشده و 110809 ممنوع در pair allowlist حساب‌محور درج نمی‌شوند؛ در snapshot catalog قابل حفظ‌اند تا وضعیت Candidate/Prohibited گم نشود، اما برای آن‌ها AccountId یا AccountDefinition ساخته نمی‌شود. برای حساب‌های خارج از Catalog نیز هیچ pair یا NO_CONFLICT seed نمی‌شود.

شاهد `coa_conflict_resolution_evidence` باید FK مرکب به pair allowlist داشته باشد تا حتی اگر ConflictId به‌تنهایی معتبر است، اتصال آن به AccountCode نامرتبط در دیتابیس رد شود. نگاشت pairهای مجاز برای هر source فقط از entryهای همان Domain class تولید می‌شود و هر pair به Owner DecisionRef مربوط به همان class bind می‌شود. هیچ application caller نمی‌تواند CatalogVersion، ConflictId، AccountCode یا DecisionRef را آزادانه جعل کند.

هر سه جدول source, pair allowlist و resolution evidence append-only و ضد TRUNCATE هستند. تغییر هر کدام از دو C# source file، تغییر digest/blob SHA یا تغییر pair list نیازمند CatalogVersion جدید و فرآیند رزرو/تصویب نسخه جدید است؛ هیچ UPDATE یا بازنویسی version 1 مجاز نیست.

## 5. Append-only و جلوگیری از تغییر/حذف

جدول جدید باید دارای triggerهای دیتابیس برای رد صریح UPDATE، DELETE و TRUNCATE با SQLSTATE مناسب باشد. دسترسی مستقیم نوشتن/ویرایش برای PUBLIC یا Runtime تعریف نمی‌شود؛ این Migration هیچ role/LOGIN/credential/runtime grant اضافه نمی‌کند. تصحیح اطلاعات فقط با رکورد تازه و متصل به نسخه دقیق جدید انجام می‌شود. شواهد Owner Decision در جدول موجود `coa_decision_evidence` نیز همچنان از قواعد immutability همان Migration 0037 تبعیت می‌کند.

هیچ ON CONFLICT/UPSERT نباید شاهد متفاوت را زیر همان کلید بپوشاند. replay migration باید از طریق Migration Runner و checksum ledger idempotent باشد؛ تغییر checksum یا conflict محتوایی باید fail و rollback شود.

**تفکیک evidence از authorization:** جدول جدید یک evidence/traceability record است و منبع مجوز Manual/Opening/Automatic محسوب نمی‌شود. Implementation نباید هیچ ردیفی به `accounting.coa_account_decision_links` اضافه یا ویرایش کند و نباید تابع `manual_journal_assert_canonical_account_evidence` در Migration 0059 یا read model/eligibilityهای 0050/0054/0058 را تغییر دهد. افزودن دو Owner Decision به `coa_decision_evidence` نیز به‌تنهایی مجوز حساب‌محور ایجاد نمی‌کند؛ هیچ account-specific legacy link، Manual ALLOW یا channel disposition جدیدی seed نمی‌شود.


## 6. آزمون‌های الزامی Implementation

1. **Baseline:** دقیقاً 81 Account usable، 110809 بدون AccountId/Definition؛ شمارش 49 کد Conflict مرتبط با Accountهای واقعی؛ candidateهای ثبت‌نشده بدون حساب‌سازی.
2. **Positive insert:** اتصال صحیح AccountId + AccountCode + current DefinitionVersion + Owner DecisionRef/Version و snapshot قابل خواندن.
3. **Version fail-closed:** DefinitionVersion اشتباه، ناموجود یا قدیمی؛ AccountId اشتباه برای کد موجود؛ Code/Id متقاطع؛ DecisionRef/Version غلط؛ تصمیم PROPOSAL_ONLY؛ ConflictId ناشناخته؛ همگی باید در DB رد شوند.
4. **Append-only:** UPDATE، DELETE و TRUNCATE روی evidence و Owner Decision ممنوع؛ تلاش نامعتبر هیچ ردیفی باقی نگذارد.
5. **Concurrency:** رقابت درج شاهد با append نسخه جدید AccountDefinition روی همان advisory lock؛ نه درج stale موفق شود و نه history قبلی تغییر کند. رقابت duplicate key نیز باید deterministic و بدون دو ردیف حل شود.
6. **Replay/Checksum:** اجرای fresh chain، replay از Migration Runner، refusal برای checksum تغییرکرده و عدم duplicate evidence.
7. **Rollback:** تزریق خطای postcondition پس از insert باید کل transaction Migration را rollback کند؛ هیچ decision/evidence نیمه‌کاره باقی نماند.
8. **No Canonical/Posting change:** snapshot قبل/بعد برای 81 AccountDefinition، 30-field Domain evidence، 12 Canonical feature، channel dispositions و Opening eligibility بدون تغییر؛ هر 39 Financial Event همچنان BLOCKED، Accepted Positive Posting Rules برابر صفر و Runtime Posting خاموش. تعداد ردیف‌های `coa_account_decision_links` ثابت می‌ماند؛ Migration 0059 Manual assertion باید برای این evidence جدید همچنان بدون ALLOW باقی بماند.
9. **Windows/Linux:** همه اثبات‌ها روی PostgreSQL 18 disposable در Linux و Windows، fresh install و upgrade مسیر اجرا شوند.
10. **Migration integrity:** MigrationResourceTests، یکتایی 0062/path/LogicalName، registry، SHA256SUMS و CI دقیقاً روی head نهایی.

## 7. مرزهای خارج از این رزرو

این رزرو مجوز هیچ‌یک از موارد زیر نیست:
- ایجاد یا تغییر Account، AccountId، Parent، AccountDefinition، EffectiveDate یا Canonical attribute؛
- ارتقای مقدار UNVERIFIED/UNRESOLVED/DESIGN_ONLY به VERIFIED؛
- تغییر Migrationهای 0037، 0042، 0054 یا 0057–0061؛ هرگونه insert/update در `coa_account_decision_links` یا تغییر guard شماره 0059؛
- seed کردن Manual ALLOW، Opening ALLOW، Accepted Posting Rule یا ACTIVE Source Validator؛
- تغییر 39 event BLOCKED، روشن‌کردن Runtime Posting یا ایجاد Journal/JournalLine/Receipt؛
- تغییر Inventory، Tax، Treasury، Sales، Purchasing یا سایر اسناد مبدأ؛
- grant، principal، credential، production/staging واقعی apply، Posting Release یا Go-Live.

## 8. وضعیت رزرو و ترتیب کار

- این سند و Issue #322 درخواست WG-0 هستند؛ در `main` تا ادغام PR رزرو، Migration 0062 همچنان PROPOSED می‌ماند.
- پس از approval مستقل `mrdeljoe4` و ادغام PR رزرو، شماره 0062 و مسیر دقیق آن canonical-reserved خواهند شد.
- سپس PR مستقل Implementation با SQL واقعی، seedهای منبع‌دار، triggerها، validatorها و PostgreSQL 18 Linux/Windows proofs ایجاد می‌شود.
- SQL فقط برای همین محدوده و در همان PR مجاز است؛ production apply و هر نوع Posting Release همچنان خارج از مجوز باقی می‌مانند.
