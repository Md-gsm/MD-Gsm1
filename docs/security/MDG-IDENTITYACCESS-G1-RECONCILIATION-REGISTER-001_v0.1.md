# MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001
## رجیستر تعیین تکلیف اسناد، پذیرش مالکین و Gateهای IdentityAccess

| مشخصه | مقدار |
|---|---|
| شناسه | MDG-IDENTITYACCESS-G1-RECONCILIATION-REGISTER-001 |
| نسخه | 0.1 |
| تاریخ | 2026-12-01 |
| مرجع سیاستی | MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0 |
| PR حامل شواهد | #92 |
| وضعیت G1 | PARTIAL — BLOCKED ON CROSS-MODULE ACCEPTANCE AND INDEPENDENT REVIEW |
| وضعیت G2 | COMPLETE AT EXACT SHA `22751e132f7112191762c775511722b6e0a2f3c5` |
| `g1Authorized` | `false` |
| Runtime | `NOT_AUTHORIZED` |

---

## 1. هدف و حکم

این رجیستر، تعارض‌های سیاستی و وضعیت واقعی پذیرش قراردادهای وابسته به IdentityAccess را در تاریخ فوق ثبت می‌کند. این سند سیاست محصول جدیدی ایجاد نمی‌کند؛ مرجع سیاست محصول، سند مالک `MDG-IDENTITYACCESS-PERMISSION-MATRIX-001 v2.0` است.

**G1 هنوز بسته نیست.** تقدم ماتریس و سیاست محصول با v2.0 تعیین شده، اما پذیرش متقابل Organization، مالکیت/Resolver داده، Platform lock order، قرارداد AuditSecurity، شواهد Session منطبق با v2.0 و بازبینی مستقل هنوز کامل نشده‌اند.

## 2. تقدم اسناد و موارد superseded

از تاریخ پذیرش v2.0، فقط در دامنه سیاست‌های IdentityAccess، موارد زیر دیگر مرجع تصمیم جاری نیستند. فایل‌ها حذف یا بازنویسی نمی‌شوند و سوابق تاریخی باقی می‌مانند:

| سند/بخش تاریخی | حکم جاری |
|---|---|
| `identityaccess-permission-matrix-approval-fa.md` و ماتریس‌های قدیمی داخل `identityaccess-five-open-items-fa.md` | ماتریس Role/Permission/Grant جاری، v2.0 است؛ کلیدهای قدیمی مانند `persons.delete` و `finance.voucher.delete` با v2.0 فعال نمی‌شوند. |
| `MDG-IDENTITYACCESS-MODULE-BASELINE-001_v1.2.md`، بند Session که «عدم تصویب absolute TTL و per-account cap» را می‌گوید | فقط همین حکم Session با بند 17 سند v2.0 superseded است؛ سایر مرزهای مالکیت IdentityAccess در v1.2 بدون تغییر می‌مانند تا successor فنی صادر شود. |
| `MDG-SECURITY-O45-SESSION-LIFECYCLE-AUDIT-001_v0.2.md`، ادعای نبود سقف per-account و absolute TTL و آزمون O45-T13 | از نظر سیاست Session تاریخی است. O45-T13 و آزمون‌های مرتبط باید برای سیاست v2.0 بازطراحی شوند؛ شواهد O45 قدیمی خودبه‌خود آزمون سیاست جدید محسوب نمی‌شوند. |
| خلاصه‌های Session در `identityaccess-owner-decisions-fa.md`، `identityaccess-five-open-items-fa.md` و ADR-0013 | هر عبارت متعارض درباره 30s/180s به‌عنوان سیاست کامل، نبود TTL مطلق یا نبود سقف per-account، فقط در دامنه Session با v2.0 superseded است. |
| `identityaccess-authorization-runtime-contract-fa.md` و `identityaccess-g1-review-handoff-fa.md` | قرارداد/پرونده تحویل تاریخی‌اند؛ فهرست Permission و ادعاهای Session آن‌ها باید با v2.0 تطبیق داده شود و هیچ‌یک به‌تنهایی مجوز Runtime/G1 نیست. |

سیاست نشست جاری از بند 17 سند v2.0 است: یک نشست فعال پیش‌فرض برای هر کارمند؛ امکان افزایش سقف همان کارمند فقط توسط مالک؛ عدم فعالیت 15 دقیقه؛ عمر مطلق 12 ساعت. Heartbeat=30s و Lease=180s صرفاً جزئیات فنی liveness هستند و جایگزین دو مهلت مصوب نیستند. سقف پنج حساب فعال متمایز در سطح سیستم نیز محدودیتی مستقل از سقف نشست هر حساب است.

## 3. پذیرش IdentityAccess و شکاف‌های بین‌ماژولی

| حوزه | شواهد فعلی | وضعیت پذیرش/مانع |
|---|---|---|
| IdentityAccess API و مرز Principal/Permission | `MDG-IDENTITYACCESS-MODULE-BASELINE-001_v1.2.md`، قرارداد عمومی API 1.2 | پذیرش مالک IdentityAccess فقط برای API 1.2 و مسئولیت‌های داخلی خودش ثبت شده است؛ این پذیرش به معنی پذیرش قرارداد مصرف Organization یا سیاست Session جدید در کد نیست. |
| Organization و Permission Mapping | `MDG-IDENTITYACCESS-ORGANIZATION-PRINCIPAL-PERMISSION-CONTRACT-001_v2.2.md` | وضعیت آن باز است: Organization concurrence، command-to-key matrix، role eligibility، permission namespace، Product Owner binding transaction semantics و Platform lock order هنوز پذیرفته نشده‌اند. |
| Branch/Warehouse و Assignment | `data-ownership-registry.json` مفهومی `WH-01` و `ORG-02` را تحت Organization ثبت می‌کند؛ `identityaccess-scope-data-owner-contract-fa.md` و Physical Design v1.5 شواهد پیاده‌سازی را کامل نمی‌دانند. | Organization مالک مفهومی Branch/Warehouse و عضویت/محدوده سازمانی است؛ اما منبع canonical فیزیکی، تاریخچه Assignment، Resolverهای معتبر و پذیرش اجرایی هنوز اثبات نشده‌اند. IdentityAccess مالک این داده‌ها نیست و نباید جدول/Resolver را حدس بزند. |
| Repair Assignment | قرارداد Scope می‌گوید منبع authoritative تخصیص تعمیرات در دسترس نیست؛ Technician برای مسیر مربوط fail-closed است. | مالک دامنه RepairOperations باید قرارداد و منبع واقعی Assignment را بپذیرد؛ تا آن زمان Scope رکورد تعمیر قابل فعال‌سازی نیست. |
| Inventory | `OWN-INV-019-INVENTORY-OWNER-DECISION-SUPPLEMENT-001_v1.1.md` تصمیمات سیاستی Inventory را Owner-approved می‌داند. | بودجه‌های Cutover برابر `NOT_SET` و آزمون‌های PostgreSQL اجرایی `NOT_RUN` هستند. این سند، پذیرش Runtime یا Scope IdentityAccess محسوب نمی‌شود. |
| AuditSecurity | `MDG-AUDITSECURITY-SOURCE-OUTBOX-CONTRACT-001_v1.0.md` | Source-module adoption، API/Worker تولیدی، durable ACK، هویت Worker، Retry/Quarantine/Replay، retention و Legal Hold هنوز پذیرش نهایی ندارند. |
| Finance و Approval/Threshold | کاتالوگ v2.0 metadataهای `ApprovalPolicy`، `ThresholdPolicy`، `SoD` و `Resource` را برای موارد نامعلوم `UNRESOLVED` نگه می‌دارد. | مالک Finance باید قراردادهای دقیق هر عملیات و آزمون‌های منفی/مثبت را ارائه و بپذیرد؛ تا آن زمان عملیات وابسته Deny می‌ماند. |

ثبت مالک مفهومی در Data Ownership Registry یا وجود یک design document به معنی ساخته‌شدن schema، migration، API، resolver یا runtime نیست.

## 4. وضعیت بازبینی مستقل

در PR #92، Reviewer مستقل `mrdeljoe4` درخواست شده است؛ در زمان این ثبت هیچ Review submission و هیچ review thread ثبت نشده است. بنابراین بازبینی مستقل روی Head دقیق انجام‌شده محسوب نمی‌شود، تصمیم `AUTHORIZE G1` یا امضای Reviewer وجود ندارد و `g1Authorized=false` باقی می‌ماند. سبز بودن CI جایگزین Review امنیتی/معماری نیست.

## 5. IA-G2 — بسته‌شدن با شواهد exact-head

Commit مورد بررسی: `22751e132f7112191762c775511722b6e0a2f3c5`.

| Workflow / Job | Run ID / Job ID | نتیجه |
|---|---:|---|
| MD-Gsm Persons Module Gates — 13 jobs | 46661489957 | SUCCESS |
| `persons-spec-lint` و IdentityAccess Permission Catalog v2.0 validator | Job 142692147601 | SUCCESS |
| `foundation-build-test` — Restore/Build/Test Release | Job 142692147269 | SUCCESS |
| `persons-ci-enforcement-test` | Job 142692147705 | SUCCESS |
| Windows Installer + API Service Integration | 46661489973 | SUCCESS |
| CodeQL C# | 46661490028 | SUCCESS |
| Project Charter Owner Gate | 46661532854 | SUCCESS |

لاگ `persons-spec-lint` این دو نتیجه را صریحاً ثبت کرده است:

- `PASS: 62 owner-approved base keys + owner-only audit.read; nine employee roles; unknown-key fail-closed; runtime remains gated.`
- `PASS: 1066 tracked files match SHA256SUMS.txt.`

بنابراین IA-G2 برای همین Commit بسته است. این موفقیت، Session policy جدید v2.0، Scope/RecordAccess ماژول‌های دیگر، Runtime یا Review مستقل را اثبات نمی‌کند.

## 6. گیت‌های باقی‌مانده و ترتیب ادامه

| Gate | وضعیت | شرط خروج |
|---|---|---|
| IA-G0 | COMPLETE | سند سیاستی v2.0 و مبنای اجرایی ثبت شده‌اند. |
| IA-G1 | PARTIAL | تقدم سیاست تعیین شده؛ پذیرش متقابل Organization، Assignment/Resolver، Platform lock order، AuditSecurity و بازبینی مستقل همچنان لازم‌اند. |
| IA-G2 | COMPLETE AT SHA `22751e1` | کاتالوگ، projectionها، CI و checksum روی همان SHA موفق‌اند. |
| IA-G3 | BLOCKED | Resource Registry فقط پس از ارائه قرارداد و شواهد منبع مالک داده تکمیل شود؛ Template عمداً خالی است. |
| IA-G4 | PENDING | فیلدهای `UNRESOLVED` هر Permission باید به قرارداد منبع و آزمون پذیرفته‌شده متصل شوند. |
| IA-G5 | PENDING | تولید تکرارپذیر و Seed Plan غیر اجرایی با hash/diff لازم است. |
| IA-G6 | PENDING | Session/Scope/RecordAccess/SoD/Approval/Audit و تست‌های fail-closed و concurrency مطابق v2.0 لازم‌اند. |
| IA-G7 | NOT AUTHORIZED | Review مستقل روی SHA نهایی، پذیرش مالکین مربوط و مجوز صریح Owner برای Runtime لازم است. |

## 7. محدودیت‌های صریح

- PR #92 باید باز، Draft و Unmerged بماند تا CI روی Head نهایی، Review مستقل و پذیرش‌های لازم کامل شوند.
- هیچ Migration، DDL، Seed، DB Grant، Listener، Endpoint یا Permission runtime از این رجیستر مجوز نمی‌گیرد.
- `runtimeAuthorization=false` و همه `runtimeEligible=false` باقی می‌مانند.
- در نبود Owner/Resolver یا قرارداد مرجع، تصمیم دسترسی `Deny/Unavailable` است؛ حدس یا fallback به `ALL` مجاز نیست.
- هیچ Human Reviewer یا Module Owner جدیدی به‌وسیله این سند منصوب نمی‌شود؛ Reviewer موجود همان `mrdeljoe4` است.

## 8. نتیجه

`IA-G2 COMPLETE` — `IA-G1 PARTIAL` — `IA-G3 BLOCKED` — `IA-G7 NOT AUTHORIZED`.

این رجیستر، مبنای ادامه کار در همان PR #92 است و تغییر سیاست محصولی خارج از v2.0 ایجاد نمی‌کند.
