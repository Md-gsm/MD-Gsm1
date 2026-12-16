using System;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

/// <summary>
/// Immutable owner-side persistence request. Infrastructure receives this complete
/// Accounting-owned payload and must atomically insert the FiscalPeriod and receipt.
/// </summary>
public sealed class InitialFiscalPeriodPersistenceRequest
{
    internal InitialFiscalPeriodPersistenceRequest(
        Guid installationId,
        Guid setupOperationId,
        int jalaliYear,
        short payloadFingerprintVersion,
        string payloadFingerprint,
        FiscalPeriod period)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        if (jalaliYear <= 0)
            throw new ArgumentOutOfRangeException(nameof(jalaliYear));
        if (payloadFingerprintVersion != InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion)
            throw new ArgumentOutOfRangeException(nameof(payloadFingerprintVersion));
        if (payloadFingerprint is null ||
            payloadFingerprint.Length != 64 ||
            !IsSha256Hex(payloadFingerprint))
            throw new ArgumentException("Payload fingerprint must be a SHA-256 hexadecimal digest.", nameof(payloadFingerprint));
        ArgumentNullException.ThrowIfNull(period);
        if (period.PeriodId == Guid.Empty || period.OrganizationId == Guid.Empty)
            throw new ArgumentException("FiscalPeriodId and OrganizationId are required.", nameof(period));
        if (period.StartsOn > period.EndsOn || period.Status != FiscalPeriodStatus.Open)
            throw new ArgumentException("An initial FiscalPeriod must have an inclusive valid range and Open status.", nameof(period));

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        JalaliYear = jalaliYear;
        PayloadFingerprintVersion = payloadFingerprintVersion;
        PayloadFingerprint = payloadFingerprint.ToLowerInvariant();
        Period = period;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public Guid OrganizationId => Period.OrganizationId;
    public int JalaliYear { get; }
    public short PayloadFingerprintVersion { get; }
    public string PayloadFingerprint { get; }
    public FiscalPeriod Period { get; }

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
/// Accounting-owned persistence port. Implementations must create the period and
/// InitialFiscalPeriodCreated receipt in one local transaction, enforce the SQL
/// uniqueness constraints, and resolve an unknown COMMIT by a fresh authoritative
/// receipt read. They must never write Organization tables or use a distributed
/// transaction.
/// </summary>
public interface IInitialFiscalPeriodPersistenceStore
{
    ValueTask<InitialFiscalPeriodResult> CreateAtomicallyAsync(
        InitialFiscalPeriodPersistenceRequest request,
        CancellationToken cancellationToken);

    /// <summary>
    /// Read-only reconciliation by the installation-wide unique receipt key.
    /// No in-progress or inferred receipt may be returned.
    /// </summary>
    ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken);
}
