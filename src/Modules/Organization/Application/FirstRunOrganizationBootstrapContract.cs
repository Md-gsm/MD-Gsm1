using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Organization.Application;

/// <summary>
/// Fixed, server-owned first-run values. They are fingerprinted with the submitted
/// shop name so a later contract change cannot silently replay an older operation.
/// </summary>
public static class FirstRunOrganizationBootstrapValues
{
    public const string ShopOrganizationUnitCode = "SHOP";
    public const string MainBranchCode = "MAIN";
    public const string MainBranchName = "شعبه اصلی";
    public const string DefaultWarehouseCode = "DEFAULT";
    public const string DefaultWarehouseName = "انبار پیش‌فرض";
    public const string BootstrapPermissionKey = "organization.bootstrap.assign_initial_owner_resources";
    public const string AuthorizationMode = "BOOTSTRAP_ONLY";
    public const string AssignmentApprovalMode = "PRODUCT_OWNER_DIRECT";
}

/// <summary>
/// Organization-owned first-run command data. The installation and operation IDs
/// are correlation identities supplied by trusted server-side Platform context.
/// Owner AccountId is deliberately not a command/client input: the Organization
/// transaction must resolve it from IdentityAccess' binding proof.
/// </summary>
public sealed record CreateFirstRunOrganizationCommand
{
    public const int CurrentContractVersion = 2;
    public const string CurrentStepCode = "OrganizationCreated";

    private CreateFirstRunOrganizationCommand(
        Guid installationId,
        Guid setupOperationId,
        FirstRunOrganizationInput organization)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        Organization = organization ?? throw new ArgumentNullException(nameof(organization));
        ContractVersion = CurrentContractVersion;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public FirstRunOrganizationInput Organization { get; }
    public int ContractVersion { get; }
    public string StepCode => CurrentStepCode;

    public string IdempotencyKey =>
        $"setup.organization.created.v{ContractVersion}:{InstallationId:D}:{SetupOperationId:D}";

    /// <summary>
    /// Computes the full canonical request fingerprint. verifiedOwnerAccountId
    /// must come only from a BoundOwner BootstrapOwnerBindingDecision returned by
    /// IdentityAccess inside the same open Organization transaction; never from
    /// Wizard, HTTP or other client-controlled input. This method does not verify
    /// that evidence itself.
    /// </summary>
    public string ComputePayloadFingerprint(Guid verifiedOwnerAccountId)
    {
        if (verifiedOwnerAccountId == Guid.Empty)
            throw new ArgumentException("A verified Owner AccountId is required.", nameof(verifiedOwnerAccountId));

        var canonical = string.Join(
            "\n",
            "mdgsm.organization.first-run",
            StepCode,
            ContractVersion.ToString(System.Globalization.CultureInfo.InvariantCulture),
            InstallationId.ToString("D"),
            SetupOperationId.ToString("D"),
            Organization.ShopDisplayName.Length.ToString(System.Globalization.CultureInfo.InvariantCulture),
            Organization.ShopDisplayName,
            FirstRunOrganizationBootstrapValues.ShopOrganizationUnitCode,
            FirstRunOrganizationBootstrapValues.MainBranchCode,
            FirstRunOrganizationBootstrapValues.MainBranchName,
            FirstRunOrganizationBootstrapValues.DefaultWarehouseCode,
            FirstRunOrganizationBootstrapValues.DefaultWarehouseName,
            FirstRunOrganizationBootstrapValues.BootstrapPermissionKey,
            FirstRunOrganizationBootstrapValues.AuthorizationMode,
            FirstRunOrganizationBootstrapValues.AssignmentApprovalMode,
            verifiedOwnerAccountId.ToString("D"));

        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        try
        {
            return Convert.ToHexString(digest).ToLowerInvariant();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    public static CreateFirstRunOrganizationCommand Create(
        Guid installationId,
        Guid setupOperationId,
        FirstRunOrganizationInput organization) =>
        new(installationId, setupOperationId, organization);

    public void ValidateRequestContext(OrganizationRequestContext context)
    {
        ArgumentNullException.ThrowIfNull(context);
        if (!StringComparer.Ordinal.Equals(context.IdempotencyKey, IdempotencyKey))
        {
            throw new InvalidOperationException(
                "Organization first-run idempotency key must be derived from this InstallationId and SetupOperationId.");
        }
    }
}

/// <summary>
/// Immutable evidence that Organization committed the first-run master records and
/// exactly the two initial assignments for the verified Owner. This contract does
/// not imply a persistence table, Migration reservation, SQL authorization or writer.
/// </summary>
public sealed record FirstRunOrganizationReceipt
{
    private FirstRunOrganizationReceipt(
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
        if (!StringComparer.Ordinal.Equals(stepCode, CreateFirstRunOrganizationCommand.CurrentStepCode))
            throw new ArgumentException("Receipt step must be OrganizationCreated.", nameof(stepCode));
        if (contractVersion != CreateFirstRunOrganizationCommand.CurrentContractVersion)
            throw new ArgumentOutOfRangeException(nameof(contractVersion));
        RequireId(organizationId, nameof(organizationId));
        RequireId(organizationUnitId, nameof(organizationUnitId));
        RequireId(branchId, nameof(branchId));
        RequireId(warehouseId, nameof(warehouseId));
        RequireId(ownerAccountId, nameof(ownerAccountId));
        RequireId(accountBranchAssignmentId, nameof(accountBranchAssignmentId));
        RequireId(accountWarehouseAssignmentId, nameof(accountWarehouseAssignmentId));

        if (string.IsNullOrWhiteSpace(payloadFingerprint) ||
            payloadFingerprint.Length != 64 ||
            payloadFingerprint.Any(character => !Uri.IsHexDigit(character)))
        {
            throw new ArgumentException(
                "Payload fingerprint must be a SHA-256 hexadecimal digest.",
                nameof(payloadFingerprint));
        }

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

    public bool Matches(
        CreateFirstRunOrganizationCommand command,
        Guid verifiedOwnerAccountId)
    {
        ArgumentNullException.ThrowIfNull(command);
        if (verifiedOwnerAccountId == Guid.Empty)
            throw new ArgumentException("A verified Owner AccountId is required.", nameof(verifiedOwnerAccountId));

        return InstallationId == command.InstallationId &&
               SetupOperationId == command.SetupOperationId &&
               StringComparer.Ordinal.Equals(StepCode, command.StepCode) &&
               ContractVersion == command.ContractVersion &&
               OwnerAccountId == verifiedOwnerAccountId &&
               StringComparer.Ordinal.Equals(
                   PayloadFingerprint,
                   command.ComputePayloadFingerprint(verifiedOwnerAccountId));
    }

    public static FirstRunOrganizationReceipt Create(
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
        string stepCode = CreateFirstRunOrganizationCommand.CurrentStepCode,
        int contractVersion = CreateFirstRunOrganizationCommand.CurrentContractVersion) =>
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
}

public enum FirstRunOrganizationOutcome
{
    Created = 1,
    Replayed = 2,
    AlreadyInitialized = 3,
    IdempotencyConflict = 4,
    RecoveryRequired = 5,
    Unavailable = 6
}

public sealed record FirstRunOrganizationResult
{
    private FirstRunOrganizationResult(
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt? receipt,
        string? reasonCode)
    {
        if (!Enum.IsDefined(outcome))
            throw new ArgumentOutOfRangeException(nameof(outcome));

        var succeeded = outcome is FirstRunOrganizationOutcome.Created or FirstRunOrganizationOutcome.Replayed;
        if (succeeded != (receipt is not null))
            throw new ArgumentException(
                "Created/Replayed outcomes require the committed receipt; other outcomes must not carry one.",
                nameof(receipt));

        if (!succeeded && string.IsNullOrWhiteSpace(reasonCode))
            throw new ArgumentException("A non-success outcome requires a stable reason code.", nameof(reasonCode));
        if (succeeded && reasonCode is not null)
            throw new ArgumentException("A successful outcome must not carry a failure reason.", nameof(reasonCode));

        Outcome = outcome;
        Receipt = receipt;
        ReasonCode = reasonCode;
    }

    public FirstRunOrganizationOutcome Outcome { get; }
    public FirstRunOrganizationReceipt? Receipt { get; }
    public string? ReasonCode { get; }
    public bool IsSuccess => Outcome is FirstRunOrganizationOutcome.Created or FirstRunOrganizationOutcome.Replayed;

    public static FirstRunOrganizationResult Success(
        CreateFirstRunOrganizationCommand command,
        Guid verifiedOwnerAccountId,
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt receipt)
    {
        ArgumentNullException.ThrowIfNull(command);
        if (outcome is not FirstRunOrganizationOutcome.Created and not FirstRunOrganizationOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentNullException.ThrowIfNull(receipt);
        if (!receipt.Matches(command, verifiedOwnerAccountId))
            throw new InvalidOperationException(
                "The Organization receipt does not match the installation, operation, Owner binding, contract version and canonical first-run fingerprint.");
        return new FirstRunOrganizationResult(outcome, receipt, null);
    }

    public static FirstRunOrganizationResult Failure(
        FirstRunOrganizationOutcome outcome,
        string reasonCode)
    {
        if (outcome is FirstRunOrganizationOutcome.Created or FirstRunOrganizationOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        return new FirstRunOrganizationResult(outcome, null, reasonCode);
    }
}

/// <summary>
/// Future Organization-owned execution/read port. Implementations must verify the
/// server-derived Owner actor from IdentityAccess within the same transaction,
/// create both explicit initial assignments atomically with the Organization masters
/// and receipt, and read receipts from PostgreSQL for recovery. No adapter or Host
/// registration is introduced by this interface.
/// </summary>
public interface IFirstRunOrganizationBootstrapService
{
    ValueTask<FirstRunOrganizationResult> ExecuteAsync(
        OrganizationCommand<CreateFirstRunOrganizationCommand> command,
        CancellationToken cancellationToken);

    ValueTask<FirstRunOrganizationReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);
}
