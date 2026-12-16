using System;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;
using MDGsm.Organization.Contracts;

namespace MDGsm.Accounting.Application;

/// <summary>
/// Orchestrates the Accounting-owned first-run period command. The only source of
/// OrganizationId is the immutable OrganizationCreated receipt supplied through
/// Organization.Contracts; no caller-provided identifier is accepted.
/// </summary>
public sealed class InitialFiscalPeriodBootstrapService : IInitialFiscalPeriodBootstrapService
{
    private readonly IInitialFiscalPeriodPersistenceStore _store;

    public InitialFiscalPeriodBootstrapService(IInitialFiscalPeriodPersistenceStore store) =>
        _store = store ?? throw new ArgumentNullException(nameof(store));

    public async ValueTask<InitialFiscalPeriodResult> CreateAsync(
        FirstRunOrganizationReceipt organizationReceipt,
        int jalaliYear,
        CancellationToken cancellationToken)
    {
        if (organizationReceipt is null)
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "organization_receipt_missing");

        if (!IsValidOrganizationReceipt(organizationReceipt))
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "organization_receipt_invalid");

        InitialFiscalPeriodInput input;
        try
        {
            input = InitialFiscalPeriodInput.CreateFromPersianYear(jalaliYear);
        }
        catch (ArgumentOutOfRangeException)
        {
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.InvalidInput,
                "jalali_year_out_of_range");
        }

        cancellationToken.ThrowIfCancellationRequested();

        var fingerprint = ComputeFingerprint(organizationReceipt.OrganizationId, input);
        var period = new FiscalPeriod(
            Guid.CreateVersion7(),
            organizationReceipt.OrganizationId,
            input.StartsOn,
            input.EndsOn,
            FiscalPeriodStatus.Open);

        var request = new InitialFiscalPeriodPersistenceRequest(
            organizationReceipt.InstallationId,
            organizationReceipt.SetupOperationId,
            input.JalaliYear,
            InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion,
            fingerprint,
            period);

        var stored = await _store.CreateAtomicallyAsync(request, cancellationToken);
        return ValidateStoreResult(stored, request);
    }

    public async ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));

        var receipt = await _store.ReadCommittedReceiptAsync(installationId, cancellationToken);
        if (receipt is null)
            return null;

        if (receipt.InstallationId != installationId ||
            !StringComparer.Ordinal.Equals(receipt.StepCode, InitialFiscalPeriodReceiptContract.StepCode) ||
            receipt.PayloadFingerprintVersion != InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion ||
            receipt.CreatedAtUtc.Offset != TimeSpan.Zero)
        {
            throw new InvalidDataException(
                "The Accounting receipt reader returned inconsistent or non-authoritative first-run evidence.");
        }

        return receipt;
    }

    private static bool IsValidOrganizationReceipt(FirstRunOrganizationReceipt receipt) =>
        receipt.InstallationId != Guid.Empty &&
        receipt.SetupOperationId != Guid.Empty &&
        receipt.OrganizationId != Guid.Empty &&
        receipt.OrganizationUnitId != Guid.Empty &&
        receipt.BranchId != Guid.Empty &&
        receipt.WarehouseId != Guid.Empty &&
        receipt.OwnerAccountId != Guid.Empty &&
        receipt.CommittedAtUtc.Offset == TimeSpan.Zero &&
        StringComparer.Ordinal.Equals(receipt.StepCode, FirstRunOrganizationReceipt.CurrentStepCode) &&
        receipt.ContractVersion == FirstRunOrganizationReceipt.CurrentContractVersion;

    public static string CreatePayloadFingerprint(Guid organizationId, int jalaliYear)
    {
        var input = InitialFiscalPeriodInput.CreateFromPersianYear(jalaliYear);
        return ComputeFingerprint(organizationId, input);
    }

    private static string ComputeFingerprint(
        Guid organizationId,
        InitialFiscalPeriodInput input)
    {
        if (organizationId == Guid.Empty)
            throw new ArgumentException("OrganizationId is required.", nameof(organizationId));
        ArgumentNullException.ThrowIfNull(input);

        // Canonical UTF-8 bytes: ASCII invariant numeric/date values, no BOM,
        // no trailing newline. InstallationId + SetupOperationId are the stable
        // receipt key; the OrganizationId and complete period input are the payload.
        var canonical = string.Join(
            "|",
            "MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD",
            "v1",
            "PERSIAN",
            organizationId.ToString("D").ToLowerInvariant(),
            input.JalaliYear.ToString("D4", CultureInfo.InvariantCulture),
            input.StartsOn.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            input.EndsOn.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));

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

    private static InitialFiscalPeriodResult ValidateStoreResult(
        InitialFiscalPeriodResult? stored,
        InitialFiscalPeriodPersistenceRequest request)
    {
        if (stored is null)
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_store_returned_no_result");

        if (stored.Outcome is InitialFiscalPeriodOutcome.Created or InitialFiscalPeriodOutcome.Replayed)
        {
            var receipt = stored.Receipt;
            var matches = receipt is not null &&
                (stored.Outcome == InitialFiscalPeriodOutcome.Created
                    ? MatchesCreated(receipt, request)
                    : MatchesReplay(receipt, request));
            if (!matches)
            {
                return InitialFiscalPeriodResult.Failure(
                    InitialFiscalPeriodOutcome.RecoveryRequired,
                    "accounting_created_receipt_mismatch");
            }

            return stored;
        }

        if (stored.Outcome is InitialFiscalPeriodOutcome.AlreadyInitialized or
            InitialFiscalPeriodOutcome.IdempotencyConflict)
        {
            var existing = stored.ExistingReceipt;
            if (existing is null ||
                existing.InstallationId != request.InstallationId ||
                existing.OrganizationId != request.OrganizationId ||
                existing.PayloadFingerprintVersion != request.PayloadFingerprintVersion)
            {
                return InitialFiscalPeriodResult.Failure(
                    InitialFiscalPeriodOutcome.RecoveryRequired,
                    "accounting_existing_receipt_mismatch");
            }

            if (stored.Outcome == InitialFiscalPeriodOutcome.IdempotencyConflict)
            {
                if (existing.SetupOperationId != request.SetupOperationId ||
                    StringComparer.Ordinal.Equals(existing.PayloadFingerprint, request.PayloadFingerprint))
                {
                    return InitialFiscalPeriodResult.Failure(
                        InitialFiscalPeriodOutcome.RecoveryRequired,
                        "accounting_conflict_classification_mismatch");
                }
            }
            else if (existing.SetupOperationId == request.SetupOperationId)
            {
                return InitialFiscalPeriodResult.Failure(
                    InitialFiscalPeriodOutcome.RecoveryRequired,
                    "accounting_initialization_classification_mismatch");
            }

            return stored;
        }

        if (stored.Receipt is not null || stored.ExistingReceipt is not null)
        {
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_failure_included_unexpected_receipt");
        }

        return stored;
    }

    private static bool MatchesCreated(
        InitialFiscalPeriodCreatedReceipt receipt,
        InitialFiscalPeriodPersistenceRequest request) =>
        MatchesReplay(receipt, request) &&
        receipt.PeriodId == request.Period.PeriodId;

    private static bool MatchesReplay(
        InitialFiscalPeriodCreatedReceipt receipt,
        InitialFiscalPeriodPersistenceRequest request) =>
        receipt.InstallationId == request.InstallationId &&
        receipt.SetupOperationId == request.SetupOperationId &&
        receipt.OrganizationId == request.OrganizationId &&
        receipt.PayloadFingerprintVersion == request.PayloadFingerprintVersion &&
        StringComparer.Ordinal.Equals(receipt.StepCode, InitialFiscalPeriodReceiptContract.StepCode) &&
        StringComparer.Ordinal.Equals(receipt.PayloadFingerprint, request.PayloadFingerprint) &&
        receipt.CreatedAtUtc.Offset == TimeSpan.Zero;
}
