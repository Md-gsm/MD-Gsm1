using System;
using System.Collections.Generic;
using System.Linq;

namespace MDGsm.Accounting.Domain;

/// <summary>
/// Product Owner's supplemental 2026-12-30 decisions for unresolved activation
/// boundaries. Policy decisions in this catalog do not grant Posting or Go-Live.
/// </summary>
public static class CoaStage1RemainingActivationDecisionCatalog
{
    public const string DecisionReference = "COA-STAGE1-REMAINING-ACTIVATION-OWNER-001";
    public const int DecisionVersion = 1;
    public static DateOnly DecisionDate { get; } = new(2026, 12, 30);

    private static IReadOnlyList<string> ReadOnly(params string[] values) =>
        Array.AsReadOnly(values);

    private static CoaStage1ConflictResolution Entry(
        string id, string subject, CoaConflictResolutionStatus status,
        string resolution, string[] codes, string[] blockers, string[] sources)
    {
        var evidence = new string[sources.Length + 1];
        Array.Copy(sources, evidence, sources.Length);
        evidence[^1] = DecisionReference;
        return new CoaStage1ConflictResolution(
            id, subject, ReadOnly(codes), status, resolution,
            ReadOnly(blockers), ReadOnly(evidence));
    }

    private static readonly IReadOnlyList<CoaStage1ConflictResolution> Entries =
        Array.AsReadOnly(new[]
        {
            Entry(
                "COA-REMAINING-TAX-INPUT-TRIAD",
                "1109 / 110701 / 2109 — مرزبندی کنترل مالیات ورودی و دارایی بازیافت‌پذیر",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "1109 کنترل/تجمیع مالیات خرید هنگام دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت فقط پس از اثبات شرایط قانونی بازیافت است؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در GL شناسایی می‌شود: ابتدا در 1109 قابل ردیابی است و مبلغ بازیافت‌پذیر با reclassification نسخه‌دار به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت به Cost Layer موجودی یا هزینه واقعی تخصیص می‌یابد.",
                new[] { "1109", "110701", "2109" },
                new[]
                {
                    "تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار و طبقه‌بندی recoverable/non-recoverable برای هر کالا/خدمت/مؤدی.",
                    "پیاده‌سازی TaxLine identity، reclassification 1109→110701 و تست عدم دوباره‌شماری و برگشت.",
                    "TaxMode=0 فعلی باید تمام TaxLine/TaxPostingها را متوقف نگه دارد."
                },
                new[] { "Migration-0046", "WP06-7C-v0.4", "WP06-7B-v0.2-FE-06", "WP06-7B-v0.2-FE-27" }),

            Entry(
                "COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE",
                "TaxMode=0 — دروازه قانونی و عملیاتی مالیات",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "در R1، TaxMode=0 رفتار نرم‌افزار است: هیچ TaxLine/TaxPosting از UI/API/Manual/Import/Integration/Retry و هیچ e-invoice/TaxIntegration تولید نمی‌شود. این مقدار نرخ قانونی صفر، معافیت یا اعلام عدم شمول نیست. هر TaxMode مثبت نیازمند Legal Gate و Tax Matrix نسخه‌دار/تاریخ‌دار با منبع قانونی جاری و آزمون همه کانال‌هاست.",
                new[] { "110701", "1109", "2109" },
                new[]
                {
                    "تعیین وضعیت و طبقه مالیاتی کسب‌وکار و شناسه کالا/خدمت قبل از هر TaxMode مثبت.",
                    "ایجاد Tax Matrix version/effective-date و منبع قانونی برای هر قلم؛ نرخ یا استثنا hard-code نشود.",
                    "تا عبور از Legal Gate، TaxMode=0 و e-invoice/TaxIntegration خاموش می‌مانند."
                },
                new[] { "MDG-ARCH-MASTER-001-v3.0.4-P29", "WP06-7B-v0.2-FE-27", "Migration-0046" }),

            Entry(
                "COA-REMAINING-EFFECTIVE-DATE-POLICY",
                "EffectiveFrom/EffectiveTo — تاریخ اثر نسخه‌دار حساب‌ها",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "EffectiveFrom/EffectiveTo برای هر AccountDefinition باید از منبع معتبر یا تصمیم صریح مالک با تاریخ دقیق بیاید؛ زمان migration، ایجاد رکورد یا تصویب این تصمیم به‌تنهایی تاریخ اثر حساب نیست. هر سند نهایی نسخه دقیق AccountDefinition را نگه می‌دارد؛ تغییر آینده نسخه append-only جدید می‌سازد و اسناد گذشته را بازتفسیر نمی‌کند. برای هیچ حساب باز، تاریخ واحد یا پیش‌فرض سراسری ساخته نمی‌شود.",
                new[] { "110701", "1109", "2109", "2114", "3101", "3102", "3103", "3104", "3105", "4107", "5106", "4201", "4202", "4203", "6104" },
                new[]
                {
                    "بازیابی تاریخ اثر از منبع حساب/قرارداد/قانون یا ثبت تاریخ صریح آینده‌نگر با تصمیم جداگانه مالک.",
                    "تکمیل temporal validation، عدم retroactive mutation و FK نسخه تعریف در JournalLine.",
                    "تا ثبت تاریخ مستند، EffectiveFrom unresolved می‌ماند و Posting مرتبط BLOCKED است."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "Migration-0060", "Migration-0059" }),

            Entry(
                "COA-REMAINING-EQUITY-3101-3105",
                "3101–3105 — نقش و سمت عادی طراحی حقوق مالکانه",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "Nature هر پنج حساب در سطح طراحی Equity است: 3101 سرمایه مالک/Credit؛ 3102 جاری مالک با تفکیک Owner/Party و Either؛ 3103 برداشت مالک با نقش ContraEquity، اما Nature=Equity و Debit؛ 3104 نتیجه سال جاری با Either و فقط بستن سیستمی؛ 3105 تعدیلات سنواتی با Either و فقط اصلاح دوره قبل با سند اصلاحی و مرجع دوره. تصمیم جدید، ابهام پیشین 3105 را فقط در سطح نقش و جهت طراحی supersede می‌کند؛ هیچ صفتی به همین علت VERIFIED یا قابل Posting نمی‌شود. 3199 کنترل موقت افتتاحیه باقی می‌ماند و هیچ انتقال خودکار به حقوق مالکانه ندارد.",
                new[] { "3101", "3102", "3103", "3104", "3105", "3199" },
                new[]
                {
                    "تکمیل source lineage، AccountClass، EffectiveFrom/To و اسناد مانده افتتاحیه هر حساب.",
                    "تکمیل Owner/Party Subledger برای 3102، کنترل دستی و رویدادهای سیستمی برای 3104/3105 و قاعده دوره/اصلاح سنواتی.",
                    "تکمیل FE-28/FE-34/FE-38، آزمون بستن تکرارپذیر و انتقال کنترل‌شده از 3199؛ هر پنج حساب No Posting می‌مانند."
                },
                new[] { "MDG-ARCH-MASTER-001-v3.0.4-P02", "Migration-0045-COA-S4-EQUITY-3101-3105", "WP06-7B-v0.2-FE-34", "WP06-7B-v0.2-FE-38" }),

            Entry(
                "COA-REMAINING-REASONCODE-4201-4203",
                "4201–4203 — مالکیت کاتالوگ ReasonCode و تفکیک چرخه‌ها",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "4201=Sales Return، 4202=تعدیل صورتحساب/قرارداد غیر از برگشت و تخفیف، 4203=Sales Discount؛ Nature=ContraRevenue و NormalBalance=Debit برای هر سه در سطح طراحی. کاتالوگ ReasonCode باید در مالک Sales/Pricing، بسته، نسخه‌دار و تاریخ‌دار باشد؛ Accounting فقط شناسه/نسخه reason و سند مبدأ را مصرف می‌کند. تا زمان وجود کاتالوگ، هیچ reason value یا OTHER ساختگی پذیرفته نمی‌شود و سه حساب canonical_status=DRAFT می‌مانند. برگشت فیزیکی FE-10b و Refund FE-12 مستقل‌اند.",
                new[] { "4201", "4202", "4203" },
                new[]
                {
                    "ایجاد کاتالوگ بسته و نسخه‌دار ReasonCode در مالک Sales/Pricing؛ هیچ مقدار generic OTHER مجاز نیست.",
                    "تکمیل نگاشت دوجهته ReasonCode→FE→420x، سند مبدأ/ردیف، مجوز تخفیف/اصلاح، Tax treatment و برگشت جزئی/کامل.",
                    "تکمیل FE-10/FE-10b/FE-12/FE-13 و تست برگشت فیزیکی، credit note و cash refund به‌صورت مجزا."
                },
                new[] { "Migration-0045-COA-S4-CONTRA-REVENUE", "WP06-7B-v0.2-FE-13", "WP06-7D-v0.2-GATE-014" }),

            Entry(
                "COA-REMAINING-SERVICE-GRNI-2114",
                "2114 — بدهی خدمت تأییدشده؛ منع Posting بدون counterpart مجاز در R1",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "2114 فقط بدهی خدمت دریافت‌شده/تأییدشده با تعهد پرداخت اثبات‌پذیر است؛ 2101 برای خرید فاکتورشده و 2103 فقط برای GRNI کالای فیزیکی است؛ 2110 جایگزین هیچ‌یک نیست. با توجه به P-22، منع WIP در 110807 در R1 و BLOCKED بودن 5103، تا تعیین counterpart بدهکار مجاز و لحظه شناخت هزینه/دارایی، 2114 در R1 DESIGN_ONLY و No Posting می‌ماند و هیچ Journal یک‌طرفه‌ای مجاز نیست.",
                new[] { "2114", "2101", "2103", "2110", "5103", "110807" },
                new[]
                {
                    "ثبت خدمت واقعی، پذیرش، SupplierParty و تعهد پرداخت قابل اثبات؛ PO به‌تنهایی کافی نیست.",
                    "تعیین رویداد و counterpart با رعایت P-22 و بدون استفاده از 110807/5103 به‌عنوان fallback.",
                    "تکمیل FE-20، invoice settlement/credit note/reversal، Subledger و آزمون اتمیک قبل از هر Posting Release."
                },
                new[] { "Migration-0045-COA-S4-FE20-2114", "WP06-7C-v0.4", "WP06-7B-v0.2-FE-20", "MDG-ARCH-MASTER-001-v3.0.4-P22" }),

            Entry(
                "COA-REMAINING-REFUND-2115",
                "2115 — پیشنهاد نقش Refund Payable بدون ایجاد/رزرو حساب",
                CoaConflictResolutionStatus.CandidateNotCreated,
                "پیشنهاد طراحی آینده 2115 یک بدهی مستقل استرداد وجه مشتری است، نه 2107 (دریافت ناشناس/تخصیص‌نیافته)، نه 2105 (پیش‌دریافت مشتری) و نه برگشت فیزیکی کالا. در صورت تصویب مستقل، Nature=Liability و NormalBalance=Credit و Subledger دارای RefundId، CustomerPartyId، OriginalSalesDocument/Line، RefundAuthorizationId و PaymentAttempt/PaymentId خواهد بود. تعهد بازپرداخت با مجوز و مبلغ قابل اثبات شناسایی می‌شود؛ پرداخت موفق بدهی را تسویه می‌کند و تلاش ناموفق بدهی را باز نگه می‌دارد. این تصمیم اجازه ایجاد، رزرو یا استفاده از 2115 نیست.",
                new[] { "2115", "2107", "2105" },
                new[]
                {
                    "تصمیم مستقل مالک برای ایجاد/رزرو 2115 و تعیین Parent/Level/EffectiveFrom با منبع صریح.",
                    "تأیید قرارداد Treasury/Sales برای refund authorization، cash-vs-credit, success/failure, reversal و idempotency.",
                    "آزمون اتصال به فروش اصلی، سقف cumulative refund، عدم ایجاد وجه صرفاً از برگشت فیزیکی و تطبیق Subledger/GL."
                },
                new[] { "Migration-0045-COA-S4-CUSTOMER-REFUND-2115", "WP06-7B-v0.2-FE-12", "MDG-ARCH-MASTER-001-v3.0.4-FE-12" }),

            Entry(
                "COA-REMAINING-LANDED-COST-O39",
                "6104 / P-12 / O-39 — عدم تعیین حد اهمیت ریالی بدون منبع",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "6104 حساب هزینه اداری/عمومی است و مقصد عمومی Landed Cost نیست. هزینه تکمیلی فقط اگر جدا از فاکتور، مستقیم، مستند و قابل انتساب به کالای مشخص باشد، با Allocation Basis متناسب با نوع هزینه به Cost Layer همان کالا تخصیص می‌یابد؛ مبلغی که قبلاً در فاکتور خرید منظور شده دوباره سرمایه‌ای نمی‌شود. هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی به هزینه مربوط می‌رود، نه خودکار به 6104. O-39/P-12 هنوز هیچ حد اهمیت ریالی پذیرفته‌شده‌ای ندارد؛ تا تصویب منبع یا تصمیم مستقل، هیچ آستانه عددی حدسی اعمال نمی‌شود.",
                new[] { "6104", "110801" },
                new[]
                {
                    "تکمیل ماتریس نوع هزینه (حمل، بیمه، گمرک، کارمزد و سایر) با direct attribution و عدم تکرار هزینه داخل فاکتور.",
                    "تعیین Allocation Basis و CostLayer identity برای هر نوع هزینه و آزمون جمع/تخصیص/برگشت.",
                    "تعیین تکلیف حد اهمیت O-39 فقط از منبع معتبر یا تصمیم مستقل؛ تا آن زمان threshold ریالی تعریف نمی‌شود."
                },
                new[] { "MDG-ARCH-MASTER-001-v3.0.4-P12", "O-39", "WP06-7B-v0.2-FE-15", "WP06-7C-v0.4" }),

            Entry(
                "COA-REMAINING-PSP-110302",
                "110302 — جداسازی مانده‌های بدهکار/بستانکار PSP و عدم خالص‌سازی",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "سیاست دوطرفه 110302 پذیرفته است: مانده بدهکار (receivable from PSP) و مانده بستانکار (funds/settlement payable to PSP) باید در دو سطر مستقل گزارش شوند؛ خالص‌کردن آن‌ها یا تهاتر با 1110 وجه نقد فیزیکی در راه ممنوع است. تطبیق هر سمت باید به تراکنش PSP، settlement batch و ردیف بانک لینک شود.",
                new[] { "110302", "1110" },
                new[]
                {
                    "تکمیل گزارش دوطرفه و reconciliation مستقل هر سمت به PSP Subledger و GL.",
                    "آزمون gross/net fee، settlement، chargeback، reversal و عدم دوباره‌شماری."
                },
                new[] { "WP06-7C-v0.4", "O-62", "Migration-0046" }),

            Entry(
                "COA-REMAINING-P18-7101",
                "7101 / P-18 — منع ایجاد حساب و اثر مالی تا احراز منبع تضمین چک",
                CoaConflictResolutionStatus.CandidateNotCreated,
                "تا دریافت منبع معتبر P-18/COA و تعیین ماهیت، NormalBalance و Statement Mapping، حساب 7101 یا هر حساب تضمین جایگزین ایجاد/رزرو نمی‌شود و ابزار چک تضمین هیچ اثر بر وجه نقد، دریافتنی، بدهی یا Credit Exposure ندارد. چک تضمین وجه وصول‌شده یا تسویه‌شده نیست.",
                new[] { "7101" },
                new[]
                {
                    "بازیابی و پذیرش منبع معتبر P-18/COA و تعیین lifecycle، owner، Nature/NormalBalance و statement mapping.",
                    "آزمون مثبت/منفی جداسازی Cheque Instrument از Cash/AR/Exposure؛ تا آن زمان هیچ journal یا limit reduction."
                },
                new[] { "MDG-ARCH-MASTER-001-v3.0.4-P18", "O-58" }),

            Entry(
                "COA-REMAINING-2110",
                "2110 — نقش مستقل تأییدنشده؛ عدم جایگزینی 2114/2103",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "2110 فقط عنوان Accrued Expenses Payable دارد و نقش مستقل آن در مدل/منبع فعلی اثبات نشده است؛ جایگزین بدهی کالای GRNI در 2103 یا بدهی خدمت GRNI طراحی‌شده در 2114 نیست. تا اثبات counterparty، recognition trigger، Subledger و عدم هم‌پوشانی، 2110 برای رویدادهای FE-06/FE-20 استفاده نمی‌شود.",
                new[] { "2110", "2103", "2114" },
                new[]
                {
                    "تعیین نمونه اقتصادی مستقل، منبع سند، زمان شناخت، طرف حساب و aging policy.",
                    "اثبات عدم هم‌پوشانی با AP invoice، goods GRNI و service GRNI و اخذ تصمیم مستقل مالک."
                },
                new[] { "WP06-7C-v0.4", "Migration-0046", "WP06-7B-v0.2-FE-20" }),

            Entry(
                "COA-REMAINING-POSTING-RELEASE-BOUNDARY",
                "81 حساب / Manual / Automatic — تفکیک تکمیل سیاست از مجوز Posting",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "هیچ حسابی صرفاً با account_status=ACTIVE یا تأیید طراحی قابل ثبت نمی‌شود. Manual Journal فقط با Canonical evidence کامل، تاریخ اثر معتبر، exact definition version، Owner decision، مجوز/SoD و guard دیتابیس؛ Automatic Posting فقط با FE Rule مثبت و نسخه‌دار، Source Validator، Subledger/Atomicity proof، replay/reversal tests و Posting Release مستقل قابل فعال‌سازی است. تا آن زمان هر دو کانال BLOCKED هستند.",
                new[] { "110701", "1109", "2109", "2114", "3101", "3102", "3103", "3104", "3105", "4107", "5106", "4201", "4202", "4203", "6104" },
                new[]
                {
                    "تکمیل 30 فیلد Canonical هر AccountDefinition و تمام شواهد required verified.",
                    "تکمیل FE↔COA↔Test traceability و zero orphan scan.",
                    "تأیید مستقل ناظر و Posting Release جداگانه برای هر کانال/دامنه."
                },
                new[] { "Migration-0058", "Migration-0059", "Migration-0060", "Migration-0061", "WP06-7B-v0.2", "WP06-7D-v0.2" })
        });

    public static IReadOnlyList<CoaStage1ConflictResolution> All => Entries;

    public static CoaStage1ConflictResolution? Find(string conflictId) =>
        Entries.SingleOrDefault(item =>
            string.Equals(item.ConflictId, conflictId, StringComparison.Ordinal));
}
