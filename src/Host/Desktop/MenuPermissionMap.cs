namespace MDGsm.Desktop;

/// <summary>
/// Explicit, fail-closed mapping from the static reference menu catalog to the
/// server permission matrix. An item without a reviewed mapping is never rendered.
/// This is a presentation filter only; every API command still authorizes server-side.
/// </summary>
internal static class MenuPermissionMap
{
    internal static string? RequiredPermission(string actionId)
    {
        if (string.IsNullOrWhiteSpace(actionId))
            return null;

        // Sales documents and reports.
        if (actionId == "SAL-001" || actionId == "SAL-005" || actionId == "SAL-006")
            return "sales.create";
        if (actionId == "SAL-002")
            return "purchasing.create";
        if (actionId == "SAL-003")
            return "purchasing.approve";
        if (actionId == "SAL-004")
            return "sales.refund.approve";
        if (actionId is "SAL-007" or "SAL-008" or "SAL-009" or "SAL-010")
            return "sales.read";
        if (actionId.StartsWith("SAL-R-", StringComparison.Ordinal)
            || actionId is "SAL-011" or "SAL-012" or "SAL-013" or "SAL-014")
            return "reports.read";

        // Treasury. Check operations are separately permissioned from simple read views.
        if (actionId == "TRE-001")
            return "cash.receipt.create";
        if (actionId == "TRE-002")
            return "cash.payment.create";
        if (actionId is "TRE-003" or "TRE-004"
            || actionId.StartsWith("CHK-R-", StringComparison.Ordinal)
            || actionId.StartsWith("CHK-Q-", StringComparison.Ordinal))
            return "cash.read";
        if (actionId.StartsWith("CHK-OP-", StringComparison.Ordinal)
            || actionId.StartsWith("CHK-EDIT-", StringComparison.Ordinal))
            return "cash.reconcile";

        // Inventory documents and queries.
        if (actionId == "STK-DOC-01")
            return "inventory.receipt.create";
        if (actionId == "STK-DOC-02")
            return "inventory.issue.create";
        if (actionId == "STK-DOC-03" || actionId == "STK-DOC-09")
            return "inventory.transfer.create";
        if (actionId is "STK-DOC-04" or "STK-DOC-05")
            return "inventory.issue.create";
        if (actionId is "STK-DOC-06" or "STK-DOC-07" or "STK-DOC-08")
            return "inventory.adjust.approve";
        if (actionId is "STK-01" or "STK-02" or "STK-03" or "STK-04"
            or "STK-05" or "STK-06" or "STK-07" or "STK-08")
            return "inventory.read";
        if (actionId == "STK-09")
            return "inventory.count.execute";
        if (actionId.StartsWith("STK-R-", StringComparison.Ordinal))
            return "inventory.read";

        // Accounting.
        if (actionId == "ACC-001")
            return "finance.voucher.create";
        if (actionId.StartsWith("ACC-TB-", StringComparison.Ordinal)
            || actionId.StartsWith("ACC-R-", StringComparison.Ordinal))
            return "reports.read";
        if (actionId.StartsWith("ACC-", StringComparison.Ordinal))
            return "finance.read";

        // Core catalog/persons integration.
        if (actionId is "BAS-01" or "BAS-02" or "BAS-06")
            return "finance.read";
        if (actionId is "BAS-03" or "BAS-04" or "BAS-05")
            return "inventory.item.create";
        if (actionId == "BAS-07")
            return "system.settings.manage";
        if (actionId == "BAS-08")
            return "finance.voucher.create";
        if (actionId == "BASE-P-06")
            return "persons.read";

        // Explicit account/access and settings actions.
        if (actionId == "FEA-04")
            return "identity.accounts.create";
        if (actionId == "FEA-05")
            return "identity.credentials.reset";
        if (actionId.StartsWith("FEA-AUD-", StringComparison.Ordinal))
            return "audit.read";
        if (actionId == "SET-01" || actionId == "SET-07")
            return "finance.period.close";
        if (actionId == "SET-02")
            return "identity.accounts.read";
        if (actionId is "SET-03" or "SET-06")
            return "system.settings.manage";
        if (actionId == "SET-04")
            return "finance.voucher.create";
        if (actionId == "SET-05")
            return "sales.create";

        // Payroll, tax, distribution, backup, import, unsupported and future
        // proposal actions remain hidden until their own reviewed permission keys
        // and executable server endpoints exist.
        return null;
    }

    internal static bool IsVisible(string actionId, IReadOnlySet<string> permissions)
    {
        ArgumentNullException.ThrowIfNull(permissions);
        var required = RequiredPermission(actionId);
        return required is not null && permissions.Contains(required);
    }
}
