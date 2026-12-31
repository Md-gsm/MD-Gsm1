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
