using System;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;
using MDGsm.Organization.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

[Trait("TestType", "UnitSubset")]
public sealed class InitialFiscalPeriodBootstrapServiceTests
{
    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-001")]
    public async Task Create_uses_the_committed_Organization_receipt_and_persists_the_selected_Jalali_year()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(request =>
            InitialFiscalPeriodResult.Success(
                InitialFiscalPeriodOutcome.Created,
                CreateAccountingReceipt(request)));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.Created, result.Outcome);
        Assert.True(result.CanAdvanceWizard);
        Assert.NotNull(result.Receipt);
        Assert.Equal(organization.InstallationId, result.Receipt.InstallationId);
        Assert.Equal(organization.SetupOperationId, result.Receipt.SetupOperationId);
        Assert.Equal(organization.OrganizationId, result.Receipt.OrganizationId);
        Assert.Equal(store.LastRequest!.Period.PeriodId, result.Receipt.PeriodId);
        Assert.Equal(new DateOnly(2024, 3, 20), store.LastRequest.Period.StartsOn);
        Assert.Equal(new DateOnly(2025, 3, 20), store.LastRequest.Period.EndsOn);
        Assert.Equal(FiscalPeriodStatus.Open, store.LastRequest.Period.Status);
        Assert.Equal(1403, store.LastRequest.JalaliYear);
        Assert.Equal(organization.OrganizationId, store.LastRequest.Period.OrganizationId);
        Assert.Equal(ExpectedFingerprint(organization.OrganizationId, 1403, "2024-03-20", "2025-03-20"),
            store.LastRequest.PayloadFingerprint);
        Assert.Equal(1, store.CreateCalls);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-002")]
    public async Task Non_leap_Jalali_year_uses_the_last_valid_Esfand_day()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(request =>
            InitialFiscalPeriodResult.Success(
                InitialFiscalPeriodOutcome.Created,
                CreateAccountingReceipt(request)));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1404, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.Created, result.Outcome);
        Assert.Equal(new DateOnly(2025, 3, 21), store.LastRequest!.Period.StartsOn);
        Assert.Equal(new DateOnly(2026, 3, 20), store.LastRequest.Period.EndsOn);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-003")]
    public async Task Exact_replay_returns_the_original_period_id_even_when_the_new_attempt_generated_another_id()
    {
        var organization = CreateOrganizationReceipt();
        var originalPeriodId = Guid.CreateVersion7();
        var store = new TestStore(request =>
        {
            var original = InitialFiscalPeriodCreatedReceipt.Create(
                request.InstallationId,
                request.SetupOperationId,
                request.OrganizationId,
                originalPeriodId,
                request.PayloadFingerprintVersion,
                request.PayloadFingerprint,
                DateTimeOffset.UtcNow);
            return InitialFiscalPeriodResult.Success(InitialFiscalPeriodOutcome.Replayed, original);
        });
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.Replayed, result.Outcome);
        Assert.True(result.CanAdvanceWizard);
        Assert.NotNull(result.Receipt);
        Assert.Equal(originalPeriodId, result.Receipt.PeriodId);
        Assert.NotEqual(store.LastRequest!.Period.PeriodId, result.Receipt.PeriodId);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-004")]
    public async Task Changed_Jalali_year_for_the_same_setup_operation_is_an_idempotency_conflict()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(request =>
        {
            var changedFingerprint = new string('b', 64);
            var existing = InitialFiscalPeriodCreatedReceipt.Create(
                request.InstallationId,
                request.SetupOperationId,
                request.OrganizationId,
                Guid.CreateVersion7(),
                InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion,
                changedFingerprint,
                DateTimeOffset.UtcNow);
            return InitialFiscalPeriodResult.Existing(InitialFiscalPeriodOutcome.IdempotencyConflict, existing);
        });
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.IdempotencyConflict, result.Outcome);
        Assert.False(result.CanAdvanceWizard);
        Assert.NotNull(result.ExistingReceipt);
        Assert.Null(result.Receipt);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-005")]
    public async Task Different_setup_operation_after_initialization_is_not_allowed_to_create_another_period()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(request =>
        {
            var existing = InitialFiscalPeriodCreatedReceipt.Create(
                request.InstallationId,
                Guid.CreateVersion7(),
                request.OrganizationId,
                Guid.CreateVersion7(),
                InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion,
                new string('c', 64),
                DateTimeOffset.UtcNow);
            return InitialFiscalPeriodResult.Existing(InitialFiscalPeriodOutcome.AlreadyInitialized, existing);
        });
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.AlreadyInitialized, result.Outcome);
        Assert.False(result.CanAdvanceWizard);
        Assert.NotNull(result.ExistingReceipt);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-006")]
    public async Task OrganizationId_participates_in_the_canonical_fingerprint()
    {
        var firstOrganization = CreateOrganizationReceipt();
        var secondOrganization = CreateOrganizationReceipt(
            installationId: firstOrganization.InstallationId,
            setupOperationId: firstOrganization.SetupOperationId,
            organizationId: Guid.CreateVersion7());
        var store = new TestStore(request =>
            InitialFiscalPeriodResult.Success(
                InitialFiscalPeriodOutcome.Created,
                CreateAccountingReceipt(request)));
        var service = new InitialFiscalPeriodBootstrapService(store);

        await service.CreateAsync(firstOrganization, 1403, CancellationToken.None);
        var firstFingerprint = store.LastRequest!.PayloadFingerprint;
        await service.CreateAsync(secondOrganization, 1403, CancellationToken.None);
        var secondFingerprint = store.LastRequest!.PayloadFingerprint;

        Assert.NotEqual(firstFingerprint, secondFingerprint);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-007")]
    public async Task Invalid_OrganizationCreated_step_is_rejected_before_any_persistence_call()
    {
        var invalidReceipt = CreateOrganizationReceipt(stepCode: "NotOrganizationCreated");
        var store = new TestStore(_ =>
            throw new InvalidOperationException("Persistence must not be called for an invalid Organization receipt."));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(invalidReceipt, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.RecoveryRequired, result.Outcome);
        Assert.Equal(0, store.CreateCalls);
        Assert.False(result.CanAdvanceWizard);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-008")]
    public async Task Unsupported_Organization_command_version_is_rejected_before_any_persistence_call()
    {
        var invalidReceipt = CreateOrganizationReceipt(contractVersion: FirstRunOrganizationReceipt.CurrentContractVersion + 1);
        var store = new TestStore(_ =>
            throw new InvalidOperationException("Persistence must not be called for an unsupported Organization receipt version."));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(invalidReceipt, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.RecoveryRequired, result.Outcome);
        Assert.Equal(0, store.CreateCalls);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-009")]
    public async Task Out_of_range_Jalali_year_is_invalid_input_and_does_not_write()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(_ =>
            throw new InvalidOperationException("Persistence must not be called for an invalid Jalali year."));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, int.MaxValue, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.InvalidInput, result.Outcome);
        Assert.Equal("jalali_year_out_of_range", result.ReasonCode);
        Assert.Equal(0, store.CreateCalls);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-010")]
    public async Task Ambiguous_commit_result_stays_RecoveryRequired_and_cannot_advance_the_Wizard()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(_ =>
            InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_commit_outcome_unknown"));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var result = await service.CreateAsync(organization, 1403, CancellationToken.None);

        Assert.Equal(InitialFiscalPeriodOutcome.RecoveryRequired, result.Outcome);
        Assert.False(result.CanAdvanceWizard);
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-012")]
    public void FiscalPeriod_without_an_OrganizationId_cannot_be_used_for_posting()
    {
        var period = new FiscalPeriod(
            Guid.CreateVersion7(),
            Guid.Empty,
            new DateOnly(2024, 3, 20),
            new DateOnly(2025, 3, 20),
            FiscalPeriodStatus.Open);

        Assert.False(period.AllowsPosting(new DateOnly(2024, 6, 1)));
    }

    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-011")]
    public async Task Receipt_reader_returns_only_the_authoritative_same_installation_receipt()
    {
        var organization = CreateOrganizationReceipt();
        var store = new TestStore(
            _ => throw new InvalidOperationException("The read path must not write."),
            InitialFiscalPeriodCreatedReceipt.Create(
                organization.InstallationId,
                organization.SetupOperationId,
                organization.OrganizationId,
                Guid.CreateVersion7(),
                InitialFiscalPeriodReceiptContract.CurrentFingerprintVersion,
                new string('d', 64),
                DateTimeOffset.UtcNow));
        var service = new InitialFiscalPeriodBootstrapService(store);

        var receipt = await service.ReadCommittedReceiptAsync(organization.InstallationId, CancellationToken.None);

        Assert.NotNull(receipt);
        Assert.Equal(organization.InstallationId, receipt.InstallationId);
        Assert.Equal(0, store.CreateCalls);
    }

    private static FirstRunOrganizationReceipt CreateOrganizationReceipt(
        Guid? installationId = null,
        Guid? setupOperationId = null,
        Guid? organizationId = null,
        string stepCode = FirstRunOrganizationReceipt.CurrentStepCode,
        int contractVersion = FirstRunOrganizationReceipt.CurrentContractVersion) =>
        FirstRunOrganizationReceipt.Create(
            Guid.CreateVersion7(),
            installationId ?? Guid.CreateVersion7(),
            setupOperationId ?? Guid.CreateVersion7(),
            organizationId ?? Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            new string('a', 64),
            DateTimeOffset.UtcNow,
            stepCode,
            contractVersion);

    private static InitialFiscalPeriodCreatedReceipt CreateAccountingReceipt(
        InitialFiscalPeriodPersistenceRequest request) =>
        InitialFiscalPeriodCreatedReceipt.Create(
            request.InstallationId,
            request.SetupOperationId,
            request.OrganizationId,
            request.Period.PeriodId,
            request.PayloadFingerprintVersion,
            request.PayloadFingerprint,
            DateTimeOffset.UtcNow);

    private static string ExpectedFingerprint(
        Guid organizationId,
        int jalaliYear,
        string startsOn,
        string endsOn)
    {
        var canonical = string.Join(
            "|",
            "MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD",
            "v1",
            "PERSIAN",
            organizationId.ToString("D").ToLowerInvariant(),
            jalaliYear.ToString("D4", System.Globalization.CultureInfo.InvariantCulture),
            startsOn,
            endsOn);
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }

    private sealed class TestStore : IInitialFiscalPeriodPersistenceStore
    {
        private readonly Func<InitialFiscalPeriodPersistenceRequest, InitialFiscalPeriodResult> _create;
        private readonly InitialFiscalPeriodCreatedReceipt? _read;

        public TestStore(
            Func<InitialFiscalPeriodPersistenceRequest, InitialFiscalPeriodResult> create,
            InitialFiscalPeriodCreatedReceipt? read = null)
        {
            _create = create ?? throw new ArgumentNullException(nameof(create));
            _read = read;
        }

        public int CreateCalls { get; private set; }
        public InitialFiscalPeriodPersistenceRequest? LastRequest { get; private set; }

        public ValueTask<InitialFiscalPeriodResult> CreateAtomicallyAsync(
            InitialFiscalPeriodPersistenceRequest request,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            CreateCalls++;
            LastRequest = request;
            return ValueTask.FromResult(_create(request));
        }

        public ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadCommittedReceiptAsync(
            Guid installationId,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult(_read);
        }
    }
}
