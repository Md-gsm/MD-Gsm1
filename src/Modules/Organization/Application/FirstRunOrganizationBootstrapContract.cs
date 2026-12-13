using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Organization.Application;

/// <summary>
/// Organization-owned first-run command data. The installation and operation IDs
/// are correlation identities supplied by the trusted Platform coordinator; resource
/// IDs, status codes and system-managed Branch/Warehouse values are not client inputs.
/// </summary>
public sealed record CreateFirstRunOrganizationCommand
{
    public const int CurrentContractVersion = 1;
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

    /// <summary>
    /// Stable key for this exact installation and first-run operation.
    /// The caller must not replace it when retrying after an unknown commit.
    /// </summary>
    public string IdempotencyKey =>
        $"setup.organization.created.v{ContractVersion}:{InstallationId:D}:{SetupOperationId:D}";

    /// <summary>
    /// Deterministic SHA-256 over the versioned, normalized first-run payload.
    /// This digest is an idempotency fingerprint, not a credential or password hash.
    /// </summary>
    public string PayloadFingerprint
    {
        get
        {
            var canonical = string.Join(
                "\n",
                "mdgsm.organization.first-run",
                StepCode,
                ContractVersion.ToString(System.Globalization.CultureInfo.InvariantCulture),
                InstallationId.ToString("D"),
                SetupOperationId.ToString("D"),
                Organization.ShopDisplayName.Length.ToString(System.Globalization.CultureInfo.InvariantCulture),
                Organization.ShopDisplayName);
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
    }

    public static CreateFirstRunOrganizationCommand Create(
        Guid installationId,
        Guid setupOperationId,
        FirstRunOrganizationInput organization) =>
        new(installationId, setupOperationId, organization);

    /// <summary>
    /// Rejects a caller-supplied idempotency key that does not represent this exact
    /// InstallationId + SetupOperationId. The command handler must call this before
    /// opening its transaction.
    /// </summary>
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
/// Immutable proof that Organization committed the first-run resources.
/// This type is a contract only; it does not imply a persistence table, migration
/// reservation, SQL authorization, or a production receipt writer.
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
        string payloadFingerprint,
        DateTimeOffset committedAtUtc)
    {
        RequireId(receiptId, nameof(receiptId));
        RequireId(installationId, nameof(installationId));
        RequireId(setupOperationId, nameof(setupOperationId));
        if (!StringComparer.Ordinal.Equals(stepCode, CreateFirstRunOrganizationCommand.CurrentStepCode))
            throw new ArgumentException("Receipt step must be OrganizationCreated.", nameof(stepCode));
        if (contractVersion <= 0)
            throw new ArgumentOutOfRangeException(nameof(contractVersion));
        RequireId(organizationId, nameof(organizationId));
        RequireId(organizationUnitId, nameof(organizationUnitId));
        RequireId(branchId, nameof(branchId));
        RequireId(warehouseId, nameof(warehouseId));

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
    public string PayloadFingerprint { get; }
    public DateTimeOffset CommittedAtUtc { get; }

    /// <summary>
    /// Confirms that this authoritative receipt belongs to the exact command
    /// being executed or reconciled. A receipt for another installation,
    /// operation or normalized payload must never advance the Wizard.
    /// </summary>
    public bool Matches(CreateFirstRunOrganizationCommand command)
    {
        ArgumentNullException.ThrowIfNull(command);
        return InstallationId == command.InstallationId &&
               SetupOperationId == command.SetupOperationId &&
               StringComparer.Ordinal.Equals(StepCode, command.StepCode) &&
               ContractVersion == command.ContractVersion &&
               StringComparer.Ordinal.Equals(PayloadFingerprint, command.PayloadFingerprint);
    }

    public static FirstRunOrganizationReceipt Create(
        Guid receiptId,
        Guid installationId,
        Guid setupOperationId,
        Guid organizationId,
        Guid organizationUnitId,
        Guid branchId,
        Guid warehouseId,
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

/// <summary>
/// A committed receipt can be a success for this exact setup operation, or
/// evidence that this installation was initialized by another operation.
/// ExistingReceipt is never a success receipt and must never complete the
/// caller's current Platform setup operation.
/// </summary>
public sealed record FirstRunOrganizationResult
{
    private const string AlreadyInitializedReason = "organization_already_initialized";
    private const string IdempotencyConflictReason = "organization_idempotency_conflict";

    private FirstRunOrganizationResult(
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt? receipt,
        FirstRunOrganizationReceipt? existingReceipt,
        string? reasonCode)
    {
        if (!Enum.IsDefined(outcome))
            throw new ArgumentOutOfRangeException(nameof(outcome));

        var succeeded = outcome is FirstRunOrganizationOutcome.Created or FirstRunOrganizationOutcome.Replayed;
        var hasExistingReceipt = outcome is FirstRunOrganizationOutcome.AlreadyInitialized or
            FirstRunOrganizationOutcome.IdempotencyConflict;

        if (succeeded != (receipt is not null))
            throw new ArgumentException(
                "Created/Replayed outcomes require the exact committed receipt.",
                nameof(receipt));

        if (hasExistingReceipt != (existingReceipt is not null))
            throw new ArgumentException(
                "AlreadyInitialized/IdempotencyConflict outcomes require the existing committed receipt; other outcomes must not carry one.",
                nameof(existingReceipt));

        if (receipt is not null && existingReceipt is not null)
            throw new ArgumentException("A result cannot contain both a success receipt and an existing/conflicting receipt.");

        if (succeeded && reasonCode is not null)
            throw new ArgumentException("A successful outcome must not carry a failure reason.", nameof(reasonCode));

        if (!succeeded && string.IsNullOrWhiteSpace(reasonCode))
            throw new ArgumentException("A non-success outcome requires a stable reason code.", nameof(reasonCode));

        if (outcome == FirstRunOrganizationOutcome.AlreadyInitialized &&
            !StringComparer.Ordinal.Equals(reasonCode, AlreadyInitializedReason))
            throw new ArgumentException("AlreadyInitialized must use its stable reason code.", nameof(reasonCode));

        if (outcome == FirstRunOrganizationOutcome.IdempotencyConflict &&
            !StringComparer.Ordinal.Equals(reasonCode, IdempotencyConflictReason))
            throw new ArgumentException("IdempotencyConflict must use its stable reason code.", nameof(reasonCode));

        Outcome = outcome;
        Receipt = receipt;
        ExistingReceipt = existingReceipt;
        ReasonCode = reasonCode;
    }

    public FirstRunOrganizationOutcome Outcome { get; }

    /// <summary>
    /// Receipt proving that this exact command committed. Only Created/Replayed
    /// outcomes populate this property.
    /// </summary>
    public FirstRunOrganizationReceipt? Receipt { get; }

    /// <summary>
    /// An authoritative committed receipt for this InstallationId, but not for
    /// the current command. It is returned only for AlreadyInitialized or
    /// IdempotencyConflict and must never be treated as success for this command.
    /// </summary>
    public FirstRunOrganizationReceipt? ExistingReceipt { get; }

    public string? ReasonCode { get; }

    public bool IsSuccess => Outcome is FirstRunOrganizationOutcome.Created or FirstRunOrganizationOutcome.Replayed;

    /// <summary>
    /// Platform may advance the current setup operation only for a receipt
    /// correlated to this exact operation and payload.
    /// </summary>
    public bool CanAdvanceWizard => IsSuccess;

    public static FirstRunOrganizationResult Success(
        CreateFirstRunOrganizationCommand command,
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt receipt)
    {
        ArgumentNullException.ThrowIfNull(command);
        if (outcome is not FirstRunOrganizationOutcome.Created and not FirstRunOrganizationOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentNullException.ThrowIfNull(receipt);
        if (!receipt.Matches(command))
            throw new InvalidOperationException(
                "The Organization receipt does not match the InstallationId, SetupOperationId and payload fingerprint of the first-run command.");

        return new FirstRunOrganizationResult(outcome, receipt, null, null);
    }

    /// <summary>
    /// Reconciles the authoritative installation-wide receipt after startup,
    /// retry, or an unknown commit. An exact identity and fingerprint is a replay;
    /// the same operation with changed input is an idempotency conflict; a
    /// different operation means this installation is already initialized.
    /// </summary>
    public static FirstRunOrganizationResult ReconcileCommittedReceipt(
        CreateFirstRunOrganizationCommand command,
        FirstRunOrganizationReceipt existingReceipt)
    {
        ArgumentNullException.ThrowIfNull(command);
        ArgumentNullException.ThrowIfNull(existingReceipt);

        if (existingReceipt.InstallationId != command.InstallationId)
            throw new InvalidOperationException(
                "The Organization receipt lookup returned a receipt for a different InstallationId.");

        if (existingReceipt.Matches(command))
            return Success(command, FirstRunOrganizationOutcome.Replayed, existingReceipt);

        if (existingReceipt.SetupOperationId == command.SetupOperationId)
            return new FirstRunOrganizationResult(
                FirstRunOrganizationOutcome.IdempotencyConflict,
                null,
                existingReceipt,
                IdempotencyConflictReason);

        return new FirstRunOrganizationResult(
            FirstRunOrganizationOutcome.AlreadyInitialized,
            null,
            existingReceipt,
            AlreadyInitializedReason);
    }

    public static FirstRunOrganizationResult Failure(
        FirstRunOrganizationOutcome outcome,
        string reasonCode)
    {
        if (outcome is not FirstRunOrganizationOutcome.RecoveryRequired and
            not FirstRunOrganizationOutcome.Unavailable)
        {
            throw new ArgumentOutOfRangeException(
                nameof(outcome),
                "Failure() is reserved for RecoveryRequired and Unavailable. Existing-receipt outcomes must be reconciled with the authoritative receipt.");
        }

        return new FirstRunOrganizationResult(outcome, null, null, reasonCode);
    }
}

/// <summary>
/// Future Organization-owned execution/read port. Implementations must verify the
/// server-derived Owner actor, preserve one local transaction for all Organization
/// rows plus the durable receipt, and read receipts from PostgreSQL for recovery.
/// The lookup is installation-wide because the first-run receipt is unique per
/// InstallationId; callers classify its SetupOperationId and payload fingerprint
/// before allowing Platform to advance the current Wizard step.
/// No adapter or host registration is introduced by this interface.
/// </summary>
public interface IFirstRunOrganizationBootstrapService
{
    ValueTask<FirstRunOrganizationResult> ExecuteAsync(
        OrganizationCommand<CreateFirstRunOrganizationCommand> command,
        CancellationToken cancellationToken);

    ValueTask<FirstRunOrganizationReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken);
}