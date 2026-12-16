using System;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Contracts;

namespace MDGsm.Accounting.Contracts;

/// <summary>
/// Stable receipt semantics for the one first-run FiscalPeriod owned by Accounting.
/// </summary>
public static class InitialFiscalPeriodReceiptContract
{
    public const string StepCode = "InitialFiscalPeriodCreated";
    public const short CurrentFingerprintVersion = 1;
}

public enum InitialFiscalPeriodOutcome
{
    Created = 1,
    Replayed = 2,
    AlreadyInitialized = 3,
    IdempotencyConflict = 4,
    RecoveryRequired = 5,
    Unavailable = 6,
    InvalidInput = 7
}

/// <summary>
/// Immutable Accounting-owned proof that the initial FiscalPeriod and its receipt
/// committed together. SetupOperationId is the durable receipt identity; no
/// separate synthetic receipt identifier is introduced.
/// </summary>
public sealed record InitialFiscalPeriodCreatedReceipt
{
    internal InitialFiscalPeriodCreatedReceipt(
        Guid installationId,
        Guid setupOperationId,
        Guid organizationId,
        Guid periodId,
        short payloadFingerprintVersion,
        string payloadFingerprint,
        DateTimeOffset createdAtUtc)
    {
        RequireId(installationId, nameof(installationId));
        RequireId(setupOperationId, nameof(setupOperationId));
        RequireId(organizationId, nameof(organizationId));
        RequireId(periodId, nameof(periodId));

        if (payloadFingerprintVersion != InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion)
            throw new ArgumentOutOfRangeException(nameof(payloadFingerprintVersion));
        if (payloadFingerprint is null ||
            payloadFingerprint.Length != 64 ||
            !IsSha256Hex(payloadFingerprint))
            throw new ArgumentException("Payload fingerprint must be a SHA-256 hexadecimal digest.", nameof(payloadFingerprint));
        if (createdAtUtc.Offset != TimeSpan.Zero)
            throw new ArgumentException("Receipt timestamp must be UTC.", nameof(createdAtUtc));

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        OrganizationId = organizationId;
        PeriodId = periodId;
        PayloadFingerprintVersion = payloadFingerprintVersion;
        PayloadFingerprint = payloadFingerprint.ToLowerInvariant();
        CreatedAtUtc = createdAtUtc;
    }

    /// <summary>The stable module receipt identifier consumed by Platform.</summary>
    public Guid ReceiptId => SetupOperationId;
    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public Guid OrganizationId { get; }
    public Guid PeriodId { get; }
    public string StepCode => InitialFiscalPeriodReceiptContract.StepCode;
    public short PayloadFingerprintVersion { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset CreatedAtUtc { get; }

    internal static InitialFiscalPeriodCreatedReceipt Create(
        Guid installationId,
        Guid setupOperationId,
        Guid organizationId,
        Guid periodId,
        short payloadFingerprintVersion,
        string payloadFingerprint,
        DateTimeOffset createdAtUtc) =>
        new(
            installationId,
            setupOperationId,
            organizationId,
            periodId,
            payloadFingerprintVersion,
            payloadFingerprint,
            createdAtUtc);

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

/// <summary>
/// Result of the owner-owned first-run operation. Only Created/Replayed can
/// advance the Wizard. All ambiguous or mismatched outcomes fail closed.
/// </summary>
public sealed record InitialFiscalPeriodResult
{
    private InitialFiscalPeriodResult(
        InitialFiscalPeriodOutcome outcome,
        InitialFiscalPeriodCreatedReceipt? receipt,
        InitialFiscalPeriodCreatedReceipt? existingReceipt,
        string? reasonCode)
    {
        if (!Enum.IsDefined(outcome))
            throw new ArgumentOutOfRangeException(nameof(outcome));

        var succeeded = outcome is InitialFiscalPeriodOutcome.Created or InitialFiscalPeriodOutcome.Replayed;
        var hasExisting = outcome is InitialFiscalPeriodOutcome.AlreadyInitialized or
            InitialFiscalPeriodOutcome.IdempotencyConflict;

        if (succeeded != (receipt is not null))
            throw new ArgumentException("Created/Replayed outcomes require the exact committed receipt.", nameof(receipt));
        if (hasExisting != (existingReceipt is not null))
            throw new ArgumentException("AlreadyInitialized/IdempotencyConflict require the authoritative existing receipt.", nameof(existingReceipt));
        if (receipt is not null && existingReceipt is not null)
            throw new ArgumentException("A result cannot contain both a success and existing receipt.");
        if (succeeded && reasonCode is not null)
            throw new ArgumentException("A successful result cannot contain a failure reason.", nameof(reasonCode));
        if (!succeeded && string.IsNullOrWhiteSpace(reasonCode))
            throw new ArgumentException("A non-success result requires a stable reason code.", nameof(reasonCode));

        if (outcome == InitialFiscalPeriodOutcome.AlreadyInitialized &&
            !StringComparer.Ordinal.Equals(reasonCode, "accounting_initial_period_already_initialized"))
            throw new ArgumentException("AlreadyInitialized must use its stable reason code.", nameof(reasonCode));
        if (outcome == InitialFiscalPeriodOutcome.IdempotencyConflict &&
            !StringComparer.Ordinal.Equals(reasonCode, "accounting_initial_period_idempotency_conflict"))
            throw new ArgumentException("IdempotencyConflict must use its stable reason code.", nameof(reasonCode));

        Outcome = outcome;
        Receipt = receipt;
        ExistingReceipt = existingReceipt;
        ReasonCode = reasonCode;
    }

    public InitialFiscalPeriodOutcome Outcome { get; }
    public InitialFiscalPeriodCreatedReceipt? Receipt { get; }
    public InitialFiscalPeriodCreatedReceipt? ExistingReceipt { get; }
    public string? ReasonCode { get; }
    public bool CanAdvanceWizard =>
        (Outcome is InitialFiscalPeriodOutcome.Created or InitialFiscalPeriodOutcome.Replayed) &&
        Receipt is not null;

    internal static InitialFiscalPeriodResult Success(
        InitialFiscalPeriodOutcome outcome,
        InitialFiscalPeriodCreatedReceipt receipt)
    {
        if (outcome is not InitialFiscalPeriodOutcome.Created and not InitialFiscalPeriodOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentNullException.ThrowIfNull(receipt);
        return new InitialFiscalPeriodResult(outcome, receipt, null, null);
    }

    internal static InitialFiscalPeriodResult Existing(
        InitialFiscalPeriodOutcome outcome,
        InitialFiscalPeriodCreatedReceipt existingReceipt)
    {
        if (outcome is not InitialFiscalPeriodOutcome.AlreadyInitialized and not InitialFiscalPeriodOutcome.IdempotencyConflict)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentNullException.ThrowIfNull(existingReceipt);
        var reason = outcome == InitialFiscalPeriodOutcome.AlreadyInitialized
            ? "accounting_initial_period_already_initialized"
            : "accounting_initial_period_idempotency_conflict";
        return new InitialFiscalPeriodResult(outcome, null, existingReceipt, reason);
    }

    internal static InitialFiscalPeriodResult Failure(
        InitialFiscalPeriodOutcome outcome,
        string reasonCode)
    {
        if (outcome is not InitialFiscalPeriodOutcome.RecoveryRequired and
            not InitialFiscalPeriodOutcome.Unavailable and
            not InitialFiscalPeriodOutcome.InvalidInput)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        return new InitialFiscalPeriodResult(outcome, null, null, reasonCode);
    }
}

/// <summary>
/// Public Accounting application boundary used by the Platform first-run
/// orchestrator. It accepts a committed Organization receipt, never an
/// OrganizationId supplied outside the trusted Organization Contracts object.
/// </summary>
public interface IInitialFiscalPeriodBootstrapService
{
    ValueTask<InitialFiscalPeriodResult> CreateAsync(
        FirstRunOrganizationReceipt organizationReceipt,
        int jalaliYear,
        CancellationToken cancellationToken);

    /// <summary>
    /// Reads the authoritative Accounting receipt after restart/unknown commit.
    /// This read does not create, repair or mutate any record.
    /// </summary>
    ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken);
}
