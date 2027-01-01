using System;
using System.Collections.Generic;
using System.Linq;

namespace MDGsm.Accounting.Domain;

/// <summary>
/// Describes the policy disposition of a Stage 1 COA conflict. This catalog is
/// decision evidence only; it is deliberately not a Posting authorization source.
/// </summary>
public enum CoaConflictResolutionStatus
{
    PolicyResolvedCanonicalBlocked,
    RoleResolvedLifecycleBlocked,
    DesignAcceptedBlocked,
    PartiallyResolvedBlocked,
    CandidateNotCreated,
    ProhibitedIdentifier,
    Superseded,
    ExplicitlyRejected
}

public sealed record CoaStage1ConflictResolution(
    string ConflictId,
    string Subject,
    IReadOnlyList<string> AccountCodes,
    CoaConflictResolutionStatus Status,
    string AcceptedResolution,
    IReadOnlyList<string> RemainingBlockers,
    IReadOnlyList<string> SourceReferences)
{
    public const string DecisionReference = "COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001";
    public const int DecisionVersion = 1;

    // Owner approval of policy does not grant Posting, account creation, or runtime activation.
    public bool PostingReleaseGranted => false;
    public bool AccountCreationGranted => false;
    public bool RuntimeActivationGranted => false;
}

/// <summary>
/// Immutable, executable projection of the Product Owner's 2026-12-30 approval
/// of the Stage 1 COA conflict-resolution proposals. Unknown Canonical facts
/// remain explicit blockers; no account or Posting rule is enabled here.
/// </summary>
public static class CoaStage1ConflictResolutionCatalog
{
    public const string DecisionReference = CoaStage1ConflictResolution.DecisionReference;
    public const int DecisionVersion = CoaStage1ConflictResolution.DecisionVersion;
    public static DateOnly DecisionDate { get; } = new(2026, 12, 30);

    private static IReadOnlyList<string> ReadOnly(params string[] values) =>
        Array.AsReadOnly(values);

    private static CoaStage1ConflictResolution Entry(
        string id,
        string subject,
        CoaConflictResolutionStatus status,
        string resolution,
        string[] accountCodes,
        string[] blockers,
        string[] sources) =>
        new(
            id,
            subject,
            ReadOnly(accountCodes),
            status,
            resolution,
            ReadOnly(blockers),
            ReadOnly(sources));

    private static readonly IReadOnlyList<CoaStage1ConflictResolution> Entries =
        Array.AsReadOnly(new[]
        {
            Entry(
                "COA-110701-TAX-ROLE",
                "110701 — تعارض عنوان پیش‌پرداخت تأمین‌کننده با نقش مالیات خرید قابل استرداد",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "نقش مورد قبول مالک برای 110701 مالیات خرید قابل استرداد (Recoverable Purchase Tax) است، نه پیش‌پرداخت تأمین‌کننده. تعارض عنوان قدیمی باید با نسخه عنوان دو‌زبانه جدید و پیوند شواهد رفع شود؛ عنوان و نسخه تاریخی قبلی حذف یا بازنویسی نمی‌شود.",
                new[] { "110701" },
                new[]
                {
                    "ثبت نسخه جدید عنوان فارسی/انگلیسی با زنجیره شواهد و حفظ تاریخچه عنوان قبلی.",
                    "تعیین TaxModeConstraint در سطح حساب؛ TaxMode فقط در FinancialEvent و TaxTreatment فقط در Tax Matrix نسخه‌دار/تاریخ‌دار.",
                    "تکمیل crosswalk دوطرفه FE-06/FE-27 و آزمون‌های مالیات ورودی؛ تا آن زمان Posting مسدود است."
                },
                new[] { "OWN-7C-043", "WP06-7C-v0.4", "WP06-7B-v0.2", "COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001" }),

            Entry(
                "COA-6104-LANDED-COST",
                "6104 — مرزبندی هزینه اداری/عمومی با هزینه تکمیلی خرید",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "6104 برای هزینه‌های اداری/عمومی است و حساب عمومی Landed Cost نیست. هزینه تکمیلی فقط وقتی مستقیماً به تحصیل و آماده‌سازی کالای مشخص مربوط و طبق مبنای تخصیص مصوب قابل ردیابی باشد به Cost Layer همان کالا سرمایه‌ای می‌شود؛ هزینه‌ای که معیار سرمایه‌ای‌سازی را ندارد طبق ماهیت واقعی خود هزینه می‌شود، نه با انتقال صوری به 6104.",
                new[] { "6104", "110801" },
                new[]
                {
                    "تکمیل سیاست مصوب تفکیک حمل، بیمه، گمرک و سایر هزینه‌ها بر اساس ماهیت اقتصادی.",
                    "تعیین مبنای تخصیص، شناسه Cost Layer، گردکردن و جلوگیری از سرمایه‌ای‌سازی تکراری.",
                    "تکمیل FE-15، پیوند خرید/رسید/فاکتور و آزمون‌های سرمایه‌ای‌سازی در برابر شناسایی هزینه."
                },
                new[] { "WP06-7B-v0.2", "WP06-7B-7C-7D-INTEGRATED-v0.6", "OWN-7C-043" }),

            Entry(
                "COA-CHEQUE-LIFECYCLE",
                "110401–110404 — نقش‌های چرخه چک",
                CoaConflictResolutionStatus.RoleResolvedLifecycleBlocked,
                "نقش‌ها تثبیت می‌شوند: 110401 چک دریافتی نزد صندوق؛ 110402 چک واگذارشده به بانک؛ 110403 چک در جریان وصول؛ 110404 چک برگشتی در انتظار تعیین تکلیف. برگشت واقعی و تأییدشده فقط یک‌بار طلب اصلی را بازسازی می‌کند؛ انتقال یا برگشت نباید مانده را دوباره‌شماری کند.",
                new[] { "110401", "110402", "110403", "110404" },
                new[]
                {
                    "تطبیق نسخه عنوان/صفات منبع با نقش‌های مصوب و تعریف Subledger و تاریخچه وضعیت.",
                    "تعریف transitionهای مجاز، مدارک بانک/وصول/برگشت و کنترل انتقال یکتا.",
                    "تکمیل FE-14 و آزمون عدم دوباره‌شماری و بازسازی یک‌باره دریافتنی؛ Posting فعلاً مسدود است."
                },
                new[] { "OWN-7C-004-R1", "WP06-7C-v0.4", "WP06-7B-v0.2", "Migration-0045-FE-14" }),

            Entry(
                "COA-TAX-CONTROL-110701-1109-2109",
                "110701 / 1109 / 2109 — قرارداد کنترل مالیات ورودی و خروجی",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "تقسیم نقش به‌صورت طراحی تثبیت می‌شود: 1109 حساب کنترل/تجمیع مالیات خرید در مرحله دریافت و طبقه‌بندی TaxLine است؛ 110701 دارایی مالیات خرید قابل‌بازیافت است و فقط پس از اثبات قابلیت بازیافت قانونی و انطباق TaxMode/Tax Matrix به آن منتقل می‌شود؛ 2109 کنترل مالیات فروش/پرداختنی خروجی است. هر TaxLine با شناسه یکتا فقط یک‌بار در مانده GL شناسایی می‌شود: مبلغ ابتدا در 1109 قابل ردیابی است و در صورت احراز شرایط با سند reclassification نسخه‌دار از 1109 به 110701 منتقل می‌شود؛ مانده همان TaxLine نباید هم‌زمان در هر دو حساب دوباره‌شماری شود. بخش غیرقابل‌بازیافت بر اساس ماهیت اقتصادی به Cost Layer موجودی یا هزینه مربوط تخصیص می‌یابد. این تفکیک، TaxMode مثبت یا اجرای مالیات را فعال نمی‌کند.",
                new[] { "110701", "1109", "2109" },
                new[]
                {
                    "تکمیل Tax Matrix نسخه‌دار/تاریخ‌دار برای TaxTreatment و تعیین FinancialEvent.TaxMode مستقل از AccountDefinition؛ هر دو با منبع قانونی و تاریخ اثر معتبر.",
                    "پیاده‌سازی TaxLine identity و reclassification نسخه‌دار 1109→110701 فقط پس از اثبات قابلیت بازیافت؛ همراه برگشت و idempotency.",
                    "اثبات عدم دوباره‌شماری در Tax Subledger، خرید، فروش، اظهارنامه و برگشت؛ TaxMode=0 باید همه Tax Lineها و TaxPostingها را ببندد."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "OWN-7C-043", "Migration-0042" }),

            Entry(
                "COA-INVENTORY-TRADEIN-BOUNDARY",
                "110801–110806 / 110803 / 2111 — کنترل GL موجودی و Trade-In",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "110801 تنها کنترل GL موجودی است؛ 110802 تا 110806 طبقه‌بندی‌های زیرمعین موجودی‌اند و GL مستقل موازی نیستند. 110803 موجودی دستگاه کارکرده/Trade-In را فقط پس از احراز مالکیت و پذیرش مستقل نگه می‌دارد. 2111 بدهی مستقل Trade-In به فروشنده است و با موجودی 110803 تهاتر یا خالص نمی‌شود.",
                new[] { "110801", "110802", "110803", "110804", "110805", "110806", "2111" },
                new[]
                {
                    "تکمیل قرارداد Inventory Subledger، مالک داده و ابعاد لازم برای هر دسته.",
                    "تکمیل TradeInId و پیوند دو سند مستقل موجودی و بدهی، با رسید/پذیرش و مدرک مالکیت.",
                    "آزمون اتمیک بودن موجودی و دفترکل، ارزش‌گذاری، برگشت، شکست جزئی و جلوگیری از تهاتر 110803/2111."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "WP06-7D-v0.2", "Migration-0046" }),

            Entry(
                "COA-INVENTORY-SHORTAGE-SUSPENSE",
                "110808 / 620201 / 2113 / 610801 — کسری و مازاد شمارش",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "110808 محل تعلیق کسری موجودی است؛ 620201 با account_status=ACTIVE مصوب Migration 0051 همچنان شناسه تاریخی با محدودیت Canonical/No Posting است و مسیر موازی کسری نیست؛ 2113 محل تعلیق مازاد شمارش است و درآمد خودکار ایجاد نمی‌کند. انتقال به 610801 فقط پس از شمارش/بررسی مستقل، اثبات علت و انتساب قطعی و تأیید لازم مجاز خواهد بود.",
                new[] { "110808", "620201", "2113", "610801" },
                new[]
                {
                    "تکمیل مالکیت مانده، مدارک شمارش و بازشماری، تأیید مستقل و قاعده رفع تعلیق.",
                    "تفکیک زیان قطعی از اختلاف تعلیقی و جلوگیری از شناسایی هم‌زمان در 110808 و 610801.",
                    "تکمیل FE-16 و آزمون‌های مثبت/منفی، aging و clearing."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "OWN-7C-043", "Migration-0045-FE-16" }),

            Entry(
                "COA-UNALLOCATED-IN-OUT-SEPARATION",
                "110703 در برابر 2107 — پرداخت خروجی و دریافت ورودی تخصیص‌نیافته",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "110703 فقط برای پرداخت خروجی تخصیص‌نیافته است؛ 2107 فقط برای دریافت ورودی تخصیص‌نیافته است. دو جهت جریان مستقل‌اند و نباید با هم تهاتر، خالص‌سازی یا به‌جای Refund Payable استفاده شوند.",
                new[] { "110703", "2107" },
                new[]
                {
                    "تکمیل source document، مالک جریان، ابعاد تخصیص، aging و trigger تخصیص/برگشت هر دو سمت.",
                    "تکمیل FE-03/04/05 و FE-12 و آزمون عدم netting و تخصیص/برگشت تکراری."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "WP06-7B-v0.2" }),

            Entry(
                "COA-CASH-IN-TRANSIT-VS-PSP",
                "1110 در برابر 110302 — وجه نقد فیزیکی در راه و clearing PSP",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "1110 فقط برای وجه نقد فیزیکی در راه است؛ 110302 کنترل clearing مربوط به PSP است. جانشینی یا خالص‌سازی این دو ممنوع است. تطبیق PSP باید مسیر سه‌طرفه دفتر تراکنش سامانه، گزارش تسویه PSP و ردیف صورتحساب بانک را حفظ کند.",
                new[] { "1110", "110302" },
                new[]
                {
                    "تکمیل persistence منابع PSP و بانک، شناسه‌های Provider/Settlement/Transfer و سمت تسویه.",
                    "تکمیل تطبیق سه‌طرفه، کارمزد ناخالص/خالص و آزمون عدم تهاتر با وجه نقد فیزیکی."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "Migration-0046" }),

            Entry(
                "COA-SUPPLIER-PAYABLE-GRNI",
                "2101 / 2103 / 2110 / 2114 — تفکیک بدهی فاکتورشده و GRNI",
                CoaConflictResolutionStatus.PartiallyResolvedBlocked,
                "2101 بدهی خرید فاکتورشده است؛ 2103 بدهی کالای دریافت‌شده/GRNI کالا است؛ 2114 فقط نامزد بدهی خدمت دریافت‌شده و تأییدشده اما فاکتورنشده، با تعهد پرداخت قابل اثبات است و در وضعیت طراحی باقی می‌ماند؛ 2110 جایگزین 2114 یا 2103 نیست و تا اثبات نقش مستقل، مسدود می‌ماند.",
                new[] { "2101", "2103", "2110", "2114" },
                new[]
                {
                    "تکمیل FE-20 برای 2114: دریافت و تأیید خدمت، طرف قرارداد، تعهد پرداخت و زمان شناسایی.",
                    "تعیین والد، Nature، NormalBalance، Subledger و تاریخ اثر برای 2114 فقط با منبع صریح.",
                    "اثبات تفکیک فاکتور، رسید کالا، خدمت و برگشت/اصلاح؛ همه حساب‌ها تا تکمیل شواهد Posting-blocked می‌مانند."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "OWN-7C-043", "Migration-0045-FE-20" }),

            Entry(
                "COA-CUSTOMER-REFUND-2115",
                "2115 و 2107 — بدهی استرداد مشتری",
                CoaConflictResolutionStatus.CandidateNotCreated,
                "2115 فقط نامزد مستقل Refund Payable است و هنوز حساب/شناسه/تعریف آن ایجاد نمی‌شود. 2107 دریافت ورودی تخصیص‌نیافته است، نه بدهی بازپرداخت مشتری. این دو نقش باید در چرخه استرداد، شکست پرداخت و تسویه کاملاً جدا بمانند.",
                new[] { "2115", "2107" },
                new[]
                {
                    "اثبات مستقل Nature، نقش، والد، Subledger، رویدادهای مجاز و عدم تداخل با Treasury/Finance.",
                    "تصویب چرخه کامل Refund، شکست/برگشت پرداخت، مجوز، idempotency و آزمون‌های مرتبط پیش از ایجاد هر حساب."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7B-v0.2", "WP06-7C-v0.4" }),

            Entry(
                "COA-EQUITY-3101-3105-OPENING-3199",
                "3101–3105 و 3199 — حقوق مالکانه و کنترل افتتاحیه",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "پیشنهاد طراحی مالک پذیرفته شد: 3101 سرمایه مالک با Nature=Equity و NormalBalance=Credit؛ 3102 حساب جاری مالک با تفکیک Party و NormalBalance=Either؛ 3103 برداشت مالک/ContraEquity با NormalBalance=Debit؛ 3104 نتیجه سال جاری با NormalBalance=Either و بستن سیستمی؛ 3105 تعدیلات سنواتی با NormalBalance=Either و رویداد اصلاحی مستند. 3199 فقط کنترل موقت افتتاحیه است و سرمایه، درآمد یا حساب دائمی حقوق مالکانه نیست. این صفات فعلاً در سطح DESIGN_ONLY هستند و به‌تنهایی Nature/NormalBalance نهایی، تاریخ اثر، مانده افتتاحیه یا مجوز ثبت Canonical را VERIFIED نمی‌کنند.",
                new[] { "3101", "3102", "3103", "3104", "3105", "3199" },
                new[]
                {
                    "تکمیل نگاشت مصوب سرمایه/جاری مالک/برداشت/نتیجه سال/تعدیلات سنواتی و مستندات مانده افتتاحیه.",
                    "تعیین Subledger/Party، ابعاد، NormalBalance نهایی، رویدادهای بستن و بازگشایی و idempotency.",
                    "تکمیل FE-34 و آزمون انتقال کنترل‌شده از 3199؛ تا آن زمان هر پنج حساب حقوق مالکانه مسدود هستند."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "WP06-7B-v0.2", "FE-34" }),

            Entry(
                "COA-CONTRA-REVENUE-4201-4203",
                "4201–4203 — تفکیک برگشت فروش، سایر کاهنده‌ها و تخفیف",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "ترتیب طراحی پذیرفته‌شده: 4201 برگشت فروش؛ 4202 سایر کاهنده‌های درآمد به‌جز برگشت و تخفیف؛ 4203 تخفیف. ماهیت طراحی هر سه Contra Revenue با سمت عادی بدهکار است؛ canonical_status=DRAFT آنها حفظ می‌شود و account_status=ACTIVE مصوب Migration 0051 به معنی مجوز ثبت نیست. این تصمیم جای ReasonCode یا crosswalk اجرایی رویداد را نمی‌گیرد.",
                new[] { "4201", "4202", "4203" },
                new[]
                {
                    "تکمیل ReasonCodeهای متمایز و نگاشت هر علت به FE و سند مبنا.",
                    "تکمیل اثر مالیاتی، مجوز/سقف تخفیف، برگشت جزئی/کامل و آزمون عدم ثبت دوگانه.",
                    "حفظ Draft و BLOCKED تا تکمیل Canonical، تاریخ اثر و آزمون‌های FE-10/10b/13."
                },
                new[] { "WP06-7C-v0.4", "WP06-7B-v0.2", "FE-13", "COA-STAGE1-OWNER-DECISIONS-002" }),

            Entry(
                "COA-110807-R1-NO-WIP",
                "110807 — منع استفاده در R1",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "110807 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting مصوب R1 حفظ می‌شود؛ از آن به‌عنوان WIP، دارایی تعمیر یا حساب واسط عملیات تعمیر استفاده نمی‌شود. تاریخچه حفظ می‌شود و هر دامنه آتی نیازمند قرارداد مستقل و تصمیم صریح است.",
                new[] { "110807" },
                new[]
                {
                    "هر پیشنهاد آینده برای WIP نیازمند تعیین مالکیت/کنترل، لحظه شناسایی، قرارداد RepairOperations و مرز موجودی/هزینه مستقل است."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "FE-09", "FE-32" }),

            Entry(
                "COA-ROUNDING-4107-5106-6205",
                "4107 / 5106 / 6205 — حساب‌های سود و زیان گردکردن",
                CoaConflictResolutionStatus.DesignAcceptedBlocked,
                "4107 برای سود گردکردن و 5106 برای زیان گردکردن از هم جدا می‌مانند؛ 5106 با Nature=Expense و NormalBalance=Debit فقط در سطح طراحی پذیرفته شده است. 6205 با account_status=ACTIVE مصوب Migration 0051 همچنان نقش تاریخی و محدودیت Canonical/No Posting خود را حفظ می‌کند و جایگزین زیان گردکردن نیست. گردکردن در سطح کل سند، یک‌بار با AwayFromZero و حداکثر اختلاف مطلق 1 ریال برای هر سند انجام می‌شود؛ نه در هر ردیف.",
                new[] { "4107", "5106", "6205" },
                new[]
                {
                    "اثبات عدم برخورد شناسه/نقش در کل Namespace کدینگ و تطبیق با تعریف نسخه‌دار هر دو حساب.",
                    "تعیین تاریخ اثر، رویدادهای مجاز، محل محاسبه و آزمون مبلغ صحیح/مرزی و برگشت؛ 5106 همچنان DESIGN_ONLY و Posting-blocked است."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "WP06-7B-v0.2", "O-09" }),

            Entry(
                "COA-6204-HISTORICAL",
                "6204 — شناسه تاریخی با محدودیت Canonical/No Posting",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "6204 طبق Migration 0051 دارای account_status=ACTIVE است، اما محدودیت Canonical/No Posting و عدم بازاستفاده از شناسه حفظ می‌شود. کد جایگزین ساخته نمی‌شود مگر آنکه یک سناریوی مستقل، نقش جدید و تصمیم جداگانه مالک مستند شود.",
                new[] { "6204" },
                new[]
                {
                    "هیچ حساب/کد جایگزین بدون پرونده نقش مستقل و اثبات عدم هم‌پوشانی ایجاد نمی‌شود."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "O-05" }),

            Entry(
                "COA-CANDIDATE-110301-620202",
                "110301 و 620202 — معین‌های پیشنهادی ایجادنشده",
                CoaConflictResolutionStatus.CandidateNotCreated,
                "110301 و 620202 فقط نامزد بررسی‌اند؛ تا اثبات نقش عملیاتی مستقل، مالک مانده، والد، زیرمعین و عدم دوباره‌شماری با 110302/110801/110808/620201 ایجاد نمی‌شوند.",
                new[] { "110301", "620202", "110302", "110801", "110808", "620201" },
                new[]
                {
                    "برای هر نامزد، نقش مستقل و مسیرهای منبع/تطبیق/پاکسازی باید با شواهد و تست مستقل اثبات شود."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "Migration-0042" }),

            Entry(
                "COA-110809-PROHIBITED",
                "110809 — شناسه ممنوع",
                CoaConflictResolutionStatus.ProhibitedIdentifier,
                "110809 شناسه ممنوع است: AccountId، تعریف، عنوان عملیاتی، سرفصل، معین یا Posting Rule برای آن ایجاد نمی‌شود و هیچ جریان مالی حق استفاده از آن را ندارد.",
                new[] { "110809" },
                new[] { "کنترل ممنوعیت باید در Registry، migration، Domain، API و تمام مسیرهای Posting حفظ و با آزمون منفی پوشش داده شود." },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "Migration-0042" }),

            Entry(
                "COA-CANONICAL-RESTRICTIONS-2102-2106",
                "2102 و 2106 — محدودیت Canonical/No Posting و منع استفاده از 2106 برای دریافت تخصیص‌نیافته",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "2102 و 2106 طبق Migration 0051 دارای account_status=ACTIVE هستند؛ این وضعیت فنی هیچ مجوز Posting نمی‌دهد و محدودیت Canonical/No Posting مالکانه آنها حفظ می‌شود. تاریخچه حفظ می‌شود. نقش/عنوان 2106 «سایر بدهی‌های جاری» است، نه دریافت تخصیص‌نیافته و نه مقصد چنین دریافت‌هایی. دریافت ورودی تخصیص‌نیافته فقط 2107 است.",
                new[] { "2102", "2106", "2107" },
                new[]
                {
                    "حفظ account_status=ACTIVE فنی مصوب Migration 0051، همراه محدودیت Canonical/No Posting؛ هر تغییر نقش یا رفع محدودیت نیازمند شواهد و تصمیم مستقل مالک است.",
                    "تکمیل تطبیق سند مبنا، زیرمعین و aging برای 2107؛ هیچ مانده یا رویدادی بین 2106 و 2107 تهاتر نمی‌شود."
                },
                new[] { "COA-STAGE1-OWNER-DECISIONS-002", "WP06-7C-v0.4", "Migration-0042" }),

            Entry(
                "COA-STRUCTURAL-HEADERS-1104-1108",
                "1104 / 1106 / 1107 / 1108 — سرفصل‌های ساختاری",
                CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked,
                "این چهار حساب سرفصل ساختاری فعال و دارای فرزندند؛ Postable=false و DirectPostingAllowed=false باقی می‌مانند. Nature و NormalBalance فقط به‌صورت صریح NOT_APPLICABLE و با قاعده اجرایی Domain Gate 017 ثبت می‌شوند؛ هیچ سمت بدهکار/بستانکار استنباط نمی‌شود.",
                new[] { "1104", "1106", "1107", "1108" },
                new[]
                {
                    "AccountClass، تاریخ اثر و سایر صفات نامعلوم Canonical همچنان باید منبع‌دار تکمیل شوند.",
                    "دو کانال Manual Journal و Automatic Posting برای سرفصل‌ها و همه حساب‌ها همچنان BLOCKED هستند."
                },
                new[] { "COA-HEADERS-OWNER-DECISION-002", "COA-HEADER-NA-DOMAIN-RULE-0061", "Migration-0060", "Migration-0061" }),

            Entry(
                "COA-LEGACY-HEADER-TITLE-FINDINGS",
                "یافته‌های قدیمی عنوان Canonical سرفصل‌ها در Migration 0042",
                CoaConflictResolutionStatus.Superseded,
                "یافته‌های قدیمی که فقط NULL بودن ستون‌های legacy canonical_title_fa/en را برای 1104/1106/1107/1108 گزارش می‌کردند، برای مدل جاری Domain با TitleFa/TitleEn نسخه‌دار در Migration 0060 superseded هستند. این تصمیم مجوز پرکردن ساختگی ستون‌های legacy یا حذف سابقه ممیزی 0042 نیست.",
                new[] { "1104", "1106", "1107", "1108" },
                new[]
                {
                    "در رجیستر findings باید رابطه superseded-by-0060 ثبت شود؛ رکورد ممیزی 0042 append-only و دست‌نخورده می‌ماند."
                },
                new[] { "Migration-0042", "Migration-0060", "COA-81-ACCOUNT-TITLES-OWNER-APPROVAL-001" }),

            Entry(
                "COA-ROUNDING-THRESHOLD-O09",
                "O-09 — حد آستانه 100,000 ریال",
                CoaConflictResolutionStatus.ExplicitlyRejected,
                "آستانه 100,000 ریال صریحاً رد و از سیاست گردکردن حذف شده است؛ هیچ threshold حداقل مبلغی برای گردکردن اعمال نمی‌شود. قاعده پذیرفته‌شده فقط یک‌بار در سطح سند و حداکثر ±1 ریال برای کل سند است.",
                new[] { "4107", "5106" },
                new[] { "آزمون‌های integer-IRR باید نبود threshold و حد ±1 ریال در سطح سند را اثبات کنند؛ این سیاست به معنی اجازه Posting برای حساب‌ها نیست." },
                new[] { "O-09", "WP06-7B-v0.2" })
        });

    private static readonly IReadOnlyList<string> UnapprovedCreationCandidates =
        ReadOnly("2115", "110301", "620202");

    public static IReadOnlyList<string> AccountCreationBlockedCandidates => UnapprovedCreationCandidates;

    public static bool IsUnapprovedAccountCreationCandidate(string? accountCode) =>
        !string.IsNullOrWhiteSpace(accountCode) &&
        UnapprovedCreationCandidates.Contains(accountCode, StringComparer.Ordinal);

    public static IReadOnlyList<CoaStage1ConflictResolution> All =>
        Array.AsReadOnly(Entries.Concat(CoaStage1RemainingActivationDecisionCatalog.All).ToArray());

    public static CoaStage1ConflictResolution? Find(string conflictId) =>
        All.SingleOrDefault(item =>
            string.Equals(item.ConflictId, conflictId, StringComparison.Ordinal));

    public static IReadOnlyList<CoaStage1ConflictResolution> ForAccountCode(string accountCode)
    {
        if (string.IsNullOrWhiteSpace(accountCode))
            return Array.Empty<CoaStage1ConflictResolution>();

        return Array.AsReadOnly(All
            .Where(item => item.AccountCodes.Contains(accountCode, StringComparer.Ordinal))
            .ToArray());
    }
}
