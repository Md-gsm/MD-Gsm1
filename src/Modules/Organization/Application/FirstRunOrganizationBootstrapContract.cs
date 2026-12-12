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
    private const int CurrentContractVersion = 1;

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
               StringComparer.Ordinal.Equals(PayloadFingerprint, command.PayloadFingerprint);
    }

    /// <summary>
    /// Checks installation ownership only. This is intentionally weaker than
    /// Matches(command) and is valid only for AlreadyInitialized reconciliation:
    /// the existing receipt must never advance a different SetupOperationId.
    /// </summary>
    public bool BelongsToInstallation(Guid installationId) =>
        installationId != Guid.Empty && InstallationId == installationId;

    public static FirstRunOrganizationReceipt Create(
        Guid receiptId,
        Guid installationId,
        Guid setupOperationId,
        Guid organizationId,
        Guid organizationUnitId,
        Guid branchId,
        Guid warehouseId,
        string payloadFingerprint,
        DateTimeOffset committedAtUtc) =>
        new(
            receiptId,
            installationId,
            setupOperationId,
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
/// A successful result always carries the exact module-owned receipt. Non-success
/// outcomes never carry a fabricated or partial receipt.
/// </summary>
public sealed record FirstRunOrganizationResult
{
    private FirstRunOrganizationResult(
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt? receipt,
        string? reasonCode)
    {
        if (!Enum.IsDefined(outcome))
            throw new ArgumentOutOfRangeException(nameof(outcome));

        var receiptRequired = outcome is
            FirstRunOrganizationOutcome.Created or
            FirstRunOrganizationOutcome.Replayed or
            FirstRunOrganizationOutcome.AlreadyInitialized;
        if (receiptRequired != (receipt is not null))
            throw new ArgumentException(
                "Created/Replayed outcomes and AlreadyInitialized reconciliation require an authoritative receipt; other outcomes must not carry one.",
                nameof(receipt));

        if (!receiptRequired && string.IsNullOrWhiteSpace(reasonCode))
            throw new ArgumentException("A non-success outcome requires a stable reason code.", nameof(reasonCode));

        if (receiptRequired && reasonCode is not null)
            throw new ArgumentException("A receipt-bearing outcome must not carry a failure reason.", nameof(reasonCode));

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
        FirstRunOrganizationOutcome outcome,
        FirstRunOrganizationReceipt receipt)
    {
        ArgumentNullException.ThrowIfNull(command);
        if (outcome is not FirstRunOrganizationOutcome.Created and not FirstRunOrganizationOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentNullException.ThrowIfNull(receipt);
        if (!receipt.Matches(command))
            throw new InvalidOperationException("The Organization receipt does not match the InstallationId, SetupOperationId and payload fingerprint of the first-run command.");
        return new FirstRunOrganizationResult(outcome, receipt, null);
    }

    /// <summary>
    /// Reports that this installation already has a committed Organization
    /// receipt under another or otherwise non-current SetupOperationId. The
    /// receipt is exposed for reconciliation, but IsSuccess remains false and
    /// it cannot be applied as the current command's OrganizationCreated receipt.
    /// </summary>
    public static FirstRunOrganizationResult AlreadyInitialized(
        CreateFirstRunOrganizationCommand attemptedCommand,
        FirstRunOrganizationReceipt existingReceipt)
    {
        ArgumentNullException.ThrowIfNull(attemptedCommand);
        ArgumentNullException.ThrowIfNull(existingReceipt);
        if (!existingReceipt.BelongsToInstallation(attemptedCommand.InstallationId))
            throw new InvalidOperationException("The existing Organization receipt belongs to a different installation.");
        if (existingReceipt.SetupOperationId == attemptedCommand.SetupOperationId)
        {
            throw new InvalidOperationException(
                "The same SetupOperationId must resolve as an exact replay or idempotency conflict, not AlreadyInitialized.");
        }
        return new FirstRunOrganizationResult(
            FirstRunOrganizationOutcome.AlreadyInitialized,
            existingReceipt,
            null);
    }

    public static FirstRunOrganizationResult Failure(
        FirstRunOrganizationOutcome outcome,
        string reasonCode)
    {
        if (outcome is FirstRunOrganizationOutcome.Created
            or FirstRunOrganizationOutcome.Replayed
            or FirstRunOrganizationOutcome.AlreadyInitialized)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        return new FirstRunOrganizationResult(outcome, null, reasonCode);
    }
}

/// <summary>
/// Future Organization-owned execution/read port. Implementations must verify the
/// server-derived Owner actor, preserve one local transaction for all Organization
/// rows plus the durable receipt, and read receipts from PostgreSQL for recovery.
/// No adapter or host registration is introduced by this interface.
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

    /// <summary>
    /// Reads the one existing first-run receipt for an installation regardless of
    /// the requested SetupOperationId. This is used only to detect AlreadyInitialized
    /// and enter reconciliation; the caller must not apply it to a different operation.
    /// </summary>
    ValueTask<FirstRunOrganizationReceipt?> ReadExistingReceiptForInstallationAsync(
        Guid installationId,
        CancellationToken cancellationToken);
}
