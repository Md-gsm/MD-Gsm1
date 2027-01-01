using System.Data;
using System.Data.Common;
using System.Diagnostics.CodeAnalysis;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class AccountClassVocabularyServiceTests
{
    [Fact]
    public async Task Empty_approved_vocabulary_returns_an_empty_catalog_without_inferred_classes()
    {
        var store = new FakeStore([]);
        var service = new AccountClassVocabularyService(store);
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        var catalog = await service.GetApprovedCatalogAsync(
            connection, transaction, CancellationToken.None);

        Assert.Equal("AccountClassVocabulary/1.0", catalog.ContractVersion);
        Assert.Equal(0, catalog.ItemCount);
        Assert.Empty(catalog.Items);
        Assert.Equal(1, store.ReadCount);
    }

    [Fact]
    public async Task Unapproved_or_missing_class_code_is_rejected()
    {
        var service = new AccountClassVocabularyService(new FakeStore([]));
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        var exception = await Assert.ThrowsAsync<AccountClassNotApprovedException>(() =>
            service.RequireApprovedAsync(connection, transaction, "ASSET", CancellationToken.None));

        Assert.Equal("ASSET", exception.Code);
    }

    [Fact]
    public async Task Approved_class_is_returned_with_exact_dual_decision_and_source_lineage()
    {
        var row = ApprovedRow();
        var service = new AccountClassVocabularyService(new FakeStore([row]));
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        var item = await service.RequireApprovedAsync(
            connection, transaction, "ASSET", CancellationToken.None);

        Assert.Equal("ASSET", item.Code);
        Assert.Equal(2, item.DefinitionVersion);
        Assert.Equal("OWNER-DECISION-17", item.OwnerDecisionRef);
        Assert.Equal(3, item.OwnerDecisionVersion);
        Assert.Equal("ARCH-DECISION-04", item.ArchitectureDecisionRef);
        Assert.Equal(1, item.ArchitectureDecisionVersion);
        Assert.Equal("source-taxonomy", item.SourceRef);
        Assert.Equal(2, item.SourceVersion);
        Assert.Equal("docs/accounting/account-class.md#asset", item.SourceLocator);
        Assert.Equal(System.Text.Json.JsonValueKind.Object, item.CompatibilityContract.ValueKind);
        Assert.Equal("Asset", item.CompatibilityContract.GetProperty("accountNature").GetString());
    }

    [Fact]
    public async Task Duplicate_approved_codes_fail_closed_instead_of_selecting_an_arbitrary_row()
    {
        var service = new AccountClassVocabularyService(new FakeStore([ApprovedRow(), ApprovedRow()]));
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            service.GetApprovedCatalogAsync(connection, transaction, CancellationToken.None));
    }

    [Fact]
    public async Task Reusing_the_same_decision_for_Owner_and_Architecture_is_rejected()
    {
        var row = ApprovedRow() with { ArchitectureDecisionRef = "OWNER-DECISION-17" };
        var service = new AccountClassVocabularyService(new FakeStore([row]));
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            service.GetApprovedCatalogAsync(connection, transaction, CancellationToken.None));
    }

    [Theory]
    [InlineData("asset")]
    [InlineData("ASSET ")]
    [InlineData("ASSET\\n")]
    [InlineData("ASSET\\r\\n")]
    [InlineData("A")]
    [InlineData("ASSET-CODE")]
    [InlineData("ASSET/CODE")]
    public async Task Noncanonical_code_input_is_rejected_without_database_lookup(string code)
    {
        var store = new FakeStore([]);
        var service = new AccountClassVocabularyService(store);
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.RequireApprovedAsync(connection, transaction, code, CancellationToken.None));

        Assert.Equal(0, store.ReadCount);
    }

    [Fact]
    public async Task Compatibility_contract_must_be_a_json_object()
    {
        var row = ApprovedRow() with { CompatibilityContractJson = "[]" };
        var service = new AccountClassVocabularyService(new FakeStore([row]));
        using var connection = new FakeConnection();
        using var transaction = connection.BeginTransaction();

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            service.GetApprovedCatalogAsync(connection, transaction, CancellationToken.None));
    }

    [Fact]
    public async Task Read_rejects_a_transaction_that_does_not_belong_to_the_open_connection()
    {
        var service = new AccountClassVocabularyService(new FakeStore([]));
        using var connection = new FakeConnection();
        using var otherConnection = new FakeConnection();
        using var transaction = otherConnection.BeginTransaction();

        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            service.GetApprovedCatalogAsync(connection, transaction, CancellationToken.None));
    }

    private static AccountClassVocabularyRow ApprovedRow() => new(
        "ASSET",
        2,
        "دارایی",
        "Asset",
        "Resources controlled by the entity.",
        "BALANCE_SHEET_ASSETS",
        """{"accountNature":"Asset","normalBalance":"DEBIT"}""",
        "OWNER-DECISION-17",
        3,
        "ARCH-DECISION-04",
        1,
        "source-taxonomy",
        2,
        "docs/accounting/account-class.md#asset");

    private sealed class FakeStore(IReadOnlyList<AccountClassVocabularyRow> rows)
        : IAccountClassVocabularyQueryStore
    {
        public int ReadCount { get; private set; }

        public Task<IReadOnlyList<AccountClassVocabularyRow>> LoadApprovedAsync(
            DbConnection connection,
            DbTransaction transaction,
            CancellationToken cancellationToken)
        {
            ReadCount++;
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(rows);
        }
    }

    private sealed class FakeConnection : DbConnection
    {
        private ConnectionState _state = ConnectionState.Open;

        [AllowNull]
        public override string ConnectionString { get; set; } = string.Empty;
        public override string Database => "accounting-test";
        public override string DataSource => "in-memory";
        public override string ServerVersion => "1";
        public override ConnectionState State => _state;
        public override void ChangeDatabase(string databaseName) =>
            throw new NotSupportedException();
        public override void Close() => _state = ConnectionState.Closed;
        public override void Open() => _state = ConnectionState.Open;
        protected override DbTransaction BeginDbTransaction(IsolationLevel isolationLevel) =>
            new FakeTransaction(this, isolationLevel);
        protected override DbCommand CreateDbCommand() =>
            throw new NotSupportedException();
    }

    private sealed class FakeTransaction(DbConnection connection, IsolationLevel isolationLevel)
        : DbTransaction
    {
        protected override DbConnection DbConnection => connection;
        public override IsolationLevel IsolationLevel => isolationLevel;
        public override void Commit() { }
        public override void Rollback() { }
    }
}
