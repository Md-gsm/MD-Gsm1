using System;
using System.Data;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Setup.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class BootstrapOnlyTransactionAuthorizationEvaluatorTests
{
    private static readonly Guid InstallationId = Guid.CreateVersion7();
    private static readonly Guid SetupOperationId = Guid.CreateVersion7();
    private static readonly Guid AccountId = Guid.CreateVersion7();
    private static readonly Guid ServiceInstanceId = Guid.CreateVersion7();
    private const string Fingerprint = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    [Fact]
    public async Task Evaluator_resolves_185_on_the_exact_caller_transaction_and_issues_one_use_capability()
    {
        var binding = new FakeBindingContract(BoundDecision());
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(binding);
        var proof = CreateProof();
        using var connection = new FakeDbConnection();
        using var transaction = connection.BeginTransaction();

        var capability = await evaluator.EvaluateAsync(Request(), proof, connection, transaction, CancellationToken.None);

        Assert.NotNull(capability);
        Assert.Equal(1, binding.Calls);
        Assert.Same(connection, binding.LastConnection);
        Assert.Same(transaction, binding.LastTransaction);
        Assert.Equal(InstallationId, binding.LastInstallationId);
        Assert.Equal(SetupOperationId, binding.LastSetupOperationId);
        Assert.False(proof.TryConsume());

        Assert.True(capability.TryConsumeFor(
            connection, transaction, InstallationId, SetupOperationId, AccountId,
            BootstrapOnlyAuthorizationContract.OrganizationCreatedStepCode,
            BootstrapOnlyAuthorizationContract.OrganizationContractVersion,
            BootstrapOnlyAuthorizationContract.OrganizationPermissionKey,
            BootstrapOnlyAuthorizationContract.AuthorizationMode,
            Fingerprint));
        Assert.False(capability.TryConsumeFor(
            connection, transaction, InstallationId, SetupOperationId, AccountId,
            BootstrapOnlyAuthorizationContract.OrganizationCreatedStepCode,
            BootstrapOnlyAuthorizationContract.OrganizationContractVersion,
            BootstrapOnlyAuthorizationContract.OrganizationPermissionKey,
            BootstrapOnlyAuthorizationContract.AuthorizationMode,
            Fingerprint));
    }

    [Fact]
    public async Task Caller_cannot_choose_owner_and_mismatched_database_binding_never_issues_capability()
    {
        var otherAccount = Guid.CreateVersion7();
        var binding = new FakeBindingContract(new BootstrapOwnerBindingDecision(
            BootstrapOwnerBindingStatus.BoundOwner, InstallationId, SetupOperationId,
            otherAccount, BootstrapOwnerBindingContractVersion.Current, "test_mismatch"));
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(binding);
        var proof = CreateProof();
        using var connection = new FakeDbConnection();
        using var transaction = connection.BeginTransaction();

        var capability = await evaluator.EvaluateAsync(Request(), proof, connection, transaction, CancellationToken.None);

        Assert.Null(capability);
        Assert.Equal(1, binding.Calls);
        Assert.False(proof.TryConsume());
    }

    [Fact]
    public async Task Wrong_key_is_rejected_before_owner_binding_is_resolved()
    {
        var binding = new FakeBindingContract(BoundDecision());
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(binding);
        var proof = CreateProof();
        using var connection = new FakeDbConnection();
        using var transaction = connection.BeginTransaction();

        var capability = await evaluator.EvaluateAsync(
            Request() with { PermissionKey = "ordinary.role.grant" },
            proof, connection, transaction, CancellationToken.None);

        Assert.Null(capability);
        Assert.Equal(0, binding.Calls);
        Assert.True(proof.TryConsume());
    }

    [Fact]
    public async Task Capability_rejects_another_connection_transaction_and_changed_fingerprint_without_consuming()
    {
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(new FakeBindingContract(BoundDecision()));
        using var connection = new FakeDbConnection();
        using var transaction = connection.BeginTransaction();
        using var otherConnection = new FakeDbConnection();
        using var otherTransaction = otherConnection.BeginTransaction();
        var capability = await evaluator.EvaluateAsync(Request(), CreateProof(), connection, transaction, CancellationToken.None);

        Assert.NotNull(capability);
        Assert.False(capability.TryConsumeFor(
            otherConnection, otherTransaction, InstallationId, SetupOperationId, AccountId,
            Request().StepCode, Request().ContractVersion, Request().PermissionKey,
            Request().AuthorizationMode, Fingerprint));
        Assert.False(capability.TryConsumeFor(
            connection, transaction, InstallationId, SetupOperationId, AccountId,
            Request().StepCode, Request().ContractVersion, Request().PermissionKey,
            Request().AuthorizationMode, new string('f', 64)));
        Assert.True(capability.TryConsumeFor(
            connection, transaction, InstallationId, SetupOperationId, AccountId,
            Request().StepCode, Request().ContractVersion, Request().PermissionKey,
            Request().AuthorizationMode, Fingerprint));
    }

    [Fact]
    public void Capability_has_no_public_constructor()
    {
        Assert.Empty(typeof(BootstrapOnlyTransactionAuthorization).GetConstructors());
    }

    private static BootstrapOnlyTransactionAuthorizationRequest Request() => new(
        InstallationId, SetupOperationId,
        BootstrapOnlyAuthorizationContract.OrganizationCreatedStepCode,
        BootstrapOnlyAuthorizationContract.OrganizationContractVersion,
        BootstrapOnlyAuthorizationContract.OrganizationPermissionKey,
        BootstrapOnlyAuthorizationContract.AuthorizationMode,
        Fingerprint);

    private static InitialSetupLocalContinuationProof CreateProof() => new(
        InstallationId, SetupOperationId, AccountId, SetupOperationId,
        ServiceInstanceId, InitialSetupLocalContinuationContractVersion.Current);

    private static BootstrapOwnerBindingDecision BoundDecision() => new(
        BootstrapOwnerBindingStatus.BoundOwner, InstallationId, SetupOperationId,
        AccountId, BootstrapOwnerBindingContractVersion.Current, "test_bound");

    private sealed class FakeBindingContract(BootstrapOwnerBindingDecision decision)
        : IIdentityAccessBootstrapOwnerBindingContract
    {
        public int Calls { get; private set; }
        public DbConnection? LastConnection { get; private set; }
        public DbTransaction? LastTransaction { get; private set; }
        public Guid LastInstallationId { get; private set; }
        public Guid LastSetupOperationId { get; private set; }

        public Task<BootstrapOwnerBindingDecision> ResolveInitialOwnerBindingInTransactionAsync(
            Guid installationId, Guid setupOperationId, DbConnection connection,
            DbTransaction transaction, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            LastConnection = connection;
            LastTransaction = transaction;
            LastInstallationId = installationId;
            LastSetupOperationId = setupOperationId;
            return Task.FromResult(decision);
        }
    }

    private sealed class FakeDbConnection : DbConnection
    {
        private string _connectionString = string.Empty;
        private ConnectionState _state = ConnectionState.Open;
        [System.Diagnostics.CodeAnalysis.AllowNull]
        public override string ConnectionString
        {
            get => _connectionString;
            set => _connectionString = value ?? string.Empty;
        }
        public override string Database => "bootstrap-test";
        public override string DataSource => "bootstrap-test";
        public override string ServerVersion => "1.0";
        public override ConnectionState State => _state;
        public override void ChangeDatabase(string databaseName) { }
        public override void Close() => _state = ConnectionState.Closed;
        public override void Open() => _state = ConnectionState.Open;
        protected override DbTransaction BeginDbTransaction(IsolationLevel isolationLevel) => new FakeDbTransaction(this, isolationLevel);
        protected override DbCommand CreateDbCommand() => throw new NotSupportedException();
    }

    private sealed class FakeDbTransaction(DbConnection connection, IsolationLevel isolationLevel) : DbTransaction
    {
        private bool _completed;
        public override IsolationLevel IsolationLevel { get; } = isolationLevel;
        protected override DbConnection? DbConnection => _completed ? null : connection;
        public override void Commit() => _completed = true;
        public override void Rollback() => _completed = true;
        protected override void Dispose(bool disposing)
        {
            _completed = true;
            base.Dispose(disposing);
        }
    }
}
