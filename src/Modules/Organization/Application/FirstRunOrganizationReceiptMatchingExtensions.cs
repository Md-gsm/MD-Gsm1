using System;
using MDGsm.Organization.Contracts;

namespace MDGsm.Organization.Application;

/// <summary>
/// Organization Application-owned matching logic. The public receipt type remains
/// independent of Application and can therefore be consumed by other modules
/// without introducing a reference back to Organization.Application.
/// </summary>
public static class FirstRunOrganizationReceiptMatchingExtensions
{
    public static bool Matches(
        this FirstRunOrganizationReceipt receipt,
        CreateFirstRunOrganizationCommand command,
        Guid verifiedOwnerAccountId)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        ArgumentNullException.ThrowIfNull(command);
        if (verifiedOwnerAccountId == Guid.Empty)
            throw new ArgumentException("A verified Owner AccountId is required.", nameof(verifiedOwnerAccountId));

        return receipt.InstallationId == command.InstallationId &&
               receipt.SetupOperationId == command.SetupOperationId &&
               StringComparer.Ordinal.Equals(receipt.StepCode, command.StepCode) &&
               receipt.ContractVersion == command.ContractVersion &&
               receipt.OwnerAccountId == verifiedOwnerAccountId &&
               StringComparer.Ordinal.Equals(
                   receipt.PayloadFingerprint,
                   command.ComputePayloadFingerprint(verifiedOwnerAccountId));
    }
}
