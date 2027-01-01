using System;
using System.Linq;
using MDGsm.Infrastructure.Persistence;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class DatabaseMigrationRunnerStatementSplitterTests
{
    [Fact]
    public void Splitter_ignores_semicolons_inside_strings_comments_identifiers_and_dollar_quotes()
    {
        const string script = """
            -- semicolon in a comment; must not split
            CREATE TEMP TABLE sample ("column;name" text);
            INSERT INTO sample /* block ; comment */ VALUES ('first;second'), (E'can\'t;stop');
            DO $body$
            BEGIN
                PERFORM 'inside;literal';
                /* nested block; /* nested again; */ still inside; */
            END;
            $body$;
            SELECT "column;name" FROM sample;
            """;

        var statements = DatabaseMigrationRunner.SplitPostgreSqlStatements(script);

        Assert.Equal(4, statements.Count);
        Assert.Contains("CREATE TEMP TABLE", statements[0]);
        Assert.Contains("E'can\\'t;stop'", statements[1]);
        Assert.StartsWith("DO $body$", statements[2]);
        Assert.Contains("END;", statements[2]);
        Assert.StartsWith("SELECT \"column;name\"", statements[3]);
    }

    [Fact]
    public void Splitter_rejects_an_unterminated_quoted_body()
    {
        Assert.Throws<InvalidOperationException>(
            () => DatabaseMigrationRunner.SplitPostgreSqlStatements("DO $body$ BEGIN PERFORM 1;"));
    }
    [Theory]
    [InlineData("mdgsm", "MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;12345;1", "true", "true", "12345", "1", true)]
    [InlineData("mdgsm", "MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;12345;1", null, "true", "12345", "1", false)]
    [InlineData("mdgsm", "MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;12345;1", "true", "true", "99999", "1", false)]
    [InlineData("mdgsm", "MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;12345;1", "true", "false", "12345", "1", false)]
    [InlineData("mdgsm_ci_disposable_12345_1", "MDGSM_DISPOSABLE_TEST_DB;ci;12345;1", null, null, null, null, true)]
    [InlineData("mdgsm_stage7_disposable_20261231_101530", "MDGSM_DISPOSABLE_TEST_DB;stage7;20261231;101530", null, null, null, null, true)]
    [InlineData("mdgsm_first_run_org_12345_0123456789abcdef0123456789abcdef", "MDGSM_DISPOSABLE_TEST_DB;first-run-organization-integration;12345;0123456789abcdef0123456789abcdef", null, null, null, null, true)]
    [InlineData("mdgsm_first_run_org_12345_0123456789abcdef0123456789abcdef", "MDGSM_DISPOSABLE_TEST_DB;first-run-organization-integration;12345;ffffffffffffffffffffffffffffffff", null, null, null, null, false)]
    [InlineData("mdgsm_production", "MDGSM_DISPOSABLE_TEST_DB;copied-marker;12345;1", null, null, null, null, false)]
    [InlineData("mdgsm", "", "true", "true", "12345", "1", false)]
    public void Migration_scope_requires_an_exact_run_scoped_database_marker(
        string databaseName,
        string databaseMarker,
        string? githubActions,
        string? windowsInstallerCiDisposable,
        string? githubRunId,
        string? githubRunAttempt,
        bool expected)
    {
        Assert.Equal(
            expected,
            DatabaseMigrationRunner.IsAuthorizedDisposableMigrationTarget(
                databaseName,
                databaseMarker,
                githubActions,
                windowsInstallerCiDisposable,
                githubRunId,
                githubRunAttempt));
    }

    [Theory]
    [InlineData("-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY\nSELECT 1;", true)]
    [InlineData("-- ordinary migration\nSELECT 1;", false)]
    [InlineData("SELECT 1;\n-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY", false)]
    public void Disposable_only_scope_requires_exact_top_level_header(string sql, bool expected)
    {
        Assert.Equal(expected, DatabaseMigrationRunner.IsDisposableOnlyMigration(sql));
    }

    [Fact]
    public void Migration_0062_is_embedded_with_disposable_only_execution_scope()
    {
        var assembly = typeof(DatabaseMigrationRunner).Assembly;
        var resourceName = Assert.Single(
            assembly.GetManifestResourceNames(),
            name => name.EndsWith(
                "0062_accounting_coa_conflict_resolution_evidence.sql",
                StringComparison.Ordinal));
        using var stream = assembly.GetManifestResourceStream(resourceName);
        Assert.NotNull(stream);
        using var reader = new System.IO.StreamReader(stream);
        Assert.True(DatabaseMigrationRunner.IsDisposableOnlyMigration(reader.ReadToEnd()));
    }

    [Fact]
    public void Migration_0063_is_embedded_with_disposable_only_execution_scope()
    {
        var assembly = typeof(DatabaseMigrationRunner).Assembly;
        var resourceName = Assert.Single(
            assembly.GetManifestResourceNames(),
            name => name.EndsWith(
                "0063_accounting_coa_not_applicable_evidence_guard.sql",
                StringComparison.Ordinal));
        using var stream = assembly.GetManifestResourceStream(resourceName);
        Assert.NotNull(stream);
        using var reader = new System.IO.StreamReader(stream);
        Assert.True(DatabaseMigrationRunner.IsDisposableOnlyMigration(reader.ReadToEnd()));
    }

    [Fact]
    public void Migration_0064_is_embedded_with_disposable_only_execution_scope()
    {
        var assembly = typeof(DatabaseMigrationRunner).Assembly;
        var resourceName = Assert.Single(
            assembly.GetManifestResourceNames(),
            name => name.EndsWith(
                "0064_accounting_coa_owner_decision_field_bindings.sql",
                StringComparison.Ordinal));
        using var stream = assembly.GetManifestResourceStream(resourceName);
        Assert.NotNull(stream);
        using var reader = new System.IO.StreamReader(stream);
        var sql = reader.ReadToEnd();

        Assert.True(DatabaseMigrationRunner.IsDisposableOnlyMigration(sql));
        Assert.Contains("coa_owner_decision_field_bindings", sql, StringComparison.Ordinal);
        Assert.Contains("coa_account_class_vocabulary", sql, StringComparison.Ordinal);
        Assert.Contains("REFERENCE_ONLY", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration_0054_is_embedded_once_with_the_authorized_81_definition_fail_closed_guard()
    {
        var assembly = typeof(DatabaseMigrationRunner).Assembly;
        var resourceNames = assembly.GetManifestResourceNames()
            .Where(name => name.EndsWith(
                "0054_accounting_coa_canonical_completion.sql",
                StringComparison.Ordinal))
            .ToArray();

        var resourceName = Assert.Single(resourceNames);
        using var stream = assembly.GetManifestResourceStream(resourceName);
        Assert.NotNull(stream);
        using var reader = new System.IO.StreamReader(stream);
        var sql = reader.ReadToEnd();

        Assert.True(sql.Contains("DO $versioned_definitions$", StringComparison.Ordinal));
        Assert.True(sql.Contains("v_new_rows<>81", StringComparison.Ordinal));
        Assert.True(sql.Contains("v_current_rows<>81", StringComparison.Ordinal));
        Assert.True(sql.Contains("definition_reason LIKE 'Migration 0054:%'", StringComparison.Ordinal));
    }

}
