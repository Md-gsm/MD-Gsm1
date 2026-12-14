using MDGsm.Persons.Application;
using MDGsm.Persons.Contracts;
using MDGsm.Persons.Domain;
using MDGsm.Persons.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Persons;

public sealed class PartyResourceResolverPostgresTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Active_party_is_resolved_and_row_share_lock_is_held_until_caller_transaction_ends()
    {
        string partyId;
        await using (var seed = await TestScope.OpenAsync())
        {
            var created = await seed.Repository.AddNaturalAsync(
                NewNatural(), Actor, Guid.CreateVersion7(), seed.Transaction, default);
            partyId = created.PartyId;
            await seed.CommitAsync();
        }

        await using var scope = await TestScope.OpenAsync();
        var resolver = new PostgresPartyResourceResolver();
        var id = Guid.Parse(partyId);
        var result = await resolver.ResolveAsync(id, scope.Connection, scope.Transaction, default);

        Assert.True(result.IsResolved);
        Assert.Equal(PartyResourceContract.ResourceKey, result.ResourceKey);
        Assert.Equal(id, result.ResourceId);
        Assert.Equal(PartyResourceResolutionStatus.Resolved, result.Status);

        await using var competingConnection = await scope.DataSource.OpenConnectionAsync();
        await using (var setTimeout = new NpgsqlCommand("SET lock_timeout = '150ms';", competingConnection))
            await setTimeout.ExecuteNonQueryAsync();

        await using (var competingUpdate = new NpgsqlCommand(
            "UPDATE persons SET is_active = false WHERE party_id = @party_id;",
            competingConnection))
        {
            competingUpdate.Parameters.AddWithValue("party_id", id);
            var blocked = await Assert.ThrowsAsync<PostgresException>(
                () => competingUpdate.ExecuteNonQueryAsync());
            Assert.Equal(PostgresErrorCodes.LockNotAvailable, blocked.SqlState);
        }

        await scope.CommitAsync();
        await using var afterCommit = new NpgsqlCommand(
            "UPDATE persons SET is_active = false WHERE party_id = @party_id;",
            competingConnection);
        afterCommit.Parameters.AddWithValue("party_id", id);
        Assert.Equal(1, await afterCommit.ExecuteNonQueryAsync());
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Missing_or_inactive_party_is_denied_without_returning_resource_identity()
    {
        await using var scope = await TestScope.OpenAsync();
        var created = await scope.Repository.AddNaturalAsync(
            NewNatural(), Actor, Guid.CreateVersion7(), scope.Transaction, default);
        var id = Guid.Parse(created.PartyId);

        await using (var deactivate = new NpgsqlCommand(
            "UPDATE persons SET is_active = false WHERE party_id = @party_id;",
            scope.Connection, scope.Transaction))
        {
            deactivate.Parameters.AddWithValue("party_id", id);
            Assert.Equal(1, await deactivate.ExecuteNonQueryAsync());
        }

        var resolver = new PostgresPartyResourceResolver();
        var inactive = await resolver.ResolveAsync(id, scope.Connection, scope.Transaction, default);
        Assert.Equal(PartyResourceResolutionStatus.Denied, inactive.Status);
        Assert.Null(inactive.ResourceId);
        Assert.False(inactive.IsResolved);

        var missing = await resolver.ResolveAsync(Guid.CreateVersion7(), scope.Connection, scope.Transaction, default);
        Assert.Equal(PartyResourceResolutionStatus.Denied, missing.Status);
        Assert.Null(missing.ResourceId);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Transaction_connection_mismatch_returns_unavailable()
    {
        await using var first = await TestScope.OpenAsync();
        await using var second = await TestScope.OpenAsync();

        var result = await new PostgresPartyResourceResolver().ResolveAsync(
            Guid.CreateVersion7(), first.Connection, second.Transaction, default);

        Assert.Equal(PartyResourceResolutionStatus.Unavailable, result.Status);
        Assert.Null(result.ResourceId);
        Assert.False(result.IsResolved);
    }

    private const string Actor = "ia-g3-party-resolver-ci";

    private static RegisterNaturalParty NewNatural() =>
        new(
            GivenName: "علی",
            FamilyName: "رضایی",
            Roles: PartyBusinessRoles.Customer,
            NationalId: Random.Shared.NextInt64(1_000_000_000L, 9_999_999_999L).ToString(),
            PrimaryMobile: "09125550123",
            AlternateMobile: null,
            Landline: null,
            Email: null,
            Province: "تهران",
            City: "تهران",
            PostalCode: "1234567890",
            AddressLine: "خیابان آزمایشی",
            AcquaintanceSource: PartyAcquaintanceSource.Unknown,
            InternalNote: "گزارش آزمون Resolver",
            CommunicationPreferences: PartyCommunicationPreferences.Default,
            WorkClassification: null,
            CountryCode: "IR");

    private sealed class TestScope : IAsyncDisposable
    {
        private bool _transactionCompleted;

        private TestScope(NpgsqlDataSource dataSource, NpgsqlConnection connection, NpgsqlTransaction transaction)
        {
            DataSource = dataSource;
            Connection = connection;
            Transaction = transaction;
            Repository = new PostgresPartyRepository(dataSource);
        }

        public NpgsqlDataSource DataSource { get; }
        public NpgsqlConnection Connection { get; }
        public NpgsqlTransaction Transaction { get; }
        public PostgresPartyRepository Repository { get; }

        public static async Task<TestScope> OpenAsync()
        {
            var connectionString = Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
            Assert.False(string.IsNullOrWhiteSpace(connectionString),
                "The integration test requires the disposable PostgreSQL database supplied by CI.");

            var dataSource = NpgsqlDataSource.Create(connectionString!);
            var connection = await dataSource.OpenConnectionAsync();
            await using (var marker = new NpgsqlCommand(
                "SELECT coalesce(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();",
                connection))
            {
                var comment = (string?)await marker.ExecuteScalarAsync();
                Assert.Contains("MDGSM_DISPOSABLE_TEST_DB", comment ?? string.Empty);
            }

            var transaction = await connection.BeginTransactionAsync();
            return new TestScope(dataSource, connection, transaction);
        }

        public async Task CommitAsync()
        {
            await Transaction.CommitAsync();
            _transactionCompleted = true;
        }

        public async ValueTask DisposeAsync()
        {
            if (!_transactionCompleted)
                await Transaction.RollbackAsync();
            await Transaction.DisposeAsync();
            await Connection.DisposeAsync();
            await DataSource.DisposeAsync();
        }
    }
}
