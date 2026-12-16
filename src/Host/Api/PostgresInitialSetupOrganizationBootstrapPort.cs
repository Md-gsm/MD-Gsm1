using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Application.Setup;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;

namespace MDGsm.Api;

/// <summary>
/// Platform adapter over the Organization-owned first-run command. It passes
/// only the one-use server-minted local proof and converts the immutable
/// Organization receipt into Platform's cross-module receipt envelope.
/// </summary>
public sealed class PostgresInitialSetupOrganizationBootstrapPort(
    IFirstRunOrganizationBootstrapService organization,
    InitialSetupLocalContinuationProofContext continuationProof,
    TimeProvider timeProvider)
    : IInitialSetupOrganizationBootstrapPort
{
    private readonly IFirstRunOrganizationBootstrapService _organization =
        organization ?? throw new ArgumentNullException(nameof(organization));
    private readonly InitialSetupLocalContinuationProofContext _continuationProof =
        continuationProof ?? throw new ArgumentNullException(nameof(continuationProof));
    private readonly TimeProvider _timeProvider =
        timeProvider ?? throw new ArgumentNullException(nameof(timeProvider));

    public string CreatePayloadFingerprint(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        Guid verifiedOwnerAccountId)
    {
        var payload = CreatePayload(installationId, setupOperationId, shopDisplayName);
        return payload.ComputePayloadFingerprint(verifiedOwnerAccountId);
    }

    public async ValueTask ExecuteAsync(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        Guid verifiedOwnerAccountId,
        CancellationToken cancellationToken)
    {
        if (verifiedOwnerAccountId == Guid.Empty)
            throw new ArgumentException("Verified Owner AccountId is required.", nameof(verifiedOwnerAccountId));

        var proof = _continuationProof.Take();
        if (proof.InstallationId != installationId ||
            proof.SetupOperationId != setupOperationId ||
            proof.AccountId != verifiedOwnerAccountId)
        {
            throw new UnauthorizedAccessException("The local-continuation proof does not match the exact first-run Organization command.");
        }

        var payload = CreatePayload(installationId, setupOperationId, shopDisplayName);
        var requestContext = OrganizationRequestContext.Create(
            AccountReference.From(verifiedOwnerAccountId),
            setupOperationId,
            _timeProvider.GetUtcNow(),
            idempotencyKey: payload.IdempotencyKey);
        var command = new OrganizationCommand<CreateFirstRunOrganizationCommand>(requestContext, payload);

        var result = await _organization.ExecuteAsync(command, proof, cancellationToken).ConfigureAwait(false);
        if (!result.IsSuccess)
        {
            throw new InvalidOperationException(
                "Organization first-run command did not commit: " + (result.ReasonCode ?? result.Outcome.ToString()));
        }
    }

    public async ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        var receipt = await _organization.ReadCommittedReceiptAsync(
            installationId, cancellationToken).ConfigureAwait(false);
        if (receipt is null)
            return null;

        if (receipt.InstallationId != installationId ||
            receipt.SetupOperationId != setupOperationId ||
            receipt.OwnerAccountId == Guid.Empty ||
            receipt.ReceiptId != setupOperationId ||
            !StringComparer.Ordinal.Equals(receipt.StepCode, FirstRunOrganizationReceipt.CurrentStepCode) ||
            receipt.ContractVersion != FirstRunOrganizationReceipt.CurrentContractVersion)
        {
            throw new InvalidDataException("The Organization first-run receipt does not match the exact Platform Setup operation.");
        }

        return new SetupStepReceipt(
            installationId,
            setupOperationId,
            InitialSetupStage.OrganizationCreated,
            SetupReceiptOwner.Organization,
            receipt.ReceiptId,
            receipt.PayloadFingerprint,
            receipt.CommittedAtUtc,
            new SetupResourceReferences(
                AccountId: receipt.OwnerAccountId,
                OrganizationId: receipt.OrganizationId,
                OrganizationUnitId: receipt.OrganizationUnitId,
                BranchId: receipt.BranchId,
                WarehouseId: receipt.WarehouseId,
                OwnerAccountId: receipt.OwnerAccountId,
                AccountBranchAssignmentId: receipt.AccountBranchAssignmentId,
                AccountWarehouseAssignmentId: receipt.AccountWarehouseAssignmentId));
    }

    private static CreateFirstRunOrganizationCommand CreatePayload(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName)
    {
        var input = FirstRunOrganizationInput.Create(shopDisplayName);
        return CreateFirstRunOrganizationCommand.Create(installationId, setupOperationId, input);
    }
}
