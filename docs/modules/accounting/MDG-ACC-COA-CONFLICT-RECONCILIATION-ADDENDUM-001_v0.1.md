# الحاقیه تطبیق تصمیم‌های COA مرحله اول با ماتریس 7B

| مشخصه | مقدار |
|---|---|
| شناسه | COA-STAGE1-CONFLICT-RECONCILIATION-ADDENDUM-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-30 |
| مرجع تصمیم | COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001 |
| تصمیم تکمیلی | COA-STAGE1-REMAINING-ACTIVATION-OWNER-001 |
| پیاده‌سازی اجرایی | CoaStage1ConflictResolutionCatalog و ماتریس 7B نسخه 2 |
| وضعیت | تناقض‌های وضعیت/عبارت در این محدوده اصلاح؛ Canonical و Posting همچنان مستقل و fail-closed |

## 1. هدف و دامنه

این الحاقیه برای هم‌ترازکردن بیان وضعیت تصمیم‌های مالک با ماتریس 7B، کاتالوگ Domain، تست‌ها و اسناد Cross-Audit است. این سند هیچ تصمیم مالی جدیدی ایجاد نمی‌کند و فقط تصمیم‌های ثبت‌شده در PR #320 را به فیلدهای رویدادی 7B متصل می‌کند.

نسخه قدیمی coa-7b-v1.json دست‌نخورده باقی می‌ماند؛ Migration 0047 هش دقیق آن را ثبت کرده است. فایل جاری طراحی/Domain coa-7b-v2.json است و با همان 39 رویداد و همان 31 فیلد، تصمیم‌های جدید را با lineage صریح ثبت می‌کند. این ارتقا به معنی اعمال تغییر در Migration 0047 یا ایجاد Migration جدید نیست.

## 2. مرزبندی وضعیت‌ها

سه مفهوم مستقل‌اند و نباید در اسناد یا کد به‌جای هم استفاده شوند:

1. **Lifecycle:** مقدار account_status=ACTIVE برای 81 حساب usable طبق Migration 0051.
2. **Canonical/Design:** کامل‌بودن صفات Canonical، یا پذیرفته‌شدن یک نقش صرفاً در سطح طراحی؛ ممکن است یک حساب ACTIVE ولی Canonical-blocked یا DESIGN_ONLY باشد.
3. **Posting:** مجازبودن ثبت دستی/خودکار؛ باید از evidence، کانال، رویداد، Rule و Source Validator جداگانه حاصل شود. هیچ تصمیم این الحاقیه چنین مجوزی صادر نمی‌کند.

در ماتریس جاری هیچ Candidate با disposition به معنی lifecycle INACTIVE یا INACTIVE_R1 باقی نمی‌ماند. محدودیت‌های R1، R2 و No Posting در ستون‌های مستقل حفظ می‌شوند.

## 3. تطبیق رویدادهای مشخص

| رویداد | حساب‌ها | بیان صحیح تصمیم | چیزی که هنوز مسدود است |
|---|---|---|---|
| FE-06 / FE-27 | 1109، 110701، 2109 | 1109 کنترل/تجمیع مالیات خرید؛ 110701 دارایی مالیات خرید قابل‌بازیافت پس از اثبات قانونی؛ 2109 کنترل مالیات خروجی | Tax Matrix، TaxMode مثبت، TaxLine identity، reclassification/reversal و تست عدم دوباره‌شماری |
| FE-13 | 4201–4203 | نقش‌های طراحی Sales Return، Other Revenue Reduction و Sales Discount پذیرفته شده‌اند؛ Contra Revenue/DEBIT صرفاً design-level است | Canonical همچنان DRAFT؛ ReasonCode و crosswalk رویداد/خط پذیرفته نشده؛ Posting BLOCKED |
| FE-16 | 620201 | چرخه‌عمر ACTIVE؛ محدودیت Canonical/No Posting تاریخی حفظ شده است | 620201 مسیر جایگزین کسری موجودی نیست؛ تطبیق و تسویه FE-16 باز است |
| FE-20 | 2102، 2114، 5103 | 2102 از نظر lifecycle ACTIVE ولی Canonical/No Posting؛ 2114 فقط DESIGN_ONLY برای خدمت پذیرفته‌شده با تعهد قابل اثبات؛ 5103 mapping unresolved | قرارداد مبدأ خدمت، counterpart مجاز، لحظه شناسایی و mapping هزینه؛ هیچ Journal یک‌طرفه مجاز نیست |
| FE-09 / FE-32 | 110807 | lifecycle ACTIVE؛ محدودیت Canonical/No Posting در R1 حفظ شده و حساب WIP عمومی/دارایی تعمیر نیست | FE-09 فقط با قرارداد مستقل منبع/رویداد؛ FE-32 در R2 باقی می‌ماند |
| FE-38 | 3101–3105، 3199 | نقش و سمت عادی 3101–3105 در سطح طراحی پذیرفته شده؛ 3199 کنترل موقت افتتاحیه است، نه حقوق مالکانه | نگاشت رویداد/خط، SourceEvent/Recognition، شواهد Canonical و تاریخ اثر، Owner/Party Subledger و کنترل‌های بستن/اصلاح |

## 4. تصمیم‌های مالیات — جایگزینی عبارت قدیمی

عبارت نسخه 0.1 سند MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001 در §2.3 که انتخاب بین 1109 و 110701 را حل‌نشده معرفی می‌کرد، با تصمیم تکمیلی PR #320 superseded شده است. نسخه مرجع اصلاح‌شده در MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md ثبت شده و نسخه 0.1 صرفاً برای تاریخچه حفظ می‌شود.

نقش‌های طراحی مشخص‌اند؛ اجرای مالیات هنوز مجاز نیست. TaxMode=0 در R1 به معنی توقف نرم‌افزاری همه TaxLineها و TaxPostingهاست، نه نرخ قانونی صفر، معافیت یا عدم شمول.

## 5. تصمیم‌های قدیمی وضعیت lifecycle — supersession

عبارت‌های قدیمی در MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002_v0.1.md که 110602، 110807، 2102، 2106، 620201، 6204 یا 6205 را از نظر lifecycle «غیرفعال» توصیف می‌کنند، به‌عنوان snapshot تاریخی باقی می‌مانند، اما وضعیت اجرایی جاری همهٔ 81 حساب usable با Migration 0051 تعیین می‌شود: `account_status=ACTIVE`؛ 110809 خارج از دامنه و PROHIBITED است. محدودیت‌های منبع/ماهیت یا Canonical/No Posting هر حساب جداگانه حفظ می‌شود. این ACTIVE بودن هیچ مجوز Canonical یا Posting ایجاد نمی‌کند.

همین تفکیک برای 110807، 6204 و 6205 برقرار است: ACTIVE از نظر lifecycle می‌تواند هم‌زمان با No Posting/Canonical restriction باشد. شناسه ممنوع 110809 و نامزدهای ایجادنشده 2115، 110301 و 620202 بدون تغییر و ممنوع باقی می‌مانند.

## 6. ماتریس و اعتبارسنجی

ماتریس 7B v2 باید همه این شروط را حفظ کند:

- دقیقاً 39 رویداد و 31 فیلد برای هر رویداد.
- دو خط Debit/Credit برای هر رویداد، اما هر دو BLOCKED، بدون AccountCode و بدون Candidate mapping.
- صفر Rule مثبت پذیرفته‌شده، Runtime Posting خاموش و Posting Release برابر NOT_GRANTED.
- همه AccountCandidateها با MappingSide=UNASSIGNED و PostingEligible=false.
- lineage صریح هر رویداد مربوط به دو تصمیم مالک.
- هیچ disposition چرخه‌عمر INACTIVE/INACTIVE_R1 برای حساب‌های تحت Migration 0051.

تست‌ها باید هم وضعیت طراحی پذیرفته‌شده را اثبات کنند و هم حفظ DRAFT/UNRESOLVED، No Posting، صفر Rule مثبت و fail-closed بودن هر 39 رویداد را.

## 7. کنترل‌های خارج از محدوده

این PR هیچ‌یک از موارد زیر را انجام نمی‌دهد:

- تکمیل یا VERIFIED کردن Canonical یک حساب؛
- تغییر AccountDefinition یا اجرای Migration؛
- ایجاد 2115، 110301، 620202، 7101 یا هر Candidate تأییدنشده؛
- ایجاد Rule مثبت، Source Validator یا Event Adapter؛
- آزادکردن Manual Journal یا Automatic Posting؛
- فعال‌کردن TaxMode مثبت، TaxLine یا e-invoice؛
- Posting Release، Production Apply یا Go-Live.

## 8. نسخه‌های جاری workpaper برای این supersession

- 7C: `WP06-P4H-7C-COA-RECONCILIATION-001 v0.5`؛ نسخه v0.4 snapshot تاریخی است.
- 7B closure: `MDG-WP06-7B-POSTING-RULE-CLOSURE-001 v0.3`؛ نسخه v0.2 snapshot تاریخی است.
- 7B active Domain matrix: `coa-7b-v2.json`؛ `coa-7b-v1.json` و Migration 0047 برای provenance تاریخی دست‌نخورده‌اند.
- Integrated current control snapshot: `MDG-WP06-7B-7C-7D-INTEGRATED-001 v0.7`؛ v0.6 برای تاریخچه نگهداری می‌شود.

## 9. پذیرش و شواهد

پذیرش این اصلاحیه منوط به Build و تست‌های Domain، اعتبارسنجی ماتریس 7B v2، حفظ آزمون تاریخی Migration 0047 روی v1، کنترل SHA256SUMS، اجرای gateهای Linux/Windows و بازبینی مستقل mrdeljoe4 روی head نهایی است. ادغام PR به‌تنهایی مجوز Posting یا تأیید مالی/مالیاتی محسوب نمی‌شود.
