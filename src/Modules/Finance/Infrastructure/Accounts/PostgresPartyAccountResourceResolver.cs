using System.Data;
using MDGsm.Finance.Contracts;
using MDGsm.Persons.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Finance.Infrastructure.Accounts;

public enum PartyAccountResourceResolutionStatus { Resolved = 1, Denied = 2, Unavailable = 3 }

/// <summary>Denied/Unavailable deliberately expose no account or Party identifiers.</summary>
public sealed record PartyAccountResourceResolution(
    PartyAccountResourceResolutionStatus Status,
    PartyAccountReference? Reference,
    string ReasonCode);

/// <summary>Read-only Finance Party subaccount lookup in the caller's exact PostgreSQL transaction.</summary>
public sealed class PostgresPartyAccountResourceResolver
{
    private readonly IPartyReferenceValidator _partyReferenceValidator;

    public PostgresPartyAccountResourceResolver(IPartyReferenceValidator partyReferenceValidator)
    {
        _partyReferenceValidator = partyReferenceValidator ?? throw new ArgumentNullException(nameof(partyReferenceValidator));
    }

    public async Task<PartyAccountResourceResolution> ResolveAsync(
        Guid partyId, NpgsqlConnection connection, NpgsqlTransaction transaction,
        CancellationToken cancellationToken = default)
    {
        if (partyId == Guid.Empty) return Denied("PARTY_ID_INVALID");
        if (connection is null || transaction is null || connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
            return Unavailable("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            // Persons is authoritative for Party existence/activity and takes FOR SHARE in this transaction.
            if (!await _partyReferenceValidator.IsActiveAsync(partyId, connection, transaction, cancellationToken))
                return Denied("PARTY_NOT_ACTIVE");

            await using var command = new NpgsqlCommand("""
                SELECT account_id, party_id, created_at_utc
                FROM finance_party_accounts
                WHERE party_id = @party_id
                FOR SHARE;
                """, connection, transaction);
            command.Parameters.AddWithValue("party_id", NpgsqlDbType.Uuid, partyId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            if (!await reader.ReadAsync(cancellationToken)) return Denied("SUBACCOUNT_NOT_FOUND");

            var reference = new PartyAccountReference(reader.GetGuid(0), reader.GetGuid(1),
                DateTime.SpecifyKind(reader.GetDateTime(2), DateTimeKind.Utc));
            if (await reader.ReadAsync(cancellationToken)) return Unavailable("SUBACCOUNT_INTEGRITY_CONFLICT");
            return new PartyAccountResourceResolution(PartyAccountResourceResolutionStatus.Resolved, reference, "SUBACCOUNT_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable("SUBACCOUNT_SOURCE_UNAVAILABLE"); }
    }

    private static PartyAccountResourceResolution Denied(string code) => new(PartyAccountResourceResolutionStatus.Denied, null, code);
    private static PartyAccountResourceResolution Unavailable(string code) => new(PartyAccountResourceResolutionStatus.Unavailable, null, code);
}
