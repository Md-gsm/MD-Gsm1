using System.Data;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class ChartOfAccountsPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task PostgreSql18_reads_the_complete_versioned_chart_and_preserves_filters_and_ancestors()
    {
        var connectionString = Environment.GetEnvironmentVariable("MDGSM_ACCOUNTING_TEST_CONNECTION_STRING");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "The isolated PostgreSQL 18 integration connection string is required.");

        await using var dataSource = NpgsqlDataSource.Create(connectionString!);
        await using var connection = await dataSource.OpenConnectionAsync();
        await AssertDisposablePostgreSql18Async(connection);

        await using (var roleCommand = new NpgsqlCommand("SET ROLE mdgsm_runtime;", connection))
            await roleCommand.ExecuteNonQueryAsync();

        await using var transaction = await connection.BeginTransactionAsync(
            IsolationLevel.RepeatableRead);

        var service = new ChartOfAccountsQueryService(new PostgresChartOfAccountsQueryStore());
        var catalog = await service.GetCatalogAsync(
            connection, transaction, new ChartOfAccountsQueryRequest(), CancellationToken.None);

        Assert.Equal("ChartOfAccounts/2.1", catalog.ContractVersion);
        Assert.NotEqual(default, catalog.EffectiveDate);
        Assert.True(catalog.HierarchyVersion > 0);
        Assert.Equal(81, catalog.TotalAccountCount);
        Assert.Equal(81, catalog.MatchedAccountCount);
        Assert.Equal(81, catalog.VisibleAccountCount);
        Assert.Equal(6, catalog.Groups.Count);
        Assert.Equal(
            new[] { "دارایی‌ها", "بدهی‌ها", "حقوق مالکانه", "درآمد و کاهنده درآمد", "بهای تمام‌شده", "هزینه‌ها" },
            catalog.Groups.OrderBy(group => group.Ordinal).Select(group => group.TitleFa).ToArray());

        var all = Flatten(catalog.Groups.SelectMany(group => group.Accounts)).ToArray();
        Assert.Equal(81, all.Length);
        Assert.DoesNotContain(all, account => account.AccountCode == "110809");
        Assert.Equal(81, all.Select(account => account.AccountCode).Distinct(StringComparer.Ordinal).Count());
        Assert.All(all, account =>
        {
            Assert.Equal("ACTIVE", account.LifecycleStatus);
            Assert.Equal("BLOCKED", account.PostingEligibility);
            Assert.NotEqual(true, account.Postable);
            Assert.NotEqual(true, account.DirectPostingAllowed);
            Assert.Equal(account.AccountCode, account.EffectiveAccess.AccountCode);
            Assert.Equal(account.DefinitionVersion, account.EffectiveAccess.DefinitionVersion);
            Assert.Equal(catalog.EffectiveDate, account.EffectiveAccess.EvaluatedOn);
            AssertManualAccessProjection(account, catalog.EffectiveDate);
            AssertOpeningAccessProjection(account);
            AssertAutomaticAccessProjection(account);
            Assert.Equal(12, account.Features.Count);
            Assert.Equal(12, account.Features.Select(feature => feature.FeatureName)
                .Distinct(StringComparer.Ordinal).Count());
            Assert.Equal(28, account.CanonicalFields.Count);
            Assert.Equal(30, account.CanonicalFields.Select(field => field.FieldName)
                .Distinct(StringComparer.Ordinal).Count());
            Assert.All(account.CanonicalFields, field =>
            {
                Assert.False(string.IsNullOrWhiteSpace(field.FieldName));
                Assert.Contains(field.FieldStatus, new[] { "VERIFIED", "NOT_APPLICABLE", "UNRESOLVED", "BLOCKED" });
                Assert.False(string.IsNullOrWhiteSpace(field.SourceKind));
                Assert.False(string.IsNullOrWhiteSpace(field.SourceEvidenceStatus));
                Assert.False(string.IsNullOrWhiteSpace(field.SourceRef));
                Assert.True(field.SourceVersion > 0);
                Assert.False(string.IsNullOrWhiteSpace(field.SourceLocator));
                Assert.NotEqual(System.Text.Json.JsonValueKind.Undefined, field.CanonicalValue.ValueKind);
                Assert.Equal(field.DecisionRef is null, field.DecisionVersion is null);
                Assert.True(field.DecisionVersion is null or > 0);
                if (field.FieldStatus is "UNRESOLVED" or "BLOCKED")
                    Assert.False(string.IsNullOrWhiteSpace(field.Rationale));
                if (field.FieldStatus == "VERIFIED")
                {
                    Assert.NotEqual(System.Text.Json.JsonValueKind.Null, field.CanonicalValue.ValueKind);
                    Assert.Contains(field.SourceEvidenceStatus, new[] { "VERIFIED_SOURCE_FACT", "OWNER_DECISION_REFERENCE" });
                    Assert.True(string.IsNullOrWhiteSpace(field.Rationale));
                }
                if (field.FieldStatus == "NOT_APPLICABLE")
                {
                    Assert.Equal(System.Text.Json.JsonValueKind.Null, field.CanonicalValue.ValueKind);
                    Assert.True(field.CandidateValue is null || field.CandidateValue.Value.ValueKind == System.Text.Json.JsonValueKind.Null);
                    Assert.False(string.IsNullOrWhiteSpace(field.Rationale));
                }
            });
            Assert.NotEmpty(account.DefinitionSources);
            Assert.Equal(
                account.DefinitionSources.Count,
                account.DefinitionSources.Select(evidence => (evidence.AttributeName, evidence.SourceRef))
                    .Distinct().Count());
            Assert.All(account.DefinitionSources, evidence =>
            {
                Assert.False(string.IsNullOrWhiteSpace(evidence.AttributeName));
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceKind));
                Assert.False(string.IsNullOrWhiteSpace(evidence.EvidenceStatus));
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceRef));
                Assert.True(evidence.SourceVersion > 0);
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceLocator));
                Assert.NotEqual(System.Text.Json.JsonValueKind.Undefined, evidence.SourceValue.ValueKind);
                Assert.Equal(evidence.DecisionRef is null, evidence.DecisionVersion is null);
                Assert.True(evidence.DecisionVersion is null or > 0);
            });
            Assert.Equal(
                new[] { "account_group_code", "canonical_level", "parent_node_code" },
                account.HierarchyEvidence.OrderBy(evidence => evidence.AttributeName, StringComparer.Ordinal)
                    .Select(evidence => evidence.AttributeName).ToArray());
            Assert.All(account.HierarchyEvidence, evidence =>
            {
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceKind));
                Assert.False(string.IsNullOrWhiteSpace(evidence.EvidenceStatus));
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceRef));
                Assert.True(evidence.SourceVersion > 0);
                Assert.False(string.IsNullOrWhiteSpace(evidence.SourceLocator));
                Assert.NotEqual(System.Text.Json.JsonValueKind.Undefined, evidence.SourceValue.ValueKind);
            });
            Assert.False(string.IsNullOrWhiteSpace(account.TitleFa));
            Assert.False(string.IsNullOrWhiteSpace(account.TitleEn));
            Assert.False(string.IsNullOrWhiteSpace(account.RegistrySourceRef));
            Assert.False(string.IsNullOrWhiteSpace(account.RegistrySourceLocator));
            Assert.False(string.IsNullOrWhiteSpace(account.HierarchySourceRef));
            Assert.False(string.IsNullOrWhiteSpace(account.HierarchyDecisionRef));
            Assert.NotNull(account.Subledger);
            Assert.Equal("BLOCKED", account.Subledger!.PostingEligibility);
            Assert.False(account.Subledger.RuntimeReconciliationEnabled);
            Assert.False(string.IsNullOrWhiteSpace(account.Subledger.GlOwnerModule));
            Assert.Equal("ACCOUNTING", account.Subledger.GlOwnerModule);
        });

        var chequeControl = Assert.Single(all, account => account.AccountCode == "1104");
        Assert.Equal(2, chequeControl.Level);
        Assert.Equal("GROUP", chequeControl.ParentNodeKind);
        Assert.Equal("1", chequeControl.ParentNodeCode);
        Assert.Contains(chequeControl.Children, child => child.AccountCode == "110401");
        Assert.All(chequeControl.Children, child => Assert.Equal("1104", child.ParentAccountCode));

        var filtered = await service.GetCatalogAsync(
            connection, transaction,
            new ChartOfAccountsQueryRequest(Search: "110401"),
            CancellationToken.None);
        Assert.Equal(1, filtered.MatchedAccountCount);
        Assert.Equal(2, filtered.VisibleAccountCount);
        var filteredNodes = Flatten(filtered.Groups.SelectMany(group => group.Accounts)).ToArray();
        Assert.Equal(2, filteredNodes.Length);
        var context = Assert.Single(filteredNodes, account => account.AccountCode == "1104");
        Assert.True(context.IsContextNode);
        var match = Assert.Single(filteredNodes, account => account.AccountCode == "110401");
        Assert.False(match.IsContextNode);
        Assert.Equal("1104", match.ParentAccountCode);

        var assets = await service.GetCatalogAsync(
            connection, transaction,
            new ChartOfAccountsQueryRequest(GroupCode: "1"),
            CancellationToken.None);
        Assert.NotEmpty(assets.Groups.Single(group => group.GroupCode == "1").Accounts);
        Assert.All(
            Flatten(assets.Groups.SelectMany(group => group.Accounts)),
            account => Assert.Equal("1", account.AccountGroupCode));

        var active = await service.GetCatalogAsync(
            connection, transaction,
            new ChartOfAccountsQueryRequest(LifecycleStatus: "ACTIVE"),
            CancellationToken.None);
        Assert.Equal(81, active.MatchedAccountCount);

        var historicalDate = new DateOnly(2026, 6, 30);
        var historical = await service.GetCatalogAsync(
            connection, transaction,
            new ChartOfAccountsQueryRequest(EffectiveDate: historicalDate),
            CancellationToken.None);
        Assert.Equal(historicalDate, historical.EffectiveDate);
        Assert.All(Flatten(historical.Groups.SelectMany(group => group.Accounts)), account =>
        {
            Assert.Equal(historicalDate, account.EffectiveAccess.EvaluatedOn);
            Assert.NotEqual("ALLOW", account.EffectiveAccess.Automatic.Status);
        });

        await transaction.CommitAsync();
    }

    private static void AssertManualAccessProjection(
        ChartOfAccountsAccountDto account,
        DateOnly evaluatedOn)
    {
        var access = account.EffectiveAccess.Manual;
        Assert.True(access.Status is "ALLOW" or "BLOCKED",
            $"Unexpected Manual access status for {account.AccountCode}: {access.Status}.");

        if (access.Status == "BLOCKED")
        {
            Assert.False(string.IsNullOrWhiteSpace(access.BlockerCode));
            return;
        }

        Assert.Equal<int?>(account.DefinitionVersion, access.AccountDefinitionVersion);
        Assert.True(access.AuthorizationVersion is > 0);
        Assert.Equal("ALLOW", access.Disposition);
        Assert.True(access.EffectiveFrom.HasValue);
        Assert.True(access.EffectiveFrom.Value <= evaluatedOn);
        Assert.True(!access.EffectiveTo.HasValue || access.EffectiveTo.Value >= evaluatedOn);
        Assert.False(string.IsNullOrWhiteSpace(access.DecisionRef));
        Assert.True(access.DecisionVersion is > 0);
        Assert.False(string.IsNullOrWhiteSpace(access.SourceRef));
        Assert.Matches("^[A-Fa-f0-9]{64}$", access.SourceSha256 ?? string.Empty);
        Assert.False(string.IsNullOrWhiteSpace(access.SourceLocator));
        Assert.True(string.IsNullOrWhiteSpace(access.BlockerCode));
    }

    private static void AssertOpeningAccessProjection(ChartOfAccountsAccountDto account)
    {
        var access = account.EffectiveAccess.Opening;
        Assert.True(access.Status is "ALLOW" or "BLOCKED",
            $"Unexpected Opening access status for {account.AccountCode}: {access.Status}.");

        if (access.Status == "BLOCKED")
        {
            Assert.False(string.IsNullOrWhiteSpace(access.BlockerCode));
            return;
        }

        Assert.Equal<int?>(account.DefinitionVersion, access.AccountDefinitionVersion);
        Assert.True(access.EligibilityVersion is > 0);
        Assert.Equal("ALLOW", access.Disposition);
        Assert.True(access.NormalSide is "DEBIT" or "CREDIT");
        Assert.False(string.IsNullOrWhiteSpace(access.DecisionRef));
        Assert.True(access.DecisionVersion is > 0);
        Assert.False(string.IsNullOrWhiteSpace(access.SourceRef));
        Assert.Matches("^[A-Fa-f0-9]{64}$", access.SourceSha256 ?? string.Empty);
        Assert.False(string.IsNullOrWhiteSpace(access.SourceLocator));
        Assert.True(string.IsNullOrWhiteSpace(access.BlockerCode));
    }

    private static void AssertAutomaticAccessProjection(ChartOfAccountsAccountDto account)
    {
        var access = account.EffectiveAccess.Automatic;
        Assert.True(access.Status is "BLOCKED" or "EVENT_SCOPED",
            $"Unexpected Automatic access status for {account.AccountCode}: {access.Status}.");

        if (access.Status == "BLOCKED")
        {
            Assert.False(string.IsNullOrWhiteSpace(access.BlockerCode));
            return;
        }

        Assert.True(access.CandidateEventCount > 0);
        Assert.True(access.ActiveValidatorCount > 0);
        Assert.True(access.AcceptedRuleCount > 0);
        Assert.True(string.IsNullOrWhiteSpace(access.BlockerCode));
    }

    private static IEnumerable<ChartOfAccountsAccountDto> Flatten(
        IEnumerable<ChartOfAccountsAccountDto> roots)
    {
        foreach (var root in roots)
        {
            yield return root;
            foreach (var child in Flatten(root.Children))
                yield return child;
        }
    }

    private static async Task AssertDisposablePostgreSql18Async(NpgsqlConnection connection)
    {
        await using var command = new NpgsqlCommand(
            "SELECT current_setting('server_version_num')::integer, " +
            "COALESCE(shobj_description((SELECT oid FROM pg_database WHERE datname=current_database()),'pg_database'),'');",
            connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(18, reader.GetInt32(0) / 10000);
        Assert.Contains("MDGSM_DISPOSABLE_TEST_DB", reader.GetString(1), StringComparison.Ordinal);
    }
}
