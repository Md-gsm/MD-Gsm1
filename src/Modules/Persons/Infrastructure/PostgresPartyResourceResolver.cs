using System.Data;
using System.Data.Common;
using MDGsm.Persons.Contracts;
using Npgsql;

namespace MDGsm.Persons.Infrastructure;

/// <summary>
/// Persons-owned resource resolver. It validates the exact active Party row in the
/// caller's PostgreSQL transaction and holds FOR SHARE until that transaction ends.
/// It does not grant permission, infer repair assignment, or resolve Branch/Warehouse scope.
/// </summary>
public sealed class PostgresPartyResourceResolver : IPartyResourceResolver
{
    public async Task<PartyResourceResolution> ResolveAsync(
        Guid partyId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        if (partyId == Guid.Empty)
            return Denied("invalid_resource_selector");

        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (connection is not NpgsqlConnection postgresConnection
            || transaction is not NpgsqlTransaction postgresTransaction
            || !ReferenceEquals(postgresTransaction.Connection, postgresConnection)
            || postgresConnection.State != ConnectionState.Open)
        {
            return Unavailable("resource_transaction_unavailable");
        }

        try
        {
            await using var command = new NpgsqlCommand(
                "SELECT party_id, is_active FROM persons WHERE party_id = @party_id FOR SHARE;",
                postgresConnection,
                postgresTransaction);
            command.Parameters.AddWithValue("party_id", partyId);

            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            if (!await reader.ReadAsync(cancellationToken))
                return Denied("resource_not_available");

            var resolvedId = reader.GetGuid(0);
            var isActive = reader.GetBoolean(1);
            if (!isActive || resolvedId != partyId)
                return Denied("resource_not_available");

            return new PartyResourceResolution(
                PartyResourceContract.ResourceKey,
                resolvedId,
                PartyResourceResolutionStatus.Resolved,
                PartyResourceContract.CurrentVersion,
                "active_party_resolved_in_caller_transaction");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return Unavailable("resource_resolution_unavailable");
        }
    }

    private static PartyResourceResolution Denied(string reasonCode) =>
        new(
            PartyResourceContract.ResourceKey,
            null,
            PartyResourceResolutionStatus.Denied,
            PartyResourceContract.CurrentVersion,
            reasonCode);

    private static PartyResourceResolution Unavailable(string reasonCode) =>
        new(
            PartyResourceContract.ResourceKey,
            null,
            PartyResourceResolutionStatus.Unavailable,
            PartyResourceContract.CurrentVersion,
            reasonCode);
}
