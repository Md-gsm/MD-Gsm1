# MDG-ACC-CONFLICT-REGISTRY-001
## Accounting Conflict Registry — Stage 1 & Stage 2 Consolidated Audit

| Field | Value |
|---|---|
| Version | 0.1 |
| Classification | CONTROLLED AUDIT REGISTER / EXECUTABLE TRACEABILITY |
| Baseline branch | `main` |
| Baseline commit | `c261b6a681ce73fc21168e249f152cfefeaeaf3d` |
| Scope | Domain, Application, Contracts, Infrastructure, Migrations, COA, 7B, 7C, 7D, Finance 7D, PostgreSQL and cross-module acceptance |
| Authority | Architecture v3.0.4; explicit Owner decisions; current source catalogs and exact migration evidence |
| Registry rule | Decision text is not copied into a second editable source: exact accepted disposition is the Domain catalog entry identified below. This Registry records its source crosswalk, affected surfaces, required remediation, proof and current status. |
| Safety | This Registry does not grant Posting, account creation, Canonical promotion, tax activation, production migration or Go-Live. |

## 1. Audit conclusion

Stage 1 is **source inventory complete for the controlled source set listed in §2**, but closure remains conditional on all Registry records being validated by the executable validator and on any newly discovered source being added before the registry is accepted. Stage 2 is the canonical record for every known conflict and blocker. A record marked POLICY_RESOLVED is not treated as technically fixed. A conflict is closed only when its required code/data/test proof is present and passes on the exact PR head.

The two Domain catalogs currently contribute **33 ConflictIds** (21 primary + 12 supplemental). This is not a claim that only 33 issues exist: Issues #330, #331 and #332 and cross-workpaper supersession findings are added as separate records below.

## 2. Source coverage inventory

| Layer | Current controlling source(s) inspected | Audit finding / coverage |
|---|---|---|
| Domain | `CoaStage1ConflictResolution.cs`; `CoaStage1RemainingActivationDecisionCatalog.cs`; 7B v2 JSON | 33 policy/decision records; all source catalog IDs are required to match Registry exactly. 39 events remain blocked. |
| Application | `ChartOfAccountsQueryService.cs`; `AccountClassVocabularyService.cs`; `GenericPostingWriter.cs`; `PostingPreflightService.cs`; Finance 7D runner | Read/query and opening-only paths exist; no general positive FE posting authority. AccountClass reader reads approved projection only; vocabulary currently empty. |
| Contracts | `ChartOfAccountsContracts.cs`; `AccountClassVocabularyContracts.cs`; 7B required-fields contract | Tax ownership mismatch is explicitly tracked as #331; AccountClass controlled vocabulary and field binding implemented, but no approved class rows exist. |
| Infrastructure | `PostgresChartOfAccountsQueryStore.cs`; `PostgresAccountClassVocabularyQueryStore.cs`; `PostgresGenericPostingPersistenceStore.cs`; Accounting PostgreSQL registration | AccountClass projection is least-privilege read-only. General Posting and cross-module source adapters are not established for all FE. |
| Migrations | 0037, 0045, 0046, 0051, 0054, 0058–0064; migration sequence registry | 0062, 0063, 0064 are merged and disposable-only. 0064 field bindings do not promote DESIGN_ONLY/BLOCKED to VERIFIED. No production apply. |
| COA | COA v1.2 master; v1.5 supplement; 7C v0.5; Domain Canonical 81×30 | 7C source reconciliation scope is 78 identifiers (including prohibited 110809); database usable-account baseline is 81. The scope difference is explainable by four structural headers and exclusion of 110809 from usable accounts; per-account source crosswalk remains incomplete. |
| 7B | `coa-7b-v2.json`; closure v0.3; integrated workpaper v0.7 | 39/39 policy dispositions; 31 fields per event; 0 accepted positive Posting Rules; all 39 remain BLOCKED. |
| 7C | `WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md` | 78 source identifiers; Canonical attribute reconciliation remains partial/open; implementation/test evidence not fully verified. |
| 7D | `WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md` | 67 controlled Test IDs (39 FE + 16 COA + 12 shared); an ID is not a PASS. |
| Finance 7D | `run_finance_7d_acceptance.py`; issue #332; current acceptance artifacts | Latest recorded outcome: 67 IDs, 63 PASS, 4 BLOCKED, 0 FAIL. Four cross-module runtime blockers remain. |
| PostgreSQL | proofs and validators for 0062, 0063, 0064; 0050/0053/0058/0059 proofs | Disposable PostgreSQL 18 evidence is pinned per migration. It is not production evidence and does not prove full live Sales/Purchasing/Inventory atomicity. |
| Cross-module | issue #332; Sales/Purchasing/Inventory source proposals and current contracts | Atomic source-to-ledger, stock valuation, refund posting and active IMEI uniqueness remain blocked. |
| Owner / Architecture | Architecture v3.0.4; Owner decision refs below; issues #330–332 | Policy dispositions exist for 33 COA conflicts; AccountClass vocabulary and tax-property ownership still have explicit unresolved scope. |

## 3. Registry semantics

- **Policy resolved**: owner policy/role is recorded; technical implementation, canonical evidence or runtime proof may still be open.
- **Design accepted**: design role is accepted; no automatic Canonical or Posting promotion.
- **Partially resolved**: part of the role is resolved; one or more material contract/data/test blockers remain.
- **Candidate not created**: no AccountId/definition/seed is allowed until a separate decision and proof.
- **Prohibited**: identifier cannot be created or used.
- **Superseded**: historical finding remains immutable; current successor controls.
- **Open external dependency**: a cross-module or field-ownership issue is not closed by COA catalog entries.

## 4. Conflict records — Domain catalog (33 records)

### COA-110701-TAX-ROLE

- **حساب/رویداد مرتبط:** 110701؛ موضوع: 110701 — تعارض عنوان پیش‌پرداخت تأمین‌کننده با نقش مالیات خرید قابل استرداد
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — OWN-7C-043, WP06-7C-v0.4, WP06-7B-v0.2, COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-110701-TAX-ROLE` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** ثبت نسخه جدید عنوان فارسی/انگلیسی با زنجیره شواهد و حفظ تاریخچه عنوان قبلی.؛ تعیین TaxMode، TaxTreatment، TaxModeConstraint و تاریخ اثر فقط با Tax Matrix معتبر و تاریخ‌دار.؛ تکمیل crosswalk دوطرفه FE-06/FE-27 و آزمون‌های مالیات ورودی؛ تا آن زمان Posting مسدود است.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: OWN-7C-043; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-6104-LANDED-COST

- **حساب/رویداد مرتبط:** 6104, 110801؛ موضوع: 6104 — مرزبندی هزینه اداری/عمومی با هزینه تکمیلی خرید
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7B-v0.2, WP06-7B-7C-7D-INTEGRATED-v0.6, OWN-7C-043.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-6104-LANDED-COST` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل سیاست مصوب تفکیک حمل، بیمه، گمرک و سایر هزینه‌ها بر اساس ماهیت اقتصادی.؛ تعیین مبنای تخصیص، شناسه Cost Layer، گردکردن و جلوگیری از سرمایه‌ای‌سازی تکراری.؛ تکمیل FE-15، پیوند خرید/رسید/فاکتور و آزمون‌های سرمایه‌ای‌سازی در برابر شناسایی هزینه.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; docs/finance/workpapers/p4h/integration/MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md; OWN-7C-043.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CHEQUE-LIFECYCLE

- **حساب/رویداد مرتبط:** 110401, 110402, 110403, 110404؛ موضوع: 110401–110404 — نقش‌های چرخه چک
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — OWN-7C-004-R1, WP06-7C-v0.4, WP06-7B-v0.2, Migration-0045-FE-14.
- **تصمیم معتبر:** وضعیت `RoleResolvedLifecycleBlocked` — نقش حل‌شده؛ چرخه عمر/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CHEQUE-LIFECYCLE` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تطبیق نسخه عنوان/صفات منبع با نقش‌های مصوب و تعریف Subledger و تاریخچه وضعیت.؛ تعریف transitionهای مجاز، مدارک بانک/وصول/برگشت و کنترل انتقال یکتا.؛ تکمیل FE-14 و آزمون عدم دوباره‌شماری و بازسازی یک‌باره دریافتنی؛ Posting فعلاً مسدود است.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: OWN-7C-004-R1; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; Migration-0045-FE-14.
- **Migrationهای متأثر/مرجع:** `0045-FE-14`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `RoleResolvedLifecycleBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-TAX-CONTROL-110701-1109-2109

- **حساب/رویداد مرتبط:** 110701, 1109, 2109؛ موضوع: 110701 / 1109 / 2109 — قرارداد کنترل مالیات ورودی و خروجی
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, OWN-7C-043, Migration-0042.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-TAX-CONTROL-110701-1109-2109` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار، TaxMode و TaxTreatment هر حساب و هر رویداد با منبع قانونی و تاریخ اثر معتبر.؛ پیاده‌سازی TaxLine identity و reclassification نسخه‌دار 1109→110701 فقط پس از اثبات قابلیت بازیافت؛ همراه برگشت و idempotency.؛ اثبات عدم دوباره‌شماری در Tax Subledger، خرید، فروش، اظهارنامه و برگشت؛ TaxMode=0 باید همه Tax Lineها و TaxPostingها را ببندد.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; OWN-7C-043; Migration-0042.
- **Migrationهای متأثر/مرجع:** `0042`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-INVENTORY-TRADEIN-BOUNDARY

- **حساب/رویداد مرتبط:** 110801, 110802, 110803, 110804, 110805, 110806, 2111؛ موضوع: 110801–110806 / 110803 / 2111 — کنترل GL موجودی و Trade-In
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, WP06-7D-v0.2, Migration-0046.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-INVENTORY-TRADEIN-BOUNDARY` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل قرارداد Inventory Subledger، مالک داده و ابعاد لازم برای هر دسته.؛ تکمیل TradeInId و پیوند دو سند مستقل موجودی و بدهی، با رسید/پذیرش و مدرک مالکیت.؛ آزمون اتمیک بودن موجودی و دفترکل، ارزش‌گذاری، برگشت، شکست جزئی و جلوگیری از تهاتر 110803/2111.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md; Migration-0046.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-INVENTORY-SHORTAGE-SUSPENSE

- **حساب/رویداد مرتبط:** 110808, 620201, 2113, 610801؛ موضوع: 110808 / 620201 / 2113 / 610801 — کسری و مازاد شمارش
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, OWN-7C-043, Migration-0045-FE-16.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-INVENTORY-SHORTAGE-SUSPENSE` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل مالکیت مانده، مدارک شمارش و بازشماری، تأیید مستقل و قاعده رفع تعلیق.؛ تفکیک زیان قطعی از اختلاف تعلیقی و جلوگیری از شناسایی هم‌زمان در 110808 و 610801.؛ تکمیل FE-16 و آزمون‌های مثبت/منفی، aging و clearing.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; OWN-7C-043; Migration-0045-FE-16.
- **Migrationهای متأثر/مرجع:** `0045-FE-16`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-UNALLOCATED-IN-OUT-SEPARATION

- **حساب/رویداد مرتبط:** 110703, 2107؛ موضوع: 110703 در برابر 2107 — پرداخت خروجی و دریافت ورودی تخصیص‌نیافته
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, WP06-7B-v0.2.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-UNALLOCATED-IN-OUT-SEPARATION` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل source document، مالک جریان، ابعاد تخصیص، aging و trigger تخصیص/برگشت هر دو سمت.؛ تکمیل FE-03/04/05 و FE-12 و آزمون عدم netting و تخصیص/برگشت تکراری.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CASH-IN-TRANSIT-VS-PSP

- **حساب/رویداد مرتبط:** 1110, 110302؛ موضوع: 1110 در برابر 110302 — وجه نقد فیزیکی در راه و clearing PSP
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, Migration-0046.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CASH-IN-TRANSIT-VS-PSP` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل persistence منابع PSP و بانک، شناسه‌های Provider/Settlement/Transfer و سمت تسویه.؛ تکمیل تطبیق سه‌طرفه، کارمزد ناخالص/خالص و آزمون عدم تهاتر با وجه نقد فیزیکی.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; Migration-0046.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-SUPPLIER-PAYABLE-GRNI

- **حساب/رویداد مرتبط:** 2101, 2103, 2110, 2114؛ موضوع: 2101 / 2103 / 2110 / 2114 — تفکیک بدهی فاکتورشده و GRNI
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, OWN-7C-043, Migration-0045-FE-20.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-SUPPLIER-PAYABLE-GRNI` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل FE-20 برای 2114: دریافت و تأیید خدمت، طرف قرارداد، تعهد پرداخت و زمان شناسایی.؛ تعیین والد، Nature، NormalBalance، Subledger و تاریخ اثر برای 2114 فقط با منبع صریح.؛ اثبات تفکیک فاکتور، رسید کالا، خدمت و برگشت/اصلاح؛ همه حساب‌ها تا تکمیل شواهد Posting-blocked می‌مانند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; OWN-7C-043; Migration-0045-FE-20.
- **Migrationهای متأثر/مرجع:** `0045-FE-20`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CUSTOMER-REFUND-2115

- **حساب/رویداد مرتبط:** 2115, 2107؛ موضوع: 2115 و 2107 — بدهی استرداد مشتری
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7B-v0.2, WP06-7C-v0.4.
- **تصمیم معتبر:** وضعیت `CandidateNotCreated` — نامزد ایجادنشده؛ ایجاد حساب ممنوع تا تصمیم مستقل. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CUSTOMER-REFUND-2115` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** اثبات مستقل Nature، نقش، والد، Subledger، رویدادهای مجاز و عدم تداخل با Treasury/Finance.؛ تصویب چرخه کامل Refund، شکست/برگشت پرداخت، مجوز، idempotency و آزمون‌های مرتبط پیش از ایجاد هر حساب.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `CandidateNotCreated` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-EQUITY-3101-3105-OPENING-3199

- **حساب/رویداد مرتبط:** 3101, 3102, 3103, 3104, 3105, 3199؛ موضوع: 3101–3105 و 3199 — حقوق مالکانه و کنترل افتتاحیه
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, WP06-7B-v0.2, FE-34.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-EQUITY-3101-3105-OPENING-3199` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل نگاشت مصوب سرمایه/جاری مالک/برداشت/نتیجه سال/تعدیلات سنواتی و مستندات مانده افتتاحیه.؛ تعیین Subledger/Party، ابعاد، NormalBalance نهایی، رویدادهای بستن و بازگشایی و idempotency.؛ تکمیل FE-34 و آزمون انتقال کنترل‌شده از 3199؛ تا آن زمان هر پنج حساب حقوق مالکانه مسدود هستند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; FE-34.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CONTRA-REVENUE-4201-4203

- **حساب/رویداد مرتبط:** 4201, 4202, 4203؛ موضوع: 4201–4203 — تفکیک برگشت فروش، سایر کاهنده‌ها و تخفیف
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — WP06-7C-v0.4, WP06-7B-v0.2, FE-13, COA-STAGE1-OWNER-DECISIONS-002.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CONTRA-REVENUE-4201-4203` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل ReasonCodeهای متمایز و نگاشت هر علت به FE و سند مبنا.؛ تکمیل اثر مالیاتی، مجوز/سقف تخفیف، برگشت جزئی/کامل و آزمون عدم ثبت دوگانه.؛ حفظ Draft و BLOCKED تا تکمیل Canonical، تاریخ اثر و آزمون‌های FE-10/10b/13.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; FE-13; COA-STAGE1-OWNER-DECISIONS-002.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-110807-R1-NO-WIP

- **حساب/رویداد مرتبط:** 110807؛ موضوع: 110807 — منع استفاده در R1
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, FE-09, FE-32.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-110807-R1-NO-WIP` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** هر پیشنهاد آینده برای WIP نیازمند تعیین مالکیت/کنترل، لحظه شناسایی، قرارداد RepairOperations و مرز موجودی/هزینه مستقل است.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; FE-09; FE-32.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-ROUNDING-4107-5106-6205

- **حساب/رویداد مرتبط:** 4107, 5106, 6205؛ موضوع: 4107 / 5106 / 6205 — حساب‌های سود و زیان گردکردن
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, WP06-7B-v0.2, O-09.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-ROUNDING-4107-5106-6205` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** اثبات عدم برخورد شناسه/نقش در کل Namespace کدینگ و تطبیق با تعریف نسخه‌دار هر دو حساب.؛ تعیین تاریخ اثر، رویدادهای مجاز، محل محاسبه و آزمون مبلغ صحیح/مرزی و برگشت؛ 5106 همچنان DESIGN_ONLY و Posting-blocked است.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; O-09.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-6204-HISTORICAL

- **حساب/رویداد مرتبط:** 6204؛ موضوع: 6204 — شناسه تاریخی با محدودیت Canonical/No Posting
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, O-05.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-6204-HISTORICAL` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** هیچ حساب/کد جایگزین بدون پرونده نقش مستقل و اثبات عدم هم‌پوشانی ایجاد نمی‌شود.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; O-05.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CANDIDATE-110301-620202

- **حساب/رویداد مرتبط:** 110301, 620202, 110302, 110801, 110808, 620201؛ موضوع: 110301 و 620202 — معین‌های پیشنهادی ایجادنشده
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, Migration-0042.
- **تصمیم معتبر:** وضعیت `CandidateNotCreated` — نامزد ایجادنشده؛ ایجاد حساب ممنوع تا تصمیم مستقل. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CANDIDATE-110301-620202` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** برای هر نامزد، نقش مستقل و مسیرهای منبع/تطبیق/پاکسازی باید با شواهد و تست مستقل اثبات شود.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; Migration-0042.
- **Migrationهای متأثر/مرجع:** `0042`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `CandidateNotCreated` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-110809-PROHIBITED

- **حساب/رویداد مرتبط:** 110809؛ موضوع: 110809 — شناسه ممنوع
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, Migration-0042.
- **تصمیم معتبر:** وضعیت `ProhibitedIdentifier` — شناسه ممنوع. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-110809-PROHIBITED` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** کنترل ممنوعیت باید در Registry، migration، Domain، API و تمام مسیرهای Posting حفظ و با آزمون منفی پوشش داده شود.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; Migration-0042.
- **Migrationهای متأثر/مرجع:** `0042`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `ProhibitedIdentifier` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-CANONICAL-RESTRICTIONS-2102-2106

- **حساب/رویداد مرتبط:** 2102, 2106, 2107؛ موضوع: 2102 و 2106 — محدودیت Canonical/No Posting و منع استفاده از 2106 برای دریافت تخصیص‌نیافته
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, Migration-0042.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-CANONICAL-RESTRICTIONS-2102-2106` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** حفظ account_status=ACTIVE فنی مصوب Migration 0051، همراه محدودیت Canonical/No Posting؛ هر تغییر نقش یا رفع محدودیت نیازمند شواهد و تصمیم مستقل مالک است.؛ تکمیل تطبیق سند مبنا، زیرمعین و aging برای 2107؛ هیچ مانده یا رویدادی بین 2106 و 2107 تهاتر نمی‌شود.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; Migration-0042.
- **Migrationهای متأثر/مرجع:** `0042`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-STRUCTURAL-HEADERS-1104-1108

- **حساب/رویداد مرتبط:** 1104, 1106, 1107, 1108؛ موضوع: 1104 / 1106 / 1107 / 1108 — سرفصل‌های ساختاری
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — COA-HEADERS-OWNER-DECISION-002, COA-HEADER-NA-DOMAIN-RULE-0061, Migration-0060, Migration-0061.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-STRUCTURAL-HEADERS-1104-1108` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** AccountClass، تاریخ اثر و سایر صفات نامعلوم Canonical همچنان باید منبع‌دار تکمیل شوند.؛ دو کانال Manual Journal و Automatic Posting برای سرفصل‌ها و همه حساب‌ها همچنان BLOCKED هستند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-HEADERS-OWNER-DECISION-002; COA-HEADER-NA-DOMAIN-RULE-0061; Migration-0060; Migration-0061.
- **Migrationهای متأثر/مرجع:** `0060`, `0061`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-LEGACY-HEADER-TITLE-FINDINGS

- **حساب/رویداد مرتبط:** 1104, 1106, 1107, 1108؛ موضوع: یافته‌های قدیمی عنوان Canonical سرفصل‌ها در Migration 0042
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — Migration-0042, Migration-0060, COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001.
- **تصمیم معتبر:** وضعیت `Superseded` — منسوخ‌شده با مرجع جانشین؛ تاریخچه حفظ شود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-LEGACY-HEADER-TITLE-FINDINGS` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** در رجیستر findings باید رابطه superseded-by-0060 ثبت شود؛ رکورد ممیزی 0042 append-only و دست‌نخورده می‌ماند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0042; Migration-0060; COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001.
- **Migrationهای متأثر/مرجع:** `0042`, `0060`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `Superseded` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-ROUNDING-THRESHOLD-O09

- **حساب/رویداد مرتبط:** 4107, 5106؛ موضوع: O-09 — حد آستانه 100,000 ریال
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md` — تصمیم رسمی مالک؛ تاریخ 2026-12-30؛ نسخه 0.1 صرفاً تاریخچه است.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs` — O-09, WP06-7B-v0.2.
- **تصمیم معتبر:** وضعیت `ExplicitlyRejected` — صریحاً ردشده. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-ROUNDING-THRESHOLD-O09` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** آزمون‌های integer-IRR باید نبود threshold و حد ±1 ریال در سطح سند را اثبات کنند؛ این سیاست به معنی اجازه Posting برای حساب‌ها نیست.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: O-09; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `ExplicitlyRejected` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-TAX-INPUT-TRIAD

- **حساب/رویداد مرتبط:** 1109, 110701, 2109؛ موضوع: 1109 / 110701 / 2109 — مرزبندی کنترل مالیات ورودی و دارایی بازیافت‌پذیر
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — Migration-0046, WP06-7C-v0.4, WP06-7B-v0.2-FE-06, WP06-7B-v0.2-FE-27.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-TAX-INPUT-TRIAD` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار و طبقه‌بندی recoverable/non-recoverable برای هر کالا/خدمت/مؤدی.؛ پیاده‌سازی TaxLine identity، reclassification 1109→110701 و تست عدم دوباره‌شماری و برگشت.؛ TaxMode=0 فعلی باید تمام TaxLine/TaxPostingها را متوقف نگه دارد.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0046; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE

- **حساب/رویداد مرتبط:** 110701, 1109, 2109؛ موضوع: TaxMode=0 — دروازه قانونی و عملیاتی مالیات
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — MDG-ARCH-MASTER-001-v3.0.4-P29, WP06-7B-v0.2-FE-27, Migration-0046.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تعیین وضعیت و طبقه مالیاتی کسب‌وکار و شناسه کالا/خدمت قبل از هر TaxMode مثبت.؛ ایجاد Tax Matrix version/effective-date و منبع قانونی برای هر قلم؛ نرخ یا استثنا hard-code نشود.؛ تا عبور از Legal Gate، TaxMode=0 و e-invoice/TaxIntegration خاموش می‌مانند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: MDG-ARCH-MASTER-001-v3.0.4-P29; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; Migration-0046.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-EFFECTIVE-DATE-POLICY

- **حساب/رویداد مرتبط:** 110701, 1109, 2109, 2114, 3101, 3102, 3103, 3104, 3105, 4107, 5106, 4201, 4202, 4203, 6104؛ موضوع: EffectiveFrom/EffectiveTo — تاریخ اثر نسخه‌دار حساب‌ها
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — COA-STAGE1-OWNER-DECISIONS-002, WP06-7C-v0.4, Migration-0060, Migration-0059.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-EFFECTIVE-DATE-POLICY` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** بازیابی تاریخ اثر از منبع حساب/قرارداد/قانون یا ثبت تاریخ صریح آینده‌نگر با تصمیم جداگانه مالک.؛ تکمیل temporal validation، عدم retroactive mutation و FK نسخه تعریف در JournalLine.؛ تا ثبت تاریخ مستند، EffectiveFrom unresolved می‌ماند و Posting مرتبط BLOCKED است.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: COA-STAGE1-OWNER-DECISIONS-002; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; Migration-0060; Migration-0059.
- **Migrationهای متأثر/مرجع:** `0060`, `0059`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-EQUITY-3101-3105

- **حساب/رویداد مرتبط:** 3101, 3102, 3103, 3104, 3105, 3199؛ موضوع: 3101–3105 — نقش و سمت عادی طراحی حقوق مالکانه
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — MDG-ARCH-MASTER-001-v3.0.4-P02, Migration-0045-COA-S4-EQUITY-3101-3105, WP06-7B-v0.2-FE-34, WP06-7B-v0.2-FE-38.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-EQUITY-3101-3105` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل source lineage، AccountClass، EffectiveFrom/To و اسناد مانده افتتاحیه هر حساب.؛ تکمیل Owner/Party Subledger برای 3102، کنترل دستی و رویدادهای سیستمی برای 3104/3105 و قاعده دوره/اصلاح سنواتی.؛ تکمیل FE-28/FE-34/FE-38، آزمون بستن تکرارپذیر و انتقال کنترل‌شده از 3199؛ هر پنج حساب No Posting می‌مانند.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: MDG-ARCH-MASTER-001-v3.0.4-P02; Migration-0045-COA-S4-EQUITY-3101-3105; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json.
- **Migrationهای متأثر/مرجع:** `0045-COA-S4-EQUITY-3101-3105`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-REASONCODE-4201-4203

- **حساب/رویداد مرتبط:** 4201, 4202, 4203؛ موضوع: 4201–4203 — مالکیت کاتالوگ ReasonCode و تفکیک چرخه‌ها
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — Migration-0045-COA-S4-CONTRA-REVENUE, WP06-7B-v0.2-FE-13, WP06-7D-v0.2-GATE-014.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-REASONCODE-4201-4203` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** ایجاد کاتالوگ بسته و نسخه‌دار ReasonCode در مالک Sales/Pricing؛ هیچ مقدار generic OTHER مجاز نیست.؛ تکمیل نگاشت دوجهته ReasonCode→FE→420x، سند مبدأ/ردیف، مجوز تخفیف/اصلاح، Tax treatment و برگشت جزئی/کامل.؛ تکمیل FE-10/FE-10b/FE-12/FE-13 و تست برگشت فیزیکی، credit note و cash refund به‌صورت مجزا.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0045-COA-S4-CONTRA-REVENUE; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; WP06-7D-v0.2-GATE-014.
- **Migrationهای متأثر/مرجع:** `0045-COA-S4-CONTRA-REVENUE`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-SERVICE-GRNI-2114

- **حساب/رویداد مرتبط:** 2114, 2101, 2103, 2110, 5103, 110807؛ موضوع: 2114 — بدهی خدمت تأییدشده؛ منع Posting بدون counterpart مجاز در R1
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — Migration-0045-COA-S4-FE20-2114, WP06-7C-v0.4, WP06-7B-v0.2-FE-20, MDG-ARCH-MASTER-001-v3.0.4-P22.
- **تصمیم معتبر:** وضعیت `DesignAcceptedBlocked` — طراحی پذیرفته؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-SERVICE-GRNI-2114` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** ثبت خدمت واقعی، پذیرش، SupplierParty و تعهد پرداخت قابل اثبات؛ PO به‌تنهایی کافی نیست.؛ تعیین رویداد و counterpart با رعایت P-22 و بدون استفاده از 110807/5103 به‌عنوان fallback.؛ تکمیل FE-20، invoice settlement/credit note/reversal، Subledger و آزمون اتمیک قبل از هر Posting Release.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0045-COA-S4-FE20-2114; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; MDG-ARCH-MASTER-001-v3.0.4-P22.
- **Migrationهای متأثر/مرجع:** `0045-COA-S4-FE20-2114`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `DesignAcceptedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-REFUND-2115

- **حساب/رویداد مرتبط:** 2115, 2107, 2105؛ موضوع: 2115 — پیشنهاد نقش Refund Payable بدون ایجاد/رزرو حساب
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — Migration-0045-COA-S4-CUSTOMER-REFUND-2115, WP06-7B-v0.2-FE-12, MDG-ARCH-MASTER-001-v3.0.4-FE-12.
- **تصمیم معتبر:** وضعیت `CandidateNotCreated` — نامزد ایجادنشده؛ ایجاد حساب ممنوع تا تصمیم مستقل. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-REFUND-2115` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تصمیم مستقل مالک برای ایجاد/رزرو 2115 و تعیین Parent/Level/EffectiveFrom با منبع صریح.؛ تأیید قرارداد Treasury/Sales برای refund authorization، cash-vs-credit, success/failure, reversal و idempotency.؛ آزمون اتصال به فروش اصلی، سقف cumulative refund، عدم ایجاد وجه صرفاً از برگشت فیزیکی و تطبیق Subledger/GL.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0045-COA-S4-CUSTOMER-REFUND-2115; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json; MDG-ARCH-MASTER-001-v3.0.4-FE-12.
- **Migrationهای متأثر/مرجع:** `0045-COA-S4-CUSTOMER-REFUND-2115`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `CandidateNotCreated` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-LANDED-COST-O39

- **حساب/رویداد مرتبط:** 6104, 110801؛ موضوع: 6104 / P-12 / O-39 — عدم تعیین حد اهمیت ریالی بدون منبع
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — MDG-ARCH-MASTER-001-v3.0.4-P12, O-39, WP06-7B-v0.2-FE-15, WP06-7C-v0.4.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-LANDED-COST-O39` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل ماتریس نوع هزینه (حمل، بیمه، گمرک، کارمزد و سایر) با direct attribution و عدم تکرار هزینه داخل فاکتور.؛ تعیین Allocation Basis و CostLayer identity برای هر نوع هزینه و آزمون جمع/تخصیص/برگشت.؛ تعیین تکلیف حد اهمیت O-39 فقط از منبع معتبر یا تصمیم مستقل؛ تا آن زمان threshold ریالی تعریف نمی‌شود.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: MDG-ARCH-MASTER-001-v3.0.4-P12; O-39; WP06-7B-v0.2-FE-15; docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-PSP-110302

- **حساب/رویداد مرتبط:** 110302, 1110؛ موضوع: 110302 — جداسازی مانده‌های بدهکار/بستانکار PSP و عدم خالص‌سازی
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — WP06-7C-v0.4, O-62, Migration-0046.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-PSP-110302` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل گزارش دوطرفه و reconciliation مستقل هر سمت به PSP Subledger و GL.؛ آزمون gross/net fee، settlement، chargeback، reversal و عدم دوباره‌شماری.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; O-62; Migration-0046.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-P18-7101

- **حساب/رویداد مرتبط:** 7101؛ موضوع: 7101 / P-18 — منع ایجاد حساب و اثر مالی تا احراز منبع تضمین چک
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — MDG-ARCH-MASTER-001-v3.0.4-P18, O-58.
- **تصمیم معتبر:** وضعیت `CandidateNotCreated` — نامزد ایجادنشده؛ ایجاد حساب ممنوع تا تصمیم مستقل. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-P18-7101` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** بازیابی و پذیرش منبع معتبر P-18/COA و تعیین lifecycle، owner، Nature/NormalBalance و statement mapping.؛ آزمون مثبت/منفی جداسازی Cheque Instrument از Cash/AR/Exposure؛ تا آن زمان هیچ journal یا limit reduction.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: MDG-ARCH-MASTER-001-v3.0.4-P18; O-58.
- **Migrationهای متأثر/مرجع:** هیچ Migration مستقیمی در catalog معرفی نشده؛ تغییر DDL بدون رزرو WG-0 ممنوع است.؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `CandidateNotCreated` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-2110

- **حساب/رویداد مرتبط:** 2110, 2103, 2114؛ موضوع: 2110 — نقش مستقل تأییدنشده؛ عدم جایگزینی 2114/2103
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — WP06-7C-v0.4, Migration-0046, WP06-7B-v0.2-FE-20.
- **تصمیم معتبر:** وضعیت `PartiallyResolvedBlocked` — بخشی حل‌شده؛ موارد اجرایی باز. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-2110` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تعیین نمونه اقتصادی مستقل، منبع سند، زمان شناخت، طرف حساب و aging policy.؛ اثبات عدم هم‌پوشانی با AP invoice، goods GRNI و service GRNI و اخذ تصمیم مستقل مالک.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md; Migration-0046; src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json.
- **Migrationهای متأثر/مرجع:** `0046`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PartiallyResolvedBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

### COA-REMAINING-POSTING-RELEASE-BOUNDARY

- **حساب/رویداد مرتبط:** 110701, 1109, 2109, 2114, 3101, 3102, 3103, 3104, 3105, 4107, 5106, 4201, 4202, 4203, 6104؛ موضوع: 81 حساب / Manual / Automatic — تفکیک تکمیل سیاست از مجوز Posting
- **منبع اول:** `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md` و تصمیم تکمیلی مالک COA — منبع سیاستی/تطبیقی؛ بدون ایجاد مجوز Canonical یا Posting.
- **منبع دوم:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs` — Migration-0058, Migration-0059, Migration-0060, Migration-0061, WP06-7B-v0.2, WP06-7D-v0.2.
- **تصمیم معتبر:** وضعیت `PolicyResolvedCanonicalBlocked` — تصمیم سیاستی حل‌شده؛ Canonical/Posting مسدود. متن دقیق و غیرقابل‌تکثیر تصمیم در عضو `COA-REMAINING-POSTING-RELEASE-BOUNDARY` از Domain catalog مرجع است.
- **اصلاح موردنیاز:** تکمیل 30 فیلد Canonical هر AccountDefinition و تمام شواهد required verified.؛ تکمیل FE↔COA↔Test traceability و zero orphan scan.؛ تأیید مستقل ناظر و Posting Release جداگانه برای هر کانال/دامنه.
- **فایل‌های متأثر:** `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`, `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`, `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`, `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`, `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`؛ source crosswalk: Migration-0058; Migration-0059; Migration-0060; Migration-0061; docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md; docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md.
- **Migrationهای متأثر/مرجع:** `0058`, `0059`, `0060`, `0061`؛ همچنین شواهد نسخه‌دار 0062/0064 فقط در محدوده‌ای که exact field/account binding مرتبط است.
- **آزمون اثبات رفع:** `CoaStage1ConflictResolutionTests`, `CoaStage1RemainingActivationDecisionTests`, `validate_accounting_stage1_conflict_reconciliation.py`; برای رفع فنی، آزمون اختصاصی موردی + PostgreSQL 18 و cross-module لازم است؛ تست catalog به‌تنهایی اثبات رفع نیست.
- **وضعیت نهایی:** `PolicyResolvedCanonicalBlocked` — تصمیم/سیاست در catalog ثبت شده؛ فنی/Canonical/Posting فقط به اندازه آزمون‌های مستقل اثبات‌شده بسته می‌شود. در حال حاضر این ردیف برای اجرای مرحله ۳ باز یا محدود باقی است.

## 5. افزوده‌های ممیزی از PR/Issueهای پس از Domain catalog

### COA-ACCOUNTCLASS-VOCAB-330

- **حساب/رویداد مرتبط:** هر ۸۱ حساب؛ فیلد `AccountClass`.
- **منبع اول:** Issue #330 — طراحی اتصال تصمیم مالک به فیلد دقیق و تعریف واژگان کنترل‌شده.
- **منبع دوم:** Migration 0064 و `AccountClassVocabularyContracts.cs`, `AccountClassVocabularyService.cs`, `PostgresAccountClassVocabularyQueryStore.cs`؛ PR #336 و PR #337.
- **تصمیم معتبر:** vocabulary باید دارای کد پایدار، label، semantic definition، financial-statement placement و compatibility باشد؛ Owner و Architecture هر دو باید جداگانه approve کنند. Vocabulary و bindings فعلاً خالی‌اند؛ 81 مقدار AccountClass همچنان UNRESOLVED. PR #337 فقط projection reader را پیاده کرده، نه داده یا کلاس‌های مجاز را.
- **اصلاح موردنیاز:** اخذ/ثبت تصمیم‌های دقیق Owner + Architecture برای هر class code و معنای آن؛ ثبت کلاس‌های لازم شامل ساختار، کنترل، حساب‌های Equity/ContraRevenue/rounding و 3199؛ binding فیلد-به-فیلد با source locator؛ سپس تعیین نگاشت 81 حساب بدون استنتاج از پیش‌شماره یا عنوان.
- **فایل‌ها و Migrationهای متأثر:** `database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql`; `src/Modules/Accounting/Domain/Account.cs`; `src/Modules/Accounting/Contracts/AccountClassVocabularyContracts.cs`; `src/Modules/Accounting/Application/AccountClassVocabularyService.cs`; `src/Modules/Accounting/Infrastructure/PostgresAccountClassVocabularyQueryStore.cs`; `tests/MDGsm.Domain.Tests/Accounting/AccountClassVocabularyServiceTests.cs`; `AccountClassVocabularyPostgresIntegrationTests.cs`.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** `coa-owner-decision-field-bindings-0064-proof.sql`; AccountClass service + PostgreSQL tests؛ assert exact 81-row coverage و zero unresolved after accepted bindings.
- **وضعیت نهایی:** OPEN — reader اجرا شده، vocabulary و 81 binding هنوز خالی/UNRESOLVED.

### COA-TAX-SCOPE-OWNERSHIP-331

- **حساب/رویداد مرتبط:** 110701، 1109، 2109 و تمام 39 Financial Event؛ فیلدهای `TaxMode`, `TaxTreatment`, `TaxModeConstraint`.
- **منبع اول:** Issue #331؛ Domain Canonical / Migration 0060 دارای TaxMode و TaxTreatment در سطح حساب.
- **منبع دوم:** 7B v2؛ TaxMode در سطح Financial Event است و TaxTreatment event field ندارد؛ Architecture v3.0.4 P29 و Tax Matrix موردنیاز.
- **تصمیم معتبر:** TaxMode=0 یک software block است، نه zero-rate/exemption/non-taxable classification؛ positive tax فقط با Legal Gate و effective-dated Tax Matrix. مالکیت دقیق event/account/matrix هنوز تصمیم superseding صریح ندارد.
- **اصلاح موردنیاز:** تفکیک و تصویب مالکیت سه مفهوم (event tax mode، account tax constraint، legal tax treatment/matrix); یکسان‌سازی Domain/Contracts/DB/7B/7D/Posting Writer؛ آزمون scope mismatch، stale date، legal gate و bypass تمام کانال‌ها؛ حفظ 81×30 شواهد تاریخی بدون backfill یا N/A ساختگی.
- **فایل‌ها و Migrationهای متأثر:** Migration 0060، 0062–0064؛ `validate_accounting_coa_domain_fields_0060.py`; 7B v2؛ 7C v0.5؛ 7D registry؛ Domain/Contracts/Application/Infrastructure tax properties.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** PostgreSQL 18 positive/negative scope tests؛ UI/API/Manual/Import/Integration/Retry TaxMode=0 bypass tests؛ TaxLine identity, reclassification/reversal and no-double-count tests.
- **وضعیت نهایی:** OPEN — confirmed contract contradiction; no schema or runtime change is authorized until explicit Owner/Architecture decision and WG-0 reservation.

### FIN-CROSSMODULE-ACCEPTANCE-332

- **حساب/رویداد مرتبط:** FE-01/FE-02/FE-06/FE-12/FE-14/FE-15/FE-20/FE-21/FE-22/FE-34/FE-38 و موجودی/IMEI.
- **منبع اول:** Finance 7D exact audit (67 IDs: 63 PASS, 4 BLOCKED, 0 FAIL).
- **منبع دوم:** Issue #332 و ماژول‌های Sales/Purchasing/Inventory/Treasury در برابر opening-only Accounting Journal writer.
- **تصمیم معتبر:** چهار gate مستقل‌اند: `MDG-FIN-ATOMIC-001`, `002`, `003`, `MDG-FIN-IMEI-001`. Opening-balance atomicity proof جایگزین live stock movement/source-event atomicity نیست.
- **اصلاح موردنیاز:** (1) source event + inventory mutation + Journal Writer در یک transaction یا durable outbox؛ (2) persisted stock valuation/cost layer path؛ (3) Owner-approved Refund policy + exact debit/credit + refund/reversal/idempotency؛ (4) physical serial/IMEI schema و active-IMEI unique constraint با lifecycle semantics.
- **فایل‌ها و Migrationهای متأثر:** Sales/Purchasing/Inventory source-event contracts, Inventory physical design, Treasury refund contracts, Accounting Journal Writer and outbox/audit infrastructure; any new migration requires WG-0 reservation.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** PostgreSQL 18 success/negative/concurrency/replay/changed-payload/rollback/unknown-commit per gate; exact-head Finance 7D must show all four PASS.
- **وضعیت نهایی:** OPEN — four gates explicitly BLOCKED; do not activate posting, refund, live stock valuation or IMEI intake.

### FIN-DOC-STALE-0062-STATUS

- **حساب/رویداد مرتبط:** migration 0062 status and Stage-1 evidence.
- **منبع اول:** `MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md` §21.5 states 0062 proposed/no SQL.
- **منبع دوم:** Migration Sequence Registry and merged PR #324 record 0062 as implemented/verified disposable; PR #324 exact-head Linux/Windows PostgreSQL proofs passed.
- **تصمیم معتبر:** later merged implementation and migration registry supersede the stale §21.5 snapshot; historical text must be retained but explicitly marked superseded.
- **اصلاح موردنیاز:** issue a controlled integrated-workpaper successor correcting §21.5 and document register crosswalk; do not edit immutable historical snapshots in place.
- **فایل‌ها و Migrationهای متأثر:** integrated WP v0.7; current Document Register successor; migration sequence registry; Migration 0062 and its validator/proofs.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** Finance workpaper structural validator plus explicit regression asserting current migration status is VERIFIED_DISPOSABLE and no current section calls it PROPOSED/RESERVED.
- **وضعیت نهایی:** OPEN — identified documentation conflict; historical snapshot is not executable state.

### FIN-SCOPE-7C-81-001

- **حساب/رویداد مرتبط:** full COA scope, including 110809 and structural headers.
- **منبع اول:** 7C v0.5 states 78 identifiers (76 base + 2114 + 5106), with 110809 prohibited.
- **منبع دوم:** Migrations 0037/0038/0051 and 0060 state 81 usable accounts; 110809 is excluded/prohibited.
- **تصمیم معتبر:** not an arithmetic contradiction: the 78-source identifier scope contains prohibited 110809 and omits four separately established structural headers; 81 usable accounts are the database baseline. Registry must explicitly map 78 source identifiers to 77 usable entries plus four structural headers = 81.
- **اصلاح موردنیاز:** maintain explicit 78→77+4 crosswalk, prove no duplicate/missing AccountCode, and label 110809 prohibited rather than usable.
- **فایل‌ها و Migrationهای متأثر:** 7C v0.5; COA Domain registry; migrations 0037, 0038, 0051, 0060; 81×30 audit.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** exact set equality test between 81 usable Registry accounts and 77 allowed 7C identifiers + four approved headers; 110809 negative test.
- **وضعیت نهایی:** RESOLVED_AS_SCOPE_DIFFERENCE at design level; automated exact set proof still required.

### FIN-7D-EVIDENCE-67-001

- **حساب/رویداد مرتبط:** 39 FE + 16 COA + 12 shared controls.
- **منبع اول:** 7D v0.2 enumerates 67 Test IDs.
- **منبع دوم:** Finance 7D acceptance reports 63 PASS, 4 BLOCKED, 0 FAIL; the four blocked gates are #332.
- **تصمیم معتبر:** ID existence is not PASS. PASS is exact-head execution evidence; BLOCKED remains explicit and cannot be reclassified by static registry validation.
- **اصلاح موردنیاز:** keep every Test ID bound to executable method/SQL proof and exact commit; clear 4 blocked IDs only after actual cross-module implementation.
- **فایل‌ها و Migrationهای متأثر:** 7D registry; `run_finance_7d_acceptance.py`; PostgreSQL proof SQL; Finance 7D workflow.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** exact set equality 67 IDs; per-ID xUnit/SQL result binding; final Finance 7D evidence with 67 PASS, 0 BLOCKED, 0 FAIL (or explicit accepted scope disposition if a test is legitimately excluded).
- **وضعیت نهایی:** PARTIAL — 63 PASS / 4 BLOCKED / 0 FAIL.

### FIN-MIGRATION-STATUS-0063-0064

- **حساب/رویداد مرتبط:** Migration 0063 (NOT_APPLICABLE evidence guard) and Migration 0064 (Owner field bindings / AccountClass vocabulary).
- **منبع اول:** `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md` rows 0063 and 0064 still say `AUTHORIZED_IN_PR` and refer to PR #333/#336.
- **منبع دوم:** PR #333 (0063) and PR #336 (0064) are recorded as merged; PR #337 adds the approved-projection AccountClass reader and is also merged. The implementation and PostgreSQL proof artifacts exist on current main.
- **تصمیم معتبر:** merged implementation supersedes `AUTHORIZED_IN_PR`; migration registry must distinguish implementation merged from disposable proof verified. The exact proof status must be read from exact-head workflow runs before changing the status to VERIFIED_DISPOSABLE. No production apply is implied.
- **اصلاح موردنیاز:** inspect exact merge commits and Linux/Windows PostgreSQL 18 check runs for #333/#336; update 0063/0064 registry rows to the evidence-supported state; preserve pre-change registry snapshot + provenance; update SHA256SUMS and migration registry tests. For #337, record AccountClass reader implementation separately and keep the vocabulary empty/81 unresolved until approved data exists.
- **فایل‌ها و Migrationهای متأثر:** `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`; `database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql`; `database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql`; `scripts/ci/validate_accounting_coa_not_applicable_evidence_0063.py`; `scripts/ci/validate_accounting_coa_owner_decision_field_bindings_0064.py`; migration registry resource tests; `SHA256SUMS.txt`.
- **فایل‌های متأثر:** مسیرهای اجرایی، قراردادها، آزمون‌ها و رجیسترهایی که در فهرست ترکیبی همین رکورد نام برده شده‌اند.
- **Migrationهای متأثر/مرجع:** شماره‌های Migration صریحاً ذکرشده در فهرست ترکیبی همین رکورد؛ هر DDL جدید منوط به رزرو WG-0 است.
- **آزمون اثبات رفع:** exact-head PR #333/#336 check runs (PostgreSQL 18 Linux + Windows, Finance 7D, Persons, O-20, checksum/replay); migration registry unit tests; SHA256 manifest verification.
- **وضعیت نهایی:** RESOLVED — Migration Sequence Registry rows 0063/0064 now state VERIFIED_DISPOSABLE, supported by exact-head merged PRs #333/#336, independent `mrdeljoe4` approvals, and all 9 exact-head workflows SUCCESS for each PR (including PostgreSQL 18 Linux/Windows and Finance 7D). PR #337 AccountClass reader was independently approved by `mrdeljoe4` on exact head `fbdf2a37da53bd54ceed571228514dac38fdc505` and has all 9 exact-head workflows SUCCESS. The vocabulary remains empty and all 81 AccountClass rows remain UNRESOLVED; this status reconciliation does not authorize production apply or Posting.


## 6. Cross-layer invariants and non-negotiable controls

1. 81 usable accounts remain the current database baseline; 110809 is prohibited.
2. All 39 Financial Events remain Posting-blocked; two Debit/Credit slots per event remain unmapped.
3. Accepted positive Posting Rules = 0; Active Source Validators = 0; Posting Release = NOT_GRANTED.
4. Migration 0062–0064 are disposable-only; no production apply.
5. Migration 0064 bindings do not promote DESIGN_ONLY/BLOCKED values to VERIFIED.
6. AccountClass vocabulary remains empty until separate Owner + Architecture decisions; all 81 AccountClass rows remain UNRESOLVED.
7. TaxMode=0 must block all TaxLine/TaxPosting channels; it is not legal tax classification.
8. No 2115, 110301, 620202 or 7101 account creation absent separate approval.
9. No 2102/2106 Canonical/Posting restriction removal from lifecycle ACTIVE alone.
10. No 3199 automatic transfer to equity; it is temporary opening control.
11. No inferred account selection from code prefix/title similarity.
12. No production migration, Posting Release or Go-Live from this Registry.

## 7. Exit criteria for Stage 1 and Stage 2

- [ ] Every current Domain catalog ConflictId (33) appears exactly once in this Registry.
- [ ] Issues #330, #331 and #332 and every cross-workpaper contradiction are registered.
- [ ] Each row has all eight requested fields: ID, account/event, source 1, source 2, valid decision, remediation, affected files/migrations, proof test and final status.
- [ ] Every source listed in §2 is present at the pinned baseline and validated.
- [ ] 39 7B events × 31 fields and 67 7D Test IDs crosswalk without orphan references.
- [ ] PostgreSQL proof references are exact and are not represented as production proof.
- [ ] A stale/historical statement is never treated as current when superseded by later merged evidence.
- [ ] Registry validator runs in Finance 7D and fails on missing/duplicate IDs, missing fields, stale 0062 status, 7B/7D count drift, or false promotion of Posting/AccountClass.
- [ ] Independent reviewer `mrdeljoe4` approves the exact PR head after CI; Owner approval is recorded separately as required by repository governance.

## 8. Exact source paths

- `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md`
- `docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md`
- `docs/architecture/MDG-ARCH-BASELINE-REGISTRATION-001_v1.3.md` (ثبت مرجعیت Architecture v3.0.4)
- `docs/finance/workpapers/p4h/MDG-WP06-DOCUMENT-REGISTER-001_v2.1.md`
- `src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs`
- `src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs`
- `src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json`
- `docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md`
- `docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md`
- `docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md`
- `docs/finance/workpapers/p4h/integration/MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md`
- `docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md`
- `database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql`
- `database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql`
- `database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql`
- `scripts/ci/validate_accounting_stage1_conflict_reconciliation.py`
- `scripts/ci/validate_accounting_coa_conflict_resolution_0062.py`
- `scripts/ci/validate_accounting_coa_not_applicable_evidence_0063.py`
- `scripts/ci/validate_accounting_coa_owner_decision_field_bindings_0064.py`
- `scripts/ci/run_finance_7d_acceptance.py`
- `tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs`
- `tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs`
- `tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-evidence-0062-proof.sql`
- `tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-not-applicable-evidence-0063-proof.sql`
- `tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-owner-decision-field-bindings-0064-proof.sql`

## 9. Version history

- v0.1 — first consolidated Stage 1/2 registry built from main commit `c261b6a681ce73fc21168e249f152cfefeaeaf3d`; 33 Domain ConflictIds + Issues #330–332 + cross-workpaper findings. Stage closure remains subject to executable validation and exact-head review.
