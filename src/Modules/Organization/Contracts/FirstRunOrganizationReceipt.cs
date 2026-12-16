using System;

namespace MDGsm.Organization.Contracts;

/// <summary>
/// Immutable, Organization-owned proof that the first-run Organization resources
/// and both initial Owner assignments committed. This receipt is the only
/// cross-module source for the OrganizationId consumed by Accounting.
/// </summary>
public sealed record FirstRunOrganizationReceipt
{
    public const string CurrentStepCode = "OrganizationCreated";
    public const int CurrentContractVersion = 2;

    internal FirstRunOrganizationReceipt(
        Guid receiptId,
        Guid installationId,
        Guid setupOperationId,
        string stepCode,
        int contractVersion,
        Guid organizationId,
        Guid organizationUnitId,
        Guid branchId,
        Guid warehouseId,
        Guid ownerAccountId,
        Guid accountBranchAssignmentId,
        Guid accountWarehouseAssignmentId,
        string payloadFingerprint,
        DateTimeOffset committedAtUtc)
    {
        RequireId(receiptId, nameof(receiptId));
        RequireId(installationId, nameof(installationId));
        RequireId(setupOperationId, nameof(setupOperationId));
        ArgumentException.ThrowIfNullOrWhiteSpace(stepCode);
        if (contractVersion <= 0)
            throw new ArgumentOutOfRangeException(nameof(contractVersion));
        RequireId(organizationId, nameof(organizationId));
        RequireId(organizationUnitId, nameof(organizationUnitId));
        RequireId(branchId, nameof(branchId));
        RequireId(warehouseId, nameof(warehouseId));
        RequireId(ownerAccountId, nameof(ownerAccountId));
        RequireId(accountBranchAssignmentId, nameof(accountBranchAssignmentId));
        RequireId(accountWarehouseAssignmentId, nameof(accountWarehouseAssignmentId));

        if (payloadFingerprint is null ||
            payloadFingerprint.Length != 64 ||
            !IsSha256Hex(payloadFingerprint))
            throw new ArgumentException("Payload fingerprint must be a SHA-256 hexadecimal digest.", nameof(payloadFingerprint));

        if (committedAtUtc.Offset != TimeSpan.Zero)
            throw new ArgumentException("Commit timestamp must be UTC.", nameof(committedAtUtc));

        ReceiptId = receiptId;
        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        StepCode = stepCode;
        ContractVersion = contractVersion;
        OrganizationId = organizationId;
        OrganizationUnitId = organizationUnitId;
        BranchId = branchId;
        WarehouseId = warehouseId;
        OwnerAccountId = ownerAccountId;
        AccountBranchAssignmentId = accountBranchAssignmentId;
        AccountWarehouseAssignmentId = accountWarehouseAssignmentId;
        PayloadFingerprint = payloadFingerprint.ToLowerInvariant();
        CommittedAtUtc = committedAtUtc;
    }

    public Guid ReceiptId { get; }
    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public string StepCode { get; }
    public int ContractVersion { get; }
    public Guid OrganizationId { get; }
    public Guid OrganizationUnitId { get; }
    public Guid BranchId { get; }
    public Guid WarehouseId { get; }
    public Guid OwnerAccountId { get; }
    public Guid AccountBranchAssignmentId { get; }
    public Guid AccountWarehouseAssignmentId { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset CommittedAtUtc { get; }

    internal static FirstRunOrganizationReceipt Create(
        Guid receiptId,
        Guid installationId,
        Guid setupOperationId,
        Guid organizationId,
        Guid organizationUnitId,
        Guid branchId,
        Guid warehouseId,
        Guid ownerAccountId,
        Guid accountBranchAssignmentId,
        Guid accountWarehouseAssignmentId,
        string payloadFingerprint,
        DateTimeOffset committedAtUtc,
        string stepCode = CurrentStepCode,
        int contractVersion = CurrentContractVersion) =>
        new(
            receiptId,
            installationId,
            setupOperationId,
            stepCode,
            contractVersion,
            organizationId,
            organizationUnitId,
            branchId,
            warehouseId,
            ownerAccountId,
            accountBranchAssignmentId,
            accountWarehouseAssignmentId,
            payloadFingerprint,
            committedAtUtc);

    private static void RequireId(Guid value, string name)
    {
        if (value == Guid.Empty)
            throw new ArgumentException(name + " is required.", name);
    }

    private static bool IsSha256Hex(string value)
    {
        foreach (var character in value)
        {
            if (!Uri.IsHexDigit(character))
                return false;
        }
        return true;
    }
}
