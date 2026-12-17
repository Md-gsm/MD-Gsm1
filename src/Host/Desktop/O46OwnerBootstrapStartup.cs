using System;
using System.IO;
using System.Globalization;
using System.Text.Json;
using MDGsm.Application.Setup;

namespace MDGsm.Desktop;

internal enum O46StartupRoute { Wizard = 1, Login = 2, Blocked = 3 }

internal static class O46OwnerBootstrapStartup
{
    private const string SoftwareProfile = "O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE";
    private const string HardwareProfile = "O46_SECURITY_PROFILE=HARDWARE_PCP_TPM";

    public static O46StartupRoute ClassifyStartup()
    {
        try
        {
            var settingsPath = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
            if (!File.Exists(settingsPath))
                return O46StartupRoute.Blocked;

            using var settings = JsonDocument.Parse(File.ReadAllText(settingsPath));
            if (!TryGetBootstrap(settings.RootElement, out var bootstrap))
                return O46StartupRoute.Blocked;

            var showWizard = bootstrap.TryGetProperty("ShowWizard", out var showWizardValue) &&
                showWizardValue.ValueKind == JsonValueKind.True;
            var hasProfile = bootstrap.TryGetProperty("SecurityProfile", out var profile) &&
                profile.ValueKind == JsonValueKind.String &&
                profile.GetString() is SoftwareProfile or HardwareProfile;
            var hasInstallation = bootstrap.TryGetProperty("InstallationId", out var installation) &&
                installation.ValueKind == JsonValueKind.String &&
                Guid.TryParseExact(installation.GetString(), "D", out var installationId) &&
                installationId != Guid.Empty;

            // The protected installer-owned lifecycle is mandatory. Missing,
            // corrupt, unsupported or cross-installation state must never be
            // interpreted as a fresh installation and must never reopen Wizard.
            var progress = ReadSetupProgress();
            return InitialSetupStartupRouter.Classify(
                lifecycleStateValid: progress.IsValid,
                setupCompleted: progress.Completed,
                showWizardHint: showWizard,
                securityProfileValid: hasProfile,
                installationIdentityValid: hasInstallation) switch
            {
                InitialSetupStartupRoute.Wizard => O46StartupRoute.Wizard,
                InitialSetupStartupRoute.Login => O46StartupRoute.Login,
                _ => O46StartupRoute.Blocked
            };
        }
        catch (Exception exception) when (
            exception is JsonException or IOException or UnauthorizedAccessException)
        {
            return O46StartupRoute.Blocked;
        }
    }

    public static bool IsWizardModeEnabled() =>
        ClassifyStartup() == O46StartupRoute.Wizard;

    public static string GetStartupBlockedStatusText() =>
        "وضعیت پایدار راه‌اندازی قابل تأیید نیست یا با نصب فعلی تطبیق ندارد. برای جلوگیری از ساخت مجدد مالک و منابع اولیه، Wizard و Dashboard اجرا نمی‌شوند. وضعیت نصب باید از مسیر بازیابی امن بررسی شود.";

    public static string GetProtectionStatusText()
    {
        try
        {
            var path = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            if (!TryGetBootstrap(document.RootElement, out var bootstrap) ||
                !bootstrap.TryGetProperty("SecurityProfile", out var profile) ||
                profile.ValueKind != JsonValueKind.String)
                return "وضعیت قفل نصب قابل تأیید نیست؛ راه‌اندازی مالک متوقف می‌ماند.";

            return profile.GetString() switch
            {
                SoftwareProfile =>
                    "محافظت فعال: Software KSP ویندوز. کلیدهای ماشینی غیرقابل‌استخراج و محدود به SYSTEM و سرویس MDGsmApi هستند. شمارندهٔ محلی DPAPI محافظت می‌شود، اما در برابر بازگردانی Snapshot سخت‌افزاری مقاوم نیست. اثبات PCP/TPM بعداً و جداگانه انجام می‌شود.",
                HardwareProfile =>
                    "محافظت فعال: Microsoft Platform Crypto Provider و TPM. پروفایل سخت‌افزاری فقط پس از provisioning و readback موفق انتخاب شده است.",
                _ => "نوع پروفایل محافظت ناشناخته است؛ عملیات مالک مجاز نیست."
            };
        }
        catch (Exception exception) when (exception is JsonException or IOException or UnauthorizedAccessException)
        {
            return "خواندن وضعیت محافظت ناموفق بود؛ Wizard فقط وضعیت موجود را نمایش می‌دهد و مسیر جایگزینی ایجاد نمی‌کند.";
        }
    }

    public static bool IsOwnerBound() => ReadSetupProgress().OwnerBound;

    public static string GetSetupProgressText()
    {
        var progress = ReadSetupProgress();
        var owner = progress.OwnerBound ? "تکمیل" : "در انتظار ثبت مالک";
        var organization = progress.OrganizationCreated ? "تکمیل" : "در انتظار قرارداد و مجوز ماژول سازمان";
        var fiscalPeriod = progress.FiscalPeriodCreated ? "تکمیل" : "در انتظار قرارداد و مجوز حسابداری";
        var overall = progress.Completed ? "تکمیل" : "هنوز کامل نشده است";
        return
            "۱. آماده‌سازی خودکار قفل و Journal: انجام شد\n" +
            "۲. ثبت مالک اصلی: " + owner + "\n" +
            "۳. تنظیم سازمان: " + organization + "\n" +
            "۴. تعریف دوره مالی شمسی: " + fiscalPeriod + "\n" +
            "وضعیت کل راه‌اندازی: " + overall +
            "\nتا ثبت Receipt هر سه ماژول، پایان راه‌اندازی و دسترسی شبکه‌ای اعلام نمی‌شود.";
    }

    private static (bool OwnerBound, bool OrganizationCreated, bool FiscalPeriodCreated, bool Completed, bool IsValid) ReadSetupProgress()
    {
        try
        {
            // A setup-state file is authoritative only for the installation currently
            // configured by the installer. This prevents a stale prior-install state
            // from suppressing the first-run Wizard for a different InstallationId.
            var settingsPath = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
            if (!File.Exists(settingsPath))
                return (false, false, false, false, false);

            using var settings = JsonDocument.Parse(File.ReadAllText(settingsPath));
            if (!TryGetBootstrap(settings.RootElement, out var bootstrap) ||
                !bootstrap.TryGetProperty("InstallationId", out var expectedInstallation) ||
                expectedInstallation.ValueKind != JsonValueKind.String ||
                string.IsNullOrWhiteSpace(expectedInstallation.GetString()))
                return (false, false, false, false, false);

            var expectedInstallationId = expectedInstallation.GetString()!;
            var path = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
                "MD-Gsm", "Provisioning", "Setup", "setup-state.json");
            if (!File.Exists(path))
                return (false, false, false, false, false);

            using var document = JsonDocument.Parse(File.ReadAllText(path));
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("SchemaVersion", out var schemaVersion) ||
                schemaVersion.ValueKind != JsonValueKind.Number ||
                !schemaVersion.TryGetInt32(out var schemaVersionNumber) ||
                schemaVersionNumber is not (1 or 2) ||
                !root.TryGetProperty("InstallationId", out var installation) ||
                installation.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("SetupOperationId", out var operation) ||
                operation.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("Receipts", out var receipts) ||
                receipts.ValueKind != JsonValueKind.Object)
                return (false, false, false, false, false);

            var installationId = installation.GetString();
            var operationId = operation.GetString();
            if (string.IsNullOrWhiteSpace(installationId) ||
                !Guid.TryParseExact(installationId, "D", out var parsedInstallationId) ||
                parsedInstallationId == Guid.Empty ||
                !string.Equals(installationId, expectedInstallationId, StringComparison.Ordinal) ||
                string.IsNullOrWhiteSpace(operationId) ||
                !Guid.TryParseExact(operationId, "D", out var parsedOperationId) ||
                parsedOperationId == Guid.Empty ||
                !root.TryGetProperty("Status", out var status) ||
                status.ValueKind != JsonValueKind.String)
                return (false, false, false, false, false);

            var statusText = status.GetString();
            if (statusText is not ("NotStarted" or "OwnerBound" or "OrganizationCreated" or
                "InitialFiscalPeriodCreated" or "RecoveryRequired" or "Completed"))
                return (false, false, false, false, false);

            var owner = IsCommittedReceipt(receipts, "OwnerBound", installationId, operationId, schemaVersionNumber);
            var organization = IsCommittedReceipt(receipts, "OrganizationCreated", installationId, operationId, schemaVersionNumber);
            var fiscalPeriod = IsCommittedReceipt(receipts, "InitialFiscalPeriodCreated", installationId, operationId, schemaVersionNumber);
            var hasCompletedReceipt = receipts.TryGetProperty("Completed", out _);
            var completedReceipt = schemaVersionNumber == 2 &&
                IsCommittedReceipt(receipts, "Completed", installationId, operationId, schemaVersionNumber);

            if ((organization && !owner) || (fiscalPeriod && !organization))
                return (false, false, false, false, false);

            var prefixMatchesStatus = statusText switch
            {
                "NotStarted" => !owner && !organization && !fiscalPeriod,
                "OwnerBound" => owner && !organization && !fiscalPeriod,
                "OrganizationCreated" => owner && organization && !fiscalPeriod,
                "InitialFiscalPeriodCreated" => owner && organization && fiscalPeriod,
                "RecoveryRequired" => true,
                "Completed" => owner && organization && fiscalPeriod &&
                    schemaVersionNumber == 2 && completedReceipt && CompletedReferencesMatch(receipts),
                _ => false
            };

            if (!prefixMatchesStatus ||
                (statusText != "Completed" && hasCompletedReceipt) ||
                (statusText == "Completed" && root.TryGetProperty("PendingAttempt", out var pendingAttempt) &&
                    pendingAttempt.ValueKind != JsonValueKind.Null))
                return (false, false, false, false, false);

            return (owner, organization, fiscalPeriod, statusText == "Completed", true);
        }
        catch (Exception exception) when (
            exception is JsonException or IOException or UnauthorizedAccessException)
        {
            return (false, false, false, false, false);
        }
    }

    private static bool IsCommittedReceipt(
        JsonElement receipts,
        string name,
        string installationId,
        string setupOperationId,
        int schemaVersion)
    {
        if (!receipts.TryGetProperty(name, out var receipt) ||
            receipt.ValueKind != JsonValueKind.Object ||
            !receipt.TryGetProperty("Status", out var status) ||
            status.ValueKind != JsonValueKind.String ||
            !string.Equals(status.GetString(), "Committed", StringComparison.Ordinal) ||
            !receipt.TryGetProperty("InstallationId", out var receiptInstallation) ||
            receiptInstallation.ValueKind != JsonValueKind.String ||
            !string.Equals(receiptInstallation.GetString(), installationId, StringComparison.Ordinal) ||
            !receipt.TryGetProperty("SetupOperationId", out var receiptOperation) ||
            receiptOperation.ValueKind != JsonValueKind.String ||
            !string.Equals(receiptOperation.GetString(), setupOperationId, StringComparison.Ordinal))
            return false;

        if (schemaVersion == 2)
        {
            var expectedOwner = name switch
            {
                "OwnerBound" => "IdentityAccess",
                "OrganizationCreated" => "Organization",
                "InitialFiscalPeriodCreated" => "Accounting",
                "Completed" => "Platform",
                _ => null
            };
            if (expectedOwner is null ||
                !receipt.TryGetProperty("Owner", out var receiptOwner) ||
                receiptOwner.ValueKind != JsonValueKind.String ||
                !string.Equals(receiptOwner.GetString(), expectedOwner, StringComparison.Ordinal) ||
                !receipt.TryGetProperty("ModuleReceiptId", out var moduleReceiptId) ||
                moduleReceiptId.ValueKind != JsonValueKind.String ||
                !Guid.TryParseExact(moduleReceiptId.GetString(), "D", out var parsedModuleReceiptId) ||
                parsedModuleReceiptId == Guid.Empty ||
                !receipt.TryGetProperty("PayloadFingerprint", out var fingerprint) ||
                fingerprint.ValueKind != JsonValueKind.String ||
                !IsSha256Fingerprint(fingerprint.GetString()) ||
                !receipt.TryGetProperty("CommittedAtUtc", out var committedAt) ||
                committedAt.ValueKind != JsonValueKind.String ||
                !DateTimeOffset.TryParse(
                    committedAt.GetString(), CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var parsedCommittedAt) ||
                parsedCommittedAt.Offset != TimeSpan.Zero)
                return false;
        }

        if (string.Equals(name, "OwnerBound", StringComparison.Ordinal))
        {
            if (!receipt.TryGetProperty("ReceiptId", out var receiptId) ||
                receiptId.ValueKind != JsonValueKind.String ||
                !Guid.TryParseExact(receiptId.GetString(), "D", out var parsedReceiptId) ||
                !Guid.TryParseExact(setupOperationId, "D", out var parsedSetupOperationId) ||
                parsedReceiptId == Guid.Empty || parsedReceiptId != parsedSetupOperationId ||
                !receipt.TryGetProperty("AccountId", out var accountId) ||
                accountId.ValueKind != JsonValueKind.String ||
                !Guid.TryParseExact(accountId.GetString(), "D", out var parsedAccountId) ||
                parsedAccountId == Guid.Empty)
                return false;
        }

        return true;
    }

    private static bool CompletedReferencesMatch(JsonElement receipts)
    {
        if (!receipts.TryGetProperty("OwnerBound", out var owner) ||
            !receipts.TryGetProperty("OrganizationCreated", out var organization) ||
            !receipts.TryGetProperty("InitialFiscalPeriodCreated", out var fiscalPeriod) ||
            !receipts.TryGetProperty("Completed", out var completed))
            return false;

        var accountId = ReadReceiptGuid(owner, "AccountId");
        var organizationId = ReadReceiptGuid(organization, "OrganizationId");
        var organizationUnitId = ReadReceiptGuid(organization, "OrganizationUnitId");
        var branchId = ReadReceiptGuid(organization, "BranchId");
        var warehouseId = ReadReceiptGuid(organization, "WarehouseId");
        var branchAssignmentId = ReadReceiptGuid(organization, "AccountBranchAssignmentId");
        var warehouseAssignmentId = ReadReceiptGuid(organization, "AccountWarehouseAssignmentId");
        var fiscalPeriodId = ReadReceiptGuid(fiscalPeriod, "FiscalPeriodId");

        return accountId.HasValue &&
            organizationId.HasValue &&
            organizationUnitId.HasValue &&
            branchId.HasValue &&
            warehouseId.HasValue &&
            branchAssignmentId.HasValue &&
            warehouseAssignmentId.HasValue &&
            fiscalPeriodId.HasValue &&
            ReadReceiptGuid(organization, "OwnerAccountId") == accountId &&
            ReadReceiptGuid(fiscalPeriod, "OrganizationId") == organizationId &&
            ReadReceiptGuid(completed, "AccountId") == accountId &&
            ReadReceiptGuid(completed, "OwnerAccountId") == accountId &&
            ReadReceiptGuid(completed, "OrganizationId") == organizationId &&
            ReadReceiptGuid(completed, "OrganizationUnitId") == organizationUnitId &&
            ReadReceiptGuid(completed, "BranchId") == branchId &&
            ReadReceiptGuid(completed, "WarehouseId") == warehouseId &&
            ReadReceiptGuid(completed, "AccountBranchAssignmentId") == branchAssignmentId &&
            ReadReceiptGuid(completed, "AccountWarehouseAssignmentId") == warehouseAssignmentId &&
            ReadReceiptGuid(completed, "FiscalPeriodId") == fiscalPeriodId;
    }

    private static Guid? ReadReceiptGuid(JsonElement receipt, string propertyName)
    {
        return receipt.TryGetProperty(propertyName, out var value) &&
            value.ValueKind == JsonValueKind.String &&
            Guid.TryParseExact(value.GetString(), "D", out var parsed) &&
            parsed != Guid.Empty
                ? parsed
                : null;
    }

    private static bool IsSha256Fingerprint(string? value)
    {
        if (value is not { Length: 64 })
            return false;
        foreach (var character in value)
        {
            if (!Uri.IsHexDigit(character))
                return false;
        }
        return true;
    }

    private static bool TryGetBootstrap(JsonElement root, out JsonElement bootstrap)
    {
        bootstrap = default;
        return root.ValueKind == JsonValueKind.Object &&
            root.TryGetProperty("IdentityAccess", out var identity) &&
            identity.ValueKind == JsonValueKind.Object &&
            identity.TryGetProperty("O46Bootstrap", out bootstrap) &&
            bootstrap.ValueKind == JsonValueKind.Object;
    }
}
