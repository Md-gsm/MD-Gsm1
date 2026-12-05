using System.Data.Common;

namespace MDGsm.Persons.Contracts;

public static class PartyResourceContract
{
    public const string ResourceKey = "persons.party";
    public const string CurrentVersion = "1.0";
}

public enum PartyResourceResolutionStatus
{
    Resolved = 1,
    Denied = 2,
    Unavailable = 3
}

/// <summary>
/// Source-owned evidence that one exact Party resource exists and is active.
/// Resolved is not an IdentityAccess permission grant; the host must combine it
/// with the current permission and the resource's accepted record-access policy.
/// </summary>
public sealed record PartyResourceResolution(
    string ResourceKey,
    Guid? ResourceId,
    PartyResourceResolutionStatus Status,
    string ContractVersion,
    string ReasonCode)
{
    public bool IsResolved =>
        Status == PartyResourceResolutionStatus.Resolved
        && ResourceKey == PartyResourceContract.ResourceKey
        && ResourceId is { } id && id != Guid.Empty
        && ContractVersion == PartyResourceContract.CurrentVersion;
}

public interface IPartyResourceResolver
{
    /// <summary>
    /// Resolves an exact Party row from Persons-owned persistence and holds a row-share
    /// lock until the caller's supplied transaction commits or rolls back.
    /// </summary>
    Task<PartyResourceResolution> ResolveAsync(
        Guid partyId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
