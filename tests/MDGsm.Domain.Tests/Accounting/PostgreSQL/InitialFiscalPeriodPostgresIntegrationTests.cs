using System;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Infrastructure;
using MDGsm.Organization.Contracts;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting.PostgreSQL;

[Trait("TestType", "Integration")]
[Trait("Category", "Integration")]
public sealed class InitialFiscalPeriodPostgresIntegrationTests
{
    [Fact]
    [Trait("TestId", "MDG-ACC-FIRST-RUN-PG18-001")]
    public async Task Initial_period_is_atomic_idempotent_installation_bound_and_recoverable()
    {
        var connectionString = Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "ConnectionStrings__MDGsmDatabase must point to the run-scoped disposable PostgreSQL 18 database.");

        await using var dataSource = NpgsqlDataSource.Create(connectionString!);
        await AssertMarkedDisposableDatabaseAsync(dataSource);

        var store = new PostgresInitialFiscalPeriodPersistenceStore(dataSource);
        var service = new InitialFiscalPeriodBootstrapService(store);

        // First creation: only the verified Organization receipt supplies OrganizationId.
        var organization = CreateOrganizationReceipt();
        var created = await service.CreateAsync(organization, 1403, default);
        Assert.Equal(InitialFiscalPeriodOutcome.Created, created.Outcome);
        Assert.True(created.CanAdvanceWizard);
        var createdReceipt = Assert.IsType<InitialFiscalPeriodCreatedReceipt>(created.Receipt);
        var originalPeriodId = createdReceipt.PeriodId;

        var storedPeriod = await ReadPeriodAsync(dataSource, originalPeriodId);
        Assert.Equal(organization.OrganizationId, storedPeriod.OrganizationId);
        Assert.Equal(new DateOnly(2024, 3, 20), storedPeriod.StartsOn);
        Assert.Equal(new DateOnly(2025, 3, 20), storedPeriod.EndsOn);
        Assert.Equal("Open", storedPeriod.Status);
        Assert.Equal(1L, storedPeriod.Version);
        Assert.Equal(1, await CountReceiptsAsync(dataSource, organization.InstallationId));

        // The independent Accounting receipt must persist the same immutable identities,
        // PeriodId and canonical fingerprint returned to Platform.
        var expectedFingerprint = InitialFiscalPeriodBootstrapService.CreatePayloadFingerprint(
            organization.OrganizationId, 1403);
        var storedReceipt = await ReadStoredReceiptAsync(dataSource, organization.InstallationId);
        Assert.Equal(createdReceipt.ReceiptId, storedReceipt.SetupOperationId);
        Assert.Equal(organization.InstallationId, storedReceipt.InstallationId);
        Assert.Equal(organization.OrganizationId, storedReceipt.OrganizationId);
        Assert.Equal(originalPeriodId, storedReceipt.PeriodId);
        Assert.Equal((short)1, storedReceipt.FingerprintVersion);
        Assert.Equal(expectedFingerprint, storedReceipt.PayloadFingerprint);
        Assert.Equal(createdReceipt.PayloadFingerprint, storedReceipt.PayloadFingerprint);
        Assert.Equal(createdReceipt.CreatedAtUtc, storedReceipt.CreatedAtUtc);

        // Exact replay after a new Application invocation must preserve the original PeriodId.
        var replay = await service.CreateAsync(organization, 1403, default);
        Assert.Equal(InitialFiscalPeriodOutcome.Replayed, replay.Outcome);
        Assert.True(replay.CanAdvanceWizard);
        Assert.Equal(originalPeriodId, replay.Receipt!.PeriodId);
        Assert.Equal(1, await CountReceiptsAsync(dataSource, organization.InstallationId));

        // Same installation + operation with a changed year is a fingerprint conflict.
        var changed = await service.CreateAsync(organization, 1404, default);
        Assert.Equal(InitialFiscalPeriodOutcome.IdempotencyConflict, changed.Outcome);
        Assert.False(changed.CanAdvanceWizard);
        Assert.Equal(originalPeriodId, changed.ExistingReceipt!.PeriodId);
        Assert.Equal(1, await CountReceiptsAsync(dataSource, organization.InstallationId));

        // A different operation cannot initialize the same installation again.
        var secondOperationForSameInstallation = CreateOrganizationReceipt(
            installationId: organization.InstallationId,
            organizationId: organization.OrganizationId);
        var alreadyInitialized = await service.CreateAsync(secondOperationForSameInstallation, 1404, default);
        Assert.Equal(InitialFiscalPeriodOutcome.AlreadyInitialized, alreadyInitialized.Outcome);
        Assert.False(alreadyInitialized.CanAdvanceWizard);
        Assert.Equal(originalPeriodId, alreadyInitialized.ExistingReceipt!.PeriodId);
        Assert.Equal(1, await CountReceiptsAsync(dataSource, organization.InstallationId));
        Assert.Equal(1, await CountPeriodsForOrganizationAsync(dataSource, organization.OrganizationId));

        // PostgreSQL exclusion is authoritative across inclusive ranges. A different
        // installation cannot create an overlapping period even for another Organization.
        var overlappingOrganization = CreateOrganizationReceipt();
        var overlap = await service.CreateAsync(overlappingOrganization, 1403, default);
        Assert.Equal(InitialFiscalPeriodOutcome.RecoveryRequired, overlap.Outcome);
        Assert.False(overlap.CanAdvanceWizard);
        Assert.Null(overlap.Receipt);
        Assert.Null(overlap.ExistingReceipt);
        Assert.Equal(0, await CountPeriodsForOrganizationAsync(dataSource, overlappingOrganization.OrganizationId));
        Assert.Equal(0, await CountReceiptsAsync(dataSource, overlappingOrganization.InstallationId));

        // A SetupOperationId collision across installations must not leave the period
        // inserted earlier in the losing transaction. The new installation has no receipt,
        // so the result remains RecoveryRequired rather than a false replay.
        var collisionOrganization = CreateOrganizationReceipt(
            setupOperationId: organization.SetupOperationId);
        var collisionResult = await service.CreateAsync(collisionOrganization, 1404, default);
        Assert.Equal(InitialFiscalPeriodOutcome.RecoveryRequired, collisionResult.Outcome);
        Assert.False(collisionResult.CanAdvanceWizard);
        Assert.Equal(0, await CountPeriodsForOrganizationAsync(dataSource, collisionOrganization.OrganizationId));
        Assert.Equal(0, await CountReceiptsAsync(dataSource, collisionOrganization.InstallationId));

        // Concurrent exact requests serialize on the same installation advisory lock.
        // One insert wins; the waiter reads the winner's authoritative receipt.
        var concurrentOrganization = CreateOrganizationReceipt();
        var concurrentResults = await Task.WhenAll(
            service.CreateAsync(concurrentOrganization, 1405, default).AsTask(),
            service.CreateAsync(concurrentOrganization, 1405, default).AsTask());
        Assert.Equal(1, concurrentResults.Count(x => x.Outcome == InitialFiscalPeriodOutcome.Created));
        Assert.Equal(1, concurrentResults.Count(x => x.Outcome == InitialFiscalPeriodOutcome.Replayed));
        Assert.All(concurrentResults, x => Assert.True(x.CanAdvanceWizard));
        Assert.Single(concurrentResults.Select(x => x.Receipt!.PeriodId).Distinct());
        Assert.Equal(1, await CountReceiptsAsync(dataSource, concurrentOrganization.InstallationId));
        Assert.Equal(1, await CountPeriodsForOrganizationAsync(dataSource, concurrentOrganization.OrganizationId));

        // Receipt reconciliation after an independent store/service instance is the same
        // authoritative read used after restart or an unknown COMMIT.
        var restartedStore = new PostgresInitialFiscalPeriodPersistenceStore(dataSource);
        var restartedService = new InitialFiscalPeriodBootstrapService(restartedStore);
        var recoveredReceipt = await restartedService.ReadCommittedReceiptAsync(
            concurrentOrganization.InstallationId,
            default);
        var authoritativeReceipt = Assert.IsType<InitialFiscalPeriodCreatedReceipt>(recoveredReceipt);
        Assert.Equal(concurrentOrganization.SetupOperationId, authoritativeReceipt.SetupOperationId);
        Assert.Equal(concurrentResults[0].Receipt!.PeriodId, authoritativeReceipt.PeriodId);
        var originalReceipt = Assert.IsType<InitialFiscalPeriodCreatedReceipt>(
            await restartedService.ReadCommittedReceiptAsync(organization.InstallationId, default));
        Assert.Equal(organization.OrganizationId, originalReceipt.OrganizationId);

        // Distinct organizations and installations may initialize other non-overlapping
        // Jalali years within this same disposable database; no cross-organization write
        // or external FK is involved.
        var separateOrganization = CreateOrganizationReceipt();
        var separate = await service.CreateAsync(separateOrganization, 1404, default);
        Assert.Equal(InitialFiscalPeriodOutcome.Created, separate.Outcome);
        Assert.Equal(separateOrganization.OrganizationId, separate.Receipt!.OrganizationId);
        Assert.Equal(new DateOnly(2025, 3, 21), (await ReadPeriodAsync(dataSource, separate.Receipt.PeriodId)).StartsOn);
        Assert.Equal(new DateOnly(2026, 3, 20), (await ReadPeriodAsync(dataSource, separate.Receipt.PeriodId)).EndsOn);
    }

    private static FirstRunOrganizationReceipt CreateOrganizationReceipt(
        Guid? installationId = null,
        Guid? setupOperationId = null,
        Guid? organizationId = null) =>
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
            DateTimeOffset.UtcNow);

    private static async Task AssertMarkedDisposableDatabaseAsync(NpgsqlDataSource dataSource)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand("""
            SELECT current_database(),
                   COALESCE(shobj_description(database_row.oid, 'pg_database'), '')
              FROM pg_database AS database_row
             WHERE database_row.datname = current_database();
            """, connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        var databaseName = reader.GetString(0);
        var marker = reader.GetString(1);
        Assert.Matches(new Regex("^mdgsm_ci_disposable_[0-9]+_[0-9]+$", RegexOptions.CultureInvariant), databaseName);
        Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB", marker, StringComparison.Ordinal);
    }

    private static async Task<StoredPeriod>
        ReadPeriodAsync(NpgsqlDataSource dataSource, Guid periodId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand("""
            SELECT organization_id, starts_on, ends_on, status, version
              FROM accounting.fiscal_periods
             WHERE period_id = @period_id;
            """, connection);
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = periodId;
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        return new StoredPeriod(
            reader.GetGuid(0),
            DateOnly.FromDateTime(reader.GetDateTime(1)),
            DateOnly.FromDateTime(reader.GetDateTime(2)),
            reader.GetString(3),
            reader.GetInt64(4));
    }

    private static async Task<StoredReceipt> ReadStoredReceiptAsync(
        NpgsqlDataSource dataSource,
        Guid installationId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand("""
            SELECT setup_operation_id,
                   installation_id,
                   organization_id,
                   period_id,
                   payload_fingerprint_version,
                   encode(payload_fingerprint, 'hex'),
                   created_at_utc
              FROM accounting.initial_fiscal_period_receipts
             WHERE installation_id = @installation_id;
            """, connection);
        command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        var createdAtUtc = reader.GetDateTime(6);
        Assert.Equal(DateTimeKind.Utc, createdAtUtc.Kind);
        return new StoredReceipt(
            reader.GetGuid(0),
            reader.GetGuid(1),
            reader.GetGuid(2),
            reader.GetGuid(3),
            reader.GetInt16(4),
            reader.GetString(5),
            new DateTimeOffset(createdAtUtc));
    }

    private static async Task<int> CountReceiptsAsync(NpgsqlDataSource dataSource, Guid installationId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand("""
            SELECT count(*)::integer
              FROM accounting.initial_fiscal_period_receipts
             WHERE installation_id = @installation_id;
            """, connection);
        command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;
        return (int)(await command.ExecuteScalarAsync() ?? 0);
    }

    private static async Task<int> CountPeriodsForOrganizationAsync(NpgsqlDataSource dataSource, Guid organizationId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand("""
            SELECT count(*)::integer
              FROM accounting.fiscal_periods
             WHERE organization_id = @organization_id;
            """, connection);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        return (int)(await command.ExecuteScalarAsync() ?? 0);
    }

    private sealed record StoredReceipt(
        Guid SetupOperationId,
        Guid InstallationId,
        Guid OrganizationId,
        Guid PeriodId,
        short FingerprintVersion,
        string PayloadFingerprint,
        DateTimeOffset CreatedAtUtc);

    private sealed record StoredPeriod(
        Guid OrganizationId,
        DateOnly StartsOn,
        DateOnly EndsOn,
        string Status,
        long Version);
}
