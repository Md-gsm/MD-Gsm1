# MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001
## رجیستر تعیین تقدم اسناد، مالکیت داده و پذیرش فنی بین‌ماژولی

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001 |
| نسخه | 1.8 |
| تاریخ | 2026-12-03 |
| مرجع سیاستی | MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 |
| PR حامل شواهد | #92 |
| شاخه | security/o20-o21-final-closure |
| SHA مبنای شواهد CI پیش از این سند | eade8fb579cc0a49d5774b11b46baa509badd809 |
| SHA حامل بسته تصمیم و پذیرش v1.5 | f79c7e87845e9791fb1ac560849c6e4804337b48 |
| وضعیت IA-G1 | COMPLETE — BOUNDED DESIGN/CONTRACT OWNER ACCEPTANCE WITH CONDITIONS; NO RUNTIME AUTHORIZATION |
| g1Authorized | false |
| Runtime | NOT_AUTHORIZED |

---

## 1. حکم و محدوده

این successor، رجیستر v1.6 را پس از بازبینی نهایی متن تکمیل می‌کند. نسخه‌های v0.1 تا v1.6 بدون تغییر به‌عنوان سابقه نگهداری می‌شوند. هر جملهٔ §11، §12.2 و §13 در v1.5 که می‌گفت پذیرش Organization/Platform/AuditSecurity یا پاسخ‌گوی مجاز هنوز ثبت نشده، و جملهٔ §13 در v1.6 که IA-G1 را PARTIAL می‌خواند، snapshot پیش از تصمیم GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 بودند و در این successor superseded می‌شوند.

**IA-G1 در محدوده طراحی/قرارداد فعلی PR #92 تکمیل شد.** تصمیم عدم‌Grant کلیدهای Organization، پذیرش مشروط قراردادهای Organization/Platform/AuditSecurity و تعیین پاسخ‌گوی فنی مجاز در اسناد نسخه‌دار ثبت شده‌اند. شروط پیاده‌سازی، Resolver، migration، production، بازبینی مستقل و مجوز Runtime به Gateهای بعدی تعلق دارند و با بستن IA-G1 فعال نمی‌شوند.

دامنه این Gate فقط «تقدم و تعارض اسناد، تعیین مالکین داده و پذیرش قراردادهای فنی لازم برای مصرف IdentityAccess» است. موارد اجرایی بعدی مانند Seed، Resource Registry کامل، مهاجرت تولیدی، Endpointهای مدیریت حساب، Recovery، Bootstrap، Retention Adapter و فعال‌سازی Runtime به Gateهای مستقل خود تعلق دارند و نباید با این رجیستر زودتر مجاز شوند.

## 2. تقدم اسناد و موارد تاریخی

1. ماتریس سیاستی جاری Role/Permission/Scope/Approval/Session، سند v2.0 است. projection ماشین‌خوان، C# و تست‌ها باید با آن منطبق باشند؛ هیچ سند قدیمی نمی‌تواند کلید یا Grant خارج از v2.0 فعال کند.
2. ثبت فعال‌سازی v0.1 و رجیستر G1 v0.1 حفظ می‌شوند. این نسخه فقط وضعیت و یافته‌های شواهد را به‌روز می‌کند و تاریخچه را بازنویسی نمی‌کند.
3. خلاصه‌های Session در MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 §5.3، owner-decisions، open-items، ADR-0013 و قراردادهای Runtime قدیمی، فقط در قسمت متعارض Session تابع v2.0 و الحاقیه MDG-IDENTITYACCESS-MODULE-BASELINE-SESSION-SUPERSESSION-001 v0.1 هستند. مقادیر heartbeat و lease فنی، جایگزین ۱۵ دقیقه inactivity و ۱۲ ساعت absolute lifetime نیستند.
4. سند identityaccess-scope-data-owner-contract-fa مورخ 2026-11-06 و الحاقیه ممیزی 2026-11-07، در زمان خود درست ثبت کرده‌اند که مالک Branch/Warehouse در آن درخت قدیمی احراز نشده بود. آن نتیجه برای SHA قدیمی تاریخی است؛ بخش «مالک هنوز نامشخص» با شواهد فعلی Organization در بخش 3 این نسخه superseded می‌شود. الزامات fail-closed، Resolver authoritative، عدم اعتماد به شناسه Client و نبود مجوز Runtime همچنان برقرارند.
5. MDG-IDENTITYACCESS-STAGE-01-AUDIT-001 v0.1 روی SHA قدیمی 4fd4ef26b1356105b0197c683b00f4bb64727294 انجام شده است. این گزارش برای Gapهای پیاده‌سازی مفید است اما توصیف درخت فعلی یا جایگزین ممیزی exact-head جدید نیست. فایل‌های Domain/Application جدید Organization در شاخه فعلی، ادعای «هیچ فایل Organization وجود ندارد» در آن snapshot را برای وضعیت امروز منسوخ می‌کنند.
6. MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 پذیرش مرز API 1.2 را ثبت می‌کند؛ پذیرش آن به معنی پذیرش Namespace یا Role mapping سازمان، ترتیب قفل Platform یا اعتبار Session تا Commit نیست.
7. MDG-IDENTITYACCESS-IMPLEMENTATION-BASELINE-001 v1.0 و Activation Record v0.1، سیاست اجرایی و Gateهای v2.0 را تعریف می‌کنند. الحاقیه Session Supersession v0.1، تعارض خاص §5.3 در Module Baseline v1.2 را صریحاً حل می‌کند. هر status تاریخی Gate در اسناد قدیمی‌تر، تابع رجیستر exact-head جدید است.
8. identityaccess-g1-review-handoff-fa.md، identityaccess-security-review-g1-dossier-fa.md، identityaccess-five-open-items-fa.md و identityaccess-implementation-plan.md بسته‌های تاریخیِ review/implementation هستند که برخی به PRهای قبلی، SHAهای منقضی یا سیاست نشست قبل از v2.0 ارجاع می‌دهند. یافته‌های فنیِ هنوز حل‌نشده آن‌ها حذف نمی‌شود؛ اما متن متعارض Session و status قدیمی آن‌ها مرجع جاری نیست. review مستقل و تصمیم AUTHORIZE نهایی در IA-G7/گیت کلان فعال‌سازی پیگیری می‌شود، نه به‌عنوان معیار مستقل IA-G1.

## 3. تعیین مالک داده بر مبنای سورس فعلی

### 3.1 ماتریس مالکیت

| داده یا قابلیت | مالک دامنه‌ای جاری | شواهد فعلی | مرز و شکاف باقی‌مانده |
|---|---|---|---|
| Account، credential، session، role، permission و grant | IdentityAccess | MDG-IDENTITYACCESS-MODULE-BASELINE-001 v1.2 و ماژول IdentityAccess | مالکیت IdentityAccess پذیرفته شده؛ کلید و Role جدید سازمان هنوز نیازمند تصمیم صریح همین مالک است |
| Party identity/contact | Persons | قراردادهای Persons و مرزهای ماژول | Organization فقط PartyReference اختیاری نگه می‌دارد؛ Account به‌جای Party نیست |
| Employee، Employment، OrganizationUnit | Organization | src/Modules/Organization/Domain/README.md و OrganizationDomainModel.cs | مالکیت دامنه‌ای روشن؛ فهرست enumها و بعضی policy values هنوز نیازمند تصویب/تکمیل هستند |
| Branch و Warehouse master | Organization | Organization Domain README، مدل دامنه و IdentityAccess OrganizationScope fail-closed contract v0.1 | مالک دامنه‌ای روشن؛ IdentityAccess consumer-side fail-closed contract بسته است؛ persistence canonical، migration و resolver تولیدی هنوز پذیرفته/اثبات نشده‌اند |
| AccountBranchAssignment و AccountWarehouseAssignment | Organization | Organization Domain README، OrganizationDomainModel.cs و IdentityAccess OrganizationScope fail-closed contract v0.1 | مالک دامنه‌ای روشن؛ IdentityAccess تا source معتبر Allow نمی‌دهد؛ lifecycle پایدار، durable history، adapter، owner concurrence و resolver هنوز کامل/پذیرفته نشده‌اند |
| Technician-to-repair assignment و repair lifecycle | RepairOperations | src/Modules/RepairOperations/Contracts/README.md + IdentityAccess fail-closed contract v0.1 | مالک دامنه‌ای مشخص است؛ رفتار مصرف‌کننده در IdentityAccess با Deny/Unavailable نسخه‌دار و بسته شده؛ منبع runtime RepairOperations غایب و هرگونه Allow همچنان ممنوع است |
| Stock، movement، reservation و valuation | Inventory | قراردادها و طراحی‌های Inventory | Inventory مالک داده موجودی است؛ قفل و ترتیب مشترک با Organization/IdentityAccess هنوز پذیرش سراسری ندارد |
| Journal، JournalLine، GL، periods و Posting Rules | Accounting/Finance | قراردادهای Accounting/Finance و Platform–Inventory–IdentityAccess reconciliation | مالکیت مالی جدا از IdentityAccess و Inventory است؛ هر تراکنش مشترک نیازمند ترتیب مورد پذیرش مالکین است |
| Canonical audit ledger، stream order و hash chain | AuditSecurity | MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001 v1.0 | مالکیت canonical روشن؛ adoption ماژول‌های منبع و پذیرش Production API/Worker/ACK باز است |
| Global transaction/lock order | Platform با پذیرش مالکان هر منبع | Platform Lock-Order Registry v0.7 و Reconciliation v0.1 | نسخه‌های موجود candidate/proposal هستند؛ ترتیب هنجاری و سراسری پذیرفته نشده است |

### 3.2 تعیین تکلیف Branch/Warehouse

در شاخه فعلی، فایل‌های زیر موجودند:

- src/Modules/Organization/Domain/OrganizationDomainModel.cs
- src/Modules/Organization/Domain/README.md
- src/Modules/Organization/Application/OrganizationApplicationContracts.cs
- src/Modules/Organization/Application/README.md

مدل دامنه نوع‌های Branch، Warehouse، AccountBranchAssignment و AccountWarehouseAssignment را دارد. README ماژول نیز Organization را مالک masterهای شعبه/انبار و facts مربوط به assignment معرفی می‌کند. قرارداد Application، portهای مرزی Authorization، UnitOfWork و Repository را تعریف می‌کند.

این شواهد برای تعیین **مالک دامنه‌ای** کافی‌اند؛ اما وجود منبع ذخیره‌سازی canonical، schema، migration، API/Host composition، Repository/Resolver عملیاتی یا predicate قابل استفاده در queryهای واقعی را اثبات نمی‌کنند. سند MDG-ORGANIZATION-PERSISTENCE-ADAPTER-GATES-001 v0.1 نیز adapter پایدار، مجوز schema/WG-0 و پذیرش DBA/Platform/Security را باز نگه می‌دارد.

بنابراین:
- مالک دامنه‌ای Branch، Warehouse و دو نوع Assignment برابر Organization است.
- IdentityAccess فقط Principal و Grant/Permission را عرضه می‌کند و نباید Assignment را نگهداری یا از نقش Technician/Employee استنتاج کند.
- تا وجود منبع authoritative و Resolver مورد پذیرش، تصمیم Scope برای این منابع باید Deny/Unavailable باشد؛ هیچ Grant مبتنی بر داده Client، cache یا synthetic fixture مجاز نیست.
- این تعیین مالکیت، sign-off فنی Organization یا مجوز ساخت persistence/runtime نیست.

### 3.3 تعیین تکلیف Repair Assignment

قرارداد RepairOperations مالکیت مهارت، قابلیت، زمان‌بندی، assignment و چرخه تعمیر را به RepairOperations می‌دهد؛ هویت و Party تکنسین در Persons قرار دارد. همان README نبود runtime source-event contract را ثبت می‌کند. قرارداد MDG-IDENTITYACCESS-REPAIRASSIGNMENT-FAIL-CLOSED-CONTRACT-001 v0.1 مرز مصرف IdentityAccess را اکنون صریح و نسخه‌دار کرده است: نبود source/Resolver برابر Unavailable، نبود یا عدم‌انطباق assignment در منبع معتبر برابر Denied، و هیچ Allow از روی Role یا Client input صادر نمی‌شود. بنابراین شرط fail-closed قابل‌مصرف از سمت IdentityAccess بسته است؛ خود منبع authoritative و Resolver RepairOperations همچنان gated و غیرفعال‌اند.

## 4. دفتر پذیرش مالکان

| مالک پاسخ‌گو | آنچه اکنون ثبت شده | پذیرش/تصمیم لازم برای بستن IA-G1 | وضعیت |
|---|---|---|---|
| IdentityAccess | پذیرش مالک ماژول برای API 1.2 و تقدم سیاست نشست ثبت شده است؛ تصمیم محدودکننده IdentityAccess درباره عدم پذیرش قابلیت‌های پیشنهادی Organization در §12.4 این رجیستر صریح است | هیچ‌یک از هشت candidate key و هیچ Role grant سازمانی در وضعیت فعلی پذیرفته نمی‌شود؛ PermissionCatalog و role projection بدون تغییر می‌مانند و unknown-key fail-closed است. هر ماتریس فعال‌سازی آینده نیازمند سند/تصمیم مجزای IdentityAccess و concurrence سازمان است | CLOSED — CURRENT NO-GRANT / NO-NEW-KEY DISPOSITION |
| Organization | مالکیت داده در Organization Domain/Physical Design ثبت است؛ تصمیم رسمی `ACCEPT WITH CONDITIONS` توسط `Md-gsm` در ظرفیت Acting Cross-Module Technical Acceptance Respondent ثبت شده است | پذیرش طراحی شامل ownership split، lifecycle، Resource/RowScope، Warehouse rule، Product Owner path و قرارداد مصرف IdentityAccess؛ schema/adapter/resolver و WG-0 custody همچنان شرط Gateهای بعدی‌اند | ACCEPTED WITH CONDITIONS — DESIGN/CONTRACT ONLY |
| Platform | Registry v0.7 و IdentityAccess local participant v0.1؛ تصمیم `ACCEPT WITH CONDITIONS` توسط `Md-gsm` ثبت شده است | ترتیب scoped PR #92 برای receipt → IdentityAccess → approval → Branch → Warehouse → assignment → history → local Outbox پذیرفته شد. Finance/Accounting و Inventory در این تراکنش شرکت نمی‌کنند؛ deadline/lease margin، failure proofs و هر گسترش بین‌ماژولی شرط Release/Runtime است | ACCEPTED WITH CONDITIONS — SCOPED ORDER ONLY |
| AuditSecurity / Security | قرارداد Source Outbox v1.0 و implementation artifacts مرکزی موجودند؛ تصمیم `ACCEPT WITH CONDITIONS` توسط `Md-gsm` ثبت شده است | قرارداد canonical intent، source-local Outbox، at-least-once delivery، durable ACK، retry/quarantine/replay و worker least-privilege پذیرفته شد؛ source adoption، WG-0 migration، API/Worker production و Legal/Records coverage هنوز gated هستند | ACCEPTED WITH CONDITIONS — CONTRACT ONLY |
| RepairOperations | قرارداد ماژول Repair Assignment را مالکیت می‌دهد؛ قرارداد fail-closed مصرف‌کننده در IdentityAccess v0.1 منتشر شده است | منبع authoritative RepairOperations هنوز منتشر نشده؛ هیچ Allow صادر نمی‌شود و تغییر از fail-closed نیازمند قرارداد منبع و پذیرش جداگانه است | CLOSED — IA FAIL-CLOSED; SOURCE GATED |
| Inventory | مالک داده Inventory است؛ در تراکنش bounded Organization در PR #92 شرکت ندارد | هیچ write مشترک Organization+Inventory در این پذیرش مجاز نیست؛ ورود Inventory نیازمند successor ترتیب قفل و proofs مستقل است | EXCLUDED FROM CURRENT TX SCOPE |
| Finance/Accounting | مالک اسناد مالی و Posting Rules مستقل است؛ در تراکنش bounded Organization در PR #92 شرکت ندارد | هیچ write مشترک Organization+Finance/Accounting در این پذیرش مجاز نیست؛ هر integration مالی نیازمند successor ترتیب قفل و پذیرش‌های مالی/SoD است | EXCLUDED FROM CURRENT TX SCOPE |
| Product Owner Binding | سیاست مالکیت O20-E پذیرفته شده و طراحی binding v0.2 منتشر است | بررسی فنی IdentityAccess/Platform/Security، trust boundary، bootstrap/recovery و lifecycle؛ تا تکمیل آن پاسخ binding باید Unavailable باقی بماند | POLICY ACCEPTED / TECHNICAL OPEN |
| Cross-Module Technical Acceptance Respondent | `Md-gsm`، account ID `349556089`، با انتساب GOV-IDENTITYACCESS-OWNER-001 v0.2 | پاسخ‌گویی/امضای تصمیم‌های bounded Organization، Platform و AuditSecurity؛ بدون انتقال مالکیت داده یا اختیار Legal/DBA/Production | DESIGNATED — DECISIONS RECORDED |
| Independent Security/Architecture Reviewer | `mrdeljoe4` برای PR #92 درخواست شده است | Review رسمی روی SHA نهایی، ثبت Findings و disposition؛ برای IA-G7/merge لازم است و جای owner decision را نمی‌گیرد | NOT SUBMITTED — IA-G7

## 5. تصمیم‌های باز تعیین‌کننده

### 5.1 Organization permission namespace و command matrix

قرارداد Organization v2.2 candidate keyهایی مانند organization.branches.*، organization.warehouses.* و organization.assignments.* را صرفاً برای بررسی ثبت کرده است. این کلیدها در PermissionCatalog مصوب نیستند، seed/grant نشده‌اند و approved محسوب نمی‌شوند.

حکم جاری IdentityAccess در محدوده خود قطعی است: هیچ‌یک از کلیدهای candidate سازمان به‌عنوان PermissionKey canonical پذیرفته نمی‌شود و هیچ Role موجود Grant تازه نمی‌گیرد. بنابراین کاتالوگ جاری بدون تغییر می‌ماند و هر درخواست مبتنی بر کلید ناشناخته باید Denied/Unavailable شود. این حکم، تصمیم عدم‌فعال‌سازی است؛ نه پذیرش نام‌های candidate، نه command-to-key mapping و نه مجوز اجرای use case.

اگر در یک Change Request آینده قرار باشد هر capability سازمانی فعال شود، پیش از آن باید برای هر Command دقیقاً مشخص شود:
- PermissionKey یکتا و OperationClass؛
- Roleهای مجاز و ممنوع، با عدم استنتاج از نام Role؛
- Resource owner، Scope/RecordAccess و resolver authoritative؛
- Approval/SoD و Product Owner binding condition؛
- اثر کلید جدید بر دسترسی SuperAdmin که در catalog فعلی به تمام کلیدهای تعریف‌شده نگاشت می‌شود؛
- رفتار Denied/Unavailable و Audit.

هیچ کلید جدید، Role grant، Seed یا Permission اجرایی با این رجیستر ایجاد نمی‌شود.

### 5.2 Platform lock order و Session linearization

IdentityAccess guard واقعی در تراکنش caller، ردیف‌های Account/Session/Role/Membership/Grant/Permission مؤثر بر Allow را با FOR SHARE قفل می‌کند و تا پایان همان تراکنش نگه می‌دارد. PostgreSQL proof فعلی این رفتار local را اثبات می‌کند.

این رفتار به‌تنهایی global ordering یا اعتبار Session تا Commit را ثابت نمی‌کند. SQL زمان اعتبار lease را هنگام اجرای guard بررسی می‌کند؛ زمان دیواری تا Commit جلو می‌رود. باید صریحاً تعیین شود:
- نقطه linearization مجوز دقیقاً کجاست؛
- آیا validity در guard acquisition کافی است یا باید تا commit/finalization برقرار بماند؛
- maximum protected transaction duration، commit reserve و lease safety margin چقدر است؛
- ترتیب سراسری منابع مشترک بین ماژول‌ها چیست و چه کسی آن را می‌پذیرد.

عددهای عملیاتی باید از PostgreSQL 18 و محیط هدف اندازه‌گیری شوند؛ این رجیستر عدد جدیدی جعل نمی‌کند. تا پذیرش و تست این موارد، مصرف production برای mutationهای بین‌ماژولی مجاز نیست.

### 5.3 AuditSecurity و Outbox

در قرارداد AuditSecurity، ماژول منبع مالک Outbox محلی و AuditSecurity مالک ledger canonical است. ثبت intent و delivery اولیه باید با تغییر دامنه در تراکنش محلی atomic باشد؛ ارسال شبکه‌ای پس از commit و خارج از domain locks انجام می‌شود.

PostgreSQL fixtureها فقط bounded local behavior را اثبات می‌کنند. Production API/Worker، احراز هویت Worker، durable ACK قابل‌اعتبارسنجی، retry bounds، quarantine/replay، alert/runbook، retention و Legal Hold، و پذیرش source-moduleها هنوز بازند. وجود قرارداد یا PASS fixture به معنی فعال بودن delivery عملیاتی نیست.

## 6. شواهد exact-head در SHA مبنا

برای SHA مبنای پیش از این سند یعنی eade8fb579cc0a49d5774b11b46baa509badd809:

- MD-Gsm Persons Module Gates run 46666021350: هر 13 job موفق، شامل Linux PostgreSQL migrations/proofs و Windows PostgreSQL migrations.
- CodeQL run 46666021049: موفق.
- Windows Installer + API Service Integration run 46666021187: موفق.
- Project Charter Owner Gate runs 46666021520 و 46666115695: موفق.
- persons-spec-lint: کاتالوگ 62 permission پایه + owner-only audit.read، 9 Role کارمندی، unknown-key fail-closed و runtime gating را PASS کرد؛ checksum verifier نیز 1067 فایل tracked را با SHA256SUMS.txt منطبق اعلام کرد.
- Windows PostgreSQL run: 13 migration در اجرای اول اعمال شد و اجرای دوم 0 migration جدید گزارش کرد.
- Linux PostgreSQL log: proofهای bounded برای Organization assignment idempotency و deterministic lock order، UUIDv7، IdentityAccess live-session/linearization/transaction guard و O20-E local audit-outbox مرحله‌های موفق داشتند.

**مرز شواهد:** این نتایج، اجرای تست روی disposable PostgreSQL و exact SHA مبنا را اثبات می‌کنند؛ نه وجود production Organization persistence/Resolver، global lock order پذیرفته‌شده، production AuditSecurity delivery، owner concurrence یا G1. هر commit جدیدی که این سند را اضافه کند، SHA جدید می‌سازد و باید CI روی همان SHA دوباره سبز شود. نتیجه SHA مبنا به successor SHA منتقل نمی‌شود.

## 7. شروط بسته‌شدن IA-G1

- [x] تقدم سیاستی Permission/Role/Scope/Session با سند v2.0 تثبیت شده است.
- [x] مالکیت اصلی IdentityAccess و مرز API 1.2 در baseline ماژول ثبت شده است.
- [x] مالک دامنه‌ای Branch/Warehouse و account assignments از Organization Domain source قابل تعیین است.
- [x] مالک دامنه‌ای Repair Assignment در قرارداد RepairOperations قابل تعیین است.
- [x] Organization concurrence در سطح طراحی/قرارداد، با شروط صریح، توسط signatory مجاز ثبت شد.
- [x] قرارداد fail-closed مصرف IdentityAccess برای Branch/Warehouse/Assignment نسخه‌دار شد؛ source/Resolver و هرگونه Allow تا پذیرش Organization/Platform غیرفعال است.
- [x] موضع فعلی IdentityAccess ثبت شود: هیچ candidate key یا Role grant سازمانی پذیرفته/فعال نیست؛ PermissionCatalog بدون تغییر و unknown-key fail-closed باقی می‌ماند. هر ماتریس فعال‌سازی آتی به Change Request و پذیرش جداگانه نیاز دارد.
- [x] participant محلی IdentityAccess (بسته Account/Session/Membership/Role/Grant/Permission و قفل تا commit/rollback) نسخه‌دار شد.
- [x] Platform ترتیب هنجاریِ محدود به تراکنش Organization در PR #92 را با شروط مشخص پذیرفت؛ این تصمیم ERP-wide order یا Finance/Inventory integration نیست.
- [x] AuditSecurity Source Outbox v1.0 در سطح قرارداد با شروط Adoption/ACK/Operations پذیرفته شد؛ source adoption و production service همچنان gated است.
- [x] مرز IdentityAccess local append-only audit در برابر central AuditSecurity ledger نسخه‌دار شد؛ عدم Adoption/عدم ACK مرکزی صریح است و هیچ ادعای پوشش مرکزی نمی‌شود.
- [x] قرارداد fail-closed مصرف IdentityAccess برای RepairAssignment نسخه‌دار شد؛ source authoritative و Resolver RepairOperations تا پذیرش آینده غیرفعال می‌مانند.
- [x] تقدم و شروط پذیرش هر سه قرارداد در GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 ثبت شد؛ تعارض‌های اجرایی باقی‌مانده به Gateهای مستقل ارجاع شدند.
- [x] Finance/Accounting و Inventory صریحاً از تراکنش bounded فعلی PR #92 خارج شدند؛ هیچ writer مشترکی بدون successor پذیرفته‌شده مجاز نیست.
- [x] مسئول پاسخ‌گوی مجاز تعیین شد: `Md-gsm` به‌عنوان Acting Cross-Module Technical Acceptance Respondent؛ همان دو حساب موجود و بدون افزودن شخص/تیم.

تعیین مالک دامنه‌ای به معنی وجود schema، adapter، API یا Resolver نیست. سه تصمیم مالکانه در GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 فقط طراحی/قرارداد را می‌پذیرند؛ conditions آن‌ها برای IA-G3/IA-G6/WG-0 و Release باقی است. RepairOperations source همچنان غایب و Fail-Closed است. تأیید ضمنی از روی Domain class، test fixture یا CI ممنوع است.

**گیت‌های جداگانه IA-G7 / Merge:** بازبینی مستقل روی SHA نهایی، ثبت Findings، تصمیم AUTHORIZE و پذیرش release در IA-G1 شمرده نمی‌شوند؛ این موارد در Gate نهایی فعال‌سازی و قواعد merge PR #92 باقی می‌مانند.

## 8. محدودیت‌های غیرقابل‌تغییر

- g1Authorized=false باقی می‌ماند.
- Resource Registry تا زمان ارائه Owner/Resolver/contract/test پذیرفته‌شده خالی و non-runtime-authorized می‌ماند.
- همه runtimeEligibleها false باقی می‌مانند.
- هیچ DDL، Migration، Seed، DB Grant، production endpoint، worker identity، credential، binding table یا Runtime به‌وسیله این سند مجاز نمی‌شود.
- PR #92 باید Draft، open و unmerged باقی بماند تا تمام بسته‌های الزام‌آور PR، exact-head CI، پذیرش مالکین و Independent Review تکمیل شوند.
- این سند هیچ Gate دیگر را به‌صورت ضمنی نمی‌بندد.

## 9. نتیجه

**IA-G1 = COMPLETE — BOUNDED DESIGN/CONTRACT ACCEPTANCE WITH CONDITIONS.** سه تصمیم رسمی `ACCEPT WITH CONDITIONS` برای Organization، Platform و AuditSecurity ثبت شده‌اند؛ مسئول پاسخ‌گوی مجاز مشخص است؛ هشت Organization candidate key و هر Grant جدید همچنان غیرفعال‌اند. این نتیجه فقط Gate تقدم/تعارض/مالکیت/پذیرش قرارداد را می‌بندد؛ IA-G2 exact-head CI، IA-G3 Resource Registry/Resolver، IA-G4 metadata، IA-G5 Seed Plan، IA-G6 proofs و IA-G7 independent review/release authorization جداگانه باقی می‌مانند.

**No G1 authorization. No Runtime authorization. No merge authorization.**

## 10. انتساب مسئول پاسخ‌گو و تفکیک نقش‌ها

سند successor `MDG-IDENTITYACCESS-OWNER-ASSIGNMENT-001 v0.2` محدودیت دو حساب موجود را حفظ و ظرفیت Acting Cross-Module Technical Acceptance Respondent را به همان حساب `Md-gsm` (GitHub ID `349556089`) اضافه می‌کند. این حساب در مخزن Admin است. این مسئولیت فقط امضای پاسخ‌های bounded برای Organization، Platform و AuditSecurity در PR #92 است؛ مالکیت داده، اختیار DBA/Legal/Records، مجوز تولید یا نقش مستقل Platform/AuditSecurity ایجاد نمی‌کند.

`mrdeljoe4` با دسترسی Write همچنان تنها Independent Security/Architecture Reviewer درخواست‌شده است. review مستقل exact-SHA هنوز ثبت نشده و در IA-G7 باقی می‌ماند. CODEOWNERS همان دو حساب را نشان می‌دهد و WG Team جدیدی provision نشده است. هیچ تغییر در Charter قفل‌شده ایجاد نشده است.

## 11. تفکیک Gateها

IA-G1 طبق جدول Gateهای سند MDG-IDENTITYACCESS-IMPLEMENTATION-BASELINE-001 v1.0 فقط به تقدم اسناد، تعیین تعارض‌ها، و تعیین تکلیف قراردادهای فنی و مالکین داده مربوط است. پیاده‌سازی Resolver و Resource Registry کامل در IA-G3، نهایی‌سازی metadata در IA-G4، Seed Plan در IA-G5، آزمون‌های اثباتی از جمله Session/Scope/SoD/Audit در IA-G6، و review مستقل و مجوز Runtime در IA-G7/گیت کلان Go-Live قرار دارند.

تصمیم‌های رسمی ACCEPT WITH CONDITIONS برای Organization، Platform و AuditSecurity و انتساب پاسخ‌گوی مجاز در GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 ثبت شده‌اند. CI سبز یا review مستقل جایگزین این امضاها نیست؛ و این امضاها نیز جایگزین CI، implementation proofs یا independent review نمی‌شوند. IA-G1 در محدوده طراحی/قرارداد بسته است؛ IA-G2 و IA-G3 تا IA-G7 همچنان مستقل‌اند.

## 12. تقدم Scope اجرایی PR #92 بر محدودیت زمانی Organization design

تقدم Session v2.0 بر §5.3 سند Module Baseline v1.2 با الحاقیه مستقل تعیین تکلیف شد. سند انتساب v0.2 همان دو حساب موجود را حفظ و Md-gsm را به‌عنوان Acting Cross-Module Technical Acceptance Respondent برای پاسخ‌های bounded تعیین کرد. mrdeljoe4 مستقل باقی ماند. سه پذیرش مشروط ثبت شدند؛ هیچ شخص/تیم جدید، مجوز Runtime یا waiver برای review ایجاد نشد.

**IA-G1 = COMPLETE — BOUNDED DESIGN/CONTRACT ACCEPTANCE WITH CONDITIONS.**

**No G1 authorization. No Runtime authorization. No merge authorization.**

## 12.1 سندهای متعارض

سند MDG-SECURITY-PR92-SCOPE-AND-ACCEPTANCE-BOUNDARY-001 v1.3 در §1 و §2 یک دستور صریح Product Owner را ثبت می‌کند: هر پنج بسته باید داخل PR #92 پیاده‌سازی، یکپارچه، آزمون، مستندسازی و تحویل شوند؛ پیاده‌سازی واقعی ماژول Organization و adapterهای واقعی جزو دامنه است و به‌علت باز بودن Gate نباید به PR آینده منتقل شود.

در مقابل، سند MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001 v1.5 §6 می‌گوید ماژول Organization و production UnitOfWork بعد از G1 هستند و کار قبل از G1 به مرور قرارداد، پذیرش مالک، پذیرش Platform و proofهای disposable محدود است. این عبارت اگر به‌عنوان منع هرگونه پیاده‌سازی source در PR #92 خوانده شود، با Scope v1.3 تعارض مستقیم دارد.

## 12.2 حکم تقدم محدود

برای جلوگیری از توقف یا انتقال دامنهٔ مصوب، تقدم زیر ثبت می‌شود:

1. **برای دامنهٔ تحویل کد و آزمون داخل PR #92، Scope v1.3 حاکم است.** ایجاد و تکمیل Contracts/Domain/Application/Infrastructure adapters، handlerها، registration، یکپارچه‌سازی‌های مجاز و تست‌هایی که به implementation واقعی متصل‌اند، در همین PR الزامی‌اند. این دستور خاص و صریح، عبارت کلی «پیش از G1 هیچ ماژول Organization پیاده‌سازی نشود» در §6 سند Organization design v1.5 را فقط در حد ممنوعیت source implementation داخل PR #92 supersede می‌کند.
2. **برای مجوز عملیات واقعی و Production، محدودیت‌های Organization design v1.5 و SQL Authorization Boundary v1.0 همچنان حاکم‌اند.** این تقدم هیچ G1، production route/consumer، live UnitOfWork، production DDL، migration، role/LOGIN/grant، seed، credential، endpoint یا Go-Live صادر نمی‌کند.
3. **وابستگی‌های schema صریحاً gated می‌مانند.** Scope v1.3 §2.5 و SQL Authorization Boundary v1.0 §§3-4 مقرر می‌کنند اگر adapter واقعی به SQL/DDL نیاز دارد که رزرو/اجازه ندارد، dependency دقیق باید ثبت و به WG-0 ارجاع شود؛ نه اینکه migration فرضی، slot آزادِ حدسی، ad-hoc SQL یا fixture به‌جای implementation واقعی استفاده شود. این قسمت تا پذیرش physical contract و WG-0 reservation/authorization قابل قبول نیست و باید در Definition of Done PR #92 به‌عنوان blocker مستند بماند.
4. Proofهای disposable فقط آزمون رفتارِ منبع/adapter هستند؛ نه canonical production schema، نه production consumer و نه جایگزین source implementation. هیچ گزارش CI نباید آن‌ها را deployment evidence معرفی کند.
5. این حکم فقط تضاد «زمان پیاده‌سازی کد در همین PR» را حل می‌کند. مالکیت داده، مرز aggregate، permission AND assignment composition، ثبت تاریخچه، Hold/Retention، idempotency، approval/SoD، transaction atomicity، global lock order و failure behavior همچنان تابع پذیرش فنی و گیت‌های مربوط‌اند.

## 12.3 ماتریس اجرایی/مجوزی حاصل

| موضوع | داخل PR #92 | مجوز Production |
|---|---|---|
| Organization Contracts/Domain/Application | الزامی | از این ثبت مجوز production نمی‌گیرد |
| handlerها، policy، history و approval orchestration | الزامی؛ مطابق پنج‌بسته Scope | production use تا پذیرش‌های لازم ممنوع |
| adapter و registration واقعی | الزامی؛ وابستگی schema باید واقعی و مستند باشد | بدون schema/ACL/physical acceptance مجاز نیست |
| PostgreSQL disposable tests | الزامی و مکمل implementation واقعی | deployment evidence نیست |
| migration/DDL/schema رزرو‌نشده | ممنوع؛ dependency ثبت و به WG-0 ارجاع شود | ممنوع |
| PermissionCatalog سازمان و role grants | تا تصویب ماتریس کلیدها/نقش‌ها بدون تغییر؛ unknown key fail-closed | ممنوع |
| production route/consumer و G1 | خارج از مجوز این PR | مستقل و هنوز NOT GRANTED |

## 12.4 حکم موقت هشت capability پیشنهادی Organization

بر مبنای Issue #136، هشت نام candidate عبارت‌اند از:
- organization.assignment.manage
- organization.assignment.approve
- organization.history.read
- organization.legal_hold.request
- organization.legal_hold.approve
- organization.legal_hold.release
- organization.legal_hold.read
- organization.retention.evidence.read

این‌ها همچنان صرفاً واژگان پیشنهادی و **NOT ACTIVE / NOT ACCEPTED AS CATALOG KEYS** هستند. به‌عنوان تصمیم ایمن و محدودکنندهٔ مالک IdentityAccess، در این مرحله هیچ‌یک به PermissionCatalog وارد نمی‌شود، هیچ Role موجود (از جمله super_admin) هیچ Grant جدیدی دریافت نمی‌کند، scope/wildcard ساخته نمی‌شود، و تمام درخواست‌های دارای این کلیدها تا تصویب ماتریس دقیق از Organization و IdentityAccess باید Denied/Unavailable بمانند. این عدم‌فعال‌سازی، پذیرش نام‌ها، command mapping یا نقش‌ها محسوب نمی‌شود و جای ماتریس نهایی Issue #136 را نمی‌گیرد.

افزودن هر کلید آینده باید برای هر هشت capability تصمیم صریح درباره canonical key، معنای command، description، scope type/resolver، هر Role موجود یا no-grant، SuperAdmin impact، SoD، approval، Audit و آزمون مثبت/منفی داشته باشد. به‌خصوص Hold approve/release تا تعیین مرجع قانونی/حقوقی و پذیرش مستقل آن هیچ Role عملیاتی نمی‌گیرد. انقضای Retention مجوز حذف نیست.

## 12.5 حدود authority انسانی و پذیرش فنی

انتساب v0.2 اکنون `Md-gsm` را در ظرفیت Project Owner و Acting Cross-Module Technical Acceptance Respondent برای پاسخ‌های bounded این سه قرارداد معرفی می‌کند. این پاسخ‌گویی، module data ownership را منتقل نمی‌کند؛ Organization همچنان مالک Branch/Warehouse/assignment است، Platform مالک پروتکل تراکنش، و AuditSecurity مالک Ledger مرکزی است. `mrdeljoe4` فقط بازبین مستقل باقی می‌ماند.

تصمیم‌های `ACCEPT WITH CONDITIONS` و شروط هرکدام در GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 با نسخه و blob SHA ثبت شده‌اند. هیچ شخص یا تیم جدید و هیچ تغییری در Charter ایجاد نشده است.

## 12.6 تفکیک گیت

این رجیستر، تقدم اسناد را برای scope اجرای PR #92 تثبیت می‌کند؛ اما خود به‌تنهایی مالکیت و پذیرش فنی بین‌ماژولی را جعل نمی‌کند. IA-G3 Resource Registry/Resolver، IA-G4 metadata، IA-G5 Seed Plan و IA-G6 runtime/security proofs همچنان Gateهای جداگانه‌اند. IA-G7 independent review و تصمیم رسمی G1/Runtime نیز جداگانه باقی می‌ماند.

## 13. تقدم محدود بر snapshot آمادگی O20-E v4.5

تعارض بین Owner-directed Scope v1.3 و زمان‌بندی Organization design v1.5 با تقدم محدود source delivery در PR #92 حل شد؛ محدودیت Production/SQL/Permission محفوظ ماند. در تصمیم GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1، Organization، Platform و AuditSecurity در مرز طراحی/قرارداد با شروط صریح پذیرفته شدند و پاسخ‌گوی مجاز Md-gsm تعیین شد. شرط‌های فیزیکی/عملیاتی همچنان بازند.

**IA-G1 = COMPLETE — BOUNDED DESIGN/CONTRACT ACCEPTANCE WITH CONDITIONS.** شروط schema/WG-0، Resolver/adapters، source Outbox adoption، legal classification، proofs و independent review به Gateهای مستقل ارجاع شده‌اند.

**No G1 authorization. No Runtime authorization. No merge authorization.**

## 13.1 snapshot تاریخی

سند MDG-SECURITY-O20E-G1-READINESS-REVIEW-001 v4.5 در §3 می‌گوید در codebase هنوز Organization module یا Organization UnitOfWork اجرایی وجود ندارد و شاخه source/test نباید پیش از G1 آن را ایجاد کند. همان سند در §9 وضعیت exact-head قدیمی PR #92 روی SHA b323b017413c601635c54f5a13c61768a862593b را گزارش می‌کند؛ بنابراین گزارش 17/17 PASS و هر گزارهٔ وضعیت درخت آن، snapshot همان SHA است و current-head evidence محسوب نمی‌شود.

## 13.2 شواهد جدیدتر در شاخه PR #92

در شاخه فعلی، این source artifacts وجود دارند:
- src/Modules/Organization/Domain/OrganizationDomainModel.cs
- src/Modules/Organization/Domain/README.md
- src/Modules/Organization/Application/OrganizationApplicationContracts.cs
- src/Modules/Organization/Application/README.md

سند MDG-ORGANIZATION-PERSISTENCE-ADAPTER-GATES-001 v0.1 نیز صریحاً ثبت می‌کند که Application path/orchestration و تست‌ها اضافه شده‌اند، اما PostgreSQL adapters پایدار History، Legal Hold و Retention به علت نبود physical schema پذیرفته‌شده، Migration reservation و owner gates هنوز مجاز/کامل نیستند. این منبع برای status فعلی adapterها از snapshot قدیمی v4.5 جدیدتر و دقیق‌تر است.

## 13.3 مرز supersession

1. عبارت v4.5 مبنی بر «عدم وجود هرگونه Organization module/source» فقط از نظر نبود source درختی superseded است؛ source فعلی Domain/Application وجود دارد.
2. این supersession به معنی وجود production Organization UnitOfWork، production Host consumer، persistence canonical، migration/schema، adapter پایدار، resolver عملیاتی یا مجوز production نیست؛ هیچ‌یک به‌وسیله این ثبت اثبات نمی‌شود.
3. عبارت v4.5 دربارهٔ «عدم مجوز Organization G1/production» و وضعیت O20-E باز، همچنان معتبر است.
4. قاعده زمانی/دامنه‌ای برای source delivery داخل PR #92 تابع Scope v1.3 و حکم محدود §12 همین رجیستر است. محدودیت Production، SQL authorization boundary و گیت‌های owner/Platform/legal همچنان لازم‌الاجرا هستند.
5. CI تاریخی v4.5 به SHA تاریخی b323... محدود است. برای current branch فقط نتیجه runهای همان exact HEAD معتبر است.

## 13.4 نتیجه status

وضعیت فعلی را باید این‌گونه بیان کرد: «Organization Domain و Application source وجود دارد؛ application orchestration/retention path و disposable proofs بخشی از شواهد هستند؛ persistence adapterهای durable و production UnitOfWork/consumer هنوز blocked/not accepted هستند.» نه عبارت «هیچ ماژولی وجود ندارد» دقیق است و نه عبارت «Organization integration کامل و تولیدی است».

## 14. نتیجه نسخه 1.7

تقدم Scope v1.3 برای source delivery داخل PR #92 حفظ شد. snapshot قدیمی O20-E v4.5 با source فعلی تطبیق داده شد. سه پذیرش رسمی ACCEPT WITH CONDITIONS و مسئول پاسخ‌گوی مجاز در GOV-CROSS-MODULE-OWNER-ACCEPTANCE-001 v0.1 ثبت شده‌اند. Finance/Accounting و Inventory از تراکنش bounded فعلی خارج‌اند؛ هرگونه enlistment آینده نیازمند successor ترتیب قفل و proofs مستقل است. Production UnitOfWork، durable adapters، schema/SQL authorization، source Outbox adoption و Legal/Records authority همچنان gated هستند.

**IA-G1 = COMPLETE — bounded design/contract owner acceptance with conditions.** امضای مجاز برای پاسخ‌های بین‌ماژولی تعیین و سه پذیرش مشروط ثبت شده‌اند. هشت Organization candidate key و هر Grant جدید غیرفعال می‌مانند؛ منبع RepairOperations، Organization persistence/Resolver، IdentityAccess Outbox adoption، Legal/Records authority و اجرای global cross-module proofs همچنان Gateهای جداگانه هستند.

**No G1 authorization. No Runtime authorization. No merge authorization.**

**END — MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001 v1.7**


---

## 15. Current implementation reconciliation — 2026-12-03

This section supersedes only predecessor implementation-status statements that say Organization has no durable History/Legal Hold/Retention adapters or that these adapters remain unimplemented. Historical acceptance decisions and non-authorizations remain unchanged.

- IA-G1 remains COMPLETE only for bounded design/contract owner acceptance with conditions. `g1Authorized=false`; Runtime is NOT_AUTHORIZED.
- Product Owner remains the sole final project acceptance authority; no separate Product Owner is inferred for Catalog/Pricing/Inventory/Sales/Purchasing/Treasury. `mrdeljoe4` remains independent reviewer only.
- Migration 0018 is implemented within its canonical reserved scope and is DISPOSABLE VERIFIED — FINAL INDEPENDENT REVIEW PENDING.
- Organization now contains Domain/Application/Infrastructure source, PostgreSQL UoW, History Writer/Reader, Legal Hold Store and Retention Evidence Reader. Linux and Windows PostgreSQL 18 tests pass on `955138787b7acb0c6a9b16c59acb6381ca2c11cd` for commit/rollback atomicity, Hold decision chain/idempotency/concurrency, exact-resource Retention evidence and fail-closed behavior.
- These adapters remain unregistered in API Host; no production Organization consumer or Runtime is established.

**Separate gates:** IA-G3 full R1 Resolver/RecordAccess coverage; Migrations 0019/0020; Platform.settings and AuditSecurity central resources; source-module Outbox and durable ACK/Worker Host; O-46 binding; Legal/Records authority and record-class evidence; independent exact-SHA review; and a distinct final G1 authorization.

**Disposition:** bounded IA-G1 contract acceptance remains complete with conditions; IA-G3 is PARTIAL. No G1, Runtime, merge or Go-Live authorization is granted.

**Version control:** the full predecessor is preserved in the timestamped `backups/` archive. This is a status-report successor only and does not expand any owner decision, migration reservation, SQL authorization, Runtime permission or release gate.
