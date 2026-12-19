using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Application.Setup;
using MDGsm.Organization.Application;

namespace MDGsm.Api;

/// <summary>
/// Platform adapter over Accounting's first FiscalPeriod command. OrganizationId
/// is accepted only after it has been resolved from the committed Organization
/// receipt; Accounting never receives a client-supplied OrganizationId.
/// </summary>
public sealed class PostgresInitialSetupFiscalPeriodBootstrapPort(
    IInitialFiscalPeriodBootstrapService accounting,
    IFirstRunOrganizationBootstrapService organization)
    : IInitialSetupFiscalPeriodBootstrapPort
{
    private readonly IInitialFiscalPeriodBootstrapService _accounting =
        accounting ?? throw new ArgumentNullException(nameof(accounting));
    private readonly IFirstRunOrganizationBootstrapService _organization =
        organization ?? throw new ArgumentNullException(nameof(organization));

    public string CreatePayloadFingerprint(
        Guid installationId,
        Guid setupOperationId,
        int jalaliFiscalYear,
        Guid verifiedOrganizationId)
    {
        if (installationId == Guid.Empty || setupOperationId == Guid.Empty || verifiedOrganizationId == Guid.Empty)
            throw new ArgumentException("Installation, Setup operation and verified Organization identifiers are required.");
        return InitialFiscalPeriodBootstrapService.CreatePayloadFingerprint(
            verifiedOrganizationId, jalaliFiscalYear);
    }

    public async ValueTask ExecuteAsync(
        Guid installationId,
        Guid setupOperationId,
        int jalaliFiscalYear,
        Guid verifiedOrganizationId,
        CancellationToken cancellationToken)
    {
        var organizationReceipt = await _organization.ReadCommittedReceiptAsync(
            installationId, cancellationToken).ConfigureAwait(false);
        if (organizationReceipt is null ||
            organizationReceipt.SetupOperationId != setupOperationId ||
            organizationReceipt.OrganizationId != verifiedOrganizationId)
        {
            throw new InvalidDataException(
                "Accounting cannot start without the exact committed Organization receipt for this Setup operation.");
        }

        var result = await _accounting.CreateAsync(
            organizationReceipt, jalaliFiscalYear, cancellationToken).ConfigureAwait(false);
        if (!result.CanAdvanceWizard)
        {
            throw new InvalidOperationException(
                "Accounting first FiscalPeriod command did not commit: " +
                (result.ReasonCode ?? result.Outcome.ToString()));
        }
    }

    public async ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        var receipt = await _accounting.ReadCommittedReceiptAsync(
            installationId, cancellationToken).ConfigureAwait(false);
        if (receipt is null)
            return null;

        if (receipt.InstallationId != installationId ||
            receipt.SetupOperationId != setupOperationId ||
            receipt.ReceiptId != setupOperationId ||
            receipt.OrganizationId == Guid.Empty ||
            receipt.PeriodId == Guid.Empty ||
            !StringComparer.Ordinal.Equals(receipt.StepCode, InitialFiscalPeriodReceiptContract.StepCode))
        {
            throw new InvalidDataException("The Accounting first-period receipt does not match the exact Platform Setup operation.");
        }

        return new SetupStepReceipt(
            installationId,
            setupOperationId,
            InitialSetupStage.InitialFiscalPeriodCreated,
            SetupReceiptOwner.Accounting,
            receipt.ReceiptId,
            receipt.PayloadFingerprint,
            receipt.CreatedAtUtc,
            new SetupResourceReferences(
                OrganizationId: receipt.OrganizationId,
                FiscalPeriodId: receipt.PeriodId));
    }
}
